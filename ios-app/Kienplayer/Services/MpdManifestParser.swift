//
//  MpdManifestParser.swift
//  Kienplayer (iOS 1.0.24)
//
//  Dựng lại từ danh sách symbol + chuỗi trong binary:
//    - NSXMLParserDelegate, parse(data:manifestUrl:) throws -> MpdManifest
//    - Thuộc tính: isDynamic, minimumUpdatePeriod, timeShiftBufferDepth, presentationDuration,
//      mpdBaseUrl, periodBaseUrl, periodTemplate, adaptations, currentAdaptation, currentRep,
//      currentTemplate, inTimeline, inPeriod, parsedFirstPeriod, captureBaseUrl, currentText
//    - Chuỗi template: "$RepresentationID$", "\\$Number%0\\d+d\\$", "mediaPresentationDuration"
//    - Thông báo lỗi: "Manifest MPD không hợp lệ", "Không tìm thấy track video/audio trong MPD"
//    - HlsPlaylistState sinh playlist HLS cục bộ từ MPD:
//        #EXT-X-VERSION:7 / #EXT-X-TARGETDURATION: / #EXT-X-MEDIA-SEQUENCE:
//        #EXT-X-MAP:URI="init.mp4" / #EXT-X-START:TIME-OFFSET=-%.2f,PRECISE=NO
//        #EXT-X-INDEPENDENT-SEGMENTS / #EXT-X-STREAM-INF: / #EXT-X-MEDIA:TYPE=AUDIO,...
//

import Foundation

public enum MpdParseError: LocalizedError {
    case invalidManifest
    case noTracks

    public var errorDescription: String? {
        switch self {
        case .invalidManifest: return "Manifest MPD không hợp lệ"
        case .noTracks:       return "Không tìm thấy track video/audio trong MPD"
        }
    }
}

public final class MpdManifestParser: NSObject, XMLParserDelegate, @unchecked Sendable {

    private enum BaseUrlOwner {
        case mpd
        case period
        case adaptation
        case representation
    }

    // Trạng thái parse
    private(set) var manifestUrl: URL
    private(set) var isDynamic = false
    private(set) var minimumUpdatePeriod: Double = 0
    private(set) var timeShiftBufferDepth: Double = 0
    private(set) var presentationDuration: Double = 0
    private var mpdBaseUrl: String?
    private var periodBaseUrl: String?
    private var periodTemplate: SegmentTemplate?
    private var periodDuration: Double?
    private var adaptations: [Adaptation] = []
    private var currentAdaptation: Adaptation?
    private var currentRep: Representation?
    private var currentTemplate: SegmentTemplate?
    private var currentText = ""
    private var inPeriod = false
    private var inTimeline = false
    private var parsedFirstPeriod = false
    private var captureBaseUrl = false
    private var baseUrlCaptureOwner: BaseUrlOwner?
    private var nextTimelineTime: Double = 0

    // MARK: - Kiểu phụ

    struct SegmentTemplate {
        var timescale: Double = 1
        var duration: Double = 0
        var startNumber: Int = 1
        var initialization: String?
        var media: String?
        var timeline: [TimelineEntry] = []
    }

    struct TimelineEntry {
        var startTime: Double = 0
        var duration: Double = 0
        var repeatCount: Int = 0
    }

    struct Adaptation {
        var contentType: String?
        var mimeType: String?
        var lang: String?
        var baseUrl: String?
        var template: SegmentTemplate?
        var representations: [Representation] = []
    }

    struct Representation {
        var id: String = ""
        var bandwidth: Int = 0
        var width: Int = 0
        var height: Int = 0
        var codecs: String = ""
        var template: SegmentTemplate?
        var baseUrl: String?
    }

    // MARK: - Init

    public init(manifestUrl: URL) {
        self.manifestUrl = manifestUrl
        super.init()
    }

    public override init() {
        self.manifestUrl = URL(string: "about:blank") ?? URL(fileURLWithPath: "/")
        super.init()
    }

    // MARK: - API

    public func parse(data: Data, manifestUrl: URL) throws -> MpdManifest {
        self.manifestUrl = manifestUrl
        reset()
        let parser = XMLParser(data: data)
        parser.delegate = self
        guard parser.parse(), !adaptations.isEmpty else { throw MpdParseError.invalidManifest }
        return try buildManifest()
    }

