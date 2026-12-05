// SPDX-License-Identifier: AGPL-3.0-or-later

import AuthCore
import Foundation
import JellyfinAPI
import Persistence
import Testing
@testable import SyncEngine

@Suite("Offline progress sync")
@MainActor
struct OfflineProgressSyncTests {
    private let defaults: UserDefaults
    private let earlier = Date(timeIntervalSince1970: 1_000_000)
    private let later = Date(timeIntervalSince1970: 2_000_000)

    init() {
        let name = "OfflineProgressSyncTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
    }

    private func download(_ itemId: String = "item", serverId: String, userId: String = "user",
                          server: String = "https://jellyfin.example", positionTicks: Int64 = 600,
                          played: Bool = false, needsSync: Bool = true, changedAt: Date? = nil) -> DownloadedItem {
        let item = DownloadedItem(itemId: itemId, name: itemId, typeRaw: "Movie", serverId: serverId,
                                  serverBaseURL: server, userId: userId, videoFileName: "video.mp4",
                                  playbackPositionTicks: positionTicks, played: played, needsSync: needsSync)
        item.progressChangedAt = changedAt
        return item
    }

    private func credential(_ id: UUID = UUID(), server: String = "https://jellyfin.example", userID: String = "user") -> ServerCredential {
        ServerCredential(id: id, baseURL: URL(string: server)!, userID: userID, accessToken: "token", displayName: "Someone")
    }

    // MARK: Who wins

    @Test("A watch on the server is never undone by a position from here")
    func watchedElsewhereWins() {
        let remote = UserData(played: true, lastPlayedDate: earlier)
        #expect(OfflineProgressSync.serverIsNewer(remote, played: false, changedAt: later))
    }

    @Test("Watched here is sent, whatever the server has")
    func watchedHereIsSent() {
        let remote = UserData(playbackPositionTicks: 900, lastPlayedDate: later)
        #expect(!OfflineProgressSync.serverIsNewer(remote, played: true, changedAt: earlier))
    }

    @Test("Otherwise whichever was played last wins")
    func latestPlayWins() {
        let remote = UserData(playbackPositionTicks: 900, lastPlayedDate: later)
        #expect(OfflineProgressSync.serverIsNewer(remote, played: false, changedAt: earlier))
        let older = UserData(playbackPositionTicks: 900, lastPlayedDate: earlier)
        #expect(!OfflineProgressSync.serverIsNewer(older, played: false, changedAt: later))
    }

    @Test("Without a time on either side, this device's progress is sent")
    func noTimesSendsProgress() {
        #expect(!OfflineProgressSync.serverIsNewer(UserData(playbackPositionTicks: 900), played: false, changedAt: later))
        #expect(!OfflineProgressSync.serverIsNewer(UserData(lastPlayedDate: later), played: false, changedAt: nil))
    }

    @Test("A download's own row is judged the same way")
    func downloadedItemUsesItsChangeTime() {
        let item = download(serverId: "profile", changedAt: earlier)
        #expect(OfflineProgressSync.serverIsNewer(UserData(lastPlayedDate: later), than: item))
        item.progressChangedAt = later.addingTimeInterval(1)
        #expect(!OfflineProgressSync.serverIsNewer(UserData(lastPlayedDate: later), than: item))
    }

    // MARK: Which profile it goes to

    @Test("A download goes to the profile it was made for")
    func ownProfile() {
        let mine = credential()
        let other = credential(userID: "someone else")
        let item = download(serverId: mine.id.uuidString)
        #expect(OfflineProgressSync.credential(for: item.profile, in: [other, mine]) == mine)
    }

    @Test("Signed out and in again, the same user on the same server still gets it")
    func signedInAgain() {
        let again = credential()
        let item = download(serverId: UUID().uuidString)
        #expect(OfflineProgressSync.credential(for: item.profile, in: [again]) == again)
    }

    @Test("Another user, or the same user on another server, doesn't")
    func notAnotherAccount() {
        let item = download(serverId: UUID().uuidString)
        #expect(OfflineProgressSync.credential(for: item.profile, in: [credential(userID: "someone else")]) == nil)
        #expect(OfflineProgressSync.credential(for: item.profile, in: [credential(server: "https://other.example")]) == nil)
    }

    // MARK: Deleted downloads

    @Test("Deleting a download keeps the progress it hadn't sent")
    func keepsUnsentProgress() {
        let item = download(serverId: "profile", positionTicks: 1234, changedAt: later)
        OfflineProgressSync.keepUnsyncedProgress(of: item, defaults: defaults)
        #expect(OfflineProgressSync.keptProgress(defaults: defaults) == [
            .init(itemId: "item", serverId: "profile", userId: "user", positionTicks: 1234, played: false, changedAt: later),
        ])
    }

    @Test("Progress already sent isn't kept")
    func sentProgressIsDropped() {
        OfflineProgressSync.keepUnsyncedProgress(of: download(serverId: "profile", needsSync: false), defaults: defaults)
        #expect(OfflineProgressSync.keptProgress(defaults: defaults).isEmpty)
        #expect(defaults.object(forKey: OfflineProgressSync.keptProgressKey) == nil)
    }

    @Test("The same title deleted twice keeps only the latest progress, per user")
    func latestPerUser() {
        OfflineProgressSync.keepUnsyncedProgress(of: download(serverId: "profile", positionTicks: 100), defaults: defaults)
        OfflineProgressSync.keepUnsyncedProgress(of: download(serverId: "profile", userId: "partner", positionTicks: 200), defaults: defaults)
        OfflineProgressSync.keepUnsyncedProgress(of: download(serverId: "profile", positionTicks: 300, played: true), defaults: defaults)
        let kept = OfflineProgressSync.keptProgress(defaults: defaults)
        #expect(kept.count == 2)
        #expect(kept.first { $0.userId == "user" }?.positionTicks == 300)
        #expect(kept.first { $0.userId == "user" }?.played == true)
        #expect(kept.first { $0.userId == "partner" }?.positionTicks == 200)
    }

    @Test("Storing nothing clears the list rather than leaving an empty one")
    func emptyClears() {
        OfflineProgressSync.keepUnsyncedProgress(of: download(serverId: "profile"), defaults: defaults)
        OfflineProgressSync.storeKeptProgress([], defaults: defaults)
        #expect(defaults.object(forKey: OfflineProgressSync.keptProgressKey) == nil)
    }

    @Test("A damaged list reads as empty instead of failing")
    func damagedListIsEmpty() {
        defaults.set(Data("not json".utf8), forKey: OfflineProgressSync.keptProgressKey)
        #expect(OfflineProgressSync.keptProgress(defaults: defaults).isEmpty)
    }
}
