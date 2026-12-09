import CoreVideo
import Foundation
import Vision

/// Runs Apple Vision single-hand pose estimation on camera frames.
/// Designed to be used from a single serial capture queue.
public final class VisionHandTracker: @unchecked Sendable {
    private let request: VNDetectHumanHandPoseRequest

    public init(maximumHandCount: Int = 1) {
        let req = VNDetectHumanHandPoseRequest()
        req.maximumHandCount = maximumHandCount
        self.request = req
    }

    public func detectHand(in pixelBuffer: CVPixelBuffer, timestamp: TimeInterval) -> HandFrame? {
        detectHandWithTiming(in: pixelBuffer, timestamp: timestamp).frame
    }

    /// Zoom window around the last seen hand (Vision-normalized: bottom-left origin, unmirrored).
    /// A hand that is far from the camera is only a few dozen pixels wide; cropping to it lets
    /// Vision see it at a usable size instead of shrinking the whole frame. `nil` = full frame.
    private var regionOfInterest: CGRect?

    public func detectHandWithTiming(
        in pixelBuffer: CVPixelBuffer,
        timestamp: TimeInterval
    ) -> (frame: HandFrame?, inferenceMs: Double) {
        let start = CFAbsoluteTimeGetCurrent()
        let imageWidth = Double(CVPixelBufferGetWidth(pixelBuffer))
        let imageHeight = Double(CVPixelBufferGetHeight(pixelBuffer))

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        var usedRegion = regionOfInterest
        // A zoom window is only dropped when nothing is found inside it, so a false "hand" in the
        // crop (skin, sleeve, background) could hold it forever while the real hand moves outside,
        // and the cursor would follow that noise. Look at the whole frame again every so often.
        if Self.needsFullFrameCheck(zoomed: usedRegion != nil, now: timestamp, lastFullFrame: lastFullFrameTime) {
            usedRegion = nil
        }
        if usedRegion == nil { lastFullFrameTime = timestamp }
        var observations = perform(with: handler, region: usedRegion)
        if observations.isEmpty, usedRegion != nil {
            // Lost inside the zoom window (fast move, hand left it): retry once on the full frame.
            regionOfInterest = nil
            usedRegion = nil
            lastFullFrameTime = timestamp
            observations = perform(with: handler, region: nil)
        }
        let observation = chooseHand(from: observations, region: usedRegion, timestamp: timestamp)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        guard let observation,
              let recognized = try? observation.recognizedPoints(.all) else {
            regionOfInterest = nil
            return (nil, elapsedMs)
        }

        // Results come back relative to the region of interest; map them to the full frame.
        let region = usedRegion ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        var joints: [HandJointName: HandJoint] = [:]
        joints.reserveCapacity(recognized.count)
        var minX = 1.0, minY = 1.0, maxX = 0.0, maxY = 0.0
        var boxedJoints = 0

        for (vnName, name) in Self.jointMapping {
            guard let point = recognized[vnName] else { continue }
            let fullX = Double(region.minX) + Double(point.location.x) * Double(region.width)
            let fullY = Double(region.minY) + Double(point.location.y) * Double(region.height)
            if point.confidence >= 0.3 {
                minX = min(minX, fullX); maxX = max(maxX, fullX)
                minY = min(minY, fullY); maxY = max(maxY, fullY)
                boxedJoints += 1
            }
            // Vision coordinates are bottom-left and unmirrored; convert to mirrored top-left [0, 1].
            let mirroredX = min(max(1.0 - fullX, 0.0), 1.0)
            let topLeftY = min(max(1.0 - fullY, 0.0), 1.0)
            joints[name] = HandJoint(
                x: mirroredX,
                y: topLeftY,
                confidence: point.confidence
            )
        }

        guard !joints.isEmpty else {
            regionOfInterest = nil
            return (nil, elapsedMs)
        }

        if boxedJoints >= 6 {
            lastHandCenter = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
            lastHandCenterTime = timestamp
            let handBox = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            let candidate = Self.zoomRegion(minX: minX, minY: minY, maxX: maxX, maxY: maxY, imageWidth: imageWidth, imageHeight: imageHeight)
            regionOfInterest = Self.stabilizedRegion(current: usedRegion, candidate: candidate, handBox: handBox)
        } else {
            regionOfInterest = nil
        }

        let frame = HandFrame(
            timestamp: timestamp,
            joints: joints,
            inferenceDurationMs: elapsedMs
        )
        return (frame, elapsedMs)
    }

    /// Keeps the zoom window still while the hand stays comfortably inside it, so the crop doesn't
    /// jitter every frame. Grows immediately; shrinks only when the hand got much smaller (a fist
    /// closing must not tighten the window so much that re-opening the hand falls outside it).
    static func stabilizedRegion(current: CGRect?, candidate: CGRect?, handBox: CGRect) -> CGRect? {
        guard let candidate else { return nil }
        guard let current else { return candidate }
        // Inset only sides that aren't against the frame edge (a hand near the edge would otherwise
        // never count as "inside" and the crop would jump every frame).
        let mx = current.width * 0.15, my = current.height * 0.15
        let minX = current.minX <= 0.0001 ? current.minX : current.minX + mx
        let maxX = current.maxX >= 0.9999 ? current.maxX : current.maxX - mx
        let minY = current.minY <= 0.0001 ? current.minY : current.minY + my
        let maxY = current.maxY >= 0.9999 ? current.maxY : current.maxY - my
        let inner = CGRect(x: minX, y: minY, width: max(maxX - minX, 0), height: max(maxY - minY, 0))
        let handStillInside = inner.contains(handBox)
        let grewTooMuch = candidate.width > current.width * 1.2
        let shrankALot = candidate.width < current.width * 0.6
        return (handStillInside && !grewTooMuch && !shrankALot) ? current : candidate
    }

