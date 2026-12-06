import AirCore
import CoreGraphics
import Testing

@Suite("HandFrame")
struct HandFrameTests {
    @Test("Prefers stable middleMCP anchor over shifting subset average")
    func prefersMiddleMCPAnchor() {
        let frame = HandFrame(
            timestamp: 1.0,
            joints: [
                .wrist: HandJoint(x: 0.4, y: 0.8, confidence: 0.9),
                .indexMCP: HandJoint(x: 0.6, y: 0.6, confidence: 0.85),
                .middleMCP: HandJoint(x: 0.52, y: 0.54, confidence: 0.8),
            ],
            inferenceDurationMs: 4.0
        )

        #expect(frame.anchorPoint(minConfidence: 0.4) == CGPoint(x: 0.52, y: 0.54))
    }

    @Test("Falls back to indexMCP when middleMCP has low confidence")
    func fallsBackToIndexMCP() {
        let frame = HandFrame(
            timestamp: 1.0,
            joints: [
                .wrist: HandJoint(x: 0.1, y: 0.1, confidence: 0.9),
                .middleMCP: HandJoint(x: 0.0, y: 0.0, confidence: 0.1),
                .indexMCP: HandJoint(x: 0.42, y: 0.55, confidence: 0.75),
            ],
            inferenceDurationMs: 4.0
        )

        #expect(frame.anchorPoint(minConfidence: 0.4) == CGPoint(x: 0.42, y: 0.55))
    }

    @Test("Pinch ratio is scale invariant across hand distances")
    func pinchRatioIsScaleInvariant() {
        let nearHand = HandFrame(
            timestamp: 1.0,
            joints: [
                .wrist: HandJoint(x: 0.5, y: 0.8, confidence: 0.9),
                .middleMCP: HandJoint(x: 0.5, y: 0.4, confidence: 0.9),
                .thumbTip: HandJoint(x: 0.45, y: 0.3, confidence: 0.9),
                .indexTip: HandJoint(x: 0.55, y: 0.3, confidence: 0.9),
            ],
            inferenceDurationMs: 4.0
        )

        let farHand = HandFrame(
            timestamp: 2.0,
            joints: [
                .wrist: HandJoint(x: 0.5, y: 0.6, confidence: 0.9),
                .middleMCP: HandJoint(x: 0.5, y: 0.4, confidence: 0.9),
                .thumbTip: HandJoint(x: 0.475, y: 0.35, confidence: 0.9),
                .indexTip: HandJoint(x: 0.525, y: 0.35, confidence: 0.9),
            ],
            inferenceDurationMs: 4.0
        )

        let r1 = nearHand.pinchRatio(between: .thumbTip, and: .indexTip)
        let r2 = farHand.pinchRatio(between: .thumbTip, and: .indexTip)
        #expect(r1 != nil)
        #expect(r2 != nil)
        if let r1, let r2 {
            #expect(abs(r1 - 0.25) < 1e-6)
            #expect(abs(r2 - 0.25) < 1e-6)
        }
    }

    @Test("Edge-on hand with the wrist out of view still reads as narrow")
    func edgeOnHandWithoutWristIsNarrow() {
        // Knuckles almost on top of each other (hand turned sideways), wrist below the frame.
        let joints: [HandJointName: HandJoint] = [
            .indexMCP: HandJoint(x: 0.500, y: 0.500, confidence: 0.9),
            .middleMCP: HandJoint(x: 0.503, y: 0.500, confidence: 0.9),
            .littleMCP: HandJoint(x: 0.508, y: 0.502, confidence: 0.9),
            .middlePIP: HandJoint(x: 0.503, y: 0.440, confidence: 0.9),
        ]
        let frame = HandFrame(timestamp: 0, joints: joints, inferenceDurationMs: 0)
        let ratio = frame.palmWidthRatio(minConfidence: 0.35) ?? 0
        #expect(ratio < 0.14)
        #expect(frame.wristOrEstimate(minConfidence: 0.35) == nil)
    }
}

