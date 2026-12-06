@preconcurrency import CoreFoundation
@preconcurrency import CoreGraphics
import Foundation
import os

/// Notices when the user touches a real mouse or trackpad, so hand control can step aside instead
/// of fighting it for the pointer.
///
/// A listen-only event tap runs on its own thread (never the main thread). AirControl's own
/// synthetic events carry `syntheticEventMarker` in `eventSourceUserData` and are ignored; anything
/// else that moves, clicks or scrolls counts as physical input. The app reads the timestamp each frame.
public final class PhysicalInputMonitor: @unchecked Sendable {
    /// Stamped on every event AirControl posts ("ACTL").
    public static let syntheticEventMarker: Int64 = 0x4143_544C

    /// CFMachPort / CFRunLoop are thread-safe CF objects; access is serialized by the lock.
    private struct State: @unchecked Sendable {
        var lastPhysicalUptime: TimeInterval = -1
        var tap: CFMachPort?
        var runLoop: CFRunLoop?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private var thread: Thread?

    public init() {}

    deinit {
        stop()
    }

    /// Seconds since the user last moved, clicked or scrolled a real pointing device (nil if never seen).
    public func secondsSinceLastPhysicalInput(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval? {
        let last = state.withLock { $0.lastPhysicalUptime }
        return last < 0 ? nil : now - last
    }

    /// Starts listening. Returns false if macOS refused the tap (e.g. no Accessibility permission).
    @discardableResult
    public func start() -> Bool {
        if state.withLockUnchecked({ $0.tap != nil }) { return true }

        let types: [CGEventType] = [
            .mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .rightMouseDragged,
            .otherMouseDown, .otherMouseDragged, .scrollWheel,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<PhysicalInputMonitor>.fromOpaque(refcon).takeUnretainedValue()
            monitor.handle(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        state.withLockUnchecked { $0.tap = tap }
        struct TapBox: @unchecked Sendable { let tap: CFMachPort }
        let box = TapBox(tap: tap)
        let t = Thread { [weak self] in
            let tap = box.tap
            guard let self, let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return }
            let runLoop = CFRunLoopGetCurrent()
            // stop() may already have run (rapid stop/start): don't adopt a tap that isn't current.
            let stillCurrent = self.state.withLockUnchecked { s -> Bool in
                guard s.tap === tap else { return false }
                s.runLoop = runLoop
                return true
            }
            guard stillCurrent else { return }
            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        t.name = "AirControl.PhysicalInputMonitor"
        t.qualityOfService = .userInitiated
        thread = t
        t.start()
        return true
    }

    public func stop() {
        let (tap, runLoop) = state.withLockUnchecked { s -> (CFMachPort?, CFRunLoop?) in
            let result = (s.tap, s.runLoop)
            s.tap = nil
            s.runLoop = nil
            return result
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop { CFRunLoopStop(runLoop) }
        thread = nil
    }

    private func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // macOS switches slow taps off; a listen-only tap is cheap, so just turn it back on.
            if let tap = state.withLockUnchecked({ $0.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventMarker { return }
        if event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) { return }
        // Position check only for pointer *moves*: a real click or scroll happens exactly where our
        // pointer already is, and must still count as the user taking over.
        if type == .mouseMoved || type == .leftMouseDragged,
           CursorController.isRecentSyntheticPointerLocation(event.location) { return }
        let now = ProcessInfo.processInfo.systemUptime
        state.withLock { $0.lastPhysicalUptime = now }
    }
}
