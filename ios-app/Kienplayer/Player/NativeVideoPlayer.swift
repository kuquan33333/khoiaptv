//
//  NativeVideoPlayer.swift
//  Kienplayer (iOS 1.0.24 / build 24)
//
//  Dựng lại theo metadata:
//    NativeVideoPlayer: UIViewControllerRepresentable
//    url / headers / manifestType / drm / playbackController / onStatusChange
//    Coordinator: activeSessionId, activeDohSessionId, dohFallbackAttempted, resolveTask
//      startPlayback(on:url:headers:requestHeaders:manifestType:drm:...)
//      retryWithDoHProxy(on:url:requestHeaders:onStatusChange:)
//      watchStatus(of:onStatusChange:onDirectFailure:)
//      stopWatching()
//    setupAudioSession()
//
//  Luồng:
//    1. Phát trực tiếp khi không cần HTTP header tuỳ chỉnh
//    2. Khi cần header, chuyển qua proxy cục bộ để gắn header cho từng request
//    3. Nếu phát trực tiếp lỗi -> bọc MPD/HLS qua proxy cục bộ rồi phát lại
//

import SwiftUI
import AVKit
import AVFoundation
import Network

public struct NativeVideoPlayer: UIViewControllerRepresentable {

    public var url: URL
    public var headers: [String: String]
    public var manifestType: String
    public var drm: DrmInfo?
    public var playbackController: VideoPlaybackController?
    public var onStatusChange: ((AVPlayerItem.Status) -> Void)?

    public init(
        url: URL,
        headers: [String: String],
        manifestType: String,
        drm: DrmInfo?,
        playbackController: VideoPlaybackController? = nil,
        onStatusChange: ((AVPlayerItem.Status) -> Void)? = nil
    ) {
        self.url = url
        self.headers = headers
        self.manifestType = manifestType
        self.drm = drm
        self.playbackController = playbackController
        self.onStatusChange = onStatusChange
    }

    public func makeCoordinator() -> Coordinator {
        guard let playbackController = playbackController else {
            return Coordinator()
        }
        return playbackController.coordinator {
            Coordinator(playbackController: playbackController)
        }
    }

    public func makeUIViewController(context: Context) -> AVPlayerViewController {
        setupAudioSession()

        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = false
        controller.videoGravity = .resizeAspect
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true

        let player = playbackController?.retainedPlayer() ?? AVPlayer()
        context.coordinator.setStatusHandler(onStatusChange)
        if player.currentItem == nil || !context.coordinator.matches(
            url: url,
            headers: headers,
            requestHeaders: headers,
            manifestType: manifestType,
            drm: drm
        ) {
            context.coordinator.startPlayback(
                on: player,
                url: url,
                headers: headers,
                requestHeaders: headers,
                manifestType: manifestType,
                drm: drm,
                onStatusChange: onStatusChange
            )
        } else {
            context.coordinator.reuse(player: player)
            context.coordinator.notifyCurrentStatus(of: player)
        }
        player.actionAtItemEnd = .pause
        controller.player = player

        if let playbackController = playbackController {
            playbackController.attach(player: player, controller: controller)
        }

        return controller
    }

    public func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        context.coordinator.setStatusHandler(onStatusChange)
        // A feed may refresh headers or manifest metadata without changing the
        // URL. Treat those as a new playback request too.
        guard !context.coordinator.matches(
            url: url,
            headers: headers,
            requestHeaders: headers,
            manifestType: manifestType,
            drm: drm
        ) else { return }
        guard let player = uiViewController.player else { return }

