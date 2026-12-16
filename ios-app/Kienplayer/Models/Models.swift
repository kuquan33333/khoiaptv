//
//  Models.swift
//  Kienplayer (iOS 1.0.24 / build 24)
//  Cấu trúc dựng lại từ metadata Swift trong binary (fieldmd + reflstr + cstring).
//  Thuộc tính đều có giá trị mặc định để có thể khởi tạo rỗng rồi gán dần.

import Foundation

public struct CencTrackKey: Codable, Hashable {
    public var trackId: Int = 0
    public var key: Data = Data()
    public var ivSize: Int = 0
    public var constantIv: Data = Data()

    public init() {}

    enum CodingKeys: String, CodingKey {
        case trackId = "track_id"
        case key
        case ivSize = "iv_size"
        case constantIv = "constant_iv"
    }
}

public struct Channel: Identifiable, Codable, Hashable {
    public var labels: [LabelInfo]? = nil
    public var image: ImageInfo? = nil
    public var type: String? = nil
    public var display: String? = nil
    public var homeLogo: String? = nil
    public var awayLogo: String? = nil
    public var homeTeam: String? = nil
    public var awayTeam: String? = nil
    public var sport: String? = nil
    public var isLive: Bool? = nil
    public var href: String? = nil
    public var matchTime: String? = nil
    public var detectedSport: String = ""
    public var isMatchLive: Bool = false
    public var liveBadge: LabelInfo? = nil
    public var isTvChannel: Bool = false
    public var allStreams: [PlayableStream] = []
    public var commentatorBadge: LabelInfo? = nil
    public var displayMatchTime: String? = nil
    public var id: String = ""
    public var name: String = ""
    public var sources: [Source]? = nil
    public var subtitle: String? = nil

    public init() {}

    enum CodingKeys: String, CodingKey {
        case labels
        case image
        case type
        case display
        case homeLogo = "home_logo"
        case awayLogo = "away_logo"
        case homeTeam = "home_team"
        case awayTeam = "away_team"
        case sport
        case isLive = "is_live"
        case href
        case matchTime = "match_time"
        case detectedSport = "detected_sport"
        case isMatchLive = "is_match_live"
        case liveBadge = "live_badge"
        case isTvChannel = "is_tv_channel"
        case allStreams = "all_streams"
        case commentatorBadge = "commentator_badge"
        case displayMatchTime = "display_match_time"
        case id
        case name
        case sources
        case subtitle
    }
}

public struct DrmInfo: Codable, Hashable {
    public var type: String = ""
    public var licenseKey: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case type
        case licenseKey = "license_key"
    }
}

public struct GroupItem: Identifiable, Codable, Hashable {
    public var gridNumber: Int? = nil
    public var channels: [Channel]? = nil
    public var groups: [SubGroupItem]? = nil
    public var isHorizontal: Bool = false
    public var id: String = ""
    public var name: String = ""
    public var display: String? = nil

    public init() {}

    enum CodingKeys: String, CodingKey {
        case gridNumber = "grid_number"
        case channels
        case groups
        case isHorizontal = "is_horizontal"
        case id
        case name
        case display
    }
}

public struct IOSReleaseInfo: Codable, Hashable {
    public var formattedSize: String = ""
    public var build: Int = 0
    public var fileUrl: String = ""
    public var downloadPageUrl: String = ""
    public var sha256: String = ""
    public var size: Int64 = 0
    public var packageName: String = ""
    public var version: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case formattedSize = "formatted_size"
        case build
        case fileUrl = "file_url"
        case downloadPageUrl = "download_page_url"
        case sha256
        case size
        case packageName = "package_name"
        case version
    }
}

public struct ImageInfo: Codable, Hashable {
    public var height: Int? = nil
    public var width: Int? = nil
    public var url: String = ""
    public var shape: String? = nil
    public var display: String? = nil

    public init() {}
}

public struct LabelInfo: Codable, Hashable {
    public var text: String = ""
    public var color: String? = nil
    public var position: String? = nil
    public var textColor: String? = nil

    public init() {}

    enum CodingKeys: String, CodingKey {
        case text
        case color
        case position
        case textColor = "text_color"
    }
}

