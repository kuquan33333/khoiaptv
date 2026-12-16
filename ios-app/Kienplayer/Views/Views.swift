//
//  ContentView.swift
//  Kienplayer (iOS 1.0.24)
//
//  Bố cục & toàn bộ chuỗi tiếng Việt lấy nguyên văn từ binary
//  (__cstring / __swift5_reflstr). Phần "body" của view gốc là mã máy,
//  nên các view ở đây được dựng lại theo đúng chuỗi, đúng tab và đúng luồng dữ liệu.
//

import SwiftUI
import AVKit
import AVFoundation
import CoreImage.CIFilterBuiltins
import UIKit

enum KienplayerPalette {
    static let accent = Color(red: 0.20, green: 0.75, blue: 0.96)
    static let background = Color(red: 0.025, green: 0.045, blue: 0.105)
    static let backgroundGradient = LinearGradient(
        colors: [Color(red: 0.025, green: 0.045, blue: 0.105), Color(red: 0.045, green: 0.075, blue: 0.15)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let card = Color(red: 0.065, green: 0.105, blue: 0.19)
    static let cardBorder = Color(red: 0.14, green: 0.23, blue: 0.38)
    static let secondary = Color(red: 0.58, green: 0.65, blue: 0.76)
    static let activeGradient = LinearGradient(
        colors: [Color(red: 0.16, green: 0.38, blue: 0.96), Color(red: 0.48, green: 0.18, blue: 0.88)],
        startPoint: .leading,
        endPoint: .trailing
    )
}

/// Keeps the active stream alive while its full-screen player is replaced by
/// the docked mini-player. The same AVPlayer/WKWebView is reused on restore.
final class PlayerMiniSession: ObservableObject {
    @Published var activeStream: PlayableStream?
    @Published var isMiniPlayerVisible = false
    @Published var isRestoredPlayerPresented = false

    let playback = VideoPlaybackController()
    var webSession = WebStreamSession()

    private(set) var channel: Channel?
    private(set) var availableStreams: [PlayableStream] = []
    private(set) var streamGroupID: String?
    private(set) var isMovie = false
    private(set) var movieEpisodes: [MovieEpisode] = []
    @Published private(set) var selectedMovieEpisodeIndex = 0
    @Published private(set) var isFavorite = false
    private var onSelectStream: ((PlayableStream) -> Void)?
    private var onSelectMovieEpisode: ((Int) -> Void)?
    private var onToggleFavorite: (() -> Void)?
    private var onDismiss: (() -> Void)?

    func configure(
        stream: PlayableStream,
        channel: Channel?,
        availableStreams: [PlayableStream],
        streamGroupID: String?,
        isMovie: Bool,
        movieEpisodes: [MovieEpisode],
        selectedMovieEpisodeIndex: Int,
        isFavorite: Bool,
        onSelectStream: ((PlayableStream) -> Void)?,
        onSelectMovieEpisode: ((Int) -> Void)?,
        onToggleFavorite: (() -> Void)?,
        onDismiss: (() -> Void)?
    ) {
        guard !isRestoredPlayerPresented else { return }
        activeStream = stream
        self.channel = channel
        self.availableStreams = availableStreams
        self.streamGroupID = streamGroupID
        self.isMovie = isMovie
        self.movieEpisodes = movieEpisodes
        self.selectedMovieEpisodeIndex = selectedMovieEpisodeIndex
        self.isFavorite = isFavorite
        self.onSelectStream = onSelectStream
        self.onSelectMovieEpisode = onSelectMovieEpisode
        self.onToggleFavorite = onToggleFavorite
        self.onDismiss = onDismiss
        playback.retainPlaybackSession()
    }

    func updateStream(_ stream: PlayableStream) {
        guard activeStream != stream else { return }
        if let previous = activeStream, isWebStream(previous) != isWebStream(stream) {
            if isWebStream(previous) {
                webSession.shutdown()
                webSession = WebStreamSession()
            } else {
                playback.shutdown()
            }
        }
        activeStream = stream
    }

    func minimize() {
        guard activeStream != nil else { return }
        playback.retainPlaybackSession()
        isRestoredPlayerPresented = false
        isMiniPlayerVisible = true
    }

    func expand() {
        guard activeStream != nil else { return }
        isRestoredPlayerPresented = true
        isMiniPlayerVisible = false
    }

    func selectStream(_ stream: PlayableStream) {
        updateStream(stream)
        onSelectStream?(stream)
    }

    func selectEpisode(_ index: Int) {
        selectedMovieEpisodeIndex = index
        onSelectMovieEpisode?(index)
    }

    func toggleFavorite() {
        isFavorite.toggle()
        onToggleFavorite?()
    }

    func endPlayback(notifyParent: Bool) {
        let dismissParent = notifyParent ? onDismiss : nil
        isMiniPlayerVisible = false
        isRestoredPlayerPresented = false
        playback.shutdown()
        webSession.shutdown()
        webSession = WebStreamSession()
        activeStream = nil
        channel = nil
        availableStreams = []
        streamGroupID = nil
        movieEpisodes = []
        selectedMovieEpisodeIndex = 0
        onSelectStream = nil
        onSelectMovieEpisode = nil
        onToggleFavorite = nil
        onDismiss = nil
        dismissParent?()
    }

    private func isWebStream(_ stream: PlayableStream) -> Bool {
        let manifest = stream.manifestType.lowercased()
        if stream.isNativePlayable || stream.isDirectHls || stream.isMpdStream
            || manifest.contains("hls") || manifest.contains("mpegurl")
            || manifest.contains("mpd") || manifest.contains("dash") {
            return false
        }
        return true
    }
}

private struct MiniPlayerDock: View {
    @EnvironmentObject private var session: PlayerMiniSession
    @State private var corner: Corner = .bottomTrailing
    @GestureState private var dragOffset: CGSize = .zero

    private enum Corner {
        case topLeading, topTrailing, bottomLeading, bottomTrailing
    }

    private let dockWidth: CGFloat = 196
    private let dockHeight: CGFloat = 150

    var body: some View {
        GeometryReader { geometry in
            if let stream = session.activeStream,
               let url = URL(string: stream.url) {
                let x = horizontalPosition(in: geometry.size.width)
                let y = verticalPosition(in: geometry.size.height, insets: geometry.safeAreaInsets)

                VStack(spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        Group {
                            if isWebStream(stream) {
                                WebStreamPlayer(url: url, headers: stream.headers, session: session.webSession)
                            } else {
                                NativeVideoPlayer(
                                    url: url,
                                    headers: stream.headers,
                                    manifestType: stream.manifestType,
                                    drm: stream.drm,
                                    playbackController: session.playback
                                )
                            }
                        }
                        .frame(width: dockWidth, height: 108)
                        .background(Color.black)
                        .contentShape(Rectangle())
                        .onTapGesture { session.expand() }

                        Text(stream.channelName.isEmpty ? stream.title : stream.channelName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.62), in: Capsule())
                            .padding(6)
                            .allowsHitTesting(false)
                    }

                    HStack(spacing: 8) {
                        Button { session.playback.togglePlay() } label: {
                            Image(systemName: session.playback.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 13, weight: .bold))
                                .frame(width: 28, height: 28)
                        }
                        .accessibilityLabel(session.playback.isPlaying ? "Tạm dừng" : "Phát")

                        Text(stream.title.isEmpty ? stream.channelName : stream.title)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Button { session.expand() } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(width: 26, height: 28)
                        }
                        .accessibilityLabel("Mở trình phát")

                        Button { session.endPlayback(notifyParent: true) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 24, height: 28)
                        }
                        .accessibilityLabel("Đóng trình phát")
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .frame(height: dockHeight - 108)
                    .background(Color(red: 0.06, green: 0.08, blue: 0.13))
                }
                .frame(width: dockWidth, height: dockHeight)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(0.2), lineWidth: 1))
                .shadow(color: .black.opacity(0.4), radius: 12, y: 5)
                .position(x: x + dragOffset.width, y: y + dragOffset.height)
                .gesture(
                    DragGesture(minimumDistance: 8)
                        .updating($dragOffset) { value, state, _ in
                            state = value.translation
                        }
                        .onEnded { value in
                            let finalX = x + value.translation.width
                            let finalY = y + value.translation.height
                            corner = nearestCorner(x: finalX, y: finalY, size: geometry.size, insets: geometry.safeAreaInsets)
                        }
                )
                .animation(.spring(response: 0.32, dampingFraction: 0.82), value: corner)
                .transition(.scale(scale: 0.88).combined(with: .opacity))
            }
        }
        .ignoresSafeArea()
        .zIndex(20)
    }

    private func horizontalPosition(in width: CGFloat) -> CGFloat {
        switch corner {
        case .topLeading, .bottomLeading: return dockWidth / 2 + 12
        case .topTrailing, .bottomTrailing: return width - dockWidth / 2 - 12
        }
    }

    private func verticalPosition(in height: CGFloat, insets: EdgeInsets) -> CGFloat {
        switch corner {
        case .topLeading, .topTrailing: return insets.top + dockHeight / 2 + 82
        case .bottomLeading, .bottomTrailing: return height - insets.bottom - dockHeight / 2 - 104
        }
    }

    private func nearestCorner(x: CGFloat, y: CGFloat, size: CGSize, insets: EdgeInsets) -> Corner {
        let left = dockWidth / 2 + 12
        let right = size.width - dockWidth / 2 - 12
        let top = insets.top + dockHeight / 2 + 82
        let bottom = size.height - insets.bottom - dockHeight / 2 - 104
        let candidates: [(Corner, CGFloat, CGFloat)] = [
            (.topLeading, left, top), (.topTrailing, right, top),
            (.bottomLeading, left, bottom), (.bottomTrailing, right, bottom)
        ]
        return candidates.min {
            hypot($0.1 - x, $0.2 - y) < hypot($1.1 - x, $1.2 - y)
        }?.0 ?? .bottomTrailing
    }

    private func isWebStream(_ stream: PlayableStream) -> Bool {
        let manifest = stream.manifestType.lowercased()
        if stream.isNativePlayable || stream.isDirectHls || stream.isMpdStream
            || manifest.contains("hls") || manifest.contains("mpegurl")
            || manifest.contains("mpd") || manifest.contains("dash") {
            return false
        }
        return true
    }
}

public struct ContentView: View {

    @EnvironmentObject private var playlistModel: PlaylistViewModel
    @EnvironmentObject private var movieModel: MovieViewModel
    @StateObject private var miniPlayerSession = PlayerMiniSession()

    @State private var selectedTab: PhoneTab = .sports
    @State private var isShowingGlobalSearch = false

    public init() {}

