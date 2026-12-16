//
//  LocalMpdProxy.swift
//  Kienplayer (iOS 1.0.24 / build 24)
//
//  Dựng lại 1:1 theo metadata runtime của binary:
//    LocalMpdProxy.shared
//    LocalMpdProxy.queue          : OS_dispatch_queue
//    LocalMpdProxy.listener       : NWListener?
//    LocalMpdProxy.port           : UInt16
//    LocalMpdProxy.starting       : Bool
//    LocalMpdProxy.startWaiters   : [CheckedContinuation<UInt16, Error>]
//    LocalMpdProxy.sessions       : [String : MpdSession]
//    register(stream:) async throws -> URL
//    unregister(sessionId:)
//    ensureStarted() async throws -> UInt16
//    receiveHttpRequest(on:buffer:)
//    handleHttpHeader(_:on:trailingBuffer:)
//    deliver(result:rangeHeader:isHead:on:wantsClose:trailingBuffer:)
//    sendPacket(_:on:closeAfter:trailingBuffer:)
//    sendRawResponse(on:status:contentType:body:isHead:closeAfter:trailingBuffer:)
//    sessionId(fromProxyUrl:) -> String?
//    parseByteRange(_:totalLength:) -> Range<Int>?
//
//  Chức năng: app mở HTTP server loopback để phục vụ MPD đã viết lại BaseURL.
//  Tài nguyên DASH con được trỏ qua LocalDohHlsProxy để giữ header và retry DNS.
//

import Foundation
import Network

public enum LocalMpdProxyError: LocalizedError {
    case invalidStreamUrl
    case badManifestResponse(Int)
    case emptyManifest
    case unsupportedManifest
    case unsupportedDRM
    case listenerFailed(String)
    case listenerCancelled
    case sessionNotFound

    public var errorDescription: String? {
        switch self {
        case .invalidStreamUrl: return "URL stream không hợp lệ"
        case .badManifestResponse(let code): return "Máy chủ trả về mã lỗi HTTP \(code)"
        case .emptyManifest: return "Manifest MPD rỗng"
        case .unsupportedManifest: return "Manifest DASH này chưa thể chuyển an toàn sang HLS trên iOS"
        case .unsupportedDRM: return "Luồng DASH có DRM chưa được AVPlayer hỗ trợ"
        case .listenerFailed(let reason): return "Không mở được proxy cục bộ: \(reason)"
        case .listenerCancelled: return "Proxy cục bộ đã bị đóng"
        case .sessionNotFound: return "Không tìm thấy phiên proxy"
        }
    }
}

public final class LocalMpdProxy : @unchecked Sendable {

    public static let shared = LocalMpdProxy()

    private let queue = DispatchQueue(label: "com.kienplayer.localmpdproxy")
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var starting = false
    private var startWaiters: [CheckedContinuation<UInt16, Error>] = []
    private var sessions: [String: MpdSession] = [:]

    private init() {}

    // MARK: - Session

    struct MpdSession {
        var id: String = ""
        var streamUrl: String = ""
        var manifest: Data = Data()
        var contentType: String = "application/dash+xml"
        var createdAt: Date = Date()
        var headers: [String: String] = [:]
        var dohSessionId: String?
        var resources: [String: (contentType: String, body: Data)] = [:]
    }

    // MARK: - Public API

