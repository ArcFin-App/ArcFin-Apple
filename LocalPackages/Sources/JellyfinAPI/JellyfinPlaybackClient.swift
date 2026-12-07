// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import VideoToolbox
import AuthCore
import Telemetry
import os

// MARK: - Playback models

public struct JellyfinMediaStream: Sendable, Equatable {
    public let index: Int
    public let type: String          // "Audio" | "Subtitle" | "Video"
    public let codec: String?
    public let language: String?
    public let displayTitle: String?
    public let isDefault: Bool
    public let isForced: Bool
    public let isExternal: Bool
    /// Server-provided path to fetch this subtitle track's content (relative to base URL) —
    /// nil for embedded/non-subtitle streams.
    public let deliveryUrl: String?
    /// Video-only — source pixel dimensions, used to cap the quality picker at what the
    /// source actually offers (no point advertising 4K for a 1080p source).
    public let width: Int?
    public let height: Int?
    /// Video-only — "SDR" | "HDR10" | "HDR10+" | "DolbyVision" | "HLG", nil if unknown.
    public let videoRange: String?
    /// Video-only, bits/sec — fallback for JellyfinPlaybackInfo.bitrate, since Jellyfin
    /// often leaves the MediaSource-level aggregate Bitrate null while still reporting
    /// this per-stream one.
    public let bitRate: Int?
    /// Video-only — e.g. "Main", "High", "Main 10". Diagnostic only for now (see
    /// PlaybackEngineSelector.choose's log line) — not yet used to pick an engine, since
    /// which specific profile/bitDepth combination actually breaks AVPlayerLayer rendering
    /// isn't confirmed yet.
    public let profile: String?
    /// Video-only — 8, 10, or 12.
    public let bitDepth: Int?
    /// Video-only — e.g. 150 means Level 15.0.
    public let level: Double?

    public init(index: Int, type: String, codec: String? = nil, language: String? = nil, displayTitle: String? = nil,
                isDefault: Bool = false, isForced: Bool = false, isExternal: Bool = false, deliveryUrl: String? = nil,
                width: Int? = nil, height: Int? = nil, videoRange: String? = nil, bitRate: Int? = nil,
                profile: String? = nil, bitDepth: Int? = nil, level: Double? = nil) {
        self.index = index; self.type = type; self.codec = codec; self.language = language
        self.displayTitle = displayTitle; self.isDefault = isDefault; self.isForced = isForced
        self.isExternal = isExternal; self.deliveryUrl = deliveryUrl; self.width = width; self.height = height
        self.videoRange = videoRange; self.bitRate = bitRate; self.profile = profile; self.bitDepth = bitDepth
        self.level = level
    }

    /// The first version's streams and container in a saved item-detail response (a
    /// download's detail.json), which keeps every stream's index, language and flags.
    public static func savedStreams(fromItemDetail data: Data) -> (container: String?, streams: [JellyfinMediaStream])? {
        guard let saved = try? JSONDecoder().decode(SavedItemDetailResponse.self, from: data) else { return nil }
        let source = saved.mediaSources?.first
        guard let streams = source?.mediaStreams ?? saved.mediaStreams else { return nil }
        return (source?.container, streams.map { $0.toStream() })
    }
}

private struct SavedItemDetailResponse: Decodable {
    let mediaSources: [MediaSourceResponse]?
    let mediaStreams: [MediaStreamStreamResponse]?
    enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources", mediaStreams = "MediaStreams"
    }
}

/// Trickplay scrub-thumbnail sprite sheet info (Jellyfin 10.9+ "Trickplay" plugin/core
/// feature — absent entirely if the server hasn't generated it for this item).
public struct JellyfinTrickplayInfo: Sendable {
    public let width: Int
    public let height: Int
    public let tileWidth: Int
    public let tileHeight: Int
    public let thumbnailCount: Int
    public let intervalMs: Int

    public init(width: Int, height: Int, tileWidth: Int, tileHeight: Int, thumbnailCount: Int, intervalMs: Int) {
        self.width = width; self.height = height; self.tileWidth = tileWidth; self.tileHeight = tileHeight
        self.thumbnailCount = thumbnailCount; self.intervalMs = intervalMs
    }
}

/// Mirrors Jellyfin's own three PlayMethod states — the server's dashboard distinguishes
/// these, so a client badge collapsing DirectStream and Transcode into one "Transcoding"
/// bucket disagrees with what the dashboard shows for the same session.
public enum JellyfinPlayMethod: String, Sendable {
    case directPlay = "Direct Play"
    case directStream = "Direct Stream"
    case transcode = "Transcoding"

    /// The value playback reports send as PlayMethod.
    public var reportValue: String {
        switch self {
        case .directPlay: "DirectPlay"
        case .directStream: "DirectStream"
        case .transcode: "Transcode"
        }
    }
}

public struct MediaVersion: Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let name: String
}

public struct JellyfinPlaybackInfo: Sendable {
    public let mediaSourceId: String
    public let playURL: URL
    public let playMethod: JellyfinPlayMethod
    public let container: String?
    public let runTimeTicks: Int64?
    public let audioStreams: [JellyfinMediaStream]
    public let subtitleStreams: [JellyfinMediaStream]
    public let defaultAudioStreamIndex: Int?
    public let defaultSubtitleStreamIndex: Int?
    public let trickplay: JellyfinTrickplayInfo?
    public let videoStream: JellyfinMediaStream?
    /// Source's total bitrate (bits/sec), when the server reports it — used to keep a
    /// forced remux download close to source quality instead of Jellyfin's low default
    /// transcode bitrate when none is specified.
    public let bitrate: Int?
    /// Every version of the item (e.g. 4K and 1080p files merged into one title), in the
    /// server's order; one entry when there's only one.
    public let versions: [MediaVersion]
    /// A live TV channel's tuner stream, opened by the PlaybackInfo call; close it when done.
    public var liveStreamId: String? = nil
    /// Ties playback reports to the server's encode for this stream, so a Stopped report
    /// ends it rather than leaving it to time out.
    public var playSessionId: String? = nil

    public init(mediaSourceId: String, playURL: URL, playMethod: JellyfinPlayMethod, container: String?, runTimeTicks: Int64?,
                audioStreams: [JellyfinMediaStream], subtitleStreams: [JellyfinMediaStream],
                defaultAudioStreamIndex: Int?, defaultSubtitleStreamIndex: Int?, trickplay: JellyfinTrickplayInfo?,
                videoStream: JellyfinMediaStream?, bitrate: Int?, versions: [MediaVersion],
                liveStreamId: String? = nil, playSessionId: String? = nil) {
        self.mediaSourceId = mediaSourceId; self.playURL = playURL; self.playMethod = playMethod
        self.container = container; self.runTimeTicks = runTimeTicks
        self.audioStreams = audioStreams; self.subtitleStreams = subtitleStreams
        self.defaultAudioStreamIndex = defaultAudioStreamIndex; self.defaultSubtitleStreamIndex = defaultSubtitleStreamIndex
        self.trickplay = trickplay; self.videoStream = videoStream; self.bitrate = bitrate; self.versions = versions
        self.liveStreamId = liveStreamId; self.playSessionId = playSessionId
    }

