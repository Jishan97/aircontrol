import Foundation
import Testing
@testable import AirCore

@Suite("Session recording")
struct SessionRecordingTests {
    @Test func recordedFrameRoundTripsThroughJSON() throws {
        let frame = HandFrame(
            timestamp: 12.5,
            joints: [.wrist: HandJoint(x: 0.4, y: 0.6, confidence: 0.9), .indexTip: HandJoint(x: 0.5, y: 0.3, confidence: 0.8)],
            inferenceDurationMs: 9.5
        )
        let original = RecordedFrame(t: 12.5, frame: frame, state: "tracking", events: ["leftClick"])
        let decoded = try JSONDecoder().decode(RecordedFrame.self, from: JSONEncoder().encode(original))
        #expect(decoded.frame == frame)
        #expect(decoded.state == "tracking")
        #expect(decoded.events == ["leftClick"])
    }
}
