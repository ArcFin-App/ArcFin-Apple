// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Observation
#if canImport(GoogleCast)
import GoogleCast
#endif

/// Chromecast sender wrapper. Compiles on every platform this package targets, but is only
/// functional on iOS — GoogleCast has no tvOS/macOS SDK at all, so everything below
/// `#if canImport(GoogleCast)` no-ops on other platforms rather than needing every call
/// site in the app to wrap itself in its own platform check.
///
/// Casts to Arcfin's own receiver (its splash, loading and idle screens on the TV, served from
/// arcfin.psmattas.com/cast/receiver/) once its app ID is in Info.plist, and to Google's default
/// styled media receiver until then. Either way via a direct, pre-authenticated stream URL — the receiver plays
/// the URL itself, it isn't handed Arcfin's own Authorization header, so a URL with the
/// token already embedded as a query parameter is required (JellyfinMediaClient's direct
/// stream URLs already support this).
@MainActor
@Observable
public final class CastManager: NSObject {
    public static let shared = CastManager()

    public private(set) var isCastAvailable = false
    /// A Cast device is on this network (or one is connected). Off on mobile data, where the
    /// Cast button hides itself.
    public private(set) var hasDevices = false
    public private(set) var isConnected = false
    public private(set) var isConnecting = false
    public private(set) var isPaused = false
    public private(set) var volume: Float = 1
    /// Title of whatever this app last loaded onto the receiver, for UI that outlives the
    /// player screen (the mini controller). Cleared when the session ends.
    public private(set) var nowPlayingTitle: String?
    /// The Jellyfin item on the receiver, so the mini controller can reopen its player. Sent
    /// along as the media's customData, so a session resumed after a relaunch still has it.
    public private(set) var nowPlayingItemID: String?
    /// The line under the title (a show and episode, an artist), the length and the artwork of
    /// what's on the receiver, for the Lock Screen's Live Activity.
    public private(set) var nowPlayingSubtitle: String?
    public private(set) var nowPlayingDurationSeconds: TimeInterval?
    public private(set) var nowPlayingImageURL: URL?
    /// Arcfin's receiver says it's reporting playback to the server itself, so the phone
    /// stops, and the server never gets both. Off until the receiver confirms, so an older
    /// receiver or one that can't reach the server leaves the phone reporting.
    public private(set) var receiverReports = false
    /// Arcfin's receiver plays the next episode itself when one ends, so the phone doesn't
    /// load it as well.
    public private(set) var receiverPlaysNext = false
    /// When this app last loaded the receiver: a status for the item before can still arrive
    /// for a moment after, and mustn't read as the receiver having moved on.
    @ObservationIgnored private var lastLoadAt = Date.distantPast
    #if canImport(GoogleCast)
    // Only touched from GCK's callbacks, which arrive on the main thread.
    @ObservationIgnored nonisolated(unsafe) private var channel: GCKGenericChannel?
    #endif
    /// The messages between the app and Arcfin's receiver.
    public nonisolated static let messageNamespace = "urn:x-cast:com.psmattas.arcfin"
    /// Bumps each time the receiver reports the loaded item played to its end — observers
    /// use the change as an event (e.g. to cast the next episode); the value itself is
    /// meaningless.
    public private(set) var playbackFinishedCount = 0
    @ObservationIgnored private var lastStatusWasFinished = false
    public private(set) var deviceName: String?
    /// Updated on every GCKRemoteMediaClient status tick (at least once/second while
    /// playing) rather than read on demand — by the time a session actually ends,
    /// `currentSession` is already nil, so `currentPositionSeconds()` can no longer see
    /// where playback left off. This is what local playback resumes from after a cast
    /// session ends. Cleared at the start of the next session so a stale value never leaks
    /// into it.
    public private(set) var lastKnownPositionSeconds: TimeInterval?

    private var didStart = false

    private override init() { super.init() }

