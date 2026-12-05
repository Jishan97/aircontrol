import AppKit
import Combine
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Cursor Styles & Accents

/// User-selectable look for the hand-driven cursor. Every style still communicates the same
/// gesture states (charging, pinch, click, scroll, lock, dictation) in its own visual language.
public enum CursorStyle: String, CaseIterable, Identifiable, Sendable {
    case halo
    case comet
    case crosshair
    case orbit
    case aura
    case dot

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .halo: return "Halo"
        case .comet: return "Comet"
        case .crosshair: return "Crosshair"
        case .orbit: return "Orbit"
        case .aura: return "Aura"
        case .dot: return "Dot"
        }
    }

    public var tagline: String {
        switch self {
        case .halo: return "Classic ring"
        case .comet: return "Motion trail"
        case .crosshair: return "Precision"
        case .orbit: return "Satellites"
        case .aura: return "Soft glow"
        case .dot: return "Minimal"
        }
    }
}

/// Accent color applied to active cursor states (pinch, charge, click burst, wheel).
public enum CursorAccent: String, CaseIterable, Identifiable, Sendable {
    case vermilion
    case sage
    case ocean
    case violet
    case gold
    case mono

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .vermilion: return "Vermilion"
        case .sage: return "Sage"
        case .ocean: return "Ocean"
        case .violet: return "Violet"
        case .gold: return "Gold"
        case .mono: return "Mono"
        }
    }

    public var color: Color {
        switch self {
        case .vermilion: return AirDesign.signal
        case .sage: return AirDesign.confirm
        case .ocean: return Color(red: 0.20, green: 0.56, blue: 0.95)
        case .violet: return Color(red: 0.62, green: 0.40, blue: 0.96)
        case .gold: return Color(red: 0.96, green: 0.74, blue: 0.20)
        case .mono: return Color(white: 0.96)
        }
    }
}

/// Motion trail drawn behind the cursor while the hand glides. Works with every `CursorStyle`.
public enum CursorTrail: String, CaseIterable, Identifiable, Sendable {
    case off
    case ribbon
    case ghosts
    case sparkles
    case prism

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .ribbon: return "Ribbon"
        case .ghosts: return "Ghosts"
        case .sparkles: return "Sparkles"
        case .prism: return "Prism"
        }
    }

    /// How long (s) a trail sample lingers before fully fading.
    public var duration: TimeInterval {
        switch self {
        case .off: return 0
        case .ribbon: return 0.26
        case .ghosts: return 0.30
        case .sparkles: return 0.55
        case .prism: return 0.34
        }
    }

    /// Comet always carries a ribbon even when the trail option is off.
    func effective(for style: CursorStyle) -> CursorTrail {
        (style == .comet && self == .off) ? .ribbon : self
    }
}

// MARK: - Overlay Controller

/// Click-through floating cursor rendered on top of the system pointer to visualize hover,
/// dwell fill, pinch lock, drag, click, scroll, and fist-clutch states in the chosen style.
@MainActor
public final class CursorFeedbackOverlayController: ObservableObject {
    @Published public private(set) var visualState: CursorVisualState = .idle
    @Published public private(set) var progress: Double = 0
    @Published public private(set) var isAimLocked = false
    /// `+1` scrolling up, `-1` scrolling down, `0` neutral/paused.
    @Published public private(set) var scrollDirectionY: Int = 0
    @Published public private(set) var isVisible = false
    /// True only while something on screen is actually changing (trail fading, click burst,
    /// size easing, ambient spin). When false the overlay draws once and stops redrawing.
    @Published fileprivate private(set) var needsAnimation = false
    private var animateUntil: TimeInterval = 0
    @Published public var style: CursorStyle = .halo
    @Published public var accent: CursorAccent = .vermilion
    @Published public var trail: CursorTrail = .ribbon

    /// Recent cursor positions (screen space) for trail-based styles; read once per rendered frame.
    fileprivate var trailHistory: [(point: CGPoint, time: TimeInterval)] = []
    fileprivate var currentPoint: CGPoint = .zero
    fileprivate var lastClickAt: TimeInterval?
    fileprivate var lastClickWasDouble = false
    fileprivate let animator = CursorAnimator()

    private var window: NSPanel?
    private var lastOrigin: NSPoint?
    /// Large click-through canvas so long trails are not clipped during fast glides.
    static let panelSize: CGFloat = 280
    /// Trail samples farther than this from the cursor are dropped (stays inside the panel).
    static let maxTrailReach: CGFloat = 130

    public init() {}