    public var isTranscoding: Bool { playMethod == .transcode }
    /// The server was asked to convert to AV1 first. Whether it could is only known from
    /// whether the stream plays (see AV1Encoding).
    public var askedForAV1: Bool {
        guard isTranscoding else { return false }
        let codecs = URLComponents(url: playURL, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name.caseInsensitiveCompare("VideoCodec") == .orderedSame }?.value ?? ""
        return codecs.lowercased().hasPrefix("av1")
    }
    public var isDolbyVision: Bool { (videoStream?.videoRange ?? "").localizedCaseInsensitiveContains("dolby") }
    public var isHDR: Bool {
        isDolbyVision || (videoStream?.videoRange ?? "").localizedCaseInsensitiveContains("hdr")
    }
}

/// One row of GET /Sessions — a currently-connected client, playing or idle.
public struct JellyfinSession: Sendable, Identifiable, Equatable {
    public let id: String
    public let userName: String?
    public let deviceName: String
    public let clientName: String
    public let nowPlayingItemName: String?
    public let isPaused: Bool
    public let positionTicks: Int64?
    public let runTimeTicks: Int64?
    public let lastActivityDate: Date?
    /// "DirectPlay", "DirectStream" or "Transcode", as the server reports it.
    public var playMethod: String? = nil
    public var transcode: Transcode? = nil
    public var supportsRemoteControl: Bool = false
    /// For the remote (#457): which device, what's playing on it and how.
    public var deviceId: String? = nil
    public var userId: String? = nil
    public var nowPlayingItemId: String? = nil
    public var nowPlayingSeriesName: String? = nil
    /// "S1 E4" for an episode.
    public var nowPlayingEpisodeCode: String? = nil
    public var volumeLevel: Int? = nil
    public var isMuted: Bool = false
    public var audioStreamIndex: Int? = nil
    public var subtitleStreamIndex: Int? = nil
    public var audioTracks: [Track] = []
    public var subtitleTracks: [Track] = []

    public struct Track: Sendable, Equatable, Identifiable {
        public let index: Int
        public let title: String
        public var id: Int { index }
    }

    public struct Transcode: Sendable, Equatable {
        public let bitrate: Int?
        public let videoCodec: String?
        public let audioCodec: String?
        public let isVideoDirect: Bool
        public let isAudioDirect: Bool
        /// The server's reasons, e.g. "VideoCodecNotSupported", "ContainerBitrateExceedsLimit".
        public let reasons: [String]
        public let hardwareAcceleration: String?
    }
}

/// Why the server wouldn't hand out a stream, so the player can say something useful.
public enum PlaybackStartError: Error, Equatable {
    /// The server answered with this HTTP status, e.g. 500 when a channel's source won't open.
    case server(status: Int)
    /// The profile isn't allowed to play it (PlaybackInfo's ErrorCode NotAllowed, or 403).
    case notAllowed
    /// Nothing the device plays can be made from it, often because transcoding is off for the profile.
    case noCompatibleStream
    /// The profile is already streaming on as many devices as it's allowed.
    case rateLimitExceeded
}

/// Caps applied when the user overrides automatic quality — nil means uncapped/Auto.
public struct StreamQualityCap: Sendable, Equatable {
    public let maxBitrate: Int?      // bits per second
    public let maxWidth: Int?
    /// When true, forces a transcode even if the source would already qualify for direct
    /// play under these caps (e.g. a 720p source with a 1080p cap) — a manual quality
    /// override should always visibly re-encode, not silently no-op.
    public let forceTranscode: Bool

    public init(maxBitrate: Int?, maxWidth: Int?, forceTranscode: Bool = false) {
        self.maxBitrate = maxBitrate
        self.maxWidth = maxWidth
        self.forceTranscode = forceTranscode
    }

    public static let auto = StreamQualityCap(maxBitrate: nil, maxWidth: nil)
}

extension JellyfinMediaClient {
    private static let playbackLog = Telemetry.logger(category: "Playback")


    // MARK: - Playback info (direct play / transcode decision)

    public func getPlaybackInfo(
        credential: ServerCredential,
        authHeader: String,
        itemId: String,
        mediaSourceId: String? = nil,
        quality: StreamQualityCap = .auto,
        audioStreamIndex: Int? = nil,
        subtitleStreamIndex: Int? = nil,
        forCast: Bool = false,
        nativeDecoder: Bool = false,
        burnInSubtitles: Bool = false
    ) async throws -> JellyfinPlaybackInfo {
        var comps = URLComponents(
            url: credential.baseURL.appendingPathComponent("Items/\(itemId)/PlaybackInfo"),
            resolvingAgainstBaseURL: false)!
        comps.queryItems = [.init(name: "UserId", value: credential.userID)]

        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 20

        var profile = forCast || !nativeDecoder
            ? Self.deviceProfile(forCast: forCast, baseURL: credential.baseURL)
            : Self.nativeDecoderProfile(baseURL: credential.baseURL)
        if burnInSubtitles { profile["SubtitleProfiles"] = Self.burnedInSubtitleProfiles }
        var body: [String: Any] = [
            "UserId": credential.userID,
            "AutoOpenLiveStream": true,
            "DeviceProfile": profile,
        ]
        if let maxBitrate = quality.maxBitrate { body["MaxStreamingBitrate"] = maxBitrate }
        // MaxWidth forces a resolution-based transcode even when the source's bitrate
        // metadata is missing or under the cap — MaxStreamingBitrate alone only forces a
        // transcode when the server actually has bitrate metadata to compare against.
        if let maxWidth = quality.maxWidth { body["MaxWidth"] = maxWidth }
        if quality.forceTranscode {
            body["EnableDirectPlay"] = false
            body["EnableDirectStream"] = false
        }
        if let audioStreamIndex { body["AudioStreamIndex"] = audioStreamIndex }
        if let subtitleStreamIndex { body["SubtitleStreamIndex"] = subtitleStreamIndex }
        if let mediaSourceId { body["MediaSourceId"] = mediaSourceId }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.arcfin.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200...299).contains(http.statusCode) else {
            Self.playbackLog.error("PlaybackInfo for \(itemId, privacy: .public) failed: HTTP \(http.statusCode)")
            throw http.statusCode == 403 ? PlaybackStartError.notAllowed : PlaybackStartError.server(status: http.statusCode)
        }

        let decoded = try JSONDecoder().decode(PlaybackInfoResponse.self, from: data)
        switch decoded.errorCode {
        case "NotAllowed": throw PlaybackStartError.notAllowed
        case "NoCompatibleStream": throw PlaybackStartError.noCompatibleStream
        case "RateLimitExceeded": throw PlaybackStartError.rateLimitExceeded
        default: break
        }
        guard let source = decoded.mediaSources.first(where: { $0.id == mediaSourceId }) ?? decoded.mediaSources.first
        else { throw URLError(.cannotParseResponse) }

