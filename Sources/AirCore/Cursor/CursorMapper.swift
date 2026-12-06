import CoreGraphics
import Foundation
import os

/// How hand motion maps to screen cursor motion.
public enum PointerMovementMode: String, CaseIterable, Sendable, Codable {
    case mouseHand = "Mouse Hand"
    case indexPoint = "Index Point"
    case penPinch = "Pen-Pinch"
    case relative = "Air Trackpad"
    case absolute = "Absolute"
}

/// Normalized sub-region of the camera frame mapped onto the full screen in Absolute mode.
public struct ActiveZone: Sendable, Codable, Equatable {
    public var minX: Double
    public var maxX: Double
    public var minY: Double
    public var maxY: Double

    public init(minX: Double = 0.2, maxX: Double = 0.8, minY: Double = 0.2, maxY: Double = 0.8) {
        self.minX = minX
        self.maxX = maxX
        self.minY = minY
        self.maxY = maxY
    }

    public static let `default` = ActiveZone()
}

/// Maps normalized `[0, 1]` mirrored top-left hand points to CoreGraphics display coordinates.
public struct CursorMapper: Sendable {
    public var activeZone: ActiveZone

    public init(activeZone: ActiveZone = .default) {
        self.activeZone = activeZone
    }

    public func map(normalizedPoint: CGPoint, to displayBounds: CGRect) -> CGPoint {
        let spanX = max(activeZone.maxX - activeZone.minX, 0.01)
        let spanY = max(activeZone.maxY - activeZone.minY, 0.01)

        let rawU = (normalizedPoint.x - activeZone.minX) / spanX
        let rawV = (normalizedPoint.y - activeZone.minY) / spanY

        let u = min(max(rawU, 0.0), 1.0)
        let v = min(max(rawV, 0.0), 1.0)

        return CGPoint(
            x: displayBounds.origin.x + u * displayBounds.width,
            y: displayBounds.origin.y + v * displayBounds.height
        )
    }

    public static func mainDisplayBounds() -> CGRect {
        CGDisplayBounds(CGMainDisplayID())
    }

    // MARK: Multiple displays

    private struct DisplayCache: Sendable {
        var rects: [CGRect] = []
        var fetchedAt: TimeInterval = -1
        var allowSecondaryDisplays = false
    }

    private static let displayCache = OSAllocatedUnfairLock(initialState: DisplayCache())

    /// Lets the relative cursor travel onto every connected display (the app turns this on; tests
    /// keep the single-rect behaviour). Cursor *speed* is still based on the main display.
    public static func setAllowsSecondaryDisplays(_ allowed: Bool) {
        displayCache.withLock { $0.allowSecondaryDisplays = allowed }
    }

    /// Call when displays are added, removed or rearranged.
    public static func invalidateDisplayCache() {
        displayCache.withLock { $0.fetchedAt = -1 }
    }

