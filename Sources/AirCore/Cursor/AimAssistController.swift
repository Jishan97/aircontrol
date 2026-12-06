import CoreGraphics
import Foundation

/// User-selectable Aim Assist intensity preset.
public enum AimAssistStrength: String, CaseIterable, Sendable, Codable {
    case off = "Off"
    case subtle = "Subtle"
    case strong = "Strong"

    public var isEnabled: Bool {
        self != .off
    }

    public var config: AimAssistConfig {
        switch self {
        case .off:
            return AimAssistConfig()
        case .subtle:
            return AimAssistConfig(
                stabilizeMaxSpeedPxPerSec: 140.0,
                escapeSpeedPxPerSec: 310.0,
                inTargetMinGain: 0.48,
                freeControlMinGain: 0.72,
                tremorDeadZonePx: 1.8,
                breakoutDistancePx: 8.0,
                magnetRadiusPx: 28.0,
                keepLockRadiusPx: 40.0,
                maxApproachPull: 0.12,
                maxInTargetCenterPull: 0.08
            )
        case .strong:
            return AimAssistConfig(
                stabilizeMaxSpeedPxPerSec: 165.0,
                escapeSpeedPxPerSec: 340.0,
                inTargetMinGain: 0.28,
                freeControlMinGain: 0.62,
                tremorDeadZonePx: 2.8,
                breakoutDistancePx: 16.0,
                magnetRadiusPx: 38.0,
                keepLockRadiusPx: 50.0,
                maxApproachPull: 0.20,
                maxInTargetCenterPull: 0.12
            )
        }
    }
}

/// Tuning parameters for console-controller-style Aim Assist on clickable macOS UI controls.
public struct AimAssistConfig: Sendable, Equatable {
    /// Cursor speed (px/s) at or below which full in-target stabilization applies.
    public var stabilizeMaxSpeedPxPerSec: Double
    /// Cursor speed (px/s) at or above which Aim Assist fully disengages so crossing toolbars feels effortless.
    public var escapeSpeedPxPerSec: Double
    /// Minimum movement gain inside standard clickable controls (lower = steadier against mid-air hand tremor).
    public var inTargetMinGain: Double
    /// Minimum movement gain inside free-placement controls (text fields, sliders) so precise edits stay natural.
    public var freeControlMinGain: Double
    /// Raw per-frame pixel jitter below this threshold inside a button is heavily damped to lock aim steady.
    public var tremorDeadZonePx: Double
    /// Cumulative outward travel (px) inside a small button before full breakout release (prevents drift off icons).
    public var breakoutDistancePx: Double
    /// Distance (px) outside a target's edge within which gentle directional magnetic pull engages.
    public var magnetRadiusPx: Double
    /// Expanded hysteresis radius (px) used to keep an existing target lock stable across momentary misses.
    public var keepLockRadiusPx: Double
    /// Grace window (s) to retain the last locked target if an Accessibility probe briefly returns `nil`.
    public var targetPersistenceDuration: TimeInterval
    /// Maximum fractional pull toward target center per frame when approaching slowly.
    public var maxApproachPull: Double
    /// Maximum fractional pull toward target center per frame when hovering nearly still inside a button.
    public var maxInTargetCenterPull: Double

    public init(
        stabilizeMaxSpeedPxPerSec: Double = 165.0,
        escapeSpeedPxPerSec: Double = 340.0,
        inTargetMinGain: Double = 0.28,
        freeControlMinGain: Double = 0.62,
        tremorDeadZonePx: Double = 2.8,
        breakoutDistancePx: Double = 16.0,
        magnetRadiusPx: Double = 38.0,
        keepLockRadiusPx: Double = 50.0,
        targetPersistenceDuration: TimeInterval = 0.18,
        maxApproachPull: Double = 0.20,
        maxInTargetCenterPull: Double = 0.12
    ) {
        self.stabilizeMaxSpeedPxPerSec = stabilizeMaxSpeedPxPerSec
        self.escapeSpeedPxPerSec = escapeSpeedPxPerSec
        self.inTargetMinGain = inTargetMinGain
        self.freeControlMinGain = freeControlMinGain
        self.tremorDeadZonePx = tremorDeadZonePx
        self.breakoutDistancePx = breakoutDistancePx
        self.magnetRadiusPx = magnetRadiusPx
        self.keepLockRadiusPx = keepLockRadiusPx
        self.targetPersistenceDuration = targetPersistenceDuration
        self.maxApproachPull = maxApproachPull
        self.maxInTargetCenterPull = maxInTargetCenterPull
    }
}

