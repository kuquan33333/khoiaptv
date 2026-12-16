//
//  ViewModels.swift
//  Kienplayer (iOS 1.0.24)
//
//  Dựng lại từ danh sách @Published và hàm public trong binary:
//    MovieViewModel:  _items, _categories, _countries, _detail, _errorMessage, _isLoading,
//                     _currentPage, _totalPages, _totalItems, _categorySlug, _countrySlug,
//                     _typeSlug, _searchQuery, _favorites, _watchHistory, _globalSearchResults,
//                     _activePlayerMovie, _activeServerStream …
//    PlaylistViewModel: _playlist, _playlistHistory, _favorites, _watchHistory,
//                     _watchHistoryTimestamps, _savedPlaylists, _selectedStream, _currentChannel,
//                     _activeUrl, _isLoading, _isLoadingStream, _errorMessage, _searchQuery,
//                     _showStreamPicker
//  Khoá UserDefaults (nguyên văn trong binary):
//    ios_favorite_channels_v1 / ios_watch_history_v1 / ios_watch_history_timestamps_v1
//    ios_favorite_movies_v1 / ios_movie_history_v1
//

import Foundation
import Combine

@MainActor
public final class MovieViewModel: ObservableObject {

    // MARK: Published (đúng tên biến gốc)

    @Published public var items: [MovieItem] = []
    @Published public var categories: [MovieFilterOption] = []
    @Published public var countries: [MovieFilterOption] = []
    @Published public var detail: MovieDetail?
    @Published public var errorMessage: String?
    @Published public var isLoading = false
    @Published public var isLoadingDetail = false
    @Published public var currentPage = 1
    @Published public var totalPages = 1
    @Published public var totalItems = 0
    @Published public var categorySlug = ""
    @Published public var countrySlug = ""
    @Published public var categoryName = ""
    @Published public var countryName = ""
    @Published public var typeSlug = "moi-cap-nhat"
    @Published public var searchQuery = ""
    @Published public var favorites: [SavedMovie] = []
    @Published public var watchHistory: [SavedMovie] = []
    @Published public var globalSearchResults: [MovieItem] = []
    @Published public var isSearchingGlobal = false
    @Published public var globalSearchErrorMessage: String?
    @Published public var activePlayerMovie: MovieItem?
    @Published public var activePlayerStream: PlayableStream?
    @Published public var activeServerName = ""
    @Published public var selectedServerIndex = 0
    @Published public var selectedSlug: String?

    private let service = MovieService.shared
    private var detailTask: Task<Void, Never>?
    private var detailRevision = 0
    private var pageLoadRevision = 0
    private var globalSearchRevision = 0

    private let favoritesKey = "ios_favorite_movies_v1"
    private let historyKey   = "ios_movie_history_v1"

    public init() {
        favorites = Self.load(key: favoritesKey, as: [SavedMovie].self) ?? []
        watchHistory = Self.load(key: historyKey, as: [SavedMovie].self) ?? []
    }

    // MARK: Danh sách phim

    public func loadInitial() {
        guard items.isEmpty else { return }
        Task {
            await loadFilters()
            await loadPage(1, append: false)
        }
    }

    public func loadFilters() async {
        do {
            async let cats = service.fetchCategories()
            async let countriesList = service.fetchCountries()
            categories = (try? await cats) ?? []
            countries = (try? await countriesList) ?? []
        }
    }