    /// Call once, as early as possible at app launch (see AppDelegate) — Google's own
    /// documented requirement is that GCKCastContext exists before any Cast UI/session code
    /// runs.
    public func start() {
        #if canImport(GoogleCast)
        guard !didStart else { return }
        didStart = true
        let receiver = Self.receiverApplicationID(
            infoValue: Bundle.main.object(forInfoDictionaryKey: Self.receiverInfoKey)) ?? kGCKDefaultMediaReceiverApplicationID
        let criteria = GCKDiscoveryCriteria(applicationID: receiver)
        let options = GCKCastOptions(discoveryCriteria: criteria)
        // The phone's volume buttons turn the TV up and down while casting, as in other apps.
        options.physicalVolumeButtonsWillControlDeviceVolume = true
        GCKCastContext.setSharedInstanceWith(options)
        GCKCastContext.sharedInstance().sessionManager.add(self)
        isCastAvailable = true
        hasDevices = GCKCastContext.sharedInstance().castState != .noDevicesAvailable
        NotificationCenter.default.addObserver(forName: .gckCastStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hasDevices = GCKCastContext.sharedInstance().castState != .noDevicesAvailable
            }
        }
        #endif
    }

    /// Info.plist's Arcfin receiver app ID, from the Google Cast SDK Developer Console. Its
    /// `_<ID>._googlecast._tcp` entry has to be in NSBonjourServices too, or iOS hides the TVs.
    public nonisolated static let receiverInfoKey = "ArcfinCastReceiverAppID"

    /// The Arcfin receiver's app ID when one is set: eight hexadecimal digits. nil means
    /// Google's default receiver.
    public nonisolated static func receiverApplicationID(infoValue: Any?) -> String? {
        guard let id = (infoValue as? String)?.trimmingCharacters(in: .whitespaces).uppercased(),
              id.count == 8, id.allSatisfy(\.isHexDigit) else { return nil }
        return id
    }

    /// What Arcfin's receiver says it's doing, from its status message, or nil for any other.
    public nonisolated static func receiverStatus(from message: String) -> (reports: Bool, playsNext: Bool)? {
        guard let data = message.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["type"] as? String == "status" else { return nil }
        return (object["reports"] as? Bool ?? false, object["playsNext"] as? Bool ?? false)
    }

    // MARK: - Media control

    public struct SubtitleTrack: Sendable {
        public let id: Int
        public let url: URL
        public let languageCode: String?
        public let name: String?

        public init(id: Int, url: URL, languageCode: String?, name: String?) {
            self.id = id
            self.url = url
            self.languageCode = languageCode
            self.name = name
        }
    }

    /// How subtitles look on the TV, from the player's own subtitle settings. Colours are CSS
    /// hex with alpha (#RRGGBBAA), which is what the receiver takes.
    public struct SubtitleStyle: Sendable, Equatable {
        public enum Edge: Sendable, Equatable { case none, outline }
        public let fontScale: Double
        public let foreground: String
        public let background: String
        public let edge: Edge

        public init(fontScale: Double, foreground: String, background: String, edge: Edge) {
            self.fontScale = fontScale
            self.foreground = foreground
            self.background = background
            self.edge = edge
        }

        #if canImport(GoogleCast)
        var trackStyle: GCKMediaTextTrackStyle {
            let style = GCKMediaTextTrackStyle.createDefault()
            style.fontScale = fontScale
            style.foregroundColor = GCKColor(cssString: foreground)
            style.backgroundColor = GCKColor(cssString: background)
            style.edgeType = edge == .outline ? .outline : .none
            style.edgeColor = GCKColor(cssString: "#000000FF")
            style.windowType = .none
            style.fontGenericFamily = .sansSerif
            return style
        }
        #endif
    }

    /// Restyles the subtitles on the TV without reloading what's playing.
    public func setSubtitleStyle(_ style: SubtitleStyle) {
        #if canImport(GoogleCast)
        GCKCastContext.sharedInstance().sessionManager.currentSession?.remoteMediaClient?.setTextTrackStyle(style.trackStyle)
        #endif
    }

    public func loadMedia(
        itemID: String, streamURL: URL, title: String, subtitle: String?, posterImageURL: URL?,
        contentType: String, startPositionSeconds: TimeInterval,
        subtitleTracks: [SubtitleTrack] = [], activeSubtitleTrackID: Int? = nil,
        subtitleStyle: SubtitleStyle? = nil,
        receiverDetails: String? = nil,
        isTransportStreamHLS: Bool = false, isLive: Bool = false
    ) {
        #if canImport(GoogleCast)
        guard let client = GCKCastContext.sharedInstance().sessionManager.currentSession?.remoteMediaClient else { return }
        lastLoadAt = Date()
        receiverReports = false
        receiverPlaysNext = false
        nowPlayingTitle = title
        nowPlayingItemID = itemID
        nowPlayingSubtitle = subtitle
        nowPlayingImageURL = posterImageURL
        nowPlayingDurationSeconds = nil

        let metadata = GCKMediaMetadata(metadataType: .movie)
        metadata.setString(title, forKey: kGCKMetadataKeyTitle)
        if let subtitle { metadata.setString(subtitle, forKey: kGCKMetadataKeySubtitle) }
        if let posterImageURL { metadata.addImage(GCKImage(url: posterImageURL, width: 480, height: 720)) }

        let infoBuilder = GCKMediaInformationBuilder(contentURL: streamURL)
        infoBuilder.contentType = contentType
        infoBuilder.streamType = isLive ? .live : .buffered
        infoBuilder.metadata = metadata
        infoBuilder.customData = [Self.itemIDKey: itemID]
        if isTransportStreamHLS {
            // Left undefined the receiver guesses the segment layout, and the guess for
            // Jellyfin's TS+AAC output is what produced doubled, offset audio.
            infoBuilder.hlsSegmentFormat = .TS_AAC
            infoBuilder.hlsVideoSegmentFormat = .MPEG2_TS
        }
        if let subtitleStyle { infoBuilder.textTrackStyle = subtitleStyle.trackStyle }
        infoBuilder.mediaTracks = subtitleTracks.compactMap {
            GCKMediaTrack(
                identifier: $0.id, contentIdentifier: $0.url.absoluteString, contentType: "text/vtt",
                type: .text, textSubtype: .subtitles, name: $0.name, languageCode: $0.languageCode,
                customData: nil)
        }

        let requestBuilder = GCKMediaLoadRequestDataBuilder()
        requestBuilder.mediaInformation = infoBuilder.build()
        // A live stream with no start time starts at the live edge.
        if !isLive { requestBuilder.startTime = startPositionSeconds }
        requestBuilder.autoplay = true
        if let activeSubtitleTrackID { requestBuilder.activeTrackIDs = [NSNumber(value: activeSubtitleTrackID)] }
        // What Arcfin's receiver needs to report to the server and play on by itself. Google's
        // default receiver ignores it.
        if let receiverDetails {
            requestBuilder.credentials = receiverDetails
            requestBuilder.credentialsType = "arcfin"
        }
        client.loadMedia(with: requestBuilder.build())
        #endif
    }

    /// A song: the receiver shows it as music, with its artist, album and cover.
    public func loadSong(itemID: String, streamURL: URL, title: String, artist: String?, album: String?,
                         artworkURL: URL?, contentType: String, startPositionSeconds: TimeInterval) {
        #if canImport(GoogleCast)
        guard let client = GCKCastContext.sharedInstance().sessionManager.currentSession?.remoteMediaClient else { return }
        lastLoadAt = Date()
        receiverReports = false
        receiverPlaysNext = false
        nowPlayingTitle = title
        nowPlayingItemID = itemID
        nowPlayingSubtitle = artist
        nowPlayingImageURL = artworkURL
        nowPlayingDurationSeconds = nil
        let metadata = GCKMediaMetadata(metadataType: .musicTrack)
        metadata.setString(title, forKey: kGCKMetadataKeyTitle)
        if let artist { metadata.setString(artist, forKey: kGCKMetadataKeyArtist) }
        if let album { metadata.setString(album, forKey: kGCKMetadataKeyAlbumTitle) }
        if let artworkURL { metadata.addImage(GCKImage(url: artworkURL, width: 600, height: 600)) }
        let infoBuilder = GCKMediaInformationBuilder(contentURL: streamURL)
        infoBuilder.contentType = contentType
        infoBuilder.streamType = .buffered
        infoBuilder.metadata = metadata
        infoBuilder.customData = [Self.itemIDKey: itemID]
        let requestBuilder = GCKMediaLoadRequestDataBuilder()
        requestBuilder.mediaInformation = infoBuilder.build()
        requestBuilder.startTime = startPositionSeconds
        requestBuilder.autoplay = true
        client.loadMedia(with: requestBuilder.build())
        #endif
    }

    private nonisolated static let itemIDKey = "arcfinItemId"

    public func setActiveSubtitleTrack(id: Int?) {
        #if canImport(GoogleCast)
        GCKCastContext.sharedInstance().sessionManager.currentSession?.remoteMediaClient?
            .setActiveTrackIDs(id.map { [NSNumber(value: $0)] } ?? [])
        #endif
    }

    public func setVolume(_ volume: Float) {
        let clamped = min(max(volume, 0), 1)
        self.volume = clamped
        #if canImport(GoogleCast)
        GCKCastContext.sharedInstance().sessionManager.currentSession?.remoteMediaClient?
            .setStreamVolume(clamped)
        #endif
    }

    public func play() {
        #if canImport(GoogleCast)
        GCKCastContext.sharedInstance().sessionManager.currentSession?.remoteMediaClient?.play()
        #endif
    }

    public func pause() {
        #if canImport(GoogleCast)
        GCKCastContext.sharedInstance().sessionManager.currentSession?.remoteMediaClient?.pause()
        #endif
    }

    public func togglePlayPause() {
        if isPaused { play() } else { pause() }
    }

    public func seek(toSeconds seconds: TimeInterval) {
        #if canImport(GoogleCast)
        guard let client = GCKCastContext.sharedInstance().sessionManager.currentSession?.remoteMediaClient else { return }
        let options = GCKMediaSeekOptions()
        options.interval = seconds
        client.seek(with: options)
        #endif
    }

    /// Seconds into the currently-cast item — nil when nothing's loaded on the receiver.
    public func currentPositionSeconds() -> TimeInterval? {
        #if canImport(GoogleCast)
        GCKCastContext.sharedInstance().sessionManager.currentSession?.remoteMediaClient?.approximateStreamPosition()
        #else
        nil
        #endif
    }

    public func endSession() {
        #if canImport(GoogleCast)
        GCKCastContext.sharedInstance().sessionManager.endSessionAndStopCasting(true)
        #endif
    }
}

