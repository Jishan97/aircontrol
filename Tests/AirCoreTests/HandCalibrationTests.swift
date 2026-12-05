import AirCore
import CoreGraphics
import Foundation
import Testing

@Suite("HandCalibration")
struct HandCalibrationTests {
    private func makeFrame(timestamp: TimeInterval, x: Double = 0.5, y: Double = 0.5, pinchRatio: Double) -> HandFrame {
        let scale = 0.25
        let wrist = HandJoint(x: x, y: y + scale, confidence: 0.95)
        let middleMCP = HandJoint(x: x, y: y, confidence: 0.95)
        let indexMCP = HandJoint(x: x - 0.04, y: y, confidence: 0.95)
        let indexTip = HandJoint(x: x - 0.04, y: y - 0.16, confidence: 0.95)
        let thumbTip = HandJoint(x: indexTip.x - pinchRatio * scale, y: indexTip.y, confidence: 0.95)

        return HandFrame(
            timestamp: timestamp,
            joints: [
                .wrist: wrist,
                .middleMCP: middleMCP,
                .indexMCP: indexMCP,
                .indexTip: indexTip,
                .thumbTip: thumbTip,
            ],
            inferenceDurationMs: 4.0
        )
    }

    @Test("Completes 3-step calibration and scales sensitivity inversely with comfort pad size")
    func completesThreeStepCalibration() {
        func runSession(padSpan: Double) -> CalibrationProfile? {
            var session = CalibrationSession()
            session.start()

            // Step 1: open pointing (ratio 0.80) for 1.3s
            var t = 0.0
            for _ in 0..<20 {
                _ = session.ingest(frame: makeFrame(timestamp: t, pinchRatio: 0.80), timestamp: t)
                t += 0.08
            }

            // Step 2: firm pinch (ratio 0.16) for 1.2s
            for _ in 0..<20 {
                _ = session.ingest(frame: makeFrame(timestamp: t, pinchRatio: 0.16), timestamp: t)
                t += 0.08
            }

            // Step 3: release pinch and glide across comfort pad of width `padSpan` for 2.6s
            for i in 0..<36 {
                let phase = Double(i) / 35.0
                let offset = (phase - 0.5) * padSpan
                _ = session.ingest(
                    frame: makeFrame(timestamp: t, x: 0.5 + offset, y: 0.5 + offset * 0.5, pinchRatio: 0.78),
                    timestamp: t
                )
                t += 0.08
            }

            if case .completed(let profile) = session.phase {
                return profile
            }
            return nil
        }

        let compactProfile = runSession(padSpan: 0.14)
        let wideProfile = runSession(padSpan: 0.42)

        #expect(compactProfile != nil)
        #expect(wideProfile != nil)
        if let compact = compactProfile, let wide = wideProfile {
            #expect(compact.closeThreshold > compact.closedPinchRatio)
            #expect(compact.closeThreshold < compact.openThreshold)
            #expect(compact.openThreshold < compact.openPinchRatio)
            #expect(compact.recommendedSensitivity > wide.recommendedSensitivity)
        }
    }

    @Test("Fails gracefully when pinch ratio does not drop below open ratio")
    func failsWhenNoPinchDetected() {
        var session = CalibrationSession()
        session.start()

        var t = 0.0
        for _ in 0..<20 {
            _ = session.ingest(frame: makeFrame(timestamp: t, pinchRatio: 0.30), timestamp: t)
            t += 0.08
        }
        // User never pinches closer than 0.28 -> gap 0.02 < 0.08
        for _ in 0..<20 {
            _ = session.ingest(frame: makeFrame(timestamp: t, pinchRatio: 0.28), timestamp: t)
            t += 0.08
        }

        if case .failed = session.phase {
            #expect(true)
        } else {
            Issue.record("Expected calibration to fail when open and closed ratios are too close, got \(session.phase)")
        }
    }
}
