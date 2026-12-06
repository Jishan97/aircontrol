import AirCore
import CoreGraphics
import Foundation
import Testing

@Suite("HandCalibration")
struct HandCalibrationTests {
    private let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)

    /// Upright synthetic hand (same geometry as the MouseHandEngine tests) plus a thumb.
    /// `indexRatio` is the engine's index-extension ratio, `pinch` the thumb+index pinch ratio.
    private func makeFrame(
        timestamp: TimeInterval,
        indexRatio: Double = 0.92,
        pinch: Double = 0.70,
        fist: Bool = false
    ) -> HandFrame {
        let x = 0.5, y = 0.5, s = 0.25
        let wrist = HandJoint(x: x, y: y + s, confidence: 0.95)
        let indexMCP = HandJoint(x: x - 0.16 * s, y: y, confidence: 0.95)
        let middleMCP = HandJoint(x: x, y: y, confidence: 0.95)
        let ringMCP = HandJoint(x: x + 0.16 * s, y: y, confidence: 0.95)
        let littleMCP = HandJoint(x: x + 0.32 * s, y: y + 0.04 * s, confidence: 0.95)
        let indexPIP = HandJoint(x: indexMCP.x, y: y - 0.34 * s, confidence: 0.95)
        let middlePIP = HandJoint(x: middleMCP.x, y: y - 0.36 * s, confidence: 0.95)
        let ringPIP = HandJoint(x: ringMCP.x, y: y - 0.32 * s, confidence: 0.95)
        let littlePIP = HandJoint(x: littleMCP.x, y: y - 0.24 * s, confidence: 0.95)

        let middleTipDist = fist ? 0.95 * s : 1.80 * s
        let ringTipDist = fist ? 0.95 * s : 1.72 * s
        let middleTip = HandJoint(x: middleMCP.x, y: wrist.y - middleTipDist, confidence: 0.95)
        let ringTip = HandJoint(x: ringMCP.x, y: wrist.y - ringTipDist, confidence: 0.95)

        let indexDist = fist ? 0.90 * s : indexRatio * middleTipDist
        let indexDX = indexMCP.x - wrist.x
        let indexTip = HandJoint(
            x: indexMCP.x,
            y: wrist.y - sqrt(max(indexDist * indexDist - indexDX * indexDX, 0.0001)),
            confidence: 0.95
        )
        let littleDist = fist ? 0.88 * s : 0.85 * ringTipDist
        let littleDX = littleMCP.x - wrist.x
        let littleTip = HandJoint(
            x: littleMCP.x,
            y: wrist.y - sqrt(max(littleDist * littleDist - littleDX * littleDX, 0.0001)),
            confidence: 0.95
        )
        // handScale = |wrist - middleMCP| = s, so the thumb sits `pinch * s` left of the index tip.
        let thumbTip = HandJoint(x: indexTip.x - pinch * s, y: indexTip.y, confidence: 0.95)

        return HandFrame(
            timestamp: timestamp,
            joints: [
                .wrist: wrist,
                .thumbTip: thumbTip,
                .indexMCP: indexMCP, .indexPIP: indexPIP, .indexTip: indexTip,
                .middleMCP: middleMCP, .middlePIP: middlePIP, .middleTip: middleTip,
                .ringMCP: ringMCP, .ringPIP: ringPIP, .ringTip: ringTip,
                .littleMCP: littleMCP, .littlePIP: littlePIP, .littleTip: littleTip,
            ],
            inferenceDurationMs: 4.0
        )
    }

    /// Feeds `count` identical frames 1/30 s apart and returns the next timestamp.
    @discardableResult
    private func feed(
        _ session: inout CalibrationSession,
        from t: TimeInterval,
        count: Int,
        indexRatio: Double = 0.92,
        pinch: Double = 0.70,
        fist: Bool = false
    ) -> TimeInterval {
        var t = t
        for _ in 0..<count {
            session.ingest(frame: makeFrame(timestamp: t, indexRatio: indexRatio, pinch: pinch, fist: fist), timestamp: t)
            t += 1.0 / 30.0
        }
        return t
    }

    private func dip(_ session: inout CalibrationSession, from t: TimeInterval, depth: Double) -> TimeInterval {
        var t = feed(&session, from: t, count: 4, indexRatio: depth)
        t = feed(&session, from: t, count: 6, indexRatio: 0.92)
        return t
    }

    private func runFullCalibration(dipDepth: Double = 0.64, closedPinch: Double = 0.14) -> CalibrationSession {
        var session = CalibrationSession()
        session.start()
        var t = feed(&session, from: 0, count: 60) // 2 s relaxed open hand
        for _ in 0..<3 { t = dip(&session, from: t, depth: dipDepth) }
        feed(&session, from: t, count: 40, pinch: closedPinch)
        return session
    }

    @Test("Relaxed hand, three dips and a pinch produce a profile that matches the hand")
    func completesCalibration() throws {
        let session = runFullCalibration()
        guard case .completed(let profile) = session.phase else {
            Issue.record("Expected completion, got \(session.phase)")
            return
        }
        #expect(abs(profile.restingIndexRatio - 0.92) < 0.02)
        #expect(abs(profile.dippedIndexRatio - 0.64) < 0.02)
        // The engine clicks at `resting - max(0.11, 0.90 - threshold)`: between a dip and the relaxed finger.
        let clickPoint = profile.restingIndexRatio - max(0.11, 0.90 - profile.indexDipThreshold)
        #expect(clickPoint > profile.dippedIndexRatio + 0.03)
        #expect(clickPoint < profile.restingIndexRatio - 0.08)
        #expect(profile.pinchCloseThreshold > profile.closedPinchRatio)
        #expect(profile.pinchOpenThreshold > profile.pinchCloseThreshold)
        #expect(profile.pinchOpenThreshold < profile.openPinchRatio)
    }

    @Test("Deeper dips give a deeper click point than shallow dips")
    func dipDepthShapesThreshold() {
        guard case .completed(let shallow) = runFullCalibration(dipDepth: 0.74).phase,
              case .completed(let deep) = runFullCalibration(dipDepth: 0.58).phase else {
            Issue.record("Both calibrations should complete")
            return
        }
        #expect(deep.indexDipThreshold < shallow.indexDipThreshold)
    }

    @Test("A calibrated engine clicks on the user's dip and ignores small finger wiggles")
    func calibratedEngineClicks() {
        guard case .completed(let profile) = runFullCalibration(dipDepth: 0.74).phase else {
            Issue.record("Calibration should complete")
            return
        }
        var config = MouseHandConfig()
        config.indexDipThreshold = profile.indexDipThreshold
        config.indexReleaseThreshold = min(profile.indexDipThreshold + 0.08, 0.88)
        var engine = MouseHandEngine(config: config)
        let seed = CGPoint(x: 600, y: 400)

        var t = 0.0
        var events: [GestureEvent] = []
        func step(_ ratio: Double, frames: Int) {
            for _ in 0..<frames {
                let update = engine.process(
                    frame: makeFrame(timestamp: t, indexRatio: ratio),
                    displayBounds: bounds, seedCursor: seed, timestamp: t
                )
                events += update.events
                t += 1.0 / 30.0
            }
        }
        step(0.92, frames: 90)  // engine learns the relaxed finger
        step(0.87, frames: 4)   // small wiggle
        step(0.92, frames: 20)
        #expect(events.isEmpty)
        step(0.74, frames: 4)   // the user's own (shallow) click dip
        step(0.92, frames: 6)
        #expect(events.contains { if case .leftClick = $0 { return true } else { return false } })
    }

    @Test("Waits while the hand is missing or closed, then restarts the hold")
    func waitsForOpenHand() {
        var session = CalibrationSession()
        session.start()
        var t = feed(&session, from: 0, count: 30) // 1 s of the 1.5 s hold
        session.ingest(frame: nil, timestamp: t)
        #expect(session.phase == .relaxedHand(progress: 0, handVisible: false))
        t = feed(&session, from: t, count: 30, fist: true)
        #expect(session.phase == .relaxedHand(progress: 0, handVisible: false))
        feed(&session, from: t, count: 60)
        #expect(session.phase == .indexDips(completed: 0, isDipping: false))
    }

    @Test("Small wiggles don't count as dips")
    func wigglesAreNotDips() {
        var session = CalibrationSession()
        session.start()
        var t = feed(&session, from: 0, count: 60)
        for _ in 0..<5 {
            t = feed(&session, from: t, count: 4, indexRatio: 0.87)
            t = feed(&session, from: t, count: 6, indexRatio: 0.92)
        }
        #expect(session.phase == .indexDips(completed: 0, isDipping: false))
    }

    @Test("A single noisy frame is not a dip, and a dip interrupted by losing the hand doesn't count")
    func jitterAndInterruptedDips() {
        var session = CalibrationSession()
        session.start()
        var t = feed(&session, from: 0, count: 60)
        for _ in 0..<4 {
            t = feed(&session, from: t, count: 1, indexRatio: 0.66) // one-frame glitch
            t = feed(&session, from: t, count: 6, indexRatio: 0.92)
        }
        #expect(session.phase == .indexDips(completed: 0, isDipping: false))

        t = feed(&session, from: t, count: 4, indexRatio: 0.66)
        session.ingest(frame: nil, timestamp: t)
        t += 1.0 / 30.0
        t = feed(&session, from: t, count: 6, indexRatio: 0.92)
        #expect(session.phase == .indexDips(completed: 0, isDipping: false))

        t = dip(&session, from: t, depth: 0.66)
        #expect(session.phase == .indexDips(completed: 1, isDipping: false))
    }

    @Test("The pinch release point stays below the relaxed hand's own thumb gap")
    func pinchReleaseBelowRelaxedGap() {
        var session = CalibrationSession()
        session.start()
        var t = feed(&session, from: 0, count: 60, pinch: 0.36) // thumb rests close to the index
        for _ in 0..<3 { t = dip(&session, from: t, depth: 0.66) }
        feed(&session, from: t, count: 40, pinch: 0.15)
        guard case .completed(let profile) = session.phase else {
            Issue.record("Expected completion, got \(session.phase)")
            return
        }
        #expect(profile.pinchOpenThreshold < profile.openPinchRatio)
        #expect(profile.pinchOpenThreshold > profile.pinchCloseThreshold)
    }

    @Test("A hand that rests very straight can still click after calibration")
    func highRestingHandClicks() {
        var engine = MouseHandEngine()
        engine.seedIndexBaseline(1.05)
        // Never closer than the minimum dip below rest, however high the hand rests.
        #expect(engine.effectiveIndexDipThreshold <= 1.05 - MouseHandEngine.minimumIndexDipDrop + 1e-9)
        #expect(engine.effectiveIndexDipThreshold > 0.82)
    }

    @Test("Tuning never makes the pinch looser than the default unless the user's pinch needs it")
    func pinchNeverLooserThanNeeded() {
        // Very tight pinch and a wide relaxed hand (a real hand that produced 0.32 before).
        let tight = CalibrationProfile.pinchThresholds(closed: 0.055, relaxed: 1.27)
        #expect(tight.close == CalibrationProfile.defaultPinchClose)
        #expect(tight.open == CalibrationProfile.defaultPinchOpen)
        // A pinch that can't get below 0.27: loosen just enough to reach it, capped at 0.30.
        let weak = CalibrationProfile.pinchThresholds(closed: 0.27, relaxed: 0.80)
        #expect(weak.close > 0.27 && weak.close <= 0.30)
        #expect(weak.open > weak.close)
        // Thumb resting near the index: stay clear of the relaxed hand.
        let near = CalibrationProfile.pinchThresholds(closed: 0.15, relaxed: 0.36)
        #expect(near.close < 0.36 * 0.65)
        #expect(near.open < 0.36 && near.open > near.close)
    }

    @Test("Gives a helpful failure when no dips arrive in time")
    func timesOutWithoutDips() {
        var session = CalibrationSession()
        session.start()
        feed(&session, from: 0, count: 60 + 30 * 26)
        guard case .failed(let message) = session.phase else {
            Issue.record("Expected failure, got \(session.phase)")
            return
        }
        #expect(message.contains("dips"))
    }

    @Test("Click threshold mapping stays inside the slider range")
    func thresholdMappingIsClamped() {
        #expect(CalibrationProfile.dipThreshold(resting: 0.92, clickAt: 0.91) == 0.79)
        #expect(CalibrationProfile.dipThreshold(resting: 0.95, clickAt: 0.40) == 0.55)
        let mid = CalibrationProfile.dipThreshold(resting: 0.92, clickAt: 0.74)
        #expect(abs(mid - 0.72) < 0.0001)
    }
}
