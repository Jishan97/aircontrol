import CoreGraphics
import Foundation

/// A single tracked hand joint in mirrored, top-left normalized coordinates `[0, 1]`.
public struct HandJoint: Sendable, Codable, Equatable {
    public let x: Double
    public let y: Double
    public let confidence: Float

    public init(x: Double, y: Double, confidence: Float) {
        self.x = x
        self.y = y
        self.confidence = confidence
    }

    public var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }
}

/// All 21 hand joints produced by Apple Vision hand pose detection.
public enum HandJointName: String, CaseIterable, Sendable, Codable {
    case wrist
    case thumbCMC
    case thumbMP
    case thumbIP
    case thumbTip
    case indexMCP
    case indexPIP
    case indexDIP
    case indexTip
    case middleMCP
    case middlePIP
    case middleDIP
    case middleTip
    case ringMCP
    case ringPIP
    case ringDIP
    case ringTip
    case littleMCP
    case littlePIP
    case littleDIP
    case littleTip
}

/// A single frame of tracked hand landmarks and timing metrics.
public struct HandFrame: Sendable, Codable, Equatable {
    public let timestamp: TimeInterval
    public let joints: [HandJointName: HandJoint]
    public let inferenceDurationMs: Double

    public init(
        timestamp: TimeInterval,
        joints: [HandJointName: HandJoint],
        inferenceDurationMs: Double
    ) {
        self.timestamp = timestamp
        self.joints = joints
        self.inferenceDurationMs = inferenceDurationMs
    }

    public func joint(_ name: HandJointName, minConfidence: Float = 0.4) -> HandJoint? {
        guard let joint = joints[name], joint.confidence >= minConfidence else {
            return nil
        }
        return joint
    }

    /// Tracks a single fixed knuckle (`middleMCP`) instead of averaging a shifting subset
    /// of joints so a single dropped landmark never causes a 30–50 px cursor jump.
    public func anchorPoint(minConfidence: Float = 0.4) -> CGPoint? {
        if let middleMCP = joint(.middleMCP, minConfidence: minConfidence) {
            return middleMCP.cgPoint
        }
        if let indexMCP = joint(.indexMCP, minConfidence: minConfidence) {
            return indexMCP.cgPoint
        }
        if let wrist = joint(.wrist, minConfidence: minConfidence) {
            return wrist.cgPoint
        }
        return nil
    }

    /// Rigid 4-joint palm-base centroid (`wrist + indexMCP + middleMCP + ringMCP`) that cuts single-joint
    /// Vision landmark noise roughly in half with zero added lag. Returns `nil` unless all 4 rigid joints
    /// pass `minConfidence` so partial dropouts never cause centroid teleports.
    public func rigidPalmCentroid(minConfidence: Float = 0.35) -> CGPoint? {
        guard
            // Estimated when the wrist dips out of view, so the anchor doesn't jump to a single knuckle.
            let wrist = wristOrEstimate(minConfidence: minConfidence),
            let indexMCP = joint(.indexMCP, minConfidence: minConfidence),
            let middleMCP = joint(.middleMCP, minConfidence: minConfidence),
            let ringMCP = joint(.ringMCP, minConfidence: minConfidence)
        else {
            return nil
        }
        let x = wrist.x * 0.20 + indexMCP.x * 0.25 + middleMCP.x * 0.30 + ringMCP.x * 0.25
        let y = wrist.y * 0.20 + indexMCP.y * 0.25 + middleMCP.y * 0.30 + ringMCP.y * 0.25
        return CGPoint(x: x, y: y)
    }

    /// Rigid 3-knuckle palm bar (`indexMCP + middleMCP + ringMCP`) for Compact Wrist-Pivot steering:
    /// when the forearm/wrist rests stationary on a desk, excluding the anchored wrist captures ~25% more
    /// natural 2D wrist-tilt travel while preserving 3-joint noise averaging and zero dip coupling.
    public func knuckleBarCentroid(minConfidence: Float = 0.35) -> CGPoint? {
        guard
            let indexMCP = joint(.indexMCP, minConfidence: minConfidence),
            let middleMCP = joint(.middleMCP, minConfidence: minConfidence),
            let ringMCP = joint(.ringMCP, minConfidence: minConfidence)
        else {
            return nil
        }
        let x = indexMCP.x * 0.30 + middleMCP.x * 0.40 + ringMCP.x * 0.30
        let y = indexMCP.y * 0.30 + middleMCP.y * 0.40 + ringMCP.y * 0.30
        return CGPoint(x: x, y: y)
    }

    /// Midpoint between thumb tip and index tip used as the "pen tip" while pen-pinching.
    /// Falls back to `anchorPoint` if either fingertip momentarily loses confidence.
    public func penTipPoint(minConfidence: Float = 0.35) -> CGPoint? {
        if let thumb = joint(.thumbTip, minConfidence: minConfidence),
           let index = joint(.indexTip, minConfidence: minConfidence) {
            return CGPoint(x: (thumb.x + index.x) * 0.5, y: (thumb.y + index.y) * 0.5)
        }
        return anchorPoint(minConfidence: minConfidence)
    }

    /// Blended index fingertip + index knuckle pointer (`65% indexTip + 35% indexMCP`) for
    /// compact Air Trackpad gliding using natural wrist/finger motion instead of big arm sweeps.
    public func indexPointerPoint(minConfidence: Float = 0.35) -> CGPoint? {
        if let tip = joint(.indexTip, minConfidence: minConfidence),
           let mcp = joint(.indexMCP, minConfidence: minConfidence) {
            return CGPoint(x: tip.x * 0.65 + mcp.x * 0.35, y: tip.y * 0.65 + mcp.y * 0.35)
        }
        if let mcp = joint(.indexMCP, minConfidence: minConfidence) {
            return mcp.cgPoint
        }
        return anchorPoint(minConfidence: minConfidence)
    }

