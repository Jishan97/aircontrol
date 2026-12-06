import AVFoundation
import Sparkle
import AirCore
import AppKit
import Combine
import Foundation
import os
import SwiftUI

/// High-frequency HUD values (camera FPS, Vision latency, live hand skeleton, gesture readouts).
/// Kept separate from `SpikeRuntime` so per-frame updates only re-render the small views that
/// display them, never the whole Studio window, its segmented pickers, or the menu bar extra.
@MainActor
final class LiveTelemetry: ObservableObject {
    @Published var fps: Double = 0
    @Published var inferenceMs: Double = 0
    @Published var latestHandFrame: HandFrame?
    @Published var pinchRatioText = "—"
    @Published var gestureStateText = "Idle"
    @Published var lastActionText = "—"
    @Published var liveEffectiveDipThreshold: Double = 0.72
    @Published var activeScrollOrigin: CGPoint?
    /// Changes on every gesture transition, so it must not live on `SpikeRuntime`.
    @Published var gestureTraceLog: [String] = []
}

/// One-slot, newest-wins hand-off from the camera queue to the main actor.
/// If the main thread falls behind, older frames are overwritten instead of queueing up,
/// so latency and memory stay bounded no matter how long the app runs.
final class LatestFrameMailbox: Sendable {
    struct Item: Sendable {
        let frame: HandFrame?
        let fps: Double
        let inferenceMs: Double
    }

    private struct State: Sendable {
        var pending: Item?
        var drainScheduled = false
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())

    /// Stores `item` (replacing any unread frame). Returns `true` only when the caller must schedule a drain.
    func post(_ item: Item) -> Bool {
        lock.withLock { state in
            state.pending = item
            if state.drainScheduled { return false }
            state.drainScheduled = true
            return true
        }
    }

    /// Takes the newest frame and re-arms scheduling for the next one.
    func take() -> Item? {
        lock.withLock { state in
            let item = state.pending
            state.pending = nil
            state.drainScheduled = false
            return item
        }
    }
}

/// Writes one line every 10 s of tracking to ~/Library/Logs/AirControl/perf.log so slow-downs
/// that only appear after minutes of use can be diagnosed from real numbers.
@MainActor
final class PerfLog {
    private var windowStart = ProcessInfo.processInfo.systemUptime
    private var frames = 0
    private var hands = 0
    private var visionSum = 0.0
    private var visionMax = 0.0
    private var mainSum = 0.0
    private var mainMax = 0.0
    private var lastTick: TimeInterval?
    private var tickGapMax = 0.0
    private var lastCPU = PerfLog.cpuSeconds()
    private nonisolated let url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/AirControl/perf.log")

    func recordFrame(handSeen: Bool, visionMs: Double, mainMs: Double) {
        guard Diagnostics.isEnabled else { return }
        frames += 1
        if handSeen { hands += 1 }
        visionSum += visionMs
        visionMax = max(visionMax, visionMs)
        mainSum += mainMs
        mainMax = max(mainMax, mainMs)
        flushIfDue()
    }

    /// Called from the 120 Hz cursor timer: a long gap means the main thread was blocked.
    func recordTick() {
        guard Diagnostics.isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastTick { tickGapMax = max(tickGapMax, (now - lastTick) * 1000) }
        lastTick = now
    }

    func resetTicks() { lastTick = nil }

    /// Called on the watchdog thread (works even while main is still hung).
    nonisolated func recordStall(_ stall: MainThreadWatchdog.Stall) {
        guard Diagnostics.isEnabled else { return }
        let stack = stall.frames.prefix(14).joined(separator: " < ")
        let line = String(
            format: "%@ STALL %.0fms section=%@ stack=%@\n",
            Date().ISO8601Format(), stall.durationMs, stall.section, stack
        )
        let url = self.url
        Self.ioQueue.async { Self.write(line, to: url) }
    }

    private func flushIfDue() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - windowStart
        guard elapsed >= 10 else { return }
        let n = Double(max(frames, 1))
        let cpu = Self.cpuSeconds()
        let cpuPct = (cpu - lastCPU) / elapsed * 100
        lastCPU = cpu
        let thermal: String = {
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: return "nominal"
            case .fair: return "fair"
            case .serious: return "SERIOUS"
            case .critical: return "CRITICAL"
            @unknown default: return "?"
            }
        }()
        let line = String(
            format: "%@ frames/s=%.1f hand=%.0f%% vision=%.1f/%.1fms main=%.2f/%.1fms mainStall=%.0fms cpu=%.0f%% rss=%.0fMB thermal=%@\n",
            Self.timestamp(),
            Double(frames) / elapsed, Double(hands) / n * 100,
            visionSum / n, visionMax, mainSum / n, mainMax, tickGapMax,
            cpuPct, Self.residentMB(), thermal
        )
        frames = 0; hands = 0; visionSum = 0; visionMax = 0; mainSum = 0; mainMax = 0; tickGapMax = 0
        windowStart = now
        append(line)
    }

    private static let formatter = ISO8601DateFormatter()
    private static func timestamp() -> String { formatter.string(from: Date()) }
    /// File I/O never runs on the main thread (a slow flush would show up as a stall itself).
    private nonisolated static let ioQueue = DispatchQueue(label: "com.aircontrol.perflog", qos: .utility)

    private func append(_ line: String) {
        guard Diagnostics.isEnabled else { return }
        let url = self.url
        Self.ioQueue.async { Self.write(line, to: url) }
    }

    private nonisolated static func write(_ line: String, to url: URL) {
        guard let data = line.data(using: .utf8) else { return }
        // Created only when diagnostics actually write something; owner-only permissions.
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil, size > 1_000_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    private static func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }
}

/// Drives per-frame cursor work from the display's own refresh (CADisplayLink), phase-locked to
/// scan-out and able to run ProMotion panels at 120 Hz, instead of a free-running Foundation Timer.
@MainActor
final class DisplayTickDriver {
    /// CADisplayLink retains its target; this weak proxy avoids a driver ↔ link retain cycle.
    private final class Proxy: NSObject {
        weak var owner: DisplayTickDriver?
        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.onTick()
        }
    }

    private var link: CADisplayLink?
    private var fallbackTimer: Timer?
    private let onTick: @MainActor () -> Void
    var isRunning: Bool { link != nil || fallbackTimer != nil }

    init(onTick: @escaping @MainActor () -> Void) {
        self.onTick = onTick
    }

    func start() {
        stop()
        // The primary display (menu-bar screen) is the one the cursor mapping drives.
        if let screen = NSScreen.screens.first ?? NSScreen.main {
            let proxy = Proxy()
            proxy.owner = self
            let link = screen.displayLink(target: proxy, selector: #selector(Proxy.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.onTick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fallbackTimer = timer
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
    }

    /// Stops callbacks without tearing down (no hand to move the cursor for: let ProMotion idle).
    func setPaused(_ paused: Bool) {
        link?.isPaused = paused
    }
}

/// Sparkle auto-updates. Active only in builds that carry an update feed and signing key in
/// Info.plist (`SUFeedURL`, `SUPublicEDKey`), so local/dev builds never phone home.
@MainActor
final class AppUpdater {
    private let controller: SPUStandardUpdaterController?

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let feed = (info["SUFeedURL"] as? String) ?? ""
        let key = (info["SUPublicEDKey"] as? String) ?? ""
        controller = (!feed.isEmpty && !key.isEmpty)
            ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
            : nil
    }

    var isAvailable: Bool { controller != nil }

    /// The user's choice (Sparkle asks once; this toggle changes it later).
    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}

/// Developer diagnostics (Lab tab, perf log + stall watchdog, session recording, gesture trace).
/// Always on in debug builds; in release builds only if enabled with
/// `defaults write lol.tinychaos.aircontrol AirControl.diagnostics -bool YES`.
enum Diagnostics {
    static let isEnabled: Bool = {
        #if DEBUG
        return true
        #else
        return UserDefaults.standard.bool(forKey: "AirControl.diagnostics")
        #endif
    }()
}

/// Re-renders only its content when `LiveTelemetry` changes.
struct TelemetryReader<Content: View>: View {
    @ObservedObject var telemetry: LiveTelemetry
    @ViewBuilder let content: (LiveTelemetry) -> Content

    var body: some View {
        content(telemetry)
    }
}

@MainActor
final class SpikeRuntime: ObservableObject {
    @Published var cameraStatus: CameraAuthorizationStatus = .notDetermined
    @Published var accessibilityTrusted = false
    @Published var availableCameras: [CameraDeviceInfo] = []
    @Published var selectedCameraID = "" {
        didSet {
            if !selectedCameraID.isEmpty { UserDefaults.standard.set(selectedCameraID, forKey: "AirControl.cameraID") }
        }
    }

    @Published var isTracking = false
    @Published var driveCursor = false {
        didSet {
            if driveCursor {
                seedCursorState()
                startInterpolationLoop()
            } else {
                releaseActiveGestures()
                stopInterpolationLoop()
            }
            syncShortcutOverlayVisibility()
        }
    }
    @Published var showShortcutOverlay = true {
        didSet {
            syncShortcutOverlayVisibility()
        }
    }

    @Published var movementMode: PointerMovementMode = .mouseHand {
        didSet {
            releaseActiveGestures() // first: dispatches e.g. a drag release before state is reset
            seedCursorState()
        }
    }
    @Published var clickMode: ClickMode = .pinch {
        didSet {
            gestureEngine.config.clickMode = clickMode
            releaseActiveGestures()
        }
    }
    @Published var showCursorRing = true
    @Published var cursorStyle: CursorStyle = .halo {
        didSet {
            cursorOverlay.style = cursorStyle
            UserDefaults.standard.set(cursorStyle.rawValue, forKey: "AirControl.cursorStyle")
        }
    }
    @Published var cursorTrail: CursorTrail = .ribbon {
        didSet {
            cursorOverlay.trail = cursorTrail
            UserDefaults.standard.set(cursorTrail.rawValue, forKey: "AirControl.cursorTrail")
        }
    }
    /// Pause hand gestures while the user types (like trackpad palm rejection).
    @Published var pauseGesturesWhileTyping = true {
        didSet { UserDefaults.standard.set(pauseGesturesWhileTyping, forKey: "AirControl.pauseWhileTyping") }
    }
    /// Camera image too dark for reliable fingertips (set by the capture service; changes rarely).
    @Published var isLowLight = false
    private var lastKeyPressUptime: TimeInterval = -1
    private var isTypingGuardEngaged = false
    /// How long after the last key press gestures stay paused.
    private static let typingGuardWindow: TimeInterval = 1.0
    /// How long hand control steps aside after the user touches a real mouse or trackpad.
    private static let physicalPointerYieldWindow: TimeInterval = 1.0
    private let physicalInput = PhysicalInputMonitor()
    let updater = AppUpdater()
    /// Battery saver state: no hand for a while, or control locked.
    private var isIdleSaving = false
    private var isTickPaused = false
    private var lastTrustCheckUptime: TimeInterval = 0
    private var lastHandSeenUptime: TimeInterval = 0
    private static let idleAfterNoHand: TimeInterval = 3.0
    /// Camera was switched off because the screen slept or the user session was locked.
    /// Why the camera is suspended (screen asleep, system asleep, screen locked, user switched
    /// away). It resumes only when every reason has cleared: waking the display while the Mac is
    /// still locked must not turn the camera back on.
    private var captureSuspensionReasons: Set<String> = []
    /// Bumped whenever a capture session starts or is torn down; callbacks from older sessions are ignored.
    private var captureGeneration: UInt64 = 0
    private var captureSuspendedForSleep: Bool { !captureSuspensionReasons.isEmpty }
    private var screenLockObservers: [NSObjectProtocol] = []
    private var screenSleepObserver: NSObjectProtocol?
    private var sessionResignObserver: NSObjectProtocol?
    private var sessionActiveObserver: NSObjectProtocol?
    @Published var cursorAccent: CursorAccent = .vermilion {
        didSet {
            cursorOverlay.accent = cursorAccent
            UserDefaults.standard.set(cursorAccent.rawValue, forKey: "AirControl.cursorAccent")
        }
    }
    @Published var showTargetHighlight = true {
        didSet {
            if !showTargetHighlight {
                targetHighlightOverlay.hide()
                activeTargetHighlight = nil
            }
        }
    }
    @Published var aimAssistStrength: AimAssistStrength = .off {
        didSet {
            mouseHandEngine.config.aimAssistStrength = aimAssistStrength
            UserDefaults.standard.set(aimAssistStrength.rawValue, forKey: "AirControl.aimAssistStrength.v2")
            if !aimAssistStrength.isEnabled {
                isAimLocked = false
                activeTargetHighlight = nil
                targetHighlightOverlay.hide()
            }
        }
    }
    @Published var reachProfile: CursorReachProfile = .compact {
        didSet {
            mouseHandEngine.config.reachProfile = reachProfile
            UserDefaults.standard.set(reachProfile.rawValue, forKey: "AirControl.reachProfile")
        }
    }
    @Published var mouseHandControlStyle: MouseHandControlStyle = .wholeHand {
        didSet {
            mouseHandEngine.config.controlStyle = mouseHandControlStyle
            if mouseHandControlStyle == .indexFinger && movementMode != .mouseHand {
                movementMode = .mouseHand
            }
        }
    }
    @Published var isHandLocked = false
    @Published var enableTripleDipDictation = true {
        didSet {
            mouseHandEngine.config.enableTripleDipDictation = enableTripleDipDictation
        }
    }
    @Published var enableRadialPinch = true {
        didSet {
            mouseHandEngine.config.enableRadialPinch = enableRadialPinch
            UserDefaults.standard.set(enableRadialPinch, forKey: "AirControl.enableRadialPinch")
        }
    }
    @Published var enableClickSound = true
    @Published var enableDoubleClick = false {
        didSet {
            gestureEngine.config.enableDoubleClick = enableDoubleClick
        }
    }
    @Published var enableFistClutch = true {
        didSet {
            gestureEngine.config.enableFistClutch = enableFistClutch
        }
    }
    @Published var trackpadSensitivity: Double = 2.45 {
        didSet {
            relativeTracker.sensitivity = trackpadSensitivity
            penPinchEngine.config.sensitivity = trackpadSensitivity
            indexPointEngine.config.sensitivity = trackpadSensitivity
            mouseHandEngine.config.sensitivity = trackpadSensitivity
        }
    }
    @Published var indexDipThreshold: Double = 0.72 {
        didSet {
            mouseHandEngine.config.indexDipThreshold = indexDipThreshold
            mouseHandEngine.config.indexReleaseThreshold = min(indexDipThreshold + 0.08, 0.88)
        }
    }
    @Published var pinchCloseThreshold: Double = 0.23 {
        didSet {
            gestureEngine.config.leftCloseThreshold = pinchCloseThreshold
            gestureEngine.config.leftOpenThreshold = min(pinchCloseThreshold + 0.12, 0.65)
            gestureEngine.config.rightCloseThreshold = pinchCloseThreshold
            gestureEngine.config.rightOpenThreshold = min(pinchCloseThreshold + 0.12, 0.65)
            penPinchEngine.config.closeThreshold = pinchCloseThreshold
            penPinchEngine.config.openThreshold = min(pinchCloseThreshold + 0.12, 0.65)
            indexPointEngine.config.closeThreshold = pinchCloseThreshold
            indexPointEngine.config.openThreshold = min(pinchCloseThreshold + 0.12, 0.65)
            mouseHandEngine.config.indexPinchCloseThreshold = pinchCloseThreshold
            mouseHandEngine.config.indexPinchOpenThreshold = min(pinchCloseThreshold + 0.08, 0.50)
        }
    }
    @Published var dwellDuration: Double = 0.65 {
        didSet {
            gestureEngine.config.dwellDuration = dwellDuration
        }
    }

