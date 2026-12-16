//
//  PlaylistService.swift
//  Kienplayer (iOS 1.0.24)
//
//  Dựng lại từ:
//    - Chữ ký: fetchRemotePlaylist(from:) / fetchLiveXoilacPlaylist() /
//              parsePlaylist(from: Data) / parseM3UPlaylist(from: String) /
//              resolveStreams(for:activeDomain:) / regexAllMatches(pattern:in:group:)
//    - Hằng: defaultUserAgent, currentActiveDomain, sportDisplayNames
//    - Domain trong binary: https://xoilacvbd.tv , https://xoilacvba.tv
//    - Regex scrape Xoilac (lấy nguyên văn từ __cstring):
//        href=["'](/truc-tiep/[^"']+)["']
//        title=["']([^"']+)["']
//        aria-label=["']([^"']+)["']
//        \bgrid-match-([a-zA-Z0-9]+)\b
//        class="gmd-match-league"[^>]*>.*?<span[^>]*>(.*?)</span>
//        class="grid-match__date[^"]*"[^>]*>.*?<span>(.*?)</span>
//        <div class="team-name-group"[^>]*>\s*<p>(.*?)</p>
//        class=["'][^"']*team-logo[^"']*["'][^>]*src=["']([^"']+)["']
//        class="commentator"[^>]*>(.*?)</a>
//        var\s+list_stream\s*=\s*(\[.*?\]);
//        <a\b[^>]*\bdata-link="(\d+)"[^>]*>([\s\S]*?)</a>
//        var\s+urlStream\s*=\s*["']([^"']+)["']
//        \bdata-blv\s*=\s*(?:'([^']*)'|"([^"]*)")
//    - M3U: group-title="([^"]*)", tvg-logo="([^"]*)", #EXTM3U, #EXTINF
//    - Thông báo lỗi tiếng Việt giữ nguyên như bản gốc.
//

import Foundation

public enum PlaylistError: LocalizedError {
    case invalidURL
    case http(Int)
    case badJSON
    case missingGroups
    case notPlaylist
    case redirectLoop

    public var errorDescription: String? {
        switch self {
        case .invalidURL:   return "URL không hợp lệ: "
        case .http(let c):  return "Máy chủ trả về mã lỗi HTTP \(c)"
        case .badJSON:      return "JSON không đúng cấu trúc playlist: thiếu danh sách groups."
        case .missingGroups: return "JSON không đúng cấu trúc playlist: thiếu danh sách groups."
        case .notPlaylist:
            return "Không đọc được playlist. Hãy dùng URL trả về nội dung JSON playlist hoặc M3U, không phải trang web HTML."
        case .redirectLoop: return "Playlist chuyển hướng quá 10 lần"
        }
    }
}

public final class PlaylistService : @unchecked Sendable {

    public static let shared = PlaylistService()

    public static let defaultUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    public static let currentActiveDomain = "https://xoilacvbd.tv"
    // Match the Android app: R2 is the primary feed and Vercel is its fallback.

    /// Classify streams using explicit playlist metadata first. Untyped
    /// non-external URLs are probed as media by the native player; the
    /// manifest proxy distinguishes HLS from supported MPD after download.
    static func classifyPlayback(
        url: URL,
        declaredManifest: String?,
        isExternal: Bool
    ) -> (manifestType: String, isNativePlayable: Bool, isDirectHls: Bool, isMpd: Bool) {
        guard !isExternal else { return ("web", false, false, false) }

        let declared = (declaredManifest ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let path = url.path.lowercased()
        let isMpd = declared.contains("mpd") || declared.contains("dash") || path.hasSuffix(".mpd")
        if isMpd { return ("mpd", true, false, true) }

        let isHls = declared.contains("hls") || declared.contains("mpegurl") || path.hasSuffix(".m3u8")
        if isHls { return ("hls", true, true, false) }

        if ["mp4", "m4v", "mov", "ts", "m4s", "m4a", "aac", "mp3"].contains(url.pathExtension.lowercased()) {
            return ("file", true, false, false)
        }
        if declared.contains("web") || declared.contains("embed") || declared.contains("iframe") {
            return ("web", false, false, false)
        }
        return ("auto", true, false, false)
    }
    public static let defaultPlaylistURL = "https://pub-5ead3f4154b54b7d8fb7e59d5ce390d1.r2.dev/feed-3ccb7e91b69cd9d3.json"
    public static let fallbackPlaylistURL = "https://kienplayer.vercel.app/api/feed_722261547624"

    public static let sportDisplayNames: [String: String] = [
        "football": "⚽ Bóng Đá",
        "basketball": "🏀 Bóng Rổ",
        "tennis": "🎾 Quần Vợt",
        "volleyball": "🏐 Bóng Chuyền",
        "badminton": "🏸 Cầu Lông",
        "esports": "🎮 Esports (LOL / Dota / CSGO)"
    ]

    private let session: URLSession

    public init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.httpAdditionalHeaders = ["User-Agent": Self.defaultUserAgent]
        session = URLSession(configuration: cfg)
    }

