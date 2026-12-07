// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// This version's news, biggest first, written to the person reading it. Rewritten with each
/// raise of `AppIntroduction.whatsNewVersion`, here and in the other platforms' copies.
enum WhatsNew {
    static var items: [WhatsNewItem] {
        [
            WhatsNewItem(icon: "rectangle.stack",
                         title: "Easier to Read at the End",
                         detail: "Up Next and More Like This are bigger, and moving along the suggestions no longer skips the video."),
        ]
    }
}
