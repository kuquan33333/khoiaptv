//
//  MovieService.swift
//  Kienplayer (iOS 1.0.24)
//
//  Chữ ký gốc (demangle):
//    fetchCategories() async throws -> [MovieFilterOption]
//    fetchCountries()  async throws -> [MovieFilterOption]
//    fetchList(typeList:page:categorySlug:countrySlug:) async throws -> MoviePage
//    fetchSearch(keyword:page:) async throws -> MoviePage
//    fetchDetail(slug:) async throws -> MovieDetail
//    fetchData(from: URL) async throws -> Data
//    session: URLSession
//

import Foundation

public enum MovieServiceError: LocalizedError {
    case badURL
    case badResponse
    case http(Int)

    public var errorDescription: String? {
        switch self {
        case .badURL:            return "URL không hợp lệ"
        case .badResponse:       return "Dữ liệu trả về không đúng định dạng"
        case .http(let code):    return "Máy chủ trả về mã lỗi HTTP \(code)"
        }
    }
}

public final class MovieService : @unchecked Sendable {

    public static let shared = MovieService()

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 20
            cfg.httpAdditionalHeaders = ["User-Agent": KKPhimAPI.userAgent]
            self.session = URLSession(configuration: cfg)
        }
    }

    // MARK: - Public API

    public func fetchCategories() async throws -> [MovieFilterOption] {
        guard let url = KKPhimAPI.categoriesURL() else { throw MovieServiceError.badURL }
        let data = try await fetchData(from: url)
        return try KKPhimAPI.parseFilterOptions(data)
    }

    public func fetchCountries() async throws -> [MovieFilterOption] {
        guard let url = KKPhimAPI.countriesURL() else { throw MovieServiceError.badURL }
        let data = try await fetchData(from: url)
        return try KKPhimAPI.parseFilterOptions(data)
    }

    public func fetchList(typeList: String,
                          page: Int,
                          categorySlug: String = "",
                          countrySlug: String = "") async throws -> MoviePage {
        guard let url = KKPhimAPI.listURL(typeList: typeList,
                                          page: page,
                                          categorySlug: categorySlug,
                                          countrySlug: countrySlug) else {
            throw MovieServiceError.badURL
        }
        let data = try await fetchData(from: url)
        return try KKPhimAPI.parseListResponse(data)
    }

    public func fetchSearch(keyword: String, page: Int = 1) async throws -> MoviePage {
        guard let url = KKPhimAPI.searchURL(keyword: keyword, page: page) else {
            throw MovieServiceError.badURL
        }
        let data = try await fetchData(from: url)
        return try KKPhimAPI.parseListResponse(data)
    }

    public func fetchDetail(slug: String) async throws -> MovieDetail {
        guard let url = KKPhimAPI.detailURL(slug: slug) else { throw MovieServiceError.badURL }
        let data = try await fetchData(from: url)
        return try KKPhimAPI.parseDetailResponse(data)
    }

    // MARK: - Networking

    public func fetchData(from url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw MovieServiceError.http(http.statusCode)
        }
        return data
    }
}
