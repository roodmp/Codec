import Cocoa
import SwiftUI

// MARK: - Meeting Prompt Panel

final class MeetingPromptPanel: NSPanel {

    var onRecord: (() -> Void)?
    var onSkip: (() -> Void)?

    private var frameObserver: NSObjectProtocol?

    init(appName: String) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        let view = MeetingPromptView(
            appName: appName,
            onRecord: { [weak self] in self?.onRecord?() },
            onSkip: { [weak self] in self?.onSkip?() }
        )
        let hosting = TransparentHostingView(rootView: view)
        self.contentView = hosting

        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        self.isMovableByWindowBackground = false
        self.ignoresMouseEvents = false
        self.becomesKeyOnlyIfNeeded = true

        hosting.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: hosting,
            queue: .main
        ) { [weak self] _ in
            self?.reposition()
        }

        reposition()
    }

    deinit {
        if let obs = frameObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show() {
        alphaValue = 0
        orderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.animator().alphaValue = 1
        }
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup({ [weak self] ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self?.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.orderOut(nil)
        })
    }

    private func reposition() {
        guard let screen = NSScreen.main else { return }
        let screenFrame = screen.visibleFrame
        let size = self.frame.size
        let x = screenFrame.maxX - max(size.width, 200) - 20
        let y = screenFrame.maxY - max(size.height, 40) - 20
        self.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

// MARK: - SwiftUI Prompt View

private struct MeetingPromptView: View {
    let appName: String
    let onRecord: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PulsingDot(color: DS.meetingGreen)
                    .frame(width: 10, height: 10)

                Text("Meeting detected · \(appName)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.85))
            }

            HStack(spacing: 8) {
                Spacer()

                Button(action: onSkip) {
                    Text("Skip")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .handCursor()

                Button(action: onRecord) {
                    Text("Start Recording")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(DS.meetingGreen)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .handCursor()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassCard(radius: DS.radiusMd)
        .fixedSize()
        .contentShape(RoundedRectangle(cornerRadius: DS.radiusMd))
    }
}