    public var body: some View {
        ZStack {
            KienplayerPalette.backgroundGradient.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                Group {
                    if isShowingGlobalSearch {
                        GlobalSearchView(
                            onBack: { isShowingGlobalSearch = false },
                            onOpenMovie: { slug in
                                isShowingGlobalSearch = false
                                movieModel.openDetail(slug: slug)
                            }
                        )
                    } else if let detail = movieModel.detail {
                        MovieDetailView(detail: detail)
                    } else if movieModel.isLoadingDetail, movieModel.selectedSlug != nil {
                        MovieDetailLoadingView(onBack: { movieModel.closeDetail() })
                    } else {
                        switch selectedTab {
                        case .sports: SportTab()
                        case .tv: TelevisionTab()
                        case .movies: MoviesTabView()
                        case .favorites: FavoritesTab()
                        case .history: HistoryTab()
                        case .about: AboutTab()
                        case .search: EmptyView()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                PhoneTabBar(selection: $selectedTab)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .overlay {
            if miniPlayerSession.isMiniPlayerVisible {
                MiniPlayerDock()
                    .environmentObject(miniPlayerSession)
            }
        }
        .environmentObject(miniPlayerSession)
        .fullScreenCover(isPresented: $miniPlayerSession.isRestoredPlayerPresented, onDismiss: {
            if miniPlayerSession.activeStream != nil && !miniPlayerSession.isMiniPlayerVisible {
                miniPlayerSession.endPlayback(notifyParent: true)
            }
        }) {
            restoredPlayer
                .environmentObject(miniPlayerSession)
                .environmentObject(playlistModel)
                .environmentObject(movieModel)
        }
        .onChange(of: selectedTab) { _ in
            isShowingGlobalSearch = false
            if movieModel.detail != nil || movieModel.selectedSlug != nil {
                movieModel.closeDetail()
            }
        }
    }

    @ViewBuilder
    private var restoredPlayer: some View {
        if let stream = miniPlayerSession.isMovie
            ? (movieModel.activePlayerStream ?? miniPlayerSession.activeStream)
            : miniPlayerSession.activeStream {
            PlayerContainerView(
                stream: stream,
                channel: miniPlayerSession.channel,
                availableStreams: miniPlayerSession.availableStreams,
                onSelectStream: { miniPlayerSession.selectStream($0) },
                streamGroupID: miniPlayerSession.streamGroupID,
                isMovie: miniPlayerSession.isMovie,
                movieEpisodes: miniPlayerSession.movieEpisodes,
                selectedMovieEpisodeIndex: miniPlayerSession.selectedMovieEpisodeIndex,
                onSelectMovieEpisode: { miniPlayerSession.selectEpisode($0) },
                isFavorite: miniPlayerSession.isFavorite,
                onToggleFavorite: { miniPlayerSession.toggleFavorite() }
            )
        } else {
            Color.black.ignoresSafeArea()
        }
    }

    private var navigationSubtitle: String {
        if isShowingGlobalSearch { return "Tìm kiếm toàn bộ nguồn" }
        if movieModel.isLoadingDetail { return "Đang tải chi tiết phim…" }
        if let detail = movieModel.detail { return detail.resolvedItem.name }
        switch selectedTab {
        case .sports:
            if playlistModel.isLoading && playlistModel.rootPlaylist == nil { return "Đang tải danh sách…" }
            if playlistModel.isAtProviderRoot { return "\(playlistModel.sportsProviders.count) nguồn phát khả dụng" }
            return playlistModel.playlist?.name ?? "Nguồn thể thao"
        case .tv:
            if (playlistModel.isLoading && playlistModel.rootPlaylist == nil) || playlistModel.isLoadingTelevisionPlaylist { return "Đang tải danh sách…" }
            let groups = playlistModel.televisionPlaylist?.groups ?? playlistModel.tvProvider?.groups ?? []
            if let selectedID = playlistModel.selectedTelevisionGroupID,
               let selected = groups.first(where: { $0.id == selectedID }) {
                return selected.name
            }
            let count = groups.reduce(0) { $0 + ($1.channels?.count ?? 0) }
            return groups.isEmpty ? "Danh mục truyền hình" : "\(groups.count) mục con • \(count) kênh"
        case .movies:
            return movieModel.isLoading ? "Đang tải phim KKPhim…" : "KKPhim • Trang \(max(movieModel.currentPage, 1))/\(max(movieModel.totalPages, 1))"
        case .favorites:
            return "\(playlistModel.favorites.count + movieModel.favorites.count) mục đã lưu"
        case .history:
            return "\(playlistModel.watchHistory.count + movieModel.watchHistory.count) vừa xem"
        case .about:
            return "Thông tin & cộng đồng"
        case .search:
            return "Tìm kiếm toàn bộ nguồn"
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Image("BrandLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                Text("KhoiAptv")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                Text(navigationSubtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(KienplayerPalette.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            topIconPillButton(systemIcon: "arrow.clockwise", label: "Làm mới nguồn") {
                switch selectedTab {
                case .movies:
                    Task { await movieModel.loadPage(1, append: false) }
                case .sports, .tv:
                    if selectedTab == .tv { playlistModel.refreshTelevisionPlaylist() }
                    else { playlistModel.refreshPlaylist() }
                case .favorites, .history, .about, .search:
                    break
                }
            }
            topIconPillButton(systemIcon: "magnifyingglass", label: "Tìm kiếm tất cả") {
                isShowingGlobalSearch = true
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 7)
        .padding(.bottom, 8)
        .background(KienplayerPalette.backgroundGradient)
    }

    private func topIconPillButton(systemIcon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemIcon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
                .frame(width: 40, height: 40)
                .background(KienplayerPalette.card, in: Circle())
                .overlay(Circle().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct InlineSearchField: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(KienplayerPalette.secondary)
            TextField(prompt, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Xóa nội dung tìm kiếm")
            }
        }
        .font(.system(size: 16))
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(KienplayerPalette.card.opacity(0.72), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
    }
}

// MARK: - Thể thao

struct SportTab: View {

    @EnvironmentObject private var model: PlaylistViewModel
    @State private var query = ""
    @State private var showSettings = false
    @State private var selectedSport = "all"

    private var isProviderDirectory: Bool { model.activeProviderID == nil }

    private let sportsAccents = ["#10B981", "#38BDF8", "#F59E0B", "#EC4899", "#8B5CF6", "#22D3EE"]
    private let sportFilters = [
        SportFilterOption(slug: "all", title: "Mọi môn", icon: "🌐"),
        SportFilterOption(slug: "football", title: "Bóng đá", icon: "⚽"),
        SportFilterOption(slug: "basketball", title: "Bóng rổ", icon: "🏀"),
        SportFilterOption(slug: "tennis", title: "Quần vợt", icon: "🎾"),
        SportFilterOption(slug: "volleyball", title: "Bóng chuyền", icon: "🏐"),
        SportFilterOption(slug: "badminton", title: "Cầu lông", icon: "🏸"),
        SportFilterOption(slug: "esports", title: "Esports", icon: "🎮")
    ]

    private var filteredSportsProviders: [Playlist] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return model.sportsProviders }
        return model.sportsProviders.filter { $0.name.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.activeProviderID != nil, !model.sportsProviders.isEmpty {
                HStack(spacing: 10) {
                    Button {
                        query = ""
                        model.returnToProvidersRoot()
                    } label: {
                        Label("Nguồn Thể Thao", systemImage: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .background(KienplayerPalette.card, in: Capsule())
                            .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 6)
                    Text(navigationTitle)
                        .font(.system(size: 17, weight: .bold))
                        .lineLimit(1)
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(KienplayerPalette.card, in: Circle())
                            .overlay(Circle().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 8)
            } else if !isProviderDirectory {
                HStack {
                    Text("Thể Thao")
                        .font(.system(size: 18, weight: .bold))
                    Spacer()
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(KienplayerPalette.card, in: Circle())
                            .overlay(Circle().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 8)
            }

            if !isProviderDirectory {
                InlineSearchField(text: $query, prompt: "Tìm kênh, đội, giải đấu…")
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }

            Group {
                if model.isLoading && model.rootPlaylist == nil && model.playlist == nil {
                    ProgressView("ĐANG TẢI PLAYLIST…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.isAtProviderRoot {
                    providerDirectory
                } else if let playlist = model.playlist {
                    playlistContent(playlist)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)
                        Text("Không tải được danh sách").font(.headline)
                        Text(model.errorMessage ?? "Thử làm mới sau.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Thử lại") { model.loadLivePlaylist() }
                            .buttonStyle(.bordered)
                    }
                    .padding()
                }
            }
        }
        .onChange(of: query) { model.searchQuery = $0 }
        .onAppear { model.searchQuery = query }
        .sheet(isPresented: $showSettings) {
            PlaylistSettingsView()
        }
        .confirmationDialog("Chọn nguồn phát", isPresented: $model.showStreamPicker, titleVisibility: .visible) {
            ForEach(model.availableStreams, id: \.id) { stream in
                Button(stream.title) { model.switchStream(to: stream) }
            }
            Button("Đóng", role: .cancel) {}
        }
        .overlay(alignment: .top) {
            if model.isLoadingStream {
                ProgressView("Đang tìm luồng phát…")
                    .padding(10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
            }
        }
        .fullScreenCover(item: Binding(
            get: { model.selectedStream.map { StreamBox(stream: $0) } },
            set: { if $0 == nil { model.selectedStream = nil } })) { box in
            PlayerContainerView(stream: box.stream, channel: model.currentChannel)
        }
    }

    private var navigationTitle: String {
        model.activeProviderID == nil ? "Thể Thao" : (model.playlist?.name ?? "Thể Thao")
    }

    private var sportFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    selectedSport = "all"
                } label: {
                    Text("Tất cả trận")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 42)
                        .background(KienplayerPalette.card, in: Capsule())
                        .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)

                ForEach(sportFilters) { filter in
                    Button {
                        selectedSport = filter.slug
                    } label: {
                        Text("\(filter.icon)  \(filter.title)")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(selectedSport == filter.slug ? .white : KienplayerPalette.secondary)
                            .padding(.horizontal, 14)
                            .frame(height: 42)
                            .background(
                                selectedSport == filter.slug ? KienplayerPalette.activeGradient : LinearGradient(colors: [KienplayerPalette.card, KienplayerPalette.card], startPoint: .leading, endPoint: .trailing),
                                in: Capsule()
                            )
                            .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: selectedSport == filter.slug ? 0 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.bottom, 8)
    }

    private func filteredSportChannels(in group: GroupItem) -> [Channel] {
        model.filteredChannels(in: group).filter { channel in
            let matchesSport = selectedSport == "all" || matchesSelectedSport(channel)
            return matchesSport
        }
    }

    private func matchesSelectedSport(_ channel: Channel) -> Bool {
        let text = "\(channel.detectedSport) \(channel.sport ?? "") \(channel.subtitle ?? "") \(channel.name) \(channel.homeTeam ?? "") \(channel.awayTeam ?? "")".lowercased()
        let terms: [String]
        switch selectedSport.lowercased() {
        case "football": terms = ["football", "soccer", "bóng đá", "futbol"]
        case "basketball": terms = ["basketball", "bóng rổ", "nba", "wnba", "g league"]
        case "tennis": terms = ["tennis", "quần vợt"]
        case "volleyball": terms = ["volleyball", "bóng chuyền", "volley"]
        case "badminton": terms = ["badminton", "cầu lông", "bwf"]
        case "esports": terms = ["esports", "lol", "dota", "csgo"]
        default: terms = [selectedSport]
        }
        return terms.contains { text.localizedCaseInsensitiveContains($0) }
    }

    private func uniqueChannels(_ channels: [Channel]) -> [Channel] {
        var seen = Set<String>()
        return channels.filter { seen.insert($0.id).inserted }
    }

    private var providerDirectory: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 9) {
                if !filteredSportsProviders.isEmpty {
                    Text("\(model.sportsProviders.count) NGUỒN THỂ THAO")
                        .font(.system(size: 13, weight: .heavy))
                        .tracking(0.9)
                        .foregroundStyle(KienplayerPalette.accent)
                        .padding(.bottom, 3)
                    ForEach(filteredSportsProviders.indices, id: \.self) { index in
                        providerCard(filteredSportsProviders[index], accentHex: sportsAccents[index % sportsAccents.count])
                    }
                    Button { showSettings = true } label: {
                        Label("Cài đặt nguồn", systemImage: "gearshape")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(KienplayerPalette.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(model.sportsProviders.isEmpty ? "Chưa có nguồn thể thao." : "Không tìm thấy nguồn phù hợp.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            }
            .padding(.horizontal, 9)
            .padding(.top, 7)
            .padding(.bottom, 14)
        }
        .refreshable { model.refreshPlaylist() }
    }

    @ViewBuilder
    private func playlistContent(_ playlist: Playlist) -> some View {
        let allChannels = uniqueChannels((playlist.groups ?? []).flatMap { filteredSportChannels(in: $0) })
        let matchChannels = allChannels.filter(isMatchChannel)
        let liveChannels = matchChannels.filter { $0.isMatchLive || $0.isLive == true }
        let upcomingChannels = matchChannels.filter { !$0.isMatchLive && $0.isLive != true }
        let totalCount = matchChannels.count
        let matchIDs = Set(matchChannels.map(\.id))
        VStack(spacing: 0) {
            sportFilterBar
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text("\(totalCount) TRẬN ĐẤU (GIỮ ĐỂ YÊU THÍCH)")
                        .font(.system(size: 13, weight: .heavy))
                        .tracking(0.8)
                        .foregroundStyle(KienplayerPalette.accent)
                    if !liveChannels.isEmpty {
                        matchSectionTitle("🔥 Đang Phát Trực Tiếp (\(liveChannels.count) trận)", count: liveChannels.count)
                        ForEach(liveChannels, id: \.id) { channel in
                            ChannelCardView(
                                channel: channel,
                                isFavorite: model.isFavorite(channel.id),
                                onToggleFavorite: { model.toggleFavorite(channel) }
                            ) { model.playChannel(channel) }
                        }
                    }
                    if !upcomingChannels.isEmpty {
                        matchSectionTitle("⏰ Lịch Thi Đấu Sắp Tới (\(upcomingChannels.count) trận)", count: upcomingChannels.count)
                        ForEach(upcomingChannels, id: \.id) { channel in
                            ChannelCardView(
                                channel: channel,
                                isFavorite: model.isFavorite(channel.id),
                                onToggleFavorite: { model.toggleFavorite(channel) }
                            ) { model.playChannel(channel) }
                        }
                    }
                    ForEach(playlist.groups ?? [], id: \.id) { group in
                        let containsNonMatchChannels = filteredSportChannels(in: group).contains { !isMatchChannel($0) }
                        if containsNonMatchChannels || !(group.groups ?? []).isEmpty {
                            groupSection(group, excludingIDs: matchIDs)
                        }
                    }
                    let hasSubProviders = (playlist.groups ?? []).contains { !($0.groups ?? []).isEmpty }
                    if totalCount == 0 && allChannels.isEmpty && !hasSubProviders {
                        Text(query.isEmpty ? "Không có trận đấu trong nguồn này." : "Không tìm thấy trận phù hợp.")
                            .font(.system(size: 14))
                            .foregroundStyle(KienplayerPalette.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .refreshable { model.refreshPlaylist() }
    }

    private func matchSectionTitle(_ title: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 8)
            Text("\(count) mục")
                .font(.system(size: 13))
                .foregroundStyle(KienplayerPalette.secondary)
        }
        .padding(.top, 4)
        .padding(.bottom, 1)
    }

    private func isMatchChannel(_ channel: Channel) -> Bool {
        channel.type?.localizedCaseInsensitiveContains("match") == true
            || !(channel.homeTeam ?? "").isEmpty
            || !(channel.awayTeam ?? "").isEmpty
    }

    @ViewBuilder
    private func groupSection(_ group: GroupItem, excludingIDs: Set<String> = []) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(group.name).font(.headline)
                Spacer()
                if let channels = group.channels, !channels.isEmpty {
                    Text("\(channels.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let groupChannels = group.channels, !groupChannels.isEmpty {
                let channels = filteredSportChannels(in: group).filter { !excludingIDs.contains($0.id) }
                let isMatchGroup = channels.contains {
                    !($0.homeTeam ?? "").isEmpty || !($0.awayTeam ?? "").isEmpty
                }
                if isMatchGroup {
                    LazyVStack(spacing: 12) {
                        ForEach(channels, id: \.id) { channel in
                            ChannelCardView(
                                channel: channel,
                                isFavorite: model.isFavorite(channel.id),
                                onToggleFavorite: { model.toggleFavorite(channel) }
                            ) { model.playChannel(channel) }
                                .frame(maxWidth: .infinity)
                            .contextMenu {
                                Button {
                                    model.toggleFavorite(channel)
                                } label: {
                                    Label(model.isFavorite(channel.id) ? "Bỏ yêu thích" : "Thêm yêu thích", systemImage: "star")
                                }
                            }
                        }
                    }
                } else if group.display == "vertical" || group.display == "thumbnail-only" {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 12) {
                        ForEach(channels, id: \.id) { channel in
                            ChannelCardView(
                                channel: channel,
                                isFavorite: model.isFavorite(channel.id),
                                onToggleFavorite: { model.toggleFavorite(channel) }
                            ) {
                                model.playChannel(channel)
                            }
                            .contextMenu {
                                Button {
                                    model.toggleFavorite(channel)
                                } label: {
                                    Label(model.isFavorite(channel.id) ? "Bỏ yêu thích" : "Thêm yêu thích", systemImage: "star")
                                }
                            }
                        }
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            ForEach(channels, id: \.id) { channel in
                                ChannelCardView(
                                    channel: channel,
                                    isFavorite: model.isFavorite(channel.id),
                                    onToggleFavorite: { model.toggleFavorite(channel) }
                                ) { model.playChannel(channel) }
                                    .contextMenu {
                                        Button {
                                            model.toggleFavorite(channel)
                                        } label: {
                                    Label(model.isFavorite(channel.id) ? "Bỏ yêu thích" : "Thêm yêu thích", systemImage: "star")
                                        }
                                    }
                            }
                        }
                    }
                }
            }

            ForEach(group.groups ?? [], id: \.id) { subProvider in
                Button { model.openSubProvider(subProvider) } label: {
                    HStack(spacing: 10) {
                        if let imageURL = subProvider.image?.url, let url = URL(string: imageURL) {
                            AsyncImage(url: url) { image in
                                image.resizable().scaledToFit()
                            } placeholder: {
                                Image(systemName: "play.rectangle").foregroundStyle(.secondary)
                            }
                            .frame(width: 38, height: 38)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        Text(subProvider.name).font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .padding(12)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }

    private func providerCard(_ provider: Playlist, accentHex: String) -> some View {
        let channels = uniqueChannels((provider.groups ?? []).flatMap { $0.channels ?? [] })
        let channelCount = channels.count
        let liveCount = channels.filter { $0.isMatchLive || $0.isLive == true }.count
        let subtitle = "\(channelCount) trận • \(liveCount) LIVE"
        let badge = liveCount > 0 ? "\(liveCount) LIVE" : ""

        return PhoneSourceCardView(
            title: provider.name,
            subtitle: subtitle,
            accentHex: accentHex,
            badgeText: badge
        ) {
            query = ""
            selectedSport = "all"
            model.openProvider(provider)
        }
    }
}

// MARK: - Truyền hình

struct TelevisionTab: View {

    @EnvironmentObject private var model: PlaylistViewModel
    @State private var query = ""

    private let accents = ["#38BDF8", "#60A5FA", "#818CF8", "#2DD4BF", "#A78BFA", "#0EA5E9"]

    private var provider: Playlist? { model.televisionPlaylist ?? model.tvProvider }
    private var selectedGroupID: String? { model.selectedTelevisionGroupID }

    private var selectedGroup: GroupItem? {
        (provider?.groups ?? []).first { $0.id == selectedGroupID }
    }

    private var visibleGroups: [GroupItem] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return provider?.groups ?? [] }
        return (provider?.groups ?? []).filter { group in
            group.name.localizedCaseInsensitiveContains(term)
                || (group.channels ?? []).contains { $0.name.localizedCaseInsensitiveContains(term) }
        }
    }

    private var visibleChannels: [Channel] {
        let channels = selectedGroup?.channels ?? []
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return channels }
        return channels.filter {
            $0.name.localizedCaseInsensitiveContains(term)
                || ($0.subtitle ?? "").localizedCaseInsensitiveContains(term)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let selectedGroup {
                HStack(spacing: 10) {
                    Button {
                        model.selectedTelevisionGroupID = nil
                        query = ""
                    } label: {
                        Label("Nguồn", systemImage: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .background(KienplayerPalette.card, in: Capsule())
                            .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 8)
                    Text(selectedGroup.name)
                        .font(.system(size: 18, weight: .bold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 8)
            }

            if selectedGroupID != nil {
                InlineSearchField(text: $query, prompt: "Tìm kênh, đội, giải đấu…")
                    .padding(.horizontal, 12)
                    .padding(.bottom, 9)
            }

            Group {
                if (model.isLoading && model.rootPlaylist == nil) || model.isLoadingTelevisionPlaylist {
                    ProgressView("ĐANG TẢI DANH SÁCH…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if selectedGroup != nil {
                    channelDirectory()
                } else if let provider {
                    categoryDirectory(provider)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "tv").font(.system(size: 34)).foregroundStyle(.secondary)
                        Text("Chưa có nguồn truyền hình trong playlist").font(.headline)
                        Text(model.televisionErrorMessage ?? model.errorMessage ?? "Hãy tải lại danh sách nguồn.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("Thử lại") { model.loadLivePlaylist() }.buttonStyle(.bordered)
                    }
                    .padding()
                }
            }
        }
        .onAppear {
            if model.rootPlaylist == nil {
                if !model.isLoading { model.loadLivePlaylist() }
            } else {
                model.loadTelevisionPlaylist()
            }
        }
        .onChange(of: model.tvProvider?.id) { _ in model.loadTelevisionPlaylist() }
        .confirmationDialog("Chọn nguồn phát", isPresented: $model.showStreamPicker, titleVisibility: .visible) {
            ForEach(model.availableStreams, id: \.id) { stream in
                Button(stream.title) { model.switchStream(to: stream) }
            }
            Button("Đóng", role: .cancel) {}
        }
        .overlay(alignment: .top) {
            if model.isLoadingStream {
                ProgressView("Đang tìm luồng phát…")
                    .padding(10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
            }
        }
        .fullScreenCover(item: Binding(
            get: { model.selectedStream.map { StreamBox(stream: $0) } },
            set: { if $0 == nil { model.selectedStream = nil } })) { box in
            PlayerContainerView(stream: box.stream, channel: model.currentChannel)
        }
    }

    private func categoryDirectory(_ provider: Playlist) -> some View {
        let groups = visibleGroups
        let channelCount = (provider.groups ?? []).reduce(0) { $0 + ($1.channels?.count ?? 0) }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("\((provider.groups ?? []).count) DANH MỤC • \(channelCount) KÊNH")
                    .font(.system(size: 13, weight: .heavy))
                    .tracking(0.9)
                    .foregroundStyle(KienplayerPalette.accent)
                    .padding(.bottom, 4)
                ForEach(groups.indices, id: \.self) { index in
                    let group = groups[index]
                    PhoneSourceCardView(
                        title: group.name,
                        subtitle: "\(group.channels?.count ?? 0) kênh truyền hình",
                        accentHex: accents[index % accents.count],
                        badgeText: ""
                    ) {
                        model.selectedTelevisionGroupID = group.id
                    }
                }
                if groups.isEmpty {
                    Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "Playlist chưa có danh mục truyền hình nào."
                         : "Không tìm thấy danh mục phù hợp.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 16)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .refreshable { model.refreshTelevisionPlaylist() }
    }

    private func channelDirectory() -> some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(selectedGroup?.name ?? "Truyền hình")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text("\(visibleChannels.count) mục")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(KienplayerPalette.secondary)
                }
                .padding(.horizontal, 4)

                ForEach(visibleChannels, id: \.id) { channel in
                    TelevisionChannelRow(
                        channel: channel,
                        category: selectedGroup?.name ?? "TV",
                        baseURL: provider?.url,
                        isFavorite: model.isFavorite(channel.id),
                        onToggleFavorite: { model.toggleFavorite(channel) },
                        onPlay: { model.playChannel(channel, baseURL: provider?.url) }
                    )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            if visibleChannels.isEmpty {
                Text("Danh mục này chưa có kênh phù hợp.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 18)
            }
        }
        .refreshable { model.refreshTelevisionPlaylist() }
    }
}

private struct TelevisionChannelRow: View {
    let channel: Channel
    let category: String
    var baseURL: String? = nil
    let isFavorite: Bool
    let onToggleFavorite: () -> Void
    let onPlay: () -> Void
    @EnvironmentObject private var model: PlaylistViewModel

    private var logoURL: URL? {
        let raw = channel.image?.url ?? channel.homeLogo ?? channel.awayLogo ?? ""
        return URL(string: raw)
    }

    private var sourceDescription: String {
        if model.resolvingStreamIDs.contains(channel.id) { return "ĐANG TÌM NGUỒN PHÁT…" }
        let count = model.sourceCount(for: channel)
        if count > 0 { return "\(count) nguồn phát dự phòng" }
        return channel.href?.isEmpty == false ? "CHẠM PHÁT ĐỂ TÌM NGUỒN" : "CHƯA CÓ NGUỒN PHÁT"
    }

    var body: some View {
        HStack(spacing: 10) {
            AsyncImage(url: logoURL) { image in
                image.resizable().scaledToFit().padding(5)
            } placeholder: {
                Image(systemName: "tv.fill")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(KienplayerPalette.secondary)
            }
            .frame(width: 94, height: 58)
                .background(KienplayerPalette.background, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture(perform: onPlay)

            VStack(alignment: .leading, spacing: 5) {
                Text(channel.name)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Label("LIVE", systemImage: "circle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Color(red: 1, green: 0.43, blue: 0.55))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.25, green: 0.08, blue: 0.16), in: Capsule())
                    Text(category.uppercased())
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Color(red: 0.67, green: 0.72, blue: 1))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.12, green: 0.16, blue: 0.31), in: Capsule())
                }
                Text(sourceDescription)
                    .font(.system(size: 11.5))
                    .foregroundStyle(KienplayerPalette.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onToggleFavorite) {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(isFavorite ? Color.yellow : KienplayerPalette.secondary)
                    .frame(width: 28, height: 40)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFavorite ? "Bỏ yêu thích" : "Thêm yêu thích")

            Button(action: onPlay) {
                Image(systemName: "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(KienplayerPalette.accent)
                    .frame(width: 40, height: 40)
                    .background(Color(red: 0.035, green: 0.20, blue: 0.30), in: Circle())
                    .overlay(Circle().stroke(Color(red: 0.08, green: 0.45, blue: 0.61), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Phát \(channel.name)")
        }
        .padding(10)
        .background(KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
        .contentShape(Rectangle())
        .task(id: channel.id) {
            await model.prefetchStreams(for: channel, baseURL: baseURL)
        }
    }
}

private struct SportFilterOption: Identifiable {
    let slug: String
    let title: String
    let icon: String
    var id: String { slug }
}

struct StreamBox: Identifiable {
    let stream: PlayableStream
    var id: String { stream.id }
}

// MARK: - Thẻ kênh / trận

struct ChannelCardView: View {

    @EnvironmentObject private var model: PlaylistViewModel

    let channel: Channel
    var compact = false
    var isFavorite = false
    var onToggleFavorite: (() -> Void)? = nil
    var onPlay: () -> Void = {}

    private var imageURL: URL? {
        URL(string: channel.image?.url ?? channel.homeLogo ?? channel.awayLogo ?? "")
    }

    private var isMatch: Bool {
        channel.type?.localizedCaseInsensitiveContains("match") == true
            || !(channel.homeTeam ?? "").isEmpty
            || !(channel.awayTeam ?? "").isEmpty
    }

    private var isLive: Bool { channel.isMatchLive || channel.isLive == true }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onPlay) {
                Group {
                    if compact {
                        compactChannelCard
                    } else if isMatch {
                        matchCard
                    } else {
                        regularChannelCard
                    }
                }
                .foregroundStyle(.white)
                .padding(compact ? 8 : 12)
                .frame(width: compact ? nil : (isMatch ? nil : 220), alignment: .leading)
                .frame(maxWidth: compact || isMatch ? .infinity : nil, alignment: .leading)
                .background(KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 17))
                .overlay {
                    RoundedRectangle(cornerRadius: 17)
                        .stroke(KienplayerPalette.cardBorder, lineWidth: 1)
                }
            }
            .buttonStyle(.plain)

            if let onToggleFavorite {
                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.system(size: isMatch ? 16 : 15, weight: .semibold))
                        .foregroundStyle(isFavorite ? Color.yellow : .white.opacity(0.72))
                        .frame(width: isMatch ? 28 : 34, height: isMatch ? 28 : 34)
                        .background(isMatch ? Color.clear : Color.black.opacity(0.65), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(isMatch ? 9 : 7)
                .contentShape(Rectangle())
                .zIndex(2)
                .accessibilityLabel(isFavorite ? "Bỏ yêu thích" : "Thêm yêu thích")
                .accessibilityIdentifier("favorite-\(channel.id)")
            }
        }
        .task(id: channel.id) {
            guard isMatch else { return }
            await model.prefetchStreams(for: channel)
        }
    }

    private var compactChannelCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topLeading) {
                AsyncImage(url: imageURL) { image in
                    image.resizable().scaledToFit().padding(5)
                } placeholder: {
                    Image(systemName: "tv")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 72)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                if model.sourceCount(for: channel) > 1 {
                    Text("\(model.sourceCount(for: channel)) nguồn")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.78), in: Capsule())
                        .padding(4)
                }
            }
            Text(channel.name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(channel.subtitle ?? "Truyền hình")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var matchCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Text(isLive ? "● TRỰC TIẾP" : "LỊCH THI ĐẤU")
                    .font(.system(size: 10, weight: .heavy))
                    .tracking(0.2)
                    .foregroundStyle(isLive ? Color(red: 1, green: 0.43, blue: 0.55) : KienplayerPalette.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        isLive ? Color(red: 0.28, green: 0.09, blue: 0.16) : Color(red: 0.04, green: 0.17, blue: 0.25),
                        in: Capsule()
                    )
                Text(matchHeaderMetadata)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.trailing, onToggleFavorite == nil ? 0 : 34)

            HStack(spacing: 6) {
                teamColumn(name: channel.homeTeam ?? channel.name, logo: channel.homeLogo)
                VStack(spacing: 5) {
                    if let time = channel.matchTime, !time.isEmpty {
                        Text(time)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(Color(red: 1, green: 0.84, blue: 0.22))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.045), in: Capsule())
                            .overlay(Capsule().stroke(KienplayerPalette.cardBorder.opacity(0.9), lineWidth: 1))
                    }
                    Text("VS")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 46, height: 27)
                        .background(Color.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                }
                .frame(width: 58)
                teamColumn(name: channel.awayTeam ?? "", logo: channel.awayLogo)
            }

            Rectangle()
                .fill(Color.white.opacity(0.1))
                .frame(height: 1)

            HStack(spacing: 7) {
                Image(systemName: "play.fill")
                    .font(.system(size: 10, weight: .bold))
                Text("XEM NGAY")
                    .font(.system(size: 12, weight: .bold))
                Spacer()
                Text(model.sourceLabel(for: channel))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(KienplayerPalette.accent)
        }
    }

    private var matchHeaderMetadata: String {
        let competition = (channel.subtitle ?? channel.sport ?? "Thể thao")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let dateTime = (channel.displayMatchTime ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dateTime.isEmpty else { return competition }
        guard !competition.isEmpty else { return dateTime }
        if dateTime.localizedCaseInsensitiveContains(competition) { return dateTime }
        return "\(competition) · \(dateTime)"
    }

    private func teamColumn(name: String, logo: String?) -> some View {
        VStack(spacing: 6) {
            TeamBadgeView(logoURL: logo, teamName: name, size: 50)
            Text(name.isEmpty ? "—" : name)
                .font(.system(size: 13, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
    }

    private var regularChannelCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: imageURL) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Color.white.opacity(0.08)
            }
            .frame(width: 196, height: 110)
            .clipShape(RoundedRectangle(cornerRadius: 9))

            HStack(spacing: 6) {
                Text(channel.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isLive {
                    Text("LIVE")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.red, in: Capsule())
                }
            }
            if let subtitle = channel.subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

// MARK: - Phim

struct MoviesTabView: View {

    @EnvironmentObject private var model: MovieViewModel

    private let movieColumns = [
        GridItem(.flexible(), spacing: 9),
        GridItem(.flexible(), spacing: 9)
    ]

    private var visibleItems: [MovieItem] { model.items }
    private var selectedTypeTitle: String {
        KKPhimAPI.listTypes.first(where: { $0.slug == model.typeSlug })?.title ?? "Mới cập nhật"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(KKPhimAPI.listTypes, id: \.slug) { type in
                        Button {
                            model.searchQuery = ""
                            model.globalSearchResults = []
                            model.selectType(type.slug)
                        } label: {
                            Text(type.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(model.typeSlug == type.slug ? .white : KienplayerPalette.secondary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(
                                    model.typeSlug == type.slug ? KienplayerPalette.activeGradient : LinearGradient(colors: [KienplayerPalette.card, KienplayerPalette.card], startPoint: .leading, endPoint: .trailing),
                                    in: Capsule()
                                )
                                .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: model.typeSlug == type.slug ? 0 : 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
            }
            .padding(.top, 5)
            .padding(.bottom, 8)

            HStack(spacing: 8) {
                filterMenu(title: "Thể loại", value: model.categoryName.isEmpty ? "Tất cả" : model.categoryName, options: model.categories) { option in
                    model.searchQuery = ""
                    model.selectCategory(option)
                } onClear: {
                    model.categorySlug = ""
                    model.categoryName = ""
                    Task { await model.loadPage(1, append: false) }
                }
                filterMenu(title: "Quốc gia", value: model.countryName.isEmpty ? "Tất cả" : model.countryName, options: model.countries) { option in
                    model.searchQuery = ""
                    model.selectCountry(option)
                } onClear: {
                    model.countrySlug = ""
                    model.countryName = ""
                    Task { await model.loadPage(1, append: false) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    Text("\(model.totalItems) PHIM • TRANG \(max(model.currentPage, 1))/\(max(model.totalPages, 1)) (GIỮ ĐỂ YÊU THÍCH)")
                        .font(.system(size: 12, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(KienplayerPalette.accent)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)

                LazyVGrid(columns: movieColumns, spacing: 12) {
                    ForEach(visibleItems, id: \.id) { item in
                        Button { model.openDetail(slug: item.slug) } label: {
                            MovieRowCard(item: item)
                        }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    model.toggleFavorite(item)
                                } label: {
                            Label(model.isFavorite(item.id) ? "Bỏ yêu thích" : "Thêm yêu thích", systemImage: "star")
                                }
                            }
                            .onAppear { model.loadNextPageIfNeeded(currentItem: item) }
                    }
                }
                .padding(.horizontal, 10)
                }
                .padding(.top, 5)

                if model.isLoading {
                    ProgressView("Đang tải danh sách…").padding()
                }
                if let error = model.errorMessage, visibleItems.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
        }
        .task { model.loadInitial() }
    }

    private func filterMenu(
        title: String,
        value: String,
        options: [MovieFilterOption],
        onSelect: @escaping (MovieFilterOption) -> Void,
        onClear: @escaping () -> Void
    ) -> some View {
        Menu {
            Button("Tất cả") { onClear() }
            ForEach(options, id: \.slug) { option in
                Button(option.name) { onSelect(option) }
            }
        } label: {
            HStack(spacing: 6) {
                Text("\(title): \(value)")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(KienplayerPalette.accent)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
        }
        .frame(maxWidth: .infinity)
    }
}

extension MovieDetail {
    /// `item` trong metadata gốc là optional -> luôn có bản dùng được cho UI.
    var resolvedItem: MovieItem { item ?? MovieItem() }
}

struct MovieRowCard: View {
    let item: MovieItem

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topTrailing) {
                AsyncImage(url: item.posterImageUrl ?? item.displayImageUrl) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    KienplayerPalette.card
                }
        .aspectRatio(0.80, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12))

                if !item.quality.isEmpty {
                    Text(item.quality)
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.74), in: Capsule())
                        .padding(7)
                }
            }
            Text(item.name)
                .font(.system(size: 14, weight: .bold))
                .lineLimit(2)
            Text([item.year > 0 ? String(item.year) : "", item.episodeCurrent, item.lang].filter { !$0.isEmpty }.joined(separator: " • "))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(KienplayerPalette.accent)
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
    }
}

struct MovieDetailView: View {
    let detail: MovieDetail
    @EnvironmentObject private var model: MovieViewModel
    @State private var selectedServerIndex = 0
    @State private var selectedEpisodeIndex = 0

    private var item: MovieItem { detail.resolvedItem }
    private var savedProgress: SavedMovie? {
        model.watchHistory.first { $0.id == item.id || $0.slug == item.slug }
    }
    private var selectedServer: MovieServer? {
        guard detail.servers.indices.contains(selectedServerIndex) else { return nil }
        return detail.servers[selectedServerIndex]
    }
    private var posterURL: URL? { item.posterImageUrl ?? item.displayImageUrl }
    private var metadata: String {
        [item.year > 0 ? String(item.year) : "", item.quality, item.lang, item.time]
            .filter { !$0.isEmpty }
            .joined(separator: " • ")
    }
    private var statusText: String {
        let status = detail.status.trimmingCharacters(in: .whitespacesAndNewlines)
        return status.isEmpty ? item.episodeCurrent : status
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Button { model.closeDetail() } label: {
                        Label("Danh sách Phim", systemImage: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .background(KienplayerPalette.card, in: Capsule())
                            .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 8)

                    Button { model.toggleFavorite(item) } label: {
                        Label(
                            model.isFavorite(item.id) ? "Đã thích" : "Yêu thích",
                            systemImage: model.isFavorite(item.id) ? "star.fill" : "star"
                        )
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(model.isFavorite(item.id) ? Color.yellow : Color.white.opacity(0.92))
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(KienplayerPalette.card, in: Capsule())
                        .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                summaryCard

                if !detail.categories.isEmpty {
                    Text("Thể loại: \(detail.categories.joined(separator: ", "))")
                        .font(.system(size: 14))
                        .foregroundStyle(KienplayerPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !detail.countries.isEmpty {
                    Text("Quốc gia: \(detail.countries.joined(separator: ", "))")
                        .font(.system(size: 14))
                        .foregroundStyle(KienplayerPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !detail.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(detail.content)
                        .font(.system(size: 15))
                        .foregroundStyle(Color(red: 0.77, green: 0.81, blue: 0.88))
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }

                playbackSection
            }
            .padding(.horizontal, 11)
            .padding(.top, 3)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(KienplayerPalette.backgroundGradient)
        .fullScreenCover(isPresented: Binding(
            get: { model.activePlayerStream != nil },
            set: { if !$0 { model.closeMoviePlayer() } })) {
            if let stream = model.activePlayerStream {
                PlayerContainerView(
                    stream: stream,
                    channel: nil,
                    availableStreams: moviePlaybackOptions,
                    onSelectStream: { model.activePlayerStream = $0 },
                    streamGroupID: "movie:\(item.slug):\(selectedServerIndex):\(selectedEpisodeIndex)",
                    isMovie: true,
                    movieEpisodes: selectedServer?.episodes ?? [],
                    selectedMovieEpisodeIndex: selectedEpisodeIndex,
                    onSelectMovieEpisode: { episodeIndex in
                        guard selectedServer?.episodes.indices.contains(episodeIndex) == true else { return }
                        selectedEpisodeIndex = episodeIndex
                        model.playEpisode(
                            detail: detail,
                            serverIndex: selectedServerIndex,
                            episodeIndex: episodeIndex
                        )
                    },
                    isFavorite: model.isFavorite(item.id),
                    onToggleFavorite: { model.toggleFavorite(item) },
                    onDismiss: { model.closeMoviePlayer() }
                )
            }
        }
        .onAppear {
            selectedServerIndex = 0
            selectedEpisodeIndex = 0
            restorePlaybackPosition()
        }
        .onChange(of: item.id) { _ in
            selectedServerIndex = 0
            selectedEpisodeIndex = 0
            restorePlaybackPosition()
        }
        .onChange(of: model.watchHistory) { _ in restorePlaybackPosition() }
        .animation(.easeInOut(duration: 0.18), value: selectedServerIndex)
    }

    private var summaryCard: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: posterURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                KienplayerPalette.card
                    .overlay(Image(systemName: "film").foregroundStyle(KienplayerPalette.secondary))
            }
            .frame(width: 102, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .accessibilityLabel("Poster phim \(item.name)")

            VStack(alignment: .leading, spacing: 5) {
                Text(item.name)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)

                if !item.originName.isEmpty {
                    Text(item.originName)
                        .font(.system(size: 14))
                        .foregroundStyle(KienplayerPalette.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !metadata.isEmpty {
                    Text(metadata)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color(red: 1, green: 0.86, blue: 0.42))
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !statusText.isEmpty {
                    Text(statusText)
                        .font(.system(size: 13))
                        .foregroundStyle(KienplayerPalette.secondary)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
    }

    @ViewBuilder
    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: playFirstEpisode) {
                Label("Xem ngay\(resumeEpisode.map { " (\($0.name))" } ?? "")", systemImage: "play.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(KienplayerPalette.activeGradient, in: RoundedRectangle(cornerRadius: 13))
            }
            .buttonStyle(.plain)
            .disabled(!hasPlayableEpisode)
            .opacity(hasPlayableEpisode ? 1 : 0.5)

            if !detail.servers.isEmpty {
                if let selectedServer {
                    Text("DANH SÁCH TẬP • \(selectedServer.serverName) (\(selectedServer.episodes.count))")
                        .font(.system(size: 13, weight: .heavy))
                        .tracking(0.25)
                        .foregroundStyle(KienplayerPalette.accent)
                }

                if detail.servers.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(detail.servers.indices, id: \.self) { serverIndex in
                                Button {
                                    selectedServerIndex = serverIndex
                                    selectedEpisodeIndex = firstPlayableIndex(in: serverIndex) ?? 0
                                } label: {
                                    Text(detail.servers[serverIndex].serverName)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(selectedServerIndex == serverIndex ? .white : KienplayerPalette.secondary)
                                        .padding(.horizontal, 11)
                                        .frame(height: 32)
                                        .background(selectedServerIndex == serverIndex ? KienplayerPalette.activeGradient : LinearGradient(colors: [KienplayerPalette.card, KienplayerPalette.card], startPoint: .leading, endPoint: .trailing), in: Capsule())
                                        .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: selectedServerIndex == serverIndex ? 0 : 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if let selectedServer {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 82, maximum: 110), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                        ForEach(selectedServer.episodes.indices, id: \.self) { episodeIndex in
                            let episode = selectedServer.episodes[episodeIndex]
                            let isSelected = selectedEpisodeIndex == episodeIndex
                            Button {
                                selectedEpisodeIndex = episodeIndex
                                playEpisode(episodeIndex)
                            } label: {
                                Text(episode.name)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(isSelected ? .white : Color.white.opacity(0.9))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(isSelected ? Color(red: 0.10, green: 0.17, blue: 0.30) : KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(isSelected ? KienplayerPalette.accent.opacity(0.7) : KienplayerPalette.cardBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(episode.linkM3u8.isEmpty && episode.linkEmbed.isEmpty)
                        }
                    }
                }
            } else {
                Text("Danh sách tập chưa có nguồn phát.")
                    .font(.system(size: 13))
                    .foregroundStyle(KienplayerPalette.secondary)
            }
        }
        .padding(.top, 1)
    }

    private var hasPlayableEpisode: Bool {
        detail.servers.contains { server in
            server.episodes.contains { !$0.linkM3u8.isEmpty || !$0.linkEmbed.isEmpty }
        }
    }

    /// Build the real playback alternatives returned by KKPhim for the
    /// selected episode. The direct HLS URL is preferred; link_embed remains a
    /// usable web fallback so a bad HLS link does not strand the player.
    private var moviePlaybackOptions: [PlayableStream] {
        guard detail.servers.indices.contains(selectedServerIndex),
              detail.servers[selectedServerIndex].episodes.indices.contains(selectedEpisodeIndex) else {
            return model.activePlayerStream.map { [$0] } ?? []
        }
        let server = detail.servers[selectedServerIndex]
        let episode = server.episodes[selectedEpisodeIndex]
        let baseID = "\(item.slug)-\(selectedServerIndex)-\(selectedEpisodeIndex)"
        var options: [PlayableStream] = []

        let directValue = episode.linkM3u8.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: directValue), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            var stream = PlayableStream()
            stream.id = baseID
            stream.url = url.absoluteString
            stream.title = episode.name.isEmpty ? item.name : episode.name
            stream.channelName = item.name
            stream.channelSubtitle = server.serverName
            let isMpd = url.pathExtension.lowercased() == "mpd"
            stream.manifestType = isMpd ? "mpd" : "hls"
            stream.isMpdStream = isMpd
            stream.isDirectHls = !isMpd
            stream.isNativePlayable = true
            options.append(stream)
        }

        let embedValue = episode.linkEmbed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: embedValue),
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           !options.contains(where: { $0.url == url.absoluteString }) {
            var stream = PlayableStream()
            stream.id = options.isEmpty ? baseID : "\(baseID)-embed"
            stream.url = url.absoluteString
            stream.title = episode.name.isEmpty ? item.name : episode.name
            stream.channelName = item.name
            stream.channelSubtitle = server.serverName
            stream.manifestType = "web"
            options.append(stream)
        }

        if options.isEmpty, let activeStream = model.activePlayerStream {
            options.append(activeStream)
        }
        return options
    }

    private var resumeEpisode: MovieEpisode? {
        guard let server = selectedServer else { return nil }
        if let slug = savedProgress?.lastEpisodeSlug,
           let episode = server.episodes.first(where: { $0.slug == slug }) { return episode }
        if let name = savedProgress?.lastEpisodeName,
           let episode = server.episodes.first(where: { $0.name == name }) { return episode }
        guard server.episodes.indices.contains(selectedEpisodeIndex) else { return nil }
        return server.episodes[selectedEpisodeIndex]
    }

    private func firstPlayableIndex(in serverIndex: Int) -> Int? {
        guard detail.servers.indices.contains(serverIndex) else { return nil }
        return detail.servers[serverIndex].episodes.firstIndex {
            !$0.linkM3u8.isEmpty || !$0.linkEmbed.isEmpty
        }
    }

    private func restorePlaybackPosition() {
        guard let progress = savedProgress else {
            if let first = firstPlayableIndex(in: selectedServerIndex) {
                selectedEpisodeIndex = first
            }
            return
        }
        if let index = detail.servers.firstIndex(where: { $0.serverName == progress.lastServerName }) {
            selectedServerIndex = index
        }
        if let episodes = selectedServer?.episodes,
           let index = episodes.firstIndex(where: { $0.slug == progress.lastEpisodeSlug || $0.name == progress.lastEpisodeName }) {
            selectedEpisodeIndex = index
        } else if let first = firstPlayableIndex(in: selectedServerIndex) {
            selectedEpisodeIndex = first
        }
    }

    private func playFirstEpisode() {
        guard let server = selectedServer else { return }
        let index = resumeEpisode.flatMap { episode in server.episodes.firstIndex(of: episode) }
            ?? firstPlayableIndex(in: selectedServerIndex)
        if let index { playEpisode(index) }
    }

    private func playEpisode(_ episodeIndex: Int) {
        model.playEpisode(detail: detail, serverIndex: selectedServerIndex, episodeIndex: episodeIndex)
    }
}

private struct MovieDetailLoadingView: View {
    @EnvironmentObject private var model: MovieViewModel
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button(action: onBack) {
                    Label("Danh sách Phim", systemImage: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(KienplayerPalette.card, in: Capsule())
                        .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                Spacer()
            }
            if model.isLoadingDetail {
                ProgressView("Đang tải chi tiết phim…")
                    .tint(KienplayerPalette.accent)
                    .foregroundStyle(KienplayerPalette.secondary)
            } else {
                Text(model.errorMessage ?? "Không tải được chi tiết phim.")
                    .font(.system(size: 14))
                    .foregroundStyle(KienplayerPalette.secondary)
                    .multilineTextAlignment(.center)
                if let slug = model.selectedSlug {
                    Button("Thử lại") { model.openDetail(slug: slug) }
                        .buttonStyle(.borderedProminent)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(KienplayerPalette.backgroundGradient)
    }
}

// MARK: - Yêu thích / Lịch sử / Giới thiệu

struct FavoritesTab: View {
    @EnvironmentObject private var playlistModel: PlaylistViewModel
    @EnvironmentObject private var movieModel: MovieViewModel

    var body: some View {
        VStack(spacing: 0) {
            Button {
                    playlistModel.clearFavorites()
                    movieModel.clearFavorites()
            } label: {
                Text("Xóa tất cả yêu thích")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 15))
                    .overlay(RoundedRectangle(cornerRadius: 15).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(playlistModel.favorites.isEmpty && movieModel.favorites.isEmpty)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text("\(playlistModel.favorites.count) KÊNH/TRẬN • \(movieModel.favorites.count) PHIM ĐÃ LƯU")
                        .font(.system(size: 13, weight: .heavy))
                        .tracking(0.8)
                        .foregroundStyle(KienplayerPalette.accent)
                        .padding(.top, 8)
                    if playlistModel.favorites.isEmpty && movieModel.favorites.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "star").font(.title2).foregroundStyle(KienplayerPalette.secondary)
                            Text("Chưa có mục yêu thích").font(.subheadline.weight(.semibold))
                            Text("Kênh, trận đấu và phim đã lưu sẽ xuất hiện tại đây.")
                                .font(.caption).foregroundStyle(KienplayerPalette.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }
                    ForEach(playlistModel.favorites, id: \.id) { channel in
                        if channel.isTvChannel {
                            TelevisionChannelRow(
                                channel: channel,
                                category: channel.subtitle ?? "TV",
                                isFavorite: true,
                                onToggleFavorite: { playlistModel.toggleFavorite(channel) },
                                onPlay: { playlistModel.playChannel(channel) }
                            )
                        } else {
                            ChannelCardView(
                                channel: channel,
                                isFavorite: true,
                                onToggleFavorite: { playlistModel.toggleFavorite(channel) }
                            ) { playlistModel.playChannel(channel) }
                        }
                    }
                    ForEach(movieModel.favorites, id: \.id) { movie in
                        favoriteMovieRow(movie)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
        }
        .confirmationDialog("Chọn nguồn phát", isPresented: $playlistModel.showStreamPicker, titleVisibility: .visible) {
            ForEach(playlistModel.availableStreams, id: \.id) { stream in
                Button(stream.title) { playlistModel.switchStream(to: stream) }
            }
            Button("Đóng", role: .cancel) {}
        }
        .fullScreenCover(item: Binding(
            get: { playlistModel.selectedStream.map { StreamBox(stream: $0) } },
            set: { if $0 == nil { playlistModel.selectedStream = nil } })) { box in
            PlayerContainerView(stream: box.stream, channel: playlistModel.currentChannel)
        }
    }

    private func favoriteSubtitle(for movie: SavedMovie) -> String {
        var components: [String] = []
        if movie.year > 0 { components.append(String(movie.year)) }
        if !movie.episodeCurrent.isEmpty { components.append(movie.episodeCurrent) }
        if !movie.lang.isEmpty { components.append(movie.lang) }
        return components.joined(separator: " • ")
    }

    private func favoriteMovieRow(_ movie: SavedMovie) -> some View {
        let subtitle = favoriteSubtitle(for: movie)
        return SavedMovieRow(
            movie: movie,
            subtitle: subtitle,
            isFavorite: true,
            onOpen: { movieModel.openDetail(slug: movie.slug) },
            onToggleFavorite: { movieModel.toggleFavorite(movie) }
        )
    }
}

struct HistoryTab: View {
    @EnvironmentObject private var playlistModel: PlaylistViewModel
    @EnvironmentObject private var movieModel: MovieViewModel

    private enum Row: Identifiable {
        case channel(Channel, timestamp: Double)
        case movie(SavedMovie)

        var id: String {
            switch self {
            case .channel(let channel, _): return "channel-\(channel.id)"
            case .movie(let movie): return "movie-\(movie.id)"
            }
        }

        var timestamp: Double {
            switch self {
            case .channel(_, let timestamp): return timestamp
            case .movie(let movie): return movie.watchedAt
            }
        }
    }

    private var historyRows: [Row] {
        let channels = playlistModel.watchHistory.map {
            Row.channel($0, timestamp: playlistModel.watchHistoryTimestamps[$0.id] ?? 0)
        }
        let movies = movieModel.watchHistory.map { Row.movie($0) }
        return (channels + movies).sorted { $0.timestamp > $1.timestamp }
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                    playlistModel.clearHistory()
                    movieModel.clearHistory()
            } label: {
                Text("Xóa lịch sử xem")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 15))
                    .overlay(RoundedRectangle(cornerRadius: 15).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(historyRows.isEmpty)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text("\(playlistModel.watchHistory.count) KÊNH/TRẬN • \(movieModel.watchHistory.count) PHIM VỪA XEM")
                        .font(.system(size: 13, weight: .heavy))
                        .tracking(0.8)
                        .foregroundStyle(KienplayerPalette.accent)
                        .padding(.top, 8)
                    if historyRows.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "clock.arrow.circlepath").font(.title2).foregroundStyle(KienplayerPalette.secondary)
                            Text("Chưa có lịch sử xem").font(.subheadline.weight(.semibold))
                            Text("Phim và kênh bạn đã xem sẽ xuất hiện ở đây.")
                                .font(.caption).foregroundStyle(KienplayerPalette.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }
                    ForEach(historyRows) { row in
                        switch row {
                        case .channel(let channel, _):
                            if channel.isTvChannel {
                                TelevisionChannelRow(
                                    channel: channel,
                                    category: channel.subtitle ?? "TV",
                                    isFavorite: playlistModel.isFavorite(channel.id),
                                    onToggleFavorite: { playlistModel.toggleFavorite(channel) },
                                    onPlay: { playlistModel.playChannel(channel) }
                                )
                            } else {
                                ChannelCardView(
                                    channel: channel,
                                    isFavorite: playlistModel.isFavorite(channel.id),
                                    onToggleFavorite: { playlistModel.toggleFavorite(channel) }
                                ) { playlistModel.playChannel(channel) }
                            }
                        case .movie(let movie):
                            SavedMovieRow(
                                movie: movie,
                                subtitle: movie.lastEpisodeName.isEmpty ? "Đã xem: \(movie.episodeCurrent)" : "Đã xem: \(movie.lastEpisodeName)",
                                onOpen: { movieModel.openDetail(slug: movie.slug) }
                            )
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
        }
        .confirmationDialog("Chọn nguồn phát", isPresented: $playlistModel.showStreamPicker, titleVisibility: .visible) {
            ForEach(playlistModel.availableStreams, id: \.id) { stream in
                Button(stream.title) { playlistModel.switchStream(to: stream) }
            }
            Button("Đóng", role: .cancel) {}
        }
        .fullScreenCover(item: Binding(
            get: { playlistModel.selectedStream.map { StreamBox(stream: $0) } },
            set: { if $0 == nil { playlistModel.selectedStream = nil } })) { box in
            PlayerContainerView(stream: box.stream, channel: playlistModel.currentChannel)
        }
    }

}

private struct SavedMovieRow: View {
    let movie: SavedMovie
    let subtitle: String
    var isFavorite = false
    var onOpen: () -> Void = {}
    var onToggleFavorite: (() -> Void)? = nil

    private var imageURL: URL? { URL(string: movie.posterUrl.isEmpty ? movie.thumbUrl : movie.posterUrl) }

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: imageURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                KienplayerPalette.background
            }
            .frame(width: 100, height: 74)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 5) {
                Text(movie.name)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(KienplayerPalette.accent)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let onToggleFavorite {
                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isFavorite ? Color.yellow : KienplayerPalette.secondary)
                        .frame(width: 34, height: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFavorite ? "Bỏ yêu thích" : "Thêm yêu thích")
            }
            Button(action: onOpen) {
                Image(systemName: "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(KienplayerPalette.background)
                    .frame(width: 38, height: 38)
                    .background(KienplayerPalette.accent, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mở phim \(movie.name)")
        }
        .padding(10)
        .background(KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

struct AboutTab: View {
    private let websiteURL = URL(string: "https://khoiaptv.pages.dev")!
    private let telegramURL = URL(string: "https://t.me/khoiaptv")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image("BrandLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 54, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("KhoiAptv • v2.0.1")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(.white)
                        Text("Thông tin & cộng đồng")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(KienplayerPalette.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Ứng dụng phát playlist cá nhân cho iOS.")
                    Text("Tách riêng Thể Thao và Truyền Hình trực tiếp, hỗ trợ HLS, DASH (.mpd) và ClearKey.")

                    HStack(spacing: 10) {
                        Link(destination: websiteURL) {
                            Label("Cập nhật", systemImage: "arrow.clockwise")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .foregroundStyle(.white)
                                .background(KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 13))
                        }
                        Link(destination: telegramURL) {
                            Label("Telegram", systemImage: "paperplane.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .foregroundStyle(.white)
                                .background(KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 13))
                        }
                    }

                    Link(destination: websiteURL) {
                        Label("Trang chính thức: khoiaptv.pages.dev", systemImage: "globe")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(KienplayerPalette.accent)
                    }
                    Link(destination: telegramURL) {
                        Label("Nhóm Telegram: @KHOIAPTV", systemImage: "paperplane")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(KienplayerPalette.accent)
                    }

                    TelegramQRCodeCard()
                }
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.86))
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.08, green: 0.22, blue: 0.48), Color(red: 0.045, green: 0.10, blue: 0.24)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 20)
                )
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
            }
            .padding(16)
        }
    }
}

private struct TelegramQRCodeCard: View {
    private var qrImage: UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data("https://t.me/khoiaptv".utf8)
        filter.correctionLevel = "H"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else {
            return nil
        }
        return UIImage(ciImage: output)
    }

    var body: some View {
        VStack(spacing: 10) {
            if let qrImage {
                Image(uiImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 220, height: 220)
                    .padding(12)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 15))
                    .overlay {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Color.black, in: Circle())
                    }
            }
            Text("Quét QR vào nhóm Telegram @KHOIAPTV")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color(red: 0.06, green: 0.09, blue: 0.16))
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
    }
}

struct GlobalSearchView: View {

