import Cocoa
import SwiftUI

// MARK: - Transparent hosting view
// NSHostingView renders a background even with layer.backgroundColor = .clear
// because isOpaque defaults to true. Subclassing is the only reliable fix.
private final class TransparentHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wantsLayer = true
        layer?.backgroundColor = .clear
        layer?.isOpaque = false
    }
}

// MARK: - Overlay position

enum OverlayPosition: String, CaseIterable {
    case topLeft, topCenter, topRight
    case bottomLeft, bottomCenter, bottomRight
}

/// A small floating glass pill.
/// Uses NSPanel with .nonactivatingPanel so clicks never steal key focus
/// from whatever app the user is typing in.
final class DictationOverlayWindow: NSPanel {

    init(service: DictationService) {
        let hosting = TransparentHostingView(
            rootView: DictationOverlayView(service: service)
        )

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.contentView = hosting
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        self.isMovableByWindowBackground = false
        self.ignoresMouseEvents = false
        self.becomesKeyOnlyIfNeeded = true

        reposition()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(state: DictationService.State) {
        switch state {
        case .recording, .transcribing, .done:
            reposition()
            if !isVisible {
                alphaValue = 0
                orderFrontRegardless()
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                self.animator().alphaValue = 1
            }
        case .idle:
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                self.animator().alphaValue = 0
            }, completionHandler: { self.orderOut(nil) })
        case .error:
            reposition()
            alphaValue = 1
            orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    self?.animator().alphaValue = 0
                }, completionHandler: { self?.orderOut(nil) })
            }
        }
    }

    private func reposition() {
        guard let screen = NSScreen.main else { return }
        let f = screen.visibleFrame
        let pos = OverlayPosition(rawValue:
            UserDefaults.standard.string(forKey: "overlayPosition") ?? "topCenter"
        ) ?? .topCenter
        let margin: CGFloat = 14

        DispatchQueue.main.async {
            let w = self.frame.width, h = self.frame.height
            let x: CGFloat, y: CGFloat
            switch pos {
            case .topLeft:      x = f.minX + margin;    y = f.maxY - h - margin
            case .topCenter:    x = f.midX - w / 2;     y = f.maxY - h - margin
            case .topRight:     x = f.maxX - w - margin; y = f.maxY - h - margin
            case .bottomLeft:   x = f.minX + margin;    y = f.minY + margin
            case .bottomCenter: x = f.midX - w / 2;     y = f.minY + margin
            case .bottomRight:  x = f.maxX - w - margin; y = f.minY + margin
            }
            self.setFrameOrigin(NSPoint(x: x, y: y))
        }
    }
}

// MARK: - SwiftUI pill

struct DictationOverlayView: View {
    @ObservedObject var service: DictationService
    @State private var hovering = false

    var body: some View {
        pill
            .fixedSize()
            .onHover { over in
                hovering = over
                if case .recording = service.state {
                    if over { NSCursor.pointingHand.push() }
                    else    { NSCursor.pop() }
                }
            }
            .onTapGesture {
                if case .recording = service.state { service.toggle() }
            }
    }

    private var pill: some View {
        HStack(spacing: 8) {
            leadingContent
            trailingLabel
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contentShape(Capsule())
        .glassPill()
        .animation(.easeInOut(duration: 0.12), value: hovering)
    }

    // MARK: - Leading

    @ViewBuilder
    private var leadingContent: some View {
        switch service.state {
        case .recording:
            ZStack {
                if hovering {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.red)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                } else {
                    RecordingDot()
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .animation(.easeInOut(duration: 0.12), value: hovering)
            .frame(width: 10, height: 10)
        case .transcribing:
            BouncingDotsView()
        case .error:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(.red)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(.green)
        case .idle:
            EmptyView()
        }
    }

    // MARK: - Trailing

    @ViewBuilder
    private var trailingLabel: some View {
        switch service.state {
        case .recording:
            LiveWaveformView(level: service.audioLevel)
                .frame(width: 44, height: 14)
        case .transcribing:
            Text("Transcribing…")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color.primary.opacity(0.85))
        case .error(let msg):
            Text(msg)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color.primary.opacity(0.85))
                .lineLimit(1)
        case .done:
            Text("Copied to clipboard")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color.primary.opacity(0.85))
        case .idle:
            EmptyView()
        }
    }
}

// MARK: - Pulsing record dot

struct RecordingDot: View {
    @State private var pulsing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.red.opacity(0.3))
                .scaleEffect(pulsing ? 1.8 : 1.0)
                .opacity(pulsing ? 0 : 1)
                .animation(.easeOut(duration: 1.0).repeatForever(autoreverses: false),
                           value: pulsing)
            Circle()
                .fill(Color.red)
        }
        .onAppear { pulsing = true }
    }
}

// MARK: - Live waveform bars

struct LiveWaveformView: View {
    let level: Float

    private let barCount = 12
    @State private var bars: [Float] = Array(repeating: 0.08, count: 12)

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<barCount, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(barColor(index: i))
                    .frame(width: 2.5, height: barHeight(bars[i]))
                    .animation(.spring(response: 0.11, dampingFraction: 0.65), value: bars[i])
            }
        }
        .onChange(of: level) { _, newLevel in tick(level: newLevel) }
    }

    private func tick(level: Float) {
        var next = bars
        next.removeFirst()
        let base = max(0.08, level)
        let jitter = Float.random(in: 0.55...1.0)
        let neighbor = (bars.last ?? 0.08) * 0.25
        next.append(base * jitter + neighbor)
        bars = next
    }

    private func barHeight(_ v: Float) -> CGFloat { CGFloat(max(2.5, v * 16)) }

    private func barColor(index: Int) -> Color {
        let center = Float(barCount - 1) / 2
        let dist = abs(Float(index) - center) / center
        return Color.red.opacity(Double(1.0 - dist * 0.45))
    }
}

// MARK: - Bouncing dots

struct BouncingDotsView: View {
    @State private var phase = 0
    private let timer = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(DS.accentBlue.opacity(phase == i ? 1.0 : 0.3))
                    .frame(width: 5, height: 5)
                    .offset(y: phase == i ? -4 : 0)
                    .animation(.easeInOut(duration: 0.35), value: phase)
            }
        }
        .onReceive(timer) { _ in phase = (phase + 1) % 3 }
    }
}
