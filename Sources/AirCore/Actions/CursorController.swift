import AppKit
import AVFoundation
import ApplicationServices
import CoreGraphics
import Foundation
import os

/// Metadata about a dictation app installed or running on this Mac.
public struct DictationAppInfo: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let bundleIdentifier: String
    public let isInstalled: Bool
    public let isRunning: Bool
    public let defaultHint: String

    public init(
        id: String,
        name: String,
        bundleIdentifier: String,
        isInstalled: Bool,
        isRunning: Bool,
        defaultHint: String
    ) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.isInstalled = isInstalled
        self.isRunning = isRunning
        self.defaultHint = defaultHint
    }
}

/// Low-level pointer control, Accessibility permission helpers, dictation app discovery,
/// and Spike 4 hotkey simulation.
public enum CursorController {
    /// Shared HID event source so macOS, browsers, and Electron apps properly correlate
    /// sequential moves, clicks, double-clicks (`clickState = 2`), and drags.
    private nonisolated(unsafe) static let sharedEventSource: CGEventSource? = CGEventSource(stateID: .hidSystemState)
    /// Dedicated serial queue for realistic ~18 ms mouse-down -> mouse-up dwell without blocking the UI thread.
    private static let clickQueue = DispatchQueue(label: "com.aircontrol.click-events", qos: .userInteractive)

    public static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public static func canPostEvents() -> Bool {
        CGPreflightPostEventAccess()
    }

    public static func isAccessibilityOrEventPostTrusted() -> Bool {
        AXIsProcessTrusted() || CGPreflightPostEventAccess()
    }