public struct MovieDetail: Codable, Hashable {
    public var item: MovieItem? = nil
    public var content: String = ""
    public var episodeTotal: String = ""
    public var status: String = ""
    public var categories: [String] = []
    public var countries: [String] = []
    public var actors: [String] = []
    public var directors: [String] = []
    public var servers: [MovieServer] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case item
        case content
        case episodeTotal = "episode_total"
        case status
        case categories
        case countries
        case actors
        case directors
        case servers
    }
}

public struct MovieEpisode: Identifiable, Codable, Hashable {
    public var id: String = ""
    public var name: String = ""
    public var slug: String = ""
    public var linkM3u8: String = ""
    public var linkEmbed: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case slug
        case linkM3u8 = "link_m3u8"
        case linkEmbed = "link_embed"
    }
}

public struct MovieFilterOption: Identifiable, Codable, Hashable {
    public var slug: String = ""
    public var id: String = ""
    public var name: String = ""

    public init() {}
}

public struct MovieItem: Identifiable, Codable, Hashable {
    public var thumbUrl: String = ""
    public var year: Int = 0
    public var quality: String = ""
    public var lang: String = ""
    public var type: String = ""
    public var displayImageUrl: URL? = nil
    public var posterImageUrl: URL? = nil
    public var originName: String = ""
    public var episodeCurrent: String = ""
    public var id: String = ""
    public var name: String = ""
    public var slug: String = ""
    public var time: String = ""
    public var itemId: String = ""
    public var posterUrl: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case thumbUrl = "thumb_url"
        case year
        case quality
        case lang
        case type
        case displayImageUrl = "display_image_url"
        case posterImageUrl = "poster_image_url"
        case originName = "origin_name"
        case episodeCurrent = "episode_current"
        case id
        case name
        case slug
        case time
        case itemId = "item_id"
        case posterUrl = "poster_url"
    }
}

public struct MoviePage: Codable, Hashable {
    public var items: [MovieItem] = []
    public var currentPage: Int = 0
    public var totalPages: Int = 0
    public var totalItems: Int = 0

    public init() {}

    enum CodingKeys: String, CodingKey {
        case items
        case currentPage = "current_page"
        case totalPages = "total_pages"
        case totalItems = "total_items"
    }
}

public struct MovieServer: Identifiable, Codable, Hashable {
    public var episodes: [MovieEpisode] = []
    public var id: String = ""
    public var serverName: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case episodes
        case id
        case serverName = "server_name"
    }
}

public struct MpdManifest: Codable, Hashable {
    public var isDynamic: Bool = false
    public var minimumUpdatePeriod: Double = 0
    public var timeShiftBufferDepth: Double = 0
    public var audioTrack: MpdTrack? = nil
    public var videoTracks: [MpdTrack] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case isDynamic = "is_dynamic"
        case minimumUpdatePeriod = "minimum_update_period"
        case timeShiftBufferDepth = "time_shift_buffer_depth"
        case audioTrack = "audio_track"
        case videoTracks = "video_tracks"
    }
}

public struct MpdSegment: Codable, Hashable {
    public var mediaUrl: URL = URL(fileURLWithPath: "/")
    public var durationSeconds: Double = 0
    public var key: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case mediaUrl = "media_url"
        case durationSeconds = "duration_seconds"
        case key
    }
}

public struct MpdTrack: Identifiable, Codable, Hashable {

    public enum Kind: String, Codable, Hashable {
        case video
        case audio
    }

    public var id: String = ""
    public var bandwidth: Int = 0
    public var width: Int = 0
    public var height: Int = 0
    public var initializationUrl: URL? = nil
    public var segments: [MpdSegment] = []
    public var kind: MpdTrack.Kind = .video
    public var codecs: String = ""
    public var trackKey: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case id
        case bandwidth
        case width
        case height
        case initializationUrl = "initialization_url"
        case segments
        case kind
        case codecs
        case trackKey = "track_key"
    }
}

public struct NoticeInfo: Identifiable, Codable, Hashable {
    public var closeable: Bool? = nil
    public var id: String? = nil
    public var icon: String? = nil
    public var link: String? = nil

    public init() {}
}

public struct OptionInfo: Codable, Hashable {
    public var saveSearchHistory: Bool? = nil
    public var saveWishlist: Bool? = nil
    public var saveHistory: Bool? = nil

    public init() {}

    enum CodingKeys: String, CodingKey {
        case saveSearchHistory = "save_search_history"
        case saveWishlist = "save_wishlist"
        case saveHistory = "save_history"
    }
}

