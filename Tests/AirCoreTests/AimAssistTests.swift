import AirCore
import CoreGraphics
import Foundation
import Testing

@Suite("AimAssistController")
struct AimAssistTests {
    private let button = TargetElementHighlight(
        frame: CGRect(x: 460, y: 280, width: 80, height: 36),
        role: "AXButton",
        label: "Submit"
    )

    private let textField = TargetElementHighlight(
        frame: CGRect(x: 300, y: 280, width: 320, height: 32),
        role: "AXTextField",
        label: "Search"
    )

    @Test("Micro-tremor inside a clickable button is heavily stabilized and locks on")
    func inTargetTremorStabilized() {
        var assist = AimAssistController(config: AimAssistStrength.strong.config)
        let prev = CGPoint(x: 500, y: 298)
        let rawJitter = CGPoint(x: 501.6, y: 299.1)

        let result = assist.apply(
            rawTarget: rawJitter,
            previousPoint: prev,
            dt: 1.0 / 30.0,
            target: button,
            timestamp: 1.0,
            isDragging: false,
            enabled: true
        )

        #expect(result.isLockedOn)
        #expect(result.effectiveTarget == button)
        #expect(result.snappedClickTarget == nil)
        let movedDist = hypot(result.cursorPosition.x - prev.x, result.cursorPosition.y - prev.y)
        let rawDist = hypot(rawJitter.x - prev.x, rawJitter.y - prev.y)
        #expect(movedDist < rawDist * 0.30)
    }

    @Test("Fast intentional flicks escape Aim Assist completely at 1.0x with zero stickiness")
    func fastFlickEscapesCleanly() {
        var assist = AimAssistController(config: AimAssistStrength.strong.config)
        let prev = CGPoint(x: 500, y: 298)
        let rawFast = CGPoint(x: 518, y: 298)

        let result = assist.apply(
            rawTarget: rawFast,
            previousPoint: prev,
            dt: 1.0 / 30.0,
            target: button,
            timestamp: 1.0,
            isDragging: false,
            enabled: true
        )

        #expect(!result.isLockedOn)
        #expect(result.cursorPosition == rawFast)
        #expect(result.snappedClickTarget == nil)
    }

    @Test("Approaching a nearby button gently pulls toward center; moving away never pulls backward")
    func directionalMagneticPullOnlyOnApproach() {
        var assist = AimAssistController(config: AimAssistStrength.strong.config)
        let prev = CGPoint(x: 444, y: 298)

        let towardRaw = CGPoint(x: 447, y: 298)
        let approach = assist.apply(
            rawTarget: towardRaw,
            previousPoint: prev,
            dt: 1.0 / 30.0,
            target: button,
            timestamp: 1.0,
            isDragging: false,
            enabled: true
        )
        #expect(approach.isLockedOn)
        // The click lands just inside the button, near the pointer, never at its far centre.
        if let snapped = approach.snappedClickTarget {
            #expect(button.frame.contains(snapped))
            #expect(hypot(snapped.x - approach.cursorPosition.x, snapped.y - approach.cursorPosition.y)
                    <= AimAssistStrength.strong.config.magnetRadiusPx + 6)
        } else {
            Issue.record("Expected a snapped click target")
        }
        #expect(approach.cursorPosition.x > towardRaw.x)

