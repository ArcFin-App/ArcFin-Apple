// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import SeerrAPI

/// Picking seasons to request, the same way Seerr's own request window does, within a quota.
@Suite("Seerr season selection")
struct SeerrSeasonSelectionTests {
    private typealias Selection = SeerrSeasonSelection

    private func row(_ season: Int, locked: Bool = false) -> SeerrSeasonRow {
        SeerrSeasonRow(seasonNumber: season, episodeCount: 10, badge: locked ? .available : .notRequested, locked: locked)
    }

    private func quota(limit: Int?, remaining: Int?) -> SeerrSeasonQuota {
        SeerrSeasonQuota(limit: limit, remaining: remaining, days: 7, restricted: false)
    }

    /// Quotas that never limit anything: none, no limit, or a limit of 0.
    private var unlimited: [SeerrSeasonQuota?] {
        [nil, quota(limit: nil, remaining: nil), quota(limit: 0, remaining: 0)]
    }

    @Test("Seasons already requested or in the library can't be picked")
    func unrequested() {
        #expect(Selection.unrequested([row(1, locked: true), row(2), row(3, locked: true), row(4)]) == [2, 4])
        #expect(Selection.unrequested([row(1, locked: true)]).isEmpty)
    }

    @Test("Without a limit, there's always room")
    func noLimit() {
        for quota in unlimited {
            #expect(Selection.roomForOneMore(selected: Set(1...50), quota: quota))
            #expect(Selection.withinQuota(selected: Set(1...50), quota: quota))
            #expect(Selection.roomForAll(unrequested: Array(1...50), quota: quota))
        }
    }

    @Test("With a limit, the seasons picked count against what's left", arguments: [
        (0, 2, true), (1, 2, true), (2, 2, false), (3, 2, false), (0, 0, false),
    ])
    func roomForOneMore(picked: Int, remaining: Int, hasRoom: Bool) {
        let selected = Set((0..<picked).map { $0 + 1 })
        #expect(Selection.roomForOneMore(selected: selected, quota: quota(limit: 5, remaining: remaining)) == hasRoom)
    }

    @Test("Picks stop fitting once the quota drops under them", arguments: [
        (2, 2, true), (2, 3, true), (3, 2, false), (0, 0, true),
    ])
    func withinQuota(picked: Int, remaining: Int, fits: Bool) {
        let selected = Set((0..<picked).map { $0 + 1 })
        #expect(Selection.withinQuota(selected: selected, quota: quota(limit: 5, remaining: remaining)) == fits)
    }

    @Test("A missing remaining count means nothing is left")
    func missingRemaining() {
        let quota = quota(limit: 5, remaining: nil)
        #expect(!Selection.roomForOneMore(selected: [], quota: quota))
        #expect(!Selection.withinQuota(selected: [1], quota: quota))
        #expect(!Selection.roomForAll(unrequested: [1], quota: quota))
    }

    @Test("Picking a season turns it on, picking it again turns it off")
    func toggle() {
        let on = Selection.toggle([], season: 2, unrequested: [1, 2, 3], quota: nil)
        #expect(on == [2])
        #expect(Selection.toggle(on, season: 2, unrequested: [1, 2, 3], quota: nil).isEmpty)
    }

    @Test("A season that can't be requested doesn't change the picks")
    func toggleLocked() {
        #expect(Selection.toggle([1], season: 4, unrequested: [1, 2, 3], quota: nil) == [1])
    }

    @Test("At the quota, another season can't be added, but one can still be removed")
    func toggleAtQuota() {
        let full = quota(limit: 5, remaining: 2)
        #expect(Selection.toggle([1, 2], season: 3, unrequested: [1, 2, 3], quota: full) == [1, 2])
        #expect(Selection.toggle([1, 2], season: 2, unrequested: [1, 2, 3], quota: full) == [1])
    }

    @Test("Select all picks every season left, then clears once they're all picked")
    func toggleAll() {
        let all = Selection.toggleAll([2], unrequested: [1, 2, 3], quota: nil)
        #expect(all == [1, 2, 3])
        #expect(!Selection.selectsAll(all, unrequested: [1, 2, 3]))
        #expect(Selection.toggleAll(all, unrequested: [1, 2, 3], quota: nil).isEmpty)
    }

    @Test("Select all does nothing when the quota can't cover every season left")
    func toggleAllOverQuota() {
        let short = quota(limit: 5, remaining: 2)
        #expect(!Selection.roomForAll(unrequested: [1, 2, 3], quota: short))
        #expect(Selection.toggleAll([1], unrequested: [1, 2, 3], quota: short) == [1])
        #expect(Selection.roomForAll(unrequested: [1, 2], quota: short))
    }

    @Test("With nothing left to request, select all only clears")
    func nothingLeft() {
        #expect(!Selection.selectsAll([], unrequested: []))
        #expect(Selection.toggleAll([], unrequested: [], quota: nil).isEmpty)
    }

    @Test("Specials are season 0")
    func labels() {
        #expect(row(0).label == "Specials")
        #expect(row(3).label == "Season 3")
    }
}

/// Seerr's permission bits: admin can do anything, otherwise Request or the one for that type.
@Suite("Seerr permissions")
struct SeerrPermissionTests {
    @Test("Admin allows everything, even with no other bit")
    func admin() {
        let admin = SeerrPermission.admin.rawValue
        #expect(SeerrPermission.hasAny(of: [.manageIssues], in: admin))
        #expect(SeerrPermission.canRequest(.movie, in: admin))
        #expect(SeerrPermission.canRequest(.tv, in: admin))
    }

    @Test("Request, or the request bit for that media type, allows a request", arguments: [
        (SeerrPermission.request, RequestMediaType.movie, true),
        (.request, .tv, true),
        (.requestMovie, .movie, true),
        (.requestMovie, .tv, false),
        (.requestTV, .tv, true),
        (.requestTV, .movie, false),
        (.autoApprove, .movie, false),
        (.manageRequests, .tv, false),
        ([], .movie, false),
    ] as [(SeerrPermission, RequestMediaType, Bool)])
    func canRequest(permission: SeerrPermission, type: RequestMediaType, allowed: Bool) {
        #expect(SeerrPermission.canRequest(type, in: permission.rawValue) == allowed)
    }

    @Test("Any one of the asked-for bits is enough")
    func hasAny() {
        let value = SeerrPermission([.viewIssues, .request]).rawValue
        #expect(SeerrPermission.hasAny(of: [.manageIssues, .viewIssues], in: value))
        #expect(!SeerrPermission.hasAny(of: [.manageIssues, .createIssues], in: value))
        #expect(!SeerrPermission.hasAny(of: [], in: value))
    }
}

/// Seerr's dates come with or without fractional seconds.
@Suite("Seerr dates")
struct SeerrDateTests {
    @Test("Both ISO 8601 shapes parse to the same moment")
    func bothShapes() throws {
        let fractional = try #require(SeerrDates.parse("2026-11-25T07:52:16.000Z"))
        let plain = try #require(SeerrDates.parse("2026-11-25T07:52:16Z"))
        #expect(fractional == plain)
        #expect(plain.timeIntervalSince1970 == 1_795_593_136)
    }

    @Test("Anything else is no date")
    func invalid() {
        #expect(SeerrDates.parse(nil) == nil)
        #expect(SeerrDates.parse("") == nil)
        #expect(SeerrDates.parse("25/11/2026") == nil)
    }
}
