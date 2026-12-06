import AppKit
import Combine
import CoreGraphics
import Foundation
import SwiftUI

/// Restrained industrial-design color & geometry tokens for AirControl (Dieter Rams × macOS 26 Liquid Glass).
/// Strictly avoids neon gradients and visual clutter: neutral graphite/alabaster + one Signal Vermilion accent.
public enum AirDesign {
    /// International Signal Vermilion (`#E85D2A`) — reserved strictly for active state pips, selected radial slice, and dictation.
    public static let signal = Color(red: 0.91, green: 0.36, blue: 0.16)
    /// Quiet sage (`#32A86C`) — used sparingly for permission granted and subtle click confirmation.
    public static let confirm = Color(red: 0.20, green: 0.66, blue: 0.42)
    /// Warm architectural graphite for the Hand Stage viewport (no cold blue-tinted dark mode).
    public static let stageBackground = Color(red: 0.085, green: 0.086, blue: 0.092)
    public static let stageSurface = Color(red: 0.125, green: 0.127, blue: 0.135)
    public static let hairline = Color.primary.opacity(0.11)
}

/// Pure, unit-testable polar geometry for the 8-slice Kinetic Radial Wheel.
public enum RadialWheelGeometry {
    /// Ordered clockwise starting at 12 o'clock (-90°).
    public static let defaultActions: [SystemShortcutAction] = [
        .missionControl, // 12:00 — All Windows (3-finger up)
        .dictationFn,    // 1:30  — Dictate (fn ×2)
        .nextSpace,      // 3:00  — Next Space
        .switchLastApp,  // 4:30  — Switch Last App
        FeatureFlags.commandBar ? .commandBar : .appExpose, // 6:00 — Command Bar (when enabled) / App windows
        .showDesktop,    // 7:30  — Show Desktop
        .previousSpace,  // 9:00  — Previous Space
        .navigateBack,   // 10:30 — Navigate Back
    ]

    /// Maps a screen-space cursor `point` relative to `center` (CoreGraphics top-left coordinates)
    /// to the highlighted slice index, or `nil` when inside the neutral `cancelRadius`.
    public static func sliceIndex(
        for point: CGPoint,
        center: CGPoint,
        count: Int,
        cancelRadius: CGFloat = 34
    ) -> Int? {
        guard count > 0 else { return nil }
        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        let dist = hypot(dx, dy)
        guard dist >= Double(cancelRadius) else { return nil }

        // Angle clockwise from 12 o'clock (top = -pi/2 in screen coords where +y is down).
        var angle = atan2(dy, dx) + Double.pi / 2.0
        if angle < 0 { angle += 2.0 * Double.pi }

        let sector = (2.0 * Double.pi) / Double(count)
        let shifted = (angle + sector * 0.5).truncatingRemainder(dividingBy: 2.0 * Double.pi)
        return Int(floor(shifted / sector)) % count
    }

    /// Center position of slice `index` along a circle of `radius` inside a square canvas of `diameter`.
    public static func slicePosition(index: Int, count: Int, radius: CGFloat, diameter: CGFloat) -> CGPoint {
        let sector = (2.0 * Double.pi) / Double(max(count, 1))
        let angle = -Double.pi / 2.0 + Double(index) * sector
        let c = Double(diameter) * 0.5
        return CGPoint(
            x: c + cos(angle) * Double(radius),
            y: c + sin(angle) * Double(radius)
        )
    }
}

/// Manages both the minimalist 36 px Liquid Glass **Anchor Orb** and the zero-travel **Kinetic Radial Wheel**.
/// - Hold pinky (`0.34 s`) anywhere on screen → wheel blooms around cursor, glide 2 cm to pick a slice, lift pinky to fire.
/// - Or hover/click the quiet top-center Anchor Orb → wheel blooms in interactive click mode.
/// Slice highlight lives in its own tiny observable so aiming at slices re-renders only the
/// wheel, never the always-visible Liquid Glass orb.
@MainActor
final class RadialWheelSelection: ObservableObject {
    @Published var highlightedIndex: Int?
}

