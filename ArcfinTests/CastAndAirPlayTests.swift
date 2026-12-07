// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import CastKit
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
}