    func buildManifest() throws -> MpdManifest {
        var videos: [MpdTrack] = []
        var audio: MpdTrack?

        for adaptation in adaptations {
            for rep in adaptation.representations {
                let template = rep.template ?? adaptation.template ?? periodTemplate
                guard let template, let media = template.media else { continue }
                let contentType = adaptation.contentType?.lowercased() ?? ""
                let mimeType = adaptation.mimeType?.lowercased() ?? ""
                let isAudio = contentType == "audio" || mimeType.contains("audio")
                let isVideo = contentType == "video" || mimeType.contains("video")
                    || rep.width > 0 || rep.height > 0
                guard isAudio || isVideo else { continue }

                let baseURL = resolveBaseHierarchy(
                    manifest: manifestUrl,
                    mpd: mpdBaseUrl,
                    period: periodBaseUrl,
                    adaptation: adaptation.baseUrl,
                    representation: rep.baseUrl
                )

                var segments: [MpdSegment] = []
                var number = template.startNumber
                let duration = template.duration
                let timescale = template.timescale > 0 ? template.timescale : 1
                let segDuration = duration / timescale

                if template.timeline.isEmpty {
                    guard duration > 0 else { continue }
                    let total = presentationDuration > 0 ? presentationDuration : (periodDuration ?? 0)
                    var time = 0.0
                    while total > 0, time < total, segments.count < 50_000 {
                        let url = substitute(media, repId: rep.id, bandwidth: rep.bandwidth,
                                             time: safeUInt64(time * timescale), number: number)
                        var seg = MpdSegment()
                        seg.mediaUrl = URL(string: url, relativeTo: baseURL) ?? baseURL
                        seg.durationSeconds = segDuration
                        segments.append(seg)
                        number += 1
                        time += segDuration
                    }
                } else {
                    for (index, entry) in template.timeline.enumerated() {
                        let count: Int
                        if entry.repeatCount >= 0 {
                            count = min(entry.repeatCount, 10_000) + 1
                        } else if entry.duration > 0,
                                  index + 1 < template.timeline.count,
                                  template.timeline[index + 1].startTime > entry.startTime {
                            let boundary = template.timeline[index + 1].startTime
                            count = cappedSegmentCount((boundary - entry.startTime) / entry.duration)
                        } else if entry.duration > 0,
                                  (presentationDuration > 0 || (periodDuration ?? 0) > 0) {
                            let totalDuration = presentationDuration > 0 ? presentationDuration : (periodDuration ?? 0)
                            let boundary = totalDuration * timescale
                            count = cappedSegmentCount((boundary - entry.startTime) / entry.duration)
                        } else {
                            // Returning one arbitrary segment here creates a
                            // playlist that looks playable but always ends
                            // early. Dynamic MPDs are handled separately; for
                            // a static manifest without a known boundary, fail
                            // so the player can try another real source.
                            throw MpdParseError.invalidManifest
                        }

                        for offset in 0..<count {
                            if segments.count >= 50_000 { break }
                            let segmentTime = entry.startTime + Double(offset) * entry.duration
                            let url = substitute(media, repId: rep.id, bandwidth: rep.bandwidth,
                                                 time: safeUInt64(segmentTime), number: number)
                            var seg = MpdSegment()
                            seg.mediaUrl = URL(string: url, relativeTo: baseURL) ?? baseURL
                            seg.durationSeconds = entry.duration / timescale
                            segments.append(seg)
                            number += 1
                        }
                    }
                }

                var initURL: URL?
                if let initTemplate = template.initialization {
                    let path = substitute(initTemplate, repId: rep.id, bandwidth: rep.bandwidth,
                                          time: nil, number: nil)
                    initURL = URL(string: path, relativeTo: baseURL)
                }

                var track = MpdTrack()
                track.id = rep.id
                track.bandwidth = rep.bandwidth
                track.width = rep.width
                track.height = rep.height
                track.codecs = rep.codecs
                track.segments = segments
                track.initializationUrl = initURL
                track.kind = isAudio ? .audio : .video

                if track.kind == .audio {
                    if audio == nil { audio = track }
                } else {
                    videos.append(track)
                }
            }
        }

        guard !videos.isEmpty || audio != nil else { throw MpdParseError.noTracks }

        var manifest = MpdManifest()
        manifest.isDynamic = isDynamic
        manifest.minimumUpdatePeriod = minimumUpdatePeriod
        manifest.timeShiftBufferDepth = timeShiftBufferDepth
        manifest.videoTracks = videos.sorted { $0.bandwidth > $1.bandwidth }
        manifest.audioTrack = audio
        return manifest
    }