    public func update(
        cgPoint: CGPoint?,
        state: CursorVisualState,
        progress: Double = 0,
        isAimLocked: Bool = false,
        scrollDirectionY: Int = 0,
        enabled: Bool
    ) {
        guard enabled, let cgPoint, state != .idle else {
            hide()
            return
        }
        // Keep the desktop completely uncluttered while locked unless the user is actively holding fist to wake.
        if state == .locked && progress <= 0.02 {
            hide()
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        if state.isClickFlash && state != visualState {
            lastClickAt = now
            lastClickWasDouble = (state == .doubleClicked)
            animateUntil = max(animateUntil, now + Self.burstHold)
        }
        if visualState != state {
            visualState = state
            animateUntil = max(animateUntil, now + 0.35)
        }
        let clamped = min(max(progress, 0), 1)
        if abs(self.progress - clamped) > 0.001 {
            self.progress = clamped
            animateUntil = max(animateUntil, now + 0.1)
        }
        if self.isAimLocked != isAimLocked { self.isAimLocked = isAimLocked }
        if self.scrollDirectionY != scrollDirectionY { self.scrollDirectionY = scrollDirectionY }

        currentPoint = cgPoint
        // No trail while aiming inside the radial wheel: it's short, centered motion, and the
        // trail would keep the overlay redrawing on top of the Liquid Glass wheel.
        let trailKind: CursorTrail = state == .radialMenu ? .off : trail.effective(for: style)
        if trailKind != .off {
            // Only record real motion so a resting cursor never sprays particles in place.
            let moved = trailHistory.last.map { hypot(cgPoint.x - $0.point.x, cgPoint.y - $0.point.y) >= 1.5 } ?? true
            if moved {
                trailHistory.append((cgPoint, now))
                animateUntil = max(animateUntil, now + trailKind.duration + 0.05)
            }
            let window = trailKind.duration
            trailHistory.removeAll { now - $0.time > window }
            if trailHistory.count > 48 { trailHistory.removeFirst(trailHistory.count - 48) }
        } else if !trailHistory.isEmpty {
            trailHistory.removeAll()
        }

        let overlayWindow = ensureWindow()
        let size = Self.panelSize
        let origin = NSPoint(x: cgPoint.x - size * 0.5, y: (primaryScreenHeight() - cgPoint.y) - size * 0.5)
        if let last = lastOrigin, abs(last.x - origin.x) < 0.25, abs(last.y - origin.y) < 0.25 {
            // Unchanged: skip the WindowServer round-trip.
        } else {
            overlayWindow.setFrameOrigin(origin)
            lastOrigin = origin
        }

        if !isVisible {
            overlayWindow.orderFrontRegardless()
            AccessibilityContextReader.registerClickThroughOverlay(windowNumber: overlayWindow.windowNumber)
            isVisible = true
            animateUntil = max(animateUntil, now + 0.35)
        }

        let animating = style.hasAmbientMotion || (trailKind == .prism && !trailHistory.isEmpty) || now < animateUntil
        if needsAnimation != animating { needsAnimation = animating }
    }

    /// Long enough for the click burst (incl. the double-click echo) to finish.
    private static let burstHold: TimeInterval = 0.6

    public func hide() {
        guard isVisible else { return }
        if visualState != .idle { visualState = .idle }
        if progress != 0 { progress = 0 }
        if isAimLocked { isAimLocked = false }
        if scrollDirectionY != 0 { scrollDirectionY = 0 }
        trailHistory.removeAll()
        lastOrigin = nil
        animator.lastTime = nil
        if needsAnimation { needsAnimation = false }
        isVisible = false
        window?.orderOut(nil)
    }

    /// Snapshot of everything the renderer needs for one frame (value type, safe to hand to `Canvas`).
    fileprivate func frameSnapshot(now: TimeInterval) -> CursorFrame {
        let trailKind = trail.effective(for: style)
        let window = max(trailKind.duration, 0.01)
        var samples: [TrailSample] = []
        samples.reserveCapacity(trailHistory.count)
        // Walk newest → oldest and stop once the trail leaves the panel.
        for sample in trailHistory.reversed() {
            let dx = sample.point.x - currentPoint.x
            let dy = sample.point.y - currentPoint.y
            if hypot(dx, dy) > Self.maxTrailReach { break }
            let age = (now - sample.time) / window
            if age > 1 { continue }
            samples.append(TrailSample(dx: dx, dy: dy, age: max(age, 0), seed: sample.time))
        }
        samples.reverse()
        return CursorFrame(
            style: style,
            accent: accent.color,
            trailKind: trailKind,
            state: visualState,
            progress: progress,
            isAimLocked: isAimLocked,
            scrollDirectionY: scrollDirectionY,
            trail: samples,
            clickAge: lastClickAt.map { now - $0 },
            clickWasDouble: lastClickWasDouble,
            time: now
        )
    }

    private var cachedPrimaryHeight: CGFloat?
    private var screenObserver: NSObjectProtocol?

    /// `NSScreen.screens` is not free; this runs at 120 Hz, so cache it until displays change.
    private func primaryScreenHeight() -> CGFloat {
        if let cachedPrimaryHeight { return cachedPrimaryHeight }
        let height = NSScreen.screens.first?.frame.height ?? CursorMapper.mainDisplayBounds().height
        cachedPrimaryHeight = height
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.cachedPrimaryHeight = nil }
            }
        }
        return height
    }

    private func ensureWindow() -> NSPanel {
        if let existing = window {
            return existing
        }

        let size = Self.panelSize
        let rect = NSRect(x: 0, y: 0, width: size, height: size)
        let panel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // Above the radial wheel (.statusBar): if the moving cursor passed *under* the wheel's
        // Liquid Glass, the glass would have to re-render its backdrop every frame.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false

        let hosting = NSHostingView(rootView: CursorOverlayView(controller: self))
        hosting.frame = rect
        panel.contentView = hosting
        self.window = panel
        return panel
    }
}