    @Published var calibrationPhase: CalibrationPhase = .idle
    @Published var savedCalibration: CalibrationProfile?
    @Published var comfortPadBounds: ActiveZone = ActiveZone(minX: 0.30, maxX: 0.70, minY: 0.30, maxY: 0.70)

    /// Per-frame state lives outside `@Published` so camera frames never invalidate the whole UI.
    var handDetected = false
    /// High-frequency HUD values observed only by small leaf views (see `TelemetryReader`).
    let telemetry = LiveTelemetry()
    var fps: Double {
        get { telemetry.fps }
        set { if telemetry.fps != newValue { telemetry.fps = newValue } }
    }
    var inferenceMs: Double {
        get { telemetry.inferenceMs }
        set { if telemetry.inferenceMs != newValue { telemetry.inferenceMs = newValue } }
    }
    var latestHandFrame: HandFrame? {
        get { telemetry.latestHandFrame }
        set { telemetry.latestHandFrame = newValue }
    }
    var pinchRatioText: String {
        get { telemetry.pinchRatioText }
        // Only shown in the Studio window: skip 30 Hz UI invalidation while it's hidden.
        set { if isStudioWindowVisible, telemetry.pinchRatioText != newValue { telemetry.pinchRatioText = newValue } }
    }
    var gestureStateText: String {
        get { telemetry.gestureStateText }
        set { if telemetry.gestureStateText != newValue { telemetry.gestureStateText = newValue } }
    }
    var lastActionText: String {
        get { telemetry.lastActionText }
        set { if telemetry.lastActionText != newValue { telemetry.lastActionText = newValue } }
    }
    var liveEffectiveDipThreshold: Double {
        get { telemetry.liveEffectiveDipThreshold }
        set { if telemetry.liveEffectiveDipThreshold != newValue { telemetry.liveEffectiveDipThreshold = newValue } }
    }
    var activeScrollOrigin: CGPoint? {
        get { telemetry.activeScrollOrigin }
        set { if telemetry.activeScrollOrigin != newValue { telemetry.activeScrollOrigin = newValue } }
    }
    /// Newest-frame-wins mailbox between the camera queue and the main actor (bounded backlog of 1).
    private nonisolated let frameMailbox = LatestFrameMailbox()
    private let perfLog = PerfLog()
    private lazy var watchdog: MainThreadWatchdog = {
        let log = perfLog
        return MainThreadWatchdog { stall in
            log.recordStall(stall)
        }
    }()
    /// Keeps macOS from App-Napping / coalescing our timers while hand tracking drives the cursor.
    private var trackingActivity: NSObjectProtocol?
    private var lastPostedCursorPoint: CGPoint?
    private var lastInterpolationTickTime: CFAbsoluteTime = 0
    private var cachedPrimaryScreenHeight: CGFloat?
    private var primaryScreenHeight: CGFloat {
        if let cachedPrimaryScreenHeight { return cachedPrimaryScreenHeight }
        let height = NSScreen.screens.first?.frame.height ?? CursorMapper.mainDisplayBounds().height
        cachedPrimaryScreenHeight = height
        return height
    }
    /// Cursor easing time constant: spreads each ~33 ms camera step over a few display ticks
    /// (~92% of the way within one camera frame) without adding noticeable lag.
    private static let cursorEaseTau: Double = 0.013
    private let sessionRecorder = SessionRecorder()
    /// Records every hand frame plus the engine's decision to a replayable JSONL file.
    @Published var isRecordingSession = false {
        didSet {
            guard isRecordingSession != oldValue else { return }
            if isRecordingSession {
                let header = "AirControl session · mode=\(movementMode) style=\(mouseHandControlStyle) reach=\(reachProfile) "
                    + "sensitivity=\(trackpadSensitivity) dip=\(indexDipThreshold) pinchClose=\(pinchCloseThreshold) "
                    + "radialPinch=\(enableRadialPinch) fistClutch=\(enableFistClutch) doubleClick=\(enableDoubleClick)"
                let url = sessionRecorder.start(header: header)
                lastActionText = "Recording → \(url.lastPathComponent)"
            } else {
                sessionRecorder.stop()
                lastActionText = "Recording saved"
            }
        }
    }
    private var lastHUDUpdateTime: TimeInterval = 0
    /// True while the Studio window is on screen and not fully covered (skeleton preview is worth rendering).
    private var isStudioWindowVisible = true
    private var studioOcclusionObserver: NSObjectProtocol?
    private var studioCloseObserver: NSObjectProtocol?
    private var screenParametersObserver: NSObjectProtocol?
    private var screenWakeObserver: NSObjectProtocol?
    private var cameraHotplugObservers: [NSObjectProtocol] = []
    private var appActivationObserver: NSObjectProtocol?
    /// Cached frontmost app PID (updated on activation) so the 120 Hz loop never queries NSWorkspace.
    private var frontmostPID: pid_t = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
    var gestureTraceLog: [String] {
        get { telemetry.gestureTraceLog }
        set { telemetry.gestureTraceLog = newValue }
    }

    @Published var practiceClicks = 0
    @Published var practiceDoubleClicks = 0
    @Published var practiceRightClicks = 0

    @Published var dictationApps: [DictationAppInfo] = []
    @Published var fnLog: [String] = []
    @Published var fnCountdownText: String?

    @Published var aiAvailability: OnDeviceAIAvailability = .unavailable("Checking...")
    @Published var benchmarkResults: [BenchmarkResult] = []
    @Published var isRunningBenchmark = false

    let commandBar = CommandBarController()
    let radialWheel = RadialShortcutWheelController()

    private let captureService = CameraCaptureService()
    private let cursorOverlay = CursorFeedbackOverlayController()
    private let targetHighlightOverlay = TargetHighlightOverlayController()
    private var filter = OneEuroFilter2D()
    private var absoluteMapper = CursorMapper()
    private var relativeTracker = RelativeCursorTracker(sensitivity: 2.25)
    private var gestureEngine = PinchGestureEngine(
        config: GestureConfig(doubleClickInterval: NSEvent.doubleClickInterval)
    )
    private var penPinchEngine = PenPinchEngine(
        config: PenPinchConfig(doubleTapWindow: max(NSEvent.doubleClickInterval, 0.45))
    )
    private var indexPointEngine = IndexPointEngine(
        config: IndexPointConfig(doubleClickWindow: max(NSEvent.doubleClickInterval, 0.48))
    )
    private var mouseHandEngine = MouseHandEngine(
        config: MouseHandConfig(
            doubleClickWindow: max(NSEvent.doubleClickInterval, 0.48),
            naturalScrolling: false
        )
    )
    private var calibrationSession = CalibrationSession()
    private var resumeDriveAfterCalibration = false

    // 120 Hz display-rate interpolation state so 30 fps camera frames glide smoothly on ProMotion screens.
    private var targetCursorPoint: CGPoint?
    private var displayedCursorPoint: CGPoint?
    private var currentVisualState: CursorVisualState = .idle
    private var currentProgress: Double = 0
    private var isDragging = false
    private var isAimLocked = false
    private var targetScrollVelocity = CGVector.zero
    private var smoothedScrollVelocity = CGVector.zero
    private var scrollRemainderX: Double = 0
    private var scrollRemainderY: Double = 0
    private var lastScrollTickTime: CFAbsoluteTime = 0
    private var activeTargetHighlight: TargetElementHighlight?
    private lazy var tickDriver = DisplayTickDriver { [weak self] in
        guard let self else { return }
        self.perfLog.recordTick()
        self.stepCursorInterpolation()
    }
    /// Where the hand-opened radial wheel appeared (the pointer returns there when it closes).
    private var radialOpenPoint: CGPoint?
    /// Set only while a hand-opened wheel commits: the pointer's intended spot for "near cursor" UI.
    private var commandBarOriginOverride: CGPoint?
    private var lastHighlightProbeTime: CFAbsoluteTime = 0
    private var lastCursorSpeedPoint: CGPoint?
    private var lastCursorSpeedTime: CFAbsoluteTime = 0
    private var smoothedCursorSpeedPxPerSec: Double = 0
    private var isAXProbeInFlight = false
    private var cachedWindowTargets: [TargetElementHighlight] = []
    private var lastWindowCacheRefreshTime: CFAbsoluteTime = 0
    private var lastCachedFrontPID: pid_t = 0
    private var isWindowCacheInFlight = false
    private let axProbeQueue = DispatchQueue(label: "com.aircontrol.ax-probe", qos: .userInteractive)

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var activeObserver: NSObjectProtocol?
    private var permissionPollTask: Task<Void, Never>?

