// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import Arcfin

/// Which addresses are on the home network, which server versions the admin screens may save
/// to, what edited server settings may change, Quick Connect links and announcement timing.
@MainActor
struct HomeNetworkTests {
    @Test("Home network addresses", arguments: [
        "localhost", "jellyfin.local", "NAS.LOCAL", "10.0.1.127", "127.0.0.1", "192.168.1.20", "169.254.3.4",
        "172.16.0.1", "172.31.255.255", "::1", "[::1]", "fd12:3456::1", "fc00::1", "fe80::1", "[fe80::1%en0]",
    ])
    func local(host: String) {
        #expect(ServerPolicy.isLocal(host: host))
    }

    @Test("Addresses away from home", arguments: [
        "jellyfin.example.com", "8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.1.1", "100.64.0.1", "10.0.0",
        "10.0.0.256", "10.0.0.1.5", "2001:db8::1", "fec0::1", "local", "example.localhost", "",
    ])
    func away(host: String) {
        #expect(!ServerPolicy.isLocal(host: host))
    }

    @Test("Only plain HTTP to an address away from home is insecure")
    func insecureAway() throws {
        #expect(ServerPolicy.isInsecureAway(try #require(URL(string: "http://jellyfin.example.com"))))
        #expect(ServerPolicy.isInsecureAway(try #require(URL(string: "HTTP://8.8.8.8:8096"))))
        #expect(!ServerPolicy.isInsecureAway(try #require(URL(string: "https://jellyfin.example.com"))))
        #expect(!ServerPolicy.isInsecureAway(try #require(URL(string: "http://192.168.1.20:8096"))))
        #expect(!ServerPolicy.isInsecureAway(try #require(URL(string: "http://[fe80::1]:8096"))))
    }
}

@MainActor
struct ServerCompatibilityTests {
    @Test("Versions read from the server's text, with extra parts ignored", arguments: [
        ("10.11.2", ServerVersion(10, 11, 2)), ("10.11", ServerVersion(10, 11, 0)),
        ("10.11.2-rc1", ServerVersion(10, 11, 2)), ("12.3.0.5", ServerVersion(12, 3, 0)),
    ] as [(String, ServerVersion)])
    func parses(text: String, version: ServerVersion) {
        #expect(ServerVersion(text) == version)
    }

    @Test("Text without a major and minor isn't a version")
    func notAVersion() {
        #expect(ServerVersion("10") == nil)
        #expect(ServerVersion("") == nil)
    }

    @Test("Versions compare part by part, not as text")
    func ordering() {
        #expect(ServerVersion(10, 9, 9) < ServerVersion(10, 10, 0))
        #expect(ServerVersion(10, 11, 2) < ServerVersion(12, 0, 0))
        #expect(!(ServerVersion(10, 11, 0) < ServerVersion(10, 11, 0)))
    }

    @Test("Too old can't save, tested saves, newer asks first, unknown saves", arguments: [
        (ServerVersion(10, 8, 13), false, false), (ServerVersion(10, 9, 0), true, false),
        (ServerVersion(10, 11, 2), true, false), (ServerVersion(12, 3, 999), true, false),
        (ServerVersion(12, 4, 0), true, true), (nil, true, false),
    ] as [(ServerVersion?, Bool, Bool)])
    func status(version: ServerVersion?, canSave: Bool, asks: Bool) {
        let status = ServerCompatibility.status(version)
        #expect(status.canSave == canSave)
        #expect(status.needsConfirmation == asks)
    }

    @Test("A setting is offered from its first release; one not listed always is")
    func allows() {
        #expect(!ServerCompatibility.allows("EnableDecodingColorDepth10HevcRext", on: ServerVersion(10, 9, 11)))
        #expect(ServerCompatibility.allows("EnableDecodingColorDepth10HevcRext", on: ServerVersion(10, 10, 0)))
        #expect(!ServerCompatibility.allows("EnableDecodingColorDepth10HevcRext", on: nil))
        #expect(ServerCompatibility.allows("EnableRealtimeMonitor", on: nil))
    }

    @Test("No listed setting is older than the oldest version tested, or newer than the newest")
    func minimumsInRange() {
        for (key, version) in ServerCompatibility.minimum {
            #expect(version >= ServerCompatibility.oldestTested, "\(key)")
            #expect(version <= ServerCompatibility.newestTested, "\(key)")
        }
    }
}