private extension CursorStyle {
    /// Styles that keep moving even when the hand is still (spinning satellites, breathing glow).
    var hasAmbientMotion: Bool { self == .orbit || self == .aura }
}

private extension CursorVisualState {
    var isClickFlash: Bool {
        self == .leftClicked || self == .doubleClicked || self == .rightClicked
    }
}

// MARK: - Frame Model

struct TrailSample: Sendable {
    let dx: CGFloat
    let dy: CGFloat
    /// `0` = newest, `1` = about to expire.
    let age: Double
    /// Stable per-sample value (capture time) used for deterministic particle jitter.
    let seed: Double
}

struct CursorFrame {
    var style: CursorStyle
    var accent: Color
    var trailKind: CursorTrail
    var state: CursorVisualState
    var progress: Double
    var isAimLocked: Bool
    var scrollDirectionY: Int
    var trail: [TrailSample]
    /// Seconds since the most recent click flash began (nil if none).
    var clickAge: TimeInterval?
    var clickWasDouble: Bool
    var time: TimeInterval
}

/// Eases the cursor body size between states so transitions feel springy instead of snapping.
final class CursorAnimator {
    var size: CGFloat = 26
    var lastTime: TimeInterval?

    func step(toward target: CGFloat, now: TimeInterval) -> CGFloat {
        let dt = min(max(now - (lastTime ?? now), 0), 0.1)
        lastTime = now
        let k = 1 - exp(-dt * 26)
        size += (target - size) * k
        return size
    }
}

// MARK: - Overlay View

private struct CursorOverlayView: View {
    @ObservedObject var controller: CursorFeedbackOverlayController

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !(controller.isVisible && controller.needsAnimation))) { timeline in
            let now = ProcessInfo.processInfo.systemUptime
            let frame = controller.frameSnapshot(now: now)
            // Step the size spring here on the main actor: the Canvas closure below renders on a
            // background thread and must only capture immutable values.
            let animated = controller.animator.step(toward: CursorRenderer.baseSize(for: frame), now: now)
            let _ = timeline.date
            Canvas(rendersAsynchronously: true) { context, size in
                var f = frame
                f.time = now
                CursorRenderer.draw(
                    in: &context,
                    center: CGPoint(x: size.width / 2, y: size.height / 2),
                    frame: f,
                    bodySize: animated,
                    scale: 1
                )
            }
        }
        .frame(width: CursorFeedbackOverlayController.panelSize, height: CursorFeedbackOverlayController.panelSize)
    }
}

// MARK: - Live Preview (Settings tiles)

/// Self-animating preview that loops through glide → charge → pinch → click so users can
/// compare cursor styles before choosing one.
public struct CursorStylePreview: View {
    let style: CursorStyle
    let accent: CursorAccent
    let trail: CursorTrail
    var scale: CGFloat = 0.82

    public init(style: CursorStyle, accent: CursorAccent, trail: CursorTrail = .off, scale: CGFloat = 0.82) {
        self.style = style
        self.accent = accent
        self.trail = trail
        self.scale = scale
    }