    /// High-reach index-finger air-trackpad anchor (`88% indexTip + 12% indexPIP`) designed for
    /// resting the wrist/palm still and sliding just the index finger across a small ~5 cm air pad.
    /// Both joints move with the finger while damping single-joint tip noise.
    public func indexFingerTrackpadAnchor(minConfidence: Float = 0.35) -> CGPoint? {
        if let tip = joint(.indexTip, minConfidence: minConfidence),
           let pip = joint(.indexPIP, minConfidence: minConfidence) {
            return CGPoint(x: tip.x * 0.88 + pip.x * 0.12, y: tip.y * 0.88 + pip.y * 0.12)
        }
        if let tip = joint(.indexTip, minConfidence: minConfidence) {
            return tip.cgPoint
        }
        return nil
    }

    /// The wrist, or — when it has dropped below the bottom of a laptop webcam's view (a hand
    /// resting low near the keyboard) — an estimate from the knuckles: it sits about 1.2 palm-widths
    /// from the middle knuckle, on the side away from the fingers.
    public func wristOrEstimate(minConfidence: Float = 0.4) -> HandJoint? {
        if let wrist = joint(.wrist, minConfidence: minConfidence) { return wrist }
        guard
            let indexMCP = joint(.indexMCP, minConfidence: minConfidence),
            let littleMCP = joint(.littleMCP, minConfidence: minConfidence),
            let middleMCP = joint(.middleMCP, minConfidence: minConfidence),
            let middlePIP = joint(.middlePIP, minConfidence: minConfidence)
        else {
            return nil
        }
        let kx = littleMCP.x - indexMCP.x
        let ky = littleMCP.y - indexMCP.y
        let palmWidth = hypot(kx, ky)
        // An edge-on hand has a tiny knuckle line: no trustworthy wrist estimate from it.
        let fingerSegment = hypot(middlePIP.x - middleMCP.x, middlePIP.y - middleMCP.y)
        guard palmWidth > 0.005, palmWidth >= fingerSegment * 0.5 else { return nil }
        // Perpendicular to the knuckle line, pointing away from the fingers.
        var nx = -ky / palmWidth
        var ny = kx / palmWidth
        if nx * (middlePIP.x - middleMCP.x) + ny * (middlePIP.y - middleMCP.y) > 0 {
            nx = -nx
            ny = -ny
        }
        let confidence = min(indexMCP.confidence, littleMCP.confidence, middleMCP.confidence, middlePIP.confidence) * 0.8
        return HandJoint(
            x: middleMCP.x + nx * palmWidth * 1.2,
            y: middleMCP.y + ny * palmWidth * 1.2,
            confidence: max(confidence, minConfidence)
        )
    }

    /// Reference hand size in normalized coordinates for distance-invariant gesture thresholds.
    public func handScale(minConfidence: Float = 0.4) -> Double? {
        guard let wrist = wristOrEstimate(minConfidence: minConfidence) else {
            return nil
        }
        let target = joint(.middleMCP, minConfidence: minConfidence)
            ?? joint(.indexMCP, minConfidence: minConfidence)
        guard let ref = target else { return nil }
        let dist = hypot(ref.x - wrist.x, ref.y - wrist.y)
        return dist > 0.01 ? dist : nil
    }

    /// Returns the Euclidean distance between two joints normalized by `handScale`.
    public func pinchRatio(
        between a: HandJointName,
        and b: HandJointName,
        minConfidence: Float = 0.4
    ) -> Double? {
        guard
            let jointA = joint(a, minConfidence: minConfidence),
            let jointB = joint(b, minConfidence: minConfidence),
            let scale = handScale(minConfidence: minConfidence)
        else {
            return nil
        }
        return hypot(jointA.x - jointB.x, jointA.y - jointB.y) / scale
    }

    /// Approximate palm width (`indexMCP` to `littleMCP`) relative to `handScale`.
    /// Drops sharply when the hand turns edge-on to a 2D webcam, helping prevent false depth-overlap pinches.
    public func palmWidthRatio(minConfidence: Float = 0.4) -> Double? {
        guard
            let indexMCP = joint(.indexMCP, minConfidence: minConfidence),
            let littleMCP = joint(.littleMCP, minConfidence: minConfidence)
        else {
            return nil
        }
        let palmWidth = hypot(indexMCP.x - littleMCP.x, indexMCP.y - littleMCP.y)
        if joint(.wrist, minConfidence: minConfidence) != nil, let scale = handScale(minConfidence: minConfidence) {
            return palmWidth / scale
        }
        // Wrist out of view: dividing by a wrist estimated from this same palm width would always
        // give the same ratio. Compare against the middle finger's first segment instead
        // (about 0.43 × hand length) so an edge-on hand still reads as narrow.
        guard
            let middleMCP = joint(.middleMCP, minConfidence: minConfidence),
            let middlePIP = joint(.middlePIP, minConfidence: minConfidence)
        else {
            return nil
        }
        let segment = hypot(middlePIP.x - middleMCP.x, middlePIP.y - middleMCP.y)
        guard segment > 0.003 else { return nil }
        return palmWidth / (segment / 0.43)
    }
}
