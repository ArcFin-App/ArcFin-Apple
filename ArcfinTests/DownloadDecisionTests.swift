// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import JellyfinAPI
import Testing
@testable import Arcfin

/// Why the download queue waits, how big a download is expected to be, and which subtitles
/// come with it.
@MainActor
@Suite(.serialized)
struct DownloadDecisionTests {
    private typealias Conditions = DownloadManager.HoldConditions

    // MARK: Queue holds

    @Test("With nothing in the way, the queue runs")
    func noHold() {
        #expect(DownloadManager.hold(Conditions()) == nil)
        #expect(DownloadManager.hold(Conditions(onMobileData: true, mobileDataAllowed: true)) == nil)
    }

    @Test("On mobile data without permission, the queue waits for Wi-Fi")
    func mobileData() {
        #expect(DownloadManager.hold(Conditions(onMobileData: true)) == .mobileData)
    }

    @Test("Low Data Mode and Low Power Mode hold it only when their settings say so")
    func systemModes() {
        #expect(DownloadManager.hold(Conditions(pausedForLowData: true)) == .lowDataMode)
        #expect(DownloadManager.hold(Conditions(pausedForLowPower: true)) == .lowPowerMode)
    }

    @Test("An open player comes first, then mobile data, Low Data Mode and Low Power Mode")
    func order() {
        let everything = Conditions(waitsForPlayer: true, onMobileData: true, pausedForLowData: true, pausedForLowPower: true)
        #expect(DownloadManager.hold(everything) == .playing)
        var rest = everything
        rest.waitsForPlayer = false
        #expect(DownloadManager.hold(rest) == .mobileData)
        rest.onMobileData = false
        #expect(DownloadManager.hold(rest) == .lowDataMode)
        rest.pausedForLowData = false
        #expect(DownloadManager.hold(rest) == .lowPowerMode)
    }

    @Test("Start, from Downloads, overrides every hold")
    func overridden() {
        let everything = Conditions(overridden: true, waitsForPlayer: true, onMobileData: true,
                                    pausedForLowData: true, pausedForLowPower: true)
        #expect(DownloadManager.hold(everything) == nil)
    }

    @Test("Every hold explains itself")
    func holdText() {
        for hold: DownloadManager.QueueHold in [.mobileData, .lowDataMode, .lowPowerMode, .playing, .storage] {
            #expect(!hold.title.isEmpty)
            #expect(!hold.detail.isEmpty)
        }
    }

    // MARK: Expected size

    private func info(runTimeTicks: Int64?, bitrate: Int?) -> JellyfinPlaybackInfo {
        JellyfinPlaybackInfo(mediaSourceId: "source", playURL: URL(string: "https://jellyfin.example/video")!,
                             playMethod: .directPlay, container: "mkv", runTimeTicks: runTimeTicks,
                             audioStreams: [], subtitleStreams: [], defaultAudioStreamIndex: nil,
                             defaultSubtitleStreamIndex: nil, trickplay: nil, videoStream: nil,
                             bitrate: bitrate, versions: [])
    }

    private let hour: Int64 = 3_600 * 10_000_000

    @Test("The original's size is its bitrate over its running time")
    func originalSize() {
        // 8 Mb/s for an hour: 1 MB a second.
        #expect(DownloadManager.expectedSize(of: info(runTimeTicks: hour, bitrate: 8_000_000), bitrateCap: nil) == 3_600_000_000)
    }

    @Test("A converted download is capped, plus 320 kb/s for each audio track")
    func convertedSize() {
        let source = info(runTimeTicks: hour, bitrate: 20_000_000)
        #expect(DownloadManager.expectedSize(of: source, bitrateCap: 4_000_000) == Int64((4_000_000.0 + 320_000) / 8 * 3_600))
        #expect(DownloadManager.expectedSize(of: source, bitrateCap: 4_000_000, extraAudioTracks: 1)
                == Int64((4_000_000.0 + 640_000) / 8 * 3_600))
    }

    @Test("A cap above the source's own bitrate doesn't make it bigger")
    func capAboveSource() {
        let source = info(runTimeTicks: hour, bitrate: 2_000_000)
        #expect(DownloadManager.expectedSize(of: source, bitrateCap: 8_000_000) == Int64((2_000_000.0 + 320_000) / 8 * 3_600))
    }

    @Test("Without a running time or a bitrate, the size isn't guessed")
    func unknownSize() {
        #expect(DownloadManager.expectedSize(of: info(runTimeTicks: nil, bitrate: 8_000_000), bitrateCap: nil) == nil)
        #expect(DownloadManager.expectedSize(of: info(runTimeTicks: 0, bitrate: 8_000_000), bitrateCap: nil) == nil)
        #expect(DownloadManager.expectedSize(of: info(runTimeTicks: hour, bitrate: nil), bitrateCap: nil) == nil)
    }

    // MARK: Full disk

    @Test("A full disk is recognised however the system reports it")
    func outOfSpace() {
        #expect(DownloadManager.isOutOfSpace(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)))
        #expect(DownloadManager.isOutOfSpace(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))))
        let wrapped = NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        #expect(DownloadManager.isOutOfSpace(wrapped))
        #expect(!DownloadManager.isOutOfSpace(URLError(.timedOut)))
        #expect(!DownloadManager.isOutOfSpace(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
    }

    // MARK: Subtitles

    private func subtitle(_ index: Int, _ language: String, external: Bool = true) -> JellyfinMediaStream {
        JellyfinMediaStream(index: index, type: "Subtitle", codec: "srt", language: language,
                            isExternal: external, deliveryUrl: external ? "/Videos/x/\(index).srt" : nil)
    }

    private func subtitles(choice: String?, preferred: String?) -> [Int] {
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: "downloadSubtitles"), defaults.object(forKey: "preferredSubtitleLanguage"))
        defer {
            if let value = saved.0 { defaults.set(value, forKey: "downloadSubtitles") } else { defaults.removeObject(forKey: "downloadSubtitles") }
            if let value = saved.1 { defaults.set(value, forKey: "preferredSubtitleLanguage") } else { defaults.removeObject(forKey: "preferredSubtitleLanguage") }
        }
        if let choice { defaults.set(choice, forKey: "downloadSubtitles") } else { defaults.removeObject(forKey: "downloadSubtitles") }
        if let preferred { defaults.set(preferred, forKey: "preferredSubtitleLanguage") } else { defaults.removeObject(forKey: "preferredSubtitleLanguage") }
        let streams = [subtitle(2, "eng"), subtitle(3, "fre"), subtitle(4, "eng", external: false)]
        return DownloadManager.subtitlesFromSettings(streams).map(\.index)
    }

    @Test("Every subtitle file comes along unless changed; embedded ones travel in the video")
    func allSubtitles() {
        #expect(subtitles(choice: nil, preferred: nil) == [2, 3])
        #expect(subtitles(choice: "all", preferred: "fre") == [2, 3])
    }

    @Test("Preferred keeps only that language, or everything when none is set")
    func preferredSubtitles() {
        #expect(subtitles(choice: "preferred", preferred: "fre") == [3])
        #expect(subtitles(choice: "preferred", preferred: "") == [2, 3])
    }

    @Test("None brings no subtitle files")
    func noSubtitles() {
        #expect(subtitles(choice: "none", preferred: "eng").isEmpty)
    }
}