    /// Pause the looping demo whenever the window isn't the active one (no background CPU burn).
    @Environment(\.appearsActive) private var appearsActive

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !appearsActive)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas(rendersAsynchronously: true) { context, size in
                let demo = Self.demoFrame(style: style, accent: accent.color, trail: trail, t: t, radius: min(size.width, size.height) * 0.16)
                let center = CGPoint(x: size.width / 2 + demo.offset.x, y: size.height / 2 + demo.offset.y)
                CursorRenderer.draw(
                    in: &context,
                    center: center,
                    frame: demo.frame,
                    bodySize: CursorRenderer.baseSize(for: demo.frame),
                    scale: scale
                )
            }
        }
    }

    private static func demoPosition(t: Double, radius: CGFloat) -> CGPoint {
        CGPoint(x: cos(t * 2.6) * radius, y: sin(t * 2.6) * radius * 0.55)
    }

    private static func demoFrame(style: CursorStyle, accent: Color, trail trailOption: CursorTrail, t: Double, radius: CGFloat) -> (frame: CursorFrame, offset: CGPoint) {
        let period = 3.2
        let phase = t.truncatingRemainder(dividingBy: period)
        let cycleStart = t - phase

        // 0.0–1.5 glide · 1.5–2.0 charge · 2.0–2.2 pinch · 2.2–2.7 click burst · rest glide (held still).
        var state: CursorVisualState = .tracking
        var progress = 0.0
        var moving = true
        if phase >= 1.5 && phase < 2.0 {
            state = .pinchApproaching
            progress = (phase - 1.5) / 0.5
            moving = false
        } else if phase >= 2.0 && phase < 2.2 {
            state = .leftPinched
            moving = false
        } else if phase >= 2.2 && phase < 2.6 {
            state = .leftClicked
            moving = false
        } else if phase >= 2.6 {
            moving = false
        }

        let frozenAt = cycleStart + 1.5
        let posTime = moving ? t : frozenAt
        let offset = demoPosition(t: posTime, radius: radius)

        let trailKind = trailOption.effective(for: style)
        var trail: [TrailSample] = []
        if trailKind != .off {
            // Samples on a fixed 60 Hz grid so particle jitter stays stable frame to frame;
            // once the demo cursor stops, existing samples keep aging out naturally.
            let rate = 60.0
            let newest = floor(posTime * rate) / rate
            let count = Int(trailKind.duration * rate) + 1
            for k in stride(from: count, through: 0, by: -1) {
                let sampleTime = newest - Double(k) / rate
                let age = (t - sampleTime) / trailKind.duration
                guard age >= 0, age <= 1 else { continue }
                let p = demoPosition(t: sampleTime, radius: radius)
                trail.append(TrailSample(dx: (p.x - offset.x) / 0.82, dy: (p.y - offset.y) / 0.82, age: age, seed: sampleTime))
            }
        }

        let clickAge: Double? = phase >= 2.2 ? phase - 2.2 : nil
        let frame = CursorFrame(
            style: style,
            accent: accent,
            trailKind: trailKind,
            state: state,
            progress: progress,
            isAimLocked: false,
            scrollDirectionY: 0,
            trail: trail,
            clickAge: clickAge,
            clickWasDouble: false,
            time: t
        )
        return (frame, offset)
    }
}

// MARK: - Renderer

enum CursorRenderer {
    static let burstDuration: TimeInterval = 0.42

    /// Target body diameter for the current state (shared vocabulary across styles).
    static func baseSize(for f: CursorFrame) -> CGFloat {
        switch f.state {
        case .idle: return 0
        case .tracking: return f.isAimLocked ? 21 : 26
        case .penReady: return 22
        case .penGliding: return 18
        case .dwelling: return 30
        case .pinchApproaching: return 22
        case .leftPinched, .rightPinched: return 17
        case .dragging: return 22
        case .leftClicked, .doubleClicked, .rightClicked: return 30
        case .radialMenu: return 14
        case .dictating: return 34
        case .scrolling: return 28
        case .clutched, .locked: return 28
        }
    }

    static func draw(in ctx: inout GraphicsContext, center c: CGPoint, frame f: CursorFrame, bodySize: CGFloat, scale: CGFloat) {
        let size = bodySize * scale
        drawTrail(&ctx, c, f, size, scale)
        switch f.style {
        case .halo: drawHalo(&ctx, c, f, size, scale)
        case .comet: drawComet(&ctx, c, f, size, scale)
        case .crosshair: drawCrosshair(&ctx, c, f, size, scale)
        case .orbit: drawOrbit(&ctx, c, f, size, scale)
        case .aura: drawAura(&ctx, c, f, size, scale)
        case .dot: drawDot(&ctx, c, f, size, scale)
        }
        drawProgress(&ctx, c, f, size, scale)
        drawClickBurst(&ctx, c, f, size, scale)
        drawGlyph(&ctx, c, f, size, scale)
    }

    // MARK: Shared helpers

    /// Looks like a blurred filled circle, but is a single radial-gradient fill: no offscreen
    /// layer, no Gaussian pass. (Blur filters re-rasterize the whole canvas every frame.)
    private static func softGlow(_ ctx: inout GraphicsContext, _ c: CGPoint, radius r: CGFloat, blur b: CGFloat, color: Color, opacity: Double) {
        let outer = r + b * 1.6
        let inner = max(r - b, 0) / max(outer, 0.001)
        let gradient = Gradient(stops: [
            .init(color: color.opacity(opacity), location: 0),
            .init(color: color.opacity(opacity), location: inner),
            .init(color: color.opacity(opacity * 0.45), location: min(inner + (1 - inner) * 0.45, 1)),
            .init(color: color.opacity(0), location: 1),
        ])
        ctx.fill(circle(c, outer), with: .radialGradient(gradient, center: c, startRadius: 0, endRadius: outer))
    }

