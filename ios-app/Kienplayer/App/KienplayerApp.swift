//
//  KienplayerApp.swift
//  Kienplayer (iOS 1.0.24 / build 24)
//
//  Dựng lại từ:
//    - KienplayerApp.configureAudioSession() (AVAudioSession .playback)
//    - body dùng SwiftUI @Environment(\.scenePhase) + onChange(of:perform:)
//    - URL scheme "mobile_stream_url" và PhoneTab CaseIterable trong binary;
//      các raw value phản chiếu: sports / tv / movies / favorites / history / about / search
//    - URL scheme: kienplayer://provider?link=…&type=provider
//

import SwiftUI
import AVFoundation

@main
struct KienplayerApp: App {

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var playlistModel = PlaylistViewModel()
    @StateObject private var movieModel = MovieViewModel()

    init() {
        Self.configureAudioSession()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(playlistModel)
                .environmentObject(movieModel)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    handle(url: url)
                }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                ViewerPresenceService.shared.stop()
            } else if phase == .active {
                ViewerPresenceService.shared.start()
            }
        }
    }

    // MARK: - Audio session

    static func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay])
            try session.setActive(true)
        } catch {
            print("Failed to configure audio session: \(error)")
        }
    }

    // MARK: - Deep link  kienplayer://provider?link=…&type=provider

    private func handle(url: URL) {
        guard url.scheme == "kienplayer",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let link = components.queryItems?.first(where: { $0.name == "link" })?.value else {
            return
        }
        let type = components.queryItems?.first(where: { $0.name == "type" })?.value
        if type == "provider" {
            playlistModel.openExternalProvider(urlString: link, name: "Nhà cung cấp")
        } else {
            playlistModel.loadPlaylist(from: link)
        }
    }
}