    @EnvironmentObject private var playlistModel: PlaylistViewModel
    @EnvironmentObject private var movieModel: MovieViewModel
    let onBack: () -> Void
    let onOpenMovie: (String) -> Void
    @State private var query = ""
    @State private var searchTask: Task<Void, Never>?

    private let movieColumns = [
        GridItem(.flexible(), spacing: 9),
        GridItem(.flexible(), spacing: 9)
    ]

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var channelResults: [Channel] {
        playlistModel.searchAll(normalizedQuery, maxResults: 30)
    }

    private var movieResults: [MovieItem] {
        normalizedQuery.isEmpty ? [] : movieModel.globalSearchResults
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .bold))
                        Text("Quay lại")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(KienplayerPalette.card, in: Capsule())
                    .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)
                Text("Tìm tất cả nguồn")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.top, 3)
            .padding(.bottom, 8)

            InlineSearchField(text: $query, prompt: "Tìm kênh TV, bóng đá, phim…")
                .padding(.horizontal, 9)
                .padding(.bottom, 5)

            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 11) {
                    if normalizedQuery.isEmpty {
                        Text("Nhập tên kênh, đội bóng hoặc phim để tìm")
                            .font(.system(size: 13, weight: .semibold))
                            .tracking(0.2)
                            .foregroundStyle(KienplayerPalette.accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 7)
                    } else {
                        HStack {
                            Text("KÊNH / TRẬN ĐẤU • \(channelResults.count)")
                                .font(.system(size: 13, weight: .heavy))
                                .tracking(0.65)
                                .foregroundStyle(KienplayerPalette.accent)
                            Spacer()
                        }
                        .padding(.top, 7)

                        if channelResults.isEmpty {
                            Text(playlistModel.isLoading
                                 ? "Đang tải danh sách nguồn…"
                                 : "Không tìm thấy kênh hoặc trận đấu phù hợp.")
                                .font(.system(size: 13))
                                .foregroundStyle(KienplayerPalette.secondary)
                        }

                        ForEach(channelResults, id: \.id) { channel in
                            Button {
                                playlistModel.playChannel(channel, baseURL: playlistModel.baseURL(for: channel))
                            } label: {
                                HStack(spacing: 11) {
                                    Image(systemName: channel.isTvChannel ? "tv.fill" : "sportscourt.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(KienplayerPalette.accent)
                                        .frame(width: 40, height: 40)
                                        .background(KienplayerPalette.background, in: Circle())
                                        .overlay(Circle().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(channel.name)
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(channel.subtitle ?? channel.sport ?? (channel.isTvChannel ? "Truyền hình" : "Thể thao"))
                                            .font(.system(size: 12))
                                            .foregroundStyle(KienplayerPalette.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(KienplayerPalette.secondary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(KienplayerPalette.card, in: RoundedRectangle(cornerRadius: 15))
                                .overlay(RoundedRectangle(cornerRadius: 15).stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }

                        HStack {
                            Text("PHIM • \(movieResults.count)")
                                .font(.system(size: 13, weight: .heavy))
                                .tracking(0.65)
                                .foregroundStyle(KienplayerPalette.accent)
                            Spacer()
                        }
                        .padding(.top, 5)

                        if movieModel.isSearchingGlobal && movieResults.isEmpty {
                            ProgressView("Đang tìm trên KKPhim…")
                                .font(.system(size: 13))
                                .tint(KienplayerPalette.accent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                        } else if movieResults.isEmpty {
                            Text(movieModel.globalSearchErrorMessage ?? "Không có phim phù hợp.")
                                .font(.system(size: 13))
                                .foregroundStyle(KienplayerPalette.secondary)
                        } else {
                            LazyVGrid(columns: movieColumns, spacing: 11) {
                                ForEach(movieResults, id: \.id) { movie in
                                    Button { onOpenMovie(movie.slug) } label: {
                                        MovieRowCard(item: movie)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button {
                                            movieModel.toggleFavorite(movie)
                                        } label: {
                                            Label(movieModel.isFavorite(movie.id) ? "Bỏ yêu thích" : "Thêm yêu thích", systemImage: "star")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 16)
            }
        }
        .onChange(of: query) { value in
            searchTask?.cancel()
            let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else {
                movieModel.clearGlobalSearch()
                return
            }
            movieModel.clearGlobalSearch()
            searchTask = Task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                await movieModel.searchGlobal(term)
            }
        }
        .onDisappear {
            searchTask?.cancel()
            movieModel.clearGlobalSearch()
        }
        .confirmationDialog("Chọn nguồn phát", isPresented: $playlistModel.showStreamPicker, titleVisibility: .visible) {
            ForEach(playlistModel.availableStreams, id: \.id) { stream in
                Button(stream.title) { playlistModel.switchStream(to: stream) }
            }
            Button("Đóng", role: .cancel) {}
        }
        .overlay(alignment: .top) {
            if playlistModel.isLoadingStream {
                ProgressView("Đang tìm luồng phát…")
                    .padding(10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
            }
        }
        .fullScreenCover(item: Binding(
            get: { playlistModel.selectedStream.map { StreamBox(stream: $0) } },
            set: { if $0 == nil { playlistModel.selectedStream = nil } })) { box in
            PlayerContainerView(stream: box.stream, channel: playlistModel.currentChannel)
        }
    }
}

// MARK: - Cài đặt nguồn

struct PlaylistSettingsView: View {

    @EnvironmentObject private var model: PlaylistViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var urlField = ""
    @State private var nameField = ""

    var body: some View {
        NavigationView {
            Form {
                Section("Nguồn Playlist") {
                    TextField("Nhập URL (http://... hoặc https://...)", text: $urlField)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Tên playlist (ví dụ: Xoilac, Hội Quán)", text: $nameField)
                    Button("Tải Playlist Mới") {
                        model.loadPlaylist(from: urlField,
                                           customName: nameField.isEmpty ? nil : nameField)
                    }
                    .disabled(urlField.isEmpty)
                }

                Section("Lịch Sử Playlist Đã Lưu") {
                    ForEach(model.playlistHistory, id: \.id) { saved in
                        Button(saved.name) { model.loadPlaylist(from: saved.url ?? "") }
                    }
                }

                if let error = model.errorMessage {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Cài Đặt Nguồn")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { Button("Đóng") { dismiss() } }
            }
        }
    }
}

// MARK: - Player

struct PlayerContainerView: View {

    let stream: PlayableStream
    let channel: Channel?
    var availableStreams: [PlayableStream] = []
    var onSelectStream: ((PlayableStream) -> Void)? = nil
    var streamGroupID: String? = nil

    var isMovie: Bool = false
    var movieEpisodes: [MovieEpisode] = []
    var selectedMovieEpisodeIndex: Int = 0
    var onSelectMovieEpisode: ((Int) -> Void)? = nil
    var isFavorite: Bool = false
    var onToggleFavorite: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var playlistModel: PlaylistViewModel
    @EnvironmentObject private var miniPlayerSession: PlayerMiniSession

    private var playback: VideoPlaybackController { miniPlayerSession.playback }

    @State private var playerStatus: AVPlayerItem.Status = .unknown
    @State private var showControls = true
    @State private var hasError = false
    @State private var sliderValue: Double = 0
    @State private var isDraggingSlider = false
    @State private var hideControlsTask: DispatchWorkItem?
    @State private var showServerPicker = false
    @State private var showMovieEpisodePicker = false
    @State private var isLandscapeRequested = false
    @State private var orientationRequestRevision: UInt64 = 0
    @State private var favoriteOverride: Bool?
    @State private var selectedStreamOverride: PlayableStream?
    @State private var failedStreamIDs = Set<String>()

    private var currentStream: PlayableStream { selectedStreamOverride ?? stream }

    /// Identifies the content whose source list is being played. Source
    /// changes keep this key; a new episode or match clears only that
    /// content's failover history.
    private var playbackScopeID: String {
        streamGroupID ?? channel.map { "channel:\($0.id)" }
            ?? "stream:\(stream.channelName):\(stream.title)"
    }

    private var streamOptions: [PlayableStream] {
        if !availableStreams.isEmpty { return availableStreams }
        return channel == nil ? [] : playlistModel.availableStreams
    }

    private var streamOptionIDs: [String] { streamOptions.map(\.id) }

    private var effectiveFavorite: Bool {
        favoriteOverride ?? (channel.map { playlistModel.isFavorite($0.id) } ?? isFavorite)
    }

    private var remoteURL: URL? {
        guard let url = URL(string: currentStream.url) else { return nil }
        return url
    }

    /// Nguồn không phải HLS/MPD (trang web, iframe) -> phải phát bằng WKWebView.
    private var isWebStream: Bool {
        let manifest = currentStream.manifestType.lowercased()
        if currentStream.isNativePlayable || currentStream.isDirectHls || currentStream.isMpdStream
            || manifest.contains("hls") || manifest.contains("mpegurl")
            || manifest.contains("mpd") || manifest.contains("dash") {
            return false
        }
        return true
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let url = remoteURL {
                if isWebStream {
                    WebStreamPlayer(url: url, headers: currentStream.headers, session: miniPlayerSession.webSession)
                        .ignoresSafeArea()
                        .id(currentStream.id)
                        .onTapGesture { toggleControls() }
                } else {
                    NativeVideoPlayer(
                        url: url,
                        headers: currentStream.headers,
                        manifestType: currentStream.manifestType,
                        drm: currentStream.drm,
                        playbackController: playback
                    ) { status in
                        handlePlayerStatus(status)
                    }
                    .ignoresSafeArea()
                    .onTapGesture { toggleControls() }
                }
            } else {
                Text("Luồng phát không hợp lệ").foregroundStyle(.secondary)
            }

            if hasError {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(.yellow)
                    Text("Không phát được luồng này")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Thử chọn nguồn khác hoặc quay lại sau.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding()
            }

            if showControls {
                if isWebStream {
                    webStreamControls
                } else {
                    controlsOverlay
                }
            }

            if showControls && isMovie && !isWebStream {
                movieCenterControls
                    .zIndex(1)
            }

            if showServerPicker {
                serverPickerOverlay
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(2)
            }

            if showMovieEpisodePicker {
                movieEpisodePickerOverlay
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(3)
            }
        }
        .statusBarHidden(true)
        .onAppear {
            miniPlayerSession.configure(
                stream: currentStream,
                channel: channel,
                availableStreams: streamOptions,
                streamGroupID: streamGroupID,
                isMovie: isMovie,
                movieEpisodes: movieEpisodes,
                selectedMovieEpisodeIndex: selectedMovieEpisodeIndex,
                isFavorite: effectiveFavorite,
                onSelectStream: onSelectStream,
                onSelectMovieEpisode: onSelectMovieEpisode,
                onToggleFavorite: onToggleFavorite,
                onDismiss: onDismiss
            )
            syncLandscapeState()
            scheduleHideControls(after: 4)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            syncLandscapeState()
        }
        .onDisappear {
            hideControlsTask?.cancel()
            if currentSceneIsLandscape { requestPortraitOrientation() }
            if !miniPlayerSession.isMiniPlayerVisible,
               !miniPlayerSession.isRestoredPlayerPresented,
               miniPlayerSession.activeStream != nil {
                miniPlayerSession.endPlayback(notifyParent: false)
            }
        }
        .onChange(of: currentStream.id) { _ in
            playerStatus = .unknown
            hasError = false
            sliderValue = 0
            isDraggingSlider = false
            miniPlayerSession.updateStream(currentStream)
        }
        .onChange(of: stream.id) { _ in
            // A parent update may be the source selected by this player.
            // Keep failed IDs so automatic fallback cannot loop back to an
            // already-failed source.
            selectedStreamOverride = nil
            playerStatus = .unknown
            hasError = false
            sliderValue = 0
            isDraggingSlider = false
            miniPlayerSession.updateStream(currentStream)
        }
        .onChange(of: playbackScopeID) { _ in
            selectedStreamOverride = nil
            failedStreamIDs.removeAll()
            playerStatus = .unknown
            hasError = false
        }
        .onChange(of: streamOptionIDs) { _ in
            retryWithAvailableStreamIfNeeded()
        }
        .onChange(of: playback.currentTime) { value in
            if !isDraggingSlider { sliderValue = value }
        }
        .onChange(of: playback.duration) { value in
            let maximum = value.isFinite && value > 0 ? value : 1
            sliderValue = min(max(sliderValue, 0), maximum)
        }
    }

    // MARK: - Controls

    private var controlsOverlay: some View {
        VStack {
            HStack(spacing: 12) {
                Button {
                    minimizeToDock()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 42)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(playerTitle)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !playerSubtitle.isEmpty {
                        Text(playerSubtitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(KienplayerPalette.accent)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if isMovie, onSelectMovieEpisode != nil, movieEpisodes.count > 1 {
                    Button {
                        showMovieEpisodePicker = true
                        showControls = true
                    } label: {
                        Label(selectedMovieEpisodeTitle, systemImage: "list.number")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .frame(height: 38)
                            .background(KienplayerPalette.card, in: Capsule())
                            .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Chọn tập phim")
                }

                if onToggleFavorite != nil || channel != nil {
                    Button {
                        favoriteOverride = !effectiveFavorite
                        if let onToggleFavorite = onToggleFavorite {
                            onToggleFavorite()
                        } else if let channel = channel {
                            playlistModel.toggleFavorite(channel)
                        }
                    } label: {
                        Label("Yêu thích", systemImage: effectiveFavorite ? "star.fill" : "star")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(effectiveFavorite ? Color.yellow : .white)
                            .padding(.horizontal, 8)
                            .frame(height: 38)
                            .background(KienplayerPalette.card, in: Capsule())
                            .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: toggleLandscape) {
                    Label("Xoay ngang", systemImage: "rotate.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 40)
                        .background(Color(red: 0.57, green: 0.22, blue: 0.79), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Xoay ngang")

                if streamOptions.count > 1 {
                    Button {
                        showServerPicker = true
                        showControls = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                            Text(isMovie ? "Đổi nguồn (\(streamOptions.count))" : "Đổi BLV (\(streamOptions.count))")
                        }
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .frame(height: 40)
                        .background(Color(red: 0.04, green: 0.43, blue: 0.88), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)

            Spacer()

            if !isMovie {
                centerControls
            }

            Spacer()

            bottomControls
        }
        .transition(.opacity)
    }

    private var centerControls: some View {
        HStack(spacing: 30) {
            if isMovie {
                centerButton(icon: "gobackward.10", label: "Lùi 10 giây") { playback.seek(by: -10) }
            }
            centerButton(icon: playback.isPlaying ? "pause.fill" : "play.fill", label: playback.isPlaying ? "Tạm dừng" : "Phát") {
                playback.togglePlay()
                scheduleHideControls(after: 3)
            }
            if isMovie {
                centerButton(icon: "goforward.10", label: "Tua tới 10 giây") { playback.seek(by: 10) }
            }
        }
    }

    /// Movie controls are centered against the full video canvas. The rest of
    /// the overlay respects safe areas for its header and transport controls.
    private var movieCenterControls: some View {
        GeometryReader { geometry in
            centerControls
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .ignoresSafeArea()
        .transition(.opacity)
    }

    private func centerButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(Color.black.opacity(0.55), in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var bottomControls: some View {
        if isLiveStream {
            HStack(spacing: 18) {
                Text("● TRỰC TIẾP")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(red: 1, green: 0.4, blue: 0.5))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.red.opacity(0.22), in: Capsule())
                Spacer()
                audioButton
                AirPlayRoutePicker()
                    .frame(width: 38, height: 38)
                fullscreenButton
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        } else {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Text(playback.formatTime(sliderValue))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                    Slider(
                        value: $sliderValue,
                        in: 0...max(playback.duration, 1),
                        onEditingChanged: { editing in
                            isDraggingSlider = editing
                            if !editing { playback.seek(to: sliderValue) }
                        }
                    )
                    .tint(KienplayerPalette.accent)
                    Text(playback.formatTime(playback.duration))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                }

                HStack(spacing: 20) {
                    Spacer()
                    audioButton
                    AirPlayRoutePicker()
                        .frame(width: 38, height: 38)
                    fullscreenButton
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
    }

    private var audioButton: some View {
        Button { playback.toggleMute() } label: {
            Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playback.isMuted ? "Bật tiếng" : "Tắt tiếng")
    }

    private var fullscreenButton: some View {
        Button(action: toggleLandscape) {
            Image(systemName: isLandscapeRequested ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isLandscapeRequested ? "Thu nhỏ" : "Toàn màn hình")
    }

    private var serverPickerOverlay: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { showServerPicker = false }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(isMovie ? "Chọn nguồn phát" : "Chọn Bình Luận Viên / Server")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button { showServerPicker = false } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(streamOptions, id: \.id) { candidate in
                            let selected = candidate.id == currentStream.id
                            Button {
                                selectPlaybackStream(candidate)
                                showServerPicker = false
                                scheduleHideControls(after: 3)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(selected ? Color.green : Color.gray)
                                            .frame(width: 8, height: 8)
                                        Text(candidate.title.isEmpty ? "Server" : candidate.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .lineLimit(1)
                                    }
                                    Text(streamKind(candidate))
                                        .font(.system(size: 12))
                                        .foregroundStyle(.white.opacity(0.62))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 10)
                                .background(selected ? Color.blue : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
            .background(Color(red: 0.12, green: 0.12, blue: 0.13), in: RoundedRectangle(cornerRadius: 22))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    private var movieEpisodePickerOverlay: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { showMovieEpisodePicker = false }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Chọn tập phim")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button { showMovieEpisodePicker = false } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                }

                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 82, maximum: 140), spacing: 8)], spacing: 8) {
                        ForEach(movieEpisodes.indices, id: \.self) { index in
                            let episode = movieEpisodes[index]
                            let selected = index == selectedMovieEpisodeIndex
                            Button {
                                showMovieEpisodePicker = false
                                selectedStreamOverride = nil
                                failedStreamIDs.removeAll()
                                miniPlayerSession.selectEpisode(index)
                                scheduleHideControls(after: 3)
                            } label: {
                                Text(episode.name.isEmpty ? "Tập \(index + 1)" : episode.name)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, minHeight: 42)
                                    .background(selected ? Color.blue : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 11))
                                    .overlay(RoundedRectangle(cornerRadius: 11).stroke(selected ? Color.cyan.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(episode.linkM3u8.isEmpty && episode.linkEmbed.isEmpty)
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
            .padding(16)
            .background(Color(red: 0.12, green: 0.12, blue: 0.13), in: RoundedRectangle(cornerRadius: 22))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    private var isLiveStream: Bool {
        !isMovie && (channel?.isTvChannel == true || channel?.isLive == true || channel?.isMatchLive == true)
    }

    private var playerTitle: String {
        if isMovie { return currentStream.channelName.isEmpty ? currentStream.title : currentStream.channelName }
        if let name = channel?.name, !name.isEmpty { return name }
        return currentStream.channelName
    }

    private var playerSubtitle: String {
        if isMovie {
            return [currentStream.title, currentStream.channelSubtitle].filter { !$0.isEmpty }.joined(separator: " • ")
        }
        if let subtitle = channel?.subtitle, !subtitle.isEmpty { return subtitle }
        if !currentStream.channelSubtitle.isEmpty { return currentStream.channelSubtitle }
        if !currentStream.title.isEmpty, currentStream.title != playerTitle { return currentStream.title }
        return ""
    }

    private var selectedMovieEpisodeTitle: String {
        guard movieEpisodes.indices.contains(selectedMovieEpisodeIndex) else { return "Chọn tập" }
        let name = movieEpisodes[selectedMovieEpisodeIndex].name
        return name.isEmpty ? "Tập \(selectedMovieEpisodeIndex + 1)" : name
    }

    private func streamKind(_ candidate: PlayableStream) -> String {
        let type = candidate.manifestType.lowercased()
        if type.contains("mpd") || type.contains("dash") { return "DASH / MPD" }
        if type.contains("hls") || type.contains("mpegurl") || candidate.url.lowercased().contains(".m3u8") {
            return "HLS Trực Tiếp"
        }
        if type == "auto" { return "Tự nhận diện luồng" }
        if type == "file" { return "Video trực tiếp" }
        return "Web Player"
    }

    private var webStreamControls: some View {
        VStack {
            HStack(spacing: 12) {
                Button { minimizeToDock() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 42)
                }
                Text(playerTitle)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                if isMovie, onSelectMovieEpisode != nil, movieEpisodes.count > 1 {
                    Button {
                        showMovieEpisodePicker = true
                        showControls = true
                    } label: {
                        Label(selectedMovieEpisodeTitle, systemImage: "list.number")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .frame(height: 38)
                            .background(KienplayerPalette.card, in: Capsule())
                            .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Chọn tập phim")
                }
                if onToggleFavorite != nil || channel != nil {
                    Button {
                        favoriteOverride = !effectiveFavorite
                        if let onToggleFavorite { onToggleFavorite() }
                        else if let channel { playlistModel.toggleFavorite(channel) }
                    } label: {
                        Label("Yêu thích", systemImage: effectiveFavorite ? "star.fill" : "star")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(effectiveFavorite ? Color.yellow : .white)
                            .padding(.horizontal, 8)
                            .frame(height: 38)
                            .background(KienplayerPalette.card, in: Capsule())
                            .overlay(Capsule().stroke(KienplayerPalette.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                Button(action: toggleLandscape) {
                    Label("Xoay ngang", systemImage: "rotate.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .frame(height: 38)
                        .background(Color(red: 0.57, green: 0.22, blue: 0.79), in: Capsule())
                }
                .buttonStyle(.plain)
                if streamOptions.count > 1 {
                    Button(isMovie ? "Đổi nguồn (\(streamOptions.count))" : "Đổi BLV (\(streamOptions.count))") { showServerPicker = true }
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .frame(height: 38)
                        .background(Color(red: 0.04, green: 0.43, blue: 0.88), in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            Spacer()
        }
        .transition(.opacity)
    }

    // MARK: - Helpers

    private func close() {
        hideControlsTask?.cancel()
        let wasRestoredPlayer = miniPlayerSession.isRestoredPlayerPresented
        miniPlayerSession.endPlayback(notifyParent: wasRestoredPlayer)
        // A movie cover is controlled by activePlayerStream. Updating that
        // binding already dismisses the cover; calling dismiss() as well can
        // race SwiftUI's interactive dismissal and crash during teardown.
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private func minimizeToDock() {
        hideControlsTask?.cancel()
        miniPlayerSession.configure(
            stream: currentStream,
            channel: channel,
            availableStreams: streamOptions,
            streamGroupID: streamGroupID,
            isMovie: isMovie,
            movieEpisodes: movieEpisodes,
            selectedMovieEpisodeIndex: selectedMovieEpisodeIndex,
            isFavorite: effectiveFavorite,
            onSelectStream: onSelectStream,
            onSelectMovieEpisode: onSelectMovieEpisode,
            onToggleFavorite: onToggleFavorite,
            onDismiss: onDismiss
        )
        miniPlayerSession.updateStream(currentStream)
        miniPlayerSession.minimize()
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private func handlePlayerStatus(_ status: AVPlayerItem.Status) {
        playerStatus = status
        guard status == .failed else {
            if status == .readyToPlay {
                hasError = false
                scheduleHideControls(after: 3)
            }
            return
        }

        let failedID = currentStream.id
        failedStreamIDs.insert(failedID)
        if !advanceToAvailableStream(excluding: failedID) {
            hasError = true
        }
    }

    private func retryWithAvailableStreamIfNeeded() {
        guard hasError, failedStreamIDs.contains(currentStream.id) else { return }
        if advanceToAvailableStream(excluding: currentStream.id) {
            hasError = false
        }
    }

    @discardableResult
    private func advanceToAvailableStream(excluding failedID: String) -> Bool {
        guard let candidate = streamOptions.first(where: {
            $0.id != failedID && !failedStreamIDs.contains($0.id)
        }) else { return false }
        selectPlaybackStream(candidate)
        return true
    }

    private func selectPlaybackStream(_ candidate: PlayableStream) {
        guard candidate.id != currentStream.id else { return }
        failedStreamIDs.remove(candidate.id)
        playerStatus = .unknown
        hasError = false
        selectedStreamOverride = candidate
        miniPlayerSession.selectStream(candidate)
    }

    private func toggleLandscape() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else {
            playback.toggleAspectFill()
            return
        }
        guard #available(iOS 16.0, *) else {
            playback.toggleAspectFill()
            return
        }
        // Use the requested state rather than only the current scene value so
        // a second tap during UIKit's rotation animation can reverse the
        // request and return the player to portrait reliably.
        let target: UIInterfaceOrientationMask = isLandscapeRequested ? .portrait : .landscapeRight
        isLandscapeRequested = target != .portrait
        orientationRequestRevision &+= 1
        let revision = orientationRequestRevision
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { _ in
            DispatchQueue.main.async {
                guard self.orientationRequestRevision == revision else { return }
                self.isLandscapeRequested = scene.interfaceOrientation.isLandscape
            }
        }
    }

    private func requestPortraitOrientation() {
        guard #available(iOS 16.0, *),
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            isLandscapeRequested = false
            return
        }
        orientationRequestRevision &+= 1
        let revision = orientationRequestRevision
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in
            DispatchQueue.main.async {
                guard self.orientationRequestRevision == revision else { return }
                self.isLandscapeRequested = scene.interfaceOrientation.isLandscape
            }
        }
        isLandscapeRequested = false
    }

    private var currentSceneIsLandscape: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.interfaceOrientation.isLandscape ?? isLandscapeRequested
    }

    private func syncLandscapeState() {
        isLandscapeRequested = currentSceneIsLandscape
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
        }
        if showControls { scheduleHideControls(after: 3) }
    }

    private func scheduleHideControls(after seconds: Double) {
        hideControlsTask?.cancel()
        let task = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
        hideControlsTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: task)
    }
}

private struct AirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView(frame: .zero)
        picker.tintColor = .white
        picker.activeTintColor = UIColor(red: 0.9, green: 0.2, blue: 0.18, alpha: 1)
        picker.prioritizesVideoDevices = true
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Hex color helper

extension Color {
    init(hex: String) {
        var value = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        if value.count == 3 { value = value.map { "\($0)\($0)" }.joined() }
        var int: UInt64 = 0
        Scanner(string: value).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255
        let g = Double((int >> 8) & 0xFF) / 255
        let b = Double(int & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}