        context.coordinator.startPlayback(
            on: player,
            url: url,
            headers: headers,
            requestHeaders: headers,
            manifestType: manifestType,
            drm: drm,
            onStatusChange: onStatusChange
        )
    }

    public static func dismantleUIViewController(
        _ uiViewController: AVPlayerViewController,
        coordinator: Coordinator
    ) {
        coordinator.detachHost(uiViewController, on: uiViewController.player)
        uiViewController.player = nil
    }

    // MARK: - Audio session

    func setupAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            // App gốc log: "Failed to configure audio session: " + error
        }
    }

    // MARK: - Coordinator

    public final class Coordinator: @unchecked Sendable {

        var currentURLString: String = ""
        var activeSessionId: String?
        var activeDohSessionId: String?
        var dohFallbackAttempted = false
        var resolveTask: Task<Void, Never>?
        var statusObservation: NSKeyValueObservation?
        private var startupTimeoutTask: Task<Void, Never>?
        private var stallRecoveryTask: Task<Void, Never>?
        private var stallObserver: NSObjectProtocol?
        private var failedPlaybackObserver: NSObjectProtocol?

        private weak var activePlayer: AVPlayer?
        private var attemptRevision: UInt64 = 0
        private var failedAttemptRevision: UInt64?
        private var directAttempted = false
        private var proxyAttempted = false
        private var currentHeaders: [String: String] = [:]
        private var currentRequestHeaders: [String: String] = [:]
        private var currentManifestType: String = ""
        private var currentDRM: DrmInfo?
        private var currentStatusHandler: ((AVPlayerItem.Status) -> Void)?
        private var clearKeyLoaderDelegate: ClearKeyResourceLoaderDelegate?
        fileprivate weak var playbackController: VideoPlaybackController?

        init(playbackController: VideoPlaybackController? = nil) {
            self.playbackController = playbackController
        }

        func matches(
            url: URL,
            headers: [String: String],
            requestHeaders: [String: String],
            manifestType: String,
            drm: DrmInfo?
        ) -> Bool {
            currentURLString == url.absoluteString
                && currentHeaders == headers
                && currentRequestHeaders == requestHeaders
                && currentManifestType == manifestType
                && currentDRM == drm
        }

        func reuse(player: AVPlayer) {
            activePlayer = player
        }

        func setStatusHandler(_ handler: ((AVPlayerItem.Status) -> Void)?) {
            currentStatusHandler = handler
        }

        func notifyCurrentStatus(of player: AVPlayer) {
            guard activePlayer === player,
                  let status = player.currentItem?.status,
                  status != .unknown else { return }
            DispatchQueue.main.async { [weak self, weak player] in
                guard let self = self, let player = player, self.activePlayer === player,
                      player.currentItem?.status == status else { return }
                self.currentStatusHandler?(status)
            }
        }

        private func currentStatusCallback() -> ((AVPlayerItem.Status) -> Void)? {
            guard currentStatusHandler != nil else { return nil }
            return { [weak self] status in self?.currentStatusHandler?(status) }
        }

        func detachHost(_ controller: AVPlayerViewController, on player: AVPlayer?) {
            guard playbackController?.retainsPlaybackSession == true else {
                stopWatching(on: player)
                return
            }
            playbackController?.detachViewController(controller, from: player)
        }

        func startPlayback(
            on player: AVPlayer,
            url: URL,
            headers: [String: String],
            requestHeaders: [String: String],
            manifestType: String,
            drm: DrmInfo?,
            onStatusChange: ((AVPlayerItem.Status) -> Void)?
        ) {
            currentStatusHandler = onStatusChange
            currentURLString = url.absoluteString
            activePlayer = player
            currentHeaders = headers
            currentRequestHeaders = requestHeaders
            currentManifestType = manifestType
            currentDRM = drm
            dohFallbackAttempted = false
            directAttempted = false
            proxyAttempted = false
            cancelCurrentAttempt()

            // The same AVPlayer is kept alive while a source changes. Clear its
            // old item before starting the next request so audio and observers
            // from the previous server cannot overlap the new one.
            player.pause()
            player.replaceCurrentItem(with: nil)
            playbackController?.refreshCurrentItemObservers(for: player)

            // Match the original iOS player: attach headers to AVURLAsset and
            // let AVPlayer try the source directly first. The local proxy is a
            // fallback for CDNs that reject AVPlayer's direct request.
            beginDirectAttempt(
                on: player,
                url: url,
                headers: requestHeaders,
                manifestType: manifestType,
                onStatusChange: currentStatusCallback()
            )
        }

        private func beginDirectAttempt(
            on player: AVPlayer,
            url: URL,
            headers: [String: String],
            manifestType: String,
            onStatusChange: ((AVPlayerItem.Status) -> Void)?
        ) {
            let revision = prepareAttempt(on: player)
            directAttempted = true
            let asset: AVURLAsset
            do {
                asset = try makeAsset(url: url, headers: headers, drm: currentDRM)
            } catch {
                onStatusChange?(.failed)
                return
            }
            let item = AVPlayerItem(asset: asset)
            install(item, on: player, revision: revision, onStatusChange: onStatusChange) { [weak self, weak player] in
                guard let self = self, let player = player else { return }
                guard self.isCurrent(revision, player: player) else { return }
                guard !self.proxyAttempted else {
                    onStatusChange?(.failed)
                    return
                }
                self.beginProxyAttempt(
                    on: player,
                    url: url,
                    headers: headers,
                    manifestType: manifestType,
                    onStatusChange: onStatusChange
                )
            }
        }

        /// Use the loopback HLS/MPD proxy when request headers are required.
        private func beginProxyAttempt(
            on player: AVPlayer,
            url: URL,
            headers: [String: String],
            manifestType: String,
            onStatusChange: ((AVPlayerItem.Status) -> Void)?
        ) {
            let revision = prepareAttempt(on: player)
            proxyAttempted = true
            dohFallbackAttempted = true
            let isMpd = manifestType.localizedCaseInsensitiveContains("mpd")
                || manifestType.localizedCaseInsensitiveContains("dash")
                || url.path.lowercased().hasSuffix(".mpd")
            let detectManifestType = manifestType.localizedCaseInsensitiveContains("auto")

            resolveTask = Task { [weak self, weak player] in
                guard let self = self, let player = player else { return }
                do {
                    let localURL: URL
                    if isMpd || detectManifestType {
                        var stream = PlayableStream()
                        stream.url = url.absoluteString
                        stream.headers = headers
                        stream.manifestType = "mpd"
                        stream.isMpdStream = true
                        localURL = try await LocalMpdProxy.shared.register(stream: stream)
                    } else {
                        localURL = try await LocalDohHlsProxy.shared.register(streamUrl: url, headers: headers)
                    }
                    let mpdSessionID = LocalMpdProxy.sessionId(fromProxyUrl: localURL)
                    let hlsSessionID = LocalDohHlsProxy.sessionId(fromProxyUrl: localURL)

                    let installed = try await MainActor.run {
                        guard self.isCurrent(revision, player: player) else { return false }
                        self.activeSessionId = mpdSessionID
                        self.activeDohSessionId = mpdSessionID == nil ? hlsSessionID : nil
                        let asset = try makeAsset(url: localURL, headers: [:], drm: self.currentDRM)
                        let item = AVPlayerItem(asset: asset)
                        self.install(item, on: player, revision: revision, onStatusChange: onStatusChange) { [weak self, weak player] in
                            guard let self = self, let player = player else { return }
                            self.handleProxyFailure(
                                on: player,
                                url: url,
                                manifestType: manifestType,
                                revision: revision,
                                onStatusChange: onStatusChange
                            )
                        }
                        return true
                    }

                    if !installed {
                        if let mpdSessionID = mpdSessionID {
                            LocalMpdProxy.shared.unregister(sessionId: mpdSessionID)
                        } else if let hlsSessionID = hlsSessionID {
                            LocalDohHlsProxy.shared.unregister(sessionId: hlsSessionID)
                        }
                    }
                } catch {
                    await MainActor.run {
                        self.handleProxyFailure(
                            on: player,
                            url: url,
                            manifestType: manifestType,
                            revision: revision,
                            onStatusChange: onStatusChange
                        )
                    }
                }
            }
        }

        private func handleProxyFailure(
            on player: AVPlayer,
            url: URL,
            manifestType: String,
            revision: UInt64,
            onStatusChange: ((AVPlayerItem.Status) -> Void)?
        ) {
            guard isCurrent(revision, player: player) else { return }
            guard !directAttempted else {
                onStatusChange?(.failed)
                return
            }
            beginDirectAttempt(
                on: player,
                url: url,
                headers: [:],
                manifestType: manifestType,
                onStatusChange: onStatusChange
            )
        }

        private func install(
            _ item: AVPlayerItem,
            on player: AVPlayer,
            revision: UInt64,
            onStatusChange: ((AVPlayerItem.Status) -> Void)?,
            onFailure: @escaping () -> Void
        ) {
            guard isCurrent(revision, player: player) else { return }
            player.replaceCurrentItem(with: item)
            playbackController?.refreshCurrentItemObservers(for: player)
            player.play()
            watchStatus(of: item, on: player, revision: revision, onStatusChange: onStatusChange, onFailure: onFailure)
        }

        private func watchStatus(
            of item: AVPlayerItem,
            on player: AVPlayer,
            revision: UInt64,
            onStatusChange: ((AVPlayerItem.Status) -> Void)?,
            onFailure: @escaping () -> Void
        ) {
            statusObservation?.invalidate()
            statusObservation = item.observe(\.status, options: [.initial, .new]) { status, _ in
                DispatchQueue.main.async {
                    if status.status == .failed {
                        guard self.isCurrent(revision, player: player), player.currentItem === item else { return }
                        self.startupTimeoutTask?.cancel()
                        self.startupTimeoutTask = nil
                        self.reportFailure(of: item, on: player, revision: revision, onFailure: onFailure)
                        return
                    }
                    guard self.isCurrent(revision, player: player), player.currentItem === item else { return }
                    if status.status == .readyToPlay {
                        self.startupTimeoutTask?.cancel()
                        self.startupTimeoutTask = nil
                        self.stallRecoveryTask?.cancel()
                        self.stallRecoveryTask = nil
                    }
                    onStatusChange?(status.status)
                }
            }

            clearPlaybackFailureObservers()
            stallObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemPlaybackStalled,
                object: item,
                queue: .main
            ) { [weak self, weak player, weak item] _ in
                guard let self = self, let player = player, let item = item,
                      self.isCurrent(revision, player: player), player.currentItem === item else { return }
                self.stallRecoveryTask?.cancel()
                self.stallRecoveryTask = Task { [weak self, weak player, weak item] in
                    do {
                        try await Task.sleep(nanoseconds: 8_000_000_000)
                    } catch {
                        return
                    }
                    guard let self = self, let player = player, let item = item else { return }
                    await MainActor.run {
                        guard self.isCurrent(revision, player: player),
                              player.currentItem === item,
                              player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                              item.status != .failed else { return }
                        self.reportFailure(of: item, on: player, revision: revision, onFailure: onFailure)
                    }
                }
            }
            failedPlaybackObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self, weak player, weak item] _ in
                guard let self = self, let player = player, let item = item,
                      self.isCurrent(revision, player: player), player.currentItem === item else { return }
                self.stallRecoveryTask?.cancel()
                self.stallRecoveryTask = nil
                self.reportFailure(of: item, on: player, revision: revision, onFailure: onFailure)
            }

            startupTimeoutTask?.cancel()
            let startupTimeout: UInt64 = proxyAttempted ? 60_000_000_000 : 30_000_000_000
            startupTimeoutTask = Task { [weak self, weak player, weak item] in
                do {
                    try await Task.sleep(nanoseconds: startupTimeout)
                } catch {
                    return
                }
                guard let self = self, let player = player, let item = item else { return }
                await MainActor.run {
                    guard self.isCurrent(revision, player: player),
                          player.currentItem === item,
                          item.status == .unknown
                            || player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
                    self.reportFailure(of: item, on: player, revision: revision, onFailure: onFailure)
                }
            }
        }

        func stopWatching(on player: AVPlayer?) {
            attemptRevision &+= 1
            statusObservation?.invalidate()
            statusObservation = nil
            startupTimeoutTask?.cancel()
            startupTimeoutTask = nil
            cancelCurrentAttempt()
            // Tear down the observer first, then remove the item. This stops
            // segment requests immediately when the cover is dismissed and
            // prevents queued AVPlayer callbacks from touching released UI.
            playbackController?.detach(from: player)
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            activePlayer = nil
            currentURLString = ""
            currentHeaders = [:]
            currentRequestHeaders = [:]
            currentManifestType = ""
            currentDRM = nil
            currentStatusHandler = nil
            clearKeyLoaderDelegate = nil
        }

        private func makeAsset(url: URL, headers: [String: String], drm: DrmInfo?) throws -> AVURLAsset {
            let options: [String: Any] = headers.isEmpty ? [:] : ["AVURLAssetHTTPHeaderFieldsKey": headers]
            let asset = AVURLAsset(url: url, options: options)
            guard let drm = drm,
                  ["clearkey", "clear-key", "clear_key"].contains(drm.type
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()) else {
                clearKeyLoaderDelegate = nil
                return asset
            }
            let keys = try ClearKeyParser().parseKeys(drm: drm)
            let delegate = ClearKeyResourceLoaderDelegate(keys: keys)
            delegate.install(on: asset)
            clearKeyLoaderDelegate = delegate
            return asset
        }

        private func prepareAttempt(on player: AVPlayer) -> UInt64 {
            attemptRevision &+= 1
            cancelCurrentAttempt()
            player.pause()
            player.replaceCurrentItem(with: nil)
            playbackController?.refreshCurrentItemObservers(for: player)
            return attemptRevision
        }

        private func isCurrent(_ revision: UInt64, player: AVPlayer) -> Bool {
            attemptRevision == revision && activePlayer === player && !currentURLString.isEmpty
        }

        private func reportFailure(
            of item: AVPlayerItem,
            on player: AVPlayer,
            revision: UInt64,
            onFailure: () -> Void
        ) {
            guard isCurrent(revision, player: player),
                  player.currentItem === item,
                  failedAttemptRevision != revision else { return }
            failedAttemptRevision = revision
            onFailure()
        }

        private func cancelCurrentAttempt() {
            statusObservation?.invalidate()
            statusObservation = nil
            startupTimeoutTask?.cancel()
            startupTimeoutTask = nil
            stallRecoveryTask?.cancel()
            stallRecoveryTask = nil
            resolveTask?.cancel()
            resolveTask = nil
            clearPlaybackFailureObservers()
            if let sessionId = activeSessionId {
                LocalMpdProxy.shared.unregister(sessionId: sessionId)
                activeSessionId = nil
            }
            if let sessionId = activeDohSessionId {
                LocalDohHlsProxy.shared.unregister(sessionId: sessionId)
                activeDohSessionId = nil
            }
        }

        private func clearPlaybackFailureObservers() {
            if let stallObserver = stallObserver {
                NotificationCenter.default.removeObserver(stallObserver)
                self.stallObserver = nil
            }
            if let failedPlaybackObserver = failedPlaybackObserver {
                NotificationCenter.default.removeObserver(failedPlaybackObserver)
                self.failedPlaybackObserver = nil
            }
        }

    }
}

