import AirCore
import CoreGraphics
import Foundation
import Testing

@Suite("PenPinchEngine")
struct PenPinchEngineTests {
    private let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)

    private func makeFrame(
        timestamp: TimeInterval,
        penX: Double = 0.50,
        penY: Double = 0.50,
        thumbIndexRatio: Double? = 0.80,
        thumbMiddleRatio: Double = 0.85
    ) -> HandFrame {
        let scale = 0.30
        let wrist = HandJoint(x: penX, y: penY + 0.30, confidence: 0.95)
        let middleMCP = HandJoint(x: penX, y: penY, confidence: 0.95)

        var joints: [HandJointName: HandJoint] = [
            .wrist: wrist,
            .middleMCP: middleMCP,
        ]

        if let ratio = thumbIndexRatio {
            let halfGap = ratio * scale * 0.5
            let thumbTip = HandJoint(x: penX - halfGap, y: penY, confidence: 0.95)
            let indexTip = HandJoint(x: penX + halfGap, y: penY, confidence: 0.95)
            joints[.thumbTip] = thumbTip
            joints[.indexTip] = indexTip
            joints[.middleTip] = HandJoint(x: thumbTip.x, y: thumbTip.y - thumbMiddleRatio * scale, confidence: 0.95)
        } else {
            // Simulate fingertip occlusion while pinched (indexTip low confidence)
            let thumbTip = HandJoint(x: penX, y: penY, confidence: 0.95)
            joints[.thumbTip] = thumbTip
            joints[.indexTip] = HandJoint(x: penX, y: penY, confidence: 0.10)
            joints[.middleTip] = HandJoint(x: thumbTip.x, y: thumbTip.y - thumbMiddleRatio * scale, confidence: 0.95)
        }

        return HandFrame(timestamp: timestamp, joints: joints, inferenceDurationMs: 4.0)
    }

    @Test("Open hand keeps cursor completely frozen")
    func openHandFreezesCursor() {
        var engine = PenPinchEngine()
        let seed = CGPoint(x: 600, y: 400)

        let u1 = engine.process(frame: makeFrame(timestamp: 0.00, penX: 0.30, penY: 0.30), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        let u2 = engine.process(frame: makeFrame(timestamp: 0.05, penX: 0.70, penY: 0.70), displayBounds: bounds, seedCursor: seed, timestamp: 0.05)

        #expect(u1.visualState == .penReady)
        #expect(u1.cursorPosition == seed)
        #expect(u2.visualState == .penReady)
        #expect(u2.cursorPosition == seed)
        #expect(u2.events.isEmpty)
    }

    @Test("Pinch and move glides cursor and releasing does not click")
    func pinchGlideMovesAndReleasesWithoutClick() {
        var engine = PenPinchEngine()
        let seed = CGPoint(x: 600, y: 400)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, penX: 0.50, thumbIndexRatio: 0.16), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        let gliding = engine.process(frame: makeFrame(timestamp: 0.08, penX: 0.56, thumbIndexRatio: 0.16), displayBounds: bounds, seedCursor: seed, timestamp: 0.08)
        #expect(gliding.visualState == .penGliding)
        #expect(gliding.events.isEmpty)
        let movedPos = gliding.cursorPosition ?? .zero
        #expect(movedPos.x > seed.x)

        // Open fingers for >= glideReleaseConfirmDuration (0.065s) -> stops cleanly without clicking
        _ = engine.process(frame: makeFrame(timestamp: 0.12, penX: 0.56, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.12)
        let released = engine.process(frame: makeFrame(timestamp: 0.20, penX: 0.56, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.20)
        #expect(released.visualState == .penReady)
        #expect(released.events.isEmpty)
        #expect(released.cursorPosition == movedPos)
    }

    @Test("Brief fingertip occlusion mid-glide never drops glide or fires random clicks")
    func midGlideOcclusionNeverClicks() {
        var engine = PenPinchEngine()
        let seed = CGPoint(x: 600, y: 400)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, penX: 0.50, thumbIndexRatio: 0.16), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        let g1 = engine.process(frame: makeFrame(timestamp: 0.08, penX: 0.55, thumbIndexRatio: 0.16), displayBounds: bounds, seedCursor: seed, timestamp: 0.08)
        #expect(g1.visualState == .penGliding)

        // 3 consecutive frames of fingertip occlusion (thumbIndexRatio == nil) + close middle finger!
        let o1 = engine.process(frame: makeFrame(timestamp: 0.11, penX: 0.57, thumbIndexRatio: nil, thumbMiddleRatio: 0.12), displayBounds: bounds, seedCursor: seed, timestamp: 0.11)
        let o2 = engine.process(frame: makeFrame(timestamp: 0.14, penX: 0.59, thumbIndexRatio: nil, thumbMiddleRatio: 0.12), displayBounds: bounds, seedCursor: seed, timestamp: 0.14)
        let o3 = engine.process(frame: makeFrame(timestamp: 0.17, penX: 0.61, thumbIndexRatio: nil, thumbMiddleRatio: 0.12), displayBounds: bounds, seedCursor: seed, timestamp: 0.17)
        let resume = engine.process(frame: makeFrame(timestamp: 0.20, penX: 0.63, thumbIndexRatio: 0.18), displayBounds: bounds, seedCursor: seed, timestamp: 0.20)

        #expect(o1.visualState == .penGliding && o1.events.isEmpty)
        #expect(o2.visualState == .penGliding && o2.events.isEmpty)
        #expect(o3.visualState == .penGliding && o3.events.isEmpty)
        #expect(resume.visualState == .penGliding && resume.events.isEmpty)
    }

    @Test("Single-frame ratio spike mid-glide does not drop out of glide or click")
    func midGlideSingleFrameBounceDoesNotClick() {
        var engine = PenPinchEngine()
        let seed = CGPoint(x: 600, y: 400)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, penX: 0.50, thumbIndexRatio: 0.18), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        _ = engine.process(frame: makeFrame(timestamp: 0.08, penX: 0.55, thumbIndexRatio: 0.18), displayBounds: bounds, seedCursor: seed, timestamp: 0.08)

        // Single 33ms frame bounce to 0.45 then immediately back to 0.20
        let bounce = engine.process(frame: makeFrame(timestamp: 0.11, penX: 0.57, thumbIndexRatio: 0.45), displayBounds: bounds, seedCursor: seed, timestamp: 0.11)
        let back = engine.process(frame: makeFrame(timestamp: 0.14, penX: 0.59, thumbIndexRatio: 0.20), displayBounds: bounds, seedCursor: seed, timestamp: 0.14)

        #expect(bounce.visualState == .penGliding && bounce.events.isEmpty)
        #expect(back.visualState == .penGliding && back.events.isEmpty)
    }

    @Test("Immediate re-pinch after gliding resumes glide instead of firing accidental click")
    func postGlideCooldownPreventsAccidentalClick() {
        var engine = PenPinchEngine()
        let seed = CGPoint(x: 600, y: 400)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, penX: 0.50, thumbIndexRatio: 0.16), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        _ = engine.process(frame: makeFrame(timestamp: 0.08, penX: 0.56, thumbIndexRatio: 0.16), displayBounds: bounds, seedCursor: seed, timestamp: 0.08)
        // End glide at t=0.20
        _ = engine.process(frame: makeFrame(timestamp: 0.12, penX: 0.56, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.12)
        _ = engine.process(frame: makeFrame(timestamp: 0.20, penX: 0.56, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.20)

        // Quick re-pinch 0.08s later (within 0.25s post-glide cooldown) -> glides, does NOT click
        let repinch = engine.process(frame: makeFrame(timestamp: 0.28, penX: 0.56, thumbIndexRatio: 0.18), displayBounds: bounds, seedCursor: seed, timestamp: 0.28)
        let unpinch1 = engine.process(frame: makeFrame(timestamp: 0.34, penX: 0.56, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.34)
        let unpinch2 = engine.process(frame: makeFrame(timestamp: 0.42, penX: 0.56, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.42)

        #expect(repinch.visualState == .penGliding && repinch.events.isEmpty)
        #expect(unpinch1.events.isEmpty)
        #expect(unpinch2.events.isEmpty)
    }

    @Test("Quick stationary pinch emits single leftClick at frozen spot")
    func quickStationaryPinchClicks() {
        var engine = PenPinchEngine()
        let seed = CGPoint(x: 400, y: 300)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, penX: 0.50, thumbIndexRatio: 0.15), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        _ = engine.process(frame: makeFrame(timestamp: 0.10, penX: 0.502, thumbIndexRatio: 0.15), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        let click = engine.process(frame: makeFrame(timestamp: 0.14, penX: 0.502, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.14)

        #expect(click.events == [.leftClick(seed)])
        #expect(click.visualState == .leftClicked)
        #expect(click.cursorPosition == seed)
    }

    @Test("Two quick stationary pinches emit leftClick then leftDoubleClick")
    func doubleQuickPinchDoubleClicks() {
        var engine = PenPinchEngine()
        let seed = CGPoint(x: 500, y: 350)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, thumbIndexRatio: 0.15), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        let tap1 = engine.process(frame: makeFrame(timestamp: 0.11, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.11)
        #expect(tap1.events == [.leftClick(seed)])

        _ = engine.process(frame: makeFrame(timestamp: 0.20, thumbIndexRatio: 0.15), displayBounds: bounds, seedCursor: seed, timestamp: 0.20)
        let tap2 = engine.process(frame: makeFrame(timestamp: 0.28, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.28)
        #expect(tap2.events == [.leftDoubleClick(seed)])
        #expect(tap2.visualState == .doubleClicked)
    }

    @Test("Tap followed by immediate pinch-and-move enters drag")
    func tapThenPinchMoveDrags() {
        var engine = PenPinchEngine()
        let seed = CGPoint(x: 500, y: 350)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, thumbIndexRatio: 0.15), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        _ = engine.process(frame: makeFrame(timestamp: 0.11, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.11)

        _ = engine.process(frame: makeFrame(timestamp: 0.18, penX: 0.50, thumbIndexRatio: 0.15), displayBounds: bounds, seedCursor: seed, timestamp: 0.18)
        let dragStart = engine.process(frame: makeFrame(timestamp: 0.24, penX: 0.56, thumbIndexRatio: 0.15), displayBounds: bounds, seedCursor: seed, timestamp: 0.24)
        #expect(dragStart.visualState == .dragging)
        #expect(dragStart.events.contains(.leftDragBegan(seed)))

        _ = engine.process(frame: makeFrame(timestamp: 0.30, penX: 0.58, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.30)
        let dragEnd = engine.process(frame: makeFrame(timestamp: 0.38, penX: 0.58, thumbIndexRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.38)
        #expect(dragEnd.events.contains { event in
            if case .leftDragEnded = event { return true }
            return false
        })
    }

    @Test("Quick thumb+middle pinch emits rightClick only when index is clearly open")
    func thumbMiddleRightClicks() {
        var engine = PenPinchEngine()
        let seed = CGPoint(x: 300, y: 250)

        _ = engine.process(frame: makeFrame(timestamp: 0.00), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        // Occluded indexTip (nil) must NOT trigger right click
        _ = engine.process(frame: makeFrame(timestamp: 0.03, thumbIndexRatio: nil, thumbMiddleRatio: 0.15), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        let blocked = engine.process(frame: makeFrame(timestamp: 0.11, thumbIndexRatio: nil, thumbMiddleRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.11)
        #expect(blocked.events.isEmpty)

        // Clearly open indexTip (0.80) allows right click
        _ = engine.process(frame: makeFrame(timestamp: 0.20, thumbIndexRatio: 0.80, thumbMiddleRatio: 0.15), displayBounds: bounds, seedCursor: seed, timestamp: 0.20)
        let rightClick = engine.process(frame: makeFrame(timestamp: 0.28, thumbIndexRatio: 0.80, thumbMiddleRatio: 0.80), displayBounds: bounds, seedCursor: seed, timestamp: 0.28)
        #expect(rightClick.events == [.rightClick(seed)])
        #expect(rightClick.visualState == .rightClicked)
    }
}