    // MARK: - Helpers

    func reset() {
        isDynamic = false
        minimumUpdatePeriod = 0
        timeShiftBufferDepth = 0
        presentationDuration = 0
        adaptations = []
        currentAdaptation = nil
        currentRep = nil
        currentTemplate = nil
        mpdBaseUrl = nil
        periodBaseUrl = nil
        periodTemplate = nil
        periodDuration = nil
        inPeriod = false
        inTimeline = false
        parsedFirstPeriod = false
        captureBaseUrl = false
        baseUrlCaptureOwner = nil
        nextTimelineTime = 0
    }

    func resolveBase(_ string: String?, relativeTo base: URL) -> URL {
        guard let string, !string.isEmpty else { return base }
        if let absolute = URL(string: string), absolute.scheme != nil { return absolute }
        return URL(string: string, relativeTo: base) ?? base
    }

    private func resolveBaseHierarchy(
        manifest: URL,
        mpd: String?,
        period: String?,
        adaptation: String?,
        representation: String?
    ) -> URL {
        [mpd, period, adaptation, representation].reduce(manifest) { current, component in
            resolveBase(component, relativeTo: current)
        }
    }

    /// Thay $RepresentationID$, $Bandwidth$, $Number%0Nd$, $Time$
    func substitute(_ template: String,
                    repId: String,
                    bandwidth: Int,
                    time: UInt64?,
                    number: Int?) -> String {
        var result = template.replacingOccurrences(of: "$RepresentationID$", with: repId)
        result = result.replacingOccurrences(of: "$Bandwidth$", with: String(bandwidth))

        if let number {
            result = result.replacingOccurrences(of: "$Number$", with: String(number))
            // $Number%05d$
            if let regex = try? NSRegularExpression(pattern: "\\$Number%0(\\d)d\\$") {
                let range = NSRange(result.startIndex..., in: result)
                let matches = regex.matches(in: result, range: range).reversed()
                for match in matches {
                    guard let full = Range(match.range, in: result),
                          let widthRange = Range(match.range(at: 1), in: result),
                          let width = Int(result[widthRange]) else { continue }
                    result.replaceSubrange(full, with: String(format: "%0\(width)d", number))
                }
            }
        }
        if let time {
            result = result.replacingOccurrences(of: "$Time$", with: String(time))
        }
        return result
    }

    func parseIsoDuration(_ text: String?) -> Double? {
        guard let text, text.hasPrefix("PT") || text.hasPrefix("P") else { return nil }
        var seconds = 0.0
        if let regex = try? NSRegularExpression(pattern: "(\\d+(?:\\.\\d+)?)([HMSD])") {
            let range = NSRange(text.startIndex..., in: text)
            for match in regex.matches(in: text, range: range) {
                guard let valueRange = Range(match.range(at: 1), in: text),
                      let unitRange = Range(match.range(at: 2), in: text),
                      let value = Double(text[valueRange]) else { continue }
                switch text[unitRange] {
                case "H": seconds += value * 3600
                case "M": seconds += value * 60
                case "S": seconds += value
                case "D": seconds += value * 86400
                default: break
                }
            }
        }
        return seconds
    }

    private func cappedSegmentCount(_ value: Double) -> Int {
        guard value.isFinite, value > 0 else { return 1 }
        if value >= 10_000 { return 10_000 }
        return max(1, Int(ceil(value)))
    }

    private func safeUInt64(_ value: Double) -> UInt64 {
        guard value.isFinite, value > 0 else { return 0 }
        if value >= Double(UInt64.max) { return UInt64.max }
        return UInt64(value)
    }

    // MARK: - XMLParserDelegate

