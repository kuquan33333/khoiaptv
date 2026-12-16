//
//  VideoPlaybackController.swift
//  Kienplayer (iOS 1.0.24 / build 24)
//
//  Dựng lại theo metadata:
//    VideoPlaybackController: ObservableObject
//    @Published isPlaying / currentTime / duration / isBuffering / isMuted / isAspectFill / isSeeking
//    onPlaybackEnded: (() -> ())?
//    attach(player:controller:) / detach() / seek(to:) / seek(by:) /
//    toggleAspectFill() / toggleMute() / formatTime(_:)
//

import Foundation
import AVFoundation
import AVKit
import Combine

public final class VideoPlaybackController: ObservableObject, @unchecked Sendable {

    @Published public var isPlaying: Bool = false
    @Published public var currentTime: Double = 0
    @Published public var duration: Double = 0
    @Published public var isBuffering: Bool = false
    @Published public var isMuted: Bool = false
    @Published public var isAspectFill: Bool = false
    @Published public var isSeeking: Bool = false

    public var onPlaybackEnded: (() -> Void)?

    // Keep the AVPlayer alive while its full-screen host is replaced by the
    // docked mini-player. The stream must not restart when moving between the
    // two SwiftUI presentations.
    private var player: AVPlayer?
    private weak var playerViewController: AVPlayerViewController?
    private var retainedCoordinator: NativeVideoPlayer.Coordinator?
    private(set) var retainsPlaybackSession = false
    private var timeObserverPlayer: AVPlayer?
    private var timeObserverToken: Any?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var seekRevision: UInt64 = 0

    public init() {}

    func coordinator(orCreate makeCoordinator: () -> NativeVideoPlayer.Coordinator) -> NativeVideoPlayer.Coordinator {
        if let retainedCoordinator { return retainedCoordinator }
        let coordinator = makeCoordinator()
        retainedCoordinator = coordinator
        return coordinator
    }

    func retainedPlayer() -> AVPlayer? { player }

    func retainPlaybackSession() {
        retainsPlaybackSession = true
    }

    func detachViewController(_ controller: AVPlayerViewController, from expectedPlayer: AVPlayer?) {
        if let expectedPlayer = expectedPlayer, player !== expectedPlayer { return }
        guard playerViewController === controller else { return }
        playerViewController = nil
    }

    deinit {
        removeTimeObserver()
        statusObservation?.invalidate()
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Attach / detach

    public func attach(player: AVPlayer, controller: AVPlayerViewController) {
        if self.player === player {
            playerViewController = controller
            controller.videoGravity = isAspectFill ? .resizeAspectFill : .resizeAspect
            return
        }
        seekRevision &+= 1
        removeTimeObserver()
        clearCurrentItemObservers()
        self.player = player
        self.playerViewController = controller
        self.isMuted = player.isMuted
        self.currentTime = 0
        self.duration = 0
        self.isPlaying = false
        self.isBuffering = player.currentItem != nil

        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserverPlayer = player
        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: interval,
            queue: .main
        ) { [weak self, weak player] time in
            guard let self = self, let player = player, self.player === player else { return }
            let seconds = CMTimeGetSeconds(time)
            if seconds.isFinite, !self.isSeeking {
                self.currentTime = seconds
            }
            if let item = player.currentItem {
                let itemDuration = CMTimeGetSeconds(item.duration)
                if itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
                }
            }
            self.isPlaying = (player.rate > 0)
            self.isBuffering = item_isBuffering(player)
        }

        refreshCurrentItemObservers(for: player)
    }

    /// Rebind status/end observers after AVPlayer.replaceCurrentItem(with:).
    public func refreshCurrentItemObservers(for player: AVPlayer) {
        guard self.player === player else { return }
        clearCurrentItemObservers()
        guard let item = player.currentItem else {
            currentTime = 0
            duration = 0
            isPlaying = false
            isBuffering = false
            return
        }

        statusObservation = item.observe(
            \.status,
            options: [.new]
        ) { [weak self] item, _ in
            guard let self = self else { return }
            DispatchQueue.main.async {
                guard self.player === player, player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.isBuffering = false
                    let itemDuration = CMTimeGetSeconds(item.duration)
                    if itemDuration.isFinite, itemDuration > 0 {
                        self.duration = itemDuration
                    }
                case .failed:
                    self.isBuffering = false
                    self.isPlaying = false
                default:
                    self.isBuffering = true
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, self.player === player, player.currentItem === item else { return }
            self.isPlaying = false
            self.onPlaybackEnded?()
        }
    }

    public func detach(from expectedPlayer: AVPlayer? = nil) {
        if let expectedPlayer = expectedPlayer, player !== expectedPlayer { return }
        seekRevision &+= 1
        removeTimeObserver()
        clearCurrentItemObservers()
        player = nil
        playerViewController = nil
        currentTime = 0
        duration = 0
        isPlaying = false
        isBuffering = false
    }

    /// Ends the playback session after an explicit close or a full-screen
    /// dismissal. Normal host changes use `detachViewController` instead.
    public func shutdown() {
        retainsPlaybackSession = false
        let currentPlayer = player
        retainedCoordinator?.stopWatching(on: currentPlayer)
        currentPlayer?.pause()
        currentPlayer?.replaceCurrentItem(with: nil)
        detach(from: currentPlayer)
        retainedCoordinator = nil
    }

    private func removeTimeObserver() {
        if let token = timeObserverToken, let observedPlayer = timeObserverPlayer {
            observedPlayer.removeTimeObserver(token)
        }
        timeObserverToken = nil
        timeObserverPlayer = nil
    }

    private func clearCurrentItemObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
            endObserver = nil
        }
    }

    // MARK: - Controls

    public func play() {
        player?.play()
        isPlaying = true
    }

    public func pause() {
        player?.pause()
        isPlaying = false
    }

    public func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    public func seek(to seconds: Double) {
        guard let player = player,
              seconds.isFinite,
              player.currentItem != nil else { return }
        let finiteDuration = duration.isFinite && duration > 0 ? duration : seconds
        let clamped = max(0, min(seconds, finiteDuration))
        seekRevision &+= 1
        let revision = seekRevision
        isSeeking = true
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: CMTimeScale(NSEC_PER_SEC)),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self,
                      self.seekRevision == revision,
                      self.player === player else { return }
                self.currentTime = clamped
                self.isSeeking = false
            }
        }
    }

    public func seek(by delta: Double) {
        seek(to: currentTime + delta)
    }

    public func toggleMute() {
        isMuted.toggle()
        player?.isMuted = isMuted
    }

    public func toggleAspectFill() {
        isAspectFill.toggle()
        if let controller = playerViewController {
            controller.videoGravity = isAspectFill ? .resizeAspectFill : .resizeAspect
        }
    }

    // MARK: - Formatting

    public func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        // A malformed/indefinite media duration can still be finite but far
        // beyond Int's representable range. Keep formatting from trapping.
        let boundedSeconds = min(seconds.rounded(), Double(Int.max / 2))
        let total = Int(boundedSeconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

private func item_isBuffering(_ player: AVPlayer) -> Bool {
    guard let item = player.currentItem else { return false }
    if item.isPlaybackLikelyToKeepUp { return false }
    if item.isPlaybackBufferEmpty { return true }
    return false
}
