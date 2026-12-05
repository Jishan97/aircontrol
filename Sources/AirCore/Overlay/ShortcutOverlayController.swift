import AppKit
import Combine
import Foundation
import SwiftUI

/// Floating, non-activating macOS HUD showing large, Aim-Assist-friendly shortcut buttons
/// (Mission Control / all windows, App Exposé, Spaces, Switch App, Back, Desktop, Command Bar)
/// whenever AirControl pointer control is active.
@MainActor
public final class ShortcutOverlayController: ObservableObject {
    @Published public private(set) var isVisible = false
    @Published public var isCollapsed = false {
        didSet {
            resizePanelPreservingAnchor()
        }
    }
    @Published public private(set) var lastTriggeredAction: SystemShortcutAction?

    public var actions: [SystemShortcutAction]
    public var onTrigger: ((SystemShortcutAction) -> Void)?

    private var panel: NonActivatingShortcutPanel?
    private var hostingView: FirstMouseHostingView<ShortcutOverlayBarView>?
    private var flashClearTask: Task<Void, Never>?
    private var hasPositionedInitially = false

    public init(actions: [SystemShortcutAction] = SystemShortcutAction.allCases) {
        self.actions = actions
    }

    public func setVisible(_ visible: Bool) {
        if visible {
            show()
        } else {
            hide()
        }
    }

    public func show() {
        let overlayPanel = ensurePanel()
        if !hasPositionedInitially {
            positionTopCenter(panel: overlayPanel)
            hasPositionedInitially = true
        }
        if !isVisible {
            overlayPanel.orderFrontRegardless()
            isVisible = true
        }
    }

    public func hide() {
        guard isVisible else { return }
        isVisible = false
        panel?.orderOut(nil)
    }

    public func resetPosition() {
        guard let panel else { return }
        positionTopCenter(panel: panel)
    }

    fileprivate func trigger(_ action: SystemShortcutAction) {
        lastTriggeredAction = action
        flashClearTask?.cancel()
        flashClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            if self?.lastTriggeredAction == action {
                self?.lastTriggeredAction = nil
            }
        }
        onTrigger?(action)
    }

    private func ensurePanel() -> NonActivatingShortcutPanel {
        if let existing = panel {
            return existing
        }

        let rootView = ShortcutOverlayBarView(controller: self)
        let hosting = FirstMouseHostingView(rootView: rootView)
        let size = hosting.fittingSize

        let rect = NSRect(origin: .zero, size: size)
        let newPanel = NonActivatingShortcutPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.becomesKeyOnlyIfNeeded = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        newPanel.hasShadow = true
        newPanel.isMovableByWindowBackground = true
        newPanel.hidesOnDeactivate = false

        hosting.frame = rect
        newPanel.contentView = hosting

        self.hostingView = hosting
        self.panel = newPanel
        return newPanel
    }

    private func positionTopCenter(panel: NSPanel) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = hostingView?.fittingSize ?? panel.frame.size
        let x = visibleFrame.midX - size.width * 0.5
        let y = visibleFrame.maxY - size.height - 12
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    private func resizePanelPreservingAnchor() {
        guard let panel, let hosting = hostingView else { return }
        // Let SwiftUI update layout before measuring fittingSize.
        DispatchQueue.main.async {
            let newSize = hosting.fittingSize
            let oldFrame = panel.frame
            let newX = oldFrame.midX - newSize.width * 0.5
            let newY = oldFrame.maxY - newSize.height
            panel.setFrame(NSRect(x: newX, y: newY, width: newSize.width, height: newSize.height), display: true, animate: false)
        }
    }
}

/// Non-activating panel so clicking shortcut buttons never steals keyboard focus from the active app.
private final class NonActivatingShortcutPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Ensures SwiftUI buttons inside a non-activating panel trigger on the very first click.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

private struct ShortcutOverlayBarView: View {
    @ObservedObject var controller: ShortcutOverlayController

    var body: some View {
        Group {
            if controller.isCollapsed {
                collapsedPill
            } else {
                expandedDock
            }
        }
        .padding(4)
    }

    private var collapsedPill: some View {
        Button {
            controller.isCollapsed = false
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.3.group")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.cyan)
                Text("Shortcuts")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help("Expand AirControl Shortcut Overlay")
    }

    private var expandedDock: some View {
        HStack(spacing: 6) {
            // Subtle drag handle on the left edge
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary.opacity(0.75))
                .frame(width: 14, height: 48)
                .help("Drag to reposition Shortcut Overlay")

            ForEach(controller.actions) { action in
                ShortcutOverlayButton(
                    action: action,
                    isTriggered: controller.lastTriggeredAction == action
                ) {
                    controller.trigger(action)
                }
            }

            Divider()
                .frame(height: 36)
                .padding(.horizontal, 2)

            Button {
                controller.isCollapsed = true
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 12, weight: .bold))
                    Text("Hide")
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                }
                .foregroundStyle(.secondary)
                .frame(width: 38, height: 50)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Collapse Shortcut Overlay into a compact pill")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
        )
    }
}

private struct ShortcutOverlayButton: View {
    let action: SystemShortcutAction
    let isTriggered: Bool
    let onTap: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 3) {
                Image(systemName: action.symbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(action.title)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(action.shortcutHint)
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 60, height: 52)
            .background(backgroundFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isTriggered || isHovered ? 1.4 : 0.8)
            )
            .scaleEffect(isTriggered ? 0.94 : 1.0)
            .animation(.easeOut(duration: 0.10), value: isTriggered)
            .animation(.easeOut(duration: 0.10), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(action.helpText)
    }

    private var iconColor: Color {
        if isTriggered { return .green }
        if action == .missionControl { return .cyan }
        if action == .dictationFn { return .orange }
        if action == .commandBar { return .indigo }
        return .primary
    }

    private var backgroundFill: Color {
        if isTriggered {
            return Color.green.opacity(0.28)
        }
        if isHovered {
            return Color.cyan.opacity(0.18)
        }
        return Color.white.opacity(0.08)
    }

    private var borderColor: Color {
        if isTriggered {
            return Color.green.opacity(0.85)
        }
        if isHovered {
            return Color.cyan.opacity(0.65)
        }
        return Color.white.opacity(0.12)
    }
}
