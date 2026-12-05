// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Persistence
import Testing
@testable import Arcfin

/// Reading WebVTT subtitles and finding the cues showing, grouping downloads, and the tab bar's order.
@MainActor
struct SubtitleCueTests {
    static let vtt = """
    WEBVTT\r
    \r
    NOTE written by hand\r
    \r
    1\r
    00:00:01.000 --> 00:00:04.000\r
    <i>First</i> line\r
    \r
    00:02.500 --> 00:05,000 align:start position:10%\r
    Second\r
    speaker\r
    \r
    01:00:00.000 --> 01:00:02.000\r
    An hour in\r
    \r
    00:00:10.000 --> 00:00:12.000\r
    <b></b>\r
    \r
    00:00:20.000 --> nonsense\r
    Broken timing
    """

    private func cue(_ start: TimeInterval, _ end: TimeInterval, _ text: String) -> SubtitleCue {
        SubtitleCue(start: start, end: end, text: text)
    }

    @Test("Player subtitles: both time shapes, commas, tags out, and empty or broken cues dropped")
    func playerParses() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).vtt")
        try Self.vtt.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let cues = await SubtitleLoader.loadCues(fileURL: file)
        #expect(cues.map(\.start) == [1, 2.5, 3_600])
        #expect(cues.map(\.end) == [4, 5, 3_602])
        #expect(cues.map(\.text) == ["First line", "Second\nspeaker", "An hour in"])
    }

    @Test("Arcs reads the same file the same way")
    func arcsParses() async throws {
        #if os(iOS)
        let cues = ArcSubtitles.parse(Self.vtt)
        #expect(cues == [
            ArcSubtitleCue(start: 1, end: 4, text: "First line"),
            ArcSubtitleCue(start: 2.5, end: 5, text: "Second\nspeaker"),
            ArcSubtitleCue(start: 3_600, end: 3_602, text: "An hour in"),
        ])
        #endif
    }

    @Test("A cue shows from its start until just before its end")
    func boundaries() {
        let cues = [cue(1, 2, "a"), cue(3, 4, "b")]
        #expect(SubtitleLoader.cue(at: 0.9, in: cues) == nil)
        #expect(SubtitleLoader.cue(at: 1, in: cues) == "a")
        #expect(SubtitleLoader.cue(at: 1.99, in: cues) == "a")
        #expect(SubtitleLoader.cue(at: 2, in: cues) == nil)
        #expect(SubtitleLoader.cue(at: 3.5, in: cues) == "b")
        #expect(SubtitleLoader.cue(at: 10, in: cues) == nil)
        #expect(SubtitleLoader.cue(at: 1, in: []) == nil)
    }

    @Test("Overlapping cues all show, earliest first, even when a long one started well before")
    func overlaps() {
        var cues = [cue(0, 100, "sign")]
        cues += (1...20).map { cue(Double($0) * 4, Double($0) * 4 + 2, "line \($0)") }
        #expect(SubtitleLoader.cue(at: 41, in: cues) == "sign\nline 10")
        #expect(SubtitleLoader.cue(at: 43, in: cues) == "sign")
    }

    @Test("A long run of cues gives the same answer as checking every one")
    func matchesLinearSearch() {
        let cues = (0..<500).map { cue(Double($0) * 1.5, Double($0) * 1.5 + 2, "\($0)") }
        for tenth in stride(from: 0.0, to: 760, by: 0.7) {
            let expected = cues.filter { $0.start <= tenth && tenth < $0.end }.map(\.text)
            #expect(SubtitleLoader.cue(at: tenth, in: cues) == (expected.isEmpty ? nil : expected.joined(separator: "\n")))
        }
    }
}

@MainActor
struct DownloadsListTests {
    private func item(_ id: String, series: String? = nil, season: Int? = nil, episode: Int? = nil,
                      size: Int64 = 0, position: Int64 = 0, played: Bool = false) -> DownloadedItem {
        DownloadedItem(itemId: id, name: id, typeRaw: series == nil ? "Movie" : "Episode",
                       seriesId: series, seriesName: series.map { "Show \($0)" }, seasonNumber: season, episodeNumber: episode,
                       serverId: "s", serverBaseURL: "https://example.com", userId: "u", videoFileName: "\(id).mkv",
                       fileSizeBytes: size, playbackPositionTicks: position, played: played)
    }