    private static func circle(_ c: CGPoint, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    }

    private static var isPressed: (CursorFrame) -> Bool {
        { $0.state == .leftPinched || $0.state == .rightPinched || $0.state == .dragging }
    }

    private static func activeColor(_ f: CursorFrame) -> Color {
        switch f.state {
        case .leftClicked, .doubleClicked, .rightClicked, .dwelling:
            return f.accent == AirDesign.signal ? AirDesign.confirm : f.accent
        default:
            return f.accent
        }
    }

    /// Hairline dark outline so white strokes stay crisp on bright pages.
    private static func outlined(_ ctx: inout GraphicsContext, _ path: Path, color: Color, width: CGFloat, scale: CGFloat) {
        ctx.stroke(path, with: .color(.black.opacity(0.30)), lineWidth: width + 1.5 * scale)
        ctx.stroke(path, with: .color(color), lineWidth: width)
    }

    private static func showsGlyph(_ f: CursorFrame) -> Bool {
        switch f.state {
        case .clutched, .locked, .scrolling, .dictating, .doubleClicked, .radialMenu: return true
        default: return false
        }
    }

    // MARK: Trails

    private static func hash01(_ x: Double) -> Double {
        let v = sin(x * 12.9898 + 78.233) * 43758.5453
        return v - floor(v)
    }

    private static func drawTrail(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        guard f.trailKind != .off, !f.trail.isEmpty else { return }
        switch f.trailKind {
        case .off: return
        case .ribbon: drawRibbon(&ctx, c, f, size, s, prism: false)
        case .prism: drawRibbon(&ctx, c, f, size, s, prism: true)
        case .ghosts: drawGhosts(&ctx, c, f, size, s)
        case .sparkles: drawSparkles(&ctx, c, f, size, s)
        }
    }

    private static func point(_ sample: TrailSample, _ c: CGPoint, _ s: CGFloat) -> CGPoint {
        CGPoint(x: c.x + sample.dx * s, y: c.y + sample.dy * s)
    }

    /// Tapered ribbon (oldest → newest) that fades as it ages; prism shifts hue along its length.
    private static func drawRibbon(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat, prism: Bool) {
        let headWidth: CGFloat = f.style == .comet ? 9.5 * s : (prism ? 6.5 * s : 5.5 * s)

        struct Segment {
            let path: Path
            let life: Double
            let width: CGFloat
            let color: Color
        }
        var segmentsToDraw: [Segment] = []
        segmentsToDraw.reserveCapacity(f.trail.count + 1)
        var prev: CGPoint?
        var prevSample: TrailSample?
        for sample in f.trail + [TrailSample(dx: 0, dy: 0, age: 0, seed: f.time)] {
            let p = point(sample, c, s)
            if let q = prev, let ps = prevSample {
                let life = 1 - (ps.age + sample.age) / 2
                var seg = Path()
                seg.move(to: q)
                seg.addLine(to: p)
                segmentsToDraw.append(Segment(
                    path: seg,
                    life: life,
                    width: max(headWidth * CGFloat(life), 0.6 * s),
                    color: prism
                        ? Color(hue: (ps.seed * 1.6 + f.time * 0.35).truncatingRemainder(dividingBy: 1), saturation: 0.78, brightness: 1)
                        : f.accent
                ))
            }
            prev = p
            prevSample = sample
        }
        guard !segmentsToDraw.isEmpty else { return }

        // Glow: two wide, faint strokes fake a soft halo without any offscreen blur layer.
        for seg in segmentsToDraw {
            ctx.stroke(seg.path, with: .color(seg.color.opacity(0.12 * seg.life)), style: StrokeStyle(lineWidth: seg.width * 3.2 + 4 * s, lineCap: .round))
            ctx.stroke(seg.path, with: .color(seg.color.opacity(0.22 * seg.life)), style: StrokeStyle(lineWidth: seg.width * 2.0 + 1.5 * s, lineCap: .round))
        }
        for seg in segmentsToDraw {
            ctx.stroke(seg.path, with: .color(seg.color.opacity((prism ? 0.85 : 0.62) * seg.life)), style: StrokeStyle(lineWidth: seg.width, lineCap: .round))
            if !prism && f.style != .comet {
                ctx.stroke(seg.path, with: .color(.white.opacity(0.35 * seg.life)), style: StrokeStyle(lineWidth: max(seg.width * 0.35, 0.5 * s), lineCap: .round))
            }
        }
    }

