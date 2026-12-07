// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// This version's news, biggest first, written to the person reading it. Rewritten with each
/// raise of `AppIntroduction.whatsNewVersion`, here and in the other platforms' copies.
enum WhatsNew {
    static var items: [WhatsNewItem] {
        [
            WhatsNewItem(icon: "airplay.video",
                         title: "AirPlay and Cast from a Title's Page",
                         detail: "Tap the new button at the top of a film or episode, pick your TV, then Play, and it starts there. Share has moved into the More menu."),
            WhatsNewItem(icon: "tv",
                         title: "Arcfin on Your TV",
                         detail: "Casting to a Chromecast or Google TV shows Arcfin's own screens. The TV plays on to the next episode, skips what you skip and keeps your place on your server, even with your phone locked."),
            WhatsNewItem(icon: "slider.horizontal.3",
                         title: "Casting Controls",
                         detail: "Your phone's volume buttons turn the TV up and down, the Lock Screen shows what's casting, and the cast screen has Skip Intro and scrubbing previews. Subtitles on the TV follow your subtitle style."),
            WhatsNewItem(icon: "captions.bubble",
                         title: "Subtitles on AirPlay",
                         detail: "Choose audio and subtitles while a video plays on an AirPlay TV, and the subtitles now show on the TV itself."),
            WhatsNewItem(icon: "arrow.down.circle",
                         title: "Cast Your Downloads",
                         detail: "Downloaded films and episodes can be cast too. The TV plays your server's copy, so your server needs to be reachable."),
        ]
    }
}