    @Test("Films sort by name; shows group their episodes in order, shows by name")
    func grouping() {
        let items = [item("Zed"), item("b2", series: "B", season: 1, episode: 2), item("Alpha"),
                     item("a1", series: "A", season: 2, episode: 1), item("b1", series: "B", season: 1, episode: 1)]
        #expect(DownloadsModel.movies(in: items).map(\.itemId) == ["Alpha", "Zed"])
        let groups = DownloadsModel.seriesGroups(in: items)
        #expect(groups.map(\.seriesName) == ["Show A", "Show B"])
        #expect(groups.last?.episodes.map(\.itemId) == ["b1", "b2"])
    }

    @Test("In progress means started and not finished")
    func inProgress() {
        let items = [item("started", position: 10), item("done", position: 10, played: true), item("new")]
        #expect(DownloadsModel.inProgress(in: items).map(\.itemId) == ["started"])
    }

    @Test("Up next is each show's first unwatched episode, specials last")
    func upNext() {
        let items = [item("a-special", series: "A", season: 0, episode: 1), item("a-s1e1", series: "A", season: 1, episode: 1, played: true),
                     item("a-s1e2", series: "A", season: 1, episode: 2), item("a-s2e1", series: "A", season: 2, episode: 1),
                     item("b-special", series: "B", season: 0, episode: 1)]
        #expect(DownloadsModel.upNext(in: items).map(\.itemId) == ["a-s1e2", "b-special"])
    }

    @Test("A show with an episode part-way through is in progress instead, and one fully watched has none")
    func upNextSkips() {
        let items = [item("a1", series: "A", season: 1, episode: 1, position: 50), item("a2", series: "A", season: 1, episode: 2),
                     item("b1", series: "B", season: 1, episode: 1, played: true)]
        #expect(DownloadsModel.upNext(in: items).isEmpty)
    }

    @Test("Manage Storage puts the biggest first, and specials and unnumbered episodes after the seasons")
    func storage() {
        let items = [item("small", size: 10), item("big", size: 500),
                     item("a-sp", series: "A", season: 0, episode: 1, size: 5), item("a-none", series: "A", size: 5),
                     item("a-2", series: "A", season: 2, episode: 1, size: 5), item("a-1b", series: "A", season: 1, episode: 2, size: 5),
                     item("a-1a", series: "A", season: 1, episode: 1, size: 5), item("b-1", series: "B", season: 1, episode: 1, size: 100)]
        #expect(StorageManagement.movies(in: items).map(\.itemId) == ["big", "small"])
        let shows = StorageManagement.shows(in: items)
        #expect(shows.map(\.id) == ["B", "A"])
        #expect(shows.last?.sizeBytes == 25)
        #expect(shows.last?.seasons.first?.episodes.map(\.itemId) == ["a-1a", "a-1b"])
        #expect(Array(shows.last?.seasons.map(\.number).prefix(2) ?? []) == [1, 2])
        #expect(Set(shows.last?.seasons.suffix(2).map(\.number) ?? []) == [0, nil])
        #expect(StorageManagement.size(of: items) == 635)
    }
}

@MainActor
struct BottomNavTests {
    @Test("A saved order keeps its tabs first, adds new tabs at the end and drops unknown ones")
    func order() {
        let order = BottomNavPrefs.order(from: "watchlist,gone,home")
        #expect(Array(order.prefix(2)) == [.watchlist, .home])
        #expect(Set(order) == Set(BottomNavItem.available))
        #expect(order.count == BottomNavItem.available.count)
        #expect(BottomNavPrefs.order(from: "") == BottomNavItem.available)
    }

    @Test("Order survives saving and reading back")
    func orderRoundTrip() {
        let order = BottomNavItem.available.reversed().map { $0 }
        #expect(BottomNavPrefs.order(from: BottomNavPrefs.encode(order)) == order)
    }

    @Test("Until chosen, every tab but Stats and Admin is on; a saved choice reads back")
    func active() {
        #expect(BottomNavPrefs.active(from: "") == Set(BottomNavItem.available).subtracting([.stats, .admin]))
        let chosen: Set<BottomNavItem> = [.home, .stats]
        #expect(BottomNavPrefs.active(from: BottomNavPrefs.encode(chosen)) == chosen)
        #expect(BottomNavPrefs.active(from: "home,gone") == [.home])
    }

    @Test("Arcs is a tab only where the platform has it")
    func arcs() {
        #expect(BottomNavItem.available.contains(.arcs) == PlatformMetrics.hasArcs)
    }
}
