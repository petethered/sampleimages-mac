import AppKit
import SwiftUI

/// The menu's visual system (direction C, "Latest first", chosen 2026-12-14).
/// One warm accent on the system's own materials; everything else is neutral.
enum DesignTokens {
    // Colour
    static let accent = Color(hex: 0xD9542B)
    static let accentWash = accent.opacity(0.12)
    static let ok = Color(light: 0x2F7A4B, dark: 0x5FBF83)
    static let busy = Color(light: 0x9A6A12, dark: 0xE0B356)
    static let problem = Color(light: 0xB2401C, dark: 0xF08A63)
    /// Delete buttons and the delete confirmation: a true red, apart from the orange accent.
    static let destructive = Color(light: 0xC9302C, dark: 0xFF6B61)
    static let control = Color.primary.opacity(0.06)
    static let controlHover = Color.primary.opacity(0.11)
    static let hairline = Color.primary.opacity(0.1)

    // Spacing (4-pt steps)
    static let space2: CGFloat = 2
    static let space4: CGFloat = 4
    static let space6: CGFloat = 6
    static let space8: CGFloat = 8
    static let space10: CGFloat = 10
    static let space12: CGFloat = 12
    static let space14: CGFloat = 14

    // Shape
    static let radiusSmall: CGFloat = 5
    static let radiusControl: CGFloat = 7
    static let radiusCard: CGFloat = 9

    // Layout
    static let menuWidth: CGFloat = 380
    static let heroHeight: CGFloat = 196
    static let rowThumb = CGSize(width: 52, height: 36)
    static let rowHeight: CGFloat = 48
    static let listMaxHeight: CGFloat = 300
    static let iconButton = CGSize(width: 26, height: 26)

    // Settings window (direction S3, "Refined tabs", chosen 2026-12-14)
    static let settingsWidth: CGFloat = 500
    static let settingsLabelWidth: CGFloat = 132
    static let settingsTab = CGSize(width: 70, height: 50)
    /// Fits the tallest pane (Capture, with five ignored apps), so switching tabs never resizes the window.
    static let settingsPaneHeight: CGFloat = 340
    static let avatar: CGFloat = 44

    // Scrolling capture
    static let scrollingPanelWidth: CGFloat = 232
    /// The preview is about as tall as the area, within these bounds.
    static let scrollingPreviewMin: CGFloat = 280
    static let scrollingPreviewMax: CGFloat = 720
    /// Room for the longest panel note, so the panel never changes size while you scroll.
    static let scrollingNoteHeight: CGFloat = 48
    /// How dark the overlays make everything outside the area (black at this opacity).
    static let scrollingDim: CGFloat = 0.3
    /// The outline around the area and the gap marker.
    static let scrollingBorder: CGFloat = 2

    // Type
    static let settingsHeader = Font.system(size: 15, weight: .semibold)
    static let settingsBody = Font.system(size: 13)
    static let title = Font.system(size: 13, weight: .semibold)
    static let body = Font.system(size: 12)
    static let bodyStrong = Font.system(size: 12, weight: .semibold)
    static let meta = Font.system(size: 11)
    static let section = Font.system(size: 11, weight: .semibold)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// A colour that follows the system appearance.
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}
