//
//  LocalDohHlsProxy.swift
//  Kienplayer (iOS 1.0.24 / build 24)
//
//  Dựng lại theo metadata runtime:
//    LocalDohHlsProxy.shared
//    LocalDohHlsProxy.queue / listener / port / starting / startWaiters / sessions
//    register(streamUrl:headers:) async throws -> URL
//    unregister(sessionId:)
//    ensureStarted() async throws -> UInt16
//    serveRemote(targetURL:headers:sessionId:method:rangeHeader:) async -> RemoteProxyResponse
//    rewriteHlsPlaylist(_:baseURL:sessionId:) -> String
//    encodeTargetURL(_:) -> String
//    decodeTargetURL(_:) -> URL?
//    sessionId(fromProxyUrl:) -> String?
//    receiveHttpRequest / handleHttpHeader / deliver / sendPacket / sendRawResponse
//    parseByteRange(_:totalLength:)
//
//  Chức năng: nhiều CDN phim/IPTV chặn theo DNS hoặc yêu cầu Referer/Origin riêng.
//  AVPlayer không gửi được header tuỳ biến cho playlist con và segment.
//  Vì vậy app bọc HLS qua một HTTP server nội bộ:
//    - playlist .m3u8 được viết lại, mọi URI con trỏ về 127.0.0.1
//    - mỗi request con được proxy ra ngoài kèm header gốc
//    - nếu DNS thường chết -> resolve qua DoH (1.1.1.1 / 8.8.8.8) rồi nối theo IP
//

import Foundation
import Network
import Security

public struct RemoteProxyResponse {
    public var status: Int
    public var contentType: String
    public var body: Data
    public var finalURL: URL
    public var contentRange: String? = nil
    public var acceptsRanges: Bool = false
    public var redirectLocation: String? = nil

    public init(status: Int, contentType: String, body: Data, finalURL: URL,
                contentRange: String? = nil, acceptsRanges: Bool = false,
                redirectLocation: String? = nil) {
        self.status = status
        self.contentType = contentType
        self.body = body
        self.finalURL = finalURL
        self.contentRange = contentRange
        self.acceptsRanges = acceptsRanges
        self.redirectLocation = redirectLocation
    }
}

public enum LocalDohHlsProxyError: LocalizedError {
    case invalidStreamUrl
    case badResponse(Int)
    case listenerFailed(String)
    case listenerCancelled

    public var errorDescription: String? {
        switch self {
        case .invalidStreamUrl: return "URL stream không hợp lệ"
        case .badResponse(let code): return "Máy chủ trả về mã lỗi HTTP \(code)"
        case .listenerFailed(let reason): return "Không mở được proxy cục bộ: \(reason)"
        case .listenerCancelled: return "Proxy cục bộ đã bị đóng"
        }
    }
}

public final class LocalDohHlsProxy : NSObject, URLSessionTaskDelegate, @unchecked Sendable {

    public static let shared = LocalDohHlsProxy()

    private let queue = DispatchQueue(label: "com.kienplayer.localdohhlsproxy")
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var starting = false
    private var startWaiters: [CheckedContinuation<UInt16, Error>] = []
    private var sessions: [String: ProxySession] = [:]
    private var proxyTasks: [String: [UUID: Task<Void, Never>]] = [:]