    /// Fading echoes of the cursor left behind along the path.
    private static func drawGhosts(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        let bodyR = max(size / 2, 6 * s)
        var lastPlaced: CGPoint?
        for sample in f.trail {
            let p = point(sample, c, s)
            // Space echoes out so they read as distinct afterimages.
            if let q = lastPlaced, hypot(p.x - q.x, p.y - q.y) < bodyR * 0.9 { continue }
            if hypot(p.x - c.x, p.y - c.y) < bodyR * 0.8 { continue }
            lastPlaced = p
            let life = 1 - sample.age
            let r = bodyR * CGFloat(0.45 + 0.55 * life)
            switch f.style {
            case .dot, .aura, .comet:
                ctx.fill(circle(p, max(r * 0.35, 1.5 * s)), with: .color(f.accent.opacity(0.55 * life)))
            case .crosshair:
                let arm = r * 0.5
                var plus = Path()
                plus.move(to: CGPoint(x: p.x - arm, y: p.y)); plus.addLine(to: CGPoint(x: p.x + arm, y: p.y))
                plus.move(to: CGPoint(x: p.x, y: p.y - arm)); plus.addLine(to: CGPoint(x: p.x, y: p.y + arm))
                ctx.stroke(plus, with: .color(f.accent.opacity(0.6 * life)), style: StrokeStyle(lineWidth: 1.4 * s, lineCap: .round))
            default:
                ctx.stroke(circle(p, r), with: .color(.black.opacity(0.18 * life)), lineWidth: 2.6 * s)
                ctx.stroke(circle(p, r), with: .color(f.accent.opacity(0.62 * life)), lineWidth: 1.4 * s)
            }
        }
    }

    /// Glittering particles that drift and fall away from the path.
    private static func drawSparkles(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        for (index, sample) in f.trail.enumerated() {
            let life = 1 - sample.age
            let h1 = hash01(sample.seed)
            let h2 = hash01(sample.seed + 7.31)
            let angle = h1 * 2 * .pi
            let drift = CGFloat(sample.age) * (6 + 10 * CGFloat(h2)) * s
            let fall = CGFloat(sample.age * sample.age) * 16 * s
            let base = point(sample, c, s)
            let p = CGPoint(x: base.x + cos(angle) * drift, y: base.y + sin(angle) * drift + fall)
            let twinkle = 0.65 + 0.35 * sin(sample.seed * 91 + f.time * 22)
            let alpha = life * twinkle
            let color: Color = index % 3 == 0 ? f.accent : .white
            let r = (0.5 + 1.7 * CGFloat(life) * CGFloat(0.6 + 0.4 * h2)) * s
            if index % 4 == 0 && life > 0.35 {
                // 4-point star glint.
                let arm = r * 2.4
                var star = Path()
                star.move(to: CGPoint(x: p.x - arm, y: p.y)); star.addLine(to: CGPoint(x: p.x + arm, y: p.y))
                star.move(to: CGPoint(x: p.x, y: p.y - arm)); star.addLine(to: CGPoint(x: p.x, y: p.y + arm))
                ctx.stroke(star, with: .color(.black.opacity(0.30 * alpha)), style: StrokeStyle(lineWidth: 2.0 * s, lineCap: .round))
                ctx.stroke(star, with: .color(color.opacity(alpha)), style: StrokeStyle(lineWidth: 0.9 * s, lineCap: .round))
            }
            ctx.fill(circle(p, r + 0.8 * s), with: .color(.black.opacity(0.38 * alpha)))
            ctx.fill(circle(p, r), with: .color(color.opacity(alpha)))
        }
    }

    // MARK: Halo (classic ring)

    private static func drawHalo(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        let r = size / 2
        let fill: Color = {
            switch f.state {
            case .leftPinched, .rightPinched: return f.accent.opacity(0.18)
            case .dragging: return .white.opacity(0.14)
            case .leftClicked, .doubleClicked, .rightClicked: return activeColor(f).opacity(0.22)
            case .scrolling: return .black.opacity(0.32)
            case .dictating: return f.accent.opacity(0.20)
            case .clutched, .locked: return .black.opacity(0.42)
            default: return .clear
            }
        }()
        let stroke: Color = {
            switch f.state {
            case .tracking: return .white.opacity(f.isAimLocked ? 0.95 : 0.78)
            case .penReady, .clutched: return .white.opacity(0.55)
            case .leftPinched, .rightPinched, .radialMenu, .dictating, .locked: return f.accent
            case .leftClicked, .doubleClicked, .rightClicked: return activeColor(f)
            default: return .white.opacity(0.90)
            }
        }()
        let width: CGFloat = (f.state.isPressedOrLoud ? 2.2 : 1.6) * s
        ctx.fill(circle(c, r), with: .color(fill))
        outlined(&ctx, circle(c, r - width / 2), color: stroke.opacity(f.progress > 0.02 ? 0.32 : 1.0), width: width, scale: s)
        if f.state == .tracking && f.isAimLocked {
            ctx.fill(circle(c, 2.25 * s), with: .color(f.accent))
        } else if f.state == .penGliding {
            ctx.fill(circle(c, 2.25 * s), with: .color(.white))
        }
    }

