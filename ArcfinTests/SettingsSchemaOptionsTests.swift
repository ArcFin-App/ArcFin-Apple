// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
import MediaEngine
import SeerrAPI
import JellyfinAPI
import SyncEngine
@testable import Arcfin

/// The schema's options are the values the app's pickers really store.
@MainActor
struct SettingsSchemaOptionsTests {
    private func values(_ key: String) -> [String] {
        SettingsSchema.bundled.setting(key)?.options?.map(\.value) ?? []
    }

    /// The values each picker stores, from the type or list it's built from.
    private var pickerValues: [String: [String]] {
        var pickers: [String: [String]] = [
            "videoQuality": VideoQuality.allCases.map(\.rawValue),
            "mobileVideoQuality": [""] + VideoQuality.allCases.map(\.rawValue),
            "downloadQuality": DownloadQuality.allCases.map(\.rawValue),
            "resumeBehavior": ResumeBehavior.allCases.map(\.rawValue),
            "markWatchedAt": WatchedThreshold.allCases.map(\.rawValue),
            "homeEpisodeArtwork": HomeEpisodeArtwork.allCases.map(\.rawValue),
            "subtitleTextSize": SubtitleTextSize.allCases.map(\.rawValue),
            "subtitleTextColor": SubtitleTextColorOption.allCases.map(\.rawValue),
            "subtitleBackgroundStyle": SubtitleBackgroundStyle.allCases.map(\.rawValue),
            "musicStreamQuality": MusicQuality.allCases.map(\.rawValue),
            "musicMobileStreamQuality": [""] + MusicQuality.allCases.map(\.rawValue),
            "musicDownloadQuality": MusicQuality.allCases.map(\.rawValue),
            "musicEqualizer": MusicEqualizer.allCases.map(\.rawValue),
            "musicVisualizerStyle": MusicVisualizerStyle.allCases.map(\.rawValue),
            "musicVisualizerPlacement": MusicVisualizerPlacement.allCases.map(\.rawValue),
            "musicVisualizerColor": MusicVisualizerColor.allCases.map(\.rawValue),
            "playbackEngine": PlaybackEngineKind.allCases.map(\.rawValue),
            "seerrAuthMethod": SeerrAuthMethod.allCases.map(\.rawValue),
            "settingsSyncMode": SettingsSyncMode.allCases.map(\.rawValue),
            "libraryGridDensity": LibraryGridDensity.allCases.map(\.rawValue),
            "collectionSort": CollectionSort.allCases.map(\.rawValue),
            "statsPeriod": StatsPeriod.allCases.map(\.rawValue),
            "music.songSort": MusicSort.allCases.map(\.rawValue),
            "music.albumSort": MusicSort.allCases.map(\.rawValue),
            "launchTab": BottomNavItem.allCases.map(\.rawValue),
            "skipForwardSeconds": skipIntervalOptions.map(String.init),
            "skipBackwardSeconds": skipIntervalOptions.map(String.init),
            "musicCrossfadeSeconds": MusicSettings.crossfadeOptions.map(String.init),
            "musicKeepRecentCount": MusicSettings.keepRecentOptions.map(String.init),
            "musicStorageLimitGB": MusicSettings.storageLimitOptions.map(String.init),
            "subtitleReachLater": PlayerModel.subtitleReachOptions.map(String.init),
            "subtitleReachEarlier": PlayerModel.subtitleReachOptions.map(String.init),
            "holdSpeedRate": PlayerModel.holdSpeedOptions.map { String(Double($0)) },
        ]
        #if os(iOS)
        pickers["playerOpeningOrientation"] = PlayerOpeningOrientation.allCases.map(\.rawValue)
        pickers["arcsClipSeconds"] = ArcsSettings.clipSecondsOptions.map(String.init)
        pickers["arcsWhenClipEnds"] = ArcsClipEnd.allCases.map(\.rawValue)
        pickers["arcsFraming"] = ArcsFraming.allCases.map(\.rawValue)
        pickers["arcsDataSaver"] = ArcsDataSaver.allCases.map(\.rawValue)
        #endif
        return pickers
    }

    /// Pickers whose choices are written out in their settings view rather than kept in a type
    /// the test can read. Their options are checked by hand against that view.
    private let pickersWithChoicesInTheirView: Set<String> = [
        "upNextCountdownSeconds",
        "preferredAudioLanguage",
        "preferredSubtitleLanguage",
        "concurrentDownloads",
        "downloadSubtitles",
        "removeDownloadsAfterDays",
        "smartDownloadsStorageBudgetGB",
        "defaultPlaybackSpeed",
        "libraryScreensaverMinutes",
    ]

    /// Settings only on a platform this test isn't running on, whose types aren't built here.
    private var pickersOnOtherPlatforms: Set<String> {
        #if os(iOS)
        []
        #else
        ["playerOpeningOrientation", "arcsClipSeconds", "arcsWhenClipEnds", "arcsFraming", "arcsDataSaver"]
        #endif
    }

    @Test func everyPickerMatchesWhatItStores() {
        for (key, stored) in pickerValues {
            #expect(values(key) == stored, "\(key)")
        }
    }

    /// A new setting with options fails here until it's checked above.
    @Test func everySettingWithOptionsIsChecked() {
        let checked = Set(pickerValues.keys).union(pickersWithChoicesInTheirView).union(pickersOnOtherPlatforms)
        let unchecked = SettingsSchema.bundled.settings
            .filter { $0.options != nil && !checked.contains($0.key) }
            .map(\.key)
        #expect(unchecked.isEmpty, "Add these to pickerValues: \(unchecked.sorted())")
    }

    @Test func everyDefaultIsOneOfItsOptions() {
        for setting in SettingsSchema.bundled.settings {
            guard let options = setting.options, let value = setting.default else { continue }
            #expect(options.map(\.value).contains(value), "\(setting.key) defaults to \(value)")
        }
    }

    /// Devices & Sync and Arcfin for Everyone show the schema's titles and options through the
    /// String Catalog, so each has a translation in every language the app has.
    @Test(arguments: ["de", "es", "fr", "it", "ja", "ko", "nl", "pt-BR", "ru", "zh-Hans"])
    func schemaTextIsTranslated(language: String) throws {
        let schema = SettingsSchema.bundled
        let texts = Set(schema.groups.map(\.title) + schema.settings.flatMap { [$0.title] + ($0.options ?? []).map(\.title) })
        let app = Bundle(for: AuthManager.self)
        let strings = try #require(app.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)))
        let untranslated = texts.filter { strings.localizedString(forKey: $0, value: "\u{0}", table: nil) == "\u{0}" }
        #expect(untranslated.isEmpty, "\(untranslated.sorted())")
    }
}
