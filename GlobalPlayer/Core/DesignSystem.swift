import SwiftUI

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
    let textPrimary: Color
    let textSecondary: Color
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
            return GpPalette(
                isDark: true,
                isAmoled: amoled,
                accent: accent,
                onAccent: onAccent,
                background: amoled ? .black : Color(hex: seed.backgroundHex),
                surface: amoled ? Color(hex: 0x0B0B0E) : Color(hex: seed.cardHex),
                surfaceHigh: amoled ? Color(hex: 0x16161B) : Color(hex: seed.cardHex).opacity(0.95).mixWhite(0.06),
                textPrimary: Color(hex: 0xF5F5F7),
                textSecondary: Color(hex: 0xA1A1AA),
                hairline: Color.white.opacity(0.11)
            )
        } else {
            return GpPalette(
                isDark: false,
                isAmoled: false,
                accent: accent,
                onAccent: onAccent,
                background: Color(hex: 0xFAFAFB),
                surface: .white,
                surfaceHigh: Color(hex: 0xF1F1F4),
                textPrimary: Color(hex: 0x111113),
                textSecondary: Color(hex: 0x52525B),
                hairline: Color.black.opacity(0.08)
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

struct GlobalPlayerLogoView: View {
    var size: CGFloat = 48

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(hex: 0xF43F5E).opacity(0.28), Color(hex: 0x09090B)],
                        center: .center,
                        startRadius: 2,
                        endRadius: size * 0.55
                    )
                )
            Circle()
                .trim(from: 0.08, to: 0.88)
                .stroke(
                    AngularGradient(
                        colors: [Color(hex: 0xF43F5E), Color(hex: 0xFB923C), Color(hex: 0xF5B942), Color(hex: 0xF43F5E)],
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: max(2.5, size * 0.085), lineCap: .round)
                )
                .rotationEffect(.degrees(-50))
                .padding(size * 0.1)
            Image(systemName: "play.fill")
                .font(.system(size: size * 0.34, weight: .bold))
                .foregroundColor(.white)
                .offset(x: size * 0.03)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    }
}

struct BadgePill: View {
    let text: String
    var color: Color = Color(hex: 0xF43F5E)

    var body: some View {
        Text(text)
            .font(GpFont.bold(9.5))
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.9))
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

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(p.accent.opacity(0.14))
                    .frame(width: 72, height: 72)
                Image(systemName: icon)
                    .font(.system(size: 28, weight: .semibold))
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
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(GpFont.semibold(14))
                        .foregroundColor(p.onAccent)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(p.accent)
                        .clipShape(Capsule())
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 48)
    }
}