#if canImport(GoogleCast)
extension CastManager: GCKSessionManagerListener {
    // GCK's listener callbacks are documented as always delivered on the main thread, but
    // the protocol itself carries no Swift concurrency annotation — Swift 6 strict
    // concurrency flags a @MainActor class conforming to it as crossing isolation, so each
    // requirement is nonisolated here and hops back in with assumeIsolated (safe given
    // that documented guarantee), same pattern as DownloadManager's background-task handler.
    // GCKSession/GCKMediaStatus aren't Sendable, so all the actual work touching them
    // (reading friendlyName, add/remove listener) happens out here in the nonisolated
    // scope, before assumeIsolated — only plain Sendable values (String?, Bool) cross into
    // the closure that actually writes the @Observable properties.
    public nonisolated func sessionManager(_ sessionManager: GCKSessionManager, willStart session: GCKSession) {
        MainActor.assumeIsolated { isConnecting = true }
    }

    public nonisolated func sessionManager(_ sessionManager: GCKSessionManager, didStart session: GCKSession) {
        let name = session.device.friendlyName
        (session as? GCKCastSession)?.remoteMediaClient?.add(self)
        openChannel(on: session as? GCKCastSession)
        MainActor.assumeIsolated {
            isConnecting = false
            isConnected = true
            deviceName = name
            lastKnownPositionSeconds = nil
        }
    }

