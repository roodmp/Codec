import SwiftUI
import Cocoa

// MARK: - Color hex init

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(.sRGB,
                  red: Double(r) / 255,
                  green: Double(g) / 255,
                  blue: Double(b) / 255,
                  opacity: Double(a) / 255)
    }
}

// MARK: - Design tokens

enum DS {
    // Accent gradient (green → blue) — kept as the app's signature
    static let accent = LinearGradient(
        colors: [Color(hex: "6EE7B7"), Color(hex: "3B82F6")],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )

    // Semantic text — system adaptive (works in light + dark)
    static let textPrimary   = Color.primary
    static let textSecondary = Color.secondary
    static let textTertiary  = Color.secondary.opacity(0.6)

    // Semantic accent colors
    static let accentGreen   = Color(hex: "6EE7B7")
    static let accentBlue    = Color(hex: "3B82F6")
    static let danger        = Color(hex: "EF4444")
    static let warning       = Color(hex: "F59E0B")
    static let meetingGreen  = Color(hex: "22C55E")

    // Corner radii — macOS 26 uses more generous curves
    static let radiusSm: CGFloat  = 8
    static let radiusMd: CGFloat  = 12
    static let radiusLg: CGFloat  = 16
    static let radiusXL: CGFloat  = 20
}

// MARK: - Glass card modifier (macOS 26 liquid glass)

struct GlassCard: ViewModifier {
    var cornerRadius: CGFloat = DS.radiusMd
    var padding: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .glassEffect(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension View {
    func glassCard(radius: CGFloat = DS.radiusMd, padding: CGFloat = 0) -> some View {
        modifier(GlassCard(cornerRadius: radius, padding: padding))
    }
}

// MARK: - Glass pill modifier (for dictation overlay)

struct GlassPill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .glassEffect(in: Capsule())
    }
}

extension View {
    func glassPill() -> some View {
        modifier(GlassPill())
    }
}

// MARK: - Pointer cursor on hover

extension View {
    /// Changes cursor to pointing hand on hover. Use on any tappable element.
    func handCursor() -> some View {
        onHover { hovering in
            if hovering { NSCursor.pointingHand.push() }
            else { NSCursor.pop() }
        }
    }
}

// MARK: - Transparent hosting view
// NSHostingView renders a background even with layer.backgroundColor = .clear
// because isOpaque defaults to true. Subclassing is the only reliable fix.

final class TransparentHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wantsLayer = true
        layer?.backgroundColor = .clear
        layer?.isOpaque = false
    }
}

// MARK: - Pulsing dot

struct PulsingDot: View {
    var color: Color = .red
    @State private var pulsing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.3))
                .scaleEffect(pulsing ? 1.8 : 1.0)
                .opacity(pulsing ? 0 : 1)
                .animation(.easeOut(duration: 1.0).repeatForever(autoreverses: false),
                           value: pulsing)
            Circle()
                .fill(color)
        }
        .onAppear { pulsing = true }
    }
}