/// Output of applying Aim Assist to a single cursor step.
public struct AimAssistResult: Sendable, Equatable {
    /// Final stabilized cursor position in CoreGraphics screen coordinates.
    public let cursorPosition: CGPoint
    /// True when the pointer is actively stabilized / locked onto a clickable UI target.
    public let isLockedOn: Bool
    /// The target currently stabilized onto (including sticky persistence across momentary misses).
    public let effectiveTarget: TargetElementHighlight?
    /// Optional Bubble-Snap click coordinate when cursor is just outside a clickable button's edge.
    public let snappedClickTarget: CGPoint?

    public init(
        cursorPosition: CGPoint,
        isLockedOn: Bool,
        effectiveTarget: TargetElementHighlight? = nil,
        snappedClickTarget: CGPoint?
    ) {
        self.cursorPosition = cursorPosition
        self.isLockedOn = isLockedOn
        self.effectiveTarget = effectiveTarget
        self.snappedClickTarget = snappedClickTarget
    }
}

/// Console-controller-style Aim Assist for mid-air hand pointing:
/// - **In-target stabilization + breakout detent:** heavily damps hand tremor inside clickable controls and holds
///   small icons steady until intentional outward travel or a quick flick breaks free cleanly.
/// - **Sticky target hysteresis:** preserves target lock across brief 1–2 frame Accessibility misses so clicking
///   never drops lock right as you dip your finger.
/// - **Instant escape valve:** fast intentional flicks (`>= escapeSpeedPxPerSec`) disengage completely (`1.0x`).
/// - **Directional magnetic pull:** gently guides the pointer toward nearby buttons *only* when slowing down toward them
///   (never pulls backward when moving away, and never centers wide text fields or sliders).
public struct AimAssistController: Sendable {
    public var config: AimAssistConfig

    private var lockedTarget: TargetElementHighlight?
    private var lastTargetSeenTime: TimeInterval = 0
    private var breakoutAccumulator: Double = 0

    private static let freePlacementRoles: Set<String> = [
        "AXTextField", "AXSearchField", "AXComboBox", "AXSlider", "AXIncrementor",
    ]

    public init(config: AimAssistConfig = AimAssistConfig()) {
        self.config = config
    }

    public mutating func reset() {
        lockedTarget = nil
        lastTargetSeenTime = 0
        breakoutAccumulator = 0
    }

