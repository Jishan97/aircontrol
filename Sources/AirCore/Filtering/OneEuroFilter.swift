import CoreGraphics
import Foundation

/// Adaptive 1D low-pass filter (Casiez et al., 2012) with an optional derivative noise floor
/// so resting webcam landmark jitter never self-amplifies `beta`, keeping hovering rock-steady
/// while deliberate motion remains crisp and lag-free.
public struct OneEuroFilter1D: Sendable {
    public var minCutoff: Double
    public var beta: Double
    public var dCutoff: Double
    /// Derivatives with magnitude below this floor are treated as sensor noise (keeps cutoff at `minCutoff`).
    public var derivativeNoiseFloor: Double

    private var hasPrevious = false
    private var prevTimestamp: TimeInterval = 0
    private var prevFiltered: Double = 0
    private var prevDerivative: Double = 0

    public init(
        minCutoff: Double = 1.0,
        beta: Double = 0.05,
        dCutoff: Double = 1.0,
        derivativeNoiseFloor: Double = 0.0
    ) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
        self.derivativeNoiseFloor = derivativeNoiseFloor
    }

    public mutating func reset() {
        hasPrevious = false
        prevTimestamp = 0
        prevFiltered = 0
        prevDerivative = 0
    }

    public mutating func filter(value: Double, timestamp: TimeInterval) -> Double {
        guard hasPrevious else {
            hasPrevious = true
            prevTimestamp = timestamp
            prevFiltered = value
            prevDerivative = 0
            return value
        }

        let dt = max(timestamp - prevTimestamp, 1.0 / 240.0)
        prevTimestamp = timestamp

        let rawDerivative = (value - prevFiltered) / dt
        let alphaD = Self.smoothingFactor(dt: dt, cutoff: dCutoff)
        let smoothedDerivative = Self.exponentialSmooth(alpha: alphaD, current: rawDerivative, previous: prevDerivative)
        prevDerivative = smoothedDerivative

        let effectiveDerivative = max(0.0, abs(smoothedDerivative) - derivativeNoiseFloor)
        let cutoff = minCutoff + beta * effectiveDerivative
        let alpha = Self.smoothingFactor(dt: dt, cutoff: cutoff)
        let filtered = Self.exponentialSmooth(alpha: alpha, current: value, previous: prevFiltered)
        prevFiltered = filtered
        return filtered
    }

    private static func smoothingFactor(dt: Double, cutoff: Double) -> Double {
        let r = 2.0 * Double.pi * max(cutoff, 0.0001) * dt
        return r / (r + 1.0)
    }

    private static func exponentialSmooth(alpha: Double, current: Double, previous: Double) -> Double {
        alpha * current + (1.0 - alpha) * previous
    }
}

/// Paired 2D One Euro filter with optional derivative noise floor, 3-frame spike rejection,
/// and normalized dead-zone to eliminate idle webcam shimmer.
public struct OneEuroFilter2D: Sendable {
    public var deadZone: Double
    public var enableMedianSpikeFilter: Bool

    private var xFilter: OneEuroFilter1D
    private var yFilter: OneEuroFilter1D
    private var recentRaw: [CGPoint] = []
    private var lastOutput: CGPoint?

    public init(
        minCutoff: Double = 0.75,
        beta: Double = 0.45,
        dCutoff: Double = 1.0,
        deadZone: Double = 0.0012,
        derivativeNoiseFloor: Double = 0.0,
        enableMedianSpikeFilter: Bool = false
    ) {
        self.deadZone = deadZone
        self.enableMedianSpikeFilter = enableMedianSpikeFilter
        self.xFilter = OneEuroFilter1D(
            minCutoff: minCutoff,
            beta: beta,
            dCutoff: dCutoff,
            derivativeNoiseFloor: derivativeNoiseFloor
        )
        self.yFilter = OneEuroFilter1D(
            minCutoff: minCutoff,
            beta: beta,
            dCutoff: dCutoff,
            derivativeNoiseFloor: derivativeNoiseFloor
        )
    }

    public mutating func reset() {
        xFilter.reset()
        yFilter.reset()
        recentRaw.removeAll(keepingCapacity: true)
        lastOutput = nil
    }

    public mutating func filter(point: CGPoint, timestamp: TimeInterval) -> CGPoint {
        let despiked: CGPoint
        if enableMedianSpikeFilter {
            recentRaw.append(point)
            if recentRaw.count > 3 {
                recentRaw.removeFirst()
            }
            if recentRaw.count == 3 {
                // Outlier-gated 3-frame median: rejects sudden single-frame Vision landmark teleports
                // (> 6% of frame in 1 tick while previously steady) without adding 1-frame startup lag
                // to genuine hand movement.
                let prevDelta = hypot(recentRaw[1].x - recentRaw[0].x, recentRaw[1].y - recentRaw[0].y)
                let currDelta = hypot(recentRaw[2].x - recentRaw[1].x, recentRaw[2].y - recentRaw[1].y)
                if currDelta > 0.06 && currDelta > prevDelta * 3.5 {
                    let mx = Self.median3(recentRaw[0].x, recentRaw[1].x, recentRaw[2].x)
                    let my = Self.median3(recentRaw[0].y, recentRaw[1].y, recentRaw[2].y)
                    despiked = CGPoint(x: mx, y: my)
                } else {
                    despiked = point
                }
            } else {
                despiked = point
            }
        } else {
            despiked = point
        }

        let fx = xFilter.filter(value: despiked.x, timestamp: timestamp)
        let fy = yFilter.filter(value: despiked.y, timestamp: timestamp)
        let candidate = CGPoint(x: fx, y: fy)

        if let prev = lastOutput, hypot(candidate.x - prev.x, candidate.y - prev.y) < deadZone {
            return prev
        }
        lastOutput = candidate
        return candidate
    }

    private static func median3(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat) -> CGFloat {
        if a <= b {
            if b <= c { return b }
            return a <= c ? c : a
        } else {
            if a <= c { return a }
            return b <= c ? c : b
        }
    }
}
