import SwiftUI
import UIKit

// MARK: - Colour

extension UIColor {
    convenience init(rgb: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255.0,
                  green: CGFloat((rgb >> 8) & 0xFF) / 255.0,
                  blue: CGFloat(rgb & 0xFF) / 255.0,
                  alpha: alpha)
    }
}

/// Every colour, size and curve the app draws with. Nothing outside this file
/// picks a raw value, so the whole app moves together when one token changes.
enum Theme {

    static func dynamic(_ light: UInt32,
                        _ dark: UInt32,
                        lightAlpha: CGFloat = 1,
                        darkAlpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(rgb: dark, alpha: darkAlpha)
                : UIColor(rgb: light, alpha: lightAlpha)
        })
    }

    // Surfaces: warm paper in the light, ink in the dark. Never pure white or
    // pure black behind content; the viewer is the only true black.
    static let canvas = dynamic(0xF5F3EE, 0x0A0A0B)
    static let canvasEdge = dynamic(0xFCFAF6, 0x131315)
    static let surface = dynamic(0xFFFFFF, 0x17171A)
    static let surfaceSunken = dynamic(0xEBE7DF, 0x101012)
    /// The keypad keys. surface is 0x17171A in the dark, which is nearly the
    /// canvas: the keys were invisible. One step lighter than the surface.
    static let keypadKey = dynamic(0xFFFFFF, 0x2A2A2F)
    static let hairline = dynamic(0x000000, 0xFFFFFF, lightAlpha: 0.10, darkAlpha: 0.11)
    static let hairlineStrong = dynamic(0x000000, 0xFFFFFF, lightAlpha: 0.18, darkAlpha: 0.20)

    // Ink
    static let ink = dynamic(0x14130F, 0xF5F3ED)
    static let inkSecondary = dynamic(0x5B584F, 0xA9A59C)
    // Raised from 0x8B877C/0x6F6C65, which sat at 3.2:1 and 3.8:1 and carried
    // the delete-original explanation and the thirty day warning.
    static let inkTertiary = dynamic(0x6B675C, 0x9A968C)

    // Champagne gold, used as a thin accent only: selection, favourites, the
    // lock ring. Darker in the light theme so it still passes contrast on paper.
    static let accent = dynamic(0x876325, 0xD9BC85)
    static let accentBright = dynamic(0xB08B3F, 0xEBD3A3)
    static let accentWash = dynamic(0x8F6B2A, 0xD9BC85, lightAlpha: 0.12, darkAlpha: 0.16)
    static let accentHairline = dynamic(0x8F6B2A, 0xD9BC85, lightAlpha: 0.45, darkAlpha: 0.40)

    static let danger = dynamic(0x9E3B2B, 0xE3806C)
    static let dangerWash = dynamic(0x9E3B2B, 0xE3806C, lightAlpha: 0.10, darkAlpha: 0.16)

    // The viewer sits on true black in both themes, like Photos.
    static let viewer = Color.black
    static let onViewer = Color.white
    static let onViewerSecondary = Color.white.opacity(0.62)

    // MARK: - Space

    enum Space {
        static let hair: CGFloat = 2
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let s: CGFloat = 12
        static let m: CGFloat = 16
        static let l: CGFloat = 20
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        static let huge: CGFloat = 44
        static let screen: CGFloat = 20
        static let gridGap: CGFloat = 2
        /// What a scrolling screen leaves at the bottom so the floating tab bar
        /// never sits on the last row. One number instead of four 116s.
        static let bottomBarInset: CGFloat = 128
    }

    enum Radius {
        static let cell: CGFloat = 3
        static let tile: CGFloat = 14
        static let card: CGFloat = 20
        static let sheet: CGFloat = 28
    }

    // MARK: - Type
    //
    // One family (the system face, which resolves to SF Arabic for Arabic text)
    // and a short scale. Weight and size carry the hierarchy; no faux-bold.

    // Every token is a text style, not a fixed point size, so the size set in
    // iOS Settings reaches the whole app instead of being ignored.
    enum Text {
        static let display = Font.system(.largeTitle, design: .default, weight: .bold)
        static let title = Font.system(.title2, design: .default, weight: .semibold)
        static let headline = Font.system(.headline)
        static let body = Font.system(.body)
        static let callout = Font.system(.callout)
        static let label = Font.system(.subheadline, design: .default, weight: .medium)
        static let footnote = Font.system(.footnote)
        static let caption = Font.system(.caption2, design: .default, weight: .medium)
        static let section = Font.system(.footnote, design: .default, weight: .semibold)
        static let wordmark = Font.system(.title3, design: .default, weight: .semibold)
        static let keypad = Font.system(.title, design: .default, weight: .regular)
        static let mono = Font.system(.footnote, design: .default, weight: .medium).monospacedDigit()
    }

    // MARK: - Motion

    enum Motion {
        static let snappy = Animation.spring(response: 0.30, dampingFraction: 0.84)
        static let settle = Animation.spring(response: 0.45, dampingFraction: 0.88)
        static let soft = Animation.easeInOut(duration: 0.28)
        static let breathe = Animation.easeInOut(duration: 4.2).repeatForever(autoreverses: true)
        static let shake = Animation.interpolatingSpring(stiffness: 520, damping: 12)
    }

    // MARK: - Haptics
    //
    // Wrapped so a view never touches UIKit feedback directly, and so the
    // generators stay warm instead of being built on every tap.

    @MainActor
    enum Haptics {
        private static let soft = UIImpactFeedbackGenerator(style: .soft)
        private static let light = UIImpactFeedbackGenerator(style: .light)
        private static let selectionGenerator = UISelectionFeedbackGenerator()
        private static let notify = UINotificationFeedbackGenerator()
        private static let enabledKey = "photovault.haptics"

        /// The Settings switch. Checked inside every fire, so turning it off
        /// takes effect at once and nothing has to be rebuilt.
        static var enabled: Bool {
            get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
            set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
        }

        static func prepare() {
            guard enabled else { return }
            soft.prepare()
            light.prepare()
            selectionGenerator.prepare()
            notify.prepare()
        }

        static func tap() {
            guard enabled else { return }
            light.impactOccurred(intensity: 0.55)
            light.prepare()
        }

        static func press() {
            guard enabled else { return }
            soft.impactOccurred(intensity: 0.8)
            soft.prepare()
        }

        /// The small tick: one cell chosen, one page settled, one second
        /// scrubbed. Never on a scroll tick.
        static func selection() {
            guard enabled else { return }
            selectionGenerator.selectionChanged()
            selectionGenerator.prepare()
        }

        static func success() {
            guard enabled else { return }
            notify.notificationOccurred(.success)
        }

        static func warning() {
            guard enabled else { return }
            notify.notificationOccurred(.warning)
        }

        static func failure() {
            guard enabled else { return }
            notify.notificationOccurred(.error)
        }

        /// A photo opening into the full screen: softer than a tap, so it reads
        /// as the room changing rather than a button being pressed.
        static func open() {
            guard enabled else { return }
            soft.impactOccurred(intensity: 0.45)
            soft.prepare()
        }

        /// Closing back to the grid: the same weight as opening, so the two
        /// feel like one door swinging both ways.
        static func close() {
            guard enabled else { return }
            soft.impactOccurred(intensity: 0.4)
            soft.prepare()
        }

        /// The start of a drag across cells: a single tick that says the grid
        /// has entered selection, not a burst for every cell it passes.
        static func longPress() {
            guard enabled else { return }
            light.impactOccurred(intensity: 0.9)
            light.prepare()
        }
    }
}
