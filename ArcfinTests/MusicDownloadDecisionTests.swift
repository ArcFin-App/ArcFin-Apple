// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import JellyfinAPI
import Testing
@testable import Arcfin

/// Which songs join the download queue, and which go when music is over its storage limit.
@MainActor
struct MusicDownloadDecisionTests {
    private func song(_ id: String, plays: Int = 0) -> MusicSong {
        MusicSong(id: id, name: id, playCount: plays)
    }

    private func saved(_ id: String, plays: Int = 0, bytes: Int64 = 10, daysAgo: Double = 0, favorite: Bool = false)
        -> (saved: MusicDownloads.Saved, song: MusicSong, isFavorite: Bool) {
        let song = song(id, plays: plays)
        let entry = MusicDownloads.Saved(song: song, file: "\(id).flac", userID: "user", bytes: bytes,
                                         savedAt: Date(timeIntervalSince1970: 1_000_000 - daysAgo * 86_400))
        return (entry, song, favorite)
    }

    // MARK: Queue

    @Test("Songs already saved or queued aren't queued again, and each joins once, in order")
    func queueDedup() {
        let asked = [song("a"), song("b"), song("c"), song("b"), song("d")]
        let added = MusicDownloads.songsToQueue(asked, queued: ["c"], isDownloaded: { $0 == "a" })
        #expect(added.map(\.id) == ["b", "d"])
    }

    @Test("Nothing new, nothing queued")
    func queueNothing() {
        #expect(MusicDownloads.songsToQueue([song("a")], queued: ["a"], isDownloaded: { _ in false }).isEmpty)
        #expect(MusicDownloads.songsToQueue([], queued: [], isDownloaded: { _ in false }).isEmpty)
    }

    // MARK: Storage limit

    @Test("Under the limit, nothing goes")
    func underLimit() {
        #expect(MusicDownloads.songsToRemove([saved("a")], protected: [], total: 10, limit: 10).isEmpty)
    }

    @Test("The least played go first, the longest saved among equals, until it's under")
    func leastPlayedFirst() {
        let songs = [saved("loved", plays: 40), saved("new", plays: 1, daysAgo: 1), saved("old", plays: 1, daysAgo: 30),
                     saved("never", plays: 0)]
        let removed = MusicDownloads.songsToRemove(songs, protected: [], total: 40, limit: 25)
        #expect(removed.map(\.id) == ["never", "old"])
    }

    @Test("Favourites and protected songs stay, even if that leaves it over")
    func keepsFavoritesAndProtected() {
        let songs = [saved("favourite", favorite: true), saved("recent"), saved("other", plays: 5)]
        let removed = MusicDownloads.songsToRemove(songs, protected: ["recent"], total: 30, limit: 0)
        #expect(removed.map(\.id) == ["other"])
    }

    @Test("Bigger songs free more: it stops as soon as it's under")
    func stopsOnceUnder() {
        let songs = [saved("big", bytes: 500), saved("small", plays: 1, bytes: 5)]
        #expect(MusicDownloads.songsToRemove(songs, protected: [], total: 505, limit: 100).map(\.id) == ["big"])
    }
}
