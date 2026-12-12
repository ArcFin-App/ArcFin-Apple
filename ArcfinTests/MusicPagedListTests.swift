// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import JellyfinAPI
import Testing
@testable import Arcfin

@MainActor
struct MusicPagedListTests {
    private struct Row: Identifiable, Sendable { let id: Int }

    @Test func aCancelledRequestLeavesTheListToLoadAgain() async {
        let list = MusicPagedList<Row> { _ in throw URLError(.cancelled) }
        await list.loadIfNeeded()
        #expect(!list.hasLoaded)
        #expect(!list.hasFailed)
    }

    @Test func aFailedRequestShowsAsFailed() async {
        let list = MusicPagedList<Row> { _ in throw URLError(.timedOut) }
        await list.loadIfNeeded()
        #expect(list.hasLoaded)
        #expect(list.hasFailed)
    }

    @Test func comingBackAfterACancelLoadsTheList() async {
        var calls = 0
        let list = MusicPagedList<Row> { _ in
            calls += 1
            if calls == 1 { throw URLError(.cancelled) }
            return ([Row(id: 1), Row(id: 2)], 2)
        }
        await list.loadIfNeeded()
        await list.loadIfNeeded()
        #expect(list.items.map(\.id) == [1, 2])
        #expect(list.hasLoaded && !list.hasFailed)
    }
}

@MainActor
struct MusicPlayedAlbumsTests {
    private func song(_ album: String?, plays: Int = 1) -> MusicSong {
        MusicSong(id: UUID().uuidString, name: "", albumId: album, playCount: plays)
    }

    @Test func recentlyPlayedShowsEachAlbumOnceInTheOrderLastPlayed() {
        let songs = [song("a"), song("a"), song("b"), song(nil), song("a"), song("c")]
        #expect(MusicPlayedAlbums.albumIDs(songs, byPlays: false) == ["a", "b", "c"])
    }

    @Test func mostPlayedAddsUpEachAlbumsSongs() {
        let songs = [song("a", plays: 9), song("b", plays: 6), song("b", plays: 5), song("c", plays: 2)]
        #expect(MusicPlayedAlbums.albumIDs(songs, byPlays: true) == ["b", "a", "c"])
    }

    @Test func albumsWithTheSamePlaysKeepTheirOrder() {
        let songs = [song("a", plays: 3), song("b", plays: 3), song("c", plays: 3)]
        #expect(MusicPlayedAlbums.albumIDs(songs, byPlays: true) == ["a", "b", "c"])
    }

    @Test func theRowStopsAtItsLimit() {
        let songs = (0..<30).map { song("\($0)") }
        #expect(MusicPlayedAlbums.albumIDs(songs, byPlays: false).count == 20)
    }
}
