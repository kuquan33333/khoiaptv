//
//  DohResolver.swift
//  Kienplayer (iOS 1.0.24)
//
//  Dựng lại từ __cstring:
//     https://1.1.1.1/dns-query?name=%@&type=A
//     https://1.0.0.1/dns-query?name=%@&type=A
//     https://8.8.8.8/resolve?name=%@&type=A
//     https://8.8.4.4/resolve?name=%@&type=A
//  Chữ ký: resolve(hostname:) async throws -> [String]
//           parseDnsJsonAnswers(Data) -> (ips: [String], ttl: Double)
//           parseIpv4(String) -> String?   /  isSinkholeIpv4(String) -> Bool
//           cachedLookup(for:now:) / cache / cacheLock / dohSession
//
//  Mục đích trong app gốc: khi ISP chặn DNS của domain phát sóng (Xoilac, Vebo…),
//  app tự phân giải bằng DNS-over-HTTPS rồi kết nối thẳng tới IP đó.
//

import Foundation

public final class DohResolver : @unchecked Sendable {

    public static let shared = DohResolver()

    private struct CacheEntry {
        let ips: [String]
        let expiresAt: Date
    }

    private let cacheLock = NSLock()
    private var cache: [String: CacheEntry] = [:]
    private struct Provider: Sendable {
        let ip: String
        let hostname: String
        let path: String
    }

    private let providers: [Provider] = [
        Provider(ip: "1.1.1.1", hostname: "cloudflare-dns.com", path: "/dns-query"),
        Provider(ip: "1.0.0.1", hostname: "cloudflare-dns.com", path: "/dns-query"),
        Provider(ip: "8.8.8.8", hostname: "dns.google", path: "/resolve"),
        Provider(ip: "8.8.4.4", hostname: "dns.google", path: "/resolve")
    ]

    public init() {
    }

    // MARK: - Public

    public func resolve(hostname: String) async throws -> [String] {
        if let hit = cachedLookup(for: hostname, now: Date()) { return hit }

        let dnsNameCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
        guard let encoded = hostname.addingPercentEncoding(withAllowedCharacters: dnsNameCharacters) else {
            throw URLError(.badURL)
        }
        let proxy = LocalDohHlsProxy.shared
        let resolved = await withTaskGroup(of: Data?.self, returning: (ips: [String], ttl: Double)?.self) { group in
            for provider in providers {
                let path = "\(provider.path)?name=\(encoded)&type=A"
                group.addTask {
                    await proxy.fetchDoHData(
                        resolverIP: provider.ip,
                        serverName: provider.hostname,
                        path: path
                    )
                }
            }

            for await data in group {
                guard let data else { continue }
                let parsed = parseDnsJsonAnswers(data)
                let usable = parsed.ips.filter { !isSinkholeIpv4($0) }
                guard !usable.isEmpty else { continue }
                group.cancelAll()
                return (usable, parsed.ttl)
            }
            return nil
        }

        guard let resolved else { throw URLError(.cannotFindHost) }
        let ttl = min(max(resolved.ttl, 1), 600)
        storeInCache(
            resolved.ips,
            for: hostname,
            expiresAt: Date().addingTimeInterval(ttl)
        )
        return resolved.ips
    }

    public func cachedLookup(for hostname: String, now: Date) -> [String]? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let entry = cache[hostname] else { return nil }
        if entry.expiresAt < now {
            cache.removeValue(forKey: hostname)
            return nil
        }
        return entry.ips
    }

    private func storeInCache(_ ips: [String], for hostname: String, expiresAt: Date) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        cache[hostname] = CacheEntry(ips: ips, expiresAt: expiresAt)
    }

    // MARK: - Parsing

    /// Đọc JSON chuẩn của DoH (Cloudflare: {"Answer":[{"data":"1.2.3.4"}...], "TTL": 60})
    public func parseDnsJsonAnswers(_ data: Data) -> (ips: [String], ttl: Double) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], 0)
        }
        var ttl: Double? = (root["TTL"] as? Double) ?? (root["TTL"] as? Int).map(Double.init)
        if let value = ttl, value <= 0 { ttl = nil }
        var ips: [String] = []
        if let answers = root["Answer"] as? [[String: Any]] {
            for answer in answers {
                // type 1 = A record
                if let type = answer["type"] as? Int, type != 1 { continue }
                if let ip = parseIpv4(answer["data"] as? String ?? "") { ips.append(ip) }
                let answerTTL = (answer["TTL"] as? Double) ?? (answer["TTL"] as? Int).map(Double.init)
                if let answerTTL, answerTTL > 0 {
                    ttl = min(ttl ?? answerTTL, answerTTL)
                }
            }
        }
        return (ips, ttl ?? 0)
    }

    public func parseIpv4(_ text: String) -> String? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ".")
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard let value = Int(part), (0...255).contains(value) else { return nil }
            octets.append(value)
        }
        return octets.map(String.init).joined(separator: ".")
    }

    /// 0.0.0.0 / 127.x / 10.x … là IP "sinkhole" do nhà mạng trả về khi chặn tên miền.
    public func isSinkholeIpv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return true }
        if parts[0] == 0 || parts[0] == 127 { return true }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        if parts[0] == 169 && parts[1] == 254 { return true }
        if parts[0] == 100 && (64...127).contains(parts[1]) { return true }
        if (224...255).contains(parts[0]) { return true }
        return false
    }
}

/// Kết quả một request HTTP đã đi qua DoH (giữ lại URL cuối sau redirect).
/// Metadata gốc: contentType: String, body: Data, finalURL: URL, statusCode: Int
public struct DohHttpResponse {
    public var contentType: String = ""
    public var body: Data = Data()
    public var finalURL: URL
    public var statusCode: Int = 0

    public init(contentType: String = "", body: Data = Data(), finalURL: URL, statusCode: Int = 0) {
        self.contentType = contentType
        self.body = body
        self.finalURL = finalURL
        self.statusCode = statusCode
    }
}