@MainActor
public final class RadialShortcutWheelController: ObservableObject {
    @Published public private(set) var isOrbVisible = false
    @Published public private(set) var isWheelVisible = false
    @Published public private(set) var isOrbHovered = false
    @Published public var isLocked = false
    let selection = RadialWheelSelection()
    public var highlightedIndex: Int? {
        get { selection.highlightedIndex }
        set { if selection.highlightedIndex != newValue { selection.highlightedIndex = newValue } }
    }
    /// Not observed by any view: plain storage so firing an action doesn't re-render the panels.
    public private(set) var lastTriggeredAction: SystemShortcutAction?

    public let actions: [SystemShortcutAction]
    public var onTrigger: ((SystemShortcutAction) -> Void)?
    public var onRequestUnlock: (() -> Void)?

    private let wheelDiameter: CGFloat = 286
    private let orbSize: CGFloat = 44
    private let cancelRadius: CGFloat = 34

    private var orbPanel: RadialNonActivatingPanel?
    private var wheelPanel: RadialNonActivatingPanel?
    private var wheelCenterCG: CGPoint = .zero
    private var hasPositionedOrb = false
    private var hoverOpenTask: Task<Void, Never>?
    private var flashTask: Task<Void, Never>?
    private var outsideClickMonitor: Any?

    public init(actions: [SystemShortcutAction] = RadialWheelGeometry.defaultActions) {
        self.actions = actions
    }

    public func setOrbVisible(_ visible: Bool) {
        if visible {
            showOrb()
        } else {
            hideOrb()
            closeWheel()
        }
    }

    public func showOrb() {
        let panel = ensureOrbPanel()
        if !hasPositionedOrb {
            positionOrbTopCenter(panel: panel)
            hasPositionedOrb = true
        }
        if !isOrbVisible {
            panel.orderFrontRegardless()
            isOrbVisible = true
        }
    }

    public func hideOrb() {
        hoverOpenTask?.cancel()
        hoverOpenTask = nil
        isOrbHovered = false
        guard isOrbVisible else { return }
        isOrbVisible = false
        orbPanel?.orderOut(nil)
    }

    public func resetOrbPosition() {
        guard let panel = orbPanel else { return }
        positionOrbTopCenter(panel: panel)
    }

    /// Blooms the Kinetic Radial Wheel centered on `cgPoint` (clamped safely inside the active display).
    public func openWheel(at cgPoint: CGPoint, interactiveClickMode: Bool = false) {
        let panel = ensureWheelPanel()
        // Open on whichever display the pointer is on.
        let bounds = CursorMapper.activeDisplayRects().first { $0.contains(cgPoint) } ?? CursorMapper.mainDisplayBounds()
        let margin = wheelDiameter * 0.5 + 14
        let clampedCenter = CGPoint(
            x: min(max(cgPoint.x, bounds.minX + margin), bounds.maxX - margin),
            y: min(max(cgPoint.y, bounds.minY + margin), bounds.maxY - margin)
        )
        wheelCenterCG = clampedCenter
        highlightedIndex = nil

        let primaryHeight = NSScreen.screens.first?.frame.height ?? bounds.height
        let appKitOrigin = NSPoint(
            x: clampedCenter.x - wheelDiameter * 0.5,
            y: (primaryHeight - clampedCenter.y) - wheelDiameter * 0.5
        )
        // Hand-driven wheel: selection comes from the hand only. Letting the synthetic cursor
        // also hover the slices makes two sources fight over the highlight every frame.
        panel.ignoresMouseEvents = !interactiveClickMode
        panel.setFrameOrigin(appKitOrigin)
        panel.orderFrontRegardless()
        isWheelVisible = true

        if interactiveClickMode {
            installOutsideClickMonitor()
        } else {
            removeOutsideClickMonitor()
        }
    }

    /// Where the open wheel is actually drawn (shifted inward when opened near a screen edge).
    public var wheelCenter: CGPoint { wheelCenterCG }