        let playURL: URL
        let playMethod: JellyfinPlayMethod
        if let transcodingUrl = source.transcodingUrl {
            // TranscodingUrl is a relative path+query (e.g. "/videos/x/master.m3u8?...") —
            // appendingPathComponent would percent-encode the "?" into the path itself and
            // silently break the URL, so parse and recombine with the base host instead.
            guard let relative = URLComponents(string: transcodingUrl),
                  var combined = URLComponents(url: credential.baseURL, resolvingAgainstBaseURL: false)
            else { throw URLError(.badURL) }
            let basePath = combined.path.hasSuffix("/") ? String(combined.path.dropLast()) : combined.path
            let relativePath = relative.path.hasPrefix("/") ? relative.path : "/" + relative.path
            combined.path = basePath + relativePath
            combined.query = relative.query
            guard let url = combined.url else { throw URLError(.badURL) }
            playURL = url
            // "ContainerNotSupported" alone means every stream is already compatible and
            // only the container is being repackaged (a cheap remux, codecs untouched) —
            // that's Jellyfin's "Direct Stream", genuinely distinct from a real re-encode,
            // and its own dashboard doesn't label it "Transcoding" either.
            // The reply's own TranscodeReasons often comes back empty; the URL always has them.
            let urlReasons = relative.queryItems?
                .first { $0.name.caseInsensitiveCompare("TranscodeReasons") == .orderedSame }?.value?
                .split(separator: ",").map(String.init) ?? []
            let reasons = Set(source.transcodeReasons.flatMap { $0.isEmpty ? nil : $0 } ?? urlReasons)
            playMethod = (reasons.isEmpty || reasons == ["ContainerNotSupported"]) ? .directStream : .transcode
        } else {
            // The extension must be in the path, not just a query param — AVFoundation
            // demuxes a static stream by sniffing the URL's file extension, and without
            // one it falls back to the server's Content-Type, which is unreliable for
            // correctly picking up every track (this is what produced video-with-no-audio).
            let container = source.container ?? "mp4"
            var directComps = URLComponents(
                url: credential.baseURL.appendingPathComponent("Videos/\(itemId)/stream.\(container)"),
                resolvingAgainstBaseURL: false)!
            directComps.queryItems = [
                .init(name: "static", value: "true"),
                .init(name: "mediaSourceId", value: source.id),
                .init(name: "api_key", value: credential.accessToken),
            ]
            if let liveStreamId = source.liveStreamId {
                directComps.queryItems?.append(.init(name: "LiveStreamId", value: liveStreamId))
            }
            playURL = directComps.url!
            playMethod = .directPlay
        }

        Self.playbackLog.notice("""
            \(playMethod.rawValue, privacy: .public) for \(itemId, privacy: .public): \
            container \(source.container ?? "?", privacy: .public), \
            reasons \((source.transcodeReasons ?? []).joined(separator: ", "), privacy: .public)
            """)

        let streams = source.mediaStreams ?? []
        let audioStreams = streams.filter { $0.type == "Audio" }.map { $0.toStream() }
        let subtitleStreams = streams.filter { $0.type == "Subtitle" }.map { $0.toStream() }
        let videoStream = streams.first(where: { $0.type == "Video" })?.toStream()