@MainActor
struct ServerEditGuardTests {
    @Test("A true or false isn't a number, even though both arrive as NSNumber")
    func kinds() {
        #expect(ServerEditGuard.kind(true) == .bool)
        #expect(ServerEditGuard.kind(NSNumber(value: false)) == .bool)
        #expect(ServerEditGuard.kind(3) == .number)
        #expect(ServerEditGuard.kind(2.5) == .number)
        #expect(ServerEditGuard.kind("x") == .string)
        #expect(ServerEditGuard.kind([1, 2]) == .array)
        #expect(ServerEditGuard.kind(["a": 1]) == .object)
        #expect(ServerEditGuard.kind(nil) == .null)
        #expect(ServerEditGuard.kind(NSNull()) == .null)
    }

    @Test("Only keys whose value changed count as changed; nil and null are the same")
    func changedKeys() {
        let original: [String: Any] = ["a": 1, "b": "x", "c": NSNull(), "d": true]
        let edited: [String: Any] = ["a": 1, "b": "y", "d": false, "e": 5]
        #expect(ServerEditGuard.changedKeys(from: original, to: edited) == ["b", "d", "e"])
    }

    @Test("A value may only be replaced by one of the same kind, or cleared, or filled in")
    func mismatches() {
        let original: [String: Any] = ["count": 3, "on": true, "name": "x", "empty": NSNull()]
        let edited: [String: Any] = ["count": "3", "on": 5, "name": NSNull(), "empty": "filled", "new": 1]
        #expect(ServerEditGuard.mismatches(from: original, to: edited) == ["count", "new", "on"])
    }

    @Test("Keys the server didn't keep as sent are reported")
    func notKept() {
        let sent: [String: Any] = ["a": 1, "b": "x"]
        let reread: [String: Any] = ["a": 1, "b": "y"]
        #expect(ServerEditGuard.notKept(["a", "b"], sent: sent, reread: reread) == ["b"])
    }

    @Test("Up to four keys are named, then an ellipsis")
    func describe() {
        #expect(ServerEditGuard.describe(["a", "b"]) == "a, b")
        #expect(ServerEditGuard.describe(["a", "b", "c", "d"]) == "a, b, c, d")
        #expect(ServerEditGuard.describe(["a", "b", "c", "d", "e"]) == "a, b, c, d…")
    }
}

@MainActor
struct QuickConnectLinkTests {
    @Test("The link carries the server and code in its fragment, and reads back", arguments: [
        "https://jellyfin.example.com", "http://192.168.1.20:8096", "https://example.com/jellyfin/",
    ])
    func roundTrip(server: String) throws {
        let serverURL = try #require(URL(string: server))
        let link = try #require(QuickConnectLink.url(server: serverURL, code: "123456"))
        #expect(link.host == QuickConnectLink.host)
        #expect(link.query == nil)
        let parsed = try #require(QuickConnectLink.parse(link))
        #expect(parsed.server == serverURL)
        #expect(parsed.code == "123456")
    }

    @Test("Only digits are kept from the code")
    func digitsOnly() throws {
        let url = try #require(URL(string: "https://arcfin.psmattas.com/quickconnect#code=12-34%2056"))
        #expect(QuickConnectLink.parse(url)?.code == "123456")
        #expect(QuickConnectLink.parse(url)?.server == nil)
    }

    @Test("Other links aren't Quick Connect links", arguments: [
        "http://arcfin.psmattas.com/quickconnect/#code=123456",
        "https://example.com/quickconnect/#code=123456",
        "https://arcfin.psmattas.com/support/#code=123456",
        "https://arcfin.psmattas.com/quickconnect/#server=https://a.b",
        "https://arcfin.psmattas.com/quickconnect/#code=abc",
        "https://arcfin.psmattas.com/quickconnect/",
    ])
    func rejects(link: String) throws {
        #expect(QuickConnectLink.parse(try #require(URL(string: link))) == nil)
    }
}

@MainActor
struct NoticeStatusTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    @Test("Before its start it's scheduled, from its start it shows, at its end it's over")
    func status() {
        let hour: TimeInterval = 3_600
        #expect(NoticeStatus.of(now + hour, nil, now: now) == .scheduled)
        #expect(NoticeStatus.of(now, now + hour, now: now) == .showing)
        #expect(NoticeStatus.of(now - hour, now, now: now) == .ended)
        #expect(NoticeStatus.of(now - 2 * hour, now - hour, now: now) == .ended)
        #expect(NoticeStatus.of(nil, nil, now: now) == .showing)
        #expect(NoticeStatus.of(now + hour, now - hour, now: now) == .scheduled)
    }
}