    // MARK: - Tải playlist

    public func fetchRemotePlaylist(from urlString: String) async throws -> Playlist {
        guard let url = URL(string: urlString) else { throw PlaylistError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...399).contains(http.statusCode) {
            throw PlaylistError.http(http.statusCode)
        }
        return try parsePlaylist(from: data)
    }

    /// Feed tổng hợp của app chứa danh sách nhà cung cấp thể thao và truyền hình.
    public func fetchDefaultPlaylist() async throws -> Playlist {
        var lastError: Error = PlaylistError.invalidURL
        for url in [Self.defaultPlaylistURL, Self.fallbackPlaylistURL] {
            do {
                return try await fetchRemotePlaylist(from: url)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Tự nhận diện JSON playlist hoặc M3U.
    public func parsePlaylist(from data: Data) throws -> Playlist {
        if let text = String(data: data, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("#EXTM3U") {
                return parseM3UPlaylist(from: text)
            }
            if trimmed.hasPrefix("{") {
                return try parseJSONPlaylist(from: data)
            }
        }
        throw PlaylistError.notPlaylist
    }

    // MARK: - JSON playlist (định dạng "xciptv"/"iptv-org" kiểu Kienplayer)

    private func parseJSONPlaylist(from data: Data) throws -> Playlist {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlaylistError.badJSON
        }
        let hasGroups = root["groups"] is [[String: Any]]
        let hasProviders = (root["providers"] as? [[String: Any]])?.isEmpty == false
        guard hasGroups || hasProviders else {
            throw PlaylistError.missingGroups
        }

        return decodePlaylist(root)
    }

    private func decodePlaylist(_ root: [String: Any]) -> Playlist {
        let groupsRaw = root["groups"] as? [[String: Any]] ?? []
        let isTelevisionProvider = (root["id"] as? String) == "m3u-playlist"
            || ((root["name"] as? String)?.localizedCaseInsensitiveContains("truyền hình") ?? false)

        var playlist = Playlist()
        playlist.id = (root["id"] as? String) ?? UUID().uuidString
        playlist.name = (root["name"] as? String) ?? "Playlist"
        playlist.color = root["color"] as? String
        playlist.description = root["description"] as? String
        playlist.crawlStatus = root["crawl_status"] as? String
        playlist.url = root["url"] as? String
        playlist.image = decodeImage(root["image"])
        playlist.notice = decodeNotice(root["notice"])
        playlist.option = decodeOption(root["option"])

        var groups: [GroupItem] = []
        for groupRaw in groupsRaw {
            var group = GroupItem()
            group.id = (groupRaw["id"] as? String) ?? UUID().uuidString
            group.name = (groupRaw["name"] as? String) ?? ""
            group.display = groupRaw["display"] as? String
            group.gridNumber = groupRaw["grid_number"] as? Int
            group.isHorizontal = (groupRaw["is_horizontal"] as? Bool) ?? false

            if let channelsRaw = groupRaw["channels"] as? [[String: Any]] {
                group.channels = channelsRaw.compactMap { raw in
                    guard var channel = decodeChannel(raw) else { return nil }
                    if isTelevisionProvider { channel.isTvChannel = true }
                    return channel
                }
            }
            if let subGroups = groupRaw["groups"] as? [[String: Any]] {
                group.groups = subGroups.map { raw in
                    var sub = SubGroupItem()
                    sub.id = (raw["id"] as? String) ?? UUID().uuidString
                    sub.name = (raw["name"] as? String) ?? ""
                    sub.display = raw["display"] as? String
                    sub.providerUrl = raw["provider_url"] as? String
                    sub.image = decodeImage(raw["image"])
                    sub.remoteData = decodeRemoteData(raw["remote_data"])
                    return sub
                }
            }
            groups.append(group)
        }
        playlist.groups = groups
        playlist.allChannels = groups.flatMap { $0.channels ?? [] }
        if let providersRaw = root["providers"] as? [[String: Any]] {
            playlist.providers = providersRaw.map { decodePlaylist($0) }
        }
        return playlist
    }

    // MARK: - M3U

    public func parseM3UPlaylist(from text: String) -> Playlist {
        var playlist = Playlist()
        playlist.id = UUID().uuidString
        playlist.name = "Playlist M3U"

        var channels: [Channel] = []
        var currentGroup = "Kênh Thể Thao"

        let lines = text.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#EXTINF") {
                let title = regexAllMatches(pattern: ",([^,]*)$", in: trimmed, group: 1).first ?? "Kênh"
                let logo = regexAllMatches(pattern: "tvg-logo=\"([^\"]*)\"", in: trimmed, group: 1).first
                let group = regexAllMatches(pattern: "group-title=\"([^\"]*)\"", in: trimmed, group: 1).first
                if let group, !group.isEmpty { currentGroup = group }

                var channel = Channel()
                channel.id = UUID().uuidString
                channel.name = title
                channel.type = "tv"
                channel.isTvChannel = true
                channel.detectedSport = ""
                channel.isMatchLive = false
                if let logo, !logo.isEmpty {
                    var image = ImageInfo()
                    image.url = logo
                    channel.image = image
                }
                channel.allStreams = []
                channels.append(channel)
            } else if !trimmed.isEmpty, !trimmed.hasPrefix("#"), trimmed.hasPrefix("http") {
                guard var last = channels.popLast() else { continue }
                let item = StreamItem.make(id: "1", name: "Nguồn 1", url: trimmed)
                last.sources = [Source.make(id: "1", name: currentGroup, streams: [item])]
                last.allStreams = [PlayableStream.makeHLS(url: trimmed, title: last.name)]
                channels.append(last)
            }
        }

        var group = GroupItem()
        group.id = UUID().uuidString
        group.name = "Danh Sách Kênh"
        group.channels = channels
        group.isHorizontal = true
        playlist.groups = [group]
        playlist.allChannels = channels
        return playlist
    }