        let awayRaw = CGPoint(x: 441, y: 298)
        let retreat = assist.apply(
            rawTarget: awayRaw,
            previousPoint: prev,
            dt: 1.0 / 30.0,
            target: button,
            timestamp: 1.033,
            isDragging: false,
            enabled: true
        )
        #expect(!retreat.isLockedOn)
        #expect(retreat.cursorPosition == awayRaw)
        #expect(retreat.snappedClickTarget == nil)
    }

    @Test("Sticky target hysteresis holds lock across brief nil Accessibility probes")
    func stickyPersistenceHoldsAcrossBriefMiss() {
        var assist = AimAssistController(config: AimAssistStrength.strong.config)
        let pt = CGPoint(x: 500, y: 298)

        let locked = assist.apply(rawTarget: CGPoint(x: 500.5, y: 298), previousPoint: pt, dt: 1.0 / 30.0, target: button, timestamp: 1.00)
        #expect(locked.isLockedOn)
        #expect(locked.effectiveTarget == button)

        // 60ms later, AX probe momentarily returns nil -> lock stays alive!
        let persisted = assist.apply(rawTarget: CGPoint(x: 501.0, y: 298), previousPoint: locked.cursorPosition, dt: 1.0 / 30.0, target: nil, timestamp: 1.06)
        #expect(persisted.isLockedOn)
        #expect(persisted.effectiveTarget == button)

        // 300ms after last seen (> 0.18s persistence) -> releases cleanly
        let expired = assist.apply(rawTarget: CGPoint(x: 501.0, y: 298), previousPoint: persisted.cursorPosition, dt: 1.0 / 30.0, target: nil, timestamp: 1.35)
        #expect(!expired.isLockedOn)
        #expect(expired.effectiveTarget == nil)
    }

    @Test("Compact button breakout detent cushions first outward drift then releases smoothly")
    func breakoutDetentReleasesOnSustainedOutwardMove() {
        var assist = AimAssistController(config: AimAssistStrength.strong.config)
        var cursor = CGPoint(x: 505, y: 298) // slightly right of center inside button

        // First outward step (4px right, moving away from center x=500): heavily cushioned
        let step1 = assist.apply(rawTarget: CGPoint(x: cursor.x + 4, y: cursor.y), previousPoint: cursor, dt: 1.0 / 30.0, target: button, timestamp: 1.00)
        let delta1 = step1.cursorPosition.x - cursor.x
        #expect(delta1 < 2.0)
        cursor = step1.cursorPosition

        // Sustained deliberate outward push across 5 frames accumulates past breakoutDistancePx (16px) -> high gain!
        var lastDelta: CGFloat = 0
        for i in 1...6 {
            let res = assist.apply(
                rawTarget: CGPoint(x: cursor.x + 4, y: cursor.y),
                previousPoint: cursor,
                dt: 1.0 / 30.0,
                target: button,
                timestamp: 1.00 + Double(i) * 0.033
            )
            lastDelta = res.cursorPosition.x - cursor.x
            cursor = res.cursorPosition
        }
        #expect(lastDelta > delta1 * 2.0)
    }

    @Test("Wide text fields never pull cursor toward center so caret placement stays accurate")
    func textFieldsNeverPullToCenter() {
        var assist = AimAssistController(config: AimAssistStrength.strong.config)
        let prev = CGPoint(x: 320, y: 296)
        let raw = CGPoint(x: 320.5, y: 296)

        let result = assist.apply(rawTarget: raw, previousPoint: prev, dt: 1.0 / 30.0, target: textField, timestamp: 1.0)
        #expect(result.snappedClickTarget == nil)
        #expect(result.cursorPosition.x < 321.0)
    }

    @Test("Dragging or disabling Aim Assist passes raw cursor through 1:1")
    func dragAndDisabledBypass() {
        var assist = AimAssistController(config: AimAssistStrength.strong.config)
        let prev = CGPoint(x: 500, y: 298)
        let raw = CGPoint(x: 502, y: 299)

        let dragging = assist.apply(rawTarget: raw, previousPoint: prev, dt: 1.0 / 30.0, target: button, timestamp: 1.0, isDragging: true, enabled: true)
        #expect(dragging.cursorPosition == raw)
        #expect(!dragging.isLockedOn)

        let disabled = assist.apply(rawTarget: raw, previousPoint: prev, dt: 1.0 / 30.0, target: button, timestamp: 1.033, isDragging: false, enabled: false)
        #expect(disabled.cursorPosition == raw)
        #expect(!disabled.isLockedOn)
    }

    @Test("In-memory nearestTarget picks smallest nested button inside and closest edge outside")
    func inMemoryNearestTargetLookup() {
        let outerRow = TargetElementHighlight(frame: CGRect(x: 100, y: 100, width: 300, height: 40), role: "AXRow", label: "Row")
        let closeIcon = TargetElementHighlight(frame: CGRect(x: 372, y: 110, width: 20, height: 20), role: "AXButton", label: "Close")
        let farButton = TargetElementHighlight(frame: CGRect(x: 600, y: 100, width: 80, height: 32), role: "AXButton", label: "Far")

        // Inside both outerRow and closeIcon -> smallest-area icon wins!
        let inside = AccessibilityContextReader.nearestTarget(to: CGPoint(x: 380, y: 120), in: [outerRow, closeIcon, farButton], searchRadius: 40)
        #expect(inside == closeIcon)

        // 15px outside closeIcon -> finds closeIcon, ignores farButton
        let nearby = AccessibilityContextReader.nearestTarget(to: CGPoint(x: 405, y: 120), in: [closeIcon, farButton], searchRadius: 40)
        #expect(nearby == closeIcon)
    }

    @Test("MouseHandEngine integrates Aim Assist lock-on and snaps nearby button clicks cleanly")
    func mouseHandEngineAimAssistIntegration() {
        var engine = MouseHandEngine(config: MouseHandConfig(aimAssistStrength: .subtle))
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let seed = CGPoint(x: 446, y: 298)

        func makeOpenFrame(t: TimeInterval, x: Double, indexRatio: Double = 0.92) -> HandFrame {
            let scale = 0.25
            let wrist = HandJoint(x: x, y: 0.50 + scale, confidence: 0.95)
            let middleTipDist = 1.80 * scale
            let indexDist = indexRatio * middleTipDist
            let indexMCP = HandJoint(x: x - 0.04, y: 0.50, confidence: 0.95)
            let dx = indexMCP.x - wrist.x
            let dy = sqrt(max(indexDist * indexDist - dx * dx, 0.0001))
            return HandFrame(
                timestamp: t,
                joints: [
                    .wrist: wrist,
                    .indexMCP: indexMCP,
                    .indexPIP: HandJoint(x: indexMCP.x, y: 0.42, confidence: 0.95),
                    .indexTip: HandJoint(x: indexMCP.x, y: wrist.y - dy, confidence: 0.95),
                    .middleMCP: HandJoint(x: x, y: 0.50, confidence: 0.95),
                    .middlePIP: HandJoint(x: x, y: 0.41, confidence: 0.95),
                    .middleTip: HandJoint(x: x, y: wrist.y - middleTipDist, confidence: 0.95),
                    .ringMCP: HandJoint(x: x + 0.04, y: 0.50, confidence: 0.95),
                    .ringPIP: HandJoint(x: x + 0.04, y: 0.42, confidence: 0.95),
                    .ringTip: HandJoint(x: x + 0.04, y: wrist.y - 1.72 * scale, confidence: 0.95),
                    .littleMCP: HandJoint(x: x + 0.08, y: 0.51, confidence: 0.95),
                    .littlePIP: HandJoint(x: x + 0.08, y: 0.44, confidence: 0.95),
                    .littleTip: HandJoint(x: x + 0.08, y: wrist.y - 1.46 * scale, confidence: 0.95),
                ],
                inferenceDurationMs: 4.0
            )
        }

        _ = engine.process(frame: makeOpenFrame(t: 0.00, x: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.00, targetHighlight: button)
        _ = engine.process(frame: makeOpenFrame(t: 0.033, x: 0.5008), displayBounds: bounds, seedCursor: seed, timestamp: 0.033, targetHighlight: button)
        #expect(engine.isAimLocked)

        _ = engine.process(frame: makeOpenFrame(t: 0.066, x: 0.5008, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.066, targetHighlight: button)
        let release = engine.process(frame: makeOpenFrame(t: 0.140, x: 0.5008, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.140, targetHighlight: button)
        guard case .leftClick(let point)? = release.events.first, release.events.count == 1 else {
            Issue.record("Expected one left click, got \(release.events)")
            return
        }
        #expect(button.frame.contains(point))
    }

    @Test("On a large button the pointer never drifts far from where the hand points")
    func largeTargetDriftIsBounded() {
        let wide = TargetElementHighlight(frame: CGRect(x: 400, y: 280, width: 620, height: 140), role: "AXButton", label: "Big")
        let radius = AimAssistStrength.strong.config.magnetRadiusPx

        // Hovering still just inside the left edge for one second.
        var assist = AimAssistController(config: AimAssistStrength.strong.config)
        let hand = CGPoint(x: 410, y: 300)
        var pointer = hand
        var t = 1.0
        for _ in 0..<30 {
            pointer = assist.apply(rawTarget: hand, previousPoint: pointer, dt: 1.0 / 30.0, target: wide,
                                   timestamp: t, isDragging: false, enabled: true).cursorPosition
            t += 1.0 / 30.0
        }
        #expect(hypot(pointer.x - hand.x, pointer.y - hand.y) < 12)

        // Resting just outside the left edge: pulled at most to the edge, and the click lands there.
        assist = AimAssistController(config: AimAssistStrength.strong.config)
        let outside = CGPoint(x: 392, y: 300)
        pointer = outside
        var lastSnap: CGPoint?
        for _ in 0..<30 {
            let result = assist.apply(rawTarget: outside, previousPoint: pointer, dt: 1.0 / 30.0, target: wide,
                                      timestamp: t, isDragging: false, enabled: true)
            pointer = result.cursorPosition
            lastSnap = result.snappedClickTarget ?? lastSnap
            t += 1.0 / 30.0
        }
        #expect(hypot(pointer.x - outside.x, pointer.y - outside.y) <= radius + 6)
        if let snap = lastSnap {
            #expect(hypot(snap.x - outside.x, snap.y - outside.y) <= radius + 6)
        }
    }

    @Test("Aim Assist never moves a click to the far side of a large button")
    func clickDisplacementIsBounded() {
        let wide = CGRect(x: 400, y: 280, width: 620, height: 140)
        let point = AimAssistController.nearestPointInside(wide, to: CGPoint(x: 390, y: 300), inset: 4)
        #expect(point == CGPoint(x: 404, y: 300))
        #expect(hypot(point.x - 390, point.y - 300) < 20)
    }
}