    public mutating func apply(
        rawTarget: CGPoint,
        previousPoint: CGPoint,
        dt: TimeInterval,
        target: TargetElementHighlight?,
        timestamp: TimeInterval = 0,
        isDragging: Bool = false,
        enabled: Bool = true
    ) -> AimAssistResult {
        guard enabled, !isDragging else {
            reset()
            return AimAssistResult(cursorPosition: rawTarget, isLockedOn: false, effectiveTarget: nil, snappedClickTarget: nil)
        }

        let safeDT = min(max(dt, 1.0 / 240.0), 0.1)
        let rawDX = Double(rawTarget.x - previousPoint.x)
        let rawDY = Double(rawTarget.y - previousPoint.y)
        let rawDist = hypot(rawDX, rawDY)
        let rawSpeed = rawDist / safeDT

        // Fast escape valve: completely hands-off when moving briskly across the screen or flicking off a button.
        let escapeSpan = max(config.escapeSpeedPxPerSec - config.stabilizeMaxSpeedPxPerSec, 1.0)
        let slowFactor = 1.0 - min(max((rawSpeed - config.stabilizeMaxSpeedPxPerSec) / escapeSpan, 0.0), 1.0)
        if slowFactor <= 0.001 {
            reset()
            return AimAssistResult(cursorPosition: rawTarget, isLockedOn: false, effectiveTarget: nil, snappedClickTarget: nil)
        }

        // Resolve sticky hysteresis target: keep locked target across brief misses or adjacent-button flicker.
        let resolvedTarget = resolveTarget(incoming: target, cursor: previousPoint, timestamp: timestamp)
        guard let activeTarget = resolvedTarget else {
            breakoutAccumulator = 0
            return AimAssistResult(cursorPosition: rawTarget, isLockedOn: false, effectiveTarget: nil, snappedClickTarget: nil)
        }

        let allowsCenterPull = !Self.freePlacementRoles.contains(activeTarget.role)
        let isInside = activeTarget.frame.contains(previousPoint) || activeTarget.frame.contains(rawTarget)
        let isCompactControl = allowsCenterPull && activeTarget.frame.width <= 180 && activeTarget.frame.height <= 80
        // Only small icons get pulled to their centre; on anything bigger the pointer would drift
        // far from where the user is pointing.
        let isSmallIcon = allowsCenterPull && activeTarget.frame.width <= Self.smallIconSize.width
            && activeTarget.frame.height <= Self.smallIconSize.height

        if isInside {
            let toCenterX = Double(activeTarget.center.x - previousPoint.x)
            let toCenterY = Double(activeTarget.center.y - previousPoint.y)
            let distToCenter = hypot(toCenterX, toCenterY)
            let dotTowardCenter: Double
            if rawDist > 0.5 && distToCenter > 0.5 {
                dotTowardCenter = (rawDX * toCenterX + rawDY * toCenterY) / (rawDist * distToCenter)
            } else {
                dotTowardCenter = 1.0
            }

            // Update breakout accumulator for compact buttons: outward intent accumulates, stillness/inward decays.
            if isCompactControl && rawDist >= config.tremorDeadZonePx && dotTowardCenter < 0.0 {
                breakoutAccumulator = min(breakoutAccumulator + rawDist, config.breakoutDistancePx * 1.5)
            } else {
                breakoutAccumulator = max(0, breakoutAccumulator - 1.8)
            }

            let breakoutRatio = config.breakoutDistancePx > 0
                ? min(max(breakoutAccumulator / config.breakoutDistancePx, 0.0), 1.0)
                : 1.0

            let minGain = allowsCenterPull ? config.inTargetMinGain : config.freeControlMinGain
            let effectiveSlow = slowFactor * (1.0 - breakoutRatio * 0.85)
            let gain: Double
            if rawDist < config.tremorDeadZonePx && slowFactor > 0.65 && breakoutRatio < 0.5 {
                // Near-complete micro-tremor lock inside the button so mid-air hand shake vanishes.
                gain = allowsCenterPull ? 0.10 : 0.32
            } else {
                gain = 1.0 - (1.0 - minGain) * effectiveSlow
            }

            var nextX = Double(previousPoint.x) + rawDX * gain
            var nextY = Double(previousPoint.y) + rawDY * gain

            // Subtle centering nudge only when hovering nearly still or moving inward (never resists breakout).
            if isSmallIcon && rawSpeed < 95.0 && breakoutRatio < 0.35 && distToCenter > 1.0 && (rawDist < 1.5 || dotTowardCenter >= 0.0) {
                let pull = config.maxInTargetCenterPull * slowFactor
                nextX += (Double(activeTarget.center.x) - nextX) * pull
                nextY += (Double(activeTarget.center.y) - nextY) * pull
            }

            lockedTarget = activeTarget
            if target != nil {
                lastTargetSeenTime = timestamp
            }

            return AimAssistResult(
                cursorPosition: CGPoint(x: nextX, y: nextY),
                isLockedOn: slowFactor > 0.25 && breakoutRatio < 0.85,
                effectiveTarget: activeTarget,
                snappedClickTarget: nil
            )
        }

        // Cursor is outside the target frame: check edge proximity & directional alignment.
        breakoutAccumulator = 0
        let edgeDist = Self.edgeDistance(from: previousPoint, to: activeTarget.frame)
        let activeRadius = (lockedTarget == activeTarget) ? config.keepLockRadiusPx : config.magnetRadiusPx
        guard edgeDist <= activeRadius else {
            lockedTarget = nil
            return AimAssistResult(cursorPosition: rawTarget, isLockedOn: false, effectiveTarget: nil, snappedClickTarget: nil)
        }

        let toCenterX = Double(activeTarget.center.x - previousPoint.x)
        let toCenterY = Double(activeTarget.center.y - previousPoint.y)
        let distToCenter = hypot(toCenterX, toCenterY)
        let dot: Double
        if rawDist > 0.5 && distToCenter > 0.5 {
            dot = (rawDX * toCenterX + rawDY * toCenterY) / (rawDist * distToCenter)
        } else {
            dot = 0.0
        }

        // Never pull backward or slow down if the user is deliberately moving AWAY from the nearby target!
        if rawDist > 1.2 && dot < 0.15 {
            lockedTarget = nil
            return AimAssistResult(cursorPosition: rawTarget, isLockedOn: false, effectiveTarget: nil, snappedClickTarget: nil)
        }

        let proximity = 1.0 - min(edgeDist / max(activeRadius, 1.0), 1.0)
        let frictionGain = 1.0 - (0.36 * slowFactor * proximity)

        var nextX = Double(previousPoint.x) + rawDX * frictionGain
        var nextY = Double(previousPoint.y) + rawDY * frictionGain

        if allowsCenterPull && distToCenter > 1.0 {
            // Pull toward the nearest point just inside the target, not its centre.
            let pullPoint = Self.nearestPointInside(activeTarget.frame, to: previousPoint, inset: 4)
            let alignFactor = rawDist > 1.2 ? max(dot, 0.0) : 0.45
            let pullFraction = config.maxApproachPull * alignFactor * slowFactor * (0.35 + 0.65 * proximity)
            nextX += (Double(pullPoint.x) - nextX) * pullFraction
            nextY += (Double(pullPoint.y) - nextY) * pullFraction
        }

        let locked = allowsCenterPull && edgeDist <= activeRadius * 0.92 && slowFactor > 0.25
        if locked {
            lockedTarget = activeTarget
            if target != nil {
                lastTargetSeenTime = timestamp
            }
        }
        // Click just inside the target's edge nearest the pointer, never its far-away centre:
        // a click lands at most about one magnet radius from where the user pointed.
        let snapped = allowsCenterPull
            ? Self.nearestPointInside(activeTarget.frame, to: CGPoint(x: nextX, y: nextY), inset: 4)
            : nil

        return AimAssistResult(
            cursorPosition: CGPoint(x: nextX, y: nextY),
            isLockedOn: locked,
            effectiveTarget: activeTarget,
            snappedClickTarget: snapped
        )
    }