    /// Builds the wheel window and renders it once off-screen so the first open doesn't hitch.
    public func prewarm() {
        guard wheelPanel == nil else { return }
        let panel = ensureWheelPanel()
        panel.alphaValue = 0
        panel.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    /// Updates highlighted slice from a screen-space cursor position (CoreGraphics top-left coordinates).
    public func updateSelection(at cgPoint: CGPoint) {
        guard isWheelVisible else { return }
        let index = RadialWheelGeometry.sliceIndex(
            for: cgPoint,
            center: wheelCenterCG,
            count: actions.count,
            cancelRadius: cancelRadius
        )
        highlightedIndex = index // setter skips unchanged values
    }

    /// Commits whichever slice is currently highlighted (or cancels silently if in center dead-zone).
    public func commitSelection(at cgPoint: CGPoint? = nil) {
        guard isWheelVisible else { return }
        if let cgPoint {
            updateSelection(at: cgPoint)
        }
        let chosen = highlightedIndex.flatMap { idx in
            actions.indices.contains(idx) ? actions[idx] : nil
        }
        closeWheel()
        if let chosen {
            fire(chosen)
        }
    }

    public func closeWheel() {
        removeOutsideClickMonitor()
        highlightedIndex = nil
        guard isWheelVisible else { return }
        isWheelVisible = false
        wheelPanel?.orderOut(nil)
    }

    fileprivate func openWheelFromOrb() {
        guard let panel = orbPanel else {
            openWheel(at: CursorController.currentMouseLocationCG(), interactiveClickMode: true)
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? CursorMapper.mainDisplayBounds().height
        let f = panel.frame
        let orbCenterCG = CGPoint(x: f.midX, y: primaryHeight - f.midY)
        openWheel(at: CGPoint(x: orbCenterCG.x, y: orbCenterCG.y + 110), interactiveClickMode: true)
    }

    fileprivate func handleOrbHoverChanged(_ hovering: Bool) {
        isOrbHovered = hovering
        hoverOpenTask?.cancel()
        hoverOpenTask = nil
        guard hovering, !isWheelVisible, !isLocked else { return }
        hoverOpenTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled, let self, self.isOrbHovered, !self.isWheelVisible, !self.isLocked else { return }
            self.openWheelFromOrb()
        }
    }

    fileprivate func setHoveredSlice(_ index: Int?) {
        highlightedIndex = index
    }

    fileprivate func tapSlice(_ index: Int) {
        guard actions.indices.contains(index) else { return }
        let chosen = actions[index]
        closeWheel()
        fire(chosen)
    }

    private func fire(_ action: SystemShortcutAction) {
        lastTriggeredAction = action
        flashTask?.cancel()
        flashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled else { return }
            if self?.lastTriggeredAction == action {
                self?.lastTriggeredAction = nil
            }
        }
        onTrigger?(action)
    }

    private func ensureOrbPanel() -> RadialNonActivatingPanel {
        if let existing = orbPanel { return existing }
        let rect = NSRect(x: 0, y: 0, width: orbSize, height: orbSize)
        let panel = RadialNonActivatingPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // Shadow of a transparent window is recomputed from its alpha whenever content changes.
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false

        let hosting = RadialFirstMouseHostingView(rootView: AnchorOrbView(controller: self))
        hosting.frame = rect
        panel.contentView = hosting
        self.orbPanel = panel
        return panel
    }

    private func ensureWheelPanel() -> RadialNonActivatingPanel {
        if let existing = wheelPanel { return existing }
        let rect = NSRect(x: 0, y: 0, width: wheelDiameter, height: wheelDiameter)
        let panel = RadialNonActivatingPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false

        let hosting = RadialFirstMouseHostingView(rootView: KineticRadialWheelView(controller: self, selection: selection, diameter: wheelDiameter))
        hosting.frame = rect
        panel.setContentSize(rect.size)
        panel.contentView = hosting
        self.wheelPanel = panel
        return panel
    }

