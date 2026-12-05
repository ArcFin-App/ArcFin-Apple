// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import JellyfinAPI
import Testing
@testable import Arcfin

/// When Up Next and the suggestions appear, and what's skipped automatically.
@MainActor
struct PlayerDecisionTests {
    private typealias Settings = PlayerModel.AutoSkipSettings

    // MARK: Up Next

    @Test("Up Next shows from the credits when the server knows them")
    func upNextFromCredits() {
        #expect(!PlayerModel.isInUpNextWindow(seconds: 1_199, durationSeconds: 1_500, creditsStart: 1_200))
        #expect(PlayerModel.isInUpNextWindow(seconds: 1_200, durationSeconds: 1_500, creditsStart: 1_200))
        #expect(PlayerModel.isInUpNextWindow(seconds: 1_400, durationSeconds: 1_500, creditsStart: 1_200))
    }

    @Test("Without credits, Up Next shows for the last 30 seconds")
    func upNextLastThirtySeconds() {
        #expect(!PlayerModel.isInUpNextWindow(seconds: 1_469, durationSeconds: 1_500, creditsStart: nil))
        #expect(PlayerModel.isInUpNextWindow(seconds: 1_470, durationSeconds: 1_500, creditsStart: nil))
    }

    @Test("At the very end, Up Next is gone: the next title is starting")
    func upNextNotAtTheEnd() {
        #expect(!PlayerModel.isInUpNextWindow(seconds: 1_500, durationSeconds: 1_500, creditsStart: 1_200))
        #expect(!PlayerModel.isInUpNextWindow(seconds: 1_500, durationSeconds: 1_500, creditsStart: nil))
    }

    @Test("Up Next counts down with Auto-play on, or when the credits would be skipped into it", arguments: [
        (true, false, false, true),
        (false, false, true, false),
        (false, true, true, true),
        (false, true, false, false),
    ])
    func countdown(autoPlayNext: Bool, skipCredits: Bool, hasCredits: Bool, counts: Bool) {
        #expect(PlayerModel.upNextCountsDown(autoPlayNext: autoPlayNext, skipCredits: skipCredits, hasCredits: hasCredits) == counts)
    }

    // MARK: More Like This

    @Test("Suggestions show from the credits, or the last four minutes, until the end")
    func moreLikeThis() {
        #expect(PlayerModel.isInMoreLikeThisWindow(seconds: 5_000, durationSeconds: 6_000, creditsStart: 5_000))
        #expect(!PlayerModel.isInMoreLikeThisWindow(seconds: 4_999, durationSeconds: 6_000, creditsStart: 5_000))
        #expect(PlayerModel.isInMoreLikeThisWindow(seconds: 5_760, durationSeconds: 6_000, creditsStart: nil))
        #expect(!PlayerModel.isInMoreLikeThisWindow(seconds: 5_759, durationSeconds: 6_000, creditsStart: nil))
        #expect(!PlayerModel.isInMoreLikeThisWindow(seconds: 6_000, durationSeconds: 6_000, creditsStart: nil))
        #expect(PlayerModel.isInMoreLikeThisWindow(seconds: 0, durationSeconds: 120, creditsStart: nil))
    }

    // MARK: Automatic skips

    private let episode = SkipSegments(intro: 60...120, recap: 0...30, credits: 1_300...1_400,
                                       commercials: [300...360, 900...960])

    private func skip(_ seconds: Double, _ enabled: Settings, skipped: Set<String> = [], upNext: Bool = false) -> (mark: String, kind: String?)? {
        PlayerModel.autoSkip(at: seconds, segments: episode, enabled: enabled, skipped: skipped, upNextShowing: upNext)
    }

    @Test("Nothing is skipped unless its setting is on")
    func offByDefault() {
        for seconds in [10.0, 90, 330, 1_350] {
            #expect(skip(seconds, Settings()) == nil)
        }
    }

    @Test("Each segment is skipped once, as playback enters it")
    func eachOnce() {
        let all = Settings(commercials: true, recap: true, intro: true, credits: true)
        #expect(skip(10, all)?.kind == "recap")
        #expect(skip(90, all)?.kind == "intro")
        #expect(skip(1_350, all)?.kind == "credits")
        #expect(skip(90, all, skipped: ["intro"]) == nil)
        #expect(skip(200, all) == nil)
    }

    @Test("Each ad break is skipped once, by itself")
    func adBreaks() {
        let ads = Settings(commercials: true)
        #expect(skip(330, ads)?.mark == "commercial@300.0")
        #expect(skip(330, ads)?.kind == "commercial")
        #expect(skip(330, ads, skipped: ["commercial@300.0"]) == nil)
        #expect(skip(930, ads, skipped: ["commercial@300.0"])?.mark == "commercial@900.0")
    }

    @Test("In the credits with Up Next showing, its countdown moves on instead of a skip")
    func creditsWithUpNext() {
        let credits = Settings(credits: true)
        let decision = skip(1_350, credits, upNext: true)
        #expect(decision?.mark == "credits")
        #expect(decision?.kind == nil)
    }
}