    private let resolver = DohResolver()
    private let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        // Fail a stalled DNS/connection attempt promptly so the DoH path gets
        // a chance to run. The resource timeout remains long enough for video
        // segments that are actively delivering data.
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private override init() { super.init() }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var redirected = request
        let sourceHost = response.url?.host?.lowercased()
        let destinationHost = request.url?.host?.lowercased()
        let isCrossHostRedirect = sourceHost != nil && destinationHost != nil && sourceHost != destinationHost
        for (name, value) in task.currentRequest?.allHTTPHeaderFields
            ?? task.originalRequest?.allHTTPHeaderFields ?? [:] {
            let key = name.lowercased()
            guard key != "host", key != "content-length", key != "connection" else { continue }
            if isCrossHostRedirect && ["authorization", "proxy-authorization", "cookie"].contains(key) {
                continue
            }
            redirected.setValue(value, forHTTPHeaderField: name)
        }
        completionHandler(redirected)
    }

    // MARK: - Session

    struct ProxySession {
        var id: String = ""
        var streamUrl: URL? = nil
        var headers: [String: String] = [:]
        var createdAt: Date = Date()
    }

    // MARK: - Public API

    /// Đăng ký stream HLS, trả về URL cục bộ đã bọc proxy.
    public func register(
        streamUrl: URL,
        headers: [String: String]
    ) async throws -> URL {
        guard let scheme = streamUrl.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              streamUrl.host != nil else {
            throw LocalDohHlsProxyError.invalidStreamUrl
        }
        let readyPort = try await ensureStarted()

        let sessionId = UUID().uuidString
            .replacingOccurrences(of: "-", with: "")
            .lowercased()

        var proxySession = ProxySession()
        proxySession.id = sessionId
        proxySession.streamUrl = streamUrl
        proxySession.headers = headers

        queue.sync {
            sessions[sessionId] = proxySession
        }

        let encoded = Self.encodeTargetURL(streamUrl)
        guard let local = URL(string: "http://127.0.0.1:\(readyPort)/hls/\(sessionId)/\(encoded)") else {
            throw LocalDohHlsProxyError.invalidStreamUrl
        }
        return local
    }

    public func unregister(sessionId: String) {
        queue.async {
            self.sessions.removeValue(forKey: sessionId)
            if let tasks = self.proxyTasks.removeValue(forKey: sessionId) {
                tasks.values.forEach { $0.cancel() }
            }
        }
    }

    func proxyURL(for targetURL: URL, sessionId: String) -> URL? {
        let currentPort = queue.sync { port }
        guard currentPort != 0 else { return nil }
        let absoluteURL = targetURL.absoluteURL
        guard absoluteURL.scheme == "http" || absoluteURL.scheme == "https" else { return nil }
        return URL(string: "http://127.0.0.1:\(currentPort)/hls/\(sessionId)/\(Self.encodeTargetURL(absoluteURL))")
    }

    func proxyBaseURL(for baseURL: URL, sessionId: String) -> URL? {
        let currentPort = queue.sync { port }
        guard currentPort != 0 else { return nil }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        if !components.path.hasSuffix("/") { components.path += "/" }
        guard let directory = components.url else { return nil }
        return URL(string: "http://127.0.0.1:\(currentPort)/hls/\(sessionId)/b/\(Self.encodeTargetURL(directory))/")
    }

    public func unregisterAll() {
        queue.async {
            self.sessions.removeAll()
            let tasks = self.proxyTasks.values.flatMap { Array($0.values) }
            self.proxyTasks.removeAll()
            tasks.forEach { $0.cancel() }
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
            self.sessions.removeAll()
            let tasks = self.proxyTasks.values.flatMap { Array($0.values) }
            self.proxyTasks.removeAll()
            tasks.forEach { $0.cancel() }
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
                            error: LocalDohHlsProxyError.listenerFailed(error.localizedDescription)
                        )
                    case .cancelled:
                        self.listener = nil
                        self.finishStartingLocked(error: LocalDohHlsProxyError.listenerCancelled)
                    default:
                        break
                    }
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            finishStartingLocked(
                error: LocalDohHlsProxyError.listenerFailed(error.localizedDescription)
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

            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data = data, !data.isEmpty {
                accumulated.append(data)
            }

            if let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) {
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
            sendRawResponse(on: connection, status: 405,
                            contentType: "text/plain; charset=utf-8",
                            body: Data("Method Not Allowed".utf8), isHead: false,
                            closeAfter: true, trailingBuffer: trailingBuffer,
                            extraHeaders: ["Allow": "GET, HEAD"])
            return
        }

        var requestHeaders: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[line.startIndex..<colon])
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            let value = String(line.lineAfter(colon))
                .trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { requestHeaders[key] = value }
        }

        guard let parsed = Self.parsePath(path) else {
            deliver(
                result: RemoteProxyResponse(status: 404, contentType: "text/plain; charset=utf-8",
                                            body: Data("Not Found".utf8), finalURL: URL(fileURLWithPath: "/")),
                rangeHeader: nil,
                isHead: isHead,
                on: connection,
                wantsClose: true,
                trailingBuffer: trailingBuffer
            )
            return
        }

        let sessionId = parsed.sessionId
        let target = parsed.target

        guard let proxySession = sessions[sessionId] else {
            deliver(
                result: RemoteProxyResponse(status: 404, contentType: "text/plain; charset=utf-8",
                                            body: Data("Not Found".utf8), finalURL: URL(fileURLWithPath: "/")),
                rangeHeader: nil,
                isHead: isHead,
                on: connection,
                wantsClose: true,
                trailingBuffer: trailingBuffer
            )
            return
        }

        let rangeHeader = requestHeaders["range"]

        let requestID = UUID()
        let proxyTask = Task { [weak self] in
            guard let self = self else { return }
            var result = await self.serveRemote(
                targetURL: target,
                headers: proxySession.headers,
                sessionId: sessionId,
                method: method,
                rangeHeader: rangeHeader
            )

            guard !Task.isCancelled else {
                connection.cancel()
                self.queue.async { self.removeProxyTask(requestID, sessionId: sessionId) }
                return
            }

            // Playlist m3u8 -> viết lại toàn bộ URI con trỏ về proxy
            if method != "HEAD",
               let text = String(data: result.body, encoding: .utf8),
               (Self.isPlaylist(result.contentType, url: result.finalURL)
                || text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U")) {
                let rewritten = self.rewriteHlsPlaylist(
                    text,
                    baseURL: result.finalURL,
                    sessionId: sessionId
                )
                result.contentType = "application/vnd.apple.mpegurl"
                result.body = Data(rewritten.utf8)
            }

            self.queue.async {
                // unregister(sessionId:) can run after the task's cancellation
                // check but before this queue block. Do not deliver a stale
                // segment response to the player after a source switch/close.
                guard self.sessions[sessionId] != nil else {
                    self.removeProxyTask(requestID, sessionId: sessionId)
                    connection.cancel()
                    return
                }
                self.removeProxyTask(requestID, sessionId: sessionId)
                self.deliver(
                    result: result,
                    rangeHeader: rangeHeader,
                    isHead: isHead,
                    on: connection,
                    wantsClose: true,
                    trailingBuffer: trailingBuffer
                )
            }
        }
        proxyTasks[sessionId, default: [:]][requestID] = proxyTask
    }

    private func removeProxyTask(_ requestID: UUID, sessionId: String) {
        proxyTasks[sessionId]?.removeValue(forKey: requestID)
        if proxyTasks[sessionId]?.isEmpty == true {
            proxyTasks.removeValue(forKey: sessionId)
        }
    }

    /// Proxy một URL ra ngoài: thử trực tiếp, hỏng thì resolve DoH rồi nối theo IP.
    public func serveRemote(
        targetURL: URL,
        headers: [String: String],
        sessionId: String,
        method: String = "GET",
        rangeHeader: String? = nil
    ) async -> RemoteProxyResponse {
        if let direct = await fetch(targetURL, headers: headers,
                                    method: method, rangeHeader: rangeHeader) {
            return direct
        }
        guard !Task.isCancelled else {
            return RemoteProxyResponse(status: 503, contentType: "text/plain; charset=utf-8",
                                       body: Data("Request cancelled".utf8), finalURL: targetURL)
        }

        guard let host = targetURL.host,
              ["http", "https"].contains(targetURL.scheme?.lowercased() ?? "") else {
            return RemoteProxyResponse(status: 502, contentType: "text/plain; charset=utf-8",
                                       body: Data("Bad Gateway".utf8), finalURL: targetURL)
        }

        do {
            var redirectURL = targetURL
            var redirectMethod = method
            var redirectedHeaders = headers
            for _ in 0...5 {
                guard !Task.isCancelled else { break }
                guard let redirectHost = redirectURL.host else { break }
                let ips = try await resolver.resolve(hostname: redirectHost)
                var viaIp: RemoteProxyResponse?
                for ip in ips {
                    guard !Task.isCancelled else { break }
                    if let response = await fetchWithTLSHost(
                        redirectURL,
                        headers: redirectedHeaders,
                        ipAddress: ip,
                        method: redirectMethod,
                        rangeHeader: rangeHeader
                    ) {
                        viaIp = response
                        break
                    }
                }

                guard let response = viaIp else { break }
                if !(300..<400).contains(response.status), response.status != 304 {
                    return response
                }
                guard let location = responseLocation(from: response),
                      let nextURL = URL(string: location, relativeTo: redirectURL)?.absoluteURL else {
                    return response
                }
                if !sameOrigin(redirectURL, nextURL) {
                    redirectedHeaders = redirectedHeaders.filter {
                        !["authorization", "proxy-authorization", "cookie"].contains($0.key.lowercased())
                    }
                }
                redirectURL = nextURL
                if response.status == 303 { redirectMethod = "GET" }
            }
        } catch {
            // DoH cũng thất bại -> trả lỗi mạng cho AVPlayer tự retry
        }

        return RemoteProxyResponse(status: 502, contentType: "text/plain; charset=utf-8",
                                   body: Data("Bad Gateway".utf8), finalURL: targetURL)
    }

    private func fetch(
        _ url: URL,
        headers: [String: String],
        method: String,
        rangeHeader: String?
    ) async -> RemoteProxyResponse? {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 10
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        for (key, value) in headers {
            let lower = key.lowercased()
            if ["host", "content-length", "connection", "range"].contains(lower) { continue }
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let rangeHeader = rangeHeader {
            request.setValue(rangeHeader, forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  let finalURL = http.url else { return nil }
            let contentType = http.value(forHTTPHeaderField: "Content-Type")
                ?? Self.guessContentType(url: url)
            return RemoteProxyResponse(
                status: http.statusCode,
                contentType: contentType,
                body: data,
                finalURL: finalURL,
                contentRange: http.value(forHTTPHeaderField: "Content-Range"),
                acceptsRanges: http.value(forHTTPHeaderField: "Accept-Ranges") != nil || http.statusCode == 206,
                redirectLocation: http.value(forHTTPHeaderField: "Location")
            )
        } catch {
            return nil
        }
    }

    /// Connects to a DoH-resolved IP while preserving the original TLS SNI and
    /// certificate hostname. Replacing the URL host with the IP in URLSession
    /// breaks many CDNs because TLS is then negotiated for the IP address.
    private func fetchWithTLSHost(
        _ url: URL,
        headers: [String: String],
        ipAddress: String,
        method: String,
        rangeHeader: String?,
        timeout: TimeInterval = 20
    ) async -> RemoteProxyResponse? {
        guard let hostname = url.host,
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        let portValue = url.port ?? (scheme == "https" ? 443 : 80)
        guard
              (1...65535).contains(portValue),
              let port = NWEndpoint.Port(rawValue: UInt16(portValue)) else { return nil }

        let parameters: NWParameters
        if scheme == "https" {
            let tlsOptions = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tlsOptions.securityProtocolOptions, hostname)
            parameters = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        } else {
            parameters = .tcp
        }

        let connection = NWConnection(
            to: .hostPort(host: NWEndpoint.Host(ipAddress), port: port),
            using: parameters
        )
        let target = Self.httpRequestTarget(url)
        var hostHeader = hostname
        if let explicitPort = url.port,
           !((url.scheme?.lowercased() == "https" && explicitPort == 443)
             || (url.scheme?.lowercased() == "http" && explicitPort == 80)) {
            hostHeader += ":\(explicitPort)"
        }
        var requestLines = ["\(method) \(target) HTTP/1.1", "Host: \(hostHeader)", "Connection: close", "Accept-Encoding: identity"]
        var sentHeaders = Set(["host", "connection", "content-length", "transfer-encoding", "accept-encoding", "range"])
        for (key, value) in headers {
            let normalized = key.lowercased()
            guard !sentHeaders.contains(normalized), !value.contains("\r"), !value.contains("\n") else { continue }
            requestLines.append("\(key): \(value)")
            sentHeaders.insert(normalized)
        }
        if !sentHeaders.contains("user-agent") {
            requestLines.append("User-Agent: \(userAgent)")
        }
        if let rangeHeader = rangeHeader, !rangeHeader.contains("\r"), !rangeHeader.contains("\n") {
            requestLines.append("Range: \(rangeHeader)")
        }
        requestLines.append("")
        requestLines.append("")
        let requestData = Data(requestLines.joined(separator: "\r\n").utf8)

        let operation = DoHIPHTTPFetch(connection: connection, method: method, timeout: timeout)
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                operation.start(request: requestData) { parsed in
                    guard let parsed = parsed else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let contentType = parsed.headers["content-type"] ?? Self.guessContentType(url: url)
                    continuation.resume(returning: RemoteProxyResponse(
                        status: parsed.status,
                        contentType: contentType,
                        body: parsed.body,
                        finalURL: url,
                        contentRange: parsed.headers["content-range"],
                        acceptsRanges: parsed.headers["accept-ranges"] != nil || parsed.status == 206,
                        redirectLocation: parsed.headers["location"]
                    ))
                }
            }
        }, onCancel: {
            operation.cancel()
        })
    }

    /// Sends a DNS-over-HTTPS JSON query to a known resolver IP while using
    /// the resolver's hostname for SNI and certificate validation.
    func fetchDoHData(resolverIP: String, serverName: String, path: String) async -> Data? {
        guard let url = URL(string: "https://\(serverName)\(path)") else { return nil }
        let response = await fetchWithTLSHost(
            url,
            headers: ["Accept": "application/dns-json"],
            ipAddress: resolverIP,
            method: "GET",
            rangeHeader: nil,
            timeout: 5
        )
        guard let response = response, (200..<300).contains(response.status) else { return nil }
        return response.body
    }

    private func responseLocation(from response: RemoteProxyResponse) -> String? {
        response.redirectLocation
    }

    private func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        func effectivePort(_ url: URL) -> Int? {
            if let port = url.port { return port }
            switch url.scheme?.lowercased() {
            case "https": return 443
            case "http": return 80
            default: return nil
            }
        }
        return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && effectivePort(lhs) == effectivePort(rhs)
    }

    private static func httpRequestTarget(_ url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "/" }
        var target = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery, !query.isEmpty {
            target += "?\(query)"
        }
        return target
    }

    // MARK: - Playlist rewriting

    /// Viết lại playlist: URI tương đối -> tuyệt đối -> bọc qua proxy cục bộ.
    public func rewriteHlsPlaylist(
        _ text: String,
        baseURL: URL,
        sessionId: String
    ) -> String {
        let lines = text.components(separatedBy: "\n")
        var output: [String] = []
        output.reserveCapacity(lines.count)

        for rawLine in lines {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine

            if line.hasPrefix("#") {
                // #EXT-X-KEY / #EXT-X-MAP / #EXT-X-MEDIA ... URI="..."
                if line.contains("URI=\"") {
                    output.append(rewriteURIInTag(line, baseURL: baseURL, sessionId: sessionId))
                } else {
                    output.append(line)
                }
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                output.append(line)
                continue
            }

            guard let absolute = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL else {
                output.append(line)
                continue
            }
            guard absolute.scheme == "http" || absolute.scheme == "https" else {
                output.append(line)
                continue
            }

            output.append(proxyPath(for: absolute, sessionId: sessionId))
        }

        return output.joined(separator: "\n")
    }

    private func rewriteURIInTag(
        _ line: String,
        baseURL: URL,
        sessionId: String
    ) -> String {
        guard let uriRange = line.range(of: "URI=\"") else { return line }
        let searchStart = uriRange.upperBound
        guard let endQuote = line[searchStart...].firstIndex(of: "\"") else { return line }

        let uriText = String(line[searchStart..<endQuote])
        guard let absolute = URL(string: uriText, relativeTo: baseURL)?.absoluteURL else {
            return line
        }
        guard absolute.scheme == "http" || absolute.scheme == "https" else { return line }

        let proxied = proxyPath(for: absolute, sessionId: sessionId)
        var copy = line
        copy.replaceSubrange(searchStart..<endQuote, with: proxied)
        return copy
    }

    private func proxyPath(for absolute: URL, sessionId: String) -> String {
        let currentPort = queue.sync { port }
        return "http://127.0.0.1:\(currentPort)/hls/\(sessionId)/\(Self.encodeTargetURL(absolute))"
    }

    // MARK: - Encoding

    /// base64url không padding để nhét URL gốc vào path.
    public static func encodeTargetURL(_ url: URL) -> String {
        let data = Data(url.absoluteString.utf8)
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decodeTargetURL(_ text: String) -> URL? {
        var base64 = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64),
              let string = String(data: data, encoding: .utf8),
              let url = URL(string: string) else { return nil }
        return url
    }

    public static func sessionId(fromProxyUrl url: URL) -> String? {
        parsePath(url.path)?.sessionId
    }

    static func parsePath(_ path: String) -> (sessionId: String, target: URL)? {
        let pathAndQuery = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathOnly = String(pathAndQuery.first ?? "")
        let query = pathAndQuery.count > 1 ? String(pathAndQuery[1]) : ""
        let components = pathOnly
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard let index = components.firstIndex(of: "hls"),
              components.count > index + 2 else { return nil }
        let sessionId = components[index + 1]
        if components[index + 2] == "b", components.count > index + 3,
           let base = decodeTargetURL(components[index + 3]) {
            let suffix = components.dropFirst(index + 4).joined(separator: "/")
            let target = suffix.isEmpty ? base : (URL(string: suffix, relativeTo: base)?.absoluteURL ?? base)
            guard !query.isEmpty,
                  var targetComponents = URLComponents(url: target, resolvingAgainstBaseURL: false) else {
                return (sessionId, target)
            }
            targetComponents.percentEncodedQuery = query
            return (sessionId, targetComponents.url ?? target)
        }
        let encoded = components[(index + 2)...].joined(separator: "/")
        guard let target = decodeTargetURL(encoded) else { return nil }
        return (sessionId, target)
    }

    // MARK: - Response

    private func deliver(
        result: RemoteProxyResponse,
        rangeHeader: String?,
        isHead: Bool,
        on connection: NWConnection,
        wantsClose: Bool,
        trailingBuffer: Data
    ) {
        let total = result.body.count
        var response = result

        if let rangeHeader = rangeHeader, result.status == 200,
           let range = Self.parseByteRange(rangeHeader, totalLength: total) {
            response.body = result.body.subdata(in: range)
            response.status = 206
            response.contentRange = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(total)"
            response.acceptsRanges = true
        }

        if response.status == 206 {
            sendRawResponse(
                on: connection,
                status: response.status,
                contentType: response.contentType,
                body: response.body,
                isHead: isHead,
                closeAfter: wantsClose,
                trailingBuffer: trailingBuffer,
                extraHeaders: response.contentRange.map { ["Content-Range": $0, "Accept-Ranges": "bytes"] }
                    ?? ["Accept-Ranges": "bytes"]
            )
            return
        }

        if rangeHeader != nil, result.status == 200 {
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

        var responseHeaders: [String: String] = [:]
        if let contentRange = response.contentRange { responseHeaders["Content-Range"] = contentRange }
        if response.acceptsRanges { responseHeaders["Accept-Ranges"] = "bytes" }
        if let location = response.redirectLocation,
           !location.contains("\r"), !location.contains("\n") {
            responseHeaders["Location"] = location
        }
        sendRawResponse(
            on: connection,
            status: response.status,
            contentType: response.contentType,
            body: response.body,
            isHead: isHead,
            closeAfter: wantsClose,
            trailingBuffer: trailingBuffer,
            extraHeaders: responseHeaders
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
            completion: .contentProcessed { error in
                if error != nil {
                    connection.cancel()
                    return
                }
                if closeAfter {
                    connection.send(
                        content: nil,
                        contentContext: .finalMessage,
                        isComplete: true,
                        completion: .contentProcessed { _ in
                            connection.cancel()
                        }
                    )
                }
            }
        )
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
        case 301: reason = "Moved Permanently"
        case 302: reason = "Found"
        case 303: reason = "See Other"
        case 304: reason = "Not Modified"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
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
        header += "Access-Control-Allow-Origin: *\r\n"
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
                    self.finishResponse(on: connection, closeAfter: closeAfter, trailingBuffer: trailingBuffer)
                } else {
                    self.sendBodyChunk(body, offset: 0, on: connection, closeAfter: closeAfter, trailingBuffer: trailingBuffer)
                }
            }
        )
    }

    /// Send buffered media in small slices. Building one `header + segment`
    /// packet copied every complete segment and could spike memory when AVPlayer
    /// requested several high-bitrate segments concurrently.
    private func sendBodyChunk(
        _ body: Data,
        offset: Int,
        on connection: NWConnection,
        closeAfter: Bool,
        trailingBuffer: Data
    ) {
        guard offset < body.count else {
            finishResponse(on: connection, closeAfter: closeAfter, trailingBuffer: trailingBuffer)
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

    private func finishResponse(on connection: NWConnection, closeAfter: Bool, trailingBuffer: Data) {
        if closeAfter {
            connection.send(
                content: nil,
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { _ in connection.cancel() }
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

    // MARK: - Helpers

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

    static func isPlaylist(_ contentType: String, url: URL) -> Bool {
        if contentType.contains("mpegurl") { return true }
        return url.path.lowercased().hasSuffix(".m3u8")
    }

    static func guessContentType(url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "m3u8": return "application/vnd.apple.mpegurl"
        case "ts": return "video/mp2t"
        case "m4s", "mp4": return "video/mp4"
        case "mpd": return "application/dash+xml"
        case "key": return "application/octet-stream"
        default: return "application/octet-stream"
        }
    }
}

private struct DoHIPHTTPResponse {
    var status: Int
    var headers: [String: String]
    var body: Data
}

/// Minimal HTTP/1.1 client used only after normal DNS fails. Network.framework
/// connects to the resolved IP but keeps the original TLS server name, which
/// URLSession cannot do when its request URL contains the IP address.
private final class DoHIPHTTPFetch {
    private enum ParseState {
        case waiting
        case complete(DoHIPHTTPResponse)
        case invalid
    }

    private let connection: NWConnection
    private let method: String
    private let queue = DispatchQueue(label: "com.kienplayer.doh-ip-http")
    private var buffer = Data()
    private var isFinished = false
    private var completion: ((DoHIPHTTPResponse?) -> Void)?
    private var timeoutWorkItem: DispatchWorkItem?

    private let timeout: TimeInterval

    init(
        connection: NWConnection,
        method: String,
        timeout: TimeInterval
    ) {
        self.connection = connection
        self.method = method.uppercased()
        self.timeout = timeout
    }

    func start(request: Data, completion: @escaping (DoHIPHTTPResponse?) -> Void) {
        queue.async { [self] in
            guard !isFinished else {
                completion(nil)
                return
            }
            self.completion = completion
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .failed, .cancelled:
                    switch parse(isComplete: true) {
                    case .complete(let response): finish(response)
                    case .waiting, .invalid: finish(nil)
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            resetTimeout()
            connection.send(
                content: request,
                contentContext: .defaultMessage,
                isComplete: false,
                completion: .contentProcessed { [self] error in
                    if error != nil {
                        finish(nil)
                    } else {
                        receive()
                    }
                }
            )
        }
    }

    func cancel() {
        queue.async { [self] in finish(nil) }
    }

    private func receive() {
        guard !isFinished else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            resetTimeout()
            if error != nil {
                finish(nil)
                return
            }
            if let data = data, !data.isEmpty { buffer.append(data) }
            let state = parse(isComplete: isComplete)
            switch state {
            case .waiting:
                if isComplete { finish(nil) } else { receive() }
            case .complete(let response):
                finish(response)
            case .invalid:
                finish(nil)
            }
        }
    }

    private func parse(isComplete: Bool) -> ParseState {
        let delimiter = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: delimiter) else {
            return isComplete ? .invalid : .waiting
        }
        let headerData = buffer.subdata(in: 0..<headerEnd.lowerBound)
        let headerText = String(decoding: headerData, as: UTF8.self)
        let lines = headerText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else { return .invalid }
        let statusParts = statusLine.split(whereSeparator: { $0.isWhitespace })
        guard statusParts.count >= 2, let status = Int(statusParts[1]) else { return .invalid }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { headers[name] = value }
        }

        let bodyStart = headerEnd.upperBound
        if method == "HEAD" || status == 204 || status == 304 {
            return .complete(DoHIPHTTPResponse(status: status, headers: headers, body: Data()))
        }

        let rawBody = buffer.subdata(in: bodyStart..<buffer.endIndex)
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            if let decoded = Self.decodeChunked(rawBody) {
                return .complete(DoHIPHTTPResponse(status: status, headers: headers, body: decoded))
            }
            return isComplete ? .invalid : .waiting
        }

        if let rawLength = headers["content-length"], let length = Int(rawLength), length >= 0 {
            guard rawBody.count >= length else { return isComplete ? .invalid : .waiting }
            return .complete(DoHIPHTTPResponse(
                status: status,
                headers: headers,
                body: rawBody.prefix(length)
            ))
        }

        return isComplete
            ? .complete(DoHIPHTTPResponse(status: status, headers: headers, body: rawBody))
            : .waiting
    }

    private static func decodeChunked(_ data: Data) -> Data? {
        let crlf = Data("\r\n".utf8)
        var decoded = Data()
        var cursor = data.startIndex

        while cursor <= data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: cursor..<data.endIndex) else { return nil }
            let sizeLine = String(decoding: data[cursor..<lineEnd.lowerBound], as: UTF8.self)
            guard let sizeText = sizeLine.split(separator: ";", maxSplits: 1).first,
                  let chunkSize = Int(String(sizeText).trimmingCharacters(in: .whitespaces), radix: 16),
                  chunkSize >= 0 else { return nil }
            cursor = lineEnd.upperBound

            if chunkSize == 0 {
                if cursor + crlf.count <= data.endIndex,
                   data[cursor..<cursor + crlf.count].elementsEqual(crlf) {
                    return decoded
                }
                let trailersEnd = Data("\r\n\r\n".utf8)
                return data.range(of: trailersEnd, in: cursor..<data.endIndex) == nil ? nil : decoded
            }

            guard chunkSize <= data.distance(from: cursor, to: data.endIndex),
                  cursor + chunkSize + crlf.count <= data.endIndex else { return nil }
            let chunkEnd = cursor + chunkSize
            decoded.append(data.subdata(in: cursor..<chunkEnd))
            guard data[chunkEnd..<chunkEnd + crlf.count].elementsEqual(crlf) else { return nil }
            cursor = chunkEnd + crlf.count
        }
        return nil
    }

    private func finish(_ response: DoHIPHTTPResponse?) {
        guard !isFinished else { return }
        isFinished = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        let callback = completion
        completion = nil
        callback?(response)
    }

    /// Use an idle timeout instead of a whole-transfer timeout so large media
    /// segments can finish when the CDN continues to send data.
    private func resetTimeout() {
        guard !isFinished else { return }
        timeoutWorkItem?.cancel()
        let workItem = DispatchWorkItem { [self] in finish(nil) }
        timeoutWorkItem = workItem
        queue.asyncAfter(deadline: .now() + timeout, execute: workItem)
    }
}

private extension String {
    func lineAfter(_ index: String.Index) -> String {
        let next = self.index(after: index)
        guard next <= endIndex else { return "" }
        return String(self[next...])
    }
}