    public nonisolated func sessionManager(_ sessionManager: GCKSessionManager, didResumeSession session: GCKSession) {
        let name = session.device.friendlyName
        let client = (session as? GCKCastSession)?.remoteMediaClient
        client?.add(self)
        // After a relaunch nothing here knows what the receiver is playing until it says so.
        client?.requestStatus()
        openChannel(on: session as? GCKCastSession)
        MainActor.assumeIsolated {
            isConnecting = false
            isConnected = true
            deviceName = name
            lastKnownPositionSeconds = nil
        }
    }

    public nonisolated func sessionManager(_ sessionManager: GCKSessionManager, didEnd session: GCKSession, withError error: Error?) {
        (session as? GCKCastSession)?.remoteMediaClient?.remove(self)
        MainActor.assumeIsolated {
            isConnecting = false
            isConnected = false
            isPaused = false
            deviceName = nil
            nowPlayingTitle = nil
            nowPlayingItemID = nil
            nowPlayingSubtitle = nil
            nowPlayingDurationSeconds = nil
            nowPlayingImageURL = nil
            receiverReports = false
            receiverPlaysNext = false
            channel = nil
        }
    }

    public nonisolated func sessionManager(_ sessionManager: GCKSessionManager, didFailToStart session: GCKSession, withError error: Error) {
        MainActor.assumeIsolated {
            isConnecting = false
            isConnected = false
        }
    }
}

