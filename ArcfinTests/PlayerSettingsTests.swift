// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import MediaEngine
import Testing
@testable import Arcfin

/// The player's settings as it reads them, including values that can't be picked any more.
/// Serialized: these set the real UserDefaults keys the player reads, and put them back.
@MainActor
@Suite(.serialized)
struct PlayerSettingsTests {
    private func with(_ key: String, _ value: Any?, _ body: () -> Void) {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: key)
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        body()
        if let saved { defaults.set(saved, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    @Test("Up Next and automatic skips wait 5 seconds unless changed, never under 3 or over 5")
    func countdownLength() {
        with("upNextCountdownSeconds", nil) { #expect(PlayerView.autoActionSeconds == 5) }
        with("upNextCountdownSeconds", 4) { #expect(PlayerView.autoActionSeconds == 4) }
        with("upNextCountdownSeconds", 1) { #expect(PlayerView.autoActionSeconds == 3) }
        with("upNextCountdownSeconds", 30) { #expect(PlayerView.autoActionSeconds == 5) }
    }

    @Test("Subtitle timing reaches a minute each way unless another listed range is saved")
    func subtitleReach() {
        let key = PlayerModel.subtitleReachLaterKey
        with(key, nil) { #expect(PlayerModel.subtitleReach(key) == 60) }
        with(key, 300) { #expect(PlayerModel.subtitleReach(key) == 300) }
        with(key, 45) { #expect(PlayerModel.subtitleReach(key) == 60) }
    }

    @Test("Each skip interval has its numbered icon; anything else gets the plain one")
    func skipIcons() {
        for seconds in skipIntervalOptions {
            #expect(skipIconName(seconds: seconds, forward: true) == "goforward.\(seconds)")
            #expect(skipIconName(seconds: seconds, forward: false) == "gobackward.\(seconds)")
        }
        #expect(skipIconName(seconds: 20, forward: true) == "goforward")
        #expect(skipIconName(seconds: 20, forward: false) == "gobackward")
    }
}

/// What's reported to the server as the position, and when.
@MainActor
struct PlayerPositionTests {
    @Test("Only a trusted position while playing or paused is reported")
    func reportable() {
        #expect(PlayerModel.positionIsReportable(status: .playing, trusted: true))
        #expect(PlayerModel.positionIsReportable(status: .paused, trusted: true))
        for status: PlaybackStatus in [.idle, .loading, .ended, .failed("x")] {
            #expect(!PlayerModel.positionIsReportable(status: status, trusted: true))
        }
        #expect(!PlayerModel.positionIsReportable(status: .playing, trusted: false))
    }

    @Test("Before the engine can be trusted, the last good position, else the saved resume point")
    func fallsBack() {
        #expect(PlayerModel.reportablePosition(engineTicks: 50, status: .playing, trusted: true, lastGood: 40, savedPosition: 30) == 50)
        #expect(PlayerModel.reportablePosition(engineTicks: 0, status: .loading, trusted: false, lastGood: 40, savedPosition: 30) == 40)
        #expect(PlayerModel.reportablePosition(engineTicks: 0, status: .loading, trusted: false, lastGood: nil, savedPosition: 30) == 30)
    }

    @Test("Line-art upscaling is offered for animation and cartoons only")
    func animation() {
        #expect(PlayerModel.isAnimation(["Comedy", "Animation"]))
        #expect(PlayerModel.isAnimation(["Anime"]))
        #expect(PlayerModel.isAnimation(["Cartoons"]))
        #expect(!PlayerModel.isAnimation(["Drama", "Thriller"]))
        #expect(!PlayerModel.isAnimation([]))
    }
}

/// The audio and subtitle language remembered for each show.
@Suite(.serialized)
struct ShowTrackMemoryTests {
    @Test("A show's choice comes back for its next episode, and clearing forgets every show")
    func remembers() {
        ShowTrackMemory.clear()
        defer { ShowTrackMemory.clear() }
        let choice = ShowTrackMemory.Entry(audio: "jpn", subtitle: "eng")
        ShowTrackMemory.save(choice, seriesID: "show")
        ShowTrackMemory.save(.init(subtitlesOff: true), seriesID: "other")
        #expect(ShowTrackMemory.load(seriesID: "show") == choice)
        #expect(ShowTrackMemory.load(seriesID: "other")?.subtitlesOff == true)
        #expect(ShowTrackMemory.load(seriesID: "unknown") == nil)
        #expect(ShowTrackMemory.rememberedShowCount == 2)
        ShowTrackMemory.clear()
        #expect(ShowTrackMemory.load(seriesID: "show") == nil)
    }

    @Test("At most 300 shows are kept, and the one just saved is always among them")
    func capped() {
        ShowTrackMemory.clear()
        defer { ShowTrackMemory.clear() }
        for index in 0..<305 {
            ShowTrackMemory.save(.init(audio: "eng"), seriesID: "show \(index)")
        }
        #expect(ShowTrackMemory.rememberedShowCount == 300)
        #expect(ShowTrackMemory.load(seriesID: "show 304") != nil)
    }
}
