import AirCore
import CoreGraphics
import Testing

@Suite("CursorMapper")
struct CursorMapperTests {
    @Test("Active zone corners map to display corners")
    func cornersMapAccurately() {
        let mapper = CursorMapper(activeZone: ActiveZone(minX: 0.2, maxX: 0.8, minY: 0.2, maxY: 0.8))
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)

        let topLeft = mapper.map(normalizedPoint: CGPoint(x: 0.2, y: 0.2), to: bounds)
        let bottomRight = mapper.map(normalizedPoint: CGPoint(x: 0.8, y: 0.8), to: bounds)
        let center = mapper.map(normalizedPoint: CGPoint(x: 0.5, y: 0.5), to: bounds)

        #expect(abs(topLeft.x - 0) < 1e-6)
        #expect(abs(topLeft.y - 0) < 1e-6)
        #expect(abs(bottomRight.x - 1000) < 1e-6)
        #expect(abs(bottomRight.y - 800) < 1e-6)
        #expect(abs(center.x - 500) < 1e-6)
        #expect(abs(center.y - 400) < 1e-6)
    }

    @Test("Out-of-zone points clamp cleanly inside display")
    func clampsOutOfBounds() {
        let mapper = CursorMapper(activeZone: ActiveZone(minX: 0.25, maxX: 0.75, minY: 0.25, maxY: 0.75))
        let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)

        let low = mapper.map(normalizedPoint: CGPoint(x: 0.0, y: 0.05), to: bounds)
        let high = mapper.map(normalizedPoint: CGPoint(x: 0.99, y: 1.2), to: bounds)

        #expect(low == CGPoint(x: 0, y: 0))
        #expect(high == CGPoint(x: 1920, y: 1080))
    }

    @Test("Non-zero display origin offsets output correctly")
    func nonZeroDisplayOrigin() {
        let mapper = CursorMapper(activeZone: ActiveZone(minX: 0.0, maxX: 1.0, minY: 0.0, maxY: 1.0))
        let secondary = CGRect(x: -1440, y: 120, width: 1440, height: 900)

        let center = mapper.map(normalizedPoint: CGPoint(x: 0.5, y: 0.5), to: secondary)
        #expect(abs(center.x - (-720)) < 1e-6)
        #expect(abs(center.y - 570) < 1e-6)
    }

    @Test("Relative trackpad tracker moves smoothly and resumes without jumping after liftHand")
    func relativeTrackerLiftsWithoutJump() {
        var tracker = RelativeCursorTracker(sensitivity: 1.0, microDeadZone: 0.001)
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let seed = CGPoint(x: 500, y: 400)

        let p0 = tracker.update(normalizedAnchor: CGPoint(x: 0.5, y: 0.5), timestamp: 0.0, displayBounds: bounds, seedCursor: seed)
        #expect(p0 == seed)

        let p1 = tracker.update(normalizedAnchor: CGPoint(x: 0.55, y: 0.5), timestamp: 0.033, displayBounds: bounds, seedCursor: seed)
        #expect(p1.x > seed.x)
        #expect(abs(p1.y - seed.y) < 1e-6)

        // Lift hand (fist or dropped hand), re-enter far away -> cursor stays right at p1
        tracker.liftHand()
        let p2 = tracker.update(normalizedAnchor: CGPoint(x: 0.2, y: 0.8), timestamp: 0.2, displayBounds: bounds, seedCursor: seed)
        #expect(p2 == p1)
    }
}