    // MARK: - Xoilac live

    public func fetchLiveXoilacPlaylist() async throws -> Playlist {
        let domains = ["https://xoilacvbd.tv", "https://xoilacvba.tv"]
        var lastError: Error = PlaylistError.invalidURL

        for domain in domains {
            guard let url = URL(string: domain) else { continue }
            do {
                var request = URLRequest(url: url)
                request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
                let (data, _) = try await session.data(for: request)
                guard let html = String(data: data, encoding: .utf8) else { continue }
                let playlist = parseXoilacHTML(html, activeDomain: domain)
                if !playlist.allChannels.isEmpty { return playlist }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    public func parseXoilacHTML(_ html: String, activeDomain: String) -> Playlist {
        var matches: [Channel] = []
        let nsHTML = html as NSString
        let hrefRegex = try? NSRegularExpression(pattern: "href=[\"'](/truc-tiep/[^\"']+)[\"']", options: [.caseInsensitive])
        let hrefMatches = hrefRegex?.matches(in: html, range: NSRange(location: 0, length: nsHTML.length)) ?? []
        let anchorRegex = try? NSRegularExpression(pattern: "<a\\b[^>]*>", options: [.caseInsensitive])
        let anchorMatches = anchorRegex?.matches(in: html, range: NSRange(location: 0, length: nsHTML.length)) ?? []

        for (index, hrefMatch) in hrefMatches.enumerated() {
            guard hrefMatch.numberOfRanges > 1 else { continue }
            let hrefRange = hrefMatch.range(at: 1)
            let href = nsHTML.substring(with: hrefRange)
            let cardEnd = index + 1 < hrefMatches.count ? hrefMatches[index + 1].range.location : nsHTML.length
            let anchor = anchorMatches.last(where: {
                $0.range.location <= hrefMatch.range.location && NSMaxRange($0.range) >= NSMaxRange(hrefMatch.range)
            })
            let fragmentStart = anchor?.range.location ?? hrefMatch.range.location
            let fragment = nsHTML.substring(with: NSRange(location: fragmentStart, length: max(0, cardEnd - fragmentStart)))
            let openingTag = anchor.map { nsHTML.substring(with: $0.range) } ?? ""

            let title = regexAllMatches(pattern: "(?:title|aria-label)=[\"']([^\"']+)[\"']", in: openingTag, group: 1)
                .first
            let league = regexAllMatches(
                pattern: "class=[\"'][^\"']*gmd-match-league[^\"']*[\"'][^>]*>.*?<span[^>]*>(.*?)</span>",
                in: fragment,
                group: 1
            ).first.map(Self.plainText(fromHTML:))
            let time = regexAllMatches(
                pattern: "class=[\"'][^\"']*grid-match__date[^\"']*[\"'][^>]*>.*?<span[^>]*>(.*?)</span>",
                in: fragment,
                group: 1
            ).first.map(Self.plainText(fromHTML:))
            let teams = regexAllMatches(
                pattern: "<div class=[\"'][^\"']*team-name-group[^\"']*[\"'][^>]*>\\s*<p[^>]*>(.*?)</p>",
                in: fragment,
                group: 1
            ).map(Self.plainText(fromHTML:))
            let logos = regexAllMatches(
                pattern: "class=[\"'][^\"']*team-logo[^\"']*[\"'][^>]*src=[\"']([^\"']+)[\"']",
                in: fragment,
                group: 1
            )
            let commentator = regexAllMatches(
                pattern: "class=[\"'][^\"']*commentator[^\"']*[\"'][^>]*>(.*?)</a>",
                in: fragment,
                group: 1
            ).first.map(Self.plainText(fromHTML:))
            let dateTime = regexAllMatches(
                pattern: "(\\d{1,2}:\\d{2}\\s*[-–]?\\s*\\d{1,2}[/-]\\d{1,2}(?:[/-]\\d{2,4})?)",
                in: fragment,
                group: 1
            ).first
            let classNames = regexAllMatches(pattern: "class=[\"']([^\"']+)[\"']", in: fragment, group: 1)
                .joined(separator: " ")
                .lowercased()
            let statusText = Self.plainText(fromHTML: fragment).lowercased()
            let explicitLiveState = classNames.contains("match-live")
                || classNames.contains("live-match")
                || classNames.contains("grid-match-live")
                || classNames.contains("status-live")
                || classNames.contains("is-live")
                || regexAllMatches(
                    pattern: "data-(?:live|status)=[\"'](?:true|1|live|playing)[\"']",
                    in: openingTag + fragment,
                    group: 0
                ).isEmpty == false

            var channel = Channel()
            channel.id = href
            channel.href = href.hasPrefix("http") ? href : activeDomain + href
            channel.name = title.map(Self.plainText(fromHTML:)) ?? "Trận đấu"
            channel.type = "match"
            channel.isTvChannel = false
            channel.isMatchLive = explicitLiveState || statusText.contains("đang phát trực tiếp")
            if let league, !league.isEmpty { channel.subtitle = league }
            if let time, !time.isEmpty { channel.matchTime = time }
            if teams.count >= 2 {
                channel.homeTeam = teams[0]
                channel.awayTeam = teams[1]
            }
            if logos.count >= 2 {
                channel.homeLogo = Self.absoluteAssetURL(logos[0], activeDomain: activeDomain)
                channel.awayLogo = Self.absoluteAssetURL(logos[1], activeDomain: activeDomain)
            }
            if let commentator, !commentator.isEmpty {
                var badge = LabelInfo()
                badge.text = commentator
                badge.color = "#E53935"
                badge.textColor = "#FFFFFF"
                channel.commentatorBadge = badge
            }
            channel.displayMatchTime = dateTime
            channel.detectedSport = Self.detectSport(from: "\(channel.name) \(channel.subtitle ?? "")")
            if channel.name == "Trận đấu", let homeTeam = channel.homeTeam, let awayTeam = channel.awayTeam {
                channel.name = "\(homeTeam) vs \(awayTeam)"
            }
            channel.allStreams = []
            matches.append(channel)
        }

        var playlist = Playlist()
        playlist.id = "xoilac-live"
        playlist.name = "Kênh Thể Thao"
        playlist.url = activeDomain
        var matchGroup = GroupItem()
        matchGroup.id = "matches"
        matchGroup.name = "Lịch thi đấu"
        matchGroup.channels = matches
        playlist.groups = [matchGroup]
        playlist.allChannels = matches
        return playlist
    }

    private static func absoluteAssetURL(_ rawURL: String, activeDomain: String) -> String {
        let value = rawURL.replacingOccurrences(of: "&amp;", with: "&")
        guard let url = URL(string: value, relativeTo: URL(string: activeDomain))?.absoluteURL else { return value }
        return url.absoluteString
    }

    /// Lấy link stream từ trang chi tiết trận đấu.
    public func resolveStreams(for matchURL: String, activeDomain: String) async -> [StreamItem] {
        guard let url = URL(string: matchURL) else { return [] }
        do {
            var request = URLRequest(url: url)
            request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
            let (data, _) = try await session.data(for: request)
            guard let html = String(data: data, encoding: .utf8) else { return [] }
            let pageHeaders = headersForResolvedStreams(from: url)
            return parseStreamItems(html: html, activeDomain: activeDomain).map { item in
                var resolved = item
                guard var remote = resolved.remoteData else { return resolved }
                var headers = remote.headers ?? [:]
                for (name, value) in pageHeaders where !headers.keys.contains(where: {
                    $0.caseInsensitiveCompare(name) == .orderedSame
                }) {
                    headers[name] = value
                }
                remote.headers = headers
                resolved.remoteData = remote
                return resolved
            }
        } catch {
            return []
        }
    }

    private func headersForResolvedStreams(from pageURL: URL) -> [String: String] {
        var headers = ["User-Agent": Self.defaultUserAgent, "Referer": pageURL.absoluteString]
        guard var components = URLComponents(url: pageURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme, let host = components.host else { return headers }
        components.path = ""
        components.query = nil
        components.fragment = nil
        if let origin = components.url?.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) {
            headers["Origin"] = origin.isEmpty ? "\(scheme)://\(host)" : origin
        }
        return headers
    }

    public func parseStreamItems(html: String, activeDomain: String) -> [StreamItem] {
        var items: [StreamItem] = []
        let linkBodies = regexAllMatches(
            pattern: "<a\\b[^>]*\\bdata-link=[\"'][^\"']+[\"'][^>]*>([\\s\\S]*?)</a>",
            in: html,
            group: 1
        )
        let linkTitles = linkBodies.map(Self.plainText(fromHTML:))
        let blvTitles = regexAllMatches(pattern: "\\bdata-blv\\s*=\\s*'([^']*)'", in: html, group: 1)
            + regexAllMatches(pattern: "\\bdata-blv\\s*=\\s*\"([^\"]*)\"", in: html, group: 1)
        let sourceTitles = linkTitles.isEmpty ? blvTitles : linkTitles

        // Cách 1: var urlStream = "..."
        let direct = regexAllMatches(pattern: "var\\s+urlStream\\s*=\\s*[\"']([^\"']+)[\"']", in: html, group: 1)
        for (index, url) in direct.enumerated() {
            guard let normalizedURL = normalizedStreamURL(url, activeDomain: activeDomain) else { continue }
            var item = StreamItem()
            item.id = "\(index + 1)"
            item.name = index < sourceTitles.count && !sourceTitles[index].isEmpty
                ? sourceTitles[index]
                : "Server \(index + 1)"
            var remote = RemoteData()
            remote.url = normalizedURL
            remote.manifestType = inferredManifestType(for: normalizedURL)
            item.remoteData = remote
            items.append(item)
        }

        // Cách 2: data-link + list_stream
        let listStreams = regexAllMatches(pattern: "var\\s+list_stream\\s*=\\s*(\\[.*?\\]);", in: html, group: 1)
        for (i, json) in listStreams.enumerated() {
            let parsed = json.data(using: .utf8)
                .flatMap { try? JSONSerialization.jsonObject(with: $0) }
            if let entries = parsed as? [[String: Any]] {
                for (j, entry) in entries.enumerated() {
                    let possibleKeys = ["url", "link", "src", "file", "embed", "source", "urlStream"]
                    guard let url = possibleKeys.compactMap({ entry[$0] as? String }).first(where: { !$0.isEmpty }),
                          let normalizedURL = normalizedStreamURL(url, activeDomain: activeDomain) else { continue }
                    let possibleNames = ["name", "title", "blv", "commentator", "server"]
                    let name = possibleNames.compactMap { entry[$0] as? String }.first(where: { !$0.isEmpty })
                    var item = StreamItem()
                    item.id = "\(i + 1)-\(j + 1)"
                    item.name = name ?? (j < sourceTitles.count && !sourceTitles[j].isEmpty ? sourceTitles[j] : "Server \(j + 1)")
                    var remote = RemoteData()
                    remote.url = normalizedURL
                    remote.manifestType = inferredManifestType(for: normalizedURL)
                    item.remoteData = remote
                    items.append(item)
                }
            } else {
                // Some provider pages encode list_stream as a JavaScript array
                // of strings (single quotes are not valid JSON). Only accept
                // actual URL values found inside that array.
                let rawURLs = regexAllMatches(
                    pattern: "[\"']((?:https?:)?//[^\"']+|/[^\"']+)[\"']",
                    in: json,
                    group: 1
                )
                for (j, url) in rawURLs.enumerated() {
                    guard let normalizedURL = normalizedStreamURL(url, activeDomain: activeDomain) else { continue }
                    var item = StreamItem()
                    item.id = "\(i + 1)-\(j + 1)"
                    item.name = j < sourceTitles.count && !sourceTitles[j].isEmpty
                        ? sourceTitles[j]
                        : "Server \(j + 1)"
                    var remote = RemoteData()
                    remote.url = normalizedURL
                    remote.manifestType = inferredManifestType(for: normalizedURL)
                    item.remoteData = remote
                    items.append(item)
                }
            }
        }

        // Cách 3: quét mọi URL có chanel/channel/embed/type
        if items.isEmpty {
            let generic = regexAllMatches(
                pattern: "https?://[^\"'\\s]+(?:chanel|channel|embed|type)[^\"'\\s]*", in: html, group: 0)
            for (index, url) in generic.enumerated() {
                guard let normalizedURL = normalizedStreamURL(url, activeDomain: activeDomain) else { continue }
                var item = StreamItem()
                item.id = "\(index + 1)"
                item.name = "Server \(index + 1)"
                var remote = RemoteData()
                remote.url = normalizedURL
                remote.manifestType = normalizedURL.localizedCaseInsensitiveContains(".mpd") ? "mpd" : "hls"
                item.remoteData = remote
                items.append(item)
            }
        }
        var seenURLs = Set<String>()
        return items.filter { item in
            guard let rawURL = item.remoteData?.url else { return false }
            return seenURLs.insert(rawURL).inserted
        }
    }

    private static func plainText(fromHTML html: String) -> String {
        let withoutTags = html.replacingOccurrences(
            of: "</?[^>]+>",
            with: " ",
            options: .regularExpression
        )
        return withoutTags
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private func normalizedStreamURL(_ rawURL: String, activeDomain: String) -> String? {
        let value = rawURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "&amp;", with: "&")
        guard !value.isEmpty else { return nil }
        let directURL = URL(string: value)
        let resolvedURL = directURL?.scheme == "http" || directURL?.scheme == "https"
            ? directURL
            : URL(string: value, relativeTo: URL(string: activeDomain))?.absoluteURL
        guard let resolvedURL,
              ["http", "https"].contains(resolvedURL.scheme?.lowercased() ?? "") else { return nil }
        return resolvedURL.absoluteString
    }

    /// Do not label every scraped URL as HLS: provider pages frequently place
    /// iframe URLs in `urlStream`/`list_stream`, while tokenized media URLs may
    /// have no `.m3u8` suffix. Keep unknown media as `auto` so the real player
    /// can inspect its response type through the proxy, and route obvious page
    /// URLs to WKWebView.
    private func inferredManifestType(for rawURL: String) -> String {
        guard let url = URL(string: rawURL) else { return "auto" }
        let path = url.path.lowercased()
        let pageExtensions: Set<String> = ["html", "htm"]
        if pageExtensions.contains(url.pathExtension.lowercased()) { return "web" }

        let pagePathComponents = Set(path.split(separator: "/").map(String.init))
        if !pagePathComponents.isDisjoint(with: ["embed", "player", "watch"]) { return "web" }

        return Self.classifyPlayback(url: url, declaredManifest: nil, isExternal: false).manifestType
    }

    // MARK: - Helpers

    public func regexAllMatches(pattern: String, in text: String, group: Int) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard group < match.numberOfRanges, let r = Range(match.range(at: group), in: text) else { return nil }
            return String(text[r])
        }
    }

    private static func detectSport(from name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("lol") || lower.contains("dota") || lower.contains("csgo") { return "esports" }
        if lower.contains("bóng rổ") || lower.contains("basketball") || lower.contains("nba") || lower.contains("wnba") { return "basketball" }
        if lower.contains("tennis") || lower.contains("quần vợt") { return "tennis" }
        if lower.contains("volley") || lower.contains("bóng chuyền") { return "volleyball" }
        if lower.contains("badminton") || lower.contains("cầu lông") || lower.contains("bwf") { return "badminton" }
        if lower.contains("football") || lower.contains("soccer") || lower.contains("bóng đá") || lower.contains("futbol") { return "football" }
        return ""
    }

    private func decodeImage(_ any: Any?) -> ImageInfo? {
        guard let dict = any as? [String: Any], let url = dict["url"] as? String else { return nil }
        var image = ImageInfo()
        image.url = url
        image.display = dict["display"] as? String
        image.shape = dict["shape"] as? String
        image.width = dict["width"] as? Int
        image.height = dict["height"] as? Int
        return image
    }

    private func decodeNotice(_ any: Any?) -> NoticeInfo? {
        guard let dict = any as? [String: Any] else { return nil }
        var notice = NoticeInfo()
        notice.id = dict["id"] as? String
        notice.link = dict["link"] as? String
        notice.icon = dict["icon"] as? String
        notice.closeable = dict["closeable"] as? Bool
        return notice
    }

    private func decodeOption(_ any: Any?) -> OptionInfo? {
        guard let dict = any as? [String: Any] else { return nil }
        var option = OptionInfo()
        option.saveHistory = dict["save_history"] as? Bool
        option.saveSearchHistory = dict["save_search_history"] as? Bool
        option.saveWishlist = dict["save_wishlist"] as? Bool
        return option
    }

    public func decodeRemoteData(
        _ any: Any?,
        fallbackHeaders: [String: String]? = nil
    ) -> RemoteData? {
        guard let dict = any as? [String: Any],
              let rawURL = dict["url"] as? String else { return nil }
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isHTTPURL(url) else { return nil }
        var remote = RemoteData()
        remote.url = url
        let suppliedHeaders = (dict["headers"] as? [String: String]) ?? fallbackHeaders ?? [:]
        remote.headers = suppliedHeaders.filter { key, value in
            !key.contains("\r") && !key.contains("\n")
                && !value.contains("\r") && !value.contains("\n")
        }
        remote.external = dict["external"] as? Bool
        let kodiProperties = dict["kodi_properties"] as? [String: String] ?? [:]
        remote.kodiProperties = kodiProperties

        let declaredManifest = (dict["manifest_type"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let kodiManifest = kodiProperties["inputstream.adaptive.manifest_type"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        remote.manifestType = (declaredManifest?.isEmpty == false ? declaredManifest : nil)
            ?? (kodiManifest?.isEmpty == false ? kodiManifest : nil)

        let drmDict = dict["drm"] as? [String: Any]
        let rawType = firstNonEmpty([
            drmDict?["type"] as? String,
            kodiProperties["inputstream.adaptive.license_type"]
        ]) ?? ""
        let resolvedLicenseKey = firstNonEmpty([
            drmDict?["license_key"] as? String,
            kodiProperties["inputstream.adaptive.license_key"]
        ]) ?? ""
        let hasKodiDRMFlag = kodiProperties["inputstream.adaptive.drm"] != nil
        if !rawType.isEmpty || !resolvedLicenseKey.isEmpty || hasKodiDRMFlag {
            var drm = DrmInfo()
            drm.type = rawType.lowercased() == "org.w3.clearkey" ? "clearkey" : rawType.lowercased()
            drm.licenseKey = resolvedLicenseKey
            if rawType.isEmpty && resolvedLicenseKey.isEmpty { drm.type = "unsupported" }
            remote.drm = drm
        }
        return remote
    }

    private func firstNonEmpty(_ values: [String?]) -> String? {
        values.compactMap { value in
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }.first
    }

    private static func isHTTPURL(_ value: String) -> Bool {
        guard let url = URL(string: value) else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            && !(url.host?.isEmpty ?? true)
    }

    private func decodeChannel(_ raw: [String: Any]) -> Channel? {
        guard let name = raw["name"] as? String else { return nil }
        var channel = Channel()
        let rawID: String? = {
            if let value = raw["id"] as? String {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let value = raw["id"] as? NSNumber {
                return value.stringValue
            }
            return nil
        }()
        let rawHref = (raw["href"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let homeTeam = (raw["home_team"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let awayTeam = (raw["away_team"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sport = (raw["sport"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let matchTime = (raw["match_time"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let competition = ((raw["competition"] as? String)
            ?? (raw["league"] as? String)
            ?? (raw["subtitle"] as? String)
            ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let stableFallback: String
        if !homeTeam.isEmpty || !awayTeam.isEmpty {
            let eventDate = matchTime.range(
                of: #"\b\d{4}-\d{1,2}-\d{1,2}\b|\b\d{1,2}[/-]\d{1,2}(?:[/-]\d{2,4})?\b"#,
                options: .regularExpression
            ).map { String(matchTime[$0]).lowercased() } ?? ""
            stableFallback = "match:\(sport.lowercased()):\(competition.lowercased()):\(homeTeam.lowercased()):\(awayTeam.lowercased()):\(eventDate)"
        } else {
            let type = (raw["type"] as? String ?? "").lowercased()
            stableFallback = "channel:\(type):\(name.lowercased())"
        }
        channel.id = [rawID, rawHref].compactMap { value in
            guard let value, !value.isEmpty else { return nil }
            return value
        }.first ?? stableFallback
        channel.name = name
        channel.display = raw["display"] as? String
        channel.type = raw["type"] as? String
        channel.subtitle = raw["subtitle"] as? String
        channel.homeLogo = raw["home_logo"] as? String
        channel.awayLogo = raw["away_logo"] as? String
        channel.homeTeam = homeTeam.isEmpty ? nil : homeTeam
        channel.awayTeam = awayTeam.isEmpty ? nil : awayTeam
        channel.sport = sport.isEmpty ? nil : sport
        channel.isLive = raw["is_live"] as? Bool
        channel.href = rawHref
        channel.matchTime = raw["match_time"] as? String
        channel.detectedSport = (raw["detected_sport"] as? String) ?? channel.sport ?? ""
        channel.isMatchLive = (raw["is_match_live"] as? Bool) ?? channel.isLive ?? false
        channel.isTvChannel = (raw["is_tv_channel"] as? Bool) ?? (channel.type == "tv")
        channel.image = decodeImage(raw["image"])
        channel.displayMatchTime = raw["display_match_time"] as? String

        if let sourcesRaw = raw["sources"] as? [[String: Any]] {
            channel.sources = sourcesRaw.map { sourceRaw in
                var source = Source()
                source.id = (sourceRaw["id"] as? String) ?? UUID().uuidString
                source.name = sourceRaw["name"] as? String
                source.contents = (sourceRaw["contents"] as? [[String: Any]])?.map { contentRaw in
                    var content = SourceContent()
                    content.id = (contentRaw["id"] as? String) ?? UUID().uuidString
                    content.name = contentRaw["name"] as? String
                    content.streams = (contentRaw["streams"] as? [[String: Any]])?.map { streamRaw in
                        var item = StreamItem()
                        item.id = (streamRaw["id"] as? String) ?? UUID().uuidString
                        item.name = streamRaw["name"] as? String
                        item.remoteData = decodeRemoteData(
                            streamRaw["remote_data"],
                            fallbackHeaders: streamRaw["headers"] as? [String: String]
                        )
                        return item
                    }
                    return content
                }
                return source
            }
        }
        var playableStreams = Self.flattenStreams(channel)
        if let rawStreams = raw["all_streams"] as? [[String: Any]] {
            playableStreams.append(contentsOf: rawStreams.compactMap { streamRaw in
                let remote = decodeRemoteData(
                    streamRaw["remote_data"],
                    fallbackHeaders: streamRaw["headers"] as? [String: String]
                )
                let rawURL = remote?.url ?? (streamRaw["url"] as? String ?? "")
                guard let url = URL(string: rawURL),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }

                let declaredType = remote?.manifestType ?? (streamRaw["manifest_type"] as? String)
                let isExternal = remote?.external == true
                let playback = Self.classifyPlayback(url: url, declaredManifest: declaredType, isExternal: isExternal)
                var stream = PlayableStream()
                stream.id = streamRaw["id"] as? String ?? url.absoluteString
                stream.url = url.absoluteString
                stream.title = (streamRaw["title"] as? String)
                    ?? (streamRaw["name"] as? String)
                    ?? channel.name
                stream.channelName = channel.name
                stream.channelSubtitle = streamRaw["channel_subtitle"] as? String ?? ""
                stream.headers = remote?.headers ?? (streamRaw["headers"] as? [String: String] ?? [:])
                stream.drm = remote?.drm
                stream.manifestType = playback.manifestType
                stream.isMpdStream = playback.isMpd
                stream.isDirectHls = playback.isDirectHls
                stream.isNativePlayable = playback.isNativePlayable
                return stream
            })
        }
        channel.allStreams = Self.uniquePlayableStreams(playableStreams)
        return channel
    }

    private static func uniquePlayableStreams(_ streams: [PlayableStream]) -> [PlayableStream] {
        var seen = Set<String>()
        return streams.compactMap { stream in
            let url = stream.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty, seen.insert(url).inserted else { return nil }

            // Feed item IDs are often reused for every server (for example,
            // every provider calls its first stream "1"). SwiftUI's server
            // picker needs a unique, stable identity per actual stream URL.
            var unique = stream
            unique.id = "stream:\(url)"
            return unique
        }
    }

    static func flattenStreams(_ channel: Channel) -> [PlayableStream] {
        var result: [PlayableStream] = []
        for source in channel.sources ?? [] {
            for content in source.contents ?? [] {
                for stream in content.streams ?? [] {
                    guard let remote = stream.remoteData else { continue }
                    var playable = PlayableStream()
                    playable.id = stream.id
                    playable.url = remote.url
                    playable.title = stream.name ?? source.name ?? channel.name
                    playable.channelName = channel.name
                    playable.channelSubtitle = content.name ?? ""
                    playable.headers = remote.headers ?? [:]
                    playable.drm = remote.drm
                    let playback = Self.classifyPlayback(
                        url: URL(string: remote.url) ?? URL(fileURLWithPath: "/"),
                        declaredManifest: remote.manifestType,
                        isExternal: remote.external == true
                    )
                    playable.manifestType = playback.manifestType
                    playable.isMpdStream = playback.isMpd
                    playable.isDirectHls = playback.isDirectHls
                    playable.isNativePlayable = playback.isNativePlayable
                    result.append(playable)
                }
            }
        }
        return result
    }
}

// MARK: - Tiện ích tạo nhanh

extension StreamItem {
    static func make(id: String, name: String, url: String) -> StreamItem {
        var item = StreamItem()
        item.id = id
        item.name = name
        var remote = RemoteData()
        remote.url = url
        remote.manifestType = url.contains(".mpd") ? "mpd" : "hls"
        item.remoteData = remote
        return item
    }
}

extension Source {
    static func make(id: String, name: String, streams: [StreamItem]) -> Source {
        var source = Source()
        source.id = id
        source.name = name
        var content = SourceContent()
        content.id = id
        content.name = name
        content.streams = streams
        source.contents = [content]
        return source
    }
}

extension PlayableStream {
    static func makeHLS(url: String, title: String) -> PlayableStream {
        var stream = PlayableStream()
        stream.id = UUID().uuidString
        stream.url = url
        stream.title = title
        stream.channelName = title
        stream.manifestType = "hls"
        stream.isDirectHls = true
        stream.isNativePlayable = true
        return stream
    }
}