    /// Bounds of all active displays, refreshed at most once a second (this runs per frame).
    public static func activeDisplayRects() -> [CGRect] {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = displayCache.withLock({ $0.fetchedAt >= 0 && now - $0.fetchedAt < 1.0 ? $0.rects : nil }) {
            return cached
        }
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [mainDisplayBounds()] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [mainDisplayBounds()] }
        let rects = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        displayCache.withLock { $0.rects = rects; $0.fetchedAt = now }
        return rects
    }

    /// Keeps `point` on a real screen: inside `primary`, or — when allowed — on whichever connected
    /// display it is on, else the nearest point of the nearest display (displays of different sizes
    /// leave gaps, so the bounding box of all of them is not safe).
    public static func clampToScreens(_ point: CGPoint, primary: CGRect, from previous: CGPoint? = nil) -> CGPoint {
        let allowed = displayCache.withLock { $0.allowSecondaryDisplays }
        guard allowed else { return clamp(point, to: primary) }
        return clampToScreens(point, primary: primary, displays: activeDisplayRects(), from: previous)
    }

    static func clampToScreens(_ point: CGPoint, primary: CGRect, displays rects: [CGRect], from previous: CGPoint? = nil) -> CGPoint {
        guard rects.count > 1, rects.contains(where: { $0 == primary }) else { return clamp(point, to: primary) }
        if rects.contains(where: { $0.contains(point) }) { return point }
        // Off every screen: stay on the display the pointer was on (pushing against the Dock or menu
        // bar near a seam must not hop sideways onto a taller neighbouring display)...
        if let previous, let current = rects.first(where: { $0.contains(previous) }) {
            // ...unless the move really crossed a side edge into a neighbour (e.g. sliding along the
            // top edge with a little upward drift): then land on that neighbour.
            // (A vertical overshoot that landed inside a neighbour was already accepted above.)
            let crossedSideways = point.x < current.minX || point.x >= current.maxX
            if crossedSideways, let neighbour = rects.first(where: { $0 != current && point.x >= $0.minX && point.x < $0.maxX }) {
                return clamp(point, to: neighbour)
            }
            return clamp(point, to: current)
        }
        var best = clamp(point, to: primary)
        var bestDistance = hypot(best.x - point.x, best.y - point.y)
        for rect in rects {
            let candidate = clamp(point, to: rect)
            let distance = hypot(candidate.x - point.x, candidate.y - point.y)
            if distance < bestDistance {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }

    static func clamp(_ point: CGPoint, to rect: CGRect) -> CGPoint {
        CGPoint(
            x: min(max(point.x, rect.minX), rect.maxX - 1),
            y: min(max(point.y, rect.minY), rect.maxY - 1)
        )
    }
}

/// Trackpad-style relative cursor mapper with a macOS-like precision toe + ballistic acceleration curve
/// Selects the pointer acceleration curve for relative air-trackpad gliding.
public enum CursorReachProfile: String, CaseIterable, Sendable, Equatable {
    /// Balanced medium-sweep reach (`0.58x → 5.20x`).
    case standard = "Standard"
    /// Compact wrist-pad reach: calm micro-aiming (`0.52x`) paired with a steeper mid-speed
    /// trackpad curve (`→ 7.80x`) so tiny ~4–5 cm wrist pivots span the entire screen.
    case compact = "Compact"
}

/// Relative "Air Trackpad" cursor tracker with MacBook-trackpad-style ballistic acceleration
/// and a dynamic Stillness Anchor (hysteresis dead-zone) that locks idle tremor to 0 px while staying
/// silky-smooth during fine adjustments.
public struct RelativeCursorTracker: Sendable {
    public var sensitivity: Double
    /// Fine-motion dead-zone while already gliding.
    public var microDeadZone: Double
    /// Wider breakout radius while holding still (0 = disabled; suppresses webcam shimmer while aiming).
    public var stillnessRadius: Double
    /// Velocity acceleration curve (`.standard` vs `.compact` wrist-pad reach).
    public var reachProfile: CursorReachProfile

    private var lastAnchor: CGPoint?
    private var lastTimestamp: TimeInterval?
    private var stillnessAnchor: CGPoint?
    private var isStillLocked = false
    private var quietSince: TimeInterval?
    private var currentCursor: CGPoint?

    public init(
        sensitivity: Double = 2.45,
        microDeadZone: Double = 0.0005,
        stillnessRadius: Double = 0.0,
        reachProfile: CursorReachProfile = .standard
    ) {
        self.sensitivity = sensitivity
        self.microDeadZone = microDeadZone
        self.stillnessRadius = stillnessRadius
        self.reachProfile = reachProfile
    }

    /// Call when hand leaves frame or fist clutch engages so the next frame resumes cleanly
    /// from wherever the cursor currently sits without jumping.
    public mutating func liftHand() {
        lastAnchor = nil
        lastTimestamp = nil
        stillnessAnchor = nil
        isStillLocked = false
        quietSince = nil
    }

    public mutating func reset(cursorPosition: CGPoint? = nil) {
        lastAnchor = nil
        lastTimestamp = nil
        stillnessAnchor = nil
        isStillLocked = false
        quietSince = nil
        currentCursor = cursorPosition
    }

    /// Updates only the tracked cursor position (e.g. after Aim Assist stabilization) without dropping
    /// the hand anchor history, preventing drift or snap-back jumps when leaving a target.
    public mutating func syncCursorPosition(_ point: CGPoint) {
        currentCursor = point
    }

    public mutating func update(
        normalizedAnchor: CGPoint,
        timestamp: TimeInterval,
        displayBounds: CGRect,
        seedCursor: CGPoint,
        handScale: Double? = nil
    ) -> CGPoint {
        let baseCursor = currentCursor ?? seedCursor

        guard let prevAnchor = lastAnchor, let prevTime = lastTimestamp else {
            lastAnchor = normalizedAnchor
            lastTimestamp = timestamp
            stillnessAnchor = normalizedAnchor
            isStillLocked = false
            quietSince = nil
            let clamped = CursorMapper.clampToScreens(baseCursor, primary: displayBounds, from: currentCursor)
            currentCursor = clamped
            return clamped
        }

        let dt = max(timestamp - prevTime, 1.0 / 240.0)
        // Normalize deltas by live palm scale (reference ~0.20) so cursor speed stays consistent
        // whether the user leans closer to or farther from the webcam.
        let distanceScale: Double
        if let handScale, handScale > 0.04 {
            distanceScale = min(max(0.20 / handScale, 0.55), 1.85)
        } else {
            distanceScale = 1.0
        }

        let dx = (normalizedAnchor.x - prevAnchor.x) * distanceScale
        let dy = (normalizedAnchor.y - prevAnchor.y) * distanceScale
        let deltaDist = hypot(dx, dy)

        // Dynamic Stillness Anchor (continuous soft-breakout dead-zone):
        // ONLY latches when truly stationary (`speed < 0.018` for 110 ms) so slow fine aiming NEVER
        // experiences stick-slip stalls; when movement exceeds `stillnessRadius`, breaks out continuously
        // with zero jump.
        var effectiveDX = dx
        var effectiveDY = dy
        if stillnessRadius > 0 {
            let speed = deltaDist / dt
            if isStillLocked, let anchor = stillnessAnchor {
                let rawOffX = (normalizedAnchor.x - anchor.x) * distanceScale
                let rawOffY = (normalizedAnchor.y - anchor.y) * distanceScale
                let offsetFromStill = hypot(rawOffX, rawOffY)
                if offsetFromStill < stillnessRadius {
                    lastTimestamp = timestamp
                    return baseCursor
                }
                // Continuous soft breakout: subtract the stillness radius so there is ZERO snap/jump!
                let excess = offsetFromStill - stillnessRadius
                let scale = excess / max(offsetFromStill, 1e-6)
                effectiveDX = rawOffX * scale
                effectiveDY = rawOffY * scale
                isStillLocked = false
                quietSince = nil
                stillnessAnchor = normalizedAnchor
            } else if speed < 0.018 {
                let start = quietSince ?? timestamp
                quietSince = start
                if timestamp - start >= 0.11 {
                    isStillLocked = true
                    stillnessAnchor = normalizedAnchor
                    lastAnchor = normalizedAnchor
                    lastTimestamp = timestamp
                    return baseCursor
                }
            } else {
                quietSince = nil
            }
        }

        lastAnchor = normalizedAnchor
        lastTimestamp = timestamp

        let effectiveDist = hypot(effectiveDX, effectiveDY)

        // Suppress tiny air micro-tremor so hovering stays completely still.
        guard effectiveDist >= microDeadZone else {
            return baseCursor
        }

        // MacBook-trackpad-style precision toe + predictable ballistic glide curve:
        // - `.standard`: calm 0.62x fine aiming -> 4.20x full-screen glide
        // - `.compact` (Wrist Pad): calm 0.58x micro-aiming paired with a smooth trackpad ramp (-> 5.80x)
        //   so ~5 cm wrist pivots span the whole screen cleanly without wild high-speed overshoot spikes.
        let speed = effectiveDist / dt
        let accelFactor: Double
        switch reachProfile {
        case .standard:
            let normalizedRamp = max(0.0, speed - 0.025)
            accelFactor = min(0.62 + normalizedRamp * 5.2 + normalizedRamp * normalizedRamp * 5.0, 4.20)
        case .compact:
            let normalizedRamp = max(0.0, speed - 0.020)
            accelFactor = min(0.58 + normalizedRamp * 9.5 + normalizedRamp * normalizedRamp * 14.0, 5.80)
        }
        let gainX = sensitivity * accelFactor * displayBounds.width
        let gainY = sensitivity * accelFactor * displayBounds.height

        let next = CursorMapper.clampToScreens(
            CGPoint(x: baseCursor.x + effectiveDX * gainX, y: baseCursor.y + effectiveDY * gainY),
            primary: displayBounds,
            from: baseCursor
        )
        currentCursor = next
        return next
    }

}