        return JellyfinPlaybackInfo(
            mediaSourceId: source.id,
            playURL: playURL,
            playMethod: playMethod,
            container: source.container,
            runTimeTicks: source.runTimeTicks,
            audioStreams: audioStreams,
            subtitleStreams: subtitleStreams,
            defaultAudioStreamIndex: audioStreams.first(where: \.isDefault)?.index ?? audioStreams.first?.index,
            defaultSubtitleStreamIndex: subtitleStreams.first(where: \.isDefault)?.index,
            trickplay: source.trickplayInfo?.preferred(),
            videoStream: videoStream,
            bitrate: source.bitrate ?? videoStream?.bitRate,
            versions: decoded.mediaSources.map { MediaVersion(id: $0.id, name: $0.name ?? "Version") },
            liveStreamId: source.liveStreamId,
            playSessionId: decoded.playSessionId
        )
    }

    // MARK: - Network bandwidth probe

    /// Streams up to `sizeBytes` from Jellyfin's bandwidth-test endpoint for at most
    /// `duration` and returns the throughput in bits per second, or nil if the probe failed.
    /// A 1 MB sample finished before the connection got up to speed and under-read fast
    /// links, so this reads a bigger sample but stops on time on a slow one. The first
    /// chunk is left out so the server's response latency doesn't count as slowness.
    public func testBitrate(
        credential: ServerCredential,
        authHeader: String,
        sizeBytes: Int = 10_000_000,
        duration: Duration = .seconds(4)
    ) async -> Int? {
        var comps = URLComponents(
            url: credential.baseURL.appendingPathComponent("Playback/BitrateTest"),
            resolvingAgainstBaseURL: false)!
        comps.queryItems = [.init(name: "size", value: "\(sizeBytes)")]
        var req = URLRequest(url: comps.url!)
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 8

        let probe = ThroughputProbe()
        let session = URLSession(configuration: URLSession.arcfin.configuration(for: req.url), delegate: probe, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.dataTask(with: req).resume()
        let deadline = ContinuousClock.now + duration
        while !probe.isFinished, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return probe.bitsPerSecond
    }

    /// The tile-sheet URL for one trickplay tile — cache these client-side, each holds
    /// tileWidth × tileHeight individual thumbnail frames.
    public func trickplayTileURL(credential: ServerCredential, itemId: String, width: Int, tileIndex: Int) -> URL {
        var comps = URLComponents(
            url: credential.baseURL.appendingPathComponent("Videos/\(itemId)/Trickplay/\(width)/\(tileIndex).jpg"),
            resolvingAgainstBaseURL: false)!
        comps.queryItems = [.init(name: "api_key", value: credential.accessToken)]
        return comps.url!
    }

    // MARK: - Playback progress reporting

    public func reportPlaybackStart(credential: ServerCredential, authHeader: String, itemId: String, mediaSourceId: String, positionTicks: Int64, liveStreamId: String? = nil,
                                    playSessionId: String? = nil, playMethod: JellyfinPlayMethod = .directPlay) async {
        await postPlaybackEvent(credential: credential, authHeader: authHeader, path: "Sessions/Playing",
                                itemId: itemId, mediaSourceId: mediaSourceId, positionTicks: positionTicks, isPaused: false,
                                liveStreamId: liveStreamId, playSessionId: playSessionId, playMethod: playMethod)
    }

    /// The volume and mute state are what a remote shows for this session; left out, the
    /// server forgets the last ones.
    public func reportPlaybackProgress(credential: ServerCredential, authHeader: String, itemId: String, mediaSourceId: String, positionTicks: Int64, isPaused: Bool, liveStreamId: String? = nil,
                                       volumeLevel: Int? = nil, isMuted: Bool? = nil,
                                       playSessionId: String? = nil, playMethod: JellyfinPlayMethod = .directPlay) async {
        await postPlaybackEvent(credential: credential, authHeader: authHeader, path: "Sessions/Playing/Progress",
                                itemId: itemId, mediaSourceId: mediaSourceId, positionTicks: positionTicks, isPaused: isPaused,
                                liveStreamId: liveStreamId, volumeLevel: volumeLevel, isMuted: isMuted,
                                playSessionId: playSessionId, playMethod: playMethod)
    }

    public func reportPlaybackStopped(credential: ServerCredential, authHeader: String, itemId: String, mediaSourceId: String, positionTicks: Int64, liveStreamId: String? = nil,
                                      playSessionId: String? = nil, playMethod: JellyfinPlayMethod = .directPlay) async {
        await postPlaybackEvent(credential: credential, authHeader: authHeader, path: "Sessions/Playing/Stopped",
                                itemId: itemId, mediaSourceId: mediaSourceId, positionTicks: positionTicks, isPaused: false,
                                liveStreamId: liveStreamId, playSessionId: playSessionId, playMethod: playMethod)
    }

    /// Ends the server's encode for a stream that's been replaced (a track or quality change),
    /// which would otherwise run on until the server's idle timeout.
    public func stopActiveEncodings(credential: ServerCredential, authHeader: String, deviceId: String, playSessionId: String) async {
        var comps = URLComponents(url: credential.baseURL.appendingPathComponent("Videos/ActiveEncodings"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [.init(name: "deviceId", value: deviceId), .init(name: "playSessionId", value: playSessionId)]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "DELETE"
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 8
        _ = try? await URLSession.arcfin.data(for: req)
    }

    private func postPlaybackEvent(credential: ServerCredential, authHeader: String, path: String, itemId: String, mediaSourceId: String, positionTicks: Int64, isPaused: Bool, liveStreamId: String?,
                                   volumeLevel: Int? = nil, isMuted: Bool? = nil,
                                   playSessionId: String? = nil, playMethod: JellyfinPlayMethod = .directPlay) async {
        var req = URLRequest(url: credential.baseURL.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 8
        var body: [String: Any] = [
            "ItemId": itemId,
            "MediaSourceId": mediaSourceId,
            "PositionTicks": positionTicks,
            "IsPaused": isPaused,
            "PlayMethod": playMethod.reportValue,
        ]
        if let liveStreamId { body["LiveStreamId"] = liveStreamId }
        if let playSessionId { body["PlaySessionId"] = playSessionId }
        if let volumeLevel { body["VolumeLevel"] = volumeLevel }
        if let isMuted { body["IsMuted"] = isMuted }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await URLSession.arcfin.data(for: req)
    }

    // MARK: - Intro/credits skip markers (community "Intro Skipper" plugin — optional)

    /// Intro, recap, credits and preview spans for an item, in seconds. Read from Jellyfin's
    /// Media Segments API (10.10+), which the Intro Skipper, Chapter Segments Provider and
    /// SkipMe.db plugins all publish to; servers with only an older Intro Skipper fall back to
    /// its own IntroTimestamps endpoint.
    public func getSkipSegments(credential: ServerCredential, authHeader: String, itemId: String) async -> SkipSegments {
        if let segments = await fetchMediaSegments(credential: credential, authHeader: authHeader, itemId: itemId),
           !segments.isEmpty {
            return segments
        }
        async let intro = fetchLegacySegment(credential: credential, authHeader: authHeader, itemId: itemId, kind: "Introduction")
        async let credits = fetchLegacySegment(credential: credential, authHeader: authHeader, itemId: itemId, kind: "Credits")
        return SkipSegments(intro: await intro, credits: await credits)
    }

    private func fetchMediaSegments(credential: ServerCredential, authHeader: String, itemId: String) async -> SkipSegments? {
        var comps = URLComponents(
            url: credential.baseURL.appendingPathComponent("MediaSegments/\(itemId)"),
            resolvingAgainstBaseURL: false)!
        // The server binds this as a repeated parameter; a comma-joined value parses as one
        // bitwise-ORed enum value that matches no segment, so nothing came back.
        comps.queryItems = ["Intro", "Outro", "Recap", "Preview", "Commercial"].map { .init(name: "includeSegmentTypes", value: $0) }
        var req = URLRequest(url: comps.url!)
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 6
        guard let (data, resp) = try? await URLSession.arcfin.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let page = try? JSONDecoder().decode(MediaSegmentsPage.self, from: data)
        else { return nil }
        var result = SkipSegments()
        for segment in page.items {
            let span = Double(segment.startTicks) / 10_000_000 ... Double(max(segment.endTicks, segment.startTicks)) / 10_000_000
            // A provider can report more than one of a kind; the first one is the one to skip.
            switch segment.type {
            case "Intro": result.intro = result.intro ?? span
            case "Recap": result.recap = result.recap ?? span
            case "Outro": result.credits = result.credits ?? span
            case "Preview": result.preview = result.preview ?? span
            // Ad breaks come one per break, so every one is kept.
            case "Commercial": result.commercials.append(span)
            default: break
            }
        }
        return result
    }

    private func fetchLegacySegment(credential: ServerCredential, authHeader: String, itemId: String, kind: String) async -> ClosedRange<Double>? {
        var req = URLRequest(url: credential.baseURL.appendingPathComponent("Episode/\(itemId)/IntroTimestamps/\(kind)"))
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 6
        guard let (data, resp) = try? await URLSession.arcfin.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let segment = try? JSONDecoder().decode(LegacySegment.self, from: data),
              segment.valid != false, let end = segment.end, end > 0
        else { return nil }
        return min(segment.start ?? 0, end)...end
    }

    // MARK: - Active sessions (admin)

    /// GET /Sessions — every active session server-wide, not just this user's. Jellyfin
    /// itself returns 403 for a non-admin caller, which callers should treat the same as
    /// an empty result (the Admin Sessions screen is only reachable for admins anyway,
    /// but a token that stops being admin mid-session shouldn't crash, just show nothing).
    public func getActiveSessions(credential: ServerCredential, authHeader: String) async throws -> [JellyfinSession] {
        var req = URLRequest(url: credential.baseURL.appendingPathComponent("Sessions"))
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 10
        let (data, resp) = try await URLSession.arcfin.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode([SessionResponse].self, from: data).map { $0.toSession() }
    }

    public enum SessionCommand: String, Sendable {
        case stop = "Stop", pause = "Pause", unpause = "Unpause"
    }

    /// POST /Sessions/{id}/Playing/{command} — controls another client's playback (admin).
    public func sendPlaystateCommand(_ command: SessionCommand, sessionId: String, credential: ServerCredential, authHeader: String) async throws {
        var req = URLRequest(url: credential.baseURL.appendingPathComponent("Sessions/\(sessionId)/Playing/\(command.rawValue)"))
        req.httpMethod = "POST"
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 10
        let (_, resp) = try await URLSession.arcfin.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }

    /// POST /Sessions/{id}/Message — shows a message on another client's screen.
    public func sendSessionMessage(_ text: String, sessionId: String, credential: ServerCredential, authHeader: String) async throws {
        var req = URLRequest(url: credential.baseURL.appendingPathComponent("Sessions/\(sessionId)/Message"))
        req.httpMethod = "POST"
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10
        req.httpBody = try JSONSerialization.data(withJSONObject: ["Header": "Message from the server admin", "Text": text, "TimeoutMs": 15_000])
        let (_, resp) = try await URLSession.arcfin.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }

    // MARK: - Device profile

    /// AV1 in hardware: iPhone 15 Pro and later, M3 Macs and later, the newest Apple TVs.
    public static let decodesAV1InHardware = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)

    /// The codecs to ask the server to convert to, best first. AV1 leads when this device
    /// decodes it in hardware, the setting allows it and this server hasn't failed at it: a
    /// server with AV1 encoding off leaves it out by itself, and one that has it on without
    /// an AV1 encoder (Pascal NVENC, for one) fails, which AV1Encoding then remembers.
    static func transcodeVideoCodecs(_ base: String, baseURL: URL) -> String {
        AV1Encoding.isOffered(for: baseURL) ? "av1," + base : base
    }

    /// Aether decodes AV1 in software (dav1d) where there's no hardware decoder, which keeps
    /// up to 1080p; anything larger is converted by the server to HEVC instead.
    static var av1SoftwareLimit: [String: Any]? {
        guard !decodesAV1InHardware else { return nil }
        return ["Type": "Video", "Codec": "av1", "Conditions": [
            ["Condition": "LessThanEqual", "Property": "Width", "Value": "1920", "IsRequired": true],
        ]]
    }

    /// For engines that demux and decode on the device (Aether's FFmpeg + VideoToolbox, VLC):
    /// any container and codec plays as is, so the server only steps in when the bitrate
    /// cap forces a transcode, and image subtitles stay in the file for the engine to draw.
    static func nativeDecoderProfile(baseURL: URL) -> [String: Any] {
        if UserDefaults.standard.bool(forKey: "codecCompatibilityMode") { return compatibilityProfile }
        return [
        "MaxStreamingBitrate": 120_000_000,
        "DirectPlayProfiles": [
            ["Container": "mkv,webm,mp4,m4v,mov,avi,ts,m2ts,mpegts,mts,wmv,asf,flv,ogg,ogv,3gp,mpg,mpeg,vob",
             "Type": "Video"],
        ],
        "TranscodingProfiles": [
            [
                "Container": "mp4", "Type": "Video", "AudioCodec": "aac,ac3,eac3",
                "VideoCodec": transcodeVideoCodecs("hevc,h264", baseURL: baseURL), "Context": "Streaming", "Protocol": "hls",
                "MaxAudioChannels": "8", "MinSegments": "2", "BreakOnNonKeyFrames": true,
            ],
        ],
        "SubtitleProfiles": [
            ["Format": "vtt", "Method": "External"],
            ["Format": "pgssub", "Method": "Embed"],
            ["Format": "dvdsub", "Method": "Embed"],
            ["Format": "dvbsub", "Method": "Embed"],
        ],
        "CodecProfiles": [videoRangeProfile, av1SoftwareLimit].compactMap { $0 },
    ] }

    /// Compatibility Mode, the last resort for a file that won't play: direct play only
    /// H.264 and AAC in MP4, and have the server convert everything else to that, in SDR
    /// and stereo, with image subtitles burned in.
    static var compatibilityProfile: [String: Any] { [
        "MaxStreamingBitrate": 120_000_000,
        "DirectPlayProfiles": [
            ["Container": "mp4,m4v", "Type": "Video", "VideoCodec": "h264", "AudioCodec": "aac,mp3"],
        ],
        "TranscodingProfiles": [
            [
                "Container": "mp4", "Type": "Video", "AudioCodec": "aac",
                "VideoCodec": "h264", "Context": "Streaming", "Protocol": "hls",
                "MaxAudioChannels": "2", "MinSegments": "2", "BreakOnNonKeyFrames": true,
            ],
        ],
        "CodecProfiles": [
            ["Type": "Video", "Codec": "h264", "Conditions": [
                ["Condition": "LessThanEqual", "Property": "VideoBitDepth", "Value": "8"],
                ["Condition": "EqualsAny", "Property": "VideoRangeType", "Value": "SDR", "IsRequired": true],
            ]],
        ],
        "SubtitleProfiles": [
            ["Format": "vtt", "Method": "External"],
            ["Format": "pgssub", "Method": "Encode"],
            ["Format": "dvdsub", "Method": "Encode"],
            ["Format": "dvbsub", "Method": "Encode"],
        ],
    ] }

    /// The video ranges the server may send as is, from the Force HDR / Dolby Vision to
    /// Transcode settings. Anything else is tone mapped by the server, which fixes HDR that
    /// looks wrong on a device or display that claims support. nil when both are off.
    static var videoRangeProfile: [String: Any]? {
        let forceHDR = UserDefaults.standard.bool(forKey: "codecForceHDRTranscode")
        let forceDolbyVision = UserDefaults.standard.bool(forKey: "codecForceDolbyVisionTranscode")
        guard forceHDR || forceDolbyVision else { return nil }
        let allowed = forceHDR ? ["SDR"] : ["SDR", "HDR10", "HDR10Plus", "HLG"]
        return ["Type": "Video", "Conditions": [[
            "Condition": "EqualsAny", "Property": "VideoRangeType",
            "Value": allowed.joined(separator: "|"), "IsRequired": true,
        ]]]
    }

    /// Two escape hatches for device-specific codec issues, surfaced as user-facing toggles
    /// in CodecProfileSettingsView (Settings > Playback > Codec Compatibility) rather than
    /// hardcoded — a struct, not a View, so read straight from UserDefaults like the rest
    /// of the playback code's own settings reads (skipIntro/autoPlayNext etc.) already do.
    /// What a Chromecast plays, for Arcfin's Cast receiver to ask the server for the next
    /// episode with, as the phone asks for the first.
    public static func castDeviceProfile(baseURL: URL) -> [String: Any] {
        deviceProfile(forCast: true, baseURL: baseURL)
    }

    /// Every subtitle format burned into the picture, for a screen that shows only the stream.
    static let burnedInSubtitleProfiles: [[String: String]] =
        ["vtt", "srt", "subrip", "ass", "ssa", "mov_text", "ttml", "pgssub", "dvdsub", "dvbsub"]
            .map { ["Format": $0, "Method": "Encode"] }

    static func deviceProfile(forCast: Bool, baseURL: URL) -> [String: Any] {
        if !forCast, UserDefaults.standard.bool(forKey: "codecCompatibilityMode") { return compatibilityProfile }
        let allowHEVC = (UserDefaults.standard.object(forKey: "codecAllowHEVCDirectPlay") as? Bool) ?? true
        let allowSurroundAudio = UserDefaults.standard.bool(forKey: "codecAllowSurroundAudioDirectPlay")
        // AVFoundation plays AV1 only with a hardware decoder, and only in MP4 and MOV.
        let directVideoCodecs = (allowHEVC ? "h264,hevc" : "h264") + (decodesAV1InHardware && !forCast ? ",av1" : "")
        let videoCodecs = allowHEVC ? "h264,hevc" : "h264"
        // AudioCodec lists are deliberately narrow by default: AVFoundation can't reliably
        // decode ac3/eac3/dts to the built-in speaker/headphones on-device (only passthrough
        // to a compatible receiver, which isn't guaranteed) — claiming them as direct-play
        // compatible produced video with silent audio. Anything else gets remuxed with
        // audio transcoded to AAC while video stays copied, via the profiles below.
        var mp4AudioCodecs = "aac,mp3,alac,flac" + (allowSurroundAudio ? ",ac3,eac3,dts" : "")
        var movAudioCodecs = "aac,mp3,alac" + (allowSurroundAudio ? ",ac3,eac3,dts" : "")
        if forCast {
            // The Default Media Receiver decodes on the Chromecast itself, not through
            // AVFoundation: it handles ac3/eac3 but not alac/flac-in-mp4 or dts, so those get
            // transcoded to AAC regardless of the on-device surround toggle.
            mp4AudioCodecs = "aac,mp3,ac3,eac3"
            movAudioCodecs = mp4AudioCodecs
        }
        return [
        "MaxStreamingBitrate": 120_000_000,
        // mkv is deliberately absent — AVFoundation's native Matroska support is
        // unreliable even for codec-compatible files (routinely "Cannot Open" on
        // real-world encodes), so mkv sources always remux into HLS below instead.
        "DirectPlayProfiles": [
            ["Container": "mp4,m4v", "Type": "Video", "VideoCodec": directVideoCodecs, "AudioCodec": mp4AudioCodecs],
            ["Container": "mov", "Type": "Video", "VideoCodec": directVideoCodecs, "AudioCodec": movAudioCodecs],
        ],
        // HLS can only carry HEVC in fMP4 segments, and with h264 as the only output an HEVC
        // source in mkv was re-encoded in full instead of just repackaged. The Chromecast
        // receiver keeps the h264-in-ts output it's known to play.
        "TranscodingProfiles": [
            forCast ? [
                "Container": "ts", "Type": "Video", "AudioCodec": "aac",
                "VideoCodec": "h264", "Context": "Streaming", "Protocol": "hls",
                "MaxAudioChannels": "6", "MinSegments": "2", "BreakOnNonKeyFrames": true,
            ] : [
                "Container": "mp4", "Type": "Video", "AudioCodec": "aac",
                "VideoCodec": transcodeVideoCodecs(videoCodecs, baseURL: baseURL), "Context": "Streaming", "Protocol": "hls",
                "MaxAudioChannels": "6", "MinSegments": "2", "BreakOnNonKeyFrames": true,
            ],
        ],
        "CodecProfiles": [
            ["Type": "Video", "Codec": "h264",
             "Conditions": [["Condition": "LessThanEqual", "Property": "VideoBitDepth", "Value": "8"]]],
            // AVFoundation requires the HEVC FourCC tag to be hvc1, not hev1 (Apple's own
            // documented requirement) — a source tagged hev1 plays audio with a black video
            // screen, which is exactly the failure mode chased through most of this session.
            // IsRequired: false so a correctly-tagged hevc source isn't forced through an
            // unnecessary transcode; it still guides the tag Jellyfin writes when transcoding.
            ["Type": "Video", "Codec": "hevc",
             "Conditions": [["Condition": "EqualsAny", "Property": "VideoCodecTag", "Value": "hvc1", "IsRequired": false]]],
        ] + [videoRangeProfile].compactMap { $0 },
        // vtt only — the client parses/renders subtitles itself (see SubtitleLoader), so a
        // single consistent, easily-parsed format is preferable to juggling srt/ass too.
        // Jellyfin converts any source subtitle format to vtt on request.
        //
        // Image-based subtitle formats (Blu-ray/DVD/DVB) have no text to extract, so they
        // can never be satisfied by an External vtt profile — without a matching profile,
        // Jellyfin just can't deliver them and SubtitleLoader gets no deliveryUrl at all,
        // silently showing nothing. Encode tells Jellyfin to burn these into the transcoded
        // video instead; SubtitleLoader's existing "no deliveryUrl -> no overlay cues" path
        // already does the right thing here, since the text is now in the video itself.
        "SubtitleProfiles": [
            ["Format": "vtt", "Method": "External"],
            ["Format": "pgssub", "Method": "Encode"],
            ["Format": "dvdsub", "Method": "Encode"],
            ["Format": "dvbsub", "Method": "Encode"],
        ],
    ] }
}

// MARK: - AV1 conversion

/// Whether to ask a server to convert to AV1. There's no API that says whether the server's
/// GPU can encode AV1, so it's learned: a conversion to AV1 that fails marks the server,
/// and it's asked for HEVC from then on. Turning the setting off and on again forgets that.
/// Off unless someone turns it on.
public enum AV1Encoding {
    public static let settingKey = "codecAllowAV1Transcode"
    private static func failedKey(_ baseURL: URL) -> String { "arcfin.av1EncodeFailed.\(baseURL.host ?? "")" }

    public static var isAllowed: Bool {
        UserDefaults.standard.bool(forKey: settingKey)
    }

    static func isOffered(for baseURL: URL) -> Bool {
        JellyfinMediaClient.decodesAV1InHardware && isAllowed
            && !UserDefaults.standard.bool(forKey: failedKey(baseURL))
    }

    public static func markFailed(on baseURL: URL) {
        UserDefaults.standard.set(true, forKey: failedKey(baseURL))
    }

    /// What the Arcfin Sync plugin's test encode found on this server: when it can't encode
    /// AV1 it's never asked for, without waiting for a conversion to fail first; when it can,
    /// an old failure from before (a driver since updated, say) is forgotten.
    public static func apply(serverEncodesAV1: Bool, on baseURL: URL) {
        if serverEncodesAV1 {
            UserDefaults.standard.removeObject(forKey: failedKey(baseURL))
        } else {
            markFailed(on: baseURL)
        }
    }

    /// Forgets every server's failure, for when the setting is turned back on.
    public static func forgetFailures() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("arcfin.av1EncodeFailed.") {
            defaults.removeObject(forKey: key)
        }
    }
}

// MARK: - Download conversion

/// What a lower-quality download is converted to. A quality tier's bitrate is what H.264
/// needs for that picture; HEVC needs about 60% of it and AV1 about half, so the same tier
/// comes out smaller. A codec is only counted on when the server is known to encode it:
/// Jellyfin falls back to H.264 when Allow HEVC/AV1 Encoding is off, and H.264 at HEVC's
/// bitrate would look worse than before.
public struct DownloadEncoding: Sendable, Equatable {
    /// For Jellyfin's VideoCodec, best first.
    public let videoCodecs: String
    /// The codec the download comes down in, when that's known.
    public let codec: String?
    let efficiency: Double

    /// The server's settings couldn't be read: HEVC if it allows it, at H.264's bitrate.
    public static let unknown = DownloadEncoding(videoCodecs: "hevc,h264", codec: nil, efficiency: 1)

    /// `allowsHEVC`/`allowsAV1`: the server's encoding settings, nil when they can't be read
    /// (only admins can). `encodesAV1`: the Arcfin Sync plugin's test encode, nil without it.
    public static func choose(allowsHEVC: Bool?, allowsAV1: Bool?, encodesAV1: Bool?) -> DownloadEncoding {
        if allowsAV1 == true, encodesAV1 == true, JellyfinMediaClient.decodesAV1InHardware {
            return DownloadEncoding(videoCodecs: "av1,hevc,h264", codec: "av1", efficiency: 0.5)
        }
        switch allowsHEVC {
        case true?: return DownloadEncoding(videoCodecs: "hevc,h264", codec: "hevc", efficiency: 0.6)
        case false?: return DownloadEncoding(videoCodecs: "h264", codec: "h264", efficiency: 1)
        case nil: return .unknown
        }
    }

    /// The video bitrate to ask for a tier: the tier's own scaled to the codec, no more than
    /// the source's picture needs in that codec, and never more than the source itself.
    public func videoBitrate(forTier tier: Int, sourceBitrate: Int?, sourceCodec: String?) -> Int {
        let scaled = Double(tier) * efficiency
        guard let sourceBitrate, sourceBitrate > 0 else { return Int(scaled) }
        let source = Double(sourceBitrate)
        return Int(min(scaled, source * efficiency / Self.efficiency(of: sourceCodec), source))
    }

    /// When converting would save less than a tenth, the original is the better download.
    public func keepsOriginal(forTier tier: Int, sourceBitrate: Int?, sourceCodec: String?) -> Bool {
        guard let sourceBitrate, sourceBitrate > 0 else { return false }
        return Double(videoBitrate(forTier: tier, sourceBitrate: sourceBitrate, sourceCodec: sourceCodec)) >= Double(sourceBitrate) * 0.9
    }

    static func efficiency(of codec: String?) -> Double {
        switch codec?.lowercased() {
        case "hevc", "h265": 0.6
        case "av1": 0.5
        case "vp9": 0.65
        default: 1
        }
    }
}

// MARK: - Private response decoders

struct SessionResponse: Decodable {
    struct NowPlayingItem: Decodable {
        struct Stream: Decodable {
            let index: Int?
            let type: String?
            let displayTitle: String?
            let language: String?
            enum CodingKeys: String, CodingKey {
                case index = "Index", type = "Type", displayTitle = "DisplayTitle", language = "Language"
            }
        }
        let id: String?
        let name: String?
        let runTimeTicks: Int64?
        let seriesName: String?
        let indexNumber: Int?
        let parentIndexNumber: Int?
        let mediaStreams: [Stream]?
        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case name = "Name"
            case runTimeTicks = "RunTimeTicks"
            case seriesName = "SeriesName"
            case indexNumber = "IndexNumber"
            case parentIndexNumber = "ParentIndexNumber"
            case mediaStreams = "MediaStreams"
        }
    }
    struct PlayState: Decodable {
        let isPaused: Bool?
        let positionTicks: Int64?
        let playMethod: String?
        let volumeLevel: Int?
        let isMuted: Bool?
        let audioStreamIndex: Int?
        let subtitleStreamIndex: Int?
        enum CodingKeys: String, CodingKey {
            case isPaused = "IsPaused"
            case positionTicks = "PositionTicks"
            case playMethod = "PlayMethod"
            case volumeLevel = "VolumeLevel"
            case isMuted = "IsMuted"
            case audioStreamIndex = "AudioStreamIndex"
            case subtitleStreamIndex = "SubtitleStreamIndex"
        }
    }
    struct TranscodingInfo: Decodable {
        let bitrate: Int?
        let videoCodec: String?
        let audioCodec: String?
        let isVideoDirect: Bool?
        let isAudioDirect: Bool?
        let transcodeReasons: [String]?
        let hardwareAccelerationType: String?
        enum CodingKeys: String, CodingKey {
            case bitrate = "Bitrate", videoCodec = "VideoCodec", audioCodec = "AudioCodec"
            case isVideoDirect = "IsVideoDirect", isAudioDirect = "IsAudioDirect"
            case transcodeReasons = "TranscodeReasons", hardwareAccelerationType = "HardwareAccelerationType"
        }
    }
    let id: String
    let userName: String?
    let deviceName: String?
    let client: String?
    let nowPlayingItem: NowPlayingItem?
    let playState: PlayState?
    // Decoded as a raw string, not Date — Jellyfin's timestamp format (fractional-second
    // ISO 8601) doesn't match JSONDecoder's default .deferredToDate strategy, and a single
    // unparseable field on one session shouldn't fail decoding the whole session list.
    let lastActivityDate: String?
    let transcodingInfo: TranscodingInfo?
    let supportsRemoteControl: Bool?
    let deviceId: String?
    let userId: String?

    enum CodingKeys: String, CodingKey {
        case deviceId = "DeviceId"
        case userId = "UserId"
        case transcodingInfo = "TranscodingInfo"
        case supportsRemoteControl = "SupportsRemoteControl"
        case id = "Id"
        case userName = "UserName"
        case deviceName = "DeviceName"
        case client = "Client"
        case nowPlayingItem = "NowPlayingItem"
        case playState = "PlayState"
        case lastActivityDate = "LastActivityDate"
    }

    func toSession() -> JellyfinSession {
        // Created fresh per call rather than cached statically — this only ever runs over
        // a short Sessions list (not a hot path), and ISO8601DateFormatter isn't Sendable,
        // so a shared static instance would need extra ceremony for no real benefit here.
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plainFormatter = ISO8601DateFormatter()
        let parsedDate = lastActivityDate.flatMap {
            fractionalFormatter.date(from: $0) ?? plainFormatter.date(from: $0)
        }
        return JellyfinSession(
            id: id, userName: userName, deviceName: deviceName ?? "Unknown Device",
            clientName: client ?? "Unknown Client",
            nowPlayingItemName: nowPlayingItem?.name,
            isPaused: playState?.isPaused ?? false,
            positionTicks: playState?.positionTicks,
            runTimeTicks: nowPlayingItem?.runTimeTicks,
            lastActivityDate: parsedDate,
            playMethod: playState?.playMethod,
            transcode: transcodingInfo.map {
                JellyfinSession.Transcode(
                    bitrate: $0.bitrate, videoCodec: $0.videoCodec, audioCodec: $0.audioCodec,
                    isVideoDirect: $0.isVideoDirect ?? false, isAudioDirect: $0.isAudioDirect ?? false,
                    reasons: $0.transcodeReasons ?? [], hardwareAcceleration: $0.hardwareAccelerationType)
            },
            supportsRemoteControl: supportsRemoteControl ?? false,
            deviceId: deviceId,
            userId: userId,
            nowPlayingItemId: nowPlayingItem?.id,
            nowPlayingSeriesName: nowPlayingItem?.seriesName,
            nowPlayingEpisodeCode: nowPlayingItem.flatMap { item in
                guard let episode = item.indexNumber else { return nil }
                return item.parentIndexNumber.map { "S\($0) E\(episode)" } ?? "E\(episode)"
            },
            volumeLevel: playState?.volumeLevel,
            isMuted: playState?.isMuted ?? false,
            audioStreamIndex: playState?.audioStreamIndex,
            subtitleStreamIndex: playState?.subtitleStreamIndex,
            audioTracks: Self.tracks(nowPlayingItem?.mediaStreams, type: "Audio"),
            subtitleTracks: Self.tracks(nowPlayingItem?.mediaStreams, type: "Subtitle")
        )
    }

    private static func tracks(_ streams: [NowPlayingItem.Stream]?, type: String) -> [JellyfinSession.Track] {
        (streams ?? []).compactMap { stream in
            guard stream.type == type, let index = stream.index else { return nil }
            return JellyfinSession.Track(index: index, title: stream.displayTitle ?? stream.language ?? "Track \(index)")
        }
    }
}