    /// Đăng ký một stream MPD, trả về URL cục bộ dùng được trực tiếp cho AVPlayer.
    public func register(stream: PlayableStream) async throws -> URL {
        guard let remote = URL(string: stream.url), remote.scheme != nil else {
            throw LocalMpdProxyError.invalidStreamUrl
        }

        // The MPD document and every DASH resource share one HLS/DoH proxy
        // session so child segments keep the original Referer/Cookie headers.
        let localHlsURL = try await LocalDohHlsProxy.shared.register(
            streamUrl: remote,
            headers: stream.headers
        )
        guard let dohSessionId = LocalDohHlsProxy.sessionId(fromProxyUrl: localHlsURL) else {
            throw LocalMpdProxyError.invalidStreamUrl
        }

        do {
            if stream.manifestType.localizedCaseInsensitiveContains("auto") {
                let head = await LocalDohHlsProxy.shared.serveRemote(
                    targetURL: remote,
                    headers: stream.headers,
                    sessionId: dohSessionId,
                    method: "HEAD"
                )
                let headType = head.contentType.lowercased()
                if (200..<300).contains(head.status),
                   headType.contains("mpegurl") || headType.hasPrefix("video/") || headType.hasPrefix("audio/") {
                    return localHlsURL
                }
            }

            let response = await LocalDohHlsProxy.shared.serveRemote(
                targetURL: remote,
                headers: stream.headers,
                sessionId: dohSessionId
            )
            guard (200..<300).contains(response.status) else {
                throw LocalMpdProxyError.badManifestResponse(response.status)
            }
            guard !response.body.isEmpty else { throw LocalMpdProxyError.emptyManifest }
            if response.contentType.localizedCaseInsensitiveContains("mpegurl")
                || String(data: response.body, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .hasPrefix("#EXTM3U") == true {
                // Some feeds label HLS as DASH (or omit the file extension).
                // Keep it on the HLS proxy path instead of handing MPD parsing
                // a playlist and then reporting a false playback failure.
                return localHlsURL
            }
            let manifestText = String(data: response.body, encoding: .utf8) ?? ""
            let hasMpdRoot = manifestText.range(
                of: #"<MPD(?:\s|>)"#,
                options: [.caseInsensitive, .regularExpression]
            ) != nil
            let hasMpdContentType = response.contentType.localizedCaseInsensitiveContains("dash+xml")
                || response.contentType.localizedCaseInsensitiveContains("mpd")
            guard hasMpdRoot || hasMpdContentType else {
                // Untyped direct media (including extensionless URLs) still
                // uses the header/range preserving HLS proxy as a byte proxy.
                return localHlsURL
            }
            let remoteBase = response.finalURL.deletingLastPathComponent()
            guard let localBase = LocalDohHlsProxy.shared.proxyBaseURL(
                for: remoteBase,
                sessionId: dohSessionId
            ) else { throw LocalMpdProxyError.invalidStreamUrl }
            let hasDrm = stream.drm.map {
                !$0.type.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.licenseKey.isEmpty
            } ?? false
            guard !hasDrm else { throw LocalMpdProxyError.unsupportedDRM }

            let parsed: MpdManifest
            do {
                parsed = try MpdManifestParser(manifestUrl: response.finalURL)
                    .parse(data: response.body, manifestUrl: response.finalURL)
            } catch {
                throw LocalMpdProxyError.unsupportedManifest
            }
            guard !parsed.isDynamic else { throw LocalMpdProxyError.unsupportedManifest }
            let localResources = Self.makeHlsResources(
                manifest: parsed,
                dohSessionId: dohSessionId
            )
            guard localResources["master.m3u8"] != nil else {
                throw LocalMpdProxyError.unsupportedManifest
            }
            let rewritten = Self.rewriteManifest(
                data: response.body,
                manifestUrl: response.finalURL,
                proxyBaseURL: localBase,
                sessionId: dohSessionId
            )

            let sessionId = UUID().uuidString
                .replacingOccurrences(of: "-", with: "")
                .lowercased()

            var session = MpdSession()
            session.id = sessionId
            session.streamUrl = stream.url
            session.manifest = rewritten
            session.headers = stream.headers
            session.dohSessionId = dohSessionId
            session.resources = localResources

            let readyPort = try await ensureStarted()

            queue.sync {
                sessions[sessionId] = session
            }

            let resourceName = "master.m3u8"
            guard let url = URL(string: "http://127.0.0.1:\(readyPort)/mpd/\(sessionId)/\(resourceName)") else {
                unregister(sessionId: sessionId)
                throw LocalMpdProxyError.invalidStreamUrl
            }
            return url
        } catch {
            LocalDohHlsProxy.shared.unregister(sessionId: dohSessionId)
            throw error
        }
    }

    public func unregister(sessionId: String) {
        queue.async {
            if let session = self.sessions.removeValue(forKey: sessionId),
               let dohSessionId = session.dohSessionId {
                LocalDohHlsProxy.shared.unregister(sessionId: dohSessionId)
            }
        }
    }

    public func unregisterAll() {
        queue.async {
            let dohSessionIds = self.sessions.values.compactMap(\.dohSessionId)
            self.sessions.removeAll()
            dohSessionIds.forEach { LocalDohHlsProxy.shared.unregister(sessionId: $0) }
        }
    }

    public func ensureStarted() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            queue.async {
                if let listener = self.listener, listener.state == .ready, self.port != 0 {
                    continuation.resume(returning: self.port)
                    return
                }
                self.startWaiters.append(continuation)
                guard !self.starting else { return }
                self.starting = true
                self.startListenerLocked()
            }
        }
    }

    public func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            self.port = 0
            let dohSessionIds = self.sessions.values.compactMap(\.dohSessionId)
            self.sessions.removeAll()
            dohSessionIds.forEach { LocalDohHlsProxy.shared.unregister(sessionId: $0) }
        }
    }

    // MARK: - Listener

    private func startListenerLocked() {
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.includePeerToPeer = false

            let listener = try NWListener(using: parameters, on: .any)
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                self.queue.async {
                    switch state {
                    case .ready:
                        self.port = listener.port?.rawValue ?? 0
                        self.finishStartingLocked(error: nil)
                    case .failed(let error):
                        self.listener = nil
                        self.finishStartingLocked(
                            error: LocalMpdProxyError.listenerFailed(error.localizedDescription)
                        )
                    case .cancelled:
                        self.listener = nil
                        self.finishStartingLocked(error: LocalMpdProxyError.listenerCancelled)
                    default:
                        break
                    }
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            finishStartingLocked(
                error: LocalMpdProxyError.listenerFailed(error.localizedDescription)
            )
        }
    }

    private func finishStartingLocked(error: Error?) {
        starting = false
        let waiters = startWaiters
        startWaiters.removeAll()
        for waiter in waiters {
            if let error = error {
                waiter.resume(throwing: error)
            } else {
                waiter.resume(returning: port)
            }
        }
    }

    // MARK: - Connection handling

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled:
                connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveHttpRequest(on: connection, buffer: Data())
    }

    private func receiveHttpRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
            [weak self] data, _, isComplete, error in
            guard let self = self else { return }

            if let error = error {
                connection.cancel()
                _ = error
                return
            }

            var accumulated = buffer
            if let data = data, !data.isEmpty {
                accumulated.append(data)
            }

            if let headerEnd = Self.rangeOfHeaderEnd(in: accumulated) {
                let headerData = accumulated.subdata(in: 0..<headerEnd.lowerBound)
                let trailing = accumulated.subdata(in: headerEnd.upperBound..<accumulated.count)
                let header = String(decoding: headerData, as: UTF8.self)
                self.queue.async {
                    self.handleHttpHeader(header, on: connection, trailingBuffer: trailing)
                }
                return
            }

            if isComplete || accumulated.count > 64 * 1024 {
                connection.cancel()
                return
            }

            self.receiveHttpRequest(on: connection, buffer: accumulated)
        }
    }

    private func handleHttpHeader(
        _ header: String,
        on connection: NWConnection,
        trailingBuffer: Data
    ) {
        let lines = header.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            connection.cancel()
            return
        }

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            connection.cancel()
            return
        }

        let method = String(parts[0]).uppercased()
        let path = String(parts[1])
        let isHead = (method == "HEAD")
        guard method == "GET" || isHead else {
            sendRawResponse(
                on: connection,
                status: 405,
                contentType: "text/plain; charset=utf-8",
                body: Data("Method Not Allowed".utf8),
                isHead: false,
                closeAfter: true,
                trailingBuffer: trailingBuffer,
                extraHeaders: ["Allow": "GET, HEAD"]
            )
            return
        }

        var requestHeaders: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[line.startIndex..<colon])
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            let value = String(line[line.index(after: colon)...])
                .trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { requestHeaders[key] = value }
        }

        let rangeHeader = requestHeaders["range"]

        guard let sessionId = Self.sessionId(fromPath: path),
              let session = sessions[sessionId] else {
            deliver(
                result: (404, "text/plain; charset=utf-8", Data("Not Found".utf8)),
                rangeHeader: nil,
                isHead: isHead,
                on: connection,
                wantsClose: true,
                trailingBuffer: trailingBuffer
            )
            return
        }

        let resourceName = Self.resourceName(fromPath: path)
        let response: (status: Int, contentType: String, body: Data)
        if resourceName == "manifest.mpd" {
            response = (200, session.contentType, session.manifest)
        } else if let resource = session.resources[resourceName] {
            response = (200, resource.contentType, resource.body)
        } else {
            response = (404, "text/plain; charset=utf-8", Data("Not Found".utf8))
        }
        deliver(
            result: response,
            rangeHeader: response.status == 404 ? nil : rangeHeader,
            isHead: isHead,
            on: connection,
            wantsClose: true,
            trailingBuffer: trailingBuffer
        )
    }

    /// Trả response (đã áp Range nếu có) rồi đóng connection nếu cần.
    private func deliver(
        result: (status: Int, contentType: String, body: Data),
        rangeHeader: String?,
        isHead: Bool,
        on connection: NWConnection,
        wantsClose: Bool,
        trailingBuffer: Data
    ) {
        let total = result.body.count

        if let rangeHeader = rangeHeader,
           let range = Self.parseByteRange(rangeHeader, totalLength: total) {
            let slice = result.body.subdata(in: range)
            sendRawResponse(
                on: connection,
                status: 206,
                contentType: result.contentType,
                body: slice,
                isHead: isHead,
                closeAfter: wantsClose,
                trailingBuffer: trailingBuffer,
                extraHeaders: [
                    "Content-Range": "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(total)",
                    "Accept-Ranges": "bytes"
                ]
            )
            return
        }

        if rangeHeader != nil {
            sendRawResponse(
                on: connection,
                status: 416,
                contentType: result.contentType,
                body: Data(),
                isHead: isHead,
                closeAfter: wantsClose,
                trailingBuffer: trailingBuffer,
                extraHeaders: ["Content-Range": "bytes */\(total)", "Accept-Ranges": "bytes"]
            )
            return
        }

        sendRawResponse(
            on: connection,
            status: result.status,
            contentType: result.contentType,
            body: result.body,
            isHead: isHead,
            closeAfter: wantsClose,
            trailingBuffer: trailingBuffer,
            extraHeaders: ["Accept-Ranges": "bytes"]
        )
    }

    private func sendPacket(
        _ data: Data,
        on connection: NWConnection,
        closeAfter: Bool,
        trailingBuffer: Data
    ) {
        connection.send(
            content: data,
            contentContext: .defaultMessage,
            isComplete: false,
            completion: .contentProcessed { [weak self] error in
                guard let self = self else { return }
                if error != nil {
                    connection.cancel()
                    return
                }
                self.sendPacketFinal(
                    on: connection,
                    closeAfter: closeAfter,
                    trailingBuffer: trailingBuffer
                )
            }
        )
    }

    private func sendPacketFinal(
        on connection: NWConnection,
        closeAfter: Bool,
        trailingBuffer: Data
    ) {
        if closeAfter {
            connection.send(
                content: nil,
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { _ in
                    connection.cancel()
                }
            )
        } else if !trailingBuffer.isEmpty {
            connection.send(
                content: trailingBuffer,
                contentContext: .defaultMessage,
                isComplete: false,
                completion: .contentProcessed { _ in }
            )
        }
    }

    private func sendRawResponse(
        on connection: NWConnection,
        status: Int,
        contentType: String,
        body: Data,
        isHead: Bool,
        closeAfter: Bool,
        trailingBuffer: Data,
        extraHeaders: [String: String] = [:]
    ) {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 206: reason = "Partial Content"
        case 400: reason = "Bad Request"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 416: reason = "Range Not Satisfiable"
        case 502: reason = "Bad Gateway"
        case 503: reason = "Service Unavailable"
        case 504: reason = "Gateway Timeout"
        default: reason = "OK"
        }

        var header = "HTTP/1.1 \(status) \(reason)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: \(closeAfter ? "close" : "keep-alive")\r\n"
        header += "Cache-Control: no-store\r\n"
        for (key, value) in extraHeaders {
            header += "\(key): \(value)\r\n"
        }
        header += "\r\n"

        let headerData = Data(header.utf8)
        connection.send(
            content: headerData,
            contentContext: .defaultMessage,
            isComplete: false,
            completion: .contentProcessed { [weak self] error in
                guard let self = self, error == nil else {
                    connection.cancel()
                    return
                }
                if isHead || body.isEmpty {
                    self.sendPacketFinal(on: connection, closeAfter: closeAfter, trailingBuffer: trailingBuffer)
                } else {
                    self.sendBodyChunk(body, offset: 0, on: connection, closeAfter: closeAfter, trailingBuffer: trailingBuffer)
                }
            }
        )
    }

    /// Avoid copying an entire segment into a second response buffer. A player
    /// may request several large DASH resources at once; bounded writes keep
    /// peak memory predictable while preserving the advertised Content-Length.
    private func sendBodyChunk(
        _ body: Data,
        offset: Int,
        on connection: NWConnection,
        closeAfter: Bool,
        trailingBuffer: Data
    ) {
        guard offset < body.count else {
            sendPacketFinal(on: connection, closeAfter: closeAfter, trailingBuffer: trailingBuffer)
            return
        }
        let end = min(offset + 64 * 1024, body.count)
        let chunk = body.subdata(in: offset..<end)
        connection.send(
            content: chunk,
            contentContext: .defaultMessage,
            isComplete: false,
            completion: .contentProcessed { [weak self] error in
                guard let self = self, error == nil else {
                    connection.cancel()
                    return
                }
                self.sendBodyChunk(body, offset: end, on: connection, closeAfter: closeAfter, trailingBuffer: trailingBuffer)
            }
        )
    }

    // MARK: - Helpers

    /// Lấy session id từ path dạng /mpd/<sessionId>/manifest.mpd
    public static func sessionId(fromProxyUrl url: URL) -> String? {
        sessionId(fromPath: url.path)
    }

    static func sessionId(fromPath path: String) -> String? {
        let components = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard let index = components.firstIndex(of: "mpd"),
              components.count > index + 1 else { return nil }
        return components[index + 1]
    }

    private static func resourceName(fromPath path: String) -> String {
        let pathOnly = String(path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        let components = pathOnly.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let index = components.firstIndex(of: "mpd"), components.count > index + 2 else { return "" }
        return components.dropFirst(index + 2).joined(separator: "/")
    }

    /// "bytes=0-1023" -> 0..<1024
    public static func parseByteRange(_ header: String?, totalLength: Int) -> Range<Int>? {
        guard totalLength > 0,
              let header = header?.lowercased(),
              header.hasPrefix("bytes=") else { return nil }

        let spec = header.dropFirst("bytes=".count)
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }

        let startText = parts[0].trimmingCharacters(in: .whitespaces)
        let endText = parts[1].trimmingCharacters(in: .whitespaces)

        if startText.isEmpty, let suffix = Int(endText), suffix > 0 {
            let start = max(0, totalLength - suffix)
            return start..<totalLength
        }

        guard let start = Int(startText), start >= 0 else { return nil }
        var end = totalLength - 1
        if !endText.isEmpty {
            guard let parsedEnd = Int(endText), parsedEnd >= start else { return nil }
            end = min(parsedEnd, totalLength - 1)
        }
        guard start <= end, start < totalLength else { return nil }
        return start..<(end + 1)
    }

    private static func makeHlsResources(
        manifest: MpdManifest,
        dohSessionId: String
    ) -> [String: (contentType: String, body: Data)] {
        var resources: [String: (contentType: String, body: Data)] = [:]
        let videoTracks = manifest.videoTracks.filter(isSupportedHlsTrack)
        let audioTrack = manifest.audioTrack.flatMap { isSupportedHlsTrack($0) ? $0 : nil }
        guard !videoTracks.isEmpty || audioTrack != nil else { return resources }

        var master = ["#EXTM3U", "#EXT-X-VERSION:7"]
        if let audioTrack = audioTrack {
            let audioPath = "playlist/audio.m3u8"
            master.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Default\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(audioPath)\"")
            resources[audioPath] = makeMediaPlaylist(track: audioTrack, dohSessionId: dohSessionId)
        }

        if videoTracks.isEmpty, let audioTrack = audioTrack {
            let audioPath = "playlist/audio.m3u8"
            master.append("#EXT-X-STREAM-INF:BANDWIDTH=\(max(audioTrack.bandwidth, 64_000)),CODECS=\"\(hlsQuoted(audioTrack.codecs))\"")
            master.append(audioPath)
        } else {
            for (index, track) in videoTracks.enumerated() {
                let path = "playlist/video-\(index).m3u8"
                let bandwidth = max(track.bandwidth, 64_000)
                var attributes = ["BANDWIDTH=\(bandwidth)"]
                if track.width > 0, track.height > 0 {
                    attributes.append("RESOLUTION=\(track.width)x\(track.height)")
                }
                var codecs = track.codecs
                if let audioTrack = audioTrack, !audioTrack.codecs.isEmpty {
                    codecs = [track.codecs, audioTrack.codecs].filter { !$0.isEmpty }.joined(separator: ",")
                    attributes.append("AUDIO=\"audio\"")
                }
                if !codecs.isEmpty { attributes.append("CODECS=\"\(hlsQuoted(codecs))\"") }
                master.append("#EXT-X-STREAM-INF:\(attributes.joined(separator: ","))")
                master.append(path)
                resources[path] = makeMediaPlaylist(track: track, dohSessionId: dohSessionId)
            }
        }

        resources["master.m3u8"] = ("application/vnd.apple.mpegurl", Data((master.joined(separator: "\n") + "\n").utf8))
        return resources
    }

    private static func makeMediaPlaylist(
        track: MpdTrack,
        dohSessionId: String
    ) -> (contentType: String, body: Data) {
        let targetDuration = max(1, Int(ceil(track.segments.map(\.durationSeconds).max() ?? 4)))
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(targetDuration)",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-PLAYLIST-TYPE:VOD"
        ]

        if let initialization = track.initializationUrl,
           let local = LocalDohHlsProxy.shared.proxyURL(for: initialization.absoluteURL, sessionId: dohSessionId) {
            lines.append("#EXT-X-MAP:URI=\"\(local.absoluteString)\"")
        }

        for segment in track.segments {
            guard let local = LocalDohHlsProxy.shared.proxyURL(for: segment.mediaUrl.absoluteURL, sessionId: dohSessionId) else { continue }
            lines.append(String(format: "#EXTINF:%.3f,", max(segment.durationSeconds, 0.001)))
            lines.append(local.absoluteString)
        }
        lines.append("#EXT-X-ENDLIST")
        return ("application/vnd.apple.mpegurl", Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    private static func isSupportedHlsTrack(_ track: MpdTrack) -> Bool {
        guard !track.segments.isEmpty,
              track.segments.allSatisfy({
                  let scheme = $0.mediaUrl.scheme?.lowercased()
                  return (scheme == "http" || scheme == "https")
                      && $0.durationSeconds.isFinite
                      && $0.durationSeconds > 0
              }) else { return false }

        if let initialization = track.initializationUrl {
            let scheme = initialization.scheme?.lowercased()
            return scheme == "http" || scheme == "https"
        }

        // Fragmented MP4 segments cannot be decoded without their init segment.
        return !track.segments.contains {
            ["m4s", "mp4", "m4a"].contains($0.mediaUrl.pathExtension.lowercased())
        }
    }

    private static func hlsQuoted(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "")
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }

    private static func rangeOfHeaderEnd(in data: Data) -> Range<Data.Index>? {
        let marker = Data("\r\n\r\n".utf8)
        return data.range(of: marker)
    }

    /// Route all DASH relative resources through the same session as the MPD.
    /// A local BaseURL keeps SegmentTemplate substitutions (for example
    /// `$Number$`) visible to AVPlayer while the proxy resolves the CDN URL.
    static func rewriteManifest(
        data: Data,
        manifestUrl: URL,
        proxyBaseURL: URL,
        sessionId: String
    ) -> Data {
        guard var text = String(data: data, encoding: .utf8) else { return data }

        let basePattern = #"<BaseURL(?:\s[^>]*)?>(.*?)</BaseURL>"#
        if let regex = try? NSRegularExpression(pattern: basePattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let nsText = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)).reversed() {
                guard match.numberOfRanges > 1,
                      let whole = Range(match.range, in: text),
                      let valueRange = Range(match.range(at: 1), in: text) else { continue }
                let value = String(text[valueRange])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "&amp;", with: "&")
                guard let remoteBase = URL(string: value, relativeTo: manifestUrl)?.absoluteURL,
                      remoteBase.scheme == "http" || remoteBase.scheme == "https" else { continue }

                // Leave relative BaseURLs relative; they inherit the local root
                // BaseURL and preserve DASH's nested directory semantics.
                let isAbsolute = URL(string: value)?.scheme != nil || value.hasPrefix("//")
                guard isAbsolute,
                      let local = LocalDohHlsProxy.shared.proxyBaseURL(for: remoteBase, sessionId: sessionId) else { continue }
                let escaped = local.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
                text.replaceSubrange(whole, with: "<BaseURL>\(escaped)</BaseURL>")
            }
        }

        if let mpdStart = text.range(of: "<MPD", options: .caseInsensitive),
           let openTagEnd = text.range(of: ">", range: mpdStart) {
            // Root local base anchors all relative SegmentTemplate and
            // SegmentURL references without hiding their template tokens.
            text.replaceSubrange(openTagEnd.upperBound..<openTagEnd.upperBound,
                                 with: "<BaseURL>\(proxyBaseURL.absoluteString)</BaseURL>")
        }

        // Absolute SegmentURL/SegmentTemplate/Initialization references would
        // otherwise bypass the proxy and lose per-stream headers.
        let attributePattern = #"\b(media|initialization|sourceURL|index|href)=(['"])(.*?)\2"#
        if let regex = try? NSRegularExpression(pattern: attributePattern,
                                                options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let nsText = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)).reversed() {
                guard match.numberOfRanges > 3,
                      let valueRange = Range(match.range(at: 3), in: text) else { continue }
                let value = String(text[valueRange]).replacingOccurrences(of: "&amp;", with: "&")
                guard let absolute = URL(string: value, relativeTo: manifestUrl)?.absoluteURL,
                      absolute.scheme == "http" || absolute.scheme == "https",
                      (URL(string: value)?.scheme != nil || value.hasPrefix("//")) else { continue }

                let local: URL?
                if value.contains("$") {
                    let directory = absolute.deletingLastPathComponent()
                    if let base = LocalDohHlsProxy.shared.proxyBaseURL(for: directory, sessionId: sessionId) {
                        var target = base.appendingPathComponent(absolute.lastPathComponent)
                        if let query = URLComponents(url: absolute, resolvingAgainstBaseURL: false)?.percentEncodedQuery,
                           var components = URLComponents(url: target, resolvingAgainstBaseURL: false) {
                            components.percentEncodedQuery = query
                            target = components.url ?? target
                        }
                        local = target
                    } else { local = nil }
                } else {
                    local = LocalDohHlsProxy.shared.proxyURL(for: absolute, sessionId: sessionId)
                }
                guard let local else { continue }
                text.replaceSubrange(valueRange, with: local.absoluteString.replacingOccurrences(of: "&", with: "&amp;"))
            }
        }

        return Data(text.utf8)
    }
}