public struct PlayableStream: Identifiable, Codable, Hashable {
    public var isDirectHls: Bool = false
    public var isNativePlayable: Bool = false
    public var headers: [String : String] = [:]
    public var manifestType: String = ""
    public var drm: DrmInfo? = nil
    public var isMpdStream: Bool = false
    public var channelName: String = ""
    public var channelSubtitle: String = ""
    public var id: String = ""
    public var url: String = ""
    public var title: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case isDirectHls = "is_direct_hls"
        case isNativePlayable = "is_native_playable"
        case headers
        case manifestType = "manifest_type"
        case drm
        case isMpdStream = "is_mpd_stream"
        case channelName = "channel_name"
        case channelSubtitle = "channel_subtitle"
        case id
        case url
        case title
    }
}

public struct Playlist: Identifiable, Codable, Hashable {
    public var id: String = ""
    public var url: String? = nil
    public var name: String = ""
    public var color: String? = nil
    public var description: String? = nil
    public var image: ImageInfo? = nil
    public var groups: [GroupItem]? = nil
    public var providers: [Playlist]? = nil
    public var notice: NoticeInfo? = nil
    public var option: OptionInfo? = nil
    public var crawlStatus: String? = nil
    public var allChannels: [Channel] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case id
        case url
        case name
        case color
        case description
        case image
        case groups
        case providers
        case notice
        case option
        case crawlStatus = "crawl_status"
        case allChannels = "all_channels"
    }
}

public struct RemoteData: Codable, Hashable {
    public var external: Bool? = nil
    public var headers: [String : String]? = nil
    public var drm: DrmInfo? = nil
    public var manifestType: String? = nil
    public var kodiProperties: [String : String]? = nil
    public var url: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case external
        case headers
        case drm
        case manifestType = "manifest_type"
        case kodiProperties = "kodi_properties"
        case url
    }
}

public struct SavedMovie: Identifiable, Codable, Hashable {
    public var toMovieItem: MovieItem? = nil
    public var year: Int = 0
    public var watchedAt: Double = 0
    public var originName: String = ""
    public var episodeCurrent: String = ""
    public var lastServerName: String = ""
    public var lastEpisodeName: String = ""
    public var lastEpisodeSlug: String = ""
    public var id: String = ""
    public var lang: String = ""
    public var name: String = ""
    public var slug: String = ""
    public var quality: String = ""
    public var thumbUrl: String = ""
    public var posterUrl: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case toMovieItem = "to_movie_item"
        case year
        case watchedAt = "watched_at"
        case originName = "origin_name"
        case episodeCurrent = "episode_current"
        case lastServerName = "last_server_name"
        case lastEpisodeName = "last_episode_name"
        case lastEpisodeSlug = "last_episode_slug"
        case id
        case lang
        case name
        case slug
        case quality
        case thumbUrl = "thumb_url"
        case posterUrl = "poster_url"
    }
}

public struct SavedPlaylist: Identifiable, Codable, Hashable {
    public var customName: String? = nil
    public var id: String = ""
    public var url: String = ""
    public var name: String = ""

    public init() {}

    enum CodingKeys: String, CodingKey {
        case customName = "custom_name"
        case id
        case url
        case name
    }
}

public struct Source: Identifiable, Codable, Hashable {
    public var name: String? = nil
    public var contents: [SourceContent]? = nil
    public var id: String = ""

    public init() {}
}

public struct SourceContent: Identifiable, Codable, Hashable {
    public var streams: [StreamItem]? = nil
    public var id: String = ""
    public var name: String? = nil

    public init() {}
}

public struct StreamItem: Identifiable, Codable, Hashable {
    public var remoteData: RemoteData? = nil
    public var id: String = ""
    public var name: String? = nil

    public init() {}

    enum CodingKeys: String, CodingKey {
        case remoteData = "remote_data"
        case id
        case name
    }
}

public struct SubGroupItem: Identifiable, Codable, Hashable {
    public var providerUrl: String? = nil
    public var image: ImageInfo? = nil
    public var remoteData: RemoteData? = nil
    public var id: String = ""
    public var name: String = ""
    public var display: String? = nil

    public init() {}

    enum CodingKeys: String, CodingKey {
        case providerUrl = "provider_url"
        case image
        case remoteData = "remote_data"
        case id
        case name
        case display
    }
}
