// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import Arcfin

/// MediaRepository's copy. The network path and the timeout race to end the wait. A
/// continuation resumed twice traps, so these pass only if exactly one of them ends it.
@Suite("Waiting for the network (app)")
struct AppPathWaitTests {
    @Test("The wait ends no later than its timeout")
    func endsByTheTimeout() async {
        let started = ContinuousClock.now
        await withCheckedContinuation { PathWait(continuation: $0).start(timeoutSeconds: 0.2) }
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test("When the path and the timeout finish together, the wait ends once")
    func resumesOnce() async {
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<200 {
                group.addTask {
                    await withCheckedContinuation { PathWait(continuation: $0).start(timeoutSeconds: 0) }
                }
            }
        }
    }
}
