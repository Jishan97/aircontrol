import AirCore
import CoreGraphics
import Foundation
import Testing

@Suite("MouseHandEngine")
struct MouseHandEngineTests {
    private let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)

    /// Builds a synthetic hand frame oriented vertically (wrist below knuckles, fingertips above).
    /// `indexScale` and `pinkyScale` control the exact `tip-to-wrist / refTip-to-wrist` ratios.
    private func makeFrame(
        timestamp: TimeInterval,
        x: Double = 0.50,
        y: Double = 0.50,
        handScale: Double = 0.25,
        indexRatio: Double = 0.92,
        pinkyRatio: Double = 0.85,
        fist: Bool = false,
        peaceScroll: Bool = false
    ) -> HandFrame {
        let wrist = HandJoint(x: x, y: y + handScale, confidence: 0.95)
        let indexMCP = HandJoint(x: x - 0.16 * handScale, y: y, confidence: 0.95)
        let middleMCP = HandJoint(x: x, y: y, confidence: 0.95)
        let ringMCP = HandJoint(x: x + 0.16 * handScale, y: y, confidence: 0.95)
        let littleMCP = HandJoint(x: x + 0.32 * handScale, y: y + 0.04 * handScale, confidence: 0.95)

        let indexPIP = HandJoint(x: indexMCP.x, y: y - 0.34 * handScale, confidence: 0.95)
        let middlePIP = HandJoint(x: middleMCP.x, y: y - 0.36 * handScale, confidence: 0.95)
        let ringPIP = HandJoint(x: ringMCP.x, y: y - 0.32 * handScale, confidence: 0.95)
        let littlePIP = HandJoint(x: littleMCP.x, y: y - 0.24 * handScale, confidence: 0.95)

        let middleTipDist: Double = fist ? 0.95 * handScale : 1.80 * handScale
        let ringTipDist: Double = (fist || peaceScroll) ? 0.95 * handScale : 1.72 * handScale

        let middleTip = HandJoint(x: middleMCP.x, y: wrist.y - middleTipDist, confidence: 0.95)
        let ringTip = HandJoint(x: ringMCP.x, y: wrist.y - ringTipDist, confidence: 0.95)

        let actualIndexDist = fist ? 0.90 * handScale : indexRatio * middleTipDist
        let actualPinkyDist = (fist || peaceScroll) ? 0.88 * handScale : pinkyRatio * ringTipDist

        // Place indexTip & littleTip directly above wrist-shifted column so hypot(dx, dy) matches target ratio closely.
        let indexDX = indexMCP.x - wrist.x
        let indexDY = sqrt(max(actualIndexDist * actualIndexDist - indexDX * indexDX, 0.0001))
        let indexTip = HandJoint(x: indexMCP.x, y: wrist.y - indexDY, confidence: 0.95)

        let littleDX = littleMCP.x - wrist.x
        let littleDY = sqrt(max(actualPinkyDist * actualPinkyDist - littleDX * littleDX, 0.0001))
        let littleTip = HandJoint(x: littleMCP.x, y: wrist.y - littleDY, confidence: 0.95)

        return HandFrame(
            timestamp: timestamp,
            joints: [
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
                .littlePIP: littlePIP,
                .littleTip: littleTip,
            ],
            inferenceDurationMs: 4.0
        )
    }

    @Test("Open palm moves cursor smoothly with zero clicks")
    func openPalmMovesCursor() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 600, y: 400)

        let u0 = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        let u1 = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.56), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)

        #expect(u0.visualState == .tracking)
        #expect(u1.visualState == .tracking)
        #expect((u1.cursorPosition?.x ?? 0) > seed.x)
        #expect(u0.events.isEmpty && u1.events.isEmpty)
    }

    @Test("Closed fist parks cursor and unfolding index late never triggers a phantom click")
    func fistParksAndUnfoldingNeverClicks() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 600, y: 400)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        let moved = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.55), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        let parkedPoint = moved.cursorPosition ?? .zero
        #expect(parkedPoint.x > seed.x)

        // Close fist and move hand across camera -> cursor stays parked
        let fist1 = engine.process(frame: makeFrame(timestamp: 0.08, x: 0.30, fist: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.08)
        #expect(fist1.visualState == .clutched)
        #expect(fist1.cursorPosition == parkedPoint)
        #expect(fist1.events.isEmpty)

        // Unfold middle+ring first while index is still curled (0.65), then index opens (0.92) -> zero phantom clicks!
        let unfolding = engine.process(frame: makeFrame(timestamp: 0.12, x: 0.30, indexRatio: 0.65), displayBounds: bounds, seedCursor: seed, timestamp: 0.12)
        let opened = engine.process(frame: makeFrame(timestamp: 0.20, x: 0.30, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.20)
        #expect(unfolding.events.isEmpty)
        #expect(opened.events.isEmpty)
        #expect(opened.visualState == .tracking)
        #expect(opened.cursorPosition == parkedPoint)
    }

    @Test("Relaxed pinky and tilted index never freeze cursor movement mid-glide")
    func relaxedFingersNeverFreezeCursor() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 600, y: 400)

        // Open palm with naturally relaxed pinky (0.66) and slightly tilted index (0.76) -> must keep gliding smoothly!
        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, indexRatio: 0.90, pinkyRatio: 0.68), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        let u1 = engine.process(frame: makeFrame(timestamp: 0.03, x: 0.54, indexRatio: 0.76, pinkyRatio: 0.66), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        let u2 = engine.process(frame: makeFrame(timestamp: 0.06, x: 0.58, indexRatio: 0.75, pinkyRatio: 0.65), displayBounds: bounds, seedCursor: seed, timestamp: 0.06)

        #expect(u1.visualState == .tracking)
        #expect(u2.visualState == .tracking)
        #expect((u1.cursorPosition?.x ?? 0) > seed.x)
        #expect((u2.cursorPosition?.x ?? 0) > (u1.cursorPosition?.x ?? 0))
        #expect(u1.events.isEmpty && u2.events.isEmpty)
    }

    @Test("Index dip uses retroactive aim lock to cancel dip twitch and Bubble-Snap clicks button center")
    func indexDipEmitsSnappedLeftClick() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 500, y: 300)
        let buttonCenter = CGPoint(x: 525, y: 312)

        // Steady hover at seed, then slight hand twitch right before dipping
        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, x: 0.50, indexRatio: 0.90), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        // Brief hand twitch 30ms before dip without Bubble Snap -> retroactive aim lock should rewind back to seed!
        let preTwitch = engine.process(frame: makeFrame(timestamp: 0.06, x: 0.52, indexRatio: 0.76), displayBounds: bounds, seedCursor: seed, timestamp: 0.06)
        #expect(preTwitch.visualState == .tracking)
        #expect((preTwitch.cursorPosition?.x ?? 0) > seed.x)

        // Dip index below 0.72 without Bubble Snap -> snaps back to pre-twitch seed!
        let dippedNoSnap = engine.process(frame: makeFrame(timestamp: 0.09, x: 0.53, indexRatio: 0.64), displayBounds: bounds, seedCursor: seed, timestamp: 0.09)
        #expect(dippedNoSnap.visualState == .leftPinched)
        #expect(dippedNoSnap.cursorPosition == seed)

        let clickedNoSnap = engine.process(frame: makeFrame(timestamp: 0.16, x: 0.53, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.16)
        #expect(clickedNoSnap.events == [.leftClick(seed)])

        // Now dip with Bubble Snap target -> locks and clicks button center!
        var snapEngine = MouseHandEngine()
        _ = snapEngine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        let dipped = snapEngine.process(
            frame: makeFrame(timestamp: 0.06, x: 0.51, indexRatio: 0.64),
            displayBounds: bounds,
            seedCursor: seed,
            timestamp: 0.06,
            snappedClickTarget: buttonCenter
        )
        #expect(dipped.visualState == .leftPinched)
        #expect(dipped.cursorPosition == buttonCenter)

        let clicked = snapEngine.process(
            frame: makeFrame(timestamp: 0.14, x: 0.51, indexRatio: 0.92),
            displayBounds: bounds,
            seedCursor: seed,
            timestamp: 0.14,
            snappedClickTarget: buttonCenter
        )
        #expect(clicked.events == [.leftClick(buttonCenter)])
        #expect(clicked.visualState == .leftClicked)
    }

    @Test("Two quick index dips emit leftClick then leftDoubleClick")
    func twoQuickIndexDipsDoubleClick() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 450, y: 350)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.03, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        let first = engine.process(frame: makeFrame(timestamp: 0.10, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        #expect(first.events == [.leftClick(seed)])

        _ = engine.process(frame: makeFrame(timestamp: 0.18, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.18)
        let second = engine.process(frame: makeFrame(timestamp: 0.25, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.25)
        #expect(second.events == [.leftDoubleClick(seed)])
        #expect(second.visualState == .doubleClicked)
    }

    @Test("Three quick index dips emit dictationTrigger (fn x2) without a 3rd click when enabled")
    func threeQuickIndexDipsTriggerDictation() {
        var engine = MouseHandEngine(config: MouseHandConfig(enableTripleDipDictation: true))
        let seed = CGPoint(x: 450, y: 350)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        // Dip 1
        _ = engine.process(frame: makeFrame(timestamp: 0.03, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        let first = engine.process(frame: makeFrame(timestamp: 0.10, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        #expect(first.events == [.leftClick(seed)])

        // Dip 2
        _ = engine.process(frame: makeFrame(timestamp: 0.17, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.17)
        let second = engine.process(frame: makeFrame(timestamp: 0.24, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.24)
        #expect(second.events == [.leftDoubleClick(seed)])

        // Dip 3 -> triggers dictation cleanly instead of a 3rd mouse click!
        _ = engine.process(frame: makeFrame(timestamp: 0.31, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.31)
        let third = engine.process(frame: makeFrame(timestamp: 0.38, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.38)
        #expect(third.events == [.dictationTrigger])
        #expect(third.visualState == .dictating)

        // When disabled, a 3rd dip starts a fresh single click instead of dictation
        var disabled = MouseHandEngine(config: MouseHandConfig(enableTripleDipDictation: false))
        _ = disabled.process(frame: makeFrame(timestamp: 0.00, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = disabled.process(frame: makeFrame(timestamp: 0.03, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        _ = disabled.process(frame: makeFrame(timestamp: 0.10, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        _ = disabled.process(frame: makeFrame(timestamp: 0.17, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.17)
        _ = disabled.process(frame: makeFrame(timestamp: 0.24, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.24)
        _ = disabled.process(frame: makeFrame(timestamp: 0.31, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.31)
        let thirdDisabled = disabled.process(frame: makeFrame(timestamp: 0.38, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.38)
        #expect(thirdDisabled.events == [.leftClick(seed)])
    }

    @Test("Holding index dipped past dragHoldDuration drags and releases cleanly")
    func holdIndexDipDrags() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 400, y: 300)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.50, indexRatio: 0.60), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)

        let dragBegan = engine.process(frame: makeFrame(timestamp: 0.44, x: 0.50, indexRatio: 0.60), displayBounds: bounds, seedCursor: seed, timestamp: 0.44)
        #expect(dragBegan.visualState == .dragging)
        #expect(dragBegan.events == [.leftDragBegan(seed)])

        let dragMoved = engine.process(frame: makeFrame(timestamp: 0.48, x: 0.58, indexRatio: 0.60), displayBounds: bounds, seedCursor: seed, timestamp: 0.48)
        #expect(dragMoved.visualState == .dragging)
        #expect(dragMoved.events.contains { if case .leftDragMoved = $0 { return true }; return false })

        // Lift index for >= dragReleaseConfirmDuration
        _ = engine.process(frame: makeFrame(timestamp: 0.54, x: 0.58, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.54)
        let dragEnded = engine.process(frame: makeFrame(timestamp: 0.62, x: 0.58, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.62)
        #expect(dragEnded.events.contains { if case .leftDragEnded = $0 { return true }; return false })
    }

    @Test("Quick pinky dip freezes cursor and emits rightClick on lift")
    func pinkyDipRightClicks() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 520, y: 360)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, indexRatio: 0.92, pinkyRatio: 0.85), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)

        // Dip pinky while hand jitters -> cursor locks on seed
        let dipped = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.54, indexRatio: 0.92, pinkyRatio: 0.45), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        #expect(dipped.visualState == .rightPinched)
        #expect(dipped.cursorPosition == seed)
        #expect(dipped.events.isEmpty)

        // Stay dipped briefly
        let held = engine.process(frame: makeFrame(timestamp: 0.08, x: 0.56, indexRatio: 0.92, pinkyRatio: 0.45), displayBounds: bounds, seedCursor: seed, timestamp: 0.08)
        #expect(held.visualState == .rightPinched)
        #expect(held.cursorPosition == seed)

        // Lift pinky -> emits single rightClick at locked seed
        let clicked = engine.process(frame: makeFrame(timestamp: 0.13, x: 0.56, indexRatio: 0.92, pinkyRatio: 0.85), displayBounds: bounds, seedCursor: seed, timestamp: 0.13)
        #expect(clicked.events == [.rightClick(seed)])
        #expect(clicked.visualState == .rightClicked)
    }

    @Test("Hand distance scaling never triggers false clicks")
    func handScalingNeverFalseClicks() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 600, y: 400)

        let scales = [0.14, 0.20, 0.28, 0.34, 0.18, 0.25]
        for (idx, scale) in scales.enumerated() {
            let t = Double(idx) * 0.05
            let u = engine.process(
                frame: makeFrame(timestamp: t, x: 0.50, handScale: scale, indexRatio: 0.92, pinkyRatio: 0.85),
                displayBounds: bounds,
                seedCursor: seed,
                timestamp: t
            )
            #expect(u.events.isEmpty)
            #expect(u.visualState == .tracking)
        }
    }

    @Test("Two-finger peace pose acts as a virtual joystick: neutral pauses, small fixed tilt scrolls continuously")
    func peaceSignScrollsSmoothlyAndLocksCursor() {
        var engine = MouseHandEngine(config: MouseHandConfig(naturalScrolling: true, scrollEnterConfirmDuration: 0))
        let seed = CGPoint(x: 600, y: 400)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, y: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        let moved = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.55, y: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        let lockedPoint = moved.cursorPosition ?? .zero
        #expect(lockedPoint.x > seed.x)

        // Enter peace sign (✌️) -> locks cursor and anchors neutral origin with zero scroll
        let s0 = engine.process(frame: makeFrame(timestamp: 0.08, x: 0.55, y: 0.50, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.08)
        #expect(s0.visualState == .scrolling)
        #expect(s0.cursorPosition == lockedPoint)
        #expect(s0.progress == 0)
        #expect(s0.events.isEmpty)

        // Tiny tremor inside neutral dead-zone -> still paused!
        let neutral = engine.process(frame: makeFrame(timestamp: 0.11, x: 0.552, y: 0.495, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.11)
        #expect(neutral.events.isEmpty)
        #expect(neutral.progress == 0)

        // Tilt slightly UP (y: 0.50 -> 0.42) and HOLD STILL there -> continuously scrolls on multiple consecutive frames!
        let s1 = engine.process(frame: makeFrame(timestamp: 0.14, x: 0.555, y: 0.42, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.14)
        let s2 = engine.process(frame: makeFrame(timestamp: 0.18, x: 0.555, y: 0.42, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.18)
        #expect(s1.visualState == .scrolling && s2.visualState == .scrolling)
        #expect(s1.cursorPosition == lockedPoint && s2.cursorPosition == lockedPoint)
        #expect(s2.progress > 0.2)
        guard case .scroll(let dx1, let dy1)? = s1.events.first,
              case .scroll(let dx2, let dy2)? = s2.events.first else {
            Issue.record("Expected continuous .scroll events while holding tilted pose, got \(s1.events), \(s2.events)")
            return
        }
        #expect(dx1 == 0 && dx2 == 0)
        #expect(dy1 < -5 && dy2 < -5)

        // Return hand to neutral origin -> stops immediately!
        let stopped = engine.process(frame: makeFrame(timestamp: 0.22, x: 0.55, y: 0.50, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.22)
        #expect(stopped.events.isEmpty)
        #expect(stopped.progress == 0)

        // Verify default Joystick direction: tilt DOWN (y increases) -> scroll DOWN (negative CGEvent Y),
        // tilt UP (y decreases) -> scroll UP (positive CGEvent Y), with continuous velocity.
        var joyEngine = MouseHandEngine(config: MouseHandConfig(scrollEnterConfirmDuration: 0))
        _ = joyEngine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, y: 0.50, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = joyEngine.process(frame: makeFrame(timestamp: 0.04, x: 0.50, y: 0.58, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        let down = joyEngine.process(frame: makeFrame(timestamp: 0.08, x: 0.50, y: 0.58, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.08)
        #expect(joyEngine.targetScrollVelocity.dy < -200)
        guard case .scroll(_, let downDY)? = down.events.first else {
            Issue.record("Expected downward .scroll event, got \(down.events)")
            return
        }
        #expect(downDY < -5)

        // Brief 1-frame finger flicker mid-scroll must NOT reset scrollOrigin or drop scrolling!
        let savedOrigin = joyEngine.scrollOrigin
        let flicker = joyEngine.process(frame: makeFrame(timestamp: 0.11, x: 0.50, y: 0.58, pinkyRatio: 0.55, peaceScroll: false), displayBounds: bounds, seedCursor: seed, timestamp: 0.11)
        #expect(flicker.visualState == .scrolling)
        #expect(joyEngine.scrollOrigin == savedOrigin)

        // Tilt UP above origin (y = 0.42) -> scrolls UP (positive CGEvent Y)
        _ = joyEngine.process(frame: makeFrame(timestamp: 0.15, x: 0.50, y: 0.42, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.15)
        let up = joyEngine.process(frame: makeFrame(timestamp: 0.19, x: 0.50, y: 0.42, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.19)
        #expect(joyEngine.targetScrollVelocity.dy > 200)
        guard case .scroll(_, let upDY)? = up.events.first else {
            Issue.record("Expected upward .scroll event, got \(up.events)")
            return
        }
        #expect(upDY > 5)
    }

    @Test("Entering and exiting two-finger scroll never triggers phantom right-clicks or cursor jumps")
    func peaceSignTransitionsNeverPhantomClick() {
        var engine = MouseHandEngine(config: MouseHandConfig(scrollEnterConfirmDuration: 0))
        let seed = CGPoint(x: 540, y: 380)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, y: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)

        // Frame 1: pinky curls slightly ahead of ring when folding into ✌️
        let pre = engine.process(frame: makeFrame(timestamp: 0.03, x: 0.50, y: 0.50, pinkyRatio: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.03)
        #expect(pre.events.isEmpty)

        // Frame 2: ring finishes curling -> enters ✌️ scroll and cancels pending pinky dip
        let scroll0 = engine.process(frame: makeFrame(timestamp: 0.06, x: 0.50, y: 0.50, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.06)
        let scroll1 = engine.process(frame: makeFrame(timestamp: 0.10, x: 0.50, y: 0.44, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        #expect(scroll0.visualState == .scrolling)
        #expect(scroll0.events.isEmpty)
        #expect(scroll1.events.allSatisfy { if case .scroll = $0 { return true }; return false })

        // Frame 3: unfolding out of ✌️ where ring opens before pinky -> must NOT fire phantom rightClick
        let unfold1 = engine.process(frame: makeFrame(timestamp: 0.14, x: 0.50, y: 0.44, pinkyRatio: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.14)
        let unfold2 = engine.process(frame: makeFrame(timestamp: 0.22, x: 0.50, y: 0.44, pinkyRatio: 0.85), displayBounds: bounds, seedCursor: seed, timestamp: 0.22)
        #expect(unfold1.events.allSatisfy { if case .scroll = $0 { return true }; return false })
        #expect(unfold2.events.isEmpty)
        #expect(unfold2.visualState == .tracking)
        #expect(unfold2.cursorPosition == seed)
    }

    @Test("Auto-calibrating resting index baseline adapts to tilted hand posture and clicks reliably")
    func autoCalibratingIndexDipAdaptsToTiltedHand() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 500, y: 350)

        // Simulate user holding their open hand naturally tilted toward the webcam so resting indexRatio is ~0.78
        for i in 0..<45 {
            let t = Double(i) * 0.033
            let u = engine.process(frame: makeFrame(timestamp: t, x: 0.50, indexRatio: 0.78), displayBounds: bounds, seedCursor: seed, timestamp: t)
            #expect(u.events.isEmpty)
        }
        // Baseline should have adapted down near 0.78, lowering effectiveIndexDipThreshold below 0.66
        #expect(engine.adaptiveIndexBaseline < 0.82)
        #expect(engine.effectiveIndexDipThreshold < 0.66)

        // Now dip from tilted rest (0.78 -> 0.56 -> 0.78) -> must fire a crisp leftClick!
        let dipStart = 45 * 0.033
        let dipped = engine.process(frame: makeFrame(timestamp: dipStart, x: 0.50, indexRatio: 0.56), displayBounds: bounds, seedCursor: seed, timestamp: dipStart)
        #expect(dipped.visualState == .leftPinched)

        let lifted = engine.process(frame: makeFrame(timestamp: dipStart + 0.08, x: 0.50, indexRatio: 0.78), displayBounds: bounds, seedCursor: seed, timestamp: dipStart + 0.08)
        #expect(lifted.events == [.leftClick(seed)])
    }

    @Test("Post-click rebound freeze prevents upward palm bounce right after lifting index finger")
    func postClickReboundFreezeCancelsBounce() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 500, y: 350)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, y: 0.50, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.50, y: 0.50, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        let click = engine.process(frame: makeFrame(timestamp: 0.11, x: 0.50, y: 0.50, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.11)
        #expect(click.events == [.leftClick(seed)])

        // Within 95ms rebound freeze, upward hand bounce (y: 0.50 -> 0.45) must NOT drift the cursor away from seed!
        let bounce = engine.process(frame: makeFrame(timestamp: 0.15, x: 0.50, y: 0.45, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.15)
        #expect(bounce.cursorPosition == seed)

        // After rebound freeze expires (>= 0.205s), moving hand resumes smoothly
        _ = engine.process(frame: makeFrame(timestamp: 0.22, x: 0.50, y: 0.45, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.22)
        let resumed = engine.process(frame: makeFrame(timestamp: 0.26, x: 0.55, y: 0.45, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.26)
        #expect((resumed.cursorPosition?.x ?? 0) > seed.x)
    }

    @Test("Distance-invariant hand-scale normalization keeps pointer speed consistent across camera distances")
    func distanceInvariantPointerSpeed() {
        var closeTracker = RelativeCursorTracker(sensitivity: 2.0, microDeadZone: 0.0)
        var farTracker = RelativeCursorTracker(sensitivity: 2.0, microDeadZone: 0.0)
        let seed = CGPoint(x: 400, y: 400)

        // Same physical hand glide looks 2x larger in camera space when twice as close (scale 0.30 vs 0.15)
        _ = closeTracker.update(normalizedAnchor: CGPoint(x: 0.50, y: 0.50), timestamp: 0.00, displayBounds: bounds, seedCursor: seed, handScale: 0.30)
        let closeEnd = closeTracker.update(normalizedAnchor: CGPoint(x: 0.54, y: 0.50), timestamp: 0.04, displayBounds: bounds, seedCursor: seed, handScale: 0.30)

        _ = farTracker.update(normalizedAnchor: CGPoint(x: 0.50, y: 0.50), timestamp: 0.00, displayBounds: bounds, seedCursor: seed, handScale: 0.15)
        let farEnd = farTracker.update(normalizedAnchor: CGPoint(x: 0.52, y: 0.50), timestamp: 0.04, displayBounds: bounds, seedCursor: seed, handScale: 0.15)

        let closeMove = closeEnd.x - seed.x
        let farMove = farEnd.x - seed.x
        #expect(abs(closeMove - farMove) < 1.0)
    }

    @Test("Holding pinky dipped opens Kinetic Radial Wheel, moves selector, and commits on lift")
    func pinkyHoldOpensAndCommitsRadialWheel() {
        var engine = MouseHandEngine(config: MouseHandConfig(enableRadialHold: true))
        let seed = CGPoint(x: 520, y: 360)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.85), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        // Begin pinky dip
        let start = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        #expect(start.visualState == .rightPinched)
        #expect(start.events.isEmpty)

        // Hold past radialHoldDuration (0.34s) -> blooms Radial Wheel at seed!
        let opened = engine.process(frame: makeFrame(timestamp: 0.40, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.40)
        #expect(opened.visualState == .radialMenu)
        #expect(opened.events == [.radialMenuOpened(seed)])

        // Glide hand UP slightly while holding pinky -> moves radial selector toward 12 o'clock (Windows)
        let moved = engine.process(frame: makeFrame(timestamp: 0.44, x: 0.50, y: 0.44, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.44)
        #expect(moved.visualState == .radialMenu)
        #expect(moved.events.contains { if case .radialMenuMoved = $0 { return true }; return false })
        #expect((moved.cursorPosition?.y ?? seed.y) < seed.y)

        // Lift pinky -> commits radial selection (no rightClick!)
        let committed = engine.process(frame: makeFrame(timestamp: 0.48, x: 0.50, y: 0.44, indexRatio: 0.92, pinkyRatio: 0.85), displayBounds: bounds, seedCursor: seed, timestamp: 0.48)
        #expect(committed.events.contains { if case .radialMenuCommitted(let p) = $0 { return p.y < seed.y }; return false })
        #expect(!committed.events.contains { if case .rightClick = $0 { return true }; return false })
        // Modal wheel: the pointer returns to where the wheel opened (no jump to the aimed slice).
        #expect(committed.cursorPosition == seed)
    }

    @Test("Hand resting low (wrist below the camera's view) still reads open hand vs fist")
    func wristOutOfFrameStillMeasures() {
        func withoutWrist(_ frame: HandFrame) -> HandFrame {
            var joints = frame.joints
            joints[.wrist] = nil
            return HandFrame(timestamp: frame.timestamp, joints: joints, inferenceDurationMs: frame.inferenceDurationMs)
        }
        let open = withoutWrist(makeFrame(timestamp: 0, indexRatio: 0.92))
        let fist = withoutWrist(makeFrame(timestamp: 0, fist: true))
        #expect(open.handScale() != nil)
        let openMetrics = MouseHandEngine.measure(frame: open)
        let fistMetrics = MouseHandEngine.measure(frame: fist)
        #expect(openMetrics.indexExtensionRatio != nil)
        #expect(!openMetrics.isParkedFist)
        #expect(fistMetrics.isParkedFist)
    }

    @Test("Wheel opened near a screen edge aims from its drawn center and returns the pointer afterwards")
    func wheelNearEdgeAimsFromDrawnCenter() {
        var engine = MouseHandEngine(config: MouseHandConfig(enableRadialHold: true))
        let seed = CGPoint(x: 20, y: 15) // top-left corner: the wheel is drawn shifted inward
        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.85), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        let opened = engine.process(frame: makeFrame(timestamp: 0.40, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.40)
        #expect(opened.events == [.radialMenuOpened(seed)])

        let drawnCenter = CGPoint(x: 157, y: 157)
        engine.recenterOpenWheel(at: drawnCenter)
        // Hand still: the aim stays at the drawn center (Cancel hub), not 200 px away from it.
        let still = engine.process(frame: makeFrame(timestamp: 0.44, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.44)
        let aim = still.cursorPosition ?? .zero
        #expect(hypot(aim.x - drawnCenter.x, aim.y - drawnCenter.y) < 20)

        let committed = engine.process(frame: makeFrame(timestamp: 0.48, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.85), displayBounds: bounds, seedCursor: seed, timestamp: 0.48)
        #expect(committed.events.contains { if case .radialMenuCommitted = $0 { return true }; return false })
        #expect(committed.cursorPosition == seed)
    }

    @Test("Locking or Esc closes an open wheel and puts the pointer back")
    func lockAndEscCloseTheWheel() {
        func openWheel() -> (MouseHandEngine, CGPoint) {
            var engine = MouseHandEngine(config: MouseHandConfig(enableRadialHold: true))
            let seed = CGPoint(x: 520, y: 360)
            _ = engine.process(frame: makeFrame(timestamp: 0.00, indexRatio: 0.92, pinkyRatio: 0.85), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
            _ = engine.process(frame: makeFrame(timestamp: 0.04, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
            _ = engine.process(frame: makeFrame(timestamp: 0.40, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.40)
            _ = engine.process(frame: makeFrame(timestamp: 0.44, y: 0.44, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.44)
            return (engine, seed)
        }
        var (locked, seed) = openWheel()
        let cleanup = locked.setLocked(true)
        #expect(cleanup.contains(.radialMenuCancelled))

        var (escaped, _) = openWheel()
        let firstCancel = escaped.cancelOpenWheel()
        let secondCancel = escaped.cancelOpenWheel()
        #expect(firstCancel)
        #expect(!secondCancel) // nothing left open
        let after = escaped.process(frame: makeFrame(timestamp: 0.48, y: 0.44, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.48)
        #expect(after.visualState != .radialMenu)
    }

    @Test("A single missing frame doesn't cancel an open wheel; a longer dropout does")
    func briefHandDropoutIsBridged() {
        var engine = MouseHandEngine(config: MouseHandConfig(enableRadialHold: true))
        let seed = CGPoint(x: 520, y: 360)
        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.85), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        let opened = engine.process(frame: makeFrame(timestamp: 0.40, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.40)
        #expect(opened.visualState == .radialMenu)

        // One blurred frame (hand not found): the wheel stays open, nothing is cancelled.
        let blip = engine.process(frame: nil, displayBounds: bounds, seedCursor: seed, timestamp: 0.433)
        #expect(blip.visualState == .radialMenu)
        #expect(blip.events.isEmpty)
        #expect(engine.isBridgingMissingHand)

        // Hand back: the wheel continues normally.
        let back = engine.process(frame: makeFrame(timestamp: 0.466, x: 0.50, y: 0.48, indexRatio: 0.92, pinkyRatio: 0.44), displayBounds: bounds, seedCursor: seed, timestamp: 0.466)
        #expect(back.visualState == .radialMenu)
        #expect(!engine.isBridgingMissingHand)

        // Hand really gone (> 150 ms): the wheel is cancelled.
        _ = engine.process(frame: nil, displayBounds: bounds, seedCursor: seed, timestamp: 0.50)
        let gone = engine.process(frame: nil, displayBounds: bounds, seedCursor: seed, timestamp: 0.70)
        #expect(gone.events.contains(.radialMenuCancelled))
        #expect(gone.visualState == .idle)
    }

    @Test("Click-chain anchor lock keeps 1x, 2x, and 3x clicks on the exact same pixel even with hand bounce")
    func clickChainLockEliminatesMultiClickDrift() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 500, y: 350)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50, y: 0.50, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        // Dip 1
        _ = engine.process(frame: makeFrame(timestamp: 0.04, x: 0.50, y: 0.50, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        let c1 = engine.process(frame: makeFrame(timestamp: 0.10, x: 0.50, y: 0.50, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        #expect(c1.events == [.leftClick(seed)])

        // Small palm bounce between clicks (0.012 normalized units < breakout 0.024) -> cursor must stay nailed at seed!
        let bounce = engine.process(frame: makeFrame(timestamp: 0.18, x: 0.508, y: 0.492, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.18)
        #expect(bounce.cursorPosition == seed)

        // Dip 2 -> lands on EXACT same `seed` pixel!
        _ = engine.process(frame: makeFrame(timestamp: 0.22, x: 0.508, y: 0.492, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.22)
        let c2 = engine.process(frame: makeFrame(timestamp: 0.28, x: 0.508, y: 0.492, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.28)
        #expect(c2.events == [.leftDoubleClick(seed)])
        #expect(c2.cursorPosition == seed)

        // Dip 3 -> triggers dictation cleanly without moving cursor!
        _ = engine.process(frame: makeFrame(timestamp: 0.34, x: 0.510, y: 0.495, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.34)
        let c3 = engine.process(frame: makeFrame(timestamp: 0.40, x: 0.510, y: 0.495, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.40)
        #expect(c3.events == [.dictationTrigger])
        #expect(c3.cursorPosition == seed)
    }

    @Test("OK thumb+index pinch blooms Kinetic Radial Wheel anywhere without firing phantom left clicks")
    func thumbIndexPinchOpensAndCommitsRadialWheel() {
        var engine = MouseHandEngine(config: MouseHandConfig(enableRadialPinch: true))
        let seed = CGPoint(x: 600, y: 400)

        func makePinchFrame(t: TimeInterval, x: Double, y: Double, pinchRatio: Double, indexRatio: Double = 0.85) -> HandFrame {
            var base = makeFrame(timestamp: t, x: x, y: y, indexRatio: indexRatio)
            var joints = base.joints
            let scale = 0.25
            if let idxTip = joints[.indexTip] {
                joints[.thumbTip] = HandJoint(x: idxTip.x - pinchRatio * scale, y: idxTip.y, confidence: 0.95)
            }
            base = HandFrame(timestamp: t, joints: joints, inferenceDurationMs: 4.0)
            return base
        }

        // Open palm establishes baseline (thumb far from index: 0.70)
        _ = engine.process(frame: makePinchFrame(t: 0.00, x: 0.50, y: 0.50, pinchRatio: 0.70, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)

        // Make 👌 pinch (ratio 0.20, index slightly shorter at 0.70) -> must NOT fire leftClick!
        let p0 = engine.process(frame: makePinchFrame(t: 0.04, x: 0.50, y: 0.50, pinchRatio: 0.20, indexRatio: 0.70), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        #expect(p0.events.isEmpty)

        // Hold past radialPinchHoldDuration (0.16s) -> blooms Radial Wheel at seed!
        let opened = engine.process(frame: makePinchFrame(t: 0.24, x: 0.50, y: 0.50, pinchRatio: 0.20, indexRatio: 0.70), displayBounds: bounds, seedCursor: seed, timestamp: 0.24)
        #expect(opened.visualState == .radialMenu)
        #expect(opened.events == [.radialMenuOpened(seed)])

        // Glide up toward 12 o'clock (Windows) while holding 👌
        let moved = engine.process(frame: makePinchFrame(t: 0.28, x: 0.50, y: 0.44, pinchRatio: 0.20, indexRatio: 0.70), displayBounds: bounds, seedCursor: seed, timestamp: 0.28)
        #expect(moved.events.contains { if case .radialMenuMoved = $0 { return true }; return false })
        #expect((moved.cursorPosition?.y ?? seed.y) < seed.y)

        // Open 👌 -> commits slice and emits zero leftClick!
        let commit = engine.process(frame: makePinchFrame(t: 0.34, x: 0.50, y: 0.44, pinchRatio: 0.65, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.34)
        #expect(commit.events.contains { if case .radialMenuCommitted(let p) = $0 { return p.y < seed.y }; return false })
        #expect(!commit.events.contains { if case .leftClick = $0 { return true }; return false })
        // Modal wheel: the pointer returns to where the wheel opened (no jump to the aimed slice).
        #expect(commit.cursorPosition == seed)
    }

    @Test("Quick 👌 tap released before the wheel blooms still fires a clean left click")
    func quickThumbIndexTapClicksInsteadOfOpeningWheel() {
        var engine = MouseHandEngine(config: MouseHandConfig(enableRadialPinch: true))
        let seed = CGPoint(x: 600, y: 400)

        func makePinchFrame(t: TimeInterval, pinchRatio: Double, indexRatio: Double) -> HandFrame {
            let base = makeFrame(timestamp: t, x: 0.50, y: 0.50, indexRatio: indexRatio)
            var joints = base.joints
            if let idxTip = joints[.indexTip] {
                joints[.thumbTip] = HandJoint(x: idxTip.x - pinchRatio * 0.25, y: idxTip.y, confidence: 0.95)
            }
            return HandFrame(timestamp: t, joints: joints, inferenceDurationMs: 4.0)
        }

        _ = engine.process(frame: makePinchFrame(t: 0.00, pinchRatio: 0.70, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        let pressed = engine.process(frame: makePinchFrame(t: 0.04, pinchRatio: 0.20, indexRatio: 0.62), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        #expect(pressed.events.isEmpty)
        #expect(pressed.visualState == .leftPinched)

        let released = engine.process(frame: makePinchFrame(t: 0.10, pinchRatio: 0.70, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        #expect(released.events == [.leftClick(seed)])
        #expect(!released.events.contains { if case .radialMenuOpened = $0 { return true }; return false })
    }

    @Test("Holding fist latches Sleep Lock ignoring open hands until user holds fist again to wake")
    func fistHoldLocksAndHoldsAgainToWake() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 600, y: 400)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)

        // Hold fist for >= 0.90s -> latches Locked!
        _ = engine.process(frame: makeFrame(timestamp: 0.10, x: 0.50, fist: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        let locking = engine.process(frame: makeFrame(timestamp: 0.60, x: 0.50, fist: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.60)
        #expect(!engine.isLocked)
        #expect(locking.progress > 0.3)

        let locked = engine.process(frame: makeFrame(timestamp: 1.05, x: 0.50, fist: true), displayBounds: bounds, seedCursor: seed, timestamp: 1.05)
        #expect(engine.isLocked)
        #expect(locked.visualState == .locked)
        #expect(locked.events == [.lockStateChanged(true)])

        // Open hand, wave across camera, dip index, drop hand and return -> MUST stay locked with zero movement or clicks!
        let openWave = engine.process(frame: makeFrame(timestamp: 1.30, x: 0.70, y: 0.30, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 1.30)
        let dipWhileLocked = engine.process(frame: makeFrame(timestamp: 1.36, x: 0.72, y: 0.32, indexRatio: 0.55), displayBounds: bounds, seedCursor: seed, timestamp: 1.36)
        let dropHand = engine.process(frame: nil, displayBounds: bounds, seedCursor: seed, timestamp: 1.50)
        let returnHand = engine.process(frame: makeFrame(timestamp: 1.80, x: 0.35, y: 0.60, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 1.80)

        #expect(engine.isLocked)
        #expect(openWave.cursorPosition == seed && openWave.events.isEmpty)
        #expect(dipWhileLocked.cursorPosition == seed && dipWhileLocked.events.isEmpty)
        #expect(dropHand.visualState == .locked)
        #expect(returnHand.cursorPosition == seed && returnHand.events.isEmpty)

        // Hold fist for >= 0.80s -> wakes cleanly!
        _ = engine.process(frame: makeFrame(timestamp: 2.00, x: 0.35, fist: true), displayBounds: bounds, seedCursor: seed, timestamp: 2.00)
        let waking = engine.process(frame: makeFrame(timestamp: 2.45, x: 0.35, fist: true), displayBounds: bounds, seedCursor: seed, timestamp: 2.45)
        #expect(engine.isLocked && waking.progress > 0.3)

        let unlocked = engine.process(frame: makeFrame(timestamp: 2.85, x: 0.35, fist: true), displayBounds: bounds, seedCursor: seed, timestamp: 2.85)
        #expect(!engine.isLocked)
        #expect(unlocked.events == [.lockStateChanged(false)])
    }

    @Test("Noise-floor OneEuroFilter + 3-frame spike rejection suppresses single-frame landmark outliers")
    func noiseFloorAndMedianRejectSpikes() {
        var filter = OneEuroFilter2D(
            minCutoff: 0.90,
            beta: 16.0,
            dCutoff: 1.0,
            deadZone: 0.0,
            derivativeNoiseFloor: 0.06,
            enableMedianSpikeFilter: true
        )
        _ = filter.filter(point: CGPoint(x: 0.50, y: 0.50), timestamp: 0.00)
        _ = filter.filter(point: CGPoint(x: 0.50, y: 0.50), timestamp: 0.033)
        // Single-frame 15% Vision glitch spike -> median3 completely ignores it!
        let spiked = filter.filter(point: CGPoint(x: 0.65, y: 0.35), timestamp: 0.066)
        #expect(abs(spiked.x - 0.50) < 0.001)
        #expect(abs(spiked.y - 0.50) < 0.001)
    }

    @Test("Index Finger mode slides cursor using only the index finger (palm still) and pauses on open hand")
    func indexFingerModeGlidesWithFingerOnlyAndPausesOnOpenHand() {
        var engine = MouseHandEngine(config: MouseHandConfig(controlStyle: .indexFinger))
        let seed = CGPoint(x: 500, y: 400)

        func makeIndexPointFrame(t: TimeInterval, fingerOffsetX: Double, pinchRatio: Double = 0.72) -> HandFrame {
            let scale = 0.25
            let x = 0.50
            let y = 0.50
            let wrist = HandJoint(x: x, y: y + scale, confidence: 0.95)
            let indexMCP = HandJoint(x: x - 0.16 * scale, y: y, confidence: 0.95)
            let middleMCP = HandJoint(x: x, y: y, confidence: 0.95)
            let ringMCP = HandJoint(x: x + 0.16 * scale, y: y, confidence: 0.95)
            let littleMCP = HandJoint(x: x + 0.32 * scale, y: y + 0.04 * scale, confidence: 0.95)

            let indexPIP = HandJoint(x: indexMCP.x + fingerOffsetX * 0.45, y: y - 0.34 * scale, confidence: 0.95)
            let indexTip = HandJoint(x: indexMCP.x + fingerOffsetX, y: y - 0.75 * scale, confidence: 0.95)
            let thumbTip = HandJoint(x: indexTip.x - pinchRatio * scale, y: indexTip.y, confidence: 0.95)

            let middlePIP = HandJoint(x: middleMCP.x, y: y - 0.36 * scale, confidence: 0.95)
            let ringPIP = HandJoint(x: ringMCP.x, y: y - 0.32 * scale, confidence: 0.95)
            let littlePIP = HandJoint(x: littleMCP.x, y: y - 0.24 * scale, confidence: 0.95)

            // Middle, ring, pinky curled comfortably while pointing ☝️
            let middleTip = HandJoint(x: middleMCP.x, y: wrist.y - 0.95 * scale, confidence: 0.95)
            let ringTip = HandJoint(x: ringMCP.x, y: wrist.y - 0.95 * scale, confidence: 0.95)
            let littleTip = HandJoint(x: littleMCP.x, y: wrist.y - 0.88 * scale, confidence: 0.95)

            return HandFrame(
                timestamp: t,
                joints: [
                    .wrist: wrist,
                    .thumbTip: thumbTip,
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
                    .littlePIP: littlePIP,
                    .littleTip: littleTip,
                ],
                inferenceDurationMs: 4.0
            )
        }

        // Palm stays 100% still at x=0.50; even with thumb resting near index (0.32) and middle loosely half-curled,
        // sliding only the index fingertip right across a small ~3cm pad must glide freely with ZERO stalls!
        let f0 = engine.process(frame: makeIndexPointFrame(t: 0.00, fingerOffsetX: 0.00, pinchRatio: 0.55), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        let f1 = engine.process(frame: makeIndexPointFrame(t: 0.04, fingerOffsetX: 0.05, pinchRatio: 0.32), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        let f2 = engine.process(frame: makeIndexPointFrame(t: 0.08, fingerOffsetX: 0.10, pinchRatio: 0.32), displayBounds: bounds, seedCursor: seed, timestamp: 0.08)

        #expect(f0.visualState == .tracking)
        #expect(f1.visualState == .tracking && f2.visualState == .tracking)
        let movedX = f2.cursorPosition?.x ?? 0
        #expect(movedX > seed.x + 120)
        #expect(f1.events.isEmpty && f2.events.isEmpty)

        // Open palm (✋) -> pauses cursor dead-still ("lift finger off trackpad") even while hand repositions!
        let paused1 = engine.process(frame: makeFrame(timestamp: 0.12, x: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.12)
        let paused2 = engine.process(frame: makeFrame(timestamp: 0.16, x: 0.35), displayBounds: bounds, seedCursor: seed, timestamp: 0.16)
        #expect(paused1.visualState == .clutched && paused2.visualState == .clutched)
        #expect(paused2.cursorPosition == f2.cursorPosition)
        #expect(paused1.events.isEmpty && paused2.events.isEmpty)
    }

    @Test("Index Finger mode supports 1x/2x/3x pinch clicks, open-hand OK radial wheel, and fist sleep lock")
    func indexFingerModeGesturesWorkWithoutConflict() {
        var engine = MouseHandEngine(config: MouseHandConfig(controlStyle: .indexFinger, enableRadialPinch: true))
        let seed = CGPoint(x: 600, y: 400)

        func makePointPinch(t: TimeInterval, pinchRatio: Double, openMiddleRing: Bool = false, x: Double = 0.50, y: Double = 0.50) -> HandFrame {
            var base = makeFrame(timestamp: t, x: x, y: y, indexRatio: 0.92, pinkyRatio: 0.85, fist: false)
            var joints = base.joints
            let scale = 0.25
            let wrist = joints[.wrist]!
            if !openMiddleRing {
                joints[.middleTip] = HandJoint(x: x, y: wrist.y - 0.95 * scale, confidence: 0.95)
                joints[.ringTip] = HandJoint(x: x + 0.16 * scale, y: wrist.y - 0.95 * scale, confidence: 0.95)
                joints[.littleTip] = HandJoint(x: x + 0.32 * scale, y: wrist.y - 0.88 * scale, confidence: 0.95)
            }
            let idxTip = joints[.indexTip]!
            joints[.thumbTip] = HandJoint(x: idxTip.x - pinchRatio * scale, y: idxTip.y, confidence: 0.95)
            base = HandFrame(timestamp: t, joints: joints, inferenceDurationMs: 4.0)
            return base
        }

        // Pointing baseline
        _ = engine.process(frame: makePointPinch(t: 0.00, pinchRatio: 0.70), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)

        // Pinch 1 -> leftClick
        _ = engine.process(frame: makePointPinch(t: 0.04, pinchRatio: 0.18), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        let c1 = engine.process(frame: makePointPinch(t: 0.10, pinchRatio: 0.65), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        #expect(c1.events == [.leftClick(seed)])

        // Pinch 2 -> leftDoubleClick on EXACT same pixel
        _ = engine.process(frame: makePointPinch(t: 0.16, pinchRatio: 0.18), displayBounds: bounds, seedCursor: seed, timestamp: 0.16)
        let c2 = engine.process(frame: makePointPinch(t: 0.22, pinchRatio: 0.65), displayBounds: bounds, seedCursor: seed, timestamp: 0.22)
        #expect(c2.events == [.leftDoubleClick(seed)])

        // Pinch 3 -> dictationTrigger (fn x2)
        _ = engine.process(frame: makePointPinch(t: 0.28, pinchRatio: 0.18), displayBounds: bounds, seedCursor: seed, timestamp: 0.28)
        let c3 = engine.process(frame: makePointPinch(t: 0.34, pinchRatio: 0.65), displayBounds: bounds, seedCursor: seed, timestamp: 0.34)
        #expect(c3.events == [.dictationTrigger])

        // Open hand 👌 pinch (middle & ring extended) -> blooms Radial Wheel with zero phantom leftClick!
        _ = engine.process(frame: makePointPinch(t: 0.50, pinchRatio: 0.70, openMiddleRing: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.50)
        _ = engine.process(frame: makePointPinch(t: 0.54, pinchRatio: 0.18, openMiddleRing: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.54)
        let wheelOpen = engine.process(frame: makePointPinch(t: 0.74, pinchRatio: 0.18, openMiddleRing: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.74)
        #expect(wheelOpen.visualState == .radialMenu)
        #expect(wheelOpen.events == [.radialMenuOpened(seed)])
        let wheelCommit = engine.process(frame: makePointPinch(t: 0.80, pinchRatio: 0.70, openMiddleRing: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.80)
        #expect(wheelCommit.events.contains { if case .radialMenuCommitted = $0 { return true }; return false })
        #expect(!wheelCommit.events.contains { if case .leftClick = $0 { return true }; return false })

        // Full closed fist (✊) held 0.95s -> latches Sleep Lock!
        _ = engine.process(frame: makeFrame(timestamp: 1.00, fist: true), displayBounds: bounds, seedCursor: seed, timestamp: 1.00)
        let locked = engine.process(frame: makeFrame(timestamp: 1.95, fist: true), displayBounds: bounds, seedCursor: seed, timestamp: 1.95)
        #expect(engine.isLocked)
        #expect(locked.events == [.lockStateChanged(true)])
    }

    @Test("Index Finger mode supports Thumb Side-Tap against index knuckle so index stays 100% still while clicking")
    func indexFingerModeThumbSideTapClicksWithoutMovingIndex() {
        var engine = MouseHandEngine(config: MouseHandConfig(controlStyle: .indexFinger))
        let seed = CGPoint(x: 620, y: 410)

        func makeThumbSideFrame(t: TimeInterval, sideRatio: Double) -> HandFrame {
            var base = makeFrame(timestamp: t, x: 0.50, y: 0.50, indexRatio: 0.92, pinkyRatio: 0.85, fist: false)
            var joints = base.joints
            let scale = 0.25
            let wrist = joints[.wrist]!
            joints[.middleTip] = HandJoint(x: 0.50, y: wrist.y - 0.95 * scale, confidence: 0.95)
            joints[.ringTip] = HandJoint(x: 0.50 + 0.16 * scale, y: wrist.y - 0.95 * scale, confidence: 0.95)
            joints[.littleTip] = HandJoint(x: 0.50 + 0.32 * scale, y: wrist.y - 0.88 * scale, confidence: 0.95)
            // Keep index tip straight & stationary; only move thumb tip toward/away from indexPIP!
            let idxPIP = joints[.indexPIP]!
            joints[.thumbTip] = HandJoint(x: idxPIP.x - sideRatio * scale, y: idxPIP.y, confidence: 0.95)
            base = HandFrame(timestamp: t, joints: joints, inferenceDurationMs: 4.0)
            return base
        }

        // Thumb out to the side (0.50) arms Thumb Side-Tap
        _ = engine.process(frame: makeThumbSideFrame(t: 0.00, sideRatio: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)

        // Tap thumb against side of index knuckle (0.16 -> 0.45) -> leftClick at exact seed!
        let down1 = engine.process(frame: makeThumbSideFrame(t: 0.04, sideRatio: 0.16), displayBounds: bounds, seedCursor: seed, timestamp: 0.04)
        #expect(down1.visualState == .leftPinched)
        let up1 = engine.process(frame: makeThumbSideFrame(t: 0.10, sideRatio: 0.45), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        #expect(up1.events == [.leftClick(seed)])
        #expect(up1.cursorPosition == seed)

        // Second tap -> leftDoubleClick on exact same pixel!
        _ = engine.process(frame: makeThumbSideFrame(t: 0.16, sideRatio: 0.16), displayBounds: bounds, seedCursor: seed, timestamp: 0.16)
        let up2 = engine.process(frame: makeThumbSideFrame(t: 0.22, sideRatio: 0.45), displayBounds: bounds, seedCursor: seed, timestamp: 0.22)
        #expect(up2.events == [.leftDoubleClick(seed)])
        #expect(up2.cursorPosition == seed)
    }

    @Test("Compact Wrist Reach covers much wider screen area on small wrist pivots while staying calm on slow aim")
    func compactWristReachBoostsWristPivotsWithoutSacrificingSlowPrecision() {
        var compactEngine = MouseHandEngine(config: MouseHandConfig(reachProfile: .compact))
        var standardEngine = MouseHandEngine(config: MouseHandConfig(reachProfile: .standard))
        let seed = CGPoint(x: 200, y: 400)

        func makeWristPivotFrame(t: TimeInterval, knuckleShiftX: Double) -> HandFrame {
            // Wrist stays 100% anchored on the desk at x = 0.50; only knuckles/fingers pivot sideways!
            var base = makeFrame(timestamp: t, x: 0.50 + knuckleShiftX, y: 0.50)
            var joints = base.joints
            joints[.wrist] = HandJoint(x: 0.50, y: 0.75, confidence: 0.95)
            base = HandFrame(timestamp: t, joints: joints, inferenceDurationMs: 4.0)
            return base
        }

        // 1) Slow micro-aim (0.0025 over 0.10s -> 0.025 norm/s): Compact stays calm & precise!
        _ = compactEngine.process(frame: makeWristPivotFrame(t: 0.00, knuckleShiftX: 0.000), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        _ = standardEngine.process(frame: makeWristPivotFrame(t: 0.00, knuckleShiftX: 0.000), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        let cSlow = compactEngine.process(frame: makeWristPivotFrame(t: 0.10, knuckleShiftX: 0.003), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        let sSlow = standardEngine.process(frame: makeWristPivotFrame(t: 0.10, knuckleShiftX: 0.003), displayBounds: bounds, seedCursor: seed, timestamp: 0.10)
        let cSlowMove = (cSlow.cursorPosition?.x ?? seed.x) - seed.x
        let sSlowMove = (sSlow.cursorPosition?.x ?? seed.x) - seed.x
        #expect(cSlowMove <= sSlowMove + 5.0)

        // 2) Compact ~5 cm wrist pivot (0.075 across 0.24s) with wrist still on desk:
        // Compact reaches dramatically farther than Standard, spanning across the screen!
        var cPivot = MouseHandEngine(config: MouseHandConfig(reachProfile: .compact))
        var sPivot = MouseHandEngine(config: MouseHandConfig(reachProfile: .standard))
        var cLast = seed
        var sLast = seed
        for i in 0...6 {
            let t = Double(i) * 0.04
            let shift = Double(i) * 0.0125
            let frame = makeWristPivotFrame(t: t, knuckleShiftX: shift)
            cLast = cPivot.process(frame: frame, displayBounds: bounds, seedCursor: seed, timestamp: t).cursorPosition ?? cLast
            sLast = sPivot.process(frame: frame, displayBounds: bounds, seedCursor: seed, timestamp: t).cursorPosition ?? sLast
        }
        let compactTravel = cLast.x - seed.x
        let standardTravel = sLast.x - seed.x
        #expect(compactTravel > standardTravel * 1.4)
        #expect(compactTravel > 500)
    }

    @Test("Default Stability Reset: brief 1-frame peace flicker never triggers scroll and index dip near thumb still clicks cleanly")
    func stabilityResetPreventsScrollFlickerAndSwallowedClicks() {
        var engine = MouseHandEngine()
        let seed = CGPoint(x: 600, y: 400)

        _ = engine.process(frame: makeFrame(timestamp: 0.00, x: 0.50), displayBounds: bounds, seedCursor: seed, timestamp: 0.00)
        // Brief 1-frame peace-sign flicker (33 ms < 80 ms confirmation) must NOT freeze cursor into scroll!
        let flicker = engine.process(frame: makeFrame(timestamp: 0.033, x: 0.50, peaceScroll: true), displayBounds: bounds, seedCursor: seed, timestamp: 0.033)
        #expect(flicker.visualState != .scrolling)
        #expect(flicker.events.isEmpty)

        // Dip index finger even when thumb sits near index tip (0.22) -> MUST fire leftClick cleanly (never swallowed by radial pinch!)
        var dipFrame = makeFrame(timestamp: 0.08, x: 0.50, indexRatio: 0.62)
        var joints = dipFrame.joints
        if let idxTip = joints[.indexTip] {
            joints[.thumbTip] = HandJoint(x: idxTip.x - 0.22 * 0.25, y: idxTip.y, confidence: 0.95)
        }
        dipFrame = HandFrame(timestamp: 0.08, joints: joints, inferenceDurationMs: 4.0)

        let dipped = engine.process(frame: dipFrame, displayBounds: bounds, seedCursor: seed, timestamp: 0.08)
        #expect(dipped.visualState == .leftPinched)
        let released = engine.process(frame: makeFrame(timestamp: 0.14, x: 0.50, indexRatio: 0.92), displayBounds: bounds, seedCursor: seed, timestamp: 0.14)
        #expect(released.events == [.leftClick(seed)])
    }
}
