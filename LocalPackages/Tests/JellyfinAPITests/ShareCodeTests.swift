// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import JellyfinAPI

/// The codes shared by QR code or typed in: Pick Together sessions, watch parties and Arcs friends.
@Suite("Share codes")
struct ShareCodeTests {
    /// Each kind of code: its link, and how it reads a scanned or typed one.
    private static let kinds: [(name: String, link: @Sendable (String) -> URL, read: @Sendable (String) -> String?)] = [
        ("Pick Together", PickTogetherClient.joinLink, PickTogetherClient.code(from:)),
        ("watch party", ArcfinCompanionClient.partyLink, ArcfinCompanionClient.partyCode(from:)),
        ("Arcs friend", ArcsClient.friendLink, ArcsClient.friendCode(from:)),
    ]

    @Test("Every kind's link reads back as its code, in capitals")
    func linksReadBack() {
        for kind in Self.kinds {
            #expect(kind.read(kind.link("abc123").absoluteString) == "ABC123", "\(kind.name)")
            #expect(kind.read("  \(kind.link("XYZ789").absoluteString)\n") == "XYZ789", "\(kind.name)")
        }
    }

    @Test("Every kind takes a typed code, trimmed and in capitals")
    func typedCodes() {
        for kind in Self.kinds {
            #expect(kind.read(" abc123 ") == "ABC123", "\(kind.name)")
            #expect(kind.read("ABCDEFGHIJKL") == "ABCDEFGHIJKL", "\(kind.name)")
            #expect(kind.read("ABCDEFGHIJKLM") == nil, "\(kind.name)")
            #expect(kind.read("") == nil, "\(kind.name)")
        }
    }

    @Test("Links don't share anything about the server")
    func linksHoldOnlyTheCode() {
        for kind in Self.kinds {
            let link = kind.link("ABC123")
            #expect(link.scheme == "arcfin", "\(kind.name)")
            #expect(link.query == nil && link.fragment == nil, "\(kind.name)")
            #expect(link.pathComponents.last == "ABC123", "\(kind.name)")
        }
    }

    @Test("Another kind's link isn't read as a link")
    func wrongKind() {
        #expect(ArcsClient.friendCode(from: PickTogetherClient.joinLink(code: "ABC123").absoluteString) == nil)
        #expect(PickTogetherClient.code(from: ArcsClient.friendLink(code: "ABC123").absoluteString) == nil)
    }

    @Test("Pick Together and watch party codes are 4 to 12 letters or digits, nothing else")
    func sessionCodes() {
        #expect(PickTogetherClient.code(from: "ab12") == "AB12")
        #expect(PickTogetherClient.code(from: "ab1") == nil)
        #expect(PickTogetherClient.code(from: "AB-123") == nil)
        #expect(ArcfinCompanionClient.partyCode(from: "AB 123") == nil)
    }

    @Test("Friend codes are 6 to 12, with spaces and dashes taken out")
    func friendCodes() {
        #expect(ArcsClient.friendCode(from: "abc-123") == "ABC123")
        #expect(ArcsClient.friendCode(from: "abc 123") == "ABC123")
        #expect(ArcsClient.friendCode(from: "ab12") == nil)
    }
}