    private func positionOrbTopCenter(panel: NSPanel) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = visibleFrame.midX - orbSize * 0.5
        let y = visibleFrame.maxY - orbSize - 10
        panel.setFrame(NSRect(x: x, y: y, width: orbSize, height: orbSize), display: true)
    }

    private var outsideClickLocalMonitor: Any?
    private var lastOutsideDismissUptime: TimeInterval = -1

    /// True right after a click outside closed the wheel. A button that toggles the wheel and was
    /// pressed by that same click should then stay closed instead of reopening it.
    public var wasJustDismissedByOutsideClick: Bool {
        lastOutsideDismissUptime >= 0 && ProcessInfo.processInfo.systemUptime - lastOutsideDismissUptime < 0.35
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        // Clicks in AirControl's own windows don't reach a global monitor.
        outsideClickLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                // The orb's own × button closes the wheel itself; don't close here and let it reopen.
                if let self, self.isWheelVisible, event.window !== self.wheelPanel, event.window !== self.orbPanel {
                    self.closeWheel()
                    self.lastOutsideDismissUptime = ProcessInfo.processInfo.systemUptime
                }
            }
            return event
        }
        // Installed synchronously: a deferred install could land after `closeWheel()` and leak a
        // global monitor that is never removed.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isWheelVisible, let panel = self.wheelPanel else { return }
                if !panel.frame.contains(NSEvent.mouseLocation) {
                    self.closeWheel()
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        if let monitor = outsideClickLocalMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickLocalMonitor = nil
        }
    }
}

private final class RadialNonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class RadialFirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Whisper-quiet 36 px macOS 26 Liquid Glass Anchor Orb.
private struct AnchorOrbView: View {
    @ObservedObject var controller: RadialShortcutWheelController

    var body: some View {
        Button {
            if controller.isLocked {
                controller.onRequestUnlock?()
            } else if controller.isWheelVisible {
                controller.closeWheel()
            } else {
                controller.openWheelFromOrb()
            }
        } label: {
            ZStack {
                Circle()
                    .fill(Color.clear)
                    .frame(width: 36, height: 36)
                    .glassEffect(.regular.interactive(), in: .circle)

                Image(systemName: controller.isLocked ? "lock.fill" : (controller.isWheelVisible ? "xmark" : "circle.grid.2x2"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(controller.isLocked ? .secondary : .primary)

                if !controller.isLocked {
                    Circle()
                        .fill(AirDesign.signal)
                        .frame(width: 5, height: 5)
                        .offset(x: 11, y: -11)
                }
            }
            .frame(width: 44, height: 44)
            .scaleEffect(controller.isOrbHovered ? 1.06 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: controller.isOrbHovered)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: controller.isWheelVisible)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: controller.isLocked)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            controller.handleOrbHoverChanged(hovering)
        }
        .help(controller.isLocked
              ? "AirControl Locked — hold closed fist (~0.8 s) or click here to resume"
              : "AirControl Radial Wheel — pinch 👌 anywhere, hover, or click")
    }
}

/// Native macOS 26 Liquid Glass Kinetic Radial Wheel (monochrome optical glass + single Signal Vermilion accent).
private struct KineticRadialWheelView: View {
    let controller: RadialShortcutWheelController
    let selection: RadialWheelSelection
    let diameter: CGFloat

    var body: some View {
        ZStack {
            // Outer optical Liquid Glass disc. Deliberately outside the view that observes the
            // selection, so aiming at slices never re-evaluates the glass.
            Circle()
                .fill(Color.clear)
                .frame(width: diameter - 16, height: diameter - 16)
                .glassEffect(.regular, in: .circle)
                .overlay(
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                )
            RadialWheelContentView(controller: controller, selection: selection, diameter: diameter)
        }
        .frame(width: diameter, height: diameter)
    }
}

/// Slices, wedge highlight and hub: the only part of the wheel that changes while aiming.
private struct RadialWheelContentView: View {
    let controller: RadialShortcutWheelController
    @ObservedObject var selection: RadialWheelSelection
    let diameter: CGFloat