    public func loadPage(_ page: Int, append: Bool) async {
        pageLoadRevision += 1
        let revision = pageLoadRevision
        isLoading = true
        errorMessage = nil
        defer {
            if revision == pageLoadRevision { isLoading = false }
        }

        do {
            let trimmedSearch = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            let result: MoviePage
            if trimmedSearch.isEmpty {
                result = try await service.fetchList(typeList: typeSlug,
                                                     page: page,
                                                     categorySlug: categorySlug,
                                                     countrySlug: countrySlug)
            } else {
                result = try await service.fetchSearch(keyword: trimmedSearch, page: page)
            }
            guard revision == pageLoadRevision, !Task.isCancelled else { return }
            items = append ? items + result.items : result.items
            currentPage = result.currentPage
            totalPages = result.totalPages
            totalItems = result.totalItems
        } catch {
            guard revision == pageLoadRevision, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    public func loadNextPageIfNeeded(currentItem: MovieItem) {
        guard !isLoading,
              currentItem.id == items.last?.id,
              currentPage < totalPages else { return }
        Task { await loadPage(currentPage + 1, append: true) }
    }

    public func selectCategory(_ option: MovieFilterOption) {
        categorySlug = option.slug
        categoryName = option.name
        Task { await loadPage(1, append: false) }
    }

    public func selectCountry(_ option: MovieFilterOption) {
        countrySlug = option.slug
        countryName = option.name
        Task { await loadPage(1, append: false) }
    }

    public func selectType(_ slug: String) {
        typeSlug = slug
        Task { await loadPage(1, append: false) }
    }

    // MARK: Tìm kiếm

    public func search(_ keyword: String) {
        searchQuery = keyword
        Task { await loadPage(1, append: false) }
    }

    public func clearGlobalSearch() {
        globalSearchRevision += 1
        globalSearchResults = []
        globalSearchErrorMessage = nil
        isSearchingGlobal = false
    }

    public func searchGlobal(_ keyword: String) async {
        globalSearchRevision += 1
        let revision = globalSearchRevision
        let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            globalSearchResults = []
            globalSearchErrorMessage = nil
            isSearchingGlobal = false
            return
        }
        isSearchingGlobal = true
        globalSearchErrorMessage = nil
        defer {
            if revision == globalSearchRevision { isSearchingGlobal = false }
        }
        do {
            let page = try await service.fetchSearch(keyword: term, page: 1)
            guard revision == globalSearchRevision, !Task.isCancelled else { return }
            globalSearchResults = page.items
        } catch {
            guard revision == globalSearchRevision, !Task.isCancelled else { return }
            globalSearchResults = []
            globalSearchErrorMessage = error.localizedDescription
        }
    }

    // MARK: Chi tiết

    public func openDetail(slug: String) {
        detailTask?.cancel()
        detailRevision += 1
        let revision = detailRevision
        isLoadingDetail = true
        selectedSlug = slug
        detail = nil
        errorMessage = nil
        detailTask = Task {
            defer {
                if revision == detailRevision { isLoadingDetail = false }
            }
            do {
                let loaded = try await service.fetchDetail(slug: slug)
                guard revision == detailRevision, !Task.isCancelled else { return }
                detail = loaded
            } catch {
                guard revision == detailRevision, !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    public func closeDetail() {
        detailRevision += 1
        detailTask?.cancel()
        isLoadingDetail = false
        detail = nil
        selectedSlug = nil
    }

    public func playEpisode(detail: MovieDetail, serverIndex: Int, episodeIndex: Int) {
        guard detail.servers.indices.contains(serverIndex),
              detail.servers[serverIndex].episodes.indices.contains(episodeIndex) else {
            errorMessage = "Tập phim không còn khả dụng. Hãy tải lại chi tiết phim."
            return
        }

        let server = detail.servers[serverIndex]
        let episode = server.episodes[episodeIndex]
        let directURL = episode.linkM3u8.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = directURL.isEmpty
            ? episode.linkEmbed.trimmingCharacters(in: .whitespacesAndNewlines)
            : directURL
        guard let url = URL(string: target), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            errorMessage = "Tập phim chưa có đường dẫn phát hợp lệ."
            return
        }

        let isDirectStream = !directURL.isEmpty
        let path = url.path.lowercased()
        let isMpd = path.hasSuffix(".mpd")
        var stream = PlayableStream()
        stream.id = "\(detail.resolvedItem.slug)-\(serverIndex)-\(episodeIndex)"
        stream.url = url.absoluteString
        stream.title = episode.name.isEmpty ? detail.resolvedItem.name : episode.name
        stream.channelName = detail.resolvedItem.name
        stream.channelSubtitle = server.serverName
        stream.manifestType = isMpd ? "mpd" : (isDirectStream ? "hls" : "web")
        stream.isMpdStream = isMpd
        stream.isDirectHls = isDirectStream && !isMpd
        stream.isNativePlayable = isDirectStream
        activePlayerMovie = detail.resolvedItem
        activeServerName = server.serverName
        activePlayerStream = stream
        errorMessage = nil
        recordHistory(
            detail.item,
            serverName: server.serverName,
            episodeSlug: episode.slug,
            episodeName: episode.name
        )
    }

    public func closeMoviePlayer() {
        activePlayerStream = nil
        activePlayerMovie = nil
    }

    // MARK: Yêu thích / lịch sử

    public func isFavorite(_ id: String) -> Bool { favorites.contains { $0.id == id } }

    public func toggleFavorite(_ item: MovieItem) {
        if let index = favorites.firstIndex(where: { $0.id == item.id }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(SavedMovie.make(from: item), at: 0)
        }
        persistFavorites()
    }

    public func toggleFavorite(_ savedMovie: SavedMovie) {
        if let index = favorites.firstIndex(where: { $0.id == savedMovie.id }) {
            favorites.remove(at: index)
        } else if let item = savedMovie.toMovieItem {
            favorites.insert(SavedMovie.make(from: item), at: 0)
        }
        persistFavorites()
    }

    public func recordHistory(
        _ item: MovieItem?,
        serverName: String = "",
        episodeSlug: String = "",
        episodeName: String = ""
    ) {
        guard let item else { return }
        var saved = SavedMovie.make(from: item)
        saved.watchedAt = Date().timeIntervalSince1970
        saved.lastServerName = serverName
        saved.lastEpisodeSlug = episodeSlug
        saved.lastEpisodeName = episodeName
        if !episodeName.isEmpty { saved.episodeCurrent = episodeName }
        watchHistory.removeAll { $0.id == item.id }
        watchHistory.insert(saved, at: 0)
        if watchHistory.count > 60 { watchHistory = Array(watchHistory.prefix(60)) }
        persistHistory()
    }

    public func clearFavorites() { favorites = []; persistFavorites() }
    public func clearHistory()   { watchHistory = []; persistHistory() }

    private func persistFavorites() { Self.save(favorites, key: favoritesKey) }
    private func persistHistory()   { Self.save(watchHistory, key: historyKey) }

    static func save<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func load<T: Decodable>(key: String, as: T.Type) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

// MARK: - Playlist

@MainActor
public final class PlaylistViewModel: ObservableObject {

    @Published public var playlist: Playlist?
    @Published public var rootPlaylist: Playlist?
    @Published public var televisionPlaylist: Playlist?
    @Published public var playlistHistory: [Playlist] = []
    @Published public var favorites: [Channel] = []
    @Published public var watchHistory: [Channel] = []
    @Published public var watchHistoryTimestamps: [String: Double] = [:]
    @Published public var savedPlaylists: [SavedPlaylist] = []
    @Published public var selectedStream: PlayableStream?
    @Published public var availableStreams: [PlayableStream] = []
    @Published public private(set) var resolvedStreamsByChannelID: [String: [PlayableStream]] = [:]
    @Published public private(set) var resolvingStreamIDs: Set<String> = []
    @Published public var currentChannel: Channel?
    @Published public var activeProviderID: String?
    @Published public var selectedTelevisionGroupID: String?
    @Published public var activeUrl = PlaylistService.currentActiveDomain
    @Published public var isLoading = false
    @Published public var isLoadingTelevisionPlaylist = false
    @Published public var televisionErrorMessage: String?
    @Published public var isLoadingStream = false
    @Published public var errorMessage: String?
    @Published public var searchQuery = ""
    @Published public var showStreamPicker = false

    private let service = PlaylistService.shared
    private var loadedTelevisionProviderID: String?
    private var streamResolutionTasks: [String: Task<[PlayableStream], Never>] = [:]
    private var streamPlayRevision = 0

    private let favoritesKey  = "ios_favorite_channels_v1"
    private let historyKey    = "ios_watch_history_v1"
    private let timestampsKey = "ios_watch_history_timestamps_v1"

    private var catalogProviders: [Playlist] {
        guard let rootPlaylist else { return [] }
        if let providers = rootPlaylist.providers, !providers.isEmpty {
            return providers
        }
        // Android wraps a top-level playlist as a single provider when the
        // feed has groups but no providers array.
        return rootPlaylist.groups == nil ? [] : [rootPlaylist]
    }

    public var sportsProviders: [Playlist] {
        catalogProviders.filter { !Self.isTelevisionProvider($0) }
    }

    public var tvProvider: Playlist? {
        catalogProviders.first(where: Self.isTelevisionProvider)
    }

    public var isAtProviderRoot: Bool {
        !catalogProviders.isEmpty && activeProviderID == nil
    }

    public var isViewingTelevisionProvider: Bool {
        activeProviderID == tvProvider?.id
    }

    private static func isTelevisionProvider(_ provider: Playlist) -> Bool {
        provider.id.localizedCaseInsensitiveContains("m3u")
            || provider.name.localizedCaseInsensitiveContains("truyền hình")
    }

    public init(autoLoad: Bool = true) {
        favorites = MovieViewModel.load(key: favoritesKey, as: [Channel].self) ?? []
        watchHistory = MovieViewModel.load(key: historyKey, as: [Channel].self) ?? []
        watchHistoryTimestamps = MovieViewModel.load(key: timestampsKey, as: [String: Double].self) ?? [:]
        if autoLoad { loadLivePlaylist() }
    }

    public func loadLivePlaylist() {
        resetStreamResolutionCache()
        isLoading = true
        errorMessage = nil
        Task {
            defer { isLoading = false }
            do {
                let loaded = try await service.fetchDefaultPlaylist()
                rootPlaylist = loaded
                playlist = loaded
                activeProviderID = nil
                selectedTelevisionGroupID = nil
                activeUrl = loaded.url ?? PlaylistService.defaultPlaylistURL
                loadTelevisionPlaylist()
            } catch {
                do {
                    let fallback = try await service.fetchLiveXoilacPlaylist()
                    rootPlaylist = fallback
                    playlist = fallback
                    activeProviderID = fallback.id
                    selectedTelevisionGroupID = nil
                    activeUrl = fallback.url ?? PlaylistService.currentActiveDomain
                    loadTelevisionPlaylist()
                } catch {
                    errorMessage = "Không tải được danh sách thể thao và truyền hình. Hãy kiểm tra kết nối rồi thử lại."
                }
            }
        }
    }

    public func loadPlaylist(from urlString: String,
                             pushToHistory: Bool = true,
                             customName: String? = nil,
                             onSuccess: (() -> Void)? = nil) {
        isLoading = true
        errorMessage = nil
        Task {
            defer { isLoading = false }
            do {
                var loaded = try await service.fetchRemotePlaylist(from: urlString)
                if let customName { loaded.name = customName }
                playlist = loaded
                activeProviderID = loaded.id
                activeUrl = urlString
                if pushToHistory {
                    playlistHistory.removeAll { $0.url == urlString }
                    playlistHistory.insert(loaded, at: 0)
                }
                onSuccess?()
            } catch {
                errorMessage = "Lỗi tải playlist: \(error.localizedDescription)"
            }
        }
    }

    public func playChannel(_ channel: Channel, baseURL: String? = nil) {
        currentChannel = channel
        errorMessage = nil
        streamPlayRevision += 1
        let revision = streamPlayRevision
        isLoadingStream = false

        if !channel.allStreams.isEmpty {
            if let cached = resolvedStreamsByChannelID[channel.id], !cached.isEmpty {
                presentStreams(cached, for: channel)
            } else {
                // Start a valid playlist source immediately, then add alternatives
                // discovered on its provider page to the live player picker.
                presentStreams(channel.allStreams, for: channel, cacheResolved: channel.href?.isEmpty != false)
                if channel.href?.isEmpty == false {
                    Task {
                        _ = await resolvedStreams(for: channel, baseURL: baseURL)
                        guard revision == streamPlayRevision, currentChannel?.id == channel.id else { return }
                        if let resolved = resolvedStreamsByChannelID[channel.id], !resolved.isEmpty {
                            availableStreams = resolved
                        }
                    }
                }
            }
            return
        }

        guard channel.href?.isEmpty == false else {
            errorMessage = channel.isTvChannel
                ? "Kênh này hiện chưa có luồng phát nào."
                : "Trận đấu chưa có luồng trực tiếp hoặc chưa tới giờ phát."
            return
        }

        isLoadingStream = true
        Task {
            defer { if revision == streamPlayRevision { isLoadingStream = false } }
            let streams = await resolvedStreams(for: channel, baseURL: baseURL)
            guard revision == streamPlayRevision, currentChannel?.id == channel.id else { return }

            guard !streams.isEmpty else {
                // Một số nhà cung cấp trong feed chỉ đưa URL trang trận đấu, không
                // nhúng URL HLS vào JSON. Mở trang đó trong WKWebView để người dùng
                // vẫn xem được player do chính nhà cung cấp phục vụ.
                guard let targetURL = targetURL(for: channel, baseURL: baseURL) else {
                    errorMessage = "Đường dẫn trận đấu không hợp lệ."
                    return
                }
                var webStream = PlayableStream()
                webStream.id = "web-\(channel.id)"
                webStream.url = targetURL.absoluteString
                webStream.title = channel.name
                webStream.channelName = channel.name
                webStream.channelSubtitle = channel.subtitle ?? ""
                webStream.manifestType = "web"
                webStream.isNativePlayable = false
                webStream.isDirectHls = false
                webStream.isMpdStream = false
                availableStreams = [webStream]
                recordHistory(channel)
                selectStream(webStream)
                return
            }
            presentStreams(streams, for: channel)
        }
    }

    public func sourceCount(for channel: Channel) -> Int {
        resolvedStreamsByChannelID[channel.id]?.count ?? channel.allStreams.count
    }

    public func sourceLabel(for channel: Channel) -> String {
        if resolvingStreamIDs.contains(channel.id) { return "ĐANG TÌM SERVER / BLV…" }
        if let streams = resolvedStreamsByChannelID[channel.id] {
            return streams.isEmpty ? "CHƯA CÓ LINK PHÁT" : "\(streams.count) SERVER / BLV"
        }
        if !channel.allStreams.isEmpty { return "\(channel.allStreams.count) SERVER / BLV" }
        if channel.href?.isEmpty == false { return "CHẠM PHÁT ĐỂ TÌM SERVER / BLV" }
        return "CHƯA CÓ LINK PHÁT"
    }

    public func prefetchStreams(for channel: Channel, baseURL: String? = nil) async {
        guard resolvedStreamsByChannelID[channel.id] == nil,
              channel.href?.isEmpty == false else { return }
        _ = await resolvedStreams(for: channel, baseURL: baseURL)
    }

    private func resolvedStreams(for channel: Channel, baseURL: String?) async -> [PlayableStream] {
        if let cached = resolvedStreamsByChannelID[channel.id], !cached.isEmpty { return cached }
        let existingStreams = channel.allStreams
        guard let target = targetURL(for: channel, baseURL: baseURL) else { return existingStreams }

        let resolutionBase = baseURL
            ?? (channel.isTvChannel ? tvProvider?.url : nil)
            ?? activeUrl
        let task: Task<[PlayableStream], Never>
        if let existing = streamResolutionTasks[channel.id] {
            task = existing
        } else {
            resolvingStreamIDs.insert(channel.id)
            task = Task {
                let items = await service.resolveStreams(
                    for: target.absoluteString,
                    activeDomain: resolutionBase
                )
                return Self.makePlayableStreams(from: items, channel: channel)
            }
            streamResolutionTasks[channel.id] = task
        }

        let streams = Self.uniqueStreams(existingStreams + (await task.value))
        if streams.isEmpty {
            // A future match may have a valid page before its stream list exists.
            // Let the user tap later to retry instead of caching an empty result forever.
            resolvedStreamsByChannelID.removeValue(forKey: channel.id)
        } else {
            resolvedStreamsByChannelID[channel.id] = streams
        }
        streamResolutionTasks.removeValue(forKey: channel.id)
        resolvingStreamIDs.remove(channel.id)
        return streams
    }

    private static func uniqueStreams(_ streams: [PlayableStream]) -> [PlayableStream] {
        var seen = Set<String>()
        return streams.compactMap { stream in
            let url = stream.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty, seen.insert(url).inserted else { return nil }
            var unique = stream
            unique.id = "stream:\(url)"
            return unique
        }
    }

    private func targetURL(for channel: Channel, baseURL: String?) -> URL? {
        guard let href = channel.href, !href.isEmpty else { return nil }
        let resolutionBase = baseURL
            ?? (channel.isTvChannel ? tvProvider?.url : nil)
            ?? activeUrl
        let parsed = URL(string: href)
        let target = parsed?.scheme == "http" || parsed?.scheme == "https"
            ? parsed
            : URL(string: href, relativeTo: URL(string: resolutionBase))?.absoluteURL
        guard let target, ["http", "https"].contains(target.scheme?.lowercased() ?? "") else { return nil }
        return target
    }

    private static func makePlayableStreams(from items: [StreamItem], channel: Channel) -> [PlayableStream] {
        items.compactMap { item in
            guard let remote = item.remoteData,
                  let url = URL(string: remote.url),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            var stream = PlayableStream()
            stream.id = item.id
            stream.url = url.absoluteString
            stream.title = item.name ?? channel.name
            stream.channelName = channel.name
            stream.headers = remote.headers ?? [:]
            stream.drm = remote.drm
            let playback = PlaylistService.classifyPlayback(
                url: url,
                declaredManifest: remote.manifestType,
                isExternal: remote.external == true
            )
            stream.manifestType = playback.manifestType
            stream.isMpdStream = playback.isMpd
            stream.isDirectHls = playback.isDirectHls
            stream.isNativePlayable = playback.isNativePlayable
            return stream
        }
    }

    private func resetStreamResolutionCache() {
        streamResolutionTasks.values.forEach { $0.cancel() }
        streamResolutionTasks.removeAll()
        resolvedStreamsByChannelID.removeAll()
        resolvingStreamIDs.removeAll()
    }

    private func presentStreams(_ streams: [PlayableStream], for channel: Channel, cacheResolved: Bool = true) {
        guard let firstStream = streams.first else { return }
        if cacheResolved { resolvedStreamsByChannelID[channel.id] = streams }
        availableStreams = streams
        recordHistory(channel)
        selectStream(firstStream)
    }

    public func selectStream(_ stream: PlayableStream) {
        selectedStream = stream
        showStreamPicker = false
    }

    public func switchStream(to stream: PlayableStream) {
        selectStream(stream)
    }

    public func filteredChannels(in group: GroupItem) -> [Channel] {
        guard !searchQuery.isEmpty else { return group.channels ?? [] }
        let q = searchQuery.lowercased()
        return (group.channels ?? []).filter {
            $0.name.lowercased().contains(q)
            || ($0.subtitle ?? "").lowercased().contains(q)
            || ($0.homeTeam ?? "").lowercased().contains(q)
            || ($0.awayTeam ?? "").lowercased().contains(q)
        }
    }

    public func searchAll(_ query: String, maxResults: Int = 40) -> [Channel] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, maxResults > 0 else { return [] }
        var seen = Set<String>()
        return catalogProviders
            .flatMap { $0.allChannels }
            .filter { channel in
                guard seen.insert(channel.id).inserted else { return false }
                return channel.name.localizedCaseInsensitiveContains(term)
                    || (channel.subtitle ?? "").localizedCaseInsensitiveContains(term)
                    || (channel.homeTeam ?? "").localizedCaseInsensitiveContains(term)
                    || (channel.awayTeam ?? "").localizedCaseInsensitiveContains(term)
                    || channel.detectedSport.localizedCaseInsensitiveContains(term)
            }
            .prefix(maxResults)
            .map { $0 }
    }

    /// Resolves the owning playlist so a result found from another provider is
    /// played using that provider's origin when its href is relative.
    public func baseURL(for channel: Channel) -> String? {
        for provider in catalogProviders {
            let containsChannel = provider.allChannels.contains { $0.id == channel.id }
                || (provider.groups ?? []).contains { group in
                    (group.channels ?? []).contains { $0.id == channel.id }
                }
            if containsChannel { return provider.url }
        }
        return channel.isTvChannel ? tvProvider?.url : nil
    }

    public func isFavorite(_ id: String) -> Bool { favorites.contains { $0.id == id } }

    public func toggleFavorite(_ channel: Channel) {
        if let index = favorites.firstIndex(where: { $0.id == channel.id }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(channel, at: 0)
        }
        persistFavorites()
    }

    public func recordHistory(_ channel: Channel) {
        watchHistory.removeAll { $0.id == channel.id }
        watchHistory.insert(channel, at: 0)
        if watchHistory.count > 60 { watchHistory = Array(watchHistory.prefix(60)) }
        watchHistoryTimestamps[channel.id] = Date().timeIntervalSince1970
        persistWatchHistory()
        persistWatchHistoryTimestamps()
    }

    public func clearFavorites() { favorites = []; persistFavorites() }
    public func clearHistory()   {
        watchHistory = []
        watchHistoryTimestamps = [:]
        persistWatchHistory()
        persistWatchHistoryTimestamps()
    }

    public func openProvider(_ provider: Playlist) {
        if !(provider.groups?.isEmpty ?? true) {
            playlist = provider
            activeProviderID = provider.id
            activeUrl = provider.url ?? activeUrl
            searchQuery = ""
            errorMessage = nil
        } else if let url = provider.url {
            loadPlaylist(from: url, customName: provider.name)
        }
    }

    public func openSubProvider(_ sub: SubGroupItem) {
        if sub.remoteData?.external == true, let url = sub.remoteData?.url {
            openExternalProvider(urlString: url, name: sub.name)
        } else if let url = sub.providerUrl {
            loadPlaylist(from: url, customName: sub.name)
        } else if let url = sub.remoteData?.url {
            loadPlaylist(from: url, customName: sub.name)
        }
    }

    public func openExternalProvider(urlString: String, name: String) {
        let target: String?
        if let components = URLComponents(string: urlString), components.scheme == "kienplayer" {
            target = components.queryItems?.first(where: { $0.name == "link" })?.value
        } else {
            target = urlString
        }
        guard let target, let url = URL(string: target),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            errorMessage = "Đường dẫn nhà cung cấp không hợp lệ."
            return
        }

        var channel = Channel()
        channel.id = "provider-\(UUID().uuidString)"
        channel.name = name
        channel.type = "provider"
        var stream = PlayableStream()
        stream.id = channel.id
        stream.url = url.absoluteString
        stream.title = name
        stream.channelName = name
        stream.manifestType = "web"
        stream.isNativePlayable = false
        stream.isDirectHls = false
        stream.isMpdStream = false
        channel.allStreams = [stream]
        currentChannel = channel
        activeUrl = url.absoluteString
        selectedStream = stream
        errorMessage = nil
    }

    public func goBackToPreviousPlaylist() {
        guard playlistHistory.count > 1 else { return }
        playlistHistory.removeFirst()
        if let previous = playlistHistory.first { playlist = previous }
    }

    public func returnToProvidersRoot() {
        guard let rootPlaylist else { return }
        playlist = rootPlaylist
        activeProviderID = nil
        activeUrl = rootPlaylist.url ?? PlaylistService.defaultPlaylistURL
        searchQuery = ""
        errorMessage = nil
    }

    public func refreshPlaylist() {
        loadLivePlaylist()
    }

    public func refreshTelevisionPlaylist() {
        guard let provider = tvProvider else {
            loadLivePlaylist()
            return
        }
        if !(provider.groups?.isEmpty ?? true) {
            loadLivePlaylist()
        } else {
            loadTelevisionPlaylist(force: true)
        }
    }

    public func loadTelevisionPlaylist(force: Bool = false) {
        guard let provider = tvProvider else {
            televisionPlaylist = nil
            loadedTelevisionProviderID = nil
            televisionErrorMessage = nil
            return
        }

        if !(provider.groups?.isEmpty ?? true) {
            televisionPlaylist = provider
            loadedTelevisionProviderID = provider.id
            televisionErrorMessage = nil
            return
        }

        guard let url = provider.url, !url.isEmpty else {
            televisionPlaylist = nil
            televisionErrorMessage = "Nguồn truyền hình chưa có địa chỉ playlist."
            return
        }
        guard force || loadedTelevisionProviderID != provider.id else { return }
        guard !isLoadingTelevisionPlaylist || force else { return }

        isLoadingTelevisionPlaylist = true
        televisionErrorMessage = nil
        Task {
            defer { isLoadingTelevisionPlaylist = false }
            do {
                var loaded = try await service.fetchRemotePlaylist(from: url)
                loaded.id = provider.id
                loaded.name = provider.name
                televisionPlaylist = loaded
                loadedTelevisionProviderID = provider.id
            } catch {
                televisionPlaylist = nil
                televisionErrorMessage = "Không tải được playlist truyền hình: \(error.localizedDescription)"
            }
        }
    }

    private func persistFavorites() { MovieViewModel.save(favorites, key: favoritesKey) }
    private func persistWatchHistory() { MovieViewModel.save(watchHistory, key: historyKey) }
    private func persistWatchHistoryTimestamps() {
        MovieViewModel.save(watchHistoryTimestamps, key: timestampsKey)
    }
}

extension SavedMovie {
    static func make(from item: MovieItem) -> SavedMovie {
        var saved = SavedMovie()
        saved.id = item.id
        saved.name = item.name
        saved.slug = item.slug
        saved.originName = item.originName
        saved.posterUrl = item.posterUrl
        saved.thumbUrl = item.thumbUrl
        saved.year = item.year
        saved.quality = item.quality
        saved.lang = item.lang
        saved.episodeCurrent = item.episodeCurrent
        saved.watchedAt = Date().timeIntervalSince1970
        return saved
    }
}
