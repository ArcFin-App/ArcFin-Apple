// SPDX-License-Identifier: AGPL-3.0-or-later

#if os(iOS)
import Foundation
import LiveActivityKit
import Testing

/// What the download and remote playback Live Activities show from their state.
struct DownloadActivityStateTests {
    private typealias State = DownloadActivityAttributes.ContentState

    private func state(written: Int64 = 250, total: Int64 = 1_000, speed: Double = 50, done: Int = 1, count: Int = 4,
                       finished: Bool = false, paused: Bool = false) -> State {
        State(currentItemTitle: "Title", bytesWritten: written, totalBytes: total, bytesPerSecond: speed,
              completedCount: done, totalCount: count, isFinished: finished, isPaused: paused)
    }

    @Test("Time left is what's left at the current speed")
    func secondsRemaining() {
        #expect(state().secondsRemaining == 15)
    }

    @Test("No time left is shown when paused, stalled or already done")
    func noSecondsRemaining() {
        #expect(state(paused: true).secondsRemaining == nil)
        #expect(state(speed: 0).secondsRemaining == nil)
        #expect(state(written: 1_000).secondsRemaining == nil)
    }

    @Test("Progress stays between none and all")
    func fraction() {
        #expect(state().fractionComplete == 0.25)
        #expect(state(written: 2_000).fractionComplete == 1)
        #expect(state(written: -5).fractionComplete == 0)
        #expect(state(total: 0).fractionComplete == 0)
    }

    @Test("The position counts from one and never passes the total", arguments: [
        (0, 4, false, 1), (1, 4, false, 2), (3, 4, false, 4), (4, 4, true, 4), (4, 4, false, 4), (0, 0, false, 1),
    ])
    func position(done: Int, count: Int, finished: Bool, shown: Int) {
        #expect(state(done: done, count: count, finished: finished).position == shown)
    }

    @Test("The estimate shows only while it's moving and makes sense")
    func estimate() {
        let start = Date(timeIntervalSince1970: 1_000)
        var moving = state()
        moving.estimateStart = start
        moving.estimatedFinish = start.addingTimeInterval(60)
        #expect(moving.estimate == start...start.addingTimeInterval(60))
        var paused = moving
        paused.isPaused = true
        #expect(paused.estimate == nil)
        var backwards = moving
        backwards.estimatedFinish = start
        #expect(backwards.estimate == nil)
        var finished = moving
        finished.isFinished = true
        #expect(finished.estimate == nil)
    }

    @Test("An episode reads S1 E4, or just the season")
    func episodeLabel() {
        var item = state()
        #expect(item.episodeLabel == nil)
        item.seasonNumber = 1
        #expect(item.episodeLabel == "S1")
        item.episodeNumber = 4
        #expect(item.episodeLabel == "S1 E4")
    }
}

struct RemotePlaybackActivityStateTests {
    private typealias State = RemotePlaybackActivityAttributes.ContentState
    private let now = Date(timeIntervalSince1970: 10_000)

    private func state(position: Double, duration: Double = 100, paused: Bool = false) -> State {
        State(title: "Title", subtitle: nil, deviceName: "TV", isPaused: paused, positionSeconds: position,
              durationSeconds: duration, updatedAt: now, artwork: nil)
    }

    @Test("While playing, the bar runs from the title's start to its end")
    func span() {
        #expect(state(position: 30).playbackSpan == now.addingTimeInterval(-30)...now.addingTimeInterval(70))
    }

    @Test("Paused, at the end or with no length, the bar stands still")
    func noSpan() {
        #expect(state(position: 30, paused: true).playbackSpan == nil)
        #expect(state(position: 100).playbackSpan == nil)
        #expect(state(position: 0, duration: 0).playbackSpan == nil)
    }

    @Test("Progress stays between none and all")
    func fraction() {
        #expect(state(position: 25).fraction == 0.25)
        #expect(state(position: 150).fraction == 1)
        #expect(state(position: -1).fraction == 0)
        #expect(state(position: 5, duration: 0).fraction == 0)
    }
}
#endif