    init() {
        studioOcclusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshStudioWindowVisibility()
            }
        }
        // Closing a window doesn't reliably post an occlusion change afterwards.
        studioCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated {
                self?.refreshStudioWindowVisibility(excluding: closing)
            }
        }
        // A display sleep pauses the display link; don't log the gap as a main-thread stall.
        // Cameras plugged in or removed: keep the camera list (and the selection) current.
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            cameraHotplugObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshStatus() }
            })
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        screenWakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.perfLog.resetTicks()
                self?.resumeCaptureAfterSleep("screen")
            }
        }
        screenSleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.suspendCaptureForSleep("screen") }
        }
        sessionResignObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.suspendCaptureForSleep("session") }
        }
        sessionActiveObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeCaptureAfterSleep("session") }
        }
        for (name, sleeping) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            screenLockObservers.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if sleeping { self?.suspendCaptureForSleep("system") } else { self?.resumeCaptureAfterSleep("system") }
                }
            })
        }
        // Locking the screen (⌃⌘Q, Apple menu) doesn't post a workspace notification; macOS
        // announces it on the distributed center. The camera stays off until unlocked.
        let distributed = DistributedNotificationCenter.default()
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            screenLockObservers.append(distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if locked { self?.suspendCaptureForSleep("locked") } else { self?.resumeCaptureAfterSleep("locked") }
                }
            })
        }
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.cachedPrimaryScreenHeight = nil
                CursorMapper.invalidateDisplayCache()
                // Re-bind the display link to the (possibly new) primary screen.
                if self.tickDriver.isRunning {
                    self.perfLog.resetTicks()
                    self.isTickPaused = false
                    self.tickDriver.start()
                }
            }
        }
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier ?? 0
            MainActor.assumeIsolated {
                self?.frontmostPID = pid
                self?.cachedWindowTargets = [] // targets belong to the previous app's window
            }
        }
        if let rawReach = UserDefaults.standard.string(forKey: "AirControl.reachProfile"),
           let savedReach = CursorReachProfile(rawValue: rawReach) {
            reachProfile = savedReach
            mouseHandEngine.config.reachProfile = savedReach
        }
        if let rawAssist = UserDefaults.standard.string(forKey: "AirControl.aimAssistStrength.v2"),
           let savedAssist = AimAssistStrength(rawValue: rawAssist) {
            aimAssistStrength = savedAssist
            mouseHandEngine.config.aimAssistStrength = savedAssist
        } else {
            mouseHandEngine.config.aimAssistStrength = .off
        }
        if UserDefaults.standard.object(forKey: "AirControl.enableRadialPinch") != nil {
            let savedPinchWheel = UserDefaults.standard.bool(forKey: "AirControl.enableRadialPinch")
            enableRadialPinch = savedPinchWheel
            mouseHandEngine.config.enableRadialPinch = savedPinchWheel
        }
        if let raw = UserDefaults.standard.string(forKey: "AirControl.cursorStyle"),
           let saved = CursorStyle(rawValue: raw) {
            cursorStyle = saved
        }
        if let raw = UserDefaults.standard.string(forKey: "AirControl.cursorAccent"),
           let saved = CursorAccent(rawValue: raw) {
            cursorAccent = saved
        }
        if let raw = UserDefaults.standard.string(forKey: "AirControl.cursorTrail"),
           let saved = CursorTrail(rawValue: raw) {
            cursorTrail = saved
        }
        if UserDefaults.standard.object(forKey: "AirControl.pauseWhileTyping") != nil {
            pauseGesturesWhileTyping = UserDefaults.standard.bool(forKey: "AirControl.pauseWhileTyping")
        }
        cursorOverlay.style = cursorStyle
        cursorOverlay.accent = cursorAccent
        cursorOverlay.trail = cursorTrail
        CursorMapper.setAllowsSecondaryDisplays(true)
        refreshStatus()
        if let stored = CalibrationStore.load() {
            applyCalibration(stored, persist: false)
        }
        radialWheel.onTrigger = { [weak self] action in
            guard let self else { return }
            action.perform { [weak self] in
                self?.openCommandBar()
            }
            self.lastActionText = action.title
        }
        radialWheel.onRequestUnlock = { [weak self] in
            self?.setHandLocked(false)
        }
        // Key monitors are installed only while tracking (see setTracking).
        installPermissionMonitoring()
    }

    func setHandLocked(_ locked: Bool) {
        let cleanup = mouseHandEngine.setLocked(locked)
        if driveCursor && accessibilityTrusted {
            for event in cleanup { CursorController.dispatch(event) } // e.g. release a held drag
        }
        isHandLocked = locked
        radialWheel.isLocked = locked
        if locked {
            isDragging = false
            radialOpenPoint = nil
            cursorOverlay.hide()
            resetScrollMotion()
            radialWheel.closeWheel()
            targetHighlightOverlay.hide()
            activeTargetHighlight = nil
            lastActionText = "Locked"
        } else {
            let live = CursorController.currentMouseLocationCG()
            displayedCursorPoint = live
            targetCursorPoint = live
            mouseHandEngine.seedCursor(live)
            lastActionText = "Unlocked"
        }
    }

    func syncShortcutOverlayVisibility() {
        radialWheel.setOrbVisible(showShortcutOverlay && (isTracking || driveCursor))
    }

    func togglePower() {
        if isTracking && driveCursor {
            setTracking(false)
        } else if !isTracking {
            setTracking(true)
            if isTracking && accessibilityTrusted {
                driveCursor = true
            }
        } else if accessibilityTrusted {
            driveCursor = true
        }
    }

    func openRadialWheelNearCursor() {
        // The mouse-down that pressed this button already closed the wheel (outside click):
        // treat the button as "close", don't immediately reopen it.
        if radialWheel.wasJustDismissedByOutsideClick { return }
        if radialWheel.isWheelVisible {
            radialWheel.closeWheel()
        } else {
            radialWheel.openWheel(at: CursorController.currentMouseLocationCG(), interactiveClickMode: true)
        }
    }

    func startCalibration() {
        resumeDriveAfterCalibration = driveCursor
        if driveCursor {
            driveCursor = false
        }
        if !isTracking {
            setTracking(true)
        }
        // Calibration needs every frame: leave battery-saver mode.
        isIdleSaving = false
        captureService.setReducedRate(false)
        lastHandSeenUptime = ProcessInfo.processInfo.systemUptime
        calibrationSession.start()
        calibrationPhase = calibrationSession.phase
    }

    func cancelCalibration() {
        calibrationSession.cancel()
        calibrationPhase = .idle
        if resumeDriveAfterCalibration && accessibilityTrusted && isTracking {
            driveCursor = true
        }
        resumeDriveAfterCalibration = false
    }

    func resetCalibration() {
        CalibrationStore.clear()
        savedCalibration = nil
        calibrationSession.cancel()
        calibrationPhase = .idle
        pinchCloseThreshold = 0.25
        indexDipThreshold = 0.72
        trackpadSensitivity = 2.45
        comfortPadBounds = ActiveZone(minX: 0.30, maxX: 0.70, minY: 0.30, maxY: 0.70)
        absoluteMapper.activeZone = .default
    }

    private func applyCalibration(_ profile: CalibrationProfile, persist: Bool) {
        savedCalibration = profile
        comfortPadBounds = profile.comfortPadBounds
        absoluteMapper.activeZone = profile.comfortPadBounds
        pinchCloseThreshold = profile.closeThreshold
        indexPointEngine.config.openThreshold = profile.openThreshold
        penPinchEngine.config.openThreshold = profile.openThreshold
        gestureEngine.config.leftOpenThreshold = profile.openThreshold
        mouseHandEngine.config.indexPinchOpenThreshold = max(profile.openThreshold, pinchCloseThreshold + 0.02)
        trackpadSensitivity = profile.recommendedSensitivity
        if persist {
            CalibrationStore.save(profile)
        }
    }

    func refreshStatus() {
        cameraStatus = CameraCaptureService.authorizationStatus()
        let wasTrusted = accessibilityTrusted
        accessibilityTrusted = CursorController.isAccessibilityTrusted()
        if accessibilityTrusted && !wasTrusted {
            // Global key monitors registered before Accessibility was granted receive nothing:
            // re-register so hotkeys, Esc and the typing pause work without a relaunch.
            if isTracking { reinstallEventMonitors() }
        }
        availableCameras = CameraCaptureService.availableCameras()
        if selectedCameraID.isEmpty, let saved = UserDefaults.standard.string(forKey: "AirControl.cameraID"),
           availableCameras.contains(where: { $0.id == saved }) {
            selectedCameraID = saved
        }
        if !availableCameras.contains(where: { $0.id == selectedCameraID }), let first = availableCameras.first {
            selectedCameraID = first.id
        }
        if FeatureFlags.commandBar {
            dictationApps = CursorController.detectDictationApps()
            aiAvailability = OnDeviceCommandPlanner.availability()
        }

        if !accessibilityTrusted && driveCursor {
            driveCursor = false
        }
        if !accessibilityTrusted || cameraStatus != .authorized {
            ensurePermissionPolling()
        }
    }

    func requestCameraAccess(startTrackingAfterGrant: Bool = false) {
        Task { @MainActor in
            let granted = await CameraCaptureService.requestAccess()
            refreshStatus()
            if granted && startTrackingAfterGrant {
                setTracking(true)
            } else if !granted {
                CursorController.openCameraSettings()
            }
        }
    }

    func requestAccessibilityAccess() {
        let trusted = CursorController.requestAccessibilityPermissionPrompt()
        refreshStatus()
        if !trusted && !accessibilityTrusted {
            CursorController.openAccessibilitySettings()
        }
        ensurePermissionPolling()
    }

    func setTracking(_ enabled: Bool) {
        if enabled {
            refreshStatus()
            guard cameraStatus == .authorized else {
                requestCameraAccess(startTrackingAfterGrant: true)
                return
            }
            seedCursorState()
            refreshStudioWindowVisibility()
            isTracking = true
            syncShortcutOverlayVisibility()
            reinstallEventMonitors()
            startCapture()
        } else {
            captureSuspensionReasons.removeAll()
            isTracking = false
            driveCursor = false
            syncShortcutOverlayVisibility()
            handDetected = false
            latestHandFrame = nil
            fps = 0
            inferenceMs = 0
            telemetry.pinchRatioText = "—" // direct: the forwarding setter skips writes while Studio is hidden
            activeScrollOrigin = nil
            isLowLight = false
            isTypingGuardEngaged = false
            gestureStateText = "Idle"
            captureGeneration &+= 1
            _ = frameMailbox.take()
            releaseActiveGestures()
            stopInterpolationLoop()
            captureService.stop()
            removeEventMonitors()
            if isRecordingSession { isRecordingSession = false }
        }
    }

    private func startCapture() {
        let deviceID = selectedCameraID.isEmpty ? nil : selectedCameraID
        let mailbox = frameMailbox
        isLowLight = false
        lastHandSeenUptime = ProcessInfo.processInfo.systemUptime
        isIdleSaving = false
        isTickPaused = false
        captureService.setReducedRate(false)
        tickDriver.setPaused(false)
        captureGeneration &+= 1
        let generation = captureGeneration
        captureService.start(deviceID: deviceID, onLightingChange: { [weak self] lowLight in
            Task { @MainActor [weak self] in
                guard let self, self.captureGeneration == generation else { return }
                self.isLowLight = lowLight
            }
        }, onInterruption: { [weak self] reason in
            Task { @MainActor [weak self] in
                // Ignore late notices from a camera session that has since been replaced.
                guard let self, self.isTracking, self.captureGeneration == generation else { return }
                // Stop cleanly instead of looking "on" with no camera behind it.
                self.setTracking(false)
                self.refreshStatus()
                self.lastActionText = reason
                self.gestureStateText = reason
            }
        }) { [weak self] frame, fps, inferenceMs in
            // Coalesce: only schedule one main-actor drain at a time; stale frames are overwritten.
            guard mailbox.post(LatestFrameMailbox.Item(frame: frame, fps: fps, inferenceMs: inferenceMs)) else { return }
            Task { @MainActor [weak self] in
                self?.drainLatestFrame()
            }
        }
    }

    /// Screen asleep or session locked: nobody can be gesturing, so turn the camera (and its
    /// green light) off, and bring it back when the user returns.
    private func suspendCaptureForSleep(_ reason: String) {
        guard isTracking else { return }
        let alreadySuspended = captureSuspendedForSleep
        captureSuspensionReasons.insert(reason)
        guard !alreadySuspended else { return }
        captureGeneration &+= 1
        _ = frameMailbox.take()
        releaseActiveGestures()
        handDetected = false
        captureService.stop()
        // Nothing to drive while asleep: stop the display loop, watchdog and low-latency activity too.
        stopInterpolationLoop()
    }

    private func resumeCaptureAfterSleep(_ reason: String) {
        guard captureSuspendedForSleep else { return }
        captureSuspensionReasons.remove(reason)
        guard !captureSuspendedForSleep, isTracking else { return }
        perfLog.resetTicks()
        seedCursorState()
        startCapture()
        if driveCursor { startInterpolationLoop() }
    }

    func selectCamera(_ id: String) {
        selectedCameraID = id
        if isTracking {
            let wasDriving = driveCursor
            setTracking(false)
            setTracking(true)
            if wasDriving && accessibilityTrusted { driveCursor = true }
        }
    }

    func preferredDictationHint() -> String {
        if let running = dictationApps.first(where: { $0.isRunning }) {
            return running.defaultHint
        }
        if let installed = dictationApps.first(where: { $0.isInstalled && $0.id != "macos-dictation" }) {
            return installed.defaultHint
        }
        return dictationApps.first?.defaultHint ?? "Hold fn to speak · or type a command"
    }

    func openCommandBar() {
        commandBar.openNearCursor(hint: preferredDictationHint(), at: commandBarOriginOverride)
    }

    func runFnSimulation(_ kind: FnSimulationKind) {
        guard fnCountdownText == nil else { return }
        Task { @MainActor in
            fnCountdownText = "Starting in 2s…"
            try? await Task.sleep(for: .seconds(1))
            fnCountdownText = "Starting in 1s…"
            try? await Task.sleep(for: .seconds(1))
            fnCountdownText = nil

            let stamp = Self.timeString()
            switch kind {
            case .fnHold:
                fnLog.insert("[\(stamp)] Simulating Fn Hold (700ms)…", at: 0)
                await CursorController.simulateFnHold(durationMs: 700)
                fnLog.insert("[\(Self.timeString())] Fn Hold released", at: 0)
            case .fnDoubleTap:
                fnLog.insert("[\(stamp)] Simulating Fn Double-Tap…", at: 0)
                await CursorController.simulateFnDoubleTap()
                fnLog.insert("[\(Self.timeString())] Fn Double-Tap done", at: 0)
            case .optionSpace:
                fnLog.insert("[\(stamp)] Simulating ⌥Space baseline…", at: 0)
                await CursorController.simulateOptionSpace()
                fnLog.insert("[\(Self.timeString())] ⌥Space done", at: 0)
            }
        }
    }

    func runAIBenchmark() {
        guard !isRunningBenchmark else { return }
        isRunningBenchmark = true
        benchmarkResults = []
        Task { @MainActor in
            let results = await OnDeviceCommandPlanner.runSpikeBenchmark()
            benchmarkResults = results
            isRunningBenchmark = false
            aiAvailability = OnDeviceCommandPlanner.availability()
        }
    }

    private func seedCursorState() {
        lastPostedCursorPoint = nil
        radialOpenPoint = nil
        let current = CursorController.currentMouseLocationCG()
        filter.reset()
        relativeTracker.reset(cursorPosition: current)
        _ = gestureEngine.reset()
        _ = penPinchEngine.reset(seedCursor: current)
        _ = indexPointEngine.reset(seedCursor: current)
        _ = mouseHandEngine.reset(seedCursor: current)
        targetCursorPoint = current
        displayedCursorPoint = current
        isDragging = false
        isAimLocked = false
        if !isTracking {
            mouseHandEngine.setLocked(false)
            isHandLocked = false
            radialWheel.isLocked = false
        }
        resetScrollMotion()
        activeTargetHighlight = nil
    }

    private func resetScrollMotion() {
        targetScrollVelocity = .zero
        smoothedScrollVelocity = .zero
        scrollRemainderX = 0
        scrollRemainderY = 0
        lastScrollTickTime = 0
    }

    private func releaseActiveGestures() {
        radialOpenPoint = nil
        for event in gestureEngine.reset() {
            CursorController.dispatch(event)
        }
        for event in penPinchEngine.reset() {
            CursorController.dispatch(event)
        }
        for event in indexPointEngine.reset() {
            CursorController.dispatch(event)
        }
        for event in mouseHandEngine.reset() {
            CursorController.dispatch(event)
        }
        isDragging = false
        isAimLocked = false
        if !isTracking {
            mouseHandEngine.setLocked(false)
            isHandLocked = false
            radialWheel.isLocked = false
        }
        resetScrollMotion()
        activeTargetHighlight = nil
        currentVisualState = .idle
        currentProgress = 0
        cursorOverlay.hide()
        targetHighlightOverlay.hide()
        radialWheel.closeWheel()
        gestureStateText = isTracking ? "Ready" : "Idle"
    }

    private func startInterpolationLoop() {
        stopInterpolationLoop()
        perfLog.resetTicks()
        lastPostedCursorPoint = nil
        if trackingActivity == nil {
            trackingActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "Hand tracking drives the cursor in real time"
            )
        }
        radialWheel.prewarm()
        physicalInput.start()
        refreshStudioWindowVisibility()
        lastInterpolationTickTime = 0
        if Diagnostics.isEnabled { watchdog.start() }
        isTickPaused = false
        tickDriver.start()
    }

    private func stopInterpolationLoop() {
        tickDriver.stop()
        watchdog.stop()
        physicalInput.stop()
        if let activity = trackingActivity {
            ProcessInfo.processInfo.endActivity(activity)
            trackingActivity = nil
        }
    }

    private func stepCursorInterpolation() {
        guard isTracking, driveCursor, accessibilityTrusted, handDetected else {
            return
        }
        guard let target = targetCursorPoint else { return }

        // When cursor is paused (Pen-Pinch lifted, Index-Point open palm/fist, or Mouse-Hand fist),
        // let the user's physical mouse/trackpad move freely and stay synced for the ring & target highlight.
        let isExternallyFree = (movementMode == .penPinch && currentVisualState == .penReady)
            || ((movementMode == .indexPoint || movementMode == .mouseHand)
                && (currentVisualState == .clutched || currentVisualState == .locked))
        if isExternallyFree {
            watchdog.enter("clutchPath")
            defer { watchdog.leave() }
            resetScrollMotion()
            // NSEvent.mouseLocation is a cheap cached read; CGEvent(source:) is IPC (120×/s here).
            let appKitMouse = NSEvent.mouseLocation
            let liveMouse = CGPoint(x: appKitMouse.x, y: primaryScreenHeight - appKitMouse.y)
            // Our own moves are posted asynchronously: while one may still be in flight, the
            // reported location can lag behind and must not be mistaken for the physical mouse.
            if !CursorController.recentlyPostedSyntheticEvent(),
               let current = displayedCursorPoint, hypot(liveMouse.x - current.x, liveMouse.y - current.y) > 3.0 {
                displayedCursorPoint = liveMouse
                targetCursorPoint = liveMouse
                penPinchEngine.seedCursor(liveMouse)
                indexPointEngine.seedCursor(liveMouse)
                mouseHandEngine.seedCursor(liveMouse)
            }
            let pos = displayedCursorPoint ?? liveMouse
            cursorOverlay.update(
                cgPoint: pos,
                state: currentVisualState,
                progress: currentProgress,
                enabled: showCursorRing
            )
            if currentVisualState == .locked {
                targetHighlightOverlay.hide()
                activeTargetHighlight = nil
            } else {
                updateTargetHighlightIfDue(at: pos)
            }
            return
        }

        // True 120 Hz constant-velocity scroll integrator with sub-pixel remainder carry-over
        // and soft ease-in / ease-out deceleration (eliminates 30 Hz sawtooth pulsing).
        let nowTick = CFAbsoluteTimeGetCurrent()
        defer { lastInterpolationTickTime = nowTick }
        let scrollDT = lastScrollTickTime > 0 ? min(max(nowTick - lastScrollTickTime, 1.0 / 240.0), 0.04) : (1.0 / 120.0)
        lastScrollTickTime = nowTick

        let desiredVel = (currentVisualState == .scrolling) ? targetScrollVelocity : .zero
        let isStopping = desiredVel == .zero
        let rampAlpha: CGFloat = isStopping ? 0.28 : 0.22
        smoothedScrollVelocity.dx += (desiredVel.dx - smoothedScrollVelocity.dx) * rampAlpha
        smoothedScrollVelocity.dy += (desiredVel.dy - smoothedScrollVelocity.dy) * rampAlpha

        if abs(smoothedScrollVelocity.dx) < 8.0 && desiredVel.dx == 0 {
            smoothedScrollVelocity.dx = 0
            scrollRemainderX = 0
        }
        if abs(smoothedScrollVelocity.dy) < 8.0 && desiredVel.dy == 0 {
            smoothedScrollVelocity.dy = 0
            scrollRemainderY = 0
        }

        if smoothedScrollVelocity.dx != 0 || smoothedScrollVelocity.dy != 0 {
            scrollRemainderX += Double(smoothedScrollVelocity.dx) * scrollDT
            scrollRemainderY += Double(smoothedScrollVelocity.dy) * scrollDT
            let wholeX = Int32(trunc(scrollRemainderX))
            let wholeY = Int32(trunc(scrollRemainderY))
            if wholeX != 0 || wholeY != 0 {
                scrollRemainderX -= Double(wholeX)
                scrollRemainderY -= Double(wholeY)
                watchdog.enter("postScroll")
                CursorController.scroll(deltaX: Double(wholeX), deltaY: Double(wholeY))
                watchdog.leave()
            }
        }

        let nextPoint: CGPoint
        if let current = displayedCursorPoint {
            let dx = target.x - current.x
            let dy = target.y - current.y
            if hypot(dx, dy) < 0.35 {
                nextPoint = target
            } else {
                // Time-based easing spreads each 30 fps camera step across the 120 Hz ticks.
                // (A fixed 0.78 per tick jumped ~95% in two ticks, then sat still: visible 30 Hz judder.)
                let tickDT = lastInterpolationTickTime > 0 ? min(max(nowTick - lastInterpolationTickTime, 1.0 / 240.0), 0.05) : 1.0 / 120.0
                let alpha = CGFloat(1 - exp(-tickDT / Self.cursorEaseTau))
                nextPoint = CGPoint(x: current.x + dx * alpha, y: current.y + dy * alpha)
            }
        } else {
            nextPoint = target
        }

        let now = CFAbsoluteTimeGetCurrent()
        if let prevPt = lastCursorSpeedPoint {
            let dt = max(now - lastCursorSpeedTime, 1.0 / 240.0)
            let instantSpeed = Double(hypot(nextPoint.x - prevPt.x, nextPoint.y - prevPt.y)) / dt
            smoothedCursorSpeedPxPerSec = smoothedCursorSpeedPxPerSec * 0.7 + instantSpeed * 0.3
        }
        lastCursorSpeedPoint = nextPoint
        lastCursorSpeedTime = now

        displayedCursorPoint = nextPoint

        let shouldPostMove: Bool
        switch currentVisualState {
        case .clutched, .idle, .penReady, .scrolling, .locked:
            shouldPostMove = false
        case .radialMenu:
            // The overlay shows where the hand aims. Moving the real pointer would hover-redraw
            // the app behind the glass wheel every frame (and the wheel ignores mouse events).
            shouldPostMove = !showCursorRing
        default:
            shouldPostMove = true
        }

        // Only post when the point actually changed: a resting hand otherwise floods every app
        // under the cursor with 120 identical mouse-moved events per second.
        let movedSinceLastPost = lastPostedCursorPoint.map { hypot(nextPoint.x - $0.x, nextPoint.y - $0.y) >= 0.25 } ?? true
        if shouldPostMove && movedSinceLastPost {
            watchdog.enter("postMouseEvent")
            if isDragging {
                CursorController.leftMouseDragged(to: nextPoint)
            } else {
                CursorController.moveCursor(to: nextPoint)
            }
            watchdog.leave()
            lastPostedCursorPoint = nextPoint
        }

        let scrollDirY: Int
        if smoothedScrollVelocity.dy > 25 {
            scrollDirY = 1
        } else if smoothedScrollVelocity.dy < -25 {
            scrollDirY = -1
        } else {
            scrollDirY = 0
        }

        watchdog.enter("cursorOverlay")
        cursorOverlay.update(
            cgPoint: nextPoint,
            state: currentVisualState,
            progress: currentProgress,
            isAimLocked: isAimLocked,
            scrollDirectionY: scrollDirY,
            enabled: showCursorRing
        )
        watchdog.enter("targetHighlight")
        updateTargetHighlightIfDue(at: nextPoint)
        watchdog.leave()
    }

    private var isTargetHighlightAllowed: Bool {
        showTargetHighlight && aimAssistStrength.isEnabled && driveCursor && accessibilityTrusted && handDetected
            && !isDragging && currentVisualState != .scrolling && currentVisualState != .radialMenu
            && !radialWheel.isWheelVisible
    }

    private func updateTargetHighlightIfDue(at point: CGPoint, force: Bool = false) {
        guard isTargetHighlightAllowed else {
            targetHighlightOverlay.hide()
            activeTargetHighlight = nil
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        let searchRadius = CGFloat(aimAssistStrength.isEnabled ? aimAssistStrength.config.magnetRadiusPx : 0)

        // 1) Instant sub-millisecond lookup against cached clickable controls in the focused window.
        if aimAssistStrength.isEnabled,
           let cached = AccessibilityContextReader.nearestTarget(to: point, in: cachedWindowTargets, searchRadius: searchRadius) {
            if let existing = activeTargetHighlight, existing.frame.contains(point), !cached.frame.contains(point) {
                // Keep exact live hit when directly inside a dynamic element.
            } else {
                activeTargetHighlight = cached
                targetHighlightOverlay.update(highlight: cached, enabled: true)
            }
        }

        // 2) Refresh the focused-window target cache lazily in the background (~450 ms or on app switch).
        let frontPID = frontmostPID
        let cacheStale = (frontPID != lastCachedFrontPID) || (now - lastWindowCacheRefreshTime >= 0.45)
        if aimAssistStrength.isEnabled && !isWindowCacheInFlight && cacheStale {
            lastWindowCacheRefreshTime = now
            lastCachedFrontPID = frontPID
            // Accessibility queries always run off the main thread: they are synchronous IPC with
            // the target app (or with ourselves, which the main thread itself must answer).
            isWindowCacheInFlight = true
            axProbeQueue.async { [weak self] in
                let targets = AccessibilityContextReader.clickableElementsInWindow(
                    at: point,
                    maxDepth: 7,
                    maxNodes: 220,
                    maxTargets: 90
                )
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isWindowCacheInFlight = false
                    // Drop results for an app that is no longer frontmost.
                    guard self.frontmostPID == frontPID else { return }
                    self.cachedWindowTargets = targets
                }
            }
        }

        // 3) Live point/ring probe (~100 ms) catches dynamic web popovers, menus, and newly-mounted buttons.
        guard !isAXProbeInFlight else { return }
        guard force || now - lastHighlightProbeTime >= 0.10 else { return }

        let useRingSnap = aimAssistStrength.isEnabled && (force || smoothedCursorSpeedPxPerSec <= 420.0)
        lastHighlightProbeTime = now

        isAXProbeInFlight = true
        axProbeQueue.async { [weak self] in
            let live = useRingSnap
                ? AccessibilityContextReader.nearestClickableElement(to: point, searchRadius: max(searchRadius, 30))
                : AccessibilityContextReader.clickableElement(at: point)

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAXProbeInFlight = false
                // State may have changed while the probe ran: re-check everything the entry guard checks.
                guard self.isTargetHighlightAllowed, self.currentVisualState != .locked else {
                    self.targetHighlightOverlay.hide()
                    self.activeTargetHighlight = nil
                    return
                }
                // The cursor moved on: this result describes a stale location.
                if let shown = self.displayedCursorPoint, hypot(shown.x - point.x, shown.y - point.y) > 60 {
                    return
                }
                let cached = self.aimAssistStrength.isEnabled
                    ? AccessibilityContextReader.nearestTarget(to: point, in: self.cachedWindowTargets, searchRadius: searchRadius)
                    : nil
                let merged = self.mergeHighlight(live: live, cached: cached, point: point)
                self.activeTargetHighlight = merged
                let displayHighlight = self.mouseHandEngine.lockedHighlight ?? merged
                self.targetHighlightOverlay.update(highlight: displayHighlight, enabled: true)
            }
        }
    }

    private func mergeHighlight(
        live: TargetElementHighlight?,
        cached: TargetElementHighlight?,
        point: CGPoint
    ) -> TargetElementHighlight? {
        switch (live, cached) {
        case (let l?, nil): return l
        case (nil, let c?): return c
        case (nil, nil): return nil
        case (let l?, let c?):
            if l.frame.contains(point) { return l }
            if c.frame.contains(point) { return c }
            let ld = hypot(point.x - min(max(point.x, l.frame.minX), l.frame.maxX), point.y - min(max(point.y, l.frame.minY), l.frame.maxY))
            let cd = hypot(point.x - min(max(point.x, c.frame.minX), c.frame.maxX), point.y - min(max(point.y, c.frame.minY), c.frame.maxY))
            return ld <= cd ? l : c
        }
    }

    private func refreshStudioWindowVisibility(excluding closing: NSWindow? = nil) {
        let visible = NSApp.windows.contains { window in
            guard window !== closing else { return false }
            let isStudio = window.title == "AirControl"
                || (window.identifier?.rawValue.contains("studio") ?? false)
            return !(window is NSPanel) && isStudio
                && window.isVisible && window.occlusionState.contains(.visible)
        }
        isStudioWindowVisible = visible
        if !visible { latestHandFrame = nil }
    }

    private func drainLatestFrame() {
        guard let item = frameMailbox.take() else { return }
        let start = CFAbsoluteTimeGetCurrent()
        watchdog.enter("handleFrame")
        handleFrame(item.frame, fps: item.fps, inferenceMs: item.inferenceMs)
        watchdog.leave()
        perfLog.recordFrame(
            handSeen: item.frame != nil,
            visionMs: item.inferenceMs,
            mainMs: (CFAbsoluteTimeGetCurrent() - start) * 1000
        )
    }

    private func handleFrame(_ frame: HandFrame?, fps: Double, inferenceMs: Double) {
        // A frame queued just before sleep/lock/stop must not click or show overlays afterwards.
        guard isTracking, !captureSuspendedForSleep else { return }
        // Same clock as `CMSampleBuffer` presentation timestamps (host uptime), never wall-clock time.
        let uptime = ProcessInfo.processInfo.systemUptime
        if uptime - lastHUDUpdateTime >= 0.25 {
            lastHUDUpdateTime = uptime
            self.fps = (fps * 10).rounded() / 10
            self.inferenceMs = (inferenceMs * 10).rounded() / 10
        }
        if isStudioWindowVisible {
            self.latestHandFrame = frame
        } else if self.latestHandFrame != nil {
            self.latestHandFrame = nil
        }

        let now = frame?.timestamp ?? uptime

        if calibrationSession.phase.isActive {
            handDetected = frame != nil
            if let frame, let ratio = frame.pinchRatio(between: .thumbTip, and: .indexTip) {
                pinchRatioText = String(format: "%.2f", ratio)
            } else {
                pinchRatioText = "—"
            }
            let updatedPhase = calibrationSession.ingest(frame: frame, timestamp: now)
            calibrationPhase = updatedPhase
            gestureStateText = "Calibrating"
            if case .completed(let profile) = updatedPhase {
                applyCalibration(profile, persist: true)
                if resumeDriveAfterCalibration && accessibilityTrusted {
                    driveCursor = true
                }
                resumeDriveAfterCalibration = false
            }
            return
        }

        // Accessibility can be switched off in System Settings while we run: notice it promptly.
        if driveCursor && uptime - lastTrustCheckUptime > 3 {
            lastTrustCheckUptime = uptime
            if !CursorController.isAccessibilityTrusted() {
                refreshStatus() // turns cursor driving off and starts permission polling
                gestureStateText = "Accessibility permission was turned off"
                lastActionText = "Accessibility permission was turned off"
                return
            }
        }
        updateIdleSaving(handSeen: frame != nil, now: uptime)
        if applyTypingGuard(now: uptime) { return }

        let displayBounds = CursorMapper.mainDisplayBounds()

        switch movementMode {
        case .mouseHand:
            handleMouseHandFrame(frame, displayBounds: displayBounds, timestamp: now)
        case .indexPoint:
            handleIndexPointFrame(frame, displayBounds: displayBounds, timestamp: now)
        case .penPinch:
            handlePenPinchFrame(frame, displayBounds: displayBounds, timestamp: now)
        case .relative, .absolute:
            handleOpenHandFrame(frame, displayBounds: displayBounds, timestamp: now)
        }
    }

    private func handleMouseHandFrame(_ frame: HandFrame?, displayBounds: CGRect, timestamp: TimeInterval) {
        let seed = displayedCursorPoint ?? CursorController.currentMouseLocationCG()
        let activeTarget: TargetElementHighlight?
        if showTargetHighlight && aimAssistStrength.isEnabled {
            let cached = AccessibilityContextReader.nearestTarget(
                to: seed,
                in: cachedWindowTargets,
                searchRadius: CGFloat(aimAssistStrength.config.magnetRadiusPx)
            )
            activeTarget = mergeHighlight(live: activeTargetHighlight, cached: cached, point: seed)
        } else {
            activeTarget = nil
        }

        let update = mouseHandEngine.process(
            frame: frame,
            displayBounds: displayBounds,
            seedCursor: seed,
            timestamp: timestamp,
            speedMultiplier: 1.0,
            targetHighlight: activeTarget
        )
        isAimLocked = mouseHandEngine.isAimLocked
        if isHandLocked != mouseHandEngine.isLocked {
            isHandLocked = mouseHandEngine.isLocked
            radialWheel.isLocked = mouseHandEngine.isLocked
        }
        targetScrollVelocity = mouseHandEngine.targetScrollVelocity
        if activeScrollOrigin != mouseHandEngine.scrollOrigin {
            activeScrollOrigin = mouseHandEngine.scrollOrigin
        }
        let effDip = mouseHandEngine.effectiveIndexDipThreshold
        if abs(effDip - liveEffectiveDipThreshold) >= 0.005 {
            liveEffectiveDipThreshold = effDip
        }

        if mouseHandControlStyle == .indexFinger {
            if let pinch = mouseHandEngine.lastMetrics.thumbIndexPinchRatio {
                pinchRatioText = String(format: "%.2f", pinch)
            } else {
                pinchRatioText = "—"
            }
        } else if let idx = mouseHandEngine.lastMetrics.indexExtensionRatio {
            pinchRatioText = String(format: "%.2f", idx)
        } else {
            pinchRatioText = "—"
        }

        if isRecordingSession {
            sessionRecorder.record(RecordedFrame(
                t: timestamp,
                frame: frame,
                state: update.visualState.rawValue,
                events: update.events.isEmpty ? nil : update.events.map { "\($0)" }
            ))
        }

        let prevVisualState = currentVisualState
        // A brief dropout bridged by the engine (mid-drag / wheel / scroll) still counts as present.
        handDetected = (frame != nil || mouseHandEngine.isBridgingMissingHand) && update.visualState != .idle
        currentVisualState = update.visualState
        currentProgress = update.progress
        gestureStateText = Self.label(for: update.visualState, mode: movementMode, style: mouseHandControlStyle)

        // Continuous events (wheel aim, scroll, drag-move) fire every frame; tracing them would
        // republish the trace at 30 Hz and wipe its history.
        let discreteEvents = update.events.filter { !$0.isContinuous }
        if prevVisualState != update.visualState || !discreteEvents.isEmpty {
            recordGestureTrace(state: gestureStateText, metrics: mouseHandEngine.lastMetrics, events: discreteEvents)
        }

        if !handDetected {
            isDragging = false
            resetScrollMotion()
            activeTargetHighlight = nil
            // The hand-opened wheel ignores the mouse, so it must close itself when the hand is lost.
            // (Wheels opened by keyboard / orb are interactive and stay open.)
            if radialOpenPoint != nil {
                radialWheel.closeWheel()
                snapCursorBackFromWheel()
            }
            for event in update.events where driveCursor && accessibilityTrusted {
                CursorController.dispatch(event, playSound: enableClickSound)
            }
            cursorOverlay.hide()
            targetHighlightOverlay.hide()
            return
        }

        if let nextTarget = update.cursorPosition {
            targetCursorPoint = nextTarget
        }

        dispatchGestureEvents(update.events)
    }

    private func handleIndexPointFrame(_ frame: HandFrame?, displayBounds: CGRect, timestamp: TimeInterval) {
        if let frame, let ratio = frame.pinchRatio(between: .thumbTip, and: .indexTip) {
            pinchRatioText = String(format: "%.2f", ratio)
        } else {
            pinchRatioText = "—"
        }

        let seed = displayedCursorPoint ?? CursorController.currentMouseLocationCG()
        let speedMultiplier = (showTargetHighlight && activeTargetHighlight != nil) ? 0.58 : 1.0
        let update = indexPointEngine.process(
            frame: frame,
            displayBounds: displayBounds,
            seedCursor: seed,
            timestamp: timestamp,
            speedMultiplier: speedMultiplier
        )

        handDetected = frame != nil && update.visualState != .idle
        currentVisualState = update.visualState
        currentProgress = update.progress
        gestureStateText = Self.label(for: update.visualState)

        if !handDetected {
            isDragging = false
            resetScrollMotion()
            activeTargetHighlight = nil
            // The hand-opened wheel ignores the mouse, so it must close itself when the hand is lost.
            // (Wheels opened by keyboard / orb are interactive and stay open.)
            if radialOpenPoint != nil {
                radialWheel.closeWheel()
                snapCursorBackFromWheel()
            }
            for event in update.events where driveCursor && accessibilityTrusted {
                CursorController.dispatch(event, playSound: enableClickSound)
            }
            cursorOverlay.hide()
            targetHighlightOverlay.hide()
            return
        }

        if let nextTarget = update.cursorPosition {
            targetCursorPoint = nextTarget
        }

        dispatchGestureEvents(update.events)
    }

    private func handlePenPinchFrame(_ frame: HandFrame?, displayBounds: CGRect, timestamp: TimeInterval) {
        if let frame, let ratio = frame.pinchRatio(between: .thumbTip, and: .indexTip) {
            pinchRatioText = String(format: "%.2f", ratio)
        } else {
            pinchRatioText = "—"
        }

        let seed = displayedCursorPoint ?? CursorController.currentMouseLocationCG()
        let previousState = currentVisualState
        let update = penPinchEngine.process(
            frame: frame,
            displayBounds: displayBounds,
            seedCursor: seed,
            timestamp: timestamp
        )

        handDetected = frame != nil && update.visualState != .idle
        currentVisualState = update.visualState
        currentProgress = update.progress
        gestureStateText = Self.label(for: update.visualState)

        if !handDetected {
            isDragging = false
            for event in update.events where driveCursor && accessibilityTrusted {
                CursorController.dispatch(event)
            }
            cursorOverlay.hide()
            targetHighlightOverlay.hide()
            return
        }

        if let nextTarget = update.cursorPosition {
            targetCursorPoint = nextTarget
        }

        if previousState == .penGliding && update.visualState == .penReady,
           let pos = targetCursorPoint {
            // Immediately refresh button highlight the instant pen lifts on target.
            displayedCursorPoint = pos
            if driveCursor && accessibilityTrusted {
                CursorController.moveCursor(to: pos)
                lastPostedCursorPoint = pos
            }
            updateTargetHighlightIfDue(at: pos, force: true)
        }

        dispatchGestureEvents(update.events)
    }

    private func handleOpenHandFrame(_ frame: HandFrame?, displayBounds: CGRect, timestamp: TimeInterval) {
        guard let frame, let rawAnchor = frame.anchorPoint() else {
            handDetected = false
            pinchRatioText = "—"
            relativeTracker.liftHand()
            filter.reset()

            let update = gestureEngine.process(frame: nil, mappedCursor: nil, timestamp: timestamp)
            for event in update.events where driveCursor && accessibilityTrusted {
                CursorController.dispatch(event)
            }
            isDragging = false
            currentVisualState = .idle
            currentProgress = 0
            gestureStateText = "None"
            cursorOverlay.hide()
            targetHighlightOverlay.hide()
            return
        }

        if let ratio = frame.pinchRatio(between: .thumbTip, and: .indexTip) {
            pinchRatioText = String(format: "%.2f", ratio)
        } else {
            pinchRatioText = "—"
        }

        handDetected = true
        let smoothed = filter.filter(point: rawAnchor, timestamp: frame.timestamp)

        let mappedCursor: CGPoint
        if movementMode == .relative {
            let seed = displayedCursorPoint ?? CursorController.currentMouseLocationCG()
            mappedCursor = relativeTracker.update(
                normalizedAnchor: smoothed,
                timestamp: frame.timestamp,
                displayBounds: displayBounds,
                seedCursor: seed
            )
        } else {
            mappedCursor = absoluteMapper.map(normalizedPoint: smoothed, to: displayBounds)
        }

        let update = gestureEngine.process(frame: frame, mappedCursor: mappedCursor, timestamp: frame.timestamp)
        currentVisualState = update.visualState
        currentProgress = update.progress
        gestureStateText = Self.label(for: update.visualState)

        if update.visualState == .clutched {
            relativeTracker.liftHand()
        }

        targetCursorPoint = update.cursorPosition ?? mappedCursor
        dispatchGestureEvents(update.events)
    }

    private func dispatchGestureEvents(_ events: [GestureEvent]) {
        guard driveCursor && accessibilityTrusted else { return }
        watchdog.enter("dispatchEvents")
        defer { watchdog.enter("handleFrame") }
        for event in events {
            switch event {
            case .leftDragBegan(let pt):
                isDragging = true
                displayedCursorPoint = pt
                targetHighlightOverlay.hide()
                CursorController.dispatch(event, playSound: enableClickSound)
            case .leftDragMoved:
                isDragging = true
            case .leftDragEnded(let pt):
                isDragging = false
                displayedCursorPoint = pt
                CursorController.dispatch(event, playSound: enableClickSound)
            case .leftClick(let pt), .leftDoubleClick(let pt), .rightClick(let pt):
                resetScrollMotion()
                displayedCursorPoint = pt
                // leftClick/rightClick post their own move to `pt` right before pressing.
                lastPostedCursorPoint = pt
                CursorController.dispatch(event, playSound: enableClickSound)
            case .scroll:
                // Driven directly by the 120 Hz constant-velocity integrator in `stepCursorInterpolation()`.
                break
            case .dictationTrigger:
                resetScrollMotion()
                CursorController.dispatch(event, playSound: enableClickSound)
            case .radialMenuOpened(let pt):
                resetScrollMotion()
                displayedCursorPoint = pt
                radialOpenPoint = pt
                targetHighlightOverlay.hide()
                radialWheel.openWheel(at: pt, interactiveClickMode: false)
                // Near a screen edge the wheel is drawn shifted inward: aim from where it is drawn.
                let drawnCenter = radialWheel.wheelCenter
                if hypot(drawnCenter.x - pt.x, drawnCenter.y - pt.y) > 0.5 {
                    mouseHandEngine.recenterOpenWheel(at: drawnCenter)
                    displayedCursorPoint = drawnCenter
                    targetCursorPoint = drawnCenter
                }
            case .radialMenuMoved(let pt):
                radialWheel.updateSelection(at: pt)
            case .radialMenuCommitted(let pt):
                // Restore the pointer first, so an action that opens UI "near the cursor"
                // (Command Bar) uses the spot where the wheel was opened. The move is posted
                // asynchronously, so pass that spot explicitly instead of reading the pointer.
                let origin = radialOpenPoint
                snapCursorBackFromWheel()
                commandBarOriginOverride = origin
                radialWheel.commitSelection(at: pt)
                commandBarOriginOverride = nil
            case .radialMenuCancelled:
                radialWheel.closeWheel()
                snapCursorBackFromWheel()
            case .lockStateChanged(let locked):
                if isHandLocked != locked { isHandLocked = locked }
                if radialWheel.isLocked != locked { radialWheel.isLocked = locked }
                if locked {
                    resetScrollMotion()
                    radialWheel.closeWheel()
                    targetHighlightOverlay.hide()
                    activeTargetHighlight = nil
                }
                CursorController.dispatch(event, playSound: enableClickSound)
            }
            lastActionText = Self.label(for: event)
        }
    }

    /// The engine returns the pointer to where the wheel opened; snap the eased display point
    /// there too so the real pointer doesn't swing out toward the aimed slice and back.
    private func snapCursorBackFromWheel() {
        guard let origin = radialOpenPoint else { return }
        radialOpenPoint = nil
        displayedCursorPoint = origin
        targetCursorPoint = origin
        if !showCursorRing && driveCursor && accessibilityTrusted {
            // Without the ring, the real pointer followed the hand onto the slice: bring it back.
            CursorController.moveCursor(to: origin)
            lastPostedCursorPoint = origin
        } else {
            // The real pointer never left `origin` (moves were suppressed while aiming).
            lastPostedCursorPoint = origin
        }
    }

    func copyGestureTrace() {
        let joined = gestureTraceLog.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(joined, forType: .string)
    }

    private func recordGestureTrace(state: String, metrics: MouseHandMetrics, events: [GestureEvent]) {
        guard Diagnostics.isEnabled else { return }
        let idx = metrics.indexExtensionRatio.map { String(format: "%.2f", $0) } ?? "—"
        let pnk = metrics.pinkyExtensionRatio.map { String(format: "%.2f", $0) } ?? "—"
        let pnc = metrics.thumbIndexPinchRatio.map { String(format: "%.2f", $0) } ?? "—"
        var flags: [String] = []
        if metrics.isParkedFist { flags.append("fist") }
        if metrics.isScrollPose { flags.append("scroll") }
        let evText = events.compactMap { ev -> String? in
            if case .scroll = ev { return nil }
            return Self.label(for: ev)
        }.joined(separator: ",")
        let suffix = evText.isEmpty ? "" : " → \(evText)"
        let flagText = flags.isEmpty ? "" : " [\(flags.joined(separator: ","))]"
        let line = "[\(Self.timeString())] \(state) idx:\(idx) pnk:\(pnk) pinch:\(pnc)\(flagText)\(suffix)"
        gestureTraceLog.insert(line, at: 0)
        if gestureTraceLog.count > 20 {
            gestureTraceLog.removeLast(gestureTraceLog.count - 20)
        }
    }

    private func installPermissionMonitoring() {
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshStatus()
            }
        }
        ensurePermissionPolling()
    }

    private func ensurePermissionPolling() {
        guard permissionPollTask == nil else { return }
        permissionPollTask = Task { @MainActor [weak self] in
            defer { self?.permissionPollTask = nil }
            while !Task.isCancelled {
                guard let self else { return }
                if self.accessibilityTrusted && self.cameraStatus == .authorized {
                    return
                }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self.refreshStatus()
            }
        }
    }

    /// Battery saver: after a few seconds without a hand (or while locked) run hand detection at
    /// ~10 fps and pause the per-display-frame cursor loop; snap back the moment a hand appears.
    private func updateIdleSaving(handSeen: Bool, now uptime: TimeInterval) {
        if handSeen { lastHandSeenUptime = uptime }
        let noHand = uptime - lastHandSeenUptime > Self.idleAfterNoHand
        // Slower hand detection while locked or with no hand in view…
        let reduced = isHandLocked || noHand
        if reduced != isIdleSaving {
            isIdleSaving = reduced
            captureService.setReducedRate(reduced)
        }
        // …and no per-display-frame loop while no hand is in view (locked or not: there is
        // nothing to move or draw). It resumes on the first frame with a hand.
        // Also idle while gestures are paused for typing or the real mouse.
        let pauseTick = noHand || isTypingGuardEngaged
        if pauseTick != isTickPaused {
            isTickPaused = pauseTick
            tickDriver.setPaused(pauseTick)
            if !pauseTick {
                lastInterpolationTickTime = 0
                perfLog.resetTicks() // the paused gap is not a stall
            }
        }
    }

    /// A real key press (not one AirControl posted itself, e.g. a radial-wheel shortcut).
    private func noteKeyPress() {
        guard !CursorController.postedSyntheticKey() else { return }
        lastKeyPressUptime = ProcessInfo.processInfo.systemUptime
    }

    /// Typing guard: while keys are being pressed, hands resting near the keyboard must not move
    /// the pointer or click. Gestures resume ~0.6 s after the last key, from wherever the pointer is.
    /// Returns true when this frame should be ignored.
    private func applyTypingGuard(now uptime: TimeInterval) -> Bool {
        let typing = pauseGesturesWhileTyping && driveCursor && lastKeyPressUptime >= 0
            && uptime - lastKeyPressUptime < Self.typingGuardWindow
        // The user grabbed the real mouse/trackpad: don't fight them for the pointer.
        let usingMouse = driveCursor
            && (physicalInput.secondsSinceLastPhysicalInput(now: uptime).map { $0 < Self.physicalPointerYieldWindow } ?? false)
        if typing || usingMouse {
            if !isTypingGuardEngaged {
                isTypingGuardEngaged = true
                pauseGesturesForTyping()
            }
            gestureStateText = usingMouse ? "Paused: mouse in use" : "Paused while typing"
            return true
        }
        if isTypingGuardEngaged {
            isTypingGuardEngaged = false
            seedCursorState() // resume from the pointer's current position, all gesture state fresh
            gestureStateText = "Ready"
        }
        return false
    }

    private func pauseGesturesForTyping() {
        // End anything in progress cleanly (e.g. release a held drag) before going quiet.
        let events = mouseHandEngine.reset() + penPinchEngine.reset() + indexPointEngine.reset() + gestureEngine.reset()
        if driveCursor && accessibilityTrusted {
            for event in events {
                CursorController.dispatch(event, playSound: false)
            }
        }
        if radialOpenPoint != nil {
            radialWheel.closeWheel()
            radialOpenPoint = nil
        }
        handDetected = false
        isDragging = false
        resetScrollMotion()
        activeTargetHighlight = nil
        currentVisualState = .idle
        currentProgress = 0
        cursorOverlay.hide()
        targetHighlightOverlay.hide()
        gestureStateText = "Paused while typing"
    }

    private func reinstallEventMonitors() {
        removeEventMonitors()
        installEventMonitors()
    }

    /// Least privilege: no system-wide key monitoring while AirControl isn't tracking.
    private func removeEventMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    private func installEventMonitors() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let isCtrlOptSpace = FeatureFlags.commandBar
                && event.keyCode == 49 && event.modifierFlags.contains([.control, .option])
            let isCtrlOptR = event.keyCode == 15 && event.modifierFlags.contains([.control, .option])
            let isEscape = event.keyCode == 53
            let isStopChord = isEscape && event.modifierFlags.contains([.control, .option])
            if !(isCtrlOptSpace || isCtrlOptR) {
                MainActor.assumeIsolated { self?.noteKeyPress() }
            }
            guard isCtrlOptSpace || isCtrlOptR || isEscape else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if isCtrlOptSpace {
                    self.commandBar.toggleNearCursor(hint: self.preferredDictationHint())
                } else if isCtrlOptR {
                    self.openRadialWheelNearCursor()
                } else if isEscape {
                    self.handleEscape(stopHandControl: isStopChord)
                }
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let isCtrlOptSpace = FeatureFlags.commandBar
                && event.keyCode == 49 && event.modifierFlags.contains([.control, .option])
            let isCtrlOptR = event.keyCode == 15 && event.modifierFlags.contains([.control, .option])
            let isEscape = event.keyCode == 53
            let isStopChord = isEscape && event.modifierFlags.contains([.control, .option])
            if !(isCtrlOptSpace || isCtrlOptR) {
                MainActor.assumeIsolated { self?.noteKeyPress() }
            }
            if isCtrlOptSpace {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.commandBar.toggleNearCursor(hint: self.preferredDictationHint())
                }
                return nil
            }
            if isCtrlOptR {
                Task { @MainActor [weak self] in
                    self?.openRadialWheelNearCursor()
                }
                return nil
            }
            if isEscape {
                Task { @MainActor [weak self] in
                    self?.handleEscape(stopHandControl: isStopChord)
                }
            }
            return event
        }
    }

    /// Esc closes whatever AirControl has open (it's pressed constantly in other apps, so on its
    /// own it must never switch hand control off). ⌃⌥Esc is the emergency stop for hand control.
    private func handleEscape(stopHandControl: Bool) {
        if calibrationPhase.isActive {
            cancelCalibration()
        }
        if radialWheel.isWheelVisible {
            radialWheel.closeWheel()
            if radialOpenPoint != nil {
                mouseHandEngine.cancelOpenWheel() // or the engine stays in "wheel" mode with no wheel
                snapCursorBackFromWheel()
            }
        }
        if commandBar.isVisible {
            commandBar.close(reason: "Esc")
        }
        if stopHandControl && isTracking {
            setTracking(false) // stops hand control and turns the camera off
            lastActionText = "AirControl stopped (⌃⌥Esc)"
        }
    }

    private static func label(for state: CursorVisualState, mode: PointerMovementMode = .indexPoint, style: MouseHandControlStyle = .wholeHand) -> String {
        let isIndexMode = mode == .indexPoint || (mode == .mouseHand && style == .indexFinger)
        switch state {
        case .idle: return "Idle"
        case .tracking: return isIndexMode ? "Index Glide" : "Moving"
        case .penReady: return "Ready"
        case .penGliding: return "Gliding"
        case .dwelling: return "Dwelling"
        case .pinchApproaching: return isIndexMode ? "Pinch ready" : "Dip ready"
        case .leftPinched: return isIndexMode ? "Pinch Locked" : "Index Dipped"
        case .dragging: return "Dragging"
        case .leftClicked: return "Left Click"
        case .doubleClicked: return "Double Click"
        case .rightPinched: return mode == .mouseHand ? "Pinky Hold" : "Right Pinch"
        case .rightClicked: return "Right Click"
        case .scrolling: return "Scrolling"
        case .radialMenu: return "Radial Wheel"
        case .dictating: return "Dictate"
        case .clutched: return isIndexMode ? "Paused" : "Parked"
        case .locked: return "Locked"
        }
    }

    private static func label(for event: GestureEvent) -> String {
        switch event {
        case .leftClick: return "Left Click"
        case .leftDoubleClick: return "Double Click"
        case .leftDragBegan: return "Drag Start"
        case .leftDragMoved: return "Dragging"
        case .leftDragEnded: return "Drag End"
        case .rightClick: return "Right Click"
        case .scroll: return "Scroll"
        case .dictationTrigger: return "Dictate (3×)"
        case .radialMenuOpened: return "Wheel Open"
        case .radialMenuMoved: return "Wheel Aim"
        case .radialMenuCommitted: return "Shortcut"
        case .radialMenuCancelled: return "Wheel Cancel"
        case .lockStateChanged(let locked): return locked ? "Locked" : "Unlocked"
        }
    }

    /// Built once: creating a `DateFormatter` is expensive and this runs on every gesture transition.
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static func timeString() -> String {
        timeFormatter.string(from: Date())
    }
}