private struct PlaybackInfoResponse: Decodable {
    let mediaSources: [MediaSourceResponse]
    /// "NotAllowed", "NoCompatibleStream" or "RateLimitExceeded" when the server refuses.
    let errorCode: String?
    let playSessionId: String?
    enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources", errorCode = "ErrorCode", playSessionId = "PlaySessionId"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mediaSources = try c.decodeIfPresent([MediaSourceResponse].self, forKey: .mediaSources) ?? []
        errorCode = try c.decodeIfPresent(String.self, forKey: .errorCode)
        playSessionId = try c.decodeIfPresent(String.self, forKey: .playSessionId)
    }
}

private struct MediaSourceResponse: Decodable {
    let id: String
    let container: String?
    let runTimeTicks: Int64?
    let transcodingUrl: String?
    let transcodeReasons: [String]?
    let mediaStreams: [MediaStreamStreamResponse]?
    let trickplayInfo: [String: TrickplayResponse]?
    let bitrate: Int?
    let name: String?
    let liveStreamId: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", container = "Container", runTimeTicks = "RunTimeTicks"
        case liveStreamId = "LiveStreamId"
        case transcodingUrl = "TranscodingUrl", transcodeReasons = "TranscodeReasons"
        case mediaStreams = "MediaStreams"
        case trickplayInfo = "TrickplayInfo"
        case bitrate = "Bitrate"
    }
}

