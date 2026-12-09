import CoreGraphics
import Testing
@testable import AirCore

@Suite("Vision hand zoom window")
struct VisionHandTrackerZoomTests {
    @Test func farHandGetsZoomWindowContainingIt() throws {
        // 40 px hand in a 640x480 frame (someone standing back from the laptop).
        let minX = 300.0 / 640, maxX = 340.0 / 640, minY = 200.0 / 480, maxY = 240.0 / 480
        let region = try #require(VisionHandTracker.zoomRegion(minX: minX, minY: minY, maxX: maxX, maxY: maxY, imageWidth: 640, imageHeight: 480))
        #expect(region.minX <= minX && region.maxX >= maxX)
        #expect(region.minY <= minY && region.maxY >= maxY)
        // Square in pixels and much smaller than the frame (that is the zoom).
        #expect(abs(region.width * 640 - region.height * 480) < 0.5)
        #expect(region.width < 0.4)
    }

    @Test func nearHandUsesFullFrame() {
        // 300 px hand close to the camera: zooming would gain nothing.
        #expect(VisionHandTracker.zoomRegion(minX: 0.2, minY: 0.1, maxX: 0.67, maxY: 0.73, imageWidth: 640, imageHeight: 480) == nil)
    }

    @Test func zoomWindowStaysInsideFrameAtEdges() throws {
        let region = try #require(VisionHandTracker.zoomRegion(minX: 0.0, minY: 0.92, maxX: 0.06, maxY: 1.0, imageWidth: 640, imageHeight: 480))
        #expect(region.minX >= 0 && region.minY >= 0)
        #expect(region.maxX <= 1.0001 && region.maxY <= 1.0001)
    }
}

@Suite("Vision hand zoom stability")
struct VisionHandTrackerZoomStabilityTests {
    let current = CGRect(x: 0.40, y: 0.40, width: 0.30, height: 0.40)

    @Test func keepsWindowWhileHandStaysInside() {
        let hand = CGRect(x: 0.50, y: 0.52, width: 0.08, height: 0.12)
        let candidate = CGRect(x: 0.42, y: 0.41, width: 0.28, height: 0.37)
        #expect(VisionHandTracker.stabilizedRegion(current: current, candidate: candidate, handBox: hand) == current)
    }

    @Test func followsHandNearTheEdge() {
        let hand = CGRect(x: 0.64, y: 0.52, width: 0.05, height: 0.10)
        let candidate = CGRect(x: 0.52, y: 0.41, width: 0.28, height: 0.37)
        #expect(VisionHandTracker.stabilizedRegion(current: current, candidate: candidate, handBox: hand) == candidate)
    }

    @Test func fistDoesNotShrinkWindowSlightly() {
        let fist = CGRect(x: 0.52, y: 0.55, width: 0.06, height: 0.09)
        let smaller = CGRect(x: 0.45, y: 0.46, width: 0.22, height: 0.29)
        #expect(VisionHandTracker.stabilizedRegion(current: current, candidate: smaller, handBox: fist) == current)
    }

    @Test func dropsZoomWhenHandComesClose() {
        #expect(VisionHandTracker.stabilizedRegion(current: current, candidate: nil, handBox: .zero) == nil)
    }
}

@Suite("Two hands in view")
struct VisionHandTrackerPickHandTests {
    let controlling = (center: CGPoint(x: 0.40, y: 0.50), size: 0.10)
    let bystander = (center: CGPoint(x: 0.80, y: 0.55), size: 0.25)

    @Test func keepsFollowingTheControllingHand() {
        // The bystander's hand is bigger (closer), but control stays with the hand already in use.
        let index = VisionHandTracker.pickHand(candidates: [bystander, controlling], lastCenter: CGPoint(x: 0.41, y: 0.49))
        #expect(index == 1)
    }

    @Test func withNoRecentHandPicksTheClosestOne() {
        let index = VisionHandTracker.pickHand(candidates: [controlling, bystander], lastCenter: nil)
        #expect(index == 1)
    }
}


@Suite("Zoom window at the frame edge")
struct VisionHandTrackerEdgeTests {
    @Test func handNearTheEdgeKeepsTheWindowStill() {
        let current = CGRect(x: 0, y: 0.30, width: 0.30, height: 0.40) // flush with the left edge
        let hand = CGRect(x: 0.01, y: 0.42, width: 0.06, height: 0.10)
        let candidate = CGRect(x: 0, y: 0.31, width: 0.28, height: 0.38)
        #expect(VisionHandTracker.stabilizedRegion(current: current, candidate: candidate, handBox: hand) == current)
    }
}

@Suite("Zoom window is re-checked against the full frame")
struct VisionHandTrackerFullFrameCheckTests {
    @Test func fullFrameNeverNeedsARecheck() {
        #expect(!VisionHandTracker.needsFullFrameCheck(zoomed: false, now: 100, lastFullFrame: 0))
    }

    @Test func freshZoomWindowIsTrusted() {
        #expect(!VisionHandTracker.needsFullFrameCheck(zoomed: true, now: 100.4, lastFullFrame: 100))
    }

    @Test func zoomWindowHeldTooLongIsRechecked() {
        // e.g. a false "hand" inside the crop kept it alive through a long fist lock.
        #expect(VisionHandTracker.needsFullFrameCheck(zoomed: true, now: 101.0, lastFullFrame: 100))
        #expect(VisionHandTracker.needsFullFrameCheck(zoomed: true, now: 700, lastFullFrame: 100))
    }

    @Test func clockGoingBackwardsForcesARecheck() {
        #expect(VisionHandTracker.needsFullFrameCheck(zoomed: true, now: 50, lastFullFrame: 100))
    }

    @Test func afterResetTheFirstZoomedFrameIsRechecked() {
        #expect(VisionHandTracker.needsFullFrameCheck(zoomed: true, now: 5, lastFullFrame: -.infinity))
    }
}