    private let nodeOrbitRadius: CGFloat = 94

    var body: some View {
        ZStack {

            // Hairline radial sector dividers & active wedge highlight
            Canvas { context, size in
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                let innerR: CGFloat = 36
                let outerR: CGFloat = (diameter - 18) * 0.5
                let count = max(controller.actions.count, 1)
                let sector = (2.0 * Double.pi) / Double(count)

                // Draw active wedge first with restrained translucent optical lift + hairline vermilion rim arc
                if let active = selection.highlightedIndex, active < count {
                    let startAngle = -Double.pi / 2.0 + (Double(active) - 0.5) * sector
                    let endAngle = startAngle + sector
                    var wedge = Path()
                    wedge.addArc(center: center, radius: outerR - 2, startAngle: .radians(startAngle), endAngle: .radians(endAngle), clockwise: false)
                    wedge.addArc(center: center, radius: innerR + 1, startAngle: .radians(endAngle), endAngle: .radians(startAngle), clockwise: true)
                    wedge.closeSubpath()
                    context.fill(wedge, with: .color(Color.primary.opacity(0.11)))

                    var accentArc = Path()
                    accentArc.addArc(center: center, radius: innerR + 2, startAngle: .radians(startAngle + 0.06), endAngle: .radians(endAngle - 0.06), clockwise: false)
                    context.stroke(accentArc, with: .color(AirDesign.signal), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                }

                // Hairline radial spoke dividers
                for i in 0..<count {
                    let angle = -Double.pi / 2.0 + (Double(i) - 0.5) * sector
                    var line = Path()
                    line.move(to: CGPoint(x: center.x + CGFloat(cos(angle)) * (innerR + 4), y: center.y + CGFloat(sin(angle)) * (innerR + 4)))
                    line.addLine(to: CGPoint(x: center.x + CGFloat(cos(angle)) * (outerR - 6), y: center.y + CGFloat(sin(angle)) * (outerR - 6)))
                    context.stroke(line, with: .color(Color.primary.opacity(0.08)), lineWidth: 0.75)
                }
            }
            .allowsHitTesting(false)

            // 8 radial shortcut nodes
            ForEach(Array(controller.actions.enumerated()), id: \.element.id) { index, action in
                let pos = RadialWheelGeometry.slicePosition(
                    index: index,
                    count: controller.actions.count,
                    radius: nodeOrbitRadius,
                    diameter: diameter
                )
                let isSelected = selection.highlightedIndex == index

                Button {
                    controller.tapSlice(index)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: action.symbolName)
                            .font(.system(size: isSelected ? 16 : 14, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? AirDesign.signal : .primary)
                        Text(action.title)
                            .font(.system(size: 10, weight: isSelected ? .semibold : .medium, design: .rounded))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                    }
                    .frame(width: 60, height: 46)
                    .contentShape(Circle())
                    .scaleEffect(isSelected ? 1.08 : 1.0)
                    .animation(.spring(response: 0.16, dampingFraction: 0.78), value: isSelected)
                }
                .buttonStyle(.plain)
                .position(pos)
                .onHover { hovering in
                    if hovering {
                        controller.setHoveredSlice(index)
                    } else if selection.highlightedIndex == index {
                        controller.setHoveredSlice(nil)
                    }
                }
            }

            // Center neutral hub (click or release here to cancel)
            Button {
                controller.closeWheel()
            } label: {
                VStack(spacing: 1) {
                    if let idx = selection.highlightedIndex, controller.actions.indices.contains(idx) {
                        let selected = controller.actions[idx]
                        Text(selected.title)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(selected.shortcutHint)
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(AirDesign.signal)
                    } else {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("Cancel")
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 68, height: 68)
                // Flat fill: a second live backdrop blur stacked on the glass disc is expensive.
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.82), in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(
                            selection.highlightedIndex != nil ? AirDesign.signal.opacity(0.65) : Color.primary.opacity(0.14),
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(.plain)
        }
        .frame(width: diameter, height: diameter)
    }
}