private struct TrickplayResponse: Decodable {
    let width: Int
    let height: Int
    let tileWidth: Int
    let tileHeight: Int
    let thumbnailCount: Int
    let interval: Int

    enum CodingKeys: String, CodingKey {
        case width = "Width", height = "Height"
        case tileWidth = "TileWidth", tileHeight = "TileHeight"
        case thumbnailCount = "ThumbnailCount", interval = "Interval"
    }
}

private extension [String: TrickplayResponse] {
    /// Smallest available resolution — a fast-loading, small scrub-preview image is
    /// preferable here since it's only ever shown at thumbnail size.
    func preferred() -> JellyfinTrickplayInfo? {
        guard let smallest = values.min(by: { $0.width < $1.width }) else { return nil }
        return JellyfinTrickplayInfo(
            width: smallest.width, height: smallest.height,
            tileWidth: smallest.tileWidth, tileHeight: smallest.tileHeight,
            thumbnailCount: smallest.thumbnailCount, intervalMs: smallest.interval
        )
    }
}

private struct MediaStreamStreamResponse: Decodable {
    let index: Int
    let type: String
    let codec: String?
    let language: String?
    let displayTitle: String?
    let isDefault: Bool?
    let isForced: Bool?
    let isExternal: Bool?
    let deliveryUrl: String?
    let width: Int?
    let height: Int?
    let videoRange: String?
    let bitRate: Int?
    let profile: String?
    let bitDepth: Int?
    let level: Double?

