import SwiftUI

/// The dot row and the number pad, shared by the lock screen and the two steps
/// of choosing a passcode. Keys are circular, evenly spaced, and every press
/// answers with a light haptic so the pad feels mechanical rather than flat.
struct PasscodePad: View {
    let count: Int
    let length: Int
    var isEnabled: Bool = true
    let onDigit: (String) -> Void
    let onDelete: () -> Void

    private static let keys: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        ["", "0", "delete"]
    ]

    var body: some View {
        VStack(spacing: Theme.Space.xxl) {
            dots
            keypad
        }
    }

    private var dots: some View {
        HStack(spacing: 16) {
            ForEach(0..<length, id: \.self) { index in
                let filled = index < count
                Circle()
                    .fill(filled ? Theme.accent : Color.clear)
                    .overlay(
                        Circle().strokeBorder(filled ? Color.clear : Theme.hairlineStrong,
                                              lineWidth: 1)
                    )
                    .frame(width: 12, height: 12)
                    .scaleEffect(filled ? 1 : 0.86)
                    .animation(Theme.Motion.snappy, value: count)
            }
        }
        .frame(height: 20)
        .accessibilityElement()
        .accessibilityLabel("\(count) من \(length) أرقام")
    }

    private var keypad: some View {
        VStack(spacing: 18) {
            ForEach(0..<Self.keys.count, id: \.self) { row in
                HStack(spacing: 24) {
                    ForEach(0..<Self.keys[row].count, id: \.self) { column in
                        keyView(Self.keys[row][column])
                    }
                }
            }
        }
        .frame(maxWidth: 320)
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder
    private func keyView(_ key: String) -> some View {
        if key.isEmpty {
            Color.clear.frame(width: 72, height: 72)
        } else if key == "delete" {
            Button {
                Theme.Haptics.tap()
                onDelete()
            } label: {
                Image(systemName: "delete.left")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(isEnabled ? Theme.inkSecondary : Theme.inkTertiary.opacity(0.5))
                    .frame(width: 72, height: 72)
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle(scale: 0.9))
            .disabled(!isEnabled)
            .accessibilityLabel("امسح رقم")
        } else {
            Button {
                Theme.Haptics.tap()
                onDigit(key)
            } label: {
                Text(key)
                    .font(Theme.Text.keypad)
                    .foregroundStyle(isEnabled ? Theme.ink : Theme.inkTertiary.opacity(0.5))
                    .frame(width: 72, height: 72)
                    .background(
                        Circle()
                            .fill(Theme.surface)
                            .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 0.7))
                    )
            }
            .buttonStyle(PressableStyle(scale: 0.9))
            .disabled(!isEnabled)
        }
    }
}

/// A short horizontal shake, used when a passcode is wrong.
struct ShakeEffect: GeometryEffect {
    var amount: CGFloat = 9
    var shakesPerUnit: CGFloat = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(
            CGAffineTransform(translationX: amount * sin(animatableData * .pi * shakesPerUnit), y: 0)
        )
    }
}
