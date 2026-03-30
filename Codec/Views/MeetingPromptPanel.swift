import Cocoa
import SwiftUI

// MARK: - Transparent hosting view (same pattern as DictationOverlayWindow)

private final class TransparentHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wantsLayer = true
        layer?.backgroundColor = .clear
        layer?.isOpaque = false
    }
}

// MARK: - Meeting Prompt Panel

final class MeetingPromptPanel: NSPanel {

    var onRecord: (() -> Void)?
    var onSkip: (() -> Void)?

    init(appName: String) {
        let hosting = TransparentHostingView(
            rootView: MeetingPromptView(
                appName: appName,
                onRecord: { },
                onSkip: { }
            )
        )

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        // Wire callbacks after super.init
        let view = MeetingPromptView(
            appName: appName,
            onRecord: { [weak self] in self?.onRecord?() },
            onSkip: { [weak self] in self?.onSkip?() }
        )
        let finalHosting = TransparentHostingView(rootView: view)
        self.contentView = finalHosting

        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        self.isMovableByWindowBackground = true
        self.becomesKeyOnlyIfNeeded = true

        reposition()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show() {
        alphaValue = 0
        orderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.animator().alphaValue = 1
        }
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            self.animator().alphaValue = 0
        }, completionHandler: {
            self.orderOut(nil)
        })
    }

    private func reposition() {
        guard let screen = NSScreen.main else { return }
        let screenFrame = screen.visibleFrame
        let size = self.frame.size
        let x = screenFrame.maxX - max(size.width, 320) - 20
        let y = screenFrame.maxY - max(size.height, 120) - 20
        self.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

// MARK: - SwiftUI Prompt View

private struct MeetingPromptView: View {
    let appName: String
    let onRecord: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(DS.meetingGreen)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Codec")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DS.textTertiary)
                    Text("Meeting Detected")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DS.textPrimary)
                }
            }

            // Body
            Text("\(appName) call detected — start recording?")
                .font(.system(size: 13))
                .foregroundStyle(DS.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            // Buttons
            HStack(spacing: 8) {
                Spacer()

                Button(action: onSkip) {
                    Text("Skip")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DS.textSecondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: DS.radiusSm, style: .continuous)
                                .fill(DS.textPrimary.opacity(0.08))
                        )
                }
                .buttonStyle(.plain)
                .handCursor()

                Button(action: onRecord) {
                    Text("Start Recording")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: DS.radiusSm, style: .continuous)
                                .fill(DS.meetingGreen)
                        )
                }
                .buttonStyle(.plain)
                .handCursor()
            }
        }
        .padding(16)
        .frame(width: 300)
        .glassCard(radius: DS.radiusMd)
    }
}
