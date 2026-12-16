//
//  WebStreamPlayer.swift
//  Kienplayer (iOS 1.0.24 / build 24)
//
//  Dựng lại theo metadata:
//    WebStreamPlayer: UIViewRepresentable
//    url: URL
//    makeUIView -> WKWebView, makeCoordinator, Coordinator.webView(_:didFinish:)
//    dismantleUIView
//
//  Dùng cho các nguồn chỉ phát được bằng web player (embed iframe, JS player của
//  nhà cung cấp). WKWebView cấu hình inline playback + autoplay để xem ngay
//  trong app thay vì mở Safari.
//

import SwiftUI
import WebKit
import UIKit

public final class WebStreamSession {
    fileprivate lazy var coordinator = WebStreamPlayer.Coordinator(retainsWebView: true)
    fileprivate lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsBackForwardNavigationGestures = false
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        view.scrollView.isScrollEnabled = true
        return view
    }()

    private var resignObserver: NSObjectProtocol?

    public init() {
        _ = coordinator
        resignObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.requestPictureInPicture()
        }
    }

    deinit {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    }

    fileprivate func requestPictureInPicture() {
        guard coordinator.lastLoadedURL != nil else { return }
        webView.evaluateJavaScript("""
        (function() {
            var video = document.querySelector('video');
            if (!video) return;
            try {
                if (typeof video.webkitSetPresentationMode === 'function') {
                    video.webkitSetPresentationMode('picture-in-picture');
                } else if (document.pictureInPictureEnabled && video.requestPictureInPicture) {
                    video.requestPictureInPicture();
                }
            } catch (_) {}
        })();
        """, completionHandler: nil)
    }

    func pauseVideos() {
        guard coordinator.lastLoadedURL != nil else { return }
        webView.evaluateJavaScript("document.querySelectorAll('video').forEach(function(v){v.pause();});", completionHandler: nil)
    }

    func shutdown() {
        guard coordinator.lastLoadedURL != nil else { return }
        pauseVideos()
        webView.stopLoading()
        webView.navigationDelegate = nil
        coordinator.lastLoadedURL = nil
        coordinator.lastLoadedHeaders = nil
    }
}

public struct WebStreamPlayer: UIViewRepresentable {

    public var url: URL
    public var headers: [String: String]
    public var session: WebStreamSession?

    public init(url: URL, headers: [String: String] = [:], session: WebStreamSession? = nil) {
        self.url = url
        self.headers = headers
        self.session = session
    }

    public func makeCoordinator() -> Coordinator {
        session?.coordinator ?? Coordinator()
    }

    public func makeUIView(context: Context) -> WKWebView {
        let webView = session?.webView ?? Self.makeWebView()
        webView.navigationDelegate = context.coordinator
        loadIfNeeded(url: url, headers: headers, in: webView, coordinator: context.coordinator)
        return webView
    }

    public func updateUIView(_ webView: WKWebView, context: Context) {
        loadIfNeeded(url: url, headers: headers, in: webView, coordinator: context.coordinator)
    }

    private func loadIfNeeded(url: URL, headers: [String: String], in webView: WKWebView, coordinator: Coordinator) {
        guard coordinator.lastLoadedURL != url.absoluteString
                || coordinator.lastLoadedHeaders != headers else { return }
        coordinator.lastLoadedURL = url.absoluteString
        coordinator.lastLoadedHeaders = headers
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        webView.load(request)
    }

    public static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        guard !coordinator.retainsWebView else { return }
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    private static func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = false
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = true
        return webView
    }

    // MARK: - Coordinator

    public final class Coordinator: NSObject, WKNavigationDelegate {

        var lastLoadedURL: String?
        var lastLoadedHeaders: [String: String]?
        fileprivate let retainsWebView: Bool

        fileprivate init(retainsWebView: Bool = false) {
            self.retainsWebView = retainsWebView
            super.init()
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
            // Trang của nhà cung cấp đôi khi chặn autoplay -> gọi play() sau khi load
            let script = """
            (function() {
                var videos = document.querySelectorAll('video');
                for (var i = 0; i < videos.length; i++) {
                    videos[i].setAttribute('playsinline', 'true');
                    videos[i].setAttribute('webkit-playsinline', 'true');
                    var p = videos[i].play();
                    if (p && p.catch) { p.catch(function(){}); }
                }
            })();
            """
            webView.evaluateJavaScript(script, completionHandler: nil)
        }

        public func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation?,
            withError error: Error
        ) {
            // Trang lỗi -> để WebView hiển thị, UI bên ngoài hiện nút thử lại
        }
    }
}