    public func resetTracking() {
        regionOfInterest = nil
        lastHandCenter = nil
        lastHandCenterTime = -1
        lastFullFrameTime = -.infinity
    }

    /// When the whole frame was last searched (Vision timestamps).
    private var lastFullFrameTime: TimeInterval = -.infinity
    /// Longest a zoom window is trusted before the whole frame is searched again.
    static let fullFrameCheckInterval: TimeInterval = 1.0

    static func needsFullFrameCheck(zoomed: Bool, now: TimeInterval, lastFullFrame: TimeInterval) -> Bool {
        // A clock that went backwards (another camera's timestamps) also forces a fresh look.
        zoomed && (now - lastFullFrame >= fullFrameCheckInterval || now < lastFullFrame)
    }

    private func perform(with handler: VNImageRequestHandler, region: CGRect?) -> [VNHumanHandPoseObservation] {
        request.regionOfInterest = region ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        return request.results ?? []
    }

    /// Where the controlling hand was last seen (Vision full-frame coordinates) and when.
    private var lastHandCenter: CGPoint?
    private var lastHandCenterTime: TimeInterval = -1

    /// With two hands in view (your other hand, or someone walking past), keep following the hand
    /// that was already in control instead of whichever one Vision happens to list first.
    private func chooseHand(
        from observations: [VNHumanHandPoseObservation],
        region: CGRect?,
        timestamp: TimeInterval
    ) -> VNHumanHandPoseObservation? {
        guard observations.count > 1 else { return observations.first }
        let r = region ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let candidates: [(center: CGPoint, size: Double)] = observations.map { obs in
            guard let points = try? obs.recognizedPoints(.all) else { return (CGPoint(x: -10, y: -10), 0) }
            var minX = 1.0, minY = 1.0, maxX = 0.0, maxY = 0.0
            var any = false
            for point in points.values where point.confidence >= 0.3 {
                let x = Double(r.minX) + Double(point.location.x) * Double(r.width)
                let y = Double(r.minY) + Double(point.location.y) * Double(r.height)
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                any = true
            }
            guard any else { return (CGPoint(x: -10, y: -10), 0) }
            return (CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2), max(maxX - minX, maxY - minY))
        }
        let recent = (timestamp - lastHandCenterTime) < 0.6 ? lastHandCenter : nil
        let index = Self.pickHand(candidates: candidates, lastCenter: recent)
        return observations[index]
    }

    /// Nearest to where the controlling hand just was; with no recent hand, the biggest (closest) one.
    static func pickHand(candidates: [(center: CGPoint, size: Double)], lastCenter: CGPoint?) -> Int {
        guard !candidates.isEmpty else { return 0 }
        if let last = lastCenter {
            let distances = candidates.map { hypot($0.center.x - last.x, $0.center.y - last.y) }
            return distances.indices.min { distances[$0] < distances[$1] } ?? 0
        }
        return candidates.indices.max { candidates[$0].size < candidates[$1].size } ?? 0
    }

    /// Square (in pixels) window ~2.6x the hand's size, so normal motion between frames stays inside it.
    /// Returns `nil` when the hand is already big in frame: zooming would gain nothing.
    static func zoomRegion(
        minX: Double, minY: Double, maxX: Double, maxY: Double,
        imageWidth: Double, imageHeight: Double
    ) -> CGRect? {
        guard imageWidth > 0, imageHeight > 0, maxX > minX, maxY > minY else { return nil }
        let shortSide = min(imageWidth, imageHeight)
        let handPx = max((maxX - minX) * imageWidth, (maxY - minY) * imageHeight)
        let sidePx = max(handPx * 2.6 + 24, shortSide * 0.30)
        // Only zoom when the hand is genuinely small (standing back); at the desk use the full frame.
        guard sidePx < shortSide * 0.65 else { return nil }
        let w = sidePx / imageWidth
        let h = sidePx / imageHeight
        let cx = (minX + maxX) / 2
        let cy = (minY + maxY) / 2
        let x = min(max(cx - w / 2, 0), 1 - w)
        let y = min(max(cy - h / 2, 0), 1 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private static let jointMapping: [(VNHumanHandPoseObservation.JointName, HandJointName)] = [
        (.wrist, .wrist),
        (.thumbCMC, .thumbCMC),
        (.thumbMP, .thumbMP),
        (.thumbIP, .thumbIP),
        (.thumbTip, .thumbTip),
        (.indexMCP, .indexMCP),
        (.indexPIP, .indexPIP),
        (.indexDIP, .indexDIP),
        (.indexTip, .indexTip),
        (.middleMCP, .middleMCP),
        (.middlePIP, .middlePIP),
        (.middleDIP, .middleDIP),
        (.middleTip, .middleTip),
        (.ringMCP, .ringMCP),
        (.ringPIP, .ringPIP),
        (.ringDIP, .ringDIP),
        (.ringTip, .ringTip),
        (.littleMCP, .littleMCP),
        (.littlePIP, .littlePIP),
        (.littleDIP, .littleDIP),
        (.littleTip, .littleTip),
    ]
}
