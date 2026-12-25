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
        // The pad used to be a fixed 394 pt column under a fixed seal and
        // heading: 766 pt of content on a phone that gives 759. It now takes the
        // room that is left and the keys shrink before anything is clipped.
        GeometryReader { geometry in
            VStack(spacing: min(Theme.Space.xxl, max(Theme.Space.m, geometry.size.height * 0.06))) {
                dots
                keypad(height: geometry.size.height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        // The digits used to grow with Dynamic Type and spill out of their
        // circles at AX3. The pad stays one size; the words around it scale.
        .dynamicTypeSize(...DynamicTypeSize.large)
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
        .accessibilityLabel(T.digitsProgress(count, length))
    }

    private var keypad: some View {
        keypad(height: 0)
    }

    private func keypad(height: CGFloat) -> some View {
        VStack(spacing: 18) {
            ForEach(0..<Self.keys.count, id: \.self) { row in
                HStack(spacing: 24) {
                    ForEach(0..<Self.keys[row].count, id: \.self) { column in
                        keyView(Self.keys[row][column], diameter: diameter(for: height))
                    }
                }
            }
        }
        .frame(maxWidth: 320)
        .environment(\.layoutDirection, .leftToRight)
    }

    /// Four rows, the dot row, and the gaps between them. 72 pt is the ceiling,
    /// 48 the floor below which the keys stop being a comfortable target.
    private func diameter(for height: CGFloat) -> CGFloat {
        guard height > 0 else { return 72 }
        let available = height - 20 - 3 * 18 - Theme.Space.m
        return min(72, max(44, available / 4))
    }

    @ViewBuilder
    private func keyView(_ key: String, diameter: CGFloat = 72) -> some View {
        if key.isEmpty {
            Color.clear.frame(width: diameter, height: diameter)
        } else if key == "delete" {
            Button {
                Theme.Haptics.tap()
                onDelete()
            } label: {
                Image(systemName: "delete.left")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(isEnabled ? Theme.inkSecondary : Theme.inkTertiary.opacity(0.5))
                    .frame(width: diameter, height: diameter)
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle(scale: 0.9))
            .disabled(!isEnabled)
            .accessibilityLabel(T.deleteDigit)
        } else {
            Button {
                Theme.Haptics.tap()
                onDigit(key)
            } label: {
                Text(key)
                    .font(Theme.Text.keypad)
                    .foregroundStyle(isEnabled ? Theme.ink : Theme.inkTertiary.opacity(0.5))
                    .frame(width: diameter, height: diameter)
                    .background(
                        Circle()
                            .fill(Theme.keypadKey)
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