enum FnSimulationKind {
    case fnHold
    case fnDoubleTap
    case optionSpace
}

enum StudioTab: String, CaseIterable, Identifiable {
    case studio = "Studio"
    case lab = "Lab"
    var id: String { rawValue }
}

@main
struct AirControlApp: App {
    @StateObject private var runtime = SpikeRuntime()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("AirControl", id: "studio") {
            AirControlStudioView(runtime: runtime, commandBar: runtime.commandBar)
                .frame(minWidth: 620, idealWidth: 660, minHeight: 620, idealHeight: 670)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 660, height: 670)

        MenuBarExtra("AirControl", systemImage: runtime.isTracking ? "hand.raised.fill" : "hand.point.up.left") {
            Button(runtime.isTracking ? "Stop AirControl" : "Start AirControl") {
                // "Stop" must always turn the camera off, even in camera-only mode.
                if runtime.isTracking {
                    runtime.setTracking(false)
                } else {
                    runtime.togglePower()
                }
            }
            Toggle("Drive Mouse Cursor", isOn: $runtime.driveCursor)
                .disabled(!runtime.isTracking || !runtime.accessibilityTrusted)
            if runtime.driveCursor {
                Text("⌃⌥Esc stops hand control anytime")
            }
            if runtime.isTracking && runtime.isLowLight {
                Text("Low light: gestures work better with more light")
            }
            if runtime.isTracking && runtime.driveCursor {
                Button(runtime.isHandLocked ? "Unlock Hand Control" : "Lock Hand Control") {
                    runtime.setHandLocked(!runtime.isHandLocked)
                }
            }
            Toggle("Compact Wrist Reach", isOn: Binding(
                get: { runtime.reachProfile == .compact },
                set: { runtime.reachProfile = $0 ? .compact : .standard }
            ))
            Toggle("Radial Anchor Orb", isOn: $runtime.showShortcutOverlay)
            Picker("Cursor Style", selection: $runtime.cursorStyle) {
                ForEach(CursorStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }
            Picker("Cursor Trail", selection: $runtime.cursorTrail) {
                ForEach(CursorTrail.allCases) { trail in
                    Text(trail.displayName).tag(trail)
                }
            }
            Toggle("👌 Pinch & Hold → Radial Wheel", isOn: $runtime.enableRadialPinch)
            Toggle("3× Dip to Dictate (fn ×2)", isOn: $runtime.enableTripleDipDictation)
            Toggle("Pause Gestures While Typing", isOn: $runtime.pauseGesturesWhileTyping)
            if Diagnostics.isEnabled {
                Toggle("Record Session (for debugging)", isOn: $runtime.isRecordingSession)
            }
            if runtime.updater.isAvailable {
                Button("Check for Updates…") {
                    runtime.updater.checkForUpdates()
                }
                Toggle("Check for Updates Automatically", isOn: Binding(
                    get: { runtime.updater.automaticallyChecks },
                    set: { runtime.updater.automaticallyChecks = $0 }
                ))
            }
            Divider()
            Button("Open Radial Wheel (⌃⌥R)") {
                runtime.openRadialWheelNearCursor()
            }
            if FeatureFlags.commandBar {
                Button("Open Command Bar (⌃⌥Space)") {
                    runtime.openCommandBar()
                }
            }
            Button("Reset Anchor Orb Position") {
                runtime.radialWheel.resetOrbPosition()
            }
            .disabled(!runtime.radialWheel.isOrbVisible)
            Divider()
            Button("Open AirControl Studio") {
                openWindow(id: "studio")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button("Quit AirControl") {
                runtime.setTracking(false)
                NSApp.terminate(nil)
            }
        }
    }
}

struct AirControlStudioView: View {
    @ObservedObject var runtime: SpikeRuntime
    @ObservedObject var commandBar: CommandBarController
    @State private var selectedTab: StudioTab = .studio

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !runtime.accessibilityTrusted || runtime.cameraStatus != .authorized {
                        permissionsAlertCard
                    }