extension CastManager: GCKGenericChannelDelegate {
    fileprivate nonisolated func openChannel(on session: GCKCastSession?) {
        guard let session else { return }
        let channel = GCKGenericChannel(namespace: Self.messageNamespace)
        channel.delegate = self
        session.add(channel)
        self.channel = channel
    }

    /// {"type":"status","reports":true,"playsNext":true} from Arcfin's receiver.
    public nonisolated func cast(_ channel: GCKGenericChannel, didReceiveTextMessage message: String,
                                        withNamespace protocolNamespace: String) {
        guard let status = Self.receiverStatus(from: message) else { return }
        MainActor.assumeIsolated {
            receiverReports = status.reports
            receiverPlaysNext = status.playsNext
        }
    }
}

extension CastManager: GCKRemoteMediaClientListener {
    public nonisolated func remoteMediaClient(_ client: GCKRemoteMediaClient, didUpdate mediaStatus: GCKMediaStatus?) {
        let paused = mediaStatus?.playerState == .paused
        let finished = mediaStatus?.playerState == .idle && mediaStatus?.idleReason == .finished
        let position = mediaStatus?.streamPosition
        let receiverVolume = mediaStatus?.volume
        let info = mediaStatus?.mediaInformation
        let title = info?.metadata?.string(forKey: kGCKMetadataKeyTitle)
        let itemID = (info?.customData as? [String: Any])?[Self.itemIDKey] as? String
        let duration = info?.streamDuration
        let subtitle = info?.metadata?.string(forKey: kGCKMetadataKeySubtitle) ?? info?.metadata?.string(forKey: kGCKMetadataKeyArtist)
        let imageURL = (info?.metadata?.images().first as? GCKImage)?.url
        MainActor.assumeIsolated {
            // Arcfin's receiver moved on to the next episode by itself: follow it, unless this
            // is still the item before a load from here, reported a moment late.
            if let itemID, itemID != nowPlayingItemID, Date().timeIntervalSince(lastLoadAt) > 3 {
                nowPlayingItemID = itemID
                nowPlayingTitle = title
                nowPlayingSubtitle = subtitle
                nowPlayingImageURL = imageURL
                nowPlayingDurationSeconds = nil
            }
            if nowPlayingSubtitle == nil, let subtitle { nowPlayingSubtitle = subtitle }
            if nowPlayingImageURL == nil, let imageURL { nowPlayingImageURL = imageURL }
            // Infinity for a live stream, which has no end to show.
            if let duration, duration.isFinite, duration > 0 { nowPlayingDurationSeconds = duration }
            // Fills in what a resumed session doesn't know; a load from here already set both.
            if nowPlayingTitle == nil, let title { nowPlayingTitle = title }
            if nowPlayingItemID == nil, let itemID { nowPlayingItemID = itemID }
            // Idle statuses can repeat; only the transition into "finished" is an event.
            if finished, !lastStatusWasFinished { playbackFinishedCount += 1 }
            lastStatusWasFinished = finished
            isPaused = paused
            if let receiverVolume { volume = receiverVolume }
            if let position { lastKnownPositionSeconds = position }
        }
    }
}
#endif
