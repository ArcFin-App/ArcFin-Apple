// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import CastKit
import JellyfinAPI
import Persistence
import Testing
@testable import Arcfin

/// Which downloads can be cast, when a subtitle goes into the stream for AirPlay, and which
/// Cast receiver the app asks for.
@MainActor
struct CastAndAirPlayTests {
    private func download(server: String, user: String) -> DownloadedItem {
        DownloadedItem(itemId: "film", name: "Film", typeRaw: "Movie", seriesId: nil, seriesName: nil,
                       seasonNumber: nil, episodeNumber: nil, serverId: server, serverBaseURL: "https://example.com",
                       userId: user, videoFileName: "film.mkv", fileSizeBytes: 0, playbackPositionTicks: 0, played: false)
    }

    @Test("A download casts the server's copy only for the profile it was downloaded with", arguments: [
        ("profile", "user", true),
        ("another profile", "user", false),
        ("profile", "someone else", false),
        ("another profile", "someone else", false),
    ])
    func downloadCasting(credentialID: String, userID: String, casts: Bool) {
        let item = download(server: "profile", user: "user")
        #expect(DownloadPlaybackSource.serverCanCast(item, credentialID: credentialID, userID: userID) == casts)
    }

    @Test("A subtitle goes into the stream only on AirPlay, only when one is on, and never for a file on this device", arguments: [
        (true, 3, false, true),
        (true, nil, false, false),
        (false, 3, false, false),
        (true, 3, true, false),
        (false, nil, true, false),
    ] as [(Bool, Int?, Bool, Bool)])
    func burnsSubtitles(onAirPlay: Bool, subtitle: Int?, isLocal: Bool, burns: Bool) {
        #expect(PlayerModel.burnsSubtitlesIn(onAirPlay: onAirPlay, subtitleIndex: subtitle, isLocal: isLocal) == burns)
    }

    @Test("Arcfin's receiver is used only for an app ID of eight hexadecimal digits", arguments: [
        ("1A2B3C4D", "1A2B3C4D"),
        (" 1a2b3c4d ", "1A2B3C4D"),
        ("", nil),
        ("1A2B3C4", nil),
        ("1A2B3C4D5", nil),
        ("GGGGGGGG", nil),
    ] as [(String, String?)])
    func receiverID(value: String, expected: String?) {
        #expect(CastManager.receiverApplicationID(infoValue: value) == expected)
    }

    @Test("A missing or non-text receiver ID falls back to Google's receiver")
    func receiverIDFallback() {
        #expect(CastManager.receiverApplicationID(infoValue: nil) == nil)
        #expect(CastManager.receiverApplicationID(infoValue: 12_345_678) == nil)
    }

    @Test("The app's Info.plist names a valid receiver ID or none, and lets iOS find TVs running it")
    func infoPlistReceiverID() throws {
        let info = Bundle(for: AuthManager.self)
        let value = try #require(info.object(forInfoDictionaryKey: CastManager.receiverInfoKey) as? String)
        guard !value.isEmpty else { return }
        let id = try #require(CastManager.receiverApplicationID(infoValue: value))
        let services = info.object(forInfoDictionaryKey: "NSBonjourServices") as? [String] ?? []
        #expect(services.contains("_\(id)._googlecast._tcp"))
    }

    @Test("Every subtitle setting reaches the TV: size as a scale, colour opaque, and the background or outline", arguments:
          SubtitleTextSize.allCases, SubtitleBackgroundStyle.allCases)
    func castSubtitleStyle(size: SubtitleTextSize, background: SubtitleBackgroundStyle) {
        for color in SubtitleTextColorOption.allCases {
            let style = CastManager.SubtitleStyle.from(size: size, color: color, background: background)
            #expect(style.fontScale > 0)
            #expect(style.foreground.count == 9 && style.foreground.hasSuffix("FF"), "\(color)")
            #expect(style.edge == (background == .outline ? .outline : .none))
            #expect(style.background.hasSuffix("00") == (background != .box))
        }
    }