                    if selectedTab == .studio {
                        studioContent
                    } else {
                        labContent
                    }
                }
                .padding(22)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 9) {
                Circle()
                    .fill(runtime.driveCursor ? AirDesign.signal : (runtime.isTracking ? AirDesign.confirm : Color.secondary.opacity(0.35)))
                    .frame(width: 8, height: 8)
                Text("AirControl")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .tracking(-0.2)
                TelemetryReader(telemetry: runtime.telemetry) { _ in
                    Text(statusSummary)
                }
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            // The Lab tab holds developer tools; regular builds show the Studio only.
            if Diagnostics.isEnabled {
                Picker("", selection: $selectedTab) {
                    ForEach(StudioTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 148)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var statusSummary: String {
        if runtime.driveCursor {
            if runtime.isHandLocked { return "Locked · Hold fist to wake" }
            let light = runtime.isLowLight ? " · Low light, more light helps" : ""
            return "Active · \(runtime.gestureStateText)\(light)"
        }
        if runtime.isTracking {
            return "Camera Only"
        }
        return "Standby"
    }

    // MARK: - Permissions Strip (only shown when action is needed)

    private var permissionsAlertCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AirDesign.signal)

            VStack(alignment: .leading, spacing: 2) {
                Text("Permissions required")
                    .font(.system(size: 12.5, weight: .semibold))
                Text(permissionSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if runtime.cameraStatus != .authorized {
                Button("Camera") {
                    runtime.requestCameraAccess()
                }
                .controlSize(.small)
            }
            if !runtime.accessibilityTrusted {
                Button("Grant Accessibility") {
                    runtime.requestAccessibilityAccess()
                }
                .buttonStyle(.borderedProminent)
                .tint(AirDesign.signal)
                .controlSize(.small)

                Button("Reveal") {
                    CursorController.revealAppInFinder()
                }
                .controlSize(.small)
            }
            Button {
                runtime.refreshStatus()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh permission status")
        }
        .padding(14)
        .background(AirDesign.signal.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AirDesign.signal.opacity(0.28), lineWidth: 1)
        )
    }

    private var permissionSubtitle: String {
        if runtime.cameraStatus != .authorized && !runtime.accessibilityTrusted {
            return "Grant Camera and Accessibility access to control your pointer."
        }
        if runtime.cameraStatus != .authorized {
            return "Grant Camera access to track hand gestures."
        }
        return "Enable AirControl in Privacy & Security → Accessibility."
    }

    // MARK: - Primary Studio Tab

    private var studioContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Hero: Architectural Hand Stage
            ZStack(alignment: .bottomTrailing) {
                TelemetryReader(telemetry: runtime.telemetry) { telemetry in
                HandSkeletonPreviewView(
                    frame: telemetry.latestHandFrame,
                    pinchThreshold: runtime.pinchCloseThreshold,
                    indexDipThreshold: telemetry.liveEffectiveDipThreshold,
                    showActiveZone: runtime.movementMode == .absolute || runtime.movementMode == .indexPoint || runtime.movementMode == .mouseHand || runtime.calibrationPhase.isActive,
                    zoneLabel: runtime.calibrationPhase.isActive ? "TRACE PAD" : (runtime.reachProfile == .compact ? "WRIST PAD" : "AIR PAD"),
                    highlightMouseHand: runtime.movementMode == .mouseHand && !runtime.calibrationPhase.isActive,
                    mouseHandStyle: runtime.mouseHandControlStyle,
                    highlightPenTip: runtime.movementMode == .penPinch,
                    highlightIndexPointer: runtime.movementMode == .indexPoint || runtime.calibrationPhase.isActive,
                    activeZone: runtime.calibrationPhase.isActive
                        ? previewActiveZone
                        : (runtime.reachProfile == .compact
                            ? ActiveZone(minX: 0.37, maxX: 0.63, minY: 0.35, maxY: 0.65)
                            : previewActiveZone),
                    statusBadge: runtime.calibrationPhase.isActive ? "Calibrating" : (runtime.isHandLocked ? "Locked · Hold Fist" : nil),
                    scrollOrigin: telemetry.activeScrollOrigin
                )
                }
                .frame(height: 206)

                if runtime.isTracking {
                    TelemetryReader(telemetry: runtime.telemetry) { telemetry in
                    HStack(spacing: 8) {
                        Text(String(format: "%.0f fps", telemetry.fps))
                        Text("·")
                            .foregroundStyle(.white.opacity(0.35))
                        Text(String(format: "%.1f ms", telemetry.inferenceMs))
                        if telemetry.lastActionText != "—" {
                            Text("·")
                                .foregroundStyle(.white.opacity(0.35))
                            Text(telemetry.lastActionText)
                                .foregroundStyle(.white.opacity(0.88))
                        }
                    }
                    }
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                    )
                    .padding(10)
                }
            }

            // Primary Action Row
            HStack(spacing: 10) {
                Button {
                    runtime.togglePower()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: (runtime.isTracking && runtime.driveCursor) ? "stop.fill" : "play.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text((runtime.isTracking && runtime.driveCursor) ? "Pause AirControl" : "Start AirControl")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .foregroundStyle((runtime.isTracking && runtime.driveCursor) ? Color.primary : Color.white)
                    .background(
                        (runtime.isTracking && runtime.driveCursor)
                            ? AnyShapeStyle(Color.primary.opacity(0.10))
                            : AnyShapeStyle(AirDesign.signal),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                (runtime.isTracking && runtime.driveCursor) ? AirDesign.hairline : Color.clear,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(runtime.cameraStatus != .authorized)

                if runtime.isTracking {
                    Toggle("Cursor", isOn: $runtime.driveCursor)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!runtime.accessibilityTrusted)
                        .padding(.leading, 4)
                }

                Spacer()

                Button {
                    runtime.openRadialWheelNearCursor()
                } label: {
                    Label("Radial Wheel", systemImage: "circle.grid.2x2")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                if runtime.calibrationPhase.isActive {
                    Button("Cancel") {
                        runtime.cancelCalibration()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("Calibrate") {
                        runtime.startCalibration()
                    }
                    .buttonStyle(.bordered)
                    .disabled(runtime.cameraStatus != .authorized)
                }
            }

            calibrationBannerIfNeeded

            // Restrained Precision Controls Surface
            VStack(spacing: 14) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Wrist Reach")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Picker("Wrist Reach", selection: $runtime.reachProfile) {
                            ForEach(CursorReachProfile.allCases, id: \.self) { profile in
                                Text(profile.rawValue).tag(profile)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 196)
                    }

                    Spacer()

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Aim Assist")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Picker("Aim Assist", selection: $runtime.aimAssistStrength) {
                            ForEach(AimAssistStrength.allCases, id: \.self) { level in
                                Text(level.rawValue).tag(level)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 196)
                    }
                }

                Divider().opacity(0.45)

                HStack(spacing: 20) {
                    sliderControl(
                        title: "Pointer Speed",
                        valueText: String(format: "%.2f×", runtime.trackpadSensitivity),
                        value: $runtime.trackpadSensitivity,
                        range: 0.8...5.0,
                        step: 0.05
                    )

                    if runtime.movementMode == .mouseHand && runtime.mouseHandControlStyle == .wholeHand {
                        sliderControl(
                            title: "Index Dip",
                            valueText: String(format: "%.2f", runtime.indexDipThreshold),
                            value: $runtime.indexDipThreshold,
                            range: 0.55...0.82,
                            step: 0.01
                        )
                    } else {
                        sliderControl(
                            title: "Pinch Click",
                            valueText: String(format: "%.2f", runtime.pinchCloseThreshold),
                            value: $runtime.pinchCloseThreshold,
                            range: 0.14...0.36,
                            step: 0.01
                        )
                    }
                }

                Divider().opacity(0.45)

                HStack(spacing: 14) {
                    Toggle("Anchor Orb", isOn: $runtime.showShortcutOverlay)
                    Toggle("👌 Wheel", isOn: $runtime.enableRadialPinch)
                    Toggle("3× Dictate", isOn: $runtime.enableTripleDipDictation)
                    Toggle("Audio", isOn: $runtime.enableClickSound)
                    Toggle("Reticle", isOn: $runtime.showCursorRing)

                    Spacer()

                    Picker("Camera", selection: Binding(
                        get: { runtime.selectedCameraID },
                        set: { runtime.selectCamera($0) }
                    )) {
                        ForEach(runtime.availableCameras) { camera in
                            Text(camera.name).tag(camera.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 158)
                }
                .font(.system(size: 12, weight: .medium))
                .toggleStyle(.checkbox)
            }
            .padding(16)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(AirDesign.hairline, lineWidth: 1)
            )

            // Cursor Style Gallery — pick how the hand cursor looks.
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cursor")
                            .font(.system(size: 13, weight: .semibold))
                        Text("\(runtime.cursorStyle.displayName) · \(runtime.cursorStyle.tagline)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 7) {
                        ForEach(CursorAccent.allCases) { accent in
                            Button {
                                runtime.cursorAccent = accent
                            } label: {
                                Circle()
                                    .fill(accent.color)
                                    .frame(width: 16, height: 16)
                                    .overlay(Circle().strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5))
                                    .padding(2.5)
                                    .overlay(
                                        Circle().strokeBorder(
                                            runtime.cursorAccent == accent ? Color.primary.opacity(0.75) : .clear,
                                            lineWidth: 1.5
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(accent.displayName)
                        }
                    }
                }

                HStack(spacing: 8) {
                    ForEach(CursorStyle.allCases) { style in
                        cursorStyleTile(style)
                    }
                }
                .opacity(runtime.showCursorRing ? 1 : 0.45)

                HStack(spacing: 10) {
                    Text("Trail")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("Trail", selection: $runtime.cursorTrail) {
                        ForEach(CursorTrail.allCases) { trail in
                            Text(trail.displayName).tag(trail)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 360)
                    Spacer()
                    if runtime.cursorStyle == .comet && runtime.cursorTrail == .off {
                        Text("Comet keeps its ribbon")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }

                if !runtime.showCursorRing {
                    Text("Reticle is off — turn it on to see your cursor style.")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(AirDesign.hairline, lineWidth: 1)
            )

            // Monochrome Gesture Reference Strip (clean 4-gesture core)
            if runtime.mouseHandControlStyle == .indexFinger {
                HStack(spacing: 10) {
                    gestureTile(icon: "hand.point.up.left", title: "Index Glide", detail: "Point · Open Pause")
                    gestureTile(icon: "hand.pinch", title: "Thumb Tap", detail: "Side Tap or Pinch")
                    gestureTile(icon: "arrow.up.and.down", title: "Two Fingers", detail: "120 Hz Scroll")
                    gestureTile(icon: "lock.fill", title: "Hold Fist 1s", detail: "Pause · Lock / Wake")
                }
            } else {
                HStack(spacing: 10) {
                    gestureTile(icon: "hand.point.up.left", title: "Index Dip", detail: "Click · 2× · 3× Mic")
                    gestureTile(icon: "arrow.up.and.down", title: "Two Fingers", detail: "120 Hz Scroll")
                    gestureTile(icon: "circle.grid.2x2", title: "Anchor Orb", detail: "Radial Wheel · ⌃⌥R")
                    gestureTile(icon: "lock.fill", title: "Hold Fist 1s", detail: "Pause · Lock / Wake")
                }
            }
        }
    }

    // MARK: - Developer Lab Tab (Milestone 0 Diagnostics & Practice)

    private var labContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Pointer Engine & Practice")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Picker("Mode", selection: $runtime.movementMode) {
                    ForEach(PointerMovementMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                if runtime.movementMode == .mouseHand {
                    Picker("Hand Style", selection: $runtime.mouseHandControlStyle) {
                        ForEach(MouseHandControlStyle.allCases, id: \.self) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 260)
                }

                if runtime.movementMode == .relative || runtime.movementMode == .absolute {
                    Picker("Click", selection: $runtime.clickMode) {
                        ForEach(ClickMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 260)
                }

                TelemetryReader(telemetry: runtime.telemetry) { telemetry in
                HStack(spacing: 16) {
                    metricChip(label: "FPS", value: String(format: "%.1f", telemetry.fps))
                    metricChip(label: "Vision", value: String(format: "%.1f ms", telemetry.inferenceMs))
                    metricChip(label: "State", value: telemetry.gestureStateText)
                    metricChip(
                        label: runtime.movementMode == .mouseHand ? "Idx Dip" : "Pinch",
                        value: telemetry.pinchRatioText
                    )
                    metricChip(label: "Last", value: telemetry.lastActionText)
                    Spacer()
                }
                }

                HStack(spacing: 10) {
                    Button("Click (\(runtime.practiceClicks))") {
                        runtime.practiceClicks += 1
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AirDesign.signal)

                    Text("Double-Click (\(runtime.practiceDoubleClicks))")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                        .onTapGesture(count: 2) {
                            runtime.practiceDoubleClicks += 1
                        }

                    Text("Right-Click (\(runtime.practiceRightClicks))")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                        .contextMenu {
                            Button("Record Right Click") {
                                runtime.practiceRightClicks += 1
                            }
                            Button("Reset Counters") {
                                runtime.practiceClicks = 0
                                runtime.practiceDoubleClicks = 0
                                runtime.practiceRightClicks = 0
                            }
                        }

                    Spacer()

                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(1...60, id: \.self) { row in
                                Text("Scroll Item \(row)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(row.isMultiple(of: 2) ? .secondary : .primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                            }
                        }
                        .padding(4)
                    }
                    .frame(width: 155, height: 60)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(AirDesign.hairline, lineWidth: 1)
                    )
                }
            }
            .padding(14)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(AirDesign.hairline, lineWidth: 1)
            )

            gestureTraceSection
            // Unfinished features stay unreachable even with diagnostics on.
            if FeatureFlags.commandBar {
                commandBarSection
                fnSimulationSection
                aiBenchmarkSection
            }
        }
    }

    private var gestureTraceSection: some View {
        TelemetryReader(telemetry: runtime.telemetry) { telemetry in
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Live Gesture Trace")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Copy") {
                    runtime.copyGestureTrace()
                }
                .controlSize(.small)
                .disabled(telemetry.gestureTraceLog.isEmpty)

                Button("Clear") {
                    telemetry.gestureTraceLog.removeAll()
                }
                .controlSize(.small)
                .disabled(telemetry.gestureTraceLog.isEmpty)
            }

            if telemetry.gestureTraceLog.isEmpty {
                Text("Start tracking to record live gesture transitions and finger ratios.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(telemetry.gestureTraceLog.prefix(8).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AirDesign.hairline, lineWidth: 1)
        )
        }
    }

    @ViewBuilder
    private var calibrationBannerIfNeeded: some View {
        if runtime.calibrationPhase.isActive {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(runtime.calibrationPhase.title)
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("\(Int((runtime.calibrationPhase.progress * 100).rounded()))%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: runtime.calibrationPhase.progress)
                    .tint(AirDesign.signal)
            }
            .padding(12)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        } else if case .failed(let message) = runtime.calibrationPhase {
            HStack {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(AirDesign.signal)
                Spacer()
                Button("Retry") {
                    runtime.startCalibration()
                }
                .controlSize(.small)
            }
            .padding(10)
            .background(AirDesign.signal.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        } else if let profile = runtime.savedCalibration {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(AirDesign.confirm)
                    .font(.caption)
                Text(profile.summaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset") {
                    runtime.resetCalibration()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            .padding(.horizontal, 4)
        }
    }

    private func sliderControl(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
            }
            Slider(value: value, in: range, step: step)
                .tint(AirDesign.signal)
        }
    }

    private func cursorStyleTile(_ style: CursorStyle) -> some View {
        let selected = runtime.cursorStyle == style
        return Button {
            runtime.cursorStyle = style
        } label: {
            VStack(spacing: 6) {
                CursorStylePreview(style: style, accent: runtime.cursorAccent, trail: runtime.cursorTrail)
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
                    .background(AirDesign.stageBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(style.displayName)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium, design: .rounded))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .padding(5)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? runtime.cursorAccent.color.opacity(0.10) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? runtime.cursorAccent.color.opacity(0.85) : AirDesign.hairline, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(style.displayName) — \(style.tagline)")
    }

    private func gestureTile(icon: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
            Text(title)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            Text(detail)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(AirDesign.hairline, lineWidth: 1)
        )
    }

    private var previewActiveZone: ActiveZone {
        if case .step3ComfortPad(_, let liveBounds) = runtime.calibrationPhase, let liveBounds {
            return liveBounds
        }
        return runtime.comfortPadBounds
    }

    private var commandBarSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Command Bar & Dictation")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(commandBar.isVisible ? "Close (Esc)" : "Open (⌃⌥Space)") {
                    runtime.commandBar.toggleNearCursor(hint: runtime.preferredDictationHint())
                }
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                ForEach(runtime.dictationApps) { app in
                    Text("\(app.name)\(app.isRunning ? " · live" : "")")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            app.isRunning ? AirDesign.confirm.opacity(0.16) : Color.primary.opacity(0.06),
                            in: Capsule()
                        )
                }
            }

            Toggle("Briefly activate AirControl on open (fallback)", isOn: $commandBar.activateAppOnOpen)
                .font(.caption)

            if !commandBar.eventLog.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(commandBar.eventLog.prefix(4), id: \.self) { line in
                        Text(line)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AirDesign.hairline, lineWidth: 1)
        )
    }

    private var fnSimulationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Fn Key Simulation")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("Fn Hold (700ms)") {
                    runtime.runFnSimulation(.fnHold)
                }
                Button("Fn Double-Tap") {
                    runtime.runFnSimulation(.fnDoubleTap)
                }
                Button("⌥Space") {
                    runtime.runFnSimulation(.optionSpace)
                }
                Spacer()
                if let countdown = runtime.fnCountdownText {
                    Text(countdown)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AirDesign.signal)
                }
            }
            .controlSize(.small)
            .disabled(!runtime.accessibilityTrusted || runtime.fnCountdownText != nil)

            if !runtime.fnLog.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(runtime.fnLog.prefix(3), id: \.self) { line in
                        Text(line)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AirDesign.hairline, lineWidth: 1)
        )
    }

    private var aiBenchmarkSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("On-Device Foundation Models")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(runtime.aiAvailability.statusDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(runtime.isRunningBenchmark ? "Running…" : "Run Benchmark") {
                    runtime.runAIBenchmark()
                }
                .controlSize(.small)
                .disabled(!runtime.aiAvailability.isAvailable || runtime.isRunningBenchmark)
            }

            if !runtime.benchmarkResults.isEmpty {
                let passed = runtime.benchmarkResults.filter(\.passed).count
                Text("Result: \(passed)/\(runtime.benchmarkResults.count) passed")
                    .font(.caption.weight(.semibold))

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(runtime.benchmarkResults) { res in
                        HStack {
                            Text(res.passed ? "PASS" : "FAIL")
                                .font(.caption2.monospaced().weight(.bold))
                                .foregroundStyle(res.passed ? AirDesign.confirm : AirDesign.signal)
                            Text("\"\(res.utterance)\"")
                                .font(.caption)
                            Spacer()
                            if let cmd = res.planned {
                                Text("\(cmd.action) \(cmd.target)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Text("\(String(format: "%.0f", res.latencyMs))ms")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AirDesign.hairline, lineWidth: 1)
        )
    }

    private func metricChip(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
        }
    }
}