/// AVAssetResourceLoader key request cho ClearKey (drm.type == "clearkey").
/// Được NativeVideoPlayer/PlayerContainerView dùng khi manifest khai báo ClearKey.
public final class ClearKeyResourceLoaderDelegate: NSObject, AVAssetResourceLoaderDelegate {

    private let keys: [String: Data]
    private let supportedSchemes: Set<String> = ["kien-clearkey", "skd"]

    public init(keys: [String: Data]) {
        self.keys = keys
        super.init()
    }

    public func install(on asset: AVURLAsset) {
        asset.resourceLoader.setDelegate(self, queue: DispatchQueue.global(qos: .userInitiated))
    }

    public func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let url = loadingRequest.request.url,
              let scheme = url.scheme?.lowercased(),
              supportedSchemes.contains(scheme) else { return false }

        // kien-clearkey://key/<hex-key-id>
        let queryKid = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name.caseInsensitiveCompare("kid") == .orderedSame })?.value
        let pathKid = url.lastPathComponent
        let rawKid = queryKid ?? (pathKid.isEmpty || pathKid == "key" ? url.host ?? "" : pathKid)
        let kid = rawKid
            .replacingOccurrences(of: "urn:uuid:", with: "", options: [.caseInsensitive])
            .trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
        guard let key = keys[kid] ?? keys[""] else {
            loadingRequest.finishLoading(with: DrmConfigurationError.invalidKey(kid))
            return true
        }

        if let information = loadingRequest.contentInformationRequest {
            information.contentType = "application/octet-stream"
            information.isByteRangeAccessSupported = true
            information.contentLength = Int64(key.count)
        }

        if let request = loadingRequest.dataRequest {
            let start = max(0, Int(request.currentOffset))
            if start < key.count {
                let requestedLength = request.requestedLength > 0
                    ? min(request.requestedLength, key.count - start)
                    : key.count - start
                let end = start + requestedLength
                request.respond(with: key.subdata(in: start..<end))
            }
        }
        loadingRequest.finishLoading()
        return true
    }
}