    enum CodingKeys: String, CodingKey {
        case index = "Index", type = "Type", codec = "Codec", language = "Language"
        case displayTitle = "DisplayTitle", isDefault = "IsDefault"
        case isForced = "IsForced", isExternal = "IsExternal"
        case deliveryUrl = "DeliveryUrl"
        case width = "Width", height = "Height", videoRange = "VideoRange"
        case bitRate = "BitRate"
        case profile = "Profile", bitDepth = "BitDepth", level = "Level"
    }

    func toStream() -> JellyfinMediaStream {
        JellyfinMediaStream(
            index: index, type: type, codec: codec, language: language,
            displayTitle: displayTitle, isDefault: isDefault ?? false,
            isForced: isForced ?? false, isExternal: isExternal ?? false,
            deliveryUrl: deliveryUrl, width: width, height: height, videoRange: videoRange,
            bitRate: bitRate, profile: profile, bitDepth: bitDepth, level: level
        )
    }
}

public struct SkipSegments: Sendable, Equatable {
    public var intro: ClosedRange<Double>?
    public var recap: ClosedRange<Double>?
    public var credits: ClosedRange<Double>?
    /// A "next time on" preview, usually after the credits.
    public var preview: ClosedRange<Double>?
    /// Ad breaks, in order: a recording's commercials, or ones a segment plugin found.
    public var commercials: [ClosedRange<Double>]

