import AirCore
import CoreGraphics
import Foundation
import Testing

@Suite("IndexPointEngine")
struct IndexPointEngineTests {
    private let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)

    private enum PoseSpec {
        case pointing
        case openPalm
        case fist
    }

    private func makeFrame(
        timestamp: TimeInterval,
        x: Double = 0.50,
        y: Double = 0.50,
        pose: PoseSpec = .pointing,
        thumbIndexRatio: Double? = 0.75
    ) -> HandFrame {
        let scale = 0.25
        let wrist = HandJoint(x: x, y: y + scale, confidence: 0.95)
        let indexMCP = HandJoint(x: x - 0.04, y: y, confidence: 0.95)
        let middleMCP = HandJoint(x: x, y: y, confidence: 0.95)
        let ringMCP = HandJoint(x: x + 0.04, y: y, confidence: 0.95)
        let littleMCP = HandJoint(x: x + 0.08, y: y + 0.01, confidence: 0.95)

        let indexPIP = HandJoint(x: indexMCP.x, y: y - 0.08, confidence: 0.95)
        let middlePIP = HandJoint(x: middleMCP.x, y: y - 0.09, confidence: 0.95)
        let ringPIP = HandJoint(x: ringMCP.x, y: y - 0.08, confidence: 0.95)

        let indexTip: HandJoint
        let middleTip: HandJoint
        let ringTip: HandJoint

        switch pose {
        case .pointing:
            indexTip = HandJoint(x: indexMCP.x, y: y - 0.18, confidence: 0.95)
            middleTip = HandJoint(x: middleMCP.x, y: y + 0.02, confidence: 0.95) // curled
            ringTip = HandJoint(x: ringMCP.x, y: y + 0.03, confidence: 0.95) // curled
        case .openPalm:
            indexTip = HandJoint(x: indexMCP.x, y: y - 0.18, confidence: 0.95)
            middleTip = HandJoint(x: middleMCP.x, y: y - 0.19, confidence: 0.95)
            ringTip = HandJoint(x: ringMCP.x, y: y - 0.17, confidence: 0.95)
        case .fist:
            indexTip = HandJoint(x: indexMCP.x, y: y + 0.04, confidence: 0.95)
            middleTip = HandJoint(x: middleMCP.x, y: y + 0.04, confidence: 0.95)
            ringTip = HandJoint(x: ringMCP.x, y: y + 0.04, confidence: 0.95)
        }

        var joints: [HandJointName: HandJoint] = [
            .wrist: wrist,
            .indexMCP: indexMCP,
            .indexPIP: indexPIP,
            .indexTip: indexTip,
            .middleMCP: middleMCP,
            .middlePIP: middlePIP,
            .middleTip: middleTip,
            .ringMCP: ringMCP,
            .ringPIP: ringPIP,
            .ringTip: ringTip,
            .littleMCP: littleMCP,
        ]

        if let ratio = thumbIndexRatio {
            joints[.thumbTip] = HandJoint(x: indexTip.x - ratio * scale, y: indexTip.y, confidence: 0.95)
        } else {
            joints[.thumbTip] = HandJoint(x: indexTip.x, y: indexTip.y, confidence: 0.10)
        }

        return HandFrame(timestamp: timestamp, joints: joints, inferenceDurationMs: 4.0)
    }

    @Test("Index pointing moves cursor and open palm freezes cursor without jumping")
    func pointingMovesAndOpenPalmFreezes() {
        var engine = IndexPointEngine()
        let seed = CGPoint(x: 600, y: 400)

        let u0 = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, pose: .pointing), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        let u1 = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.55, pose: .pointing), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        #expect(u0.visualState == .tracking)
        #expect(u1.visualState == .tracking)
        let moved = u1.cursorPosition ?? .zero
        #expect(moved.x > seed.x)
        #expect(u1.events.isEmpty)

        // Open palm -> freezes cursor even if hand moves across camera
        let paused = engine.process(frame: makeFrame(timestamp: 0.08, x: 0.30, pose: .openPalm), displayBounds: bounds, seedCursor: seed, timestamp: 0.08)
        #expect(paused.visualState == .clutched)
        #expect(paused.cursorPosition == moved)
        #expect(paused.events.isEmpty)

        // Resume pointing from new location -> resumes cleanly from `moved` with zero jump
        let resumed = engine.process(frame: makeFrame(timestamp: 0.12, x: 0.30, pose: .pointing), displayBounds: bounds, seedCursor: seed, timestamp: 0.12)
        #expect(resumed.visualState == .tracking)
        #expect(resumed.cursorPosition == moved)
    }

    @Test("Pinching from pointing locks cursor and emits leftClick on explicit open")
    func pinchFromPointingClicksCleanly() {
        var engine = IndexPointEngine()
        let seed = CGPoint(x: 500, y: 300)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, pose: .pointing), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        // Start pinch — cursor locks even if hand shifts slightly
        let p1 = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.53, pose: .pointing, thumbIndexRatio: 0.18), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        #expect(p1.visualState == .leftPinched)
        #expect(p1.cursorPosition == seed)

        // Brief occlusion (nil ratio) while pinched does NOT prematurely click
        let occ = engine.process(frame: makeFrame(timestamp: 0.08, x: 0.54, pose: .pointing, thumbIndexRatio: nil), displayBounds: bounds, seedCursor: seed, timestamp: 0.08)
        #expect(occ.visualState == .leftPinched)
        #expect(occ.events.isEmpty)

        // Explicitly open -> emits single leftClick at locked seed
        let click = engine.process(frame: makeFrame(timestamp: 0.12, x: 0.54, pose: .pointing, thumbIndexRatio: 0.75), displayBounds: bounds, seedCursor: seed, timestamp: 0.12)
        #expect(click.events == [.leftClick(seed)])
        #expect(click.visualState == .leftClicked)
    }

    @Test("Two quick pinches emit leftClick then leftDoubleClick")
    func twoQuickPinchesDoubleClick() {
        var engine = IndexPointEngine()
        let seed = CGPoint(x: 450, y: 350)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, pose: .pointing), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, pose: .pointing, thumbIndexRatio: 0.16), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        let first = engine.process(frame: makeFrame(timestamp: 0.10, pose: .pointing, thumbIndexRatio: 0.75), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        #expect(first.events == [.leftClick(seed)])

        _ = engine.process(frame: makeFrame(timestamp: 0.18, pose: .pointing, thumbIndexRatio: 0.16), displayBounds: bounds, seedCursor: seed, timestamp: 0.18)
        let second = engine.process(frame: makeFrame(timestamp: 0.25, pose: .pointing, thumbIndexRatio: 0.75), displayBounds: bounds, seedCursor: seed, timestamp: 0.25)
        #expect(second.events == [.leftDoubleClick(seed)])
        #expect(second.visualState == .doubleClicked)
    }

    @Test("Holding pinch past dragHoldDuration enters drag and survives brief occlusion")
    func pinchHoldDragsAndSurvivesOcclusion() {
        var engine = IndexPointEngine()
        let seed = CGPoint(x: 400, y: 300)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, pose: .pointing), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, x: 0.50, pose: .pointing, thumbIndexRatio: 0.16), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)

        let dragStart = engine.process(frame: makeFrame(timestamp: 0.42, x: 0.50, pose: .pointing, thumbIndexRatio: 0.18), displayBounds: bounds, seedCursor: seed, timestamp: 0.42)
        #expect(dragStart.visualState == .dragging)
        #expect(dragStart.events == [.leftDragBegan(seed)])

        // Move while occluded for 1 frame -> still dragging!
        let dragMove = engine.process(frame: makeFrame(timestamp: 0.46, x: 0.56, pose: .pointing, thumbIndexRatio: nil), displayBounds: bounds, seedCursor: seed, timestamp: 0.46)
        #expect(dragMove.visualState == .dragging)
        #expect(dragMove.events.contains { if case .leftDragMoved = $0 { return true }; return false })

        // Release cleanly for >= dragReleaseConfirmDuration
        _ = engine.process(frame: makeFrame(timestamp: 0.52, x: 0.56, pose: .pointing, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.52)
        let dragEnd = engine.process(frame: makeFrame(timestamp: 0.60, x: 0.56, pose: .pointing, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.60)
        #expect(dragEnd.events.contains { if case .leftDragEnded = $0 { return true }; return false })
    }

    @Test("Curled middle finger touching thumb during Index Point never triggers phantom right-click")
    func curledMiddleNeverTriggersRightClick() {
        var engine = IndexPointEngine()
        let seed = CGPoint(x: 500, y: 350)

        // Build pointing frames where thumb tip sits directly on top of the curled middle tip
        func pointingWithThumbNearMiddle(timestamp: TimeInterval, x: Double) -> HandFrame {
            let scale = 0.25
            let wrist = HandJoint(x: x, y: 0.5 + scale, confidence: 0.95)
            let indexMCP = HandJoint(x: x - 0.04, y: 0.5, confidence: 0.95)
            let indexPIP = HandJoint(x: x - 0.04, y: 0.42, confidence: 0.95)
            let indexTip = HandJoint(x: x - 0.04, y: 0.32, confidence: 0.95)
            let middleMCP = HandJoint(x: x, y: 0.5, confidence: 0.95)
            let middlePIP = HandJoint(x: x, y: 0.41, confidence: 0.95)
            let middleTip = HandJoint(x: x, y: 0.53, confidence: 0.95)
            let thumbTip = HandJoint(x: x - 0.01, y: 0.52, confidence: 0.95) // touching curled middleTip!
            return HandFrame(
                timestamp: timestamp,
                joints: [
                    .wrist: wrist, .indexMCP: indexMCP, .indexPIP: indexPIP, .indexTip: indexTip,
                    .middleMCP: middleMCP, .middlePIP: middlePIP, .middleTip: middleTip,
                    .ringMCP: HandJoint(x: x + 0.04, y: 0.5, confidence: 0.95),
                    .ringPIP: HandJoint(x: x + 0.04, y: 0.42, confidence: 0.95),
                    .ringTip: HandJoint(x: x + 0.04, y: 0.54, confidence: 0.95),
                    .littleMCP: HandJoint(x: x + 0.08, y: 0.51, confidence: 0.95),
                    .thumbTip: thumbTip,
                ],
                inferenceDurationMs: 4.0
            )
        }

        let u1 = engine.process(frame: pointingWithThumbNearMiddle(timestamp: 0.00, x: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        let u2 = engine.process(frame: pointingWithThumbNearMiddle(timestamp: 0.06, x: 0.52), displayBounds: bounds, seedCursor: seed, timestamp: 0.06)
        let u3 = engine.process(frame: pointingWithThumbNearMiddle(timestamp: 0.14, x: 0.54), displayBounds: bounds, seedCursor: seed, timestamp: 0.14)

        #expect(u1.events.isEmpty && u2.events.isEmpty && u3.events.isEmpty)
        #expect(u2.visualState == .tracking)
        #expect(u3.visualState == .tracking)
    }

    @Test("Pre-pinch approach brake freezes cursor before index curls down to click")
    func prePinchApproachFreezesCursor() {
        var engine = IndexPointEngine()
        let seed = CGPoint(x: 500, y: 350)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, pose: .pointing, thumbIndexRatio: 0.75), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        // Ratio drops into approach zone (0.31, between close=0.25 and open=0.37) while index shifts slightly
        let approaching = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.54, pose: .pointing, thumbIndexRatio: 0.31), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        #expect(approaching.visualState == .pinchApproaching)
        #expect(approaching.cursorPosition == seed)
        #expect(approaching.events.isEmpty)
    }
}
