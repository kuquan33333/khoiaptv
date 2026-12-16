//
//  KKPhimAPI.swift
//  Kienplayer (iOS 1.0.24)
//
//  Dựng lại từ:
//   - Chuỗi hằng trong __cstring: https://phimapi.com, https://phimimg.com,
//     /v1/api/danh-sach/, /v1/api/the-loai/, /v1/api/quoc-gia/, /v1/api/tim-kiem?keyword=
//     /phim/ , /the-loai , /quoc-gia , /danh-sach/phim-moi-cap-nhat-v3?page=
//   - Chữ ký hàm (demangle): listURL(typeList:page:categorySlug:countrySlug:limit:),
//     searchURL(keyword:page:limit:), listTypes,
//     parseListResponse(Data), parseDetailResponse(Data), parseFilterOptions(Data),
//     parseMovieDict([String: Any], cdnDomain:), resolveImageUrl(_:cdnDomain:), stripHtml(_:)
//

import Foundation

public enum KKPhimAPI {

    // MARK: - Cấu hình

    public static let baseURL        = "https://phimapi.com"
    public static let imageCDN       = "https://phimimg.com"
    public static let userAgent      = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X)"

    /// Danh sách "loại" danh sách phim — chính xác như trong binary.
    public static let listTypes: [(slug: String, title: String)] = [
        ("moi-cap-nhat",         "Mới cập nhật"),
        ("phim-le",              "Phim Lẻ"),
        ("phim-bo",              "Phim Bộ"),
        ("hoat-hinh",            "Hoạt Hình"),
        ("tv-shows",             "TV Shows")
    ]

    // MARK: - URL builders

    public static func listURL(typeList: String,
                               page: Int,
                               categorySlug: String = "",
                               countrySlug: String = "",
                               limit: Int = 24) -> URL? {
        let type = typeList.trimmingCharacters(in: .whitespacesAndNewlines)
        let category = categorySlug.trimmingCharacters(in: .whitespacesAndNewlines)
        let country = countrySlug.trimmingCharacters(in: .whitespacesAndNewlines)
        let pageValue = max(1, page)
        let limitValue = min(max(1, limit), 64)

        // Match the original app's routes for the latest list and its filters.
        let route: String
        if type == "moi-cap-nhat", !category.isEmpty {
            route = "/v1/api/the-loai/\(pathComponent(category))"
        } else if type == "moi-cap-nhat", !country.isEmpty {
            route = "/v1/api/quoc-gia/\(pathComponent(country))"
        } else if type == "moi-cap-nhat" {
            route = "/danh-sach/phim-moi-cap-nhat-v3"
        } else {
            route = "/v1/api/danh-sach/\(pathComponent(type))"
        }

        var comps = URLComponents(string: "\(baseURL)\(route)")
        var items: [URLQueryItem] = [
            .init(name: "page", value: String(pageValue))
        ]
        if type != "moi-cap-nhat" {
            items.append(.init(name: "limit", value: String(limitValue)))
            if !category.isEmpty { items.append(.init(name: "category", value: category)) }
            if !country.isEmpty { items.append(.init(name: "country", value: country)) }
        } else if !category.isEmpty || !country.isEmpty {
            items.append(.init(name: "limit", value: String(limitValue)))
            if !category.isEmpty, !country.isEmpty {
                items.append(.init(name: "country", value: country))
            }
        }
        comps?.queryItems = items
        return comps?.url
    }

    public static func searchURL(keyword: String, page: Int, limit: Int = 24) -> URL? {
        var comps = URLComponents(string: "\(baseURL)/v1/api/tim-kiem")
        comps?.queryItems = [
            .init(name: "keyword", value: keyword.trimmingCharacters(in: .whitespacesAndNewlines)),
            .init(name: "page", value: String(max(1, page))),
            .init(name: "limit", value: String(min(max(1, limit), 64)))
        ]
        return comps?.url
    }

    public static func detailURL(slug: String) -> URL? {
        URL(string: "\(baseURL)/phim/\(pathComponent(slug.trimmingCharacters(in: .whitespacesAndNewlines)))")
    }

    public static func categoriesURL() -> URL? { URL(string: "\(baseURL)/the-loai") }
    public static func countriesURL()  -> URL? { URL(string: "\(baseURL)/quoc-gia") }

    /// Trang "phim mới cập nhật" dạng phẳng (dùng cho màn hình Home).
    public static func latestURL(page: Int) -> URL? {
        listURL(typeList: "moi-cap-nhat", page: page)
    }

    // MARK: - Parse

    public static func parseListResponse(_ data: Data) throws -> MoviePage {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MovieServiceError.badResponse
        }
        let payload = root["data"] as? [String: Any] ?? root
        let rawItems = (payload["items"] as? [[String: Any]])
            ?? (payload["movies"] as? [[String: Any]])
            ?? (root["items"] as? [[String: Any]])
            ?? []

        let cdnDomain = nonEmptyString(payload["APP_DOMAIN_CDN_IMAGE"])
            ?? nonEmptyString(root["APP_DOMAIN_CDN_IMAGE"])
            ?? imageCDN
        let items = rawItems.compactMap { parseMovieDict($0, cdnDomain: cdnDomain) }
        let params = payload["params"] as? [String: Any] ?? [:]
        let pagination = payload["pagination"] as? [String: Any]
            ?? params["pagination"] as? [String: Any]
            ?? root["pagination"] as? [String: Any]
            ?? [:]

        let current = pagination["currentPage"] as? Int ?? 1
        let total   = pagination["totalPages"]  as? Int ?? 1
        let count   = pagination["totalItems"]  as? Int ?? items.count

        var page = MoviePage()
        page.items = items
        page.currentPage = current
        page.totalPages = total
        page.totalItems = count
        return page
    }

    public static func parseDetailResponse(_ data: Data) throws -> MovieDetail {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MovieServiceError.badResponse
        }
        let movie = root["movie"] as? [String: Any] ?? root
        let cdnDomain = nonEmptyString(root["APP_DOMAIN_CDN_IMAGE"]) ?? imageCDN
        guard let item = parseMovieDict(movie, cdnDomain: cdnDomain) else {
            throw MovieServiceError.badResponse
        }

        // KKPhim returns movie and episodes as sibling fields at the root.
        // Keep the nested fallback for older mirrors.
        let episodes = root["episodes"] as? [[String: Any]]
            ?? movie["episodes"] as? [[String: Any]]
            ?? []
        let servers: [MovieServer] = episodes.enumerated().compactMap { (serverIndex, server) in
            let name = nonEmptyString(server["server_name"]) ?? "Server \(serverIndex + 1)"
            let list = server["server_data"] as? [[String: Any]] ?? []
            let eps: [MovieEpisode] = list.enumerated().compactMap { (episodeIndex, ep) in
                let linkM3u8 = (ep["link_m3u8"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let linkEmbed = (ep["link_embed"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard isHTTPURL(linkM3u8) || isHTTPURL(linkEmbed) else { return nil }
                var e = MovieEpisode()
                e.id = nonEmptyString(ep["id"]) ?? "episode-\(episodeIndex + 1)"
                e.name = nonEmptyString(ep["name"]) ?? "Tập \(episodeIndex + 1)"
                e.slug = nonEmptyString(ep["slug"]) ?? "ep-\(episodeIndex + 1)"
                e.linkEmbed = linkEmbed
                e.linkM3u8 = linkM3u8
                return e
            }
            guard !eps.isEmpty else { return nil }
            var server = MovieServer()
            server.id = name
            server.serverName = name
            server.episodes = eps
            return server
        }

        var detail = MovieDetail()
        detail.actors = parseNamedStrings(movie["actor"])
        detail.categories = parseNamedStrings(movie["category"])
        detail.content = stripHtml(movie["content"] as? String)
        detail.countries = parseNamedStrings(movie["country"])
        detail.directors = parseNamedStrings(movie["director"])
        let episodeTotal = nonEmptyString(movie["episode_total"])
        detail.episodeTotal = episodeTotal == "null" ? "" : (episodeTotal ?? "")
        detail.item = item
        detail.servers = servers
        detail.status = (movie["status"] as? String) ?? ""
        return detail
    }

    public static func parseFilterOptions(_ data: Data) throws -> [MovieFilterOption] {
        let root = try JSONSerialization.jsonObject(with: data)
        if let arr = root as? [[String: Any]] {
            return arr.compactMap { dict in
                guard let name = nonEmptyString(dict["name"]),
                      let slug = nonEmptyString(dict["slug"]) else { return nil }
                var o = MovieFilterOption()
                o.id = slug; o.name = name; o.slug = slug
                return o
            }
        }
        if let dict = root as? [String: Any] {
            let data = dict["data"]
            let dataObject = data as? [String: Any]
            let arr = (data as? [[String: Any]])
                ?? (dataObject?["items"] as? [[String: Any]])
                ?? (dict["items"] as? [[String: Any]])
                ?? []
            return arr.compactMap { d in
                guard let name = nonEmptyString(d["name"]),
                      let slug = nonEmptyString(d["slug"]) else { return nil }
                var o = MovieFilterOption()
                o.id = slug; o.name = name; o.slug = slug
                return o
            }
        }
        return []
    }

    public static func parseMovieDict(_ dict: [String: Any], cdnDomain: String) -> MovieItem? {
        guard let name = nonEmptyString(dict["name"]),
              let slug = nonEmptyString(dict["slug"]) else { return nil }
        let poster = (dict["poster_url"] as? String) ?? ""
        let thumb  = (dict["thumb_url"] as? String) ?? ""

        var item = MovieItem()
        item.name = name
        item.slug = slug
        item.id = slug
        item.itemId = (dict["_id"] as? String) ?? ""
        item.originName = (dict["origin_name"] as? String) ?? ""
        item.episodeCurrent = (dict["episode_current"] as? String) ?? ""
        item.quality = (dict["quality"] as? String) ?? ""
        item.lang = (dict["lang"] as? String) ?? ""
        item.type = (dict["type"] as? String) ?? ""
        item.time = (dict["time"] as? String) ?? ""
        item.year = intValue(dict["year"]) ?? 0
        item.posterUrl = poster
        item.thumbUrl = thumb
        item.displayImageUrl = URL(string: resolveImageUrl(thumb, cdnDomain: cdnDomain))
        item.posterImageUrl = URL(string: resolveImageUrl(poster, cdnDomain: cdnDomain))
        return item
    }

    public static func resolveImageUrl(_ path: String?, cdnDomain: String) -> String {
        guard let path, !path.isEmpty else { return "" }
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return path }
        if path.hasPrefix("//") { return "https:\(path)" }
        let trimmed = path.hasPrefix("/") ? path : "/" + path
        let domain = (nonEmptyString(cdnDomain) ?? imageCDN)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return domain + trimmed
    }

    public static func parseNamedStrings(_ value: Any?) -> [String] {
        if let strings = value as? [String] {
            return strings.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        guard let arr = value as? [[String: Any]] else {
            if let single = nonEmptyString(value) { return [single] }
            return []
        }
        return arr.compactMap { nonEmptyString($0["name"]) }
    }

    public static func stripHtml(_ html: String?) -> String {
        guard let html, !html.isEmpty else { return "" }
        // Bản gốc dùng regex tách comment + thẻ HTML rồi giải mã entity.
        let noComments = html.replacingOccurrences(
            of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
        let noTags = noComments.replacingOccurrences(
            of: "</?div\\b(?:[^>\"']|\"[^\"]*\"|'[^']*')*>", with: "\n", options: .regularExpression)
        let stripped = noTags.replacingOccurrences(
            of: "<[^>]+>", with: "", options: .regularExpression)
        return stripped
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;",  with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let i = any as? Int { return i }
        if let s = any as? String { return Int(s) }
        return nil
    }

    private static func nonEmptyString(_ any: Any?) -> String? {
        guard let value = any as? String else {
            if let number = any as? NSNumber { return number.stringValue }
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func isHTTPURL(_ value: String) -> Bool {
        guard let url = URL(string: value) else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            && !(url.host?.isEmpty ?? true)
    }

    private static func pathComponent(_ value: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
