import CoreGraphics
import Testing
@testable import AirCore

@Suite("Multiple displays")
struct MultiDisplayTests {
    let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
    // External monitor to the right, taller, top-aligned.
    let external = CGRect(x: 1512, y: -300, width: 2560, height: 1440)

    @Test func cursorCanCrossOntoTheSecondDisplay() {
        let point = CGPoint(x: 2000, y: 500)
        #expect(CursorMapper.clampToScreens(point, primary: laptop, displays: [laptop, external]) == point)
    }

    @Test func pointInTheGapSnapsToTheNearestScreen() {
        // Below the laptop's bottom edge but left of the external display: not on any screen.
        let point = CGPoint(x: 1400, y: 1100)
        let clamped = CursorMapper.clampToScreens(point, primary: laptop, displays: [laptop, external])
        #expect(laptop.contains(clamped) || external.contains(clamped))
        #expect(clamped.x <= 1512 + 1)
    }

    @Test func singleDisplayClampsAsBefore() {
        let clamped = CursorMapper.clampToScreens(CGPoint(x: 5000, y: -50), primary: laptop, displays: [laptop])
        #expect(clamped == CGPoint(x: laptop.maxX - 1, y: 0))
    }

    @Test func pushingAgainstTheDockNearASeamStaysOnTheLaptop() {
        // Laptop bottom edge, right next to the taller external display.
        let previous = CGPoint(x: 1500, y: 975)
        let clamped = CursorMapper.clampToScreens(CGPoint(x: 1500, y: 1020), primary: laptop, displays: [laptop, external], from: previous)
        #expect(laptop.contains(clamped))
        #expect(clamped.x == 1500)
    }

    @Test func slidingAlongTheTopEdgeCrossesOntoTheNextDisplay() {
        let topAligned = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        let clamped = CursorMapper.clampToScreens(CGPoint(x: 1530, y: -2), primary: laptop, displays: [laptop, topAligned], from: CGPoint(x: 1500, y: 5))
        #expect(topAligned.contains(clamped))
    }
}