    public init(intro: ClosedRange<Double>? = nil, recap: ClosedRange<Double>? = nil,
                credits: ClosedRange<Double>? = nil, preview: ClosedRange<Double>? = nil,
                commercials: [ClosedRange<Double>] = []) {
        self.intro = intro; self.recap = recap; self.credits = credits; self.preview = preview
        self.commercials = commercials
    }

    public var isEmpty: Bool { intro == nil && recap == nil && credits == nil && preview == nil && commercials.isEmpty }
}

private struct MediaSegmentsPage: Decodable {
    struct Segment: Decodable {
        let type: String
        let startTicks: Int64
        let endTicks: Int64
        enum CodingKeys: String, CodingKey { case type = "Type", startTicks = "StartTicks", endTicks = "EndTicks" }
    }
    let items: [Segment]
    enum CodingKeys: String, CodingKey { case items = "Items" }
}

/// The older Intro Skipper response: `IntroStart`/`IntroEnd` (seconds) for whichever kind
/// was asked for, with `Valid` false when nothing was detected.
private struct LegacySegment: Decodable {
    let start: Double?
    let end: Double?
    let valid: Bool?
    enum CodingKeys: String, CodingKey { case start = "IntroStart", end = "IntroEnd", valid = "Valid" }
}

private final class ThroughputProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var failed = false
    private var finished = false
    private var firstChunkAt: Date?
    private var lastChunkAt: Date?
    private var bytesAfterFirstChunk = 0

    var isFinished: Bool { lock.withLock { finished } }

    var bitsPerSecond: Int? {
        lock.withLock {
            guard !failed, let firstChunkAt, let lastChunkAt, bytesAfterFirstChunk > 0 else { return nil }
            let elapsed = lastChunkAt.timeIntervalSince(firstChunkAt)
            guard elapsed > 0.05 else { return nil }
            return Int(Double(bytesAfterFirstChunk) * 8 / elapsed)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            lock.withLock { failed = true; finished = true }
            return .cancel
        }
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let now = Date()
        lock.withLock {
            if firstChunkAt == nil {
                firstChunkAt = now
            } else {
                bytesAfterFirstChunk += data.count
            }
            lastChunkAt = now
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock { finished = true }
    }
}

/// Which audio and subtitle tracks a download keeps. A key names a track the same way across
/// a season's episodes, whose stream numbers can differ. Nil keeps every audio track, and for
/// subtitles follows Settings › Downloads › Subtitles.
public struct DownloadTracks: Codable, Sendable, Equatable, Hashable {
    public var audio: [String]?
    public var subtitles: [String]?

    public init(audio: [String]? = nil, subtitles: [String]? = nil) {
        self.audio = audio
        self.subtitles = subtitles
    }

    public static let all = DownloadTracks()

    public static func key(_ stream: JellyfinMediaStream) -> String {
        let title = (stream.displayTitle ?? "").replacingOccurrences(of: " - Default", with: "")
        return [stream.language ?? "", stream.codec ?? "", stream.isForced ? "forced" : "", title].joined(separator: "|")
    }

    /// The audio tracks to keep, the default one first: a converted video carries the first
    /// and the rest are added to it. Never empty when there's any audio. An episode without
    /// the exact tracks picked keeps those in the same languages, else its default track.
    public func audioStreams(from streams: [JellyfinMediaStream], defaultIndex: Int?) -> [JellyfinMediaStream] {
        var picked = streams
        if let audio {
            let keys = Set(audio)
            picked = streams.filter { keys.contains(Self.key($0)) }
            if picked.isEmpty {
                let languages = Set(audio.compactMap { $0.split(separator: "|", omittingEmptySubsequences: false).first.map(String.init) }
                    .filter { !$0.isEmpty })
                picked = streams.filter { languages.contains($0.language ?? "") }
            }
            if picked.isEmpty {
                picked = streams.filter { $0.index == defaultIndex }
                if picked.isEmpty { picked = Array(streams.prefix(1)) }
            }
        }
        let first = picked.firstIndex { $0.index == defaultIndex } ?? picked.firstIndex(where: \.isDefault)
        if let first, first > 0 { picked.insert(picked.remove(at: first), at: 0) }
        return picked
    }

    /// The subtitle tracks to save, or nil to follow the setting.
    public func subtitleStreams(from streams: [JellyfinMediaStream]) -> [JellyfinMediaStream]? {
        guard let subtitles else { return nil }
        let keys = Set(subtitles)
        return streams.filter { keys.contains(Self.key($0)) }
    }
}
