// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI
import CastKit

enum SubtitleTextSize: String, CaseIterable, Identifiable {
    case small, medium, large, extraLarge

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: return String(localized: "Small")
        case .medium: return String(localized: "Medium")
        case .large: return String(localized: "Large")
        case .extraLarge: return String(localized: "Extra Large")
        }
    }

    var pointSize: CGFloat {
        switch self {
        case .small: return 14
        case .medium: return 17
        case .large: return 21
        case .extraLarge: return 26
        }
    }

    /// The text's size as a share of the picture's height, so a cue is the same size against
    /// the video on a phone, an iPad, a Mac window and a TV. On a landscape iPhone this comes
    /// out at `pointSize`.
    var shareOfPictureHeight: CGFloat {
        switch self {
        case .small: return 0.036
        case .medium: return 0.044
        case .large: return 0.054
        case .extraLarge: return 0.067
        }
    }

    /// The font size for a player area of `area`. The picture is taken to be 16:9 and fitted
    /// in, so a portrait screen sizes the text from the band the video fills, not the screen.
    /// Never below `pointSize`.
    func fontSize(in area: CGSize) -> CGFloat {
        let pictureHeight = min(area.height, area.width * 9 / 16)
        return max(pointSize, pictureHeight * shareOfPictureHeight)
    }
}

enum SubtitleTextColorOption: String, CaseIterable, Identifiable {
    case white, yellow, cyan, green

    var id: String { rawValue }

    var label: String {
        switch self {
        case .white: return String(localized: "White")
        case .yellow: return String(localized: "Yellow")
        case .cyan: return String(localized: "Cyan")
        case .green: return String(localized: "Green")
        }
    }

    var color: Color {
        switch self {
        case .white: return .white
        case .yellow: return Color(red: 1, green: 0.92, blue: 0.23)
        case .cyan: return Color(red: 0.3, green: 0.85, blue: 0.98)
        case .green: return Color(red: 0.44, green: 0.93, blue: 0.44)
        }
    }
}

enum SubtitleBackgroundStyle: String, CaseIterable, Identifiable {
    case box, outline, none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .box: return String(localized: "Box")
        case .outline: return String(localized: "Outline")
        case .none: return String(localized: "None")
        }
    }
}

/// Shared subtitle rendering, driven by the three @AppStorage-backed prefs set in
/// SubtitleStyleSettingsView — kept as one view so every place subtitles are drawn agrees on
/// how a style option actually renders.
struct SubtitleText: View {
    let text: String
    var size: SubtitleTextSize
    var color: SubtitleTextColorOption
    var background: SubtitleBackgroundStyle
    /// The player's area, which the text is sized against.
    var area: CGSize

    private var fontSize: CGFloat { size.fontSize(in: area) }
    /// Outline, padding and shadow grow with the text, so they stay in proportion on a TV.
    private var scale: CGFloat { fontSize / SubtitleTextSize.medium.pointSize }

    var body: some View {
        switch background {
        case .box:
            styledText
                .padding(.horizontal, 10 * scale).padding(.vertical, 4 * scale)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4 * scale))
        case .outline:
            styledText
                .shadow(color: .black, radius: 0, x: scale, y: 0)
                .shadow(color: .black, radius: 0, x: -scale, y: 0)
                .shadow(color: .black, radius: 0, x: 0, y: scale)
                .shadow(color: .black, radius: 0, x: 0, y: -scale)
        case .none:
            styledText
                .shadow(color: .black.opacity(0.85), radius: 3 * scale)
        }
    }

    private var styledText: some View {
        // Without a width to wrap against, Text renders a long cue on one line at its
        // natural width and runs off-screen instead of wrapping — frame(maxWidth:) gives
        // it one to wrap against; fixedSize(vertical) lets it still grow tall enough for
        // however many lines that wrap produces instead of clipping them.
        Text(text)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(color.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension CastManager.SubtitleStyle {
    /// The player's subtitle settings, for the TV while casting.
    static func from(size: SubtitleTextSize, color: SubtitleTextColorOption, background: SubtitleBackgroundStyle) -> Self {
        let foreground = switch color {
        case .white: "#FFFFFFFF"
        case .yellow: "#FFEB3BFF"
        case .cyan: "#4DD9FAFF"
        case .green: "#70ED70FF"
        }
        return Self(fontScale: Double(size.pointSize / SubtitleTextSize.medium.pointSize),
                    foreground: foreground,
                    background: background == .box ? "#000000BF" : "#00000000",
                    edge: background == .outline ? .outline : .none)
    }

    /// What Settings › Playback › Subtitle Style is set to now.
    static var current: Self {
        let defaults = UserDefaults.standard
        return from(size: defaults.string(forKey: "subtitleTextSize").flatMap(SubtitleTextSize.init) ?? .medium,
                    color: defaults.string(forKey: "subtitleTextColor").flatMap(SubtitleTextColorOption.init) ?? .white,
                    background: defaults.string(forKey: "subtitleBackgroundStyle").flatMap(SubtitleBackgroundStyle.init) ?? .outline)
    }
}