    /// Targets up to this size are small icons that the pointer may settle to the centre of.
    public static let smallIconSize = CGSize(width: 64, height: 44)

    /// The point of `frame` (shrunk by `inset` when it's big enough) closest to `point`.
    public static func nearestPointInside(_ frame: CGRect, to point: CGPoint, inset: CGFloat) -> CGPoint {
        guard frame.width > inset * 2, frame.height > inset * 2 else {
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        let inner = frame.insetBy(dx: inset, dy: inset)
        return CGPoint(
            x: min(max(point.x, inner.minX), inner.maxX),
            y: min(max(point.y, inner.minY), inner.maxY)
        )
    }

    private mutating func resolveTarget(
        incoming: TargetElementHighlight?,
        cursor: CGPoint,
        timestamp: TimeInterval
    ) -> TargetElementHighlight? {
        if let incoming {
            // If we're already locked inside a previous target and the new candidate doesn't contain cursor,
            // stay locked to prevent jittering between adjacent toolbar icons.
            if let existing = lockedTarget,
               existing != incoming,
               existing.frame.contains(cursor),
               !incoming.frame.contains(cursor) {
                return existing
            }
            if lockedTarget != incoming {
                breakoutAccumulator = 0
            }
            lockedTarget = incoming
            lastTargetSeenTime = timestamp
            return incoming
        }

        // Incoming is nil: keep the previously locked target briefly if cursor is still within keep-lock hysteresis.
        guard let existing = lockedTarget else { return nil }
        let elapsed = timestamp >= lastTargetSeenTime ? (timestamp - lastTargetSeenTime) : 0
        if elapsed <= config.targetPersistenceDuration,
           Self.edgeDistance(from: cursor, to: existing.frame) <= config.keepLockRadiusPx {
            return existing
        }

        lockedTarget = nil
        breakoutAccumulator = 0
        return nil
    }

    private static func edgeDistance(from point: CGPoint, to rect: CGRect) -> Double {
        let clampedX = min(max(point.x, rect.minX), rect.maxX)
        let clampedY = min(max(point.y, rect.minY), rect.maxY)
        return Double(hypot(point.x - clampedX, point.y - clampedY))
    }
}