    // MARK: Comet (glowing core + motion trail)

    private static func drawComet(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        let pressed = isPressed(f)
        let coreR = (pressed ? 4.0 : 5.5) * s * (size / (26 * s)).squareRoot()

        // Glow + core (core yields to the state glyph so icons stay legible).
        if showsGlyph(f) {
            softGlow(&ctx, c, radius: 11 * s, blur: 6 * s, color: f.accent, opacity: 0.55)
            return
        }
        softGlow(&ctx, c, radius: coreR * (pressed ? 2.4 : 2.0), blur: (pressed ? 7 : 5) * s, color: f.accent, opacity: pressed ? 0.85 : 0.6)
        ctx.fill(circle(c, coreR + 1.2 * s), with: .color(.black.opacity(0.28)))
        ctx.fill(circle(c, coreR), with: .color(f.accent))
        ctx.fill(circle(c, coreR * 0.48), with: .color(.white))
    }

    // MARK: Crosshair (snapping corner brackets)

    private static func drawCrosshair(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        let pressed = isPressed(f)
        let d = max(size / 2, 10 * s)
        let arm = max(d * 0.42, 4 * s)
        let rotation = Angle.degrees(f.state == .pinchApproaching || f.state == .dwelling ? 90 * f.progress : (pressed ? 45 : 0))
        let color: Color = (pressed || f.isAimLocked || f.state == .radialMenu) ? f.accent : .white.opacity(0.92)

        var brackets = Path()
        for corner in 0..<4 {
            let sx: CGFloat = (corner == 0 || corner == 3) ? -1 : 1
            let sy: CGFloat = corner < 2 ? -1 : 1
            let tip = CGPoint(x: sx * d, y: sy * d)
            brackets.move(to: CGPoint(x: tip.x - sx * arm, y: tip.y))
            brackets.addLine(to: tip)
            brackets.addLine(to: CGPoint(x: tip.x, y: tip.y - sy * arm))
        }
        let transform = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: rotation.radians)
        let placed = brackets.applying(transform)
        let strokeCtx = ctx
        strokeCtx.stroke(placed, with: .color(.black.opacity(0.32)), style: StrokeStyle(lineWidth: 3.4 * s, lineCap: .round, lineJoin: .round))
        strokeCtx.stroke(placed, with: .color(color), style: StrokeStyle(lineWidth: 1.9 * s, lineCap: .round, lineJoin: .round))

