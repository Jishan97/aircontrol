import AirCore
import CoreGraphics
import Foundation
import Testing

@Suite("PinchGestureEngine")
struct PinchGestureEngineTests {
    private func makeFrame(
        timestamp: TimeInterval,
        thumbIndexRatio: Double = 0.80,
        thumbMiddleRatio: Double = 0.85,
        palmWidthRatio: Double = 0.45,
        fist: Bool = false
    ) -> HandFrame {
        let scale = 0.30
        let wrist = HandJoint(x: 0.5, y: 0.8, confidence: 0.95)
        let middleMCP = HandJoint(x: 0.5, y: 0.5, confidence: 0.95)
        let indexMCP = HandJoint(x: 0.5 - (palmWidthRatio * scale * 0.5), y: 0.52, confidence: 0.95)
        let littleMCP = HandJoint(x: 0.5 + (palmWidthRatio * scale * 0.5), y: 0.52, confidence: 0.95)
        let thumbTip = HandJoint(x: 0.40, y: 0.40, confidence: 0.95)

        let indexTip: HandJoint
        let middleTip: HandJoint
        let ringTip: HandJoint
        let littleTip: HandJoint
        let indexPIP: HandJoint
        let middlePIP: HandJoint
        let ringPIP: HandJoint
        let littlePIP: HandJoint

        if fist {
            indexPIP = HandJoint(x: 0.45, y: 0.48, confidence: 0.95)
            middlePIP = HandJoint(x: 0.50, y: 0.46, confidence: 0.95)
            ringPIP = HandJoint(x: 0.55, y: 0.48, confidence: 0.95)
            littlePIP = HandJoint(x: 0.60, y: 0.50, confidence: 0.95)

            indexTip = HandJoint(x: 0.46, y: 0.62, confidence: 0.95)
            middleTip = HandJoint(x: 0.50, y: 0.62, confidence: 0.95)
            ringTip = HandJoint(x: 0.54, y: 0.62, confidence: 0.95)
            littleTip = HandJoint(x: 0.58, y: 0.64, confidence: 0.95)
        } else {
            indexPIP = HandJoint(x: 0.45, y: 0.45, confidence: 0.95)
            middlePIP = HandJoint(x: 0.50, y: 0.43, confidence: 0.95)
            ringPIP = HandJoint(x: 0.55, y: 0.45, confidence: 0.95)
            littlePIP = HandJoint(x: 0.60, y: 0.47, confidence: 0.95)

            indexTip = HandJoint(x: thumbTip.x + thumbIndexRatio * scale, y: thumbTip.y, confidence: 0.95)
            middleTip = HandJoint(x: thumbTip.x, y: thumbTip.y - thumbMiddleRatio * scale, confidence: 0.95)
            ringTip = HandJoint(x: 0.55, y: 0.30, confidence: 0.95)
            littleTip = HandJoint(x: 0.62, y: 0.34, confidence: 0.95)
        }

        return HandFrame(
            timestamp: timestamp,
            joints: [
                .wrist: wrist,
                .indexMCP: indexMCP,
                .middleMCP: middleMCP,
                .littleMCP: littleMCP,
                .thumbTip: thumbTip,
                .indexPIP: indexPIP,
                .indexTip: indexTip,
                .middlePIP: middlePIP,
                .middleTip: middleTip,
                .ringPIP: ringPIP,
                .ringTip: ringTip,
                .littlePIP: littlePIP,
                .littleTip: littleTip,
            ],
            inferenceDurationMs: 4.0
        )
    }

