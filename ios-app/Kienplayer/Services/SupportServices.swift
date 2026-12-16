//
//  SupportServices.swift
//  Kienplayer (iOS 1.0.24)
//
//  AppUpdateService  — dựng lại từ:
//      defaultBaseURL = "https://kienplayer.vercel.app"
//      check endpoint lấy IOSReleaseInfo { version, build, file_url, sha256, size, package_name,
//                                          download_page_url }
//      thông báo: "CẬP NHẬT BẮT BUỘC", "Đã có phiên bản mới v", "• Dung lượng: "
//      "Phiên bản hiện tại đã cũ nên không thể tiếp tục xem…"
//
//  ViewerPresenceService — dựng lại từ:
//      https://kienplayer.vercel.app/api/viewers
//      User-Agent "KienplayerPresence-iOS/1.0", header Content-Type application/json
//      sessionId + heartbeatTask + start()/stop()/postSignal(sessionId:action:)
//

import Foundation
import Combine

// MARK: - Cập nhật phiên bản

// IOSReleaseInfo đã khai báo trong Models/Models.swift (tránh trùng type)

public final class AppUpdateService: ObservableObject {

    public static let shared = AppUpdateService()

    public let defaultBaseURL = "https://kienplayer.vercel.app"
    public let expectedBundleID = "com.personal.kienplayer"

    @Published public var isChecking = false
    @Published public var lastCheckMessage: String?
    @Published public var requiredRelease: IOSReleaseInfo?

    public var installedVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    public var installedBuild: Int {
        Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0
    }

    public init() {}

    public func checkForUpdate() async {
        isChecking = true
        defer { isChecking = false }
        guard let url = URL(string: "\(defaultBaseURL)/api/ios/latest") else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let release = try JSONDecoder().decode(IOSReleaseInfo.self, from: data)
            if release.build > installedBuild {
                requiredRelease = release
                lastCheckMessage = "Đã có phiên bản mới v\(release.version) • Dung lượng: \(release.formattedSize)"
            } else {
                lastCheckMessage = nil
            }
        } catch {
            lastCheckMessage = "Không thể kiểm tra cập nhật"
        }
    }
}

// MARK: - Đếm người đang xem

public final class ViewerPresenceService {

    public static let shared = ViewerPresenceService()

    public let endpoint = "https://kienplayer.vercel.app/api/viewers"
    public private(set) var sessionId = UUID().uuidString
    private var heartbeatTask: Task<Void, Never>?

    public init() {}

    public func start() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            guard let self else { return }
            await self.postSignal(sessionId: self.sessionId, action: "join")
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
                if Task.isCancelled { break }
                await self.postSignal(sessionId: self.sessionId, action: "heartbeat")
            }
        }
    }

    public func stop() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        Task { await postSignal(sessionId: sessionId, action: "leave") }
    }

    private func postSignal(sessionId: String, action: String) async {
        guard let url = URL(string: endpoint) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("KienplayerPresence-iOS/1.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(
            withJSONObject: ["session_id": sessionId, "action": action, "platform": "ios"])
        _ = try? await URLSession.shared.data(for: request)
    }
}
