import AppKit
import Combine
import CoreGraphics
import Foundation
import SwiftUI

/// Click-through translucent outline drawn around the clickable macOS UI control currently
/// under the cursor so the user sees exactly what a pinch click will hit.
@MainActor
public final class TargetHighlightOverlayController: ObservableObject {
    @Published public private(set) var targetLabel: String = ""
    @Published public private(set) var isVisible = false

    private var window: NSPanel?
    private let padding: CGFloat = 6
    private let labelBandHeight: CGFloat = 24
    private var lastFrame: CGRect?

    public init() {}

    public func update(highlight: TargetElementHighlight?, enabled: Bool) {
        guard enabled, let highlight else {
            hide()
            return
        }

        if targetLabel != highlight.label {
            targetLabel = highlight.label
        }

        let panel = ensureWindow()
        let primaryHeight = NSScreen.screens.first?.frame.height ?? CursorMapper.mainDisplayBounds().height

        let cgRect = highlight.frame
        let appKitRect = NSRect(
            x: cgRect.origin.x - padding,
            y: primaryHeight - (cgRect.origin.y + cgRect.height) - padding,
            width: cgRect.width + padding * 2,
            height: cgRect.height + padding * 2 + (highlight.label.isEmpty ? 0 : labelBandHeight)
        )

        if lastFrame != appKitRect {
            panel.setFrame(appKitRect, display: true)
            panel.contentView?.frame = NSRect(origin: .zero, size: appKitRect.size)
            lastFrame = appKitRect
        }

        if !isVisible {
            panel.orderFrontRegardless()
            AccessibilityContextReader.registerClickThroughOverlay(windowNumber: panel.windowNumber)
            isVisible = true
        }
    }

    public func hide() {
        guard isVisible else { return }
        lastFrame = nil
        if !targetLabel.isEmpty { targetLabel = "" }
        isVisible = false
        window?.orderOut(nil)
    }

    private func ensureWindow() -> NSPanel {
        if let existing = window {
            return existing
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 48),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false

        let hosting = NSHostingView(rootView: TargetHighlightView(controller: self, padding: padding, labelBandHeight: labelBandHeight))
        panel.contentView = hosting
        self.window = panel
        return panel
    }
}

private struct TargetHighlightView: View {
    @ObservedObject var controller: TargetHighlightOverlayController
    let padding: CGFloat
    let labelBandHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !controller.targetLabel.isEmpty {
                Text(controller.targetLabel)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color(red: 0.10, green: 0.10, blue: 0.11).opacity(0.86), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                    )
                    .frame(height: labelBandHeight - 4, alignment: .bottomLeading)
            }

            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.26), lineWidth: 2.2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.82), lineWidth: 1.25)
                )
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }
}