    @Test("Quick thumb+index pinch emits leftClick at locked anchor position")
    func quickPinchEmitsLeftClickWithCursorFreeze() {
        var engine = PinchGestureEngine()
        let anchor = CGPoint(x: 300, y: 200)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), mappedCursor: anchor, timestamp: 0.00)

        let u1 = engine.process(
            frame: makeFrame(timestamp: 0.03, thumbIndexRatio: 0.16),
            mappedCursor: CGPoint(x: 310, y: 208),
            timestamp: 0.03
        )
        #expect(u1.cursorPosition == anchor)
        #expect(u1.events.isEmpty)

        // Confirm pinch past minPinchDuration (0.08s)
        let u2 = engine.process(
            frame: makeFrame(timestamp: 0.13, thumbIndexRatio: 0.16),
            mappedCursor: CGPoint(x: 312, y: 209),
            timestamp: 0.13
        )
        #expect(u2.visualState == .leftPinched)
        #expect(u2.cursorPosition == anchor)

        let u3 = engine.process(
            frame: makeFrame(timestamp: 0.18, thumbIndexRatio: 0.70),
            mappedCursor: CGPoint(x: 305, y: 204),
            timestamp: 0.18
        )
        #expect(u3.events == [.leftClick(anchor)])
        #expect(u3.visualState == .leftClicked)
    }

    @Test("Two quick pinches emit leftDoubleClick when enabled")
    func doublePinchEmitsDoubleClickWhenEnabled() {
        var engine = PinchGestureEngine(config: GestureConfig(enableDoubleClick: true))
        let pt = CGPoint(x: 500, y: 400)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), mappedCursor: pt, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, thumbIndexRatio: 0.15), mappedCursor: pt, timestamp: 0.03)
        _ = engine.process(frame: makeFrame(timestamp: 0.13, thumbIndexRatio: 0.15), mappedCursor: pt, timestamp: 0.13)
        let firstClick = engine.process(frame: makeFrame(timestamp: 0.17, thumbIndexRatio: 0.75), mappedCursor: pt, timestamp: 0.17)
        #expect(firstClick.events == [.leftClick(pt)])

        _ = engine.process(frame: makeFrame(timestamp: 0.25, thumbIndexRatio: 0.15), mappedCursor: pt, timestamp: 0.25)
        _ = engine.process(frame: makeFrame(timestamp: 0.35, thumbIndexRatio: 0.15), mappedCursor: pt, timestamp: 0.35)
        let secondClick = engine.process(frame: makeFrame(timestamp: 0.39, thumbIndexRatio: 0.75), mappedCursor: pt, timestamp: 0.39)
        #expect(secondClick.events == [.leftDoubleClick(pt)])
        #expect(secondClick.visualState == .doubleClicked)
    }

    @Test("Holding pinch past dragHoldDuration emits drag begin, move, and end")
    func pinchHoldEmitsDragLifecycle() {
        var engine = PinchGestureEngine()
        let start = CGPoint(x: 100, y: 100)
        let moved = CGPoint(x: 180, y: 150)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), mappedCursor: start, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, thumbIndexRatio: 0.15), mappedCursor: start, timestamp: 0.03)
        _ = engine.process(frame: makeFrame(timestamp: 0.13, thumbIndexRatio: 0.15), mappedCursor: start, timestamp: 0.13)

        let dragBegin = engine.process(frame: makeFrame(timestamp: 0.45, thumbIndexRatio: 0.18), mappedCursor: start, timestamp: 0.45)
        #expect(dragBegin.events == [.leftDragBegan(start)])
        #expect(dragBegin.visualState == .dragging)

        let dragMove = engine.process(frame: makeFrame(timestamp: 0.50, thumbIndexRatio: 0.18), mappedCursor: moved, timestamp: 0.50)
        #expect(dragMove.events == [.leftDragMoved(moved)])

        let dragEnd = engine.process(frame: makeFrame(timestamp: 0.55, thumbIndexRatio: 0.75), mappedCursor: moved, timestamp: 0.55)
        #expect(dragEnd.events == [.leftDragEnded(moved)])
    }

    @Test("Edge-on hand ignores false 2D depth-overlap pinches")
    func edgeOnPalmGuardPreventsFalsePinch() {
        var engine = PinchGestureEngine()
        let pt = CGPoint(x: 200, y: 200)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, palmWidthRatio: 0.08), mappedCursor: pt, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.04, thumbIndexRatio: 0.12, palmWidthRatio: 0.08), mappedCursor: pt, timestamp: 0.04)
        _ = engine.process(frame: makeFrame(timestamp: 0.15, thumbIndexRatio: 0.12, palmWidthRatio: 0.08), mappedCursor: pt, timestamp: 0.15)
        let release = engine.process(frame: makeFrame(timestamp: 0.22, thumbIndexRatio: 0.75, palmWidthRatio: 0.08), mappedCursor: pt, timestamp: 0.22)
        #expect(release.events.isEmpty)
    }

    @Test("Dwell mode fills progress and clicks once without spamming")
    func dwellModeClicksOnceUntilCursorMovesAway() {
        var engine = PinchGestureEngine(config: GestureConfig(clickMode: .dwell, dwellDuration: 0.60, dwellRadiusPx: 18))
        let pt = CGPoint(x: 320, y: 240)

        let u0 = engine.process(frame: makeFrame(timestamp: 0.00, thumbIndexRatio: 0.10), mappedCursor: pt, timestamp: 0.00)
        #expect(u0.events.isEmpty)

        // Halfway through dwell -> dwelling progress visible, no click yet
        let u1 = engine.process(frame: makeFrame(timestamp: 0.30, thumbIndexRatio: 0.10), mappedCursor: CGPoint(x: 325, y: 242), timestamp: 0.30)
        #expect(u1.visualState == .dwelling)
        #expect(u1.progress >= 0.45 && u1.progress < 1.0)
        #expect(u1.events.isEmpty)

        // Complete dwell -> single leftClick
        let u2 = engine.process(frame: makeFrame(timestamp: 0.65), mappedCursor: pt, timestamp: 0.65)
        #expect(u2.events == [.leftClick(pt)])
        #expect(u2.visualState == .leftClicked)

        // Staying still afterward does NOT re-trigger click
        let u3 = engine.process(frame: makeFrame(timestamp: 1.50), mappedCursor: pt, timestamp: 1.50)
        #expect(u3.events.isEmpty)
    }

    @Test("Thumb+middle pinch emits rightClick")
    func thumbMiddleEmitsRightClick() {
        var engine = PinchGestureEngine()
        let pt = CGPoint(x: 420, y: 310)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), mappedCursor: pt, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, thumbIndexRatio: 0.80, thumbMiddleRatio: 0.15), mappedCursor: pt, timestamp: 0.03)
        _ = engine.process(frame: makeFrame(timestamp: 0.13, thumbIndexRatio: 0.80, thumbMiddleRatio: 0.15), mappedCursor: pt, timestamp: 0.13)
        let release = engine.process(frame: makeFrame(timestamp: 0.18, thumbIndexRatio: 0.80, thumbMiddleRatio: 0.75), mappedCursor: pt, timestamp: 0.18)

        #expect(release.events == [.rightClick(pt)])
        #expect(release.visualState == .rightClicked)
    }

    @Test("Closed fist clutches and freezes cursor")
    func fistClutchesCursor() {
        var engine = PinchGestureEngine()
        let initial = CGPoint(x: 250, y: 250)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), mappedCursor: initial, timestamp: 0.00)
        let clutched = engine.process(
            frame: makeFrame(timestamp: 0.05, fist: true),
            mappedCursor: CGPoint(x: 600, y: 600),
            timestamp: 0.05
        )
        #expect(clutched.visualState == .clutched)
        #expect(clutched.cursorPosition == initial)
        #expect(clutched.events.isEmpty)
    }
}
