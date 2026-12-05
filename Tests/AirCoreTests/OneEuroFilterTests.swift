import AirCore
import CoreGraphics
import Testing

@Suite("OneEuroFilter")
struct OneEuroFilterTests {
    @Test("Constant signal stays constant")
    func constantSignal() {
        var filter = OneEuroFilter1D(minCutoff: 1.0, beta: 0.05, dCutoff: 1.0)
        for i in 0..<20 {
            let output = filter.filter(value: 0.5, timestamp: Double(i) * 0.016)
            #expect(abs(output - 0.5) < 1e-9)
        }
    }

    @Test("Step response converges toward target")
    func stepResponse() {
        var filter = OneEuroFilter1D(minCutoff: 1.5, beta: 0.2, dCutoff: 1.0)
        _ = filter.filter(value: 0.0, timestamp: 0.0)
        var last = 0.0
        for i in 1...40 {
            last = filter.filter(value: 1.0, timestamp: Double(i) * 0.016)
        }
        #expect(last > 0.95)
        #expect(last <= 1.0001)
    }

    @Test("2D filter dead-zone suppresses micro-jitter when still")
    func deadZoneSuppression() {
        var filter = OneEuroFilter2D(minCutoff: 1.0, beta: 0.05, dCutoff: 1.0, deadZone: 0.005)
        let first = filter.filter(point: CGPoint(x: 0.5, y: 0.5), timestamp: 0.0)
        let second = filter.filter(point: CGPoint(x: 0.5005, y: 0.5005), timestamp: 0.016)
        #expect(second == first)
    }

    @Test("Reset clears previous state")
    func resetClearsState() {
        var filter = OneEuroFilter2D(deadZone: 0.01)
        _ = filter.filter(point: CGPoint(x: 0.2, y: 0.2), timestamp: 0.0)
        filter.reset()
        let next = filter.filter(point: CGPoint(x: 0.8, y: 0.9), timestamp: 0.016)
        #expect(next == CGPoint(x: 0.8, y: 0.9))
    }
}