        if !showsGlyph(f) {
            ctx.fill(circle(c, 2.6 * s), with: .color(.black.opacity(0.35)))
            ctx.fill(circle(c, 1.6 * s), with: .color(pressed ? f.accent : .white))
        }
    }

    // MARK: Orbit (satellites circling a core)

    private static func drawOrbit(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        let pressed = isPressed(f)
        let r = pressed ? max(size * 0.22, 4 * s) : max(size / 2, 11 * s)
        let speed = 2.4 + 11 * f.progress + (pressed ? 6 : 0)
        let base = f.time * speed

        ctx.stroke(circle(c, r), with: .color(.white.opacity(0.22)), lineWidth: 1 * s)
        let count = 3
        for i in 0..<count {
            let a = base + Double(i) * (2 * .pi / Double(count))
            let p = CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
            let satR = (i == 0 ? 3.0 : 2.2) * s
            ctx.fill(circle(p, satR + 1 * s), with: .color(.black.opacity(0.30)))
            ctx.fill(circle(p, satR), with: .color(i == 0 ? f.accent : .white.opacity(0.85)))
        }
        if !showsGlyph(f) {
            ctx.fill(circle(c, 3.2 * s), with: .color(.black.opacity(0.32)))
            ctx.fill(circle(c, 2.2 * s), with: .color(pressed ? f.accent : .white))
        }
    }

    // MARK: Aura (breathing soft glow)

    private static func drawAura(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        let pressed = isPressed(f)
        let breathe = 1 + 0.08 * sin(f.time * 2.6)
        let r = size * (pressed ? 0.62 : 0.85) * breathe
        let glowColor = f.state.isClickFlash ? activeColor(f) : f.accent
        softGlow(&ctx, c, radius: r, blur: 6 * s, color: glowColor, opacity: pressed ? 0.75 : 0.42)
        ctx.stroke(circle(c, r * 0.62), with: .color(.white.opacity(0.35)), lineWidth: 1 * s)
        if !showsGlyph(f) {
            ctx.fill(circle(c, 3.0 * s), with: .color(.black.opacity(0.30)))
            ctx.fill(circle(c, 2.0 * s), with: .color(.white))
        }
    }

    // MARK: Dot (minimal)

    private static func drawDot(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        let pressed = isPressed(f)
        if pressed || f.state == .pinchApproaching {
            ctx.stroke(circle(c, size * 0.45), with: .color(f.accent.opacity(0.85)), lineWidth: 1.6 * s)
        }
        if showsGlyph(f) {
            ctx.fill(circle(c, size / 2), with: .color(.black.opacity(0.40)))
            return
        }
        let r = (pressed ? 3.2 : 4.2) * s
        ctx.fill(circle(c, r + 1.3 * s), with: .color(.black.opacity(0.35)))
        ctx.fill(circle(c, r), with: .color(pressed ? f.accent : .white))
    }

    // MARK: Shared layers

    private static func drawProgress(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        guard f.progress > 0.02, f.state != .tracking, f.state != .scrolling else { return }
        if f.style == .crosshair { return } // Crosshair shows charge via bracket rotation.
        let r = size / 2 + (f.style == .halo ? -1.3 * s : 3 * s)
        var arc = Path()
        arc.addArc(center: c, radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * f.progress), clockwise: false)
        let color: Color = (f.state == .dwelling || f.state.isClickFlash) ? activeColor(f) : (f.style == .halo && f.state == .pinchApproaching ? .white : f.accent)
        ctx.stroke(arc, with: .color(.black.opacity(0.28)), style: StrokeStyle(lineWidth: 4 * s, lineCap: .round))
        ctx.stroke(arc, with: .color(color), style: StrokeStyle(lineWidth: 2.6 * s, lineCap: .round))
    }

    private static func drawClickBurst(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        guard f.style != .halo, let age = f.clickAge else { return }
        let pulses: [Double] = f.clickWasDouble ? [0, 0.12] : [0]
        for offset in pulses {
            let local = age - offset
            guard local >= 0, local < burstDuration else { continue }
            let t = local / burstDuration
            let ease = 1 - pow(1 - t, 3)
            let r = size / 2 + CGFloat(ease) * 14 * s
            let color = activeColor(f)
            ctx.stroke(circle(c, r), with: .color(color.opacity(0.85 * (1 - t))), lineWidth: (2.4 - 1.4 * t) * s)

            if f.style == .comet || f.style == .orbit || f.style == .aura {
                for i in 0..<8 {
                    let a = Double(i) * .pi / 4 + 0.3
                    let dist = r + 3 * s
                    let p = CGPoint(x: c.x + cos(a) * dist, y: c.y + sin(a) * dist)
                    ctx.fill(circle(p, (1.8 * (1 - t) + 0.4) * s), with: .color(.white.opacity(1 - t)))
                }
            }
        }
    }

    private static func drawGlyph(_ ctx: inout GraphicsContext, _ c: CGPoint, _ f: CursorFrame, _ size: CGFloat, _ s: CGFloat) {
        guard showsGlyph(f) else { return }
        if f.style != .halo && f.style != .dot {
            ctx.fill(circle(c, 9 * s), with: .color(.black.opacity(0.45)))
        }
        switch f.state {
        case .clutched:
            symbol(&ctx, f.progress > 0.05 ? "lock.fill" : "pause.fill", at: c, size: 9 * s, color: .white.opacity(0.9))
        case .locked:
            symbol(&ctx, "lock.open.fill", at: c, size: 9.5 * s, color: f.accent)
        case .scrolling:
            let name = f.scrollDirectionY > 0 ? "chevron.up" : (f.scrollDirectionY < 0 ? "chevron.down" : "arrow.up.and.down")
            symbol(&ctx, name, at: c, size: 10 * s, color: .white)
        case .dictating:
            symbol(&ctx, "mic.fill", at: c, size: 11 * s, color: f.accent)
        case .doubleClicked:
            let text = Text("2×").font(.system(size: 9.5 * s, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            ctx.draw(text, at: c)
        case .radialMenu:
            ctx.fill(circle(c, 3 * s), with: .color(f.accent))
        default:
            break
        }
    }

    private static func symbol(_ ctx: inout GraphicsContext, _ name: String, at c: CGPoint, size: CGFloat, color: Color) {
        let image = Image(systemName: name)
        let text = Text(image).font(.system(size: size, weight: .bold)).foregroundStyle(color)
        ctx.draw(text, at: c)
    }
}

private extension CursorVisualState {
    var isPressedOrLoud: Bool {
        switch self {
        case .leftClicked, .doubleClicked, .rightClicked, .dragging, .scrolling, .dictating, .locked: return true
        default: return false
        }
    }
}