    @Test("Medium is the TV's own size, and the sizes grow in order")
    func castSubtitleScale() {
        let scales = SubtitleTextSize.allCases.map { CastManager.SubtitleStyle.from(size: $0, color: .white, background: .outline).fontScale }
        #expect(CastManager.SubtitleStyle.from(size: .medium, color: .white, background: .outline).fontScale == 1)
        #expect(scales == scales.sorted())
    }

    @Test("Each subtitle colour is its own on the TV")
    func castSubtitleColors() {
        let colors = SubtitleTextColorOption.allCases.map { CastManager.SubtitleStyle.from(size: .medium, color: $0, background: .none).foreground }
        #expect(Set(colors).count == colors.count)
    }

    private func receiverDetails(server: String = "https://jf.example.com/", subtitle: Int? = 4) throws -> [String: Any] {
        let info = JellyfinPlaybackInfo(
            mediaSourceId: "source", playURL: try #require(URL(string: "https://jf.example.com/v")), playMethod: .transcode,
            container: "mkv", runTimeTicks: nil, audioStreams: [],
            subtitleStreams: [JellyfinMediaStream(index: 4, type: "Subtitle", language: "fre")],
            defaultAudioStreamIndex: nil, defaultSubtitleStreamIndex: nil, trickplay: nil, videoStream: nil, bitrate: nil,
            versions: [], playSessionId: "session")
        let item = MediaItem(id: "ep", name: "Pilot", type: .episode, seriesId: "show")
        let serverURL = try #require(URL(string: server))
        let json = try #require(PlayerModel.receiverDetailsJSON(
            server: serverURL, token: "token", userID: "user", deviceProfile: ["MaxStreamingBitrate": 1],
            maxBitrate: nil, item: item, info: info, audioIndex: 2, subtitleIndex: subtitle,
            reports: true, playsNext: true, skip: .init(commercials: false, recap: false, intro: true, credits: false)))
        return try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    @Test("The receiver gets version 1 details: the server without a trailing slash, the stream and what to skip")
    func receiverDetailsShape() throws {
        let details = try receiverDetails()
        #expect(details["v"] as? Int == 1)
        #expect(details["server"] as? String == "https://jf.example.com")
        #expect(details["token"] as? String == "token")
        #expect(details["playsNext"] as? Bool == true)
        let item = try #require(details["item"] as? [String: Any])
        #expect(item["id"] as? String == "ep")
        #expect(item["seriesId"] as? String == "show")
        #expect(item["mediaSourceId"] as? String == "source")
        #expect(item["playSessionId"] as? String == "session")
        #expect(item["playMethod"] as? String == "Transcode")
        #expect(item["subtitleLanguage"] as? String == "fre")
        #expect((details["skip"] as? [String: Bool])?["intro"] == true)
        #expect(details["maxBitrate"] == nil)
    }

    @Test("The receiver gets every piece of text it shows, from this app's catalog")
    func receiverText() throws {
        let details = try receiverDetails()
        let text = try #require(details["text"] as? [String: String])
        for key in ["skipIntro", "skipCredits", "skipRecap", "skipPreview", "skipAd", "upNext", "paused", "skipOnPhone"] {
            #expect(!(text[key] ?? "").isEmpty, "\(key)")
        }
    }

    @Test("With no subtitle on, the receiver gets no subtitle language")
    func receiverNoSubtitle() throws {
        let details = try receiverDetails(subtitle: nil)
        let item = try #require(details["item"] as? [String: Any])
        #expect(item["subtitleLanguage"] == nil)
        #expect(item["subtitleStreamIndex"] == nil)
    }

    @Test("Only the receiver's status message is read", arguments: [
        (#"{"type":"status","reports":true,"playsNext":true}"#, true, true),
        (#"{"type":"status","reports":false}"#, false, false),
        (#"{"type":"status"}"#, false, false),
    ])
    func receiverStatus(message: String, reports: Bool, playsNext: Bool) throws {
        let status = try #require(CastManager.receiverStatus(from: message))
        #expect(status.reports == reports)
        #expect(status.playsNext == playsNext)
    }

    @Test("Anything else on the channel is ignored", arguments: ["", "nope", #"{"type":"other","reports":true}"#, "[1,2]"])
    func receiverOtherMessages(message: String) {
        #expect(CastManager.receiverStatus(from: message) == nil)
    }
}