    @discardableResult
    public static func requestAccessibilityPermissionPrompt() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let axTrusted = AXIsProcessTrustedWithOptions(options)
        let eventTrusted = CGRequestPostEventAccess()
        return axTrusted || eventTrusted
    }

    public static func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    public static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    public static func openCameraSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: Event posting (off the main thread)
    //
    // Every synthetic mouse event goes through `clickQueue` (one serial queue keeps moves, drags,
    // presses and clicks in order). Moves and drags are coalesced newest-wins: if the queue is
    // busy (e.g. a click's 18 ms press), only the latest pointer position is posted afterwards.

    private struct PendingMove: Sendable {
        var point: CGPoint
        var dragging: Bool
    }

    private struct MoveSlot: Sendable {
        var pending: PendingMove?
        var drainScheduled = false
        /// Bumped by every discrete event. A drain queued *before* a discrete event must not post a
        /// move issued *after* it (that would reorder e.g. a drag ahead of its mouse-down).
        var epoch: UInt64 = 0
        /// Uptime of the most recent synthetic post (see `recentlyPostedSyntheticEvent`).
        var lastPostUptime: TimeInterval = 0
        /// Discrete events queued or executing (a click blocks the queue for ~22 ms).
        var inFlight = 0
    }

    private static let moveSlot = OSAllocatedUnfairLock(initialState: MoveSlot())

    /// Every event AirControl posts carries a marker, so `PhysicalInputMonitor` can tell the
    /// user's real mouse/trackpad apart from our own synthetic pointer.
    private static func postMarked(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: PhysicalInputMonitor.syntheticEventMarker)
        if event.type != .keyDown && event.type != .keyUp && event.type != .flagsChanged {
            let point = event.location
            let now = ProcessInfo.processInfo.systemUptime
            lastSyntheticPointer.withLock { $0 = (point, now) }
        }
        event.post(tap: .cghidEventTap)
    }

    private static let lastSyntheticPointer = OSAllocatedUnfairLock(initialState: (point: CGPoint.zero, uptime: TimeInterval(-1)))

    /// Belt and braces for `PhysicalInputMonitor`: true if `point` is where AirControl itself just
    /// put the pointer (so the event is ours even if its marker were lost).
    public static func isRecentSyntheticPointerLocation(_ point: CGPoint, within window: TimeInterval = 0.15) -> Bool {
        let last = lastSyntheticPointer.withLock { $0 }
        guard last.uptime >= 0, ProcessInfo.processInfo.systemUptime - last.uptime < window else { return false }
        return abs(point.x - last.point.x) < 1.5 && abs(point.y - last.point.y) < 1.5
    }

    public static func moveCursor(to point: CGPoint) {
        enqueueMove(PendingMove(point: point, dragging: false))
    }

    public static func leftMouseDragged(to point: CGPoint) {
        enqueueMove(PendingMove(point: point, dragging: true))
    }

    public static func leftMouseDown(at point: CGPoint) {
        enqueueDiscrete {
            postMouseMoved(to: point) // apps hit-test the hover position, like a real press
            postLeftMouseDown(at: point)
        }
    }

    public static func leftMouseUp(at point: CGPoint) {
        enqueueDiscrete { postLeftMouseUp(at: point) }
    }

    private static func enqueueMove(_ move: PendingMove) {
        let scheduledEpoch = moveSlot.withLock { slot -> UInt64? in
            slot.pending = move
            slot.lastPostUptime = ProcessInfo.processInfo.systemUptime
            if slot.drainScheduled { return nil }
            slot.drainScheduled = true
            return slot.epoch
        }
        guard let scheduledEpoch else { return }
        clickQueue.async {
            let latest = moveSlot.withLock { slot -> PendingMove? in
                // A discrete event was queued after this drain: it already took the pending move
                // and re-armed scheduling, so anything in the slot now belongs to a later drain.
                guard slot.epoch == scheduledEpoch else { return nil }
                let move = slot.pending
                slot.pending = nil
                slot.drainScheduled = false
                return move
            }
            if let latest {
                post(latest)
                moveSlot.withLock { $0.lastPostUptime = ProcessInfo.processInfo.systemUptime }
            }
        }
    }

    /// Queues a press/release/click/scroll behind any move the caller already issued, preserving order.
    private static func enqueueDiscrete(_ body: @escaping @Sendable () -> Void) {
        let pending = moveSlot.withLock { slot -> PendingMove? in
            let move = slot.pending
            slot.pending = nil
            slot.drainScheduled = false // the next move schedules a fresh drain *after* this event
            slot.epoch &+= 1
            slot.lastPostUptime = ProcessInfo.processInfo.systemUptime
            slot.inFlight += 1
            return move
        }
        clickQueue.async {
            if let pending { post(pending) }
            body()
            moveSlot.withLock {
                $0.lastPostUptime = ProcessInfo.processInfo.systemUptime
                $0.inFlight -= 1
            }
        }
    }

    /// True while synthetic events may still be in flight (queued, or posted within `window`), i.e.
    /// when `NSEvent.mouseLocation` may not reflect the pointer position the app last asked for.
    public static func recentlyPostedSyntheticEvent(within window: TimeInterval = 0.03) -> Bool {
        moveSlot.withLock { slot in
            slot.pending != nil || slot.inFlight > 0
                || ProcessInfo.processInfo.systemUptime - slot.lastPostUptime < window
        }
    }

    private static func post(_ move: PendingMove) {
        if move.dragging {
            postLeftMouseDragged(to: move.point)
        } else {
            postMouseMoved(to: move.point)
        }
    }

    private static func postMouseMoved(to point: CGPoint) {
        guard let event = CGEvent(
            mouseEventSource: sharedEventSource,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            return
        }
        postMarked(event)
    }

    public static func leftClick(at point: CGPoint, clickCount: Int64 = 1) {
        enqueueDiscrete {
            if let move = CGEvent(
                mouseEventSource: sharedEventSource,
                mouseType: .mouseMoved,
                mouseCursorPosition: point,
                mouseButton: .left
            ) {
                postMarked(move)
            }
            usleep(4_000)
            guard
                let down = CGEvent(
                    mouseEventSource: sharedEventSource,
                    mouseType: .leftMouseDown,
                    mouseCursorPosition: point,
                    mouseButton: .left
                ),
                let up = CGEvent(
                    mouseEventSource: sharedEventSource,
                    mouseType: .leftMouseUp,
                    mouseCursorPosition: point,
                    mouseButton: .left
                )
            else {
                return
            }
            down.setIntegerValueField(.mouseEventClickState, value: clickCount)
            up.setIntegerValueField(.mouseEventClickState, value: clickCount)
            postMarked(down)
            usleep(18_000)
            postMarked(up)
        }
    }

    private static func postLeftMouseDown(at point: CGPoint) {
        guard let down = CGEvent(
            mouseEventSource: sharedEventSource,
            mouseType: .leftMouseDown,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            return
        }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        postMarked(down)
    }

    private static func postLeftMouseDragged(to point: CGPoint) {
        guard let drag = CGEvent(
            mouseEventSource: sharedEventSource,
            mouseType: .leftMouseDragged,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            return
        }
        postMarked(drag)
    }

    private static func postLeftMouseUp(at point: CGPoint) {
        guard let up = CGEvent(
            mouseEventSource: sharedEventSource,
            mouseType: .leftMouseUp,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            return
        }
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        postMarked(up)
    }

    public static func rightClick(at point: CGPoint) {
        enqueueDiscrete {
            if let move = CGEvent(
                mouseEventSource: sharedEventSource,
                mouseType: .mouseMoved,
                mouseCursorPosition: point,
                mouseButton: .right
            ) {
                postMarked(move)
            }
            usleep(4_000)
            guard
                let down = CGEvent(
                    mouseEventSource: sharedEventSource,
                    mouseType: .rightMouseDown,
                    mouseCursorPosition: point,
                    mouseButton: .right
                ),
                let up = CGEvent(
                    mouseEventSource: sharedEventSource,
                    mouseType: .rightMouseUp,
                    mouseCursorPosition: point,
                    mouseButton: .right
                )
            else {
                return
            }
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            postMarked(down)
            usleep(18_000)
            postMarked(up)
        }
    }

    /// Reads macOS's global "Natural scrolling" setting (defaults to `true` on macOS).
    public static var isNaturalScrollingEnabled: Bool {
        if let value = UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool {
            return value
        }
        return true
    }

    /// Posts a smooth, continuous pixel-level scroll wheel event (matches Mac trackpad physics).
    public static func scroll(deltaX: Double, deltaY: Double) {
        let intY = Int32(deltaY.rounded())
        let intX = Int32(deltaX.rounded())
        guard intY != 0 || intX != 0 || abs(deltaY) >= 0.25 || abs(deltaX) >= 0.25 else {
            return
        }
        // Posted on the event queue too: never block the main thread on WindowServer / event taps.
        enqueueDiscrete { postScroll(intX: intX, intY: intY, deltaX: deltaX, deltaY: deltaY) }
    }

    private static func postScroll(intX: Int32, intY: Int32, deltaX: Double, deltaY: Double) {
        guard let event = CGEvent(
            scrollWheelEvent2Source: sharedEventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: intY,
            wheel2: intX,
            wheel3: 0
        ) else {
            return
        }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(intY))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(intX))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: deltaY)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: deltaX)
        postMarked(event)
    }

    public static func dispatch(_ event: GestureEvent, playSound: Bool = false) {
        switch event {
        case .leftClick(let point):
            leftClick(at: point, clickCount: 1)
            if playSound { playClickSound(name: "Tink", volume: 0.20) }
        case .leftDoubleClick(let point):
            leftClick(at: point, clickCount: 2)
            if playSound { playClickSound(name: "Tink", volume: 0.26) }
        case .leftDragBegan(let point):
            leftMouseDown(at: point)
            if playSound { playClickSound(name: "Pop", volume: 0.14) }
        case .leftDragMoved(let point):
            leftMouseDragged(to: point)
        case .leftDragEnded(let point):
            leftMouseUp(at: point)
        case .rightClick(let point):
            rightClick(at: point)
            if playSound { playClickSound(name: "Pop", volume: 0.20) }
        case .scroll(let deltaX, let deltaY):
            scroll(deltaX: deltaX, deltaY: deltaY)
        case .dictationTrigger:
            if playSound { playClickSound(name: "Glass", volume: 0.22) }
            Task {
                await simulateFnDoubleTap()
            }
        case .radialMenuOpened, .radialMenuMoved, .radialMenuCommitted, .radialMenuCancelled:
            // Handled by `RadialShortcutWheelController` in the app layer.
            break
        case .lockStateChanged(let locked):
            if playSound {
                playClickSound(name: locked ? "Morse" : "Glass", volume: 0.20)
            }
        }
    }

    /// Sounds play on their own queue: starting audio (especially the first sound after a quiet
    /// period, which wakes the audio hardware) can block for tens of milliseconds.
    private static let soundQueue = DispatchQueue(label: "com.aircontrol.sounds", qos: .userInitiated)
    /// Only touched on `soundQueue`.
    nonisolated(unsafe) private static var soundPlayers: [String: AVAudioPlayer] = [:]

    private static func playClickSound(name: String, volume: Float) {
        soundQueue.async {
            let player: AVAudioPlayer
            if let cached = soundPlayers[name] {
                player = cached
            } else {
                let url = URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff")
                guard let created = try? AVAudioPlayer(contentsOf: url) else { return }
                created.prepareToPlay()
                soundPlayers[name] = created
                player = created
            }
            if player.isPlaying { player.stop() }
            player.volume = volume
            player.currentTime = 0
            player.play()
        }
    }

    /// Returns the current cursor location in top-left CoreGraphics screen coordinates.
    public static func currentMouseLocationCG() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    private static let lastSyntheticKey = OSAllocatedUnfairLock(initialState: TimeInterval(0))

    /// True if AirControl itself posted a key event recently (so it isn't mistaken for the user typing).
    public static func postedSyntheticKey(within window: TimeInterval = 0.3) -> Bool {
        ProcessInfo.processInfo.systemUptime - lastSyntheticKey.withLock { $0 } < window
    }

    private static func markSyntheticKey() {
        let now = ProcessInfo.processInfo.systemUptime
        lastSyntheticKey.withLock { $0 = now }
    }

    /// Posts a clean hardware-style keyboard shortcut (e.g. `⌃←`, `⌃↓`, `⌘⇥`, `⌘[`) to the frontmost app.
    public static func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
        markSyntheticKey()
        guard
            let source = CGEventSource(stateID: .hidSystemState),
            let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
            let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            return
        }
        keyDown.flags = flags
        keyUp.flags = flags
        postMarked(keyDown)
        postMarked(keyUp)
    }

    /// Opens macOS Mission Control (the native 3-finger-up all-windows overview).
    public static func openMissionControl() {
        let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    /// Spike 4: simulates holding the macOS Fn / Globe key (virtualKey 63) for `durationMs`.
    public static func simulateFnHold(durationMs: Int = 700) async {
        postFnState(pressed: true)
        try? await Task.sleep(for: .milliseconds(durationMs))
        postFnState(pressed: false)
    }

    /// Spike 4: simulates tapping Fn / Globe twice to test macOS Dictation activation.
    public static func simulateFnDoubleTap() async {
        postFnState(pressed: true)
        try? await Task.sleep(for: .milliseconds(45))
        postFnState(pressed: false)
        try? await Task.sleep(for: .milliseconds(120))
        postFnState(pressed: true)
        try? await Task.sleep(for: .milliseconds(45))
        postFnState(pressed: false)
    }

    /// Spike 4 baseline: simulates Option+Space (`keyCode 49` + `.maskAlternate`) to verify non-Fn shortcuts.
    public static func simulateOptionSpace() async {
        markSyntheticKey()
        guard
            let source = CGEventSource(stateID: .hidSystemState),
            let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 49, keyDown: true),
            let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 49, keyDown: false)
        else {
            return
        }
        keyDown.flags = .maskAlternate
        keyUp.flags = .maskAlternate
        postMarked(keyDown)
        try? await Task.sleep(for: .milliseconds(45))
        postMarked(keyUp)
    }

    private static func postFnState(pressed: Bool) {
        markSyntheticKey() // a hand-triggered dictation must not count as the user typing
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        if let flagsEvent = CGEvent(keyboardEventSource: source, virtualKey: 63, keyDown: pressed) {
            flagsEvent.type = .flagsChanged
            flagsEvent.flags = pressed ? .maskSecondaryFn : []
            postMarked(flagsEvent)
        }
        if let keyEvent = CGEvent(keyboardEventSource: source, virtualKey: 63, keyDown: pressed) {
            keyEvent.flags = pressed ? .maskSecondaryFn : []
            postMarked(keyEvent)
        }
    }

    /// Discovers installed/running dictation utilities on this Mac.
    public static func detectDictationApps() -> [DictationAppInfo] {
        let runningApps = NSWorkspace.shared.runningApplications
        let runningBundleIDs = Set(runningApps.compactMap { $0.bundleIdentifier?.lowercased() })
        let runningNames = Set(runningApps.compactMap { $0.localizedName?.lowercased() })

        struct Spec {
            let id: String
            let name: String
            let bundleID: String
            let appNames: [String]
            let defaultHint: String
            let alwaysInstalled: Bool
        }

        let specs: [Spec] = [
            Spec(
                id: "wispr-flow",
                name: "Wispr Flow",
                bundleID: "com.electron.wispr-flow",
                appNames: ["Wispr Flow.app"],
                defaultHint: "Hold fn to speak with Wispr Flow · or type",
                alwaysInstalled: false
            ),
            Spec(
                id: "superwhisper",
                name: "superwhisper",
                bundleID: "com.superduper.superwhisper",
                appNames: ["superwhisper.app", "Superwhisper.app"],
                defaultHint: "Press your superwhisper hotkey to speak · or type",
                alwaysInstalled: false
            ),
            Spec(
                id: "fluidvoice",
                name: "FluidVoice",
                bundleID: "com.FluidApp.app",
                appNames: ["FluidVoice.app"],
                defaultHint: "Press your FluidVoice hotkey to speak · or type",
                alwaysInstalled: false
            ),
            Spec(
                id: "macos-dictation",
                name: "macOS Dictation",
                bundleID: "com.apple.speech.recognitionserver",
                appNames: [],
                defaultHint: "Press fn twice for macOS Dictation · or type",
                alwaysInstalled: true
            ),
        ]

        let searchDirs = ["/Applications", NSHomeDirectory() + "/Applications"]
        let fm = FileManager.default

        return specs.map { spec in
            let foundOnDisk = spec.alwaysInstalled || spec.appNames.contains { appName in
                searchDirs.contains { dir in
                    fm.fileExists(atPath: (dir as NSString).appendingPathComponent(appName))
                }
            }
            let isRunning = runningBundleIDs.contains(spec.bundleID.lowercased())
                || runningNames.contains(spec.name.lowercased())

            return DictationAppInfo(
                id: spec.id,
                name: spec.name,
                bundleIdentifier: spec.bundleID,
                isInstalled: foundOnDisk || isRunning,
                isRunning: isRunning,
                defaultHint: spec.defaultHint
            )
        }
    }
}
