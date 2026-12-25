import SwiftUI

// MARK: - Background

/// The app's canvas: a warm vertical wash plus one very soft gold bloom at the
/// top. It gives every screen depth without drawing attention to itself.
struct VaultBackground: View {
    var glow: Bool = true

    var body: some View {
        ZStack {
            Theme.canvas
            LinearGradient(colors: [Theme.canvasEdge, Theme.canvas],
                           startPoint: .top,
                           endPoint: .bottom)
            if glow {
                RadialGradient(colors: [Theme.accent.opacity(0.10), .clear],
                               center: .init(x: 0.5, y: 0.02),
                               startRadius: 0,
                               endRadius: 320)
                    .blendMode(.plusLighter)
                    .opacity(0.7)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Surfaces

/// A frosted pill, used for floating controls over photos.
struct GlassPill: View {
    var body: some View {
        Capsule(style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(Capsule(style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.6))
            .shadow(color: .black.opacity(0.18), radius: 16, x: 0, y: 6)
    }
}

/// A small capsule that says what just happened. The library had four fields
/// for this and no view drew any of them, so every success was silent.
struct NoticeBar: View {
    let text: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text(text)
                .font(Theme.Text.footnote)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.inkTertiary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(T.close)
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.s)
        .background(GlassPill())
        .accessibilityElement(children: .combine)
    }
}

struct Hairline: View {
    var inset: CGFloat = 0
    var body: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(height: 0.7)
            .padding(.leading, inset)
    }
}

// MARK: - Buttons

/// Every tappable thing shrinks a little and dims a little. It is the cheapest
/// way to make an app feel like it noticed the finger.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(Theme.Motion.snappy, value: configuration.isPressed)
    }
}

/// A round icon button: glass by default, gold when it is the main action.
struct CircleIconButton: View {
    let symbol: String
    var size: CGFloat = 40
    var tint: Color = Theme.ink
    var filled: Bool = false
    var action: () -> Void

    var body: some View {
        Button {
            Theme.Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size * 0.40, weight: .medium))
                .foregroundStyle(filled ? Theme.canvas : tint)
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(filled ? tint : Theme.surface)
                        .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 0.7))
                )
                // The circle stays 34 pt, the target is 44: the minimum a finger
                // can hit reliably.
                .contentShape(Rectangle())
                .frame(width: max(44, size), height: max(44, size))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(symbol)
    }
}

/// The one loud button per screen.
struct PrimaryButton: View {
    let title: String
    var symbol: String?
    var action: () -> Void

    var body: some View {
        Button {
            Theme.Haptics.press()
            action()
        } label: {
            HStack(spacing: Theme.Space.xs) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                }
                Text(title).font(Theme.Text.headline)
            }
            .foregroundStyle(Theme.canvas)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Theme.accent)
            )
        }
        .buttonStyle(PressableStyle(scale: 0.985))
    }
}

// MARK: - Text bits

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(Theme.Text.section)
            .foregroundStyle(Theme.inkTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CountBadge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(Theme.Text.caption)
            .foregroundStyle(Theme.inkSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(Theme.surfaceSunken))
    }
}

// MARK: - Empty state

struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            ZStack {
                Circle()
                    .fill(Theme.accentWash)
                    .frame(width: 96, height: 96)
                Circle()
                    .strokeBorder(Theme.accentHairline, lineWidth: 0.8)
                    .frame(width: 96, height: 96)
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Theme.accent)
            }
            .padding(.bottom, Theme.Space.xs)

            Text(title)
                .font(Theme.Text.title)
                .foregroundStyle(Theme.ink)

            Text(message)
                .font(Theme.Text.callout)
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 300)

            if let actionTitle, let action {
                Button {
                    Theme.Haptics.press()
                    action()
                } label: {
                    Text(actionTitle)
                        .font(Theme.Text.label)
                        .foregroundStyle(Theme.canvas)
                        .padding(.horizontal, Theme.Space.xl)
                        .frame(height: 44)
                        .background(Capsule().fill(Theme.accent))
                }
                .buttonStyle(PressableStyle())
                .padding(.top, Theme.Space.xs)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Theme.Space.xl)
        .padding(.top, Theme.Space.huge)
    }
}
