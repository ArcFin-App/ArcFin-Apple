// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI
import CastKit

/// Subtitle appearance for the player, streaming or playing a file from this device — read back
/// via the same @AppStorage keys in PlayerComponents.swift.
struct SubtitleStyleSettingsView: View {
    @Environment(AuthManager.self) private var authManager
    @AppStorage("subtitleTextSize") private var size = SubtitleTextSize.medium
    @AppStorage("subtitleTextColor") private var color = SubtitleTextColorOption.white
    @AppStorage("subtitleBackgroundStyle") private var background = SubtitleBackgroundStyle.outline
    /// The screen's size, so the sample is the size the player shows it full screen.
    @State private var screenArea = CGSize(width: 852, height: 393)

    var body: some View {
        SettingsForm {
            Section {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(.black)
                    SubtitleText(text: String(localized: "Like this."), size: size, color: color, background: background,
                                 area: screenArea)
                        .padding(.vertical, 20)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 90)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            Section {
                SettingsPicker("Size", selection: $size,
                               options: SubtitleTextSize.allCases) { option in
                    Text(option.label)
                }
                .syncLocked("subtitleTextSize", authManager)
                SettingsPicker("Colour", selection: $color,
                               options: SubtitleTextColorOption.allCases) { option in
                    Text(option.label)
                }
                .syncLocked("subtitleTextColor", authManager)
                SettingsPicker("Background", selection: $background,
                               options: SubtitleBackgroundStyle.allCases) { option in
                    Text(option.label)
                }
                .syncLocked("subtitleBackgroundStyle", authManager)
            }
        }
        .arcfinListStyle()
        .screenBackground()
        .arcfinNavTitleLarge("Subtitle Style")
        .onGeometryChange(for: CGSize.self) { proxy in
            let size = proxy.size
            return CGSize(width: max(size.width, size.height), height: min(size.width, size.height))
        } action: { screenArea = $0 }
        // Casting, the TV's subtitles change along with the setting.
        .onChange(of: CastManager.SubtitleStyle.from(size: size, color: color, background: background)) { _, style in
            if CastManager.shared.isConnected { CastManager.shared.setSubtitleStyle(style) }
        }
    }
}

#Preview {
    NavigationStack { SubtitleStyleSettingsView() }
        .environment(AuthManager())
}
