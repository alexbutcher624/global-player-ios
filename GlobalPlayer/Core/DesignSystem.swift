import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

struct GpPalette {
    let isDark: Bool
    let isAmoled: Bool
    let accent: Color
    let onAccent: Color
    let background: Color
    let surface: Color
    let surfaceHigh: Color
    let surfaceGrouped: Color
    let textPrimary: Color
    let textSecondary: Color
    let textTertiary: Color
    let hairline: Color
    let success = Color(hex: 0x10B981)
    let warning = Color(hex: 0xF5B942)
    let liveRed = Color(hex: 0xEF4444)

    static func resolve(mode: ThemeMode, seed: AccentSeed, systemScheme: ColorScheme) -> GpPalette {
        let dark: Bool
        switch mode {
        case .system: dark = systemScheme == .dark
        case .light: dark = false
        case .dark, .amoled: dark = true
        }
        let amoled = mode == .amoled
        let accent = Color(hex: seed.hex)
        let onAccent: Color = (seed == .mono || seed == .gold || seed == .mint) ? .black : .white
        if dark {
            let bg = amoled ? Color.black : Color(hex: seed.backgroundHex)
            let surf = amoled ? Color(hex: 0x111114) : Color(hex: seed.cardHex)
            let high = amoled ? Color(hex: 0x1C1C22) : Color(hex: seed.cardHex).mixWhite(0.07)
            return GpPalette(
                isDark: true,
                isAmoled: amoled,
                accent: accent,
                onAccent: onAccent,
                background: bg,
                surface: surf,
                surfaceHigh: high,
                surfaceGrouped: bg,
                textPrimary: Color(hex: 0xF5F5F7),
                textSecondary: Color(hex: 0xA1A1AA),
                textTertiary: Color(hex: 0x71717A),
                hairline: Color.white.opacity(0.09)
            )
        } else {
            return GpPalette(
                isDark: false,
                isAmoled: false,
                accent: accent,
                onAccent: onAccent,
                background: Color(hex: 0xF4F4F6),
                surface: .white,
                surfaceHigh: Color(hex: 0xEBEBEF),
                surfaceGrouped: Color(hex: 0xF4F4F6),
                textPrimary: Color(hex: 0x111113),
                textSecondary: Color(hex: 0x52525B),
                textTertiary: Color(hex: 0x8E8E93),
                hairline: Color.black.opacity(0.07)
            )
        }
    }
}

private extension Color {
    func mixWhite(_ amount: CGFloat) -> Color {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return Color(
            red: Double(r + (1 - r) * amount),
            green: Double(g + (1 - g) * amount),
            blue: Double(b + (1 - b) * amount)
        )
    }
}

enum GpFont {
    static func regular(_ size: CGFloat) -> Font { .custom("PlusJakartaSans-Regular", size: size) }
    static func medium(_ size: CGFloat) -> Font { .custom("PlusJakartaSans-Medium", size: size) }
    static func semibold(_ size: CGFloat) -> Font { .custom("PlusJakartaSans-SemiBold", size: size) }
    static func bold(_ size: CGFloat) -> Font { .custom("PlusJakartaSans-Bold", size: size) }
    static func extraBold(_ size: CGFloat) -> Font { .custom("PlusJakartaSans-ExtraBold", size: size) }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = GpPalette.resolve(mode: .dark, seed: .crimson, systemScheme: .dark)
}

extension EnvironmentValues {
    var gpPalette: GpPalette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// Clean borderless iOS HIG grouped surface card (no chunky outlines).
struct GpSurfaceModifier: ViewModifier {
    @Environment(\.gpPalette) private var p
    var cornerRadius: CGFloat = 16
    var elevated: Bool = false

    func body(content: Content) -> some View {
        content
            .background(elevated ? p.surfaceHigh : p.surface)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(color: p.isDark ? .clear : Color.black.opacity(0.04), radius: 8, y: 2)
    }
}

extension View {
    func gpCard(cornerRadius: CGFloat = 16, elevated: Bool = false) -> some View {
        modifier(GpSurfaceModifier(cornerRadius: cornerRadius, elevated: elevated))
    }
}

/// Clean tonal circular icon button — zero heavy border ring.
struct GpIconCircleButton: View {
    @Environment(\.gpPalette) private var p
    let icon: String
    var size: CGFloat = 36
    var tint: Color? = nil
    var background: Color? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundColor(tint ?? p.textPrimary)
                .frame(width: size, height: size)
                .background(background ?? p.surfaceHigh)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Clean compact pill chip — filled tonal background, never bordered chunky boxes.
struct GpPillChip: View {
    @Environment(\.gpPalette) private var p
    let title: String
    var icon: String? = nil
    var selected: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(title)
                    .font(GpFont.semibold(12.5))
                    .lineLimit(1)
            }
            .foregroundColor(selected ? p.onAccent : p.textPrimary)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(selected ? p.accent : p.surfaceHigh)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct GlobalPlayerLogoView: View {
    var size: CGFloat = 48

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Color(hex: 0x09090B))
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(hex: 0xF43F5E).opacity(0.32), .clear],
                        center: .center,
                        startRadius: 2,
                        endRadius: size * 0.48
                    )
                )
            Circle()
                .trim(from: 0.08, to: 0.88)
                .stroke(
                    AngularGradient(
                        colors: [Color(hex: 0xF43F5E), Color(hex: 0xFB923C), Color(hex: 0xF5B942), Color(hex: 0xF43F5E)],
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: max(2.5, size * 0.08), lineCap: .round)
                )
                .rotationEffect(.degrees(-50))
                .padding(size * 0.14)
            Image(systemName: "play.fill")
                .font(.system(size: size * 0.30, weight: .bold))
                .foregroundColor(.white)
                .offset(x: size * 0.028)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    }
}

struct BadgePill: View {
    let text: String
    var color: Color = Color(hex: 0xF43F5E)
    var textColor: Color = .white

    var body: some View {
        Text(text)
            .font(GpFont.bold(9.5))
            .foregroundColor(textColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.92))
            .clipShape(Capsule())
    }
}

struct EmptyStateView: View {
    @Environment(\.gpPalette) private var p
    let icon: String
    let title: String
    let subtitle: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(p.accent.opacity(0.14))
                    .frame(width: 68, height: 68)
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(p.accent)
            }
            Text(title)
                .font(GpFont.bold(18))
                .foregroundColor(p.textPrimary)
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(GpFont.regular(13.5))
                .foregroundColor(p.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            if actionTitle != nil || secondaryTitle != nil {
                HStack(spacing: 10) {
                    if let actionTitle, let action {
                        Button(action: action) {
                            Text(actionTitle)
                                .font(GpFont.semibold(13.5))
                                .foregroundColor(p.onAccent)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(p.accent)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    if let secondaryTitle, let secondaryAction {
                        Button(action: secondaryAction) {
                            Text(secondaryTitle)
                                .font(GpFont.semibold(13.5))
                                .foregroundColor(p.textPrimary)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(p.surfaceHigh)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }
}
