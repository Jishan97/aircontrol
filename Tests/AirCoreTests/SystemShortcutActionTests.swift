import AirCore
import Foundation
import Testing

@Suite("SystemShortcutAction")
struct SystemShortcutActionTests {
    @Test("All overlay shortcuts have non-empty titles, symbols, shortcut hints, and unique IDs")
    func metadataCompleteness() {
        let all = SystemShortcutAction.allCases
        #expect(all.count >= 8)
        #expect(all.first == .missionControl)
        #expect(all.contains(.dictationFn))
        #expect(SystemShortcutAction.dictationFn.shortcutHint == "fn ×2")
        #expect(SystemShortcutAction.dictationFn.symbolName == "mic.fill")

        var seenIDs = Set<String>()
        for action in all {
            #expect(!action.title.isEmpty)
            #expect(!action.symbolName.isEmpty)
            #expect(!action.shortcutHint.isEmpty)
            #expect(!action.helpText.isEmpty)
            #expect(seenIDs.insert(action.id).inserted)
        }
    }

    @Test("Command Bar shortcut action invokes onCommandBar callback cleanly")
    @MainActor
    func commandBarActionInvokesCallback() {
        var opened = false
        SystemShortcutAction.commandBar.perform {
            opened = true
        }
        #expect(opened)
    }

    @Test("RadialWheelGeometry maps center dead-zone to nil and cardinal/diagonal angles to exact slices")
    func radialWheelPolarMapping() {
        let center = CGPoint(x: 500, y: 400)
        let count = RadialWheelGeometry.defaultActions.count
        #expect(count == 8)

        // Inside cancel dead-zone -> nil
        #expect(RadialWheelGeometry.sliceIndex(for: CGPoint(x: 510, y: 410), center: center, count: count) == nil)

        // 12 o'clock (up = negative y) -> index 0 (Mission Control / Windows)
        #expect(RadialWheelGeometry.sliceIndex(for: CGPoint(x: 500, y: 310), center: center, count: count) == 0)
        // 1:30 (up-right) -> index 1 (Dictate)
        #expect(RadialWheelGeometry.sliceIndex(for: CGPoint(x: 565, y: 335), center: center, count: count) == 1)
        // 3 o'clock (right) -> index 2 (Next Space)
        #expect(RadialWheelGeometry.sliceIndex(for: CGPoint(x: 590, y: 400), center: center, count: count) == 2)
        // 6 o'clock (down = positive y) -> index 4 (Command Bar)
        #expect(RadialWheelGeometry.sliceIndex(for: CGPoint(x: 500, y: 490), center: center, count: count) == 4)
        // 9 o'clock (left) -> index 6 (Previous Space)
        #expect(RadialWheelGeometry.sliceIndex(for: CGPoint(x: 410, y: 400), center: center, count: count) == 6)
    }
}