    public func parser(_ parser: XMLParser, didStartElement elementName: String,
                       namespaceURI: String?, qualifiedName qName: String?,
                       attributes attributeDict: [String: String] = [:]) {
        currentText = ""

        switch elementName {
        case "MPD":
            isDynamic = attributeDict["type"] == "dynamic"
            minimumUpdatePeriod = parseIsoDuration(attributeDict["minimumUpdatePeriod"]) ?? 0
            timeShiftBufferDepth = parseIsoDuration(attributeDict["timeShiftBufferDepth"]) ?? 0
            presentationDuration = parseIsoDuration(attributeDict["mediaPresentationDuration"]) ?? 0

        case "BaseURL":
            captureBaseUrl = true
            if currentRep != nil {
                baseUrlCaptureOwner = .representation
            } else if currentAdaptation != nil {
                baseUrlCaptureOwner = .adaptation
            } else if inPeriod {
                baseUrlCaptureOwner = .period
            } else {
                baseUrlCaptureOwner = .mpd
            }

        case "Period":
            inPeriod = true
            periodBaseUrl = nil
            periodTemplate = nil
            if !parsedFirstPeriod {
                periodDuration = parseIsoDuration(attributeDict["duration"])
                parsedFirstPeriod = true
            }
            nextTimelineTime = 0

        case "AdaptationSet":
            var adaptation = Adaptation()
            adaptation.contentType = attributeDict["contentType"]
            adaptation.mimeType = attributeDict["mimeType"]
            adaptation.lang = attributeDict["lang"]
            currentAdaptation = adaptation

        case "Representation":
            var rep = Representation()
            rep.id = attributeDict["id"] ?? ""
            rep.bandwidth = Int(attributeDict["bandwidth"] ?? "0") ?? 0
            rep.width = Int(attributeDict["width"] ?? "0") ?? 0
            rep.height = Int(attributeDict["height"] ?? "0") ?? 0
            rep.codecs = attributeDict["codecs"] ?? ""
            currentRep = rep

        case "SegmentTemplate":
            var template = currentRep?.template
                ?? currentAdaptation?.template
                ?? periodTemplate
                ?? SegmentTemplate()
            if let value = attributeDict["timescale"] { template.timescale = Double(value) ?? template.timescale }
            if let value = attributeDict["duration"] { template.duration = Double(value) ?? template.duration }
            if let value = attributeDict["startNumber"] { template.startNumber = Int(value) ?? template.startNumber }
            if let value = attributeDict["initialization"] { template.initialization = value }
            if let value = attributeDict["media"] { template.media = value }
            if template.timescale <= 0 { template.timescale = 1 }
            currentTemplate = template

        case "S":
            if inTimeline, let current = currentTemplate {
                var entry = TimelineEntry()
                entry.startTime = Double(attributeDict["t"] ?? "") ?? nextTimelineTime
                entry.duration = Double(attributeDict["d"] ?? "0") ?? 0
                entry.repeatCount = Int(attributeDict["r"] ?? "0") ?? 0
                currentTemplate = current
                // tích luỹ vào template hiện hành
                var template = current
                template.timeline.append(entry)
                currentTemplate = template
                if entry.duration > 0 {
                    let repetitions = entry.repeatCount >= 0 ? min(entry.repeatCount, 10_000) + 1 : 1
                    nextTimelineTime = entry.startTime + Double(repetitions) * entry.duration
                }
            }

        case "SegmentTimeline":
            inTimeline = true
            nextTimelineTime = 0

        default:
            break
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    public func parser(_ parser: XMLParser, didEndElement elementName: String,
                       namespaceURI: String?, qualifiedName qName: String?) {
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        switch elementName {
        case "BaseURL":
            if captureBaseUrl {
                switch baseUrlCaptureOwner {
                case .some(.representation):
                    if currentRep?.baseUrl == nil { currentRep?.baseUrl = text }
                case .some(.adaptation):
                    if currentAdaptation?.baseUrl == nil { currentAdaptation?.baseUrl = text }
                case .some(.period):
                    if periodBaseUrl == nil { periodBaseUrl = text }
                case .some(.mpd):
                    if mpdBaseUrl == nil { mpdBaseUrl = text }
                case .none:
                    break
                }
                captureBaseUrl = false
                baseUrlCaptureOwner = nil
            }

        case "SegmentTemplate":
            if let template = currentTemplate {
                if currentRep != nil {
                    currentRep?.template = template
                } else if currentAdaptation != nil {
                    currentAdaptation?.template = template
                } else if inPeriod {
                    periodTemplate = template
                }
            }
            currentTemplate = nil

        case "SegmentTimeline":
            inTimeline = false

        case "Representation":
            if let rep = currentRep, currentAdaptation != nil {
                currentAdaptation?.representations.append(rep)
            }
            currentRep = nil

        case "AdaptationSet":
            if let adaptation = currentAdaptation {
                adaptations.append(adaptation)
            }
            currentAdaptation = nil

        case "Period":
            inPeriod = false

        default:
            break
        }
        currentText = ""
    }
}
