import CoreGraphics
import Foundation

/// Controls whether Mouse Hand glides with the whole open palm or with a compact index-finger air trackpad.
public enum MouseHandControlStyle: String, CaseIterable, Sendable, Equatable {
    case wholeHand = "Whole Hand"
    case indexFinger = "Index Finger"
}

/// Configuration for "Mouse Hand" mode:
/// - Whole Hand style (`🖐️`): open palm glides · index dip clicks (1×/2×/3× Mic) · `👌` radial wheel · `✌️` scroll · `✊` park/lock
/// - Index Finger style (`☝️`): rest wrist & slide index finger on a compact air trackpad · `🤏` pinch clicks (1×/2×/3× Mic) · `✋` open hand pauses · open `👌` radial wheel · `✌️` scroll · `✊` park/lock
public struct MouseHandConfig: Sendable, Equatable {
    /// Active steering & click style: Whole Hand (`🖐️`) or compact Index Finger trackpad (`☝️`).
    public var controlStyle: MouseHandControlStyle
    /// Reach profile for Whole Hand gliding: `.compact` (default, ~4–5 cm wrist pivots cover full screen)
    /// or `.standard` (medium arm/hand sweeps).
    public var reachProfile: CursorReachProfile
    /// Reach multiplier in `indexFinger` mode so a small ~5 cm finger slide covers the full screen like a trackpad.
    public var indexFingerSpeedBoost: Double
    /// Thumb+index pinch ratio to click in `indexFinger` mode (`🤏` while pointing).
    public var indexPinchCloseThreshold: Double
    /// Hysteresis release ratio for `indexFinger` pinch click.
    public var indexPinchOpenThreshold: Double
    /// `dist(indexTip, wrist) / dist(middleTip, wrist)` below this triggers an index-finger dip.
    public var indexDipThreshold: Double
    /// Hysteresis release threshold (`indexExtension >= indexReleaseThreshold` ends dip).
    public var indexReleaseThreshold: Double
    /// `dist(littleTip, wrist) / dist(ringTip, wrist)` below this triggers a pinky-finger dip.
    public var pinkyDipThreshold: Double
    /// Hysteresis release threshold for pinky dip.
    public var pinkyReleaseThreshold: Double
    public var minDipDuration: TimeInterval
    public var dragHoldDuration: TimeInterval
    public var doubleClickWindow: TimeInterval
    public var dragReleaseConfirmDuration: TimeInterval
    public var sensitivity: Double
    public var scrollSensitivity: Double
    /// `false` (default): intuitive Joystick direction — tilt `✌️` down to scroll down, up to scroll up.
    /// `true`: inverted Trackpad Natural direction — tilt `✌️` up to push content up (scroll down).
    public var naturalScrolling: Bool
    /// Neutral center dead-zone (normalized camera units) around the `✌️` start point where scroll stays paused.
    public var scrollDeadZone: Double
    /// Distance (normalized units) from the `✌️` start point that reaches max cruise scroll speed (~5 cm in air).
    public var scrollMaxRange: Double
    /// Grace window (s) to keep `scrollOrigin` locked across brief 1–3 frame ring/pinky detection flicker.
    public var scrollReleaseGraceDuration: TimeInterval
    /// Confirmation dwell (s) required before entering `✌️` scroll so brief relaxed-finger flicker never steals glide.
    public var scrollEnterConfirmDuration: TimeInterval
    /// Post-click anchor lock window (s) keeping double/triple clicks on the exact same pixel unless hand moves away.
    public var clickChainLockDuration: TimeInterval
    /// Hand travel (distance-normalized units) that immediately breaks out of the post-click anchor lock.
    public var clickChainBreakoutDistance: Double
    /// When enabled, three quick index-finger dips in place emit `.dictationTrigger` (`fn ×2`).
    public var enableTripleDipDictation: Bool
    /// Thumb+index pinch ratio (`👌`) threshold to bloom the Kinetic Radial Wheel anywhere on screen.
    public var radialPinchCloseThreshold: Double
    /// Thumb+index release ratio to commit/close the Kinetic Radial Wheel.
    public var radialPinchOpenThreshold: Double
    /// Hold duration (s) on `👌` pinch before blooming the Radial Wheel.
    public var radialPinchHoldDuration: TimeInterval
    /// Enables summoning the Kinetic Radial Wheel via `👌` thumb+index pinch.
    public var enableRadialPinch: Bool
    /// Optional secondary hold duration (s) on pinky dip for Radial Wheel.
    public var radialHoldDuration: TimeInterval
    public var enableRadialHold: Bool
    /// Hold duration (s) on closed fist (`✊`) to latch Sleep / Locked mode.
    public var fistLockHoldDuration: TimeInterval
    /// Hold duration (s) on closed fist (`✊`) while locked to wake / unlock.
    public var fistUnlockHoldDuration: TimeInterval
    /// Enables latching persistent Lock mode on sustained closed fist.
    public var enableFistLockLatch: Bool
    public var aimAssistStrength: AimAssistStrength
    public var enableAimAssist: Bool {
        get { aimAssistStrength.isEnabled }
        set { aimAssistStrength = newValue ? (aimAssistStrength == .off ? .subtle : aimAssistStrength) : .off }
    }

    public init(
        controlStyle: MouseHandControlStyle = .wholeHand,
        reachProfile: CursorReachProfile = .compact,
        indexFingerSpeedBoost: Double = 2.15,
        indexPinchCloseThreshold: Double = 0.23,
        indexPinchOpenThreshold: Double = 0.31,
        indexDipThreshold: Double = 0.72,
        indexReleaseThreshold: Double = 0.80,
        pinkyDipThreshold: Double = 0.46,
        pinkyReleaseThreshold: Double = 0.58,
        minDipDuration: TimeInterval = 0.045,
        dragHoldDuration: TimeInterval = 0.36,
        doubleClickWindow: TimeInterval = 0.48,
        dragReleaseConfirmDuration: TimeInterval = 0.065,
        sensitivity: Double = 2.45,
        scrollSensitivity: Double = 1.0,
        naturalScrolling: Bool = false,
        scrollDeadZone: Double = 0.025,
        scrollMaxRange: Double = 0.135,
        scrollReleaseGraceDuration: TimeInterval = 0.18,
        scrollEnterConfirmDuration: TimeInterval = 0.08,
        clickChainLockDuration: TimeInterval = 0.26,
        clickChainBreakoutDistance: Double = 0.014,
        enableTripleDipDictation: Bool = true,
        radialPinchCloseThreshold: Double = 0.24,
        radialPinchOpenThreshold: Double = 0.36,
        radialPinchHoldDuration: TimeInterval = 0.18,
        enableRadialPinch: Bool = true,
        radialHoldDuration: TimeInterval = 0.34,
        enableRadialHold: Bool = false,
        fistLockHoldDuration: TimeInterval = 0.90,
        fistUnlockHoldDuration: TimeInterval = 0.80,
        enableFistLockLatch: Bool = true,
        aimAssistStrength: AimAssistStrength = .off
    ) {
        self.controlStyle = controlStyle
        self.reachProfile = reachProfile
        self.indexFingerSpeedBoost = indexFingerSpeedBoost
        self.indexPinchCloseThreshold = indexPinchCloseThreshold
        self.indexPinchOpenThreshold = indexPinchOpenThreshold
        self.indexDipThreshold = indexDipThreshold
        self.indexReleaseThreshold = indexReleaseThreshold
        self.pinkyDipThreshold = pinkyDipThreshold
        self.pinkyReleaseThreshold = pinkyReleaseThreshold
        self.minDipDuration = minDipDuration
        self.dragHoldDuration = dragHoldDuration
        self.doubleClickWindow = doubleClickWindow
        self.dragReleaseConfirmDuration = dragReleaseConfirmDuration
        self.sensitivity = sensitivity
        self.scrollSensitivity = scrollSensitivity
        self.naturalScrolling = naturalScrolling
        self.scrollDeadZone = scrollDeadZone
        self.scrollMaxRange = scrollMaxRange
        self.scrollReleaseGraceDuration = scrollReleaseGraceDuration
        self.scrollEnterConfirmDuration = scrollEnterConfirmDuration
        self.clickChainLockDuration = clickChainLockDuration
        self.clickChainBreakoutDistance = clickChainBreakoutDistance
        self.enableTripleDipDictation = enableTripleDipDictation
        self.radialPinchCloseThreshold = radialPinchCloseThreshold
        self.radialPinchOpenThreshold = radialPinchOpenThreshold
        self.radialPinchHoldDuration = radialPinchHoldDuration
        self.enableRadialPinch = enableRadialPinch
        self.radialHoldDuration = radialHoldDuration
        self.enableRadialHold = enableRadialHold
        self.fistLockHoldDuration = fistLockHoldDuration
        self.fistUnlockHoldDuration = fistUnlockHoldDuration
        self.enableFistLockLatch = enableFistLockLatch
        self.aimAssistStrength = aimAssistStrength
    }
}

/// Live finger-extension diagnostics for UI feedback and testing.
public struct MouseHandMetrics: Sendable, Equatable {
    public let indexExtensionRatio: Double?
    public let pinkyExtensionRatio: Double?
    public let thumbIndexPinchRatio: Double?
    public let thumbSideTapRatio: Double?
    public let isParkedFist: Bool
    public let isScrollPose: Bool
    public let isIndexPointing: Bool
    public let isOpenHand: Bool

    public init(
        indexExtensionRatio: Double?,
        pinkyExtensionRatio: Double?,
        thumbIndexPinchRatio: Double? = nil,
        thumbSideTapRatio: Double? = nil,
        isParkedFist: Bool,
        isScrollPose: Bool = false,
        isIndexPointing: Bool = false,
        isOpenHand: Bool = false
    ) {
        self.indexExtensionRatio = indexExtensionRatio
        self.pinkyExtensionRatio = pinkyExtensionRatio
        self.thumbIndexPinchRatio = thumbIndexPinchRatio
        self.thumbSideTapRatio = thumbSideTapRatio
        self.isParkedFist = isParkedFist
        self.isScrollPose = isScrollPose
        self.isIndexPointing = isIndexPointing
        self.isOpenHand = isOpenHand
    }
}

/// Stabilized open-hand / compact index-finger Air Trackpad with click-chain lock,
/// `👌` pinch Kinetic Radial Wheel, 120 Hz joystick scrolling, and latched fist sleep lock.
public struct MouseHandEngine: Sendable {
    public var config: MouseHandConfig {
        didSet {
            tracker.sensitivity = config.sensitivity
            tracker.reachProfile = config.reachProfile
            aimAssist.config = config.aimAssistStrength.config
            if !config.aimAssistStrength.isEnabled {
                resetAimAssist()
                isAimLocked = false
            }
            if oldValue.controlStyle != config.controlStyle || oldValue.reachProfile != config.reachProfile {
                tracker.liftHand()
                filter.reset()
                aimHistory.removeAll(keepingCapacity: true)
                clickChainAnchor = nil
                lastAnchorTag = nil
                scrollCandidateSince = nil
                thumbSideTapArmed = false
                activeIndexClickKind = nil
                requireOpenLeft = true
                requireOpenRight = true
                requireOpenPinch = true
            }
        }
    }

    public private(set) var lastMetrics = MouseHandMetrics(
        indexExtensionRatio: nil,
        pinkyExtensionRatio: nil,
        thumbIndexPinchRatio: nil,
        isParkedFist: false
    )
    /// True while Aim Assist is actively stabilizing the pointer on or approaching a clickable UI control.
    public private(set) var isAimLocked = false
    /// Sticky effective target currently stabilized by Aim Assist (may persist briefly across AX flicker).
    public private(set) var lockedHighlight: TargetElementHighlight?
    /// Auto-calibrated open-hand resting index ratio (adapts seamlessly to hand tilt and camera angle).
    public private(set) var adaptiveIndexBaseline: Double = 0.90
    /// True when the user latched Sleep / Locked mode via sustained closed fist (ignores open hand until unlocked).
    public private(set) var isLocked = false
    public var aimAssist = AimAssistController()

    /// Effective index-dip threshold adapted to the user's natural resting hand posture.
    public var effectiveIndexDipThreshold: Double {
        let relativeDrop = max(Self.minimumIndexDipDrop, 0.90 - config.indexDipThreshold)
        // Always at least `minimumIndexDipDrop` below the resting finger, however high it rests.
        return min(max(adaptiveIndexBaseline - relativeDrop, 0.48), adaptiveIndexBaseline - Self.minimumIndexDipDrop)
    }

    /// Smallest dip (in index-extension ratio) that can ever click.
    public static let minimumIndexDipDrop = 0.11
    /// Resting index-extension ratios the adaptive baseline learns from.
    public static let restingIndexRange: ClosedRange<Double> = 0.70...1.12

    /// Starts the adaptive resting-finger baseline from a calibrated value, so clicks match
    /// the user's hand immediately instead of after a second or two of adapting.
    public mutating func seedIndexBaseline(_ resting: Double) {
        adaptiveIndexBaseline = min(max(resting, Self.restingIndexRange.lowerBound), Self.restingIndexRange.upperBound)
    }

    /// Effective index-release hysteresis threshold adapted to the user's resting posture.
    public var effectiveIndexReleaseThreshold: Double {
        let span = max(config.indexReleaseThreshold - config.indexDipThreshold, 0.06)
        return min(effectiveIndexDipThreshold + span, adaptiveIndexBaseline - 0.03)
    }

    private enum LeftState {
        case open
        case dipped(startTime: TimeInterval, lockedCursor: CGPoint)
        case dragging(lastPoint: CGPoint, releaseSince: TimeInterval?)
    }

    private enum RightState {
        case open
        case dipped(startTime: TimeInterval, lockedCursor: CGPoint)
        case radialOpen(center: CGPoint)
    }

    private enum RadialPinchState {
        case open
        case pinching(startTime: TimeInterval, center: CGPoint, indexDipped: Bool)
        case wheelOpen(center: CGPoint)
    }

    private enum IndexClickKind {
        case tipPinch
        case thumbSideTap
    }

    private var leftState: LeftState = .open
    private var rightState: RightState = .open
    private var radialPinchState: RadialPinchState = .open
    private var activeIndexClickKind: IndexClickKind?
    private var thumbSideTapArmed = false
    private var requireOpenLeft = true
    private var requireOpenRight = true
    private var requireOpenPinch = true
    private var tracker: RelativeCursorTracker
    // 4-Layer Anti-Wobble Filter: calm 1.35 Hz when still (ignores idle sensor jitter below 0.02/s),
    // clean beta = 14.0 ramp on deliberate motion, plus outlier-gated 3-frame spike rejection.
    private var filter = OneEuroFilter2D(
        minCutoff: 1.35,
        beta: 14.0,
        dCutoff: 1.0,
        deadZone: 0.0,
        derivativeNoiseFloor: 0.02,
        enableMedianSpikeFilter: true
    )
    private var scrollFilter = OneEuroFilter2D(
        minCutoff: 2.4,
        beta: 16.0,
        dCutoff: 1.0,
        deadZone: 0.0,
        derivativeNoiseFloor: 0.04,
        enableMedianSpikeFilter: false
    )
    /// Neutral anchor captured on the first frame of `✌️` so tilting slightly up/down scrolls continuously.
    public private(set) var scrollOrigin: CGPoint?
    /// Continuous target scroll velocity in CoreGraphics pixels/sec for silky 120 Hz integration.
    public private(set) var targetScrollVelocity = CGVector.zero
    private var lastScrollTimestamp: TimeInterval?
    private var scrollLostSince: TimeInterval?
    private var scrollCandidateSince: TimeInterval?

    /// Rolling cursor history (~260 ms) for 115 ms retroactive aim-lock clicks (eliminates pre-dip slip).
    private var aimHistory: [(timestamp: TimeInterval, point: CGPoint)] = []
    /// Post-click anchor lock keeping double/triple clicks on the exact same pixel unless hand deliberately moves away.
    private var clickChainAnchor: (cursor: CGPoint, handAnchor: CGPoint, hardFreezeUntil: TimeInterval, until: TimeInterval)?
    private var lastFrameTimestamp: TimeInterval?
    private var lastSnappedClickTarget: CGPoint?

    /// Forgets Aim Assist's lock and any remembered click target, so a later click can never
    /// jump back to a button from before a drag, the wheel or a pause.
    private mutating func resetAimAssist() {
        aimAssist.reset()
        lastSnappedClickTarget = nil
    }
    private var lastObservedIndexRatio: Double?
    private var lastObservedPinchRatio: Double?
    private var smoothedHandScale: Double?
    private var lastAnchorTag: Int?
    private var fistHoldStart: TimeInterval?
    private var fistHandledLatch = false
    private var currentCursor: CGPoint = .zero
    private var hasSeededCursor = false
    private var lastClickReleaseTime: TimeInterval?
    private var lastClickPoint: CGPoint?
    private var clickChainCount = 0
    private var flashState: (state: CursorVisualState, until: TimeInterval)?

    public init(config: MouseHandConfig = MouseHandConfig()) {
        self.config = config
        self.tracker = RelativeCursorTracker(
            sensitivity: config.sensitivity,
            microDeadZone: 0.0004,
            stillnessRadius: 0.0012,
            reachProfile: config.reachProfile
        )
        self.aimAssist = AimAssistController(config: config.aimAssistStrength.config)
    }

    /// Closes a hand-opened wheel from outside (e.g. Esc), returning the pointer to where it opened.
    /// Returns true if a wheel was open.
    @discardableResult
    public mutating func cancelOpenWheel() -> Bool {
        var cancelled = false
        if case .wheelOpen(let center) = radialPinchState {
            returnPointerFromWheel(center)
            radialPinchState = .open
            requireOpenPinch = true
            cancelled = true
        }
        if case .radialOpen(let center) = rightState {
            returnPointerFromWheel(center)
            rightState = .open
            requireOpenRight = true
            cancelled = true
        }
        if cancelled {
            tracker.liftHand()
            filter.reset()
        }
        return cancelled
    }

    /// Locking ends whatever was in progress first: a held drag is released (so the mouse button
    /// isn't left down while locked), an open wheel is cancelled and scrolling stops.
    @discardableResult
    public mutating func setLocked(_ locked: Bool) -> [GestureEvent] {
        var events: [GestureEvent] = []
        if locked {
            if case .dragging(let lastPoint, _) = leftState {
                events.append(.leftDragEnded(lastPoint))
            }
            if cancelOpenWheel() {
                events.append(.radialMenuCancelled)
            }
            leftState = .open
            rightState = .open
            radialPinchState = .open
            scrollOrigin = nil
            targetScrollVelocity = .zero
        }
        isLocked = locked
        fistHoldStart = nil
        fistHandledLatch = false
        if !locked {
            requireOpenLeft = true
            requireOpenRight = true
            requireOpenPinch = true
        }
        tracker.liftHand()
        filter.reset()
        resetAimAssist()
        isAimLocked = false
        lockedHighlight = nil
        return events
    }

    public mutating func seedCursor(_ point: CGPoint) {
        currentCursor = point
        hasSeededCursor = true
        tracker.reset(cursorPosition: point)
        filter.reset()
        resetAimAssist()
        isAimLocked = false
        lockedHighlight = nil
        aimHistory.removeAll(keepingCapacity: true)
    }

    public mutating func reset(seedCursor: CGPoint? = nil) -> [GestureEvent] {
        var events: [GestureEvent] = []
        lastHandSeenAt = nil
        isBridgingMissingHand = false
        if case .dragging(let lastPoint, _) = leftState {
            events.append(.leftDragEnded(lastPoint))
        }
        if case .radialOpen(let center) = rightState {
            // Modal wheel: a cancel also returns the pointer to where the wheel opened.
            returnPointerFromWheel(center)
            events.append(.radialMenuCancelled)
        }
        if case .wheelOpen(let center) = radialPinchState {
            // Modal wheel: a cancel also returns the pointer to where the wheel opened.
            returnPointerFromWheel(center)
            events.append(.radialMenuCancelled)
        }
        leftState = .open
        rightState = .open
        radialPinchState = .open
        activeIndexClickKind = nil
        thumbSideTapArmed = false
        requireOpenLeft = true
        requireOpenRight = true
        requireOpenPinch = true
        lastClickReleaseTime = nil
        lastClickPoint = nil
        clickChainCount = 0
        flashState = nil
        filter.reset()
        scrollFilter.reset()
        resetAimAssist()
        scrollOrigin = nil
        targetScrollVelocity = .zero
        lastScrollTimestamp = nil
        scrollLostSince = nil
        scrollCandidateSince = nil
        aimHistory.removeAll(keepingCapacity: true)
        clickChainAnchor = nil
        lastFrameTimestamp = nil
        lastSnappedClickTarget = nil
        lastObservedIndexRatio = nil
        lastObservedPinchRatio = nil
        smoothedHandScale = nil
        lastAnchorTag = nil
        fistHoldStart = nil
        fistHandledLatch = false
        isAimLocked = false
        lockedHighlight = nil
        lastMetrics = MouseHandMetrics(
            indexExtensionRatio: nil,
            pinkyExtensionRatio: nil,
            thumbIndexPinchRatio: nil,
            isParkedFist: false,
            isScrollPose: false
        )
        if let seedCursor {
            currentCursor = seedCursor
            hasSeededCursor = true
            tracker.reset(cursorPosition: seedCursor)
        } else {
            tracker.liftHand()
        }
        return events
    }

    /// Processes a single hand frame.
    /// - Parameters:
    ///   - snappedClickTarget: Optional explicit Bubble-Cursor click coordinate override.
    ///   - targetHighlight: Optional nearest clickable UI element from Accessibility for Aim Assist.
    public mutating func process(
        frame: HandFrame?,
        displayBounds: CGRect,
        seedCursor: CGPoint,
        timestamp: TimeInterval,
        speedMultiplier: Double = 1.0,
        snappedClickTarget: CGPoint? = nil,
        targetHighlight: TargetElementHighlight? = nil
    ) -> GestureUpdate {
        let frameDT = lastFrameTimestamp.map { max(timestamp - $0, 1.0 / 240.0) } ?? (1.0 / 30.0)
        lastFrameTimestamp = timestamp

        if !hasSeededCursor {
            currentCursor = seedCursor
            hasSeededCursor = true
            tracker.reset(cursorPosition: seedCursor)
        }

        guard let frame else {
            return missingHand(at: timestamp)
        }

        // Prefer 4-joint rigid palm centroid (50% lower Vision noise), with delta-continuity on fallback.
        let rawAnchor: CGPoint
        let palmTag: Int
        if let rigid = frame.rigidPalmCentroid(minConfidence: 0.35) {
            rawAnchor = rigid
            palmTag = 0
        } else if let fallback = frame.anchorPoint(minConfidence: 0.35) {
            rawAnchor = fallback
            palmTag = 1
        } else {
            return missingHand(at: timestamp)
        }
        lastHandSeenAt = timestamp
        isBridgingMissingHand = false

        let isIndexFingerMode = config.controlStyle == .indexFinger
        let glideAnchor: CGPoint
        let activeAnchorTag: Int
        if isIndexFingerMode, let fingerAnchor = frame.indexFingerTrackpadAnchor(minConfidence: 0.35) {
            glideAnchor = fingerAnchor
            activeAnchorTag = 2
        } else if isIndexFingerMode, let fallbackFinger = frame.indexPointerPoint(minConfidence: 0.35) {
            glideAnchor = fallbackFinger
            activeAnchorTag = 3
        } else if config.reachProfile == .compact, let knuckleBar = frame.knuckleBarCentroid(minConfidence: 0.35) {
            // Compact Wrist-Pivot steering: 3-knuckle rigid bar ignores the stationary rested wrist,
            // capturing ~25% more natural 2D wrist-tilt travel with 3-joint stability.
            glideAnchor = knuckleBar
            activeAnchorTag = 4
        } else {
            glideAnchor = rawAnchor
            activeAnchorTag = palmTag
        }

        // Smooth live palm scale slowly for distance-invariant cursor speed.
        if let rawScale = frame.handScale(minConfidence: 0.35), rawScale > 0.04 {
            smoothedHandScale = smoothedHandScale.map { $0 * 0.90 + rawScale * 0.10 } ?? rawScale
        }

        let wasScrolling = scrollOrigin != nil
        let isLeftPinchActive: Bool = {
            if case .open = leftState { return false }
            return true
        }()
        let metrics = Self.measure(
            frame: frame,
            wasScrolling: wasScrolling,
            controlStyle: config.controlStyle,
            isLeftPinchActive: isLeftPinchActive
        )
        lastMetrics = metrics

        // MARK: 0) Latched Sleep / Locked Mode (completely ignores hand until user holds fist to wake!)
        if isLocked {
            if metrics.isParkedFist {
                fistLostAt = nil
                if fistHandledLatch {
                    return GestureUpdate(cursorPosition: currentCursor, visualState: .locked, progress: 0, events: [])
                }
                let start = fistHoldStart ?? timestamp
                fistHoldStart = start
                let held = timestamp - start
                if held >= config.fistUnlockHoldDuration {
                    isLocked = false
                    fistHandledLatch = true
                    fistHoldStart = nil
                    requireOpenLeft = true
                    requireOpenRight = true
                    requireOpenPinch = true
                    tracker.liftHand()
                    filter.reset()
                    return GestureUpdate(
                        cursorPosition: currentCursor,
                        visualState: .clutched,
                        progress: 0,
                        events: [.lockStateChanged(false)]
                    )
                }
                let prog = min(max((held - 0.12) / max(config.fistUnlockHoldDuration - 0.12, 0.10), 0.0), 1.0)
                return GestureUpdate(cursorPosition: currentCursor, visualState: .locked, progress: prog, events: [])
            } else {
                // A single noisy frame must not throw away the unlock hold (it runs at ~10 fps here).
                if fistFlickerExpired(at: timestamp) {
                    fistHoldStart = nil
                    fistHandledLatch = false
                }
                return GestureUpdate(cursorPosition: currentCursor, visualState: .locked, progress: 0, events: [])
            }
        }

        // MARK: 1) Closed Fist -> Momentary Park/Clutch · Hold >= 0.90 s -> Latch Sleep Lock
        if metrics.isParkedFist {
            fistLostAt = nil
            var events: [GestureEvent] = []
            if case .dragging(let lastPoint, _) = leftState {
                events.append(.leftDragEnded(lastPoint))
            }
            if case .radialOpen(let center) = rightState {
                // Modal wheel: a cancel also returns the pointer to where the wheel opened.
                returnPointerFromWheel(center)
                events.append(.radialMenuCancelled)
            }
            if case .wheelOpen(let center) = radialPinchState {
                // Modal wheel: a cancel also returns the pointer to where the wheel opened.
                returnPointerFromWheel(center)
                events.append(.radialMenuCancelled)
            }
            leftState = .open
            rightState = .open
            radialPinchState = .open
            activeIndexClickKind = nil
            thumbSideTapArmed = false
            requireOpenLeft = true
            requireOpenRight = true
            requireOpenPinch = true
            tracker.liftHand()
            filter.reset()
            scrollFilter.reset()
            resetAimAssist()
            scrollOrigin = nil
            targetScrollVelocity = .zero
            lastScrollTimestamp = nil
            scrollLostSince = nil
            scrollCandidateSince = nil
            aimHistory.removeAll(keepingCapacity: true)
            clickChainAnchor = nil
            lastSnappedClickTarget = nil
            lastObservedIndexRatio = nil
            isAimLocked = false
            lockedHighlight = nil

            var lockProgress = 0.0
            if config.enableFistLockLatch && !fistHandledLatch {
                let start = fistHoldStart ?? timestamp
                fistHoldStart = start
                let held = timestamp - start
                if held >= config.fistLockHoldDuration {
                    isLocked = true
                    fistHandledLatch = true
                    fistHoldStart = nil
                    events.append(.lockStateChanged(true))
                    return GestureUpdate(cursorPosition: currentCursor, visualState: .locked, progress: 1.0, events: events)
                }
                if held > 0.22 {
                    lockProgress = min(max((held - 0.22) / max(config.fistLockHoldDuration - 0.22, 0.10), 0.0), 1.0)
                }
            }
            return GestureUpdate(cursorPosition: currentCursor, visualState: .clutched, progress: lockProgress, events: events)
        } else if fistFlickerExpired(at: timestamp) {
            fistHoldStart = nil
            fistHandledLatch = false
        }

        let isRadialWheelOpen: Bool = {
            if case .radialOpen = rightState { return true }
            if case .wheelOpen = radialPinchState { return true }
            return false
        }()

        // MARK: 2) Two-finger Peace Sign (✌️) -> 120 Hz Virtual Joystick Scroll
        // Require `scrollEnterConfirmDuration` (~80 ms) of steady ✌️ pose before entering scroll so
        // brief relaxed-finger flicker or hand transitions never randomly lock the cursor or scroll!
        let scrollStillActive: Bool
        if isRadialWheelOpen {
            scrollCandidateSince = nil
            scrollStillActive = false
        } else if metrics.isScrollPose {
            scrollLostSince = nil
            if wasScrolling || config.scrollEnterConfirmDuration <= 0 {
                scrollCandidateSince = nil
                scrollStillActive = true
            } else {
                let start = scrollCandidateSince ?? timestamp
                scrollCandidateSince = start
                scrollStillActive = (timestamp - start) >= config.scrollEnterConfirmDuration
            }
        } else if wasScrolling {
            scrollCandidateSince = nil
            let lostStart = scrollLostSince ?? timestamp
            scrollLostSince = lostStart
            let clearlyOpenedPalm = (metrics.pinkyExtensionRatio ?? 0.0) >= config.pinkyReleaseThreshold
                && (metrics.indexExtensionRatio ?? 0.0) >= effectiveIndexReleaseThreshold
            scrollStillActive = !clearlyOpenedPalm && (timestamp - lostStart < config.scrollReleaseGraceDuration)
        } else {
            scrollCandidateSince = nil
            scrollStillActive = false
        }

        if scrollStillActive {
            var events: [GestureEvent] = []
            if case .dragging(let lastPoint, _) = leftState {
                events.append(.leftDragEnded(lastPoint))
            }
            leftState = .open
            rightState = .open
            radialPinchState = .open
            requireOpenLeft = true
            requireOpenRight = true
            requireOpenPinch = true
            tracker.liftHand()
            filter.reset()
            resetAimAssist()
            aimHistory.removeAll(keepingCapacity: true)
            clickChainAnchor = nil
            lastSnappedClickTarget = nil
            lastObservedIndexRatio = nil
            isAimLocked = false
            lockedHighlight = nil

            let smoothed = scrollFilter.filter(point: rawAnchor, timestamp: timestamp)
            var scrollIntensity = 0.0
            var nextVelocity = CGVector.zero

            if let origin = scrollOrigin, let prevT = lastScrollTimestamp {
                let distanceScale = smoothedHandScale.map { min(max(0.20 / max($0, 0.05), 0.65), 1.65) } ?? 1.0
                let rawMag = hypot((rawAnchor.x - origin.x) * distanceScale, (rawAnchor.y - origin.y) * distanceScale)
                let offsetX = (smoothed.x - origin.x) * distanceScale
                let offsetY = (smoothed.y - origin.y) * distanceScale
                let mag = hypot(offsetX, offsetY)

                if rawMag > config.scrollDeadZone && mag > config.scrollDeadZone {
                    let dt = min(max(timestamp - prevT, 1.0 / 240.0), 0.1)
                    let effective = min((mag - config.scrollDeadZone) / max(config.scrollMaxRange, 0.02), 1.0)
                    scrollIntensity = effective

                    let speedPxPerSec = (190.0 + 1950.0 * effective * effective) * config.scrollSensitivity
                    let dirX: Double
                    let dirY: Double
                    if abs(offsetY) >= abs(offsetX) * 1.6 {
                        dirX = 0
                        dirY = offsetY >= 0 ? 1.0 : -1.0
                    } else if abs(offsetX) >= abs(offsetY) * 1.6 {
                        dirX = offsetX >= 0 ? 1.0 : -1.0
                        dirY = 0
                    } else {
                        dirX = offsetX / mag
                        dirY = offsetY / mag
                    }

                    let directionSign = config.naturalScrolling ? 1.0 : -1.0
                    let vx = dirX * speedPxPerSec * directionSign
                    let vy = dirY * speedPxPerSec * directionSign
                    nextVelocity = CGVector(dx: vx, dy: vy)

                    let pixelX = vx * dt
                    let pixelY = vy * dt
                    if abs(pixelX) >= 0.4 || abs(pixelY) >= 0.4 {
                        events.append(.scroll(deltaX: pixelX, deltaY: pixelY))
                    }
                }
            } else {
                scrollOrigin = smoothed
            }
            targetScrollVelocity = nextVelocity
            lastScrollTimestamp = timestamp
            return GestureUpdate(cursorPosition: currentCursor, visualState: .scrolling, progress: scrollIntensity, events: events)
        }

        if scrollOrigin != nil {
            scrollFilter.reset()
            scrollOrigin = nil
            targetScrollVelocity = .zero
            lastScrollTimestamp = nil
            scrollLostSince = nil
        }

        // MARK: 3) 👌 Thumb+Index Pinch -> Kinetic Radial Wheel (anywhere on screen, zero tendon strain!)
        // Requires a tight intentional thumb+index touch (`<= 0.24`) with front-facing palm width (`>= 0.14`)
        // held for `~0.18 s` so ordinary index-dip clicks never get swallowed.
        let canEnterRadialPinch = (!isIndexFingerMode || metrics.isOpenHand) && (frame.palmWidthRatio(minConfidence: 0.35) ?? 0.0) >= 0.14
        if let pinchRatio = metrics.thumbIndexPinchRatio, pinchRatio >= config.radialPinchOpenThreshold {
            requireOpenPinch = false
        }

        var events: [GestureEvent] = []
        var visualState: CursorVisualState = .tracking
        var progress = 0.0

        if config.enableRadialPinch, case .open = leftState, case .open = rightState {
            switch radialPinchState {
            case .open:
                if !requireOpenPinch,
                   canEnterRadialPinch,
                   let pinch = metrics.thumbIndexPinchRatio,
                   pinch <= config.radialPinchCloseThreshold {
                    let center = retroactiveAimPoint(at: timestamp)
                    let indexDipped = !isIndexFingerMode && (metrics.indexExtensionRatio ?? 1.0) <= effectiveIndexDipThreshold
                    radialPinchState = .pinching(startTime: timestamp, center: center, indexDipped: indexDipped)
                    currentCursor = center
                    clickChainAnchor = nil
                    tracker.syncCursorPosition(center)
                    tracker.liftHand()
                    filter.reset()
                    resetAimAssist()
                    isAimLocked = false
                    lockedHighlight = nil
                    return GestureUpdate(
                        cursorPosition: currentCursor,
                        visualState: indexDipped ? .leftPinched : .pinchApproaching,
                        progress: 0.35,
                        events: []
                    )
                }

            case .pinching(let startTime, let center, let dippedAtEntry):
                // The index may cross the dip threshold a frame after the thumb touches it.
                let indexDipped = dippedAtEntry
                    || (!isIndexFingerMode && (metrics.indexExtensionRatio ?? 1.0) <= effectiveIndexDipThreshold)
                if indexDipped != dippedAtEntry {
                    radialPinchState = .pinching(startTime: startTime, center: center, indexDipped: true)
                }
                let held = timestamp - startTime
                let pinchReleased = (metrics.thumbIndexPinchRatio != nil) && (metrics.thumbIndexPinchRatio! >= config.radialPinchOpenThreshold)
                let indexLifted = indexDipped && !isIndexFingerMode
                    && (metrics.indexExtensionRatio ?? 0.0) >= effectiveIndexReleaseThreshold
                if pinchReleased || indexLifted {
                    radialPinchState = .open
                    if !pinchReleased {
                        // Index lifted while the thumb is still near it: the thumb must open before
                        // another 👌 counts, or the wheel would bloom right after this click.
                        requireOpenPinch = true
                    }
                    if indexDipped {
                        // Quick 👌 tap released before the wheel bloomed: the index dipped, so the user meant
                        // a click. Hand off to the normal dip-release path (click / double-click / 3× dictate).
                        leftState = .dipped(startTime: startTime, lockedCursor: center)
                        currentCursor = center
                    } else {
                        requireOpenLeft = true
                        tracker.liftHand()
                        filter.reset()
                        return GestureUpdate(cursorPosition: center, visualState: .tracking, progress: 0, events: [])
                    }
                } else if held >= config.radialPinchHoldDuration {
                    let smoothed = filter.filter(point: rawAnchor, timestamp: timestamp)
                    tracker.reachProfile = .standard
                    tracker.sensitivity = config.sensitivity * 0.85
                    tracker.reset(cursorPosition: center)
                    _ = tracker.update(
                        normalizedAnchor: smoothed,
                        timestamp: timestamp,
                        displayBounds: displayBounds,
                        seedCursor: center,
                        handScale: smoothedHandScale
                    )
                    radialPinchState = .wheelOpen(center: center)
                    currentCursor = center
                    return GestureUpdate(
                        cursorPosition: center,
                        visualState: .radialMenu,
                        progress: 1.0,
                        events: [.radialMenuOpened(center)]
                    )
                } else {
                    currentCursor = center
                    let p = min(max(held / max(config.radialPinchHoldDuration, 0.01), 0.30), 0.95)
                    let stillClickWindow = indexDipped && held < config.radialPinchHoldDuration * 0.5
                    return GestureUpdate(
                        cursorPosition: center,
                        visualState: stillClickWindow ? .leftPinched : .pinchApproaching,
                        progress: p,
                        events: []
                    )
                }

            case .wheelOpen(let center):
                let opened = (metrics.thumbIndexPinchRatio != nil) && (metrics.thumbIndexPinchRatio! >= config.radialPinchOpenThreshold)
                if opened {
                    let commitPoint = currentCursor
                    radialPinchState = .open
                    requireOpenLeft = true
                    // The wheel is modal: the pointer goes back to where it was opened instead of
                    // jumping to wherever the hand aimed at a slice.
                    returnPointerFromWheel(center)
                    tracker.liftHand()
                    filter.reset()
                    return GestureUpdate(
                        cursorPosition: currentCursor,
                        visualState: .tracking,
                        progress: 0,
                        events: [.radialMenuCommitted(commitPoint)]
                    )
                } else {
                    tracker.reachProfile = .standard
                    tracker.sensitivity = config.sensitivity * 0.85
                    let smoothed = filter.filter(point: rawAnchor, timestamp: timestamp)
                    let nextCursor = tracker.update(
                        normalizedAnchor: smoothed,
                        timestamp: timestamp,
                        displayBounds: displayBounds,
                        seedCursor: currentCursor,
                        handScale: smoothedHandScale
                    )
                    let dx = nextCursor.x - center.x
                    let dy = nextCursor.y - center.y
                    let maxR: CGFloat = 132
                    let dist = hypot(dx, dy)
                    if dist > maxR {
                        let scale = maxR / dist
                        currentCursor = CGPoint(x: center.x + dx * scale, y: center.y + dy * scale)
                    } else {
                        currentCursor = nextCursor
                    }
                    tracker.syncCursorPosition(currentCursor)
                    return GestureUpdate(
                        cursorPosition: currentCursor,
                        visualState: .radialMenu,
                        progress: 1.0,
                        events: [.radialMenuMoved(currentCursor)]
                    )
                }
            }
        }

        // Pre-dip / pre-pinch velocity calculation BEFORE updating `lastObserved*`.
        let prevIdxRatio = lastObservedIndexRatio
        let indexDropVelocity: Double = {
            guard let curr = metrics.indexExtensionRatio, let prev = prevIdxRatio else { return 0 }
            return (curr - prev) / frameDT
        }()
        let prevPinchRatio = lastObservedPinchRatio
        let pinchCloseVelocity: Double = {
            guard let curr = metrics.thumbIndexPinchRatio, let prev = prevPinchRatio else { return 0 }
            return (curr - prev) / frameDT
        }()
        lastObservedPinchRatio = metrics.thumbIndexPinchRatio

        // Only suppress index-dip when thumb & index are actually touching (`<= radialPinchCloseThreshold`),
        // never on loose proximity, so normal index-dip clicks are never swallowed.
        let isNearThumbPinch = !isIndexFingerMode
            && config.enableRadialPinch
            && !requireOpenPinch
            && canEnterRadialPinch
            && (metrics.thumbIndexPinchRatio != nil)
            && (metrics.thumbIndexPinchRatio! <= config.radialPinchCloseThreshold)

        if !isIndexFingerMode, case .open = leftState, case .open = rightState, !isNearThumbPinch,
           let idxRatio = metrics.indexExtensionRatio,
           Self.restingIndexRange.contains(idxRatio) {
            let delta = prevIdxRatio.map { abs(idxRatio - $0) } ?? 0
            if delta <= 0.035 {
                adaptiveIndexBaseline = adaptiveIndexBaseline * 0.96 + idxRatio * 0.04
            }
        }
        lastObservedIndexRatio = metrics.indexExtensionRatio

        let dipThreshold = effectiveIndexDipThreshold
        let releaseThreshold = effectiveIndexReleaseThreshold

        if isIndexFingerMode {
            if let side = metrics.thumbSideTapRatio, side >= 0.36, !metrics.isOpenHand {
                thumbSideTapArmed = true
            }
            if let pinch = metrics.thumbIndexPinchRatio, pinch >= config.indexPinchOpenThreshold {
                requireOpenLeft = false
            } else if let side = metrics.thumbSideTapRatio, side >= 0.32 {
                requireOpenLeft = false
            } else if metrics.thumbIndexPinchRatio == nil && metrics.isIndexPointing {
                requireOpenLeft = false
            }
        } else if let idxRatio = metrics.indexExtensionRatio, idxRatio >= releaseThreshold {
            requireOpenLeft = false
        }
        if let pinkyRatio = metrics.pinkyExtensionRatio, pinkyRatio >= config.pinkyReleaseThreshold {
            requireOpenRight = false
        }
        if isIndexFingerMode && !metrics.isOpenHand {
            // Pointing (☝️): re-arm, so a pinky that unfolds late while opening the hand isn't
            // mistaken for a deliberate pinky dip (phantom right-click).
            requireOpenRight = true
        }

        let isRightDipActive: Bool = {
            switch rightState {
            case .dipped, .radialOpen: return true
            case .open: return false
            }
        }()
        let isRightEnteringDip: Bool = {
            guard case .open = leftState, !requireOpenRight else { return false }
            let indexUp = (metrics.indexExtensionRatio ?? 0.0) >= releaseThreshold
            guard indexUp, let pinky = metrics.pinkyExtensionRatio else { return false }
            return pinky <= config.pinkyDipThreshold
        }()

        // Pre-dip / pre-pinch brake: freeze pointer ONLY when actively plunging/closing fast to click,
        // NEVER when the thumb is merely resting passively near the index finger in 2D camera projection!
        let palmWidthOK = (frame.palmWidthRatio(minConfidence: 0.35) ?? 0.0) >= 0.14
        let isIndexPlunging: Bool = {
            guard !isIndexFingerMode, !requireOpenLeft, !isNearThumbPinch, let idxRatio = metrics.indexExtensionRatio else { return false }
            return indexDropVelocity < -1.8 && idxRatio < dipThreshold + 0.03
        }()
        let isIndexFingerTipPinchTrigger: Bool = {
            guard isIndexFingerMode, palmWidthOK, !requireOpenLeft, !metrics.isOpenHand,
                  let pinch = metrics.thumbIndexPinchRatio else { return false }
            return pinch <= config.indexPinchCloseThreshold
        }()
        let isIndexFingerSideTapTrigger: Bool = {
            guard isIndexFingerMode, palmWidthOK, !requireOpenLeft, !metrics.isOpenHand, thumbSideTapArmed,
                  let side = metrics.thumbSideTapRatio else { return false }
            return side <= 0.22
        }()
        let isIndexFingerPinchTrigger = isIndexFingerTipPinchTrigger || isIndexFingerSideTapTrigger
        let isIndexFingerPinchApproach: Bool = {
            guard isIndexFingerMode, palmWidthOK, !requireOpenLeft, !metrics.isOpenHand,
                  let pinch = metrics.thumbIndexPinchRatio else { return false }
            return pinchCloseVelocity < -1.4 && pinch <= config.indexPinchCloseThreshold + 0.05
        }()
        let isWholeHandDipTrigger: Bool = {
            guard !isIndexFingerMode, !requireOpenLeft, !isNearThumbPinch,
                  let idxRatio = metrics.indexExtensionRatio else { return false }
            return idxRatio <= dipThreshold
        }()

        // Delta-continuity guard when switching between fingertip and palm anchors (never causes a 1-frame jump).
        if let prevTag = lastAnchorTag, prevTag != activeAnchorTag {
            tracker.liftHand()
            filter.reset()
        }
        lastAnchorTag = activeAnchorTag

        let glideSpeedMultiplier = speedMultiplier * (isIndexFingerMode ? config.indexFingerSpeedBoost : 1.0)

        // MARK: 4) Left Click / Double Click / 3× Dictate / Hold-to-Drag + Cursor Glide
        switch leftState {
        case .open:
            if isRadialWheelOpen {
                visualState = .radialMenu
            } else if isRightDipActive || isRightEnteringDip {
                tracker.liftHand()
                filter.reset()
                visualState = .rightPinched
            } else if isWholeHandDipTrigger || isIndexFingerPinchTrigger {
                // Click-chain lock: if within an active click-chain anchor, keep clicking the EXACT same pixel!
                let clickTarget: CGPoint
                if let chain = clickChainAnchor, timestamp <= chain.until {
                    clickTarget = chain.cursor
                } else {
                    let aimPoint = retroactiveAimPoint(at: timestamp)
                    let resolvedSnap = snappedClickTarget ?? lastSnappedClickTarget
                    clickTarget = resolvedSnap ?? aimPoint
                }
                leftState = .dipped(startTime: timestamp, lockedCursor: clickTarget)
                if isIndexFingerMode {
                    activeIndexClickKind = isIndexFingerSideTapTrigger ? .thumbSideTap : .tipPinch
                } else {
                    activeIndexClickKind = nil
                }
                currentCursor = clickTarget
                tracker.syncCursorPosition(clickTarget)
                tracker.liftHand()
                filter.reset()
                visualState = .leftPinched
                progress = 0.45
            } else if isIndexPlunging || isIndexFingerPinchApproach {
                // Finger is actively plunging or pinching toward click -> brake immediately so aim stays nailed!
                tracker.liftHand()
                filter.reset()
                visualState = .pinchApproaching
                if isIndexFingerMode, let pinch = metrics.thumbIndexPinchRatio {
                    let span = max(config.indexPinchOpenThreshold - config.indexPinchCloseThreshold, 0.01)
                    progress = min(max((config.indexPinchOpenThreshold - pinch) / span * 0.35, 0.08), 0.35)
                } else {
                    progress = 0.25
                }
            } else if isIndexFingerMode && !metrics.isIndexPointing {
                // Open hand (✋) or relaxed non-pointing pose in Index Finger mode pauses cursor like lifting off a trackpad!
                tracker.liftHand()
                filter.reset()
                resetAimAssist()
                isAimLocked = false
                lockedHighlight = nil
                visualState = .clutched
            } else if let chain = clickChainAnchor, timestamp < chain.until {
                // Phase 1 (first 95ms): unconditional rebound freeze absorbs recoil on click release.
                // Phase 2 (95..360ms): breakout-aware click-chain anchor holds dead-still for 2×/3× taps unless
                // the user deliberately glides away.
                let distScale = smoothedHandScale.map { min(max(0.20 / max($0, 0.05), 0.55), 1.85) } ?? 1.0
                let handTravel = hypot(
                    (glideAnchor.x - chain.handAnchor.x) * distScale,
                    (glideAnchor.y - chain.handAnchor.y) * distScale
                )
                if timestamp < chain.hardFreezeUntil || handTravel < config.clickChainBreakoutDistance {
                    currentCursor = chain.cursor
                    tracker.syncCursorPosition(chain.cursor)
                    tracker.liftHand()
                    filter.reset()
                    visualState = .tracking
                } else {
                    // User deliberately glided away -> break out immediately and track smoothly!
                    clickChainAnchor = nil
                    advanceOpenPalmCursor(
                        rawAnchor: glideAnchor,
                        timestamp: timestamp,
                        frameDT: frameDT,
                        displayBounds: displayBounds,
                        speedMultiplier: glideSpeedMultiplier,
                        targetHighlight: targetHighlight
                    )
                    visualState = .tracking
                }
            } else {
                clickChainAnchor = nil
                advanceOpenPalmCursor(
                    rawAnchor: glideAnchor,
                    timestamp: timestamp,
                    frameDT: frameDT,
                    displayBounds: displayBounds,
                    speedMultiplier: glideSpeedMultiplier,
                    targetHighlight: targetHighlight
                )
                visualState = .tracking
            }

        case .dipped(let startTime, let lockedCursor):
            let held = timestamp - startTime
            let lifted: Bool = {
                if isIndexFingerMode {
                    if metrics.isOpenHand { return true }
                    if activeIndexClickKind == .thumbSideTap {
                        return (metrics.thumbSideTapRatio != nil) && (metrics.thumbSideTapRatio! >= 0.30)
                    }
                    return (metrics.thumbIndexPinchRatio != nil) && (metrics.thumbIndexPinchRatio! >= config.indexPinchOpenThreshold)
                }
                return (metrics.indexExtensionRatio != nil) && (metrics.indexExtensionRatio! >= releaseThreshold)
            }()

            if lifted {
                currentCursor = lockedCursor
                tracker.syncCursorPosition(lockedCursor)
                if held >= config.minDipDuration {
                    let withinChain: Bool
                    if let prevTime = lastClickReleaseTime,
                       let prevPt = lastClickPoint,
                       timestamp - prevTime <= config.doubleClickWindow,
                       hypot(lockedCursor.x - prevPt.x, lockedCursor.y - prevPt.y) <= 52.0 {
                        withinChain = true
                    } else {
                        withinChain = false
                    }

                    let nextCount = withinChain ? (clickChainCount + 1) : 1

                    if nextCount >= 3 && config.enableTripleDipDictation {
                        events.append(.dictationTrigger)
                        lastClickReleaseTime = nil
                        lastClickPoint = nil
                        clickChainCount = 0
                        flashState = (.dictating, timestamp + 0.45)
                        visualState = .dictating
                    } else if nextCount == 2 {
                        events.append(.leftDoubleClick(lockedCursor))
                        if config.enableTripleDipDictation {
                            lastClickReleaseTime = timestamp
                            lastClickPoint = lockedCursor
                            clickChainCount = 2
                        } else {
                            lastClickReleaseTime = nil
                            lastClickPoint = nil
                            clickChainCount = 0
                        }
                        flashState = (.doubleClicked, timestamp + 0.25)
                        visualState = .doubleClicked
                    } else {
                        events.append(.leftClick(lockedCursor))
                        lastClickReleaseTime = timestamp
                        lastClickPoint = lockedCursor
                        clickChainCount = 1
                        flashState = (.leftClicked, timestamp + 0.20)
                        visualState = .leftClicked
                    }
                    // Nail cursor at `lockedCursor` across the click-chain window (breaks out if hand moves away).
                    clickChainAnchor = (
                        cursor: lockedCursor,
                        handAnchor: glideAnchor,
                        hardFreezeUntil: timestamp + 0.065,
                        until: timestamp + config.clickChainLockDuration
                    )
                } else {
                    visualState = .tracking
                }
                leftState = .open
                activeIndexClickKind = nil
                tracker.liftHand()
                filter.reset()
            } else if held >= config.dragHoldDuration {
                let smoothed = filter.filter(point: rawAnchor, timestamp: timestamp)
                tracker.sensitivity = config.sensitivity
                tracker.reachProfile = config.reachProfile
                tracker.reset(cursorPosition: lockedCursor)
                _ = tracker.update(
                    normalizedAnchor: smoothed,
                    timestamp: timestamp,
                    displayBounds: displayBounds,
                    seedCursor: lockedCursor,
                    handScale: smoothedHandScale
                )
                resetAimAssist()
                isAimLocked = false
                lockedHighlight = nil
                clickChainAnchor = nil
                leftState = .dragging(lastPoint: lockedCursor, releaseSince: nil)
                events.append(.leftDragBegan(lockedCursor))
                currentCursor = lockedCursor
                visualState = .dragging
                progress = 1.0
            } else {
                currentCursor = lockedCursor
                visualState = .leftPinched
                progress = min(max(held / max(config.dragHoldDuration, 0.01), 0.35), 0.95)
            }

        case .dragging(let lastPoint, let releaseSince):
            let looksLifted: Bool = {
                if isIndexFingerMode {
                    if metrics.isOpenHand { return true }
                    if activeIndexClickKind == .thumbSideTap {
                        return (metrics.thumbSideTapRatio != nil) && (metrics.thumbSideTapRatio! >= 0.30)
                    }
                    return (metrics.thumbIndexPinchRatio != nil) && (metrics.thumbIndexPinchRatio! >= config.indexPinchOpenThreshold)
                }
                return (metrics.indexExtensionRatio != nil) && (metrics.indexExtensionRatio! >= releaseThreshold)
            }()
            if looksLifted {
                let start = releaseSince ?? timestamp
                if timestamp - start >= config.dragReleaseConfirmDuration {
                    events.append(.leftDragEnded(currentCursor))
                    leftState = .open
                    activeIndexClickKind = nil
                    lastClickReleaseTime = nil
                    lastClickPoint = nil
                    clickChainCount = 0
                    tracker.liftHand()
                    filter.reset()
                    visualState = .tracking
                } else {
                    leftState = .dragging(lastPoint: lastPoint, releaseSince: start)
                    visualState = .dragging
                    progress = 1.0
                }
            } else {
                tracker.sensitivity = config.sensitivity
                tracker.reachProfile = config.reachProfile
                let smoothed = filter.filter(point: rawAnchor, timestamp: timestamp)
                let nextCursor = tracker.update(
                    normalizedAnchor: smoothed,
                    timestamp: timestamp,
                    displayBounds: displayBounds,
                    seedCursor: currentCursor,
                    handScale: smoothedHandScale
                )
                currentCursor = nextCursor
                leftState = .dragging(lastPoint: nextCursor, releaseSince: nil)
                if hypot(nextCursor.x - lastPoint.x, nextCursor.y - lastPoint.y) >= 0.5 {
                    events.append(.leftDragMoved(nextCursor))
                }
                visualState = .dragging
                progress = 1.0
            }
        }

        // MARK: 5) Pinky-finger dip -> Quick tap = Right Click · Hold >= 0.38 s = Kinetic Radial Wheel
        if case .open = leftState {
            let indexClearlyUp = (metrics.indexExtensionRatio ?? 0.0) >= releaseThreshold
            switch rightState {
            case .open:
                if !requireOpenRight, indexClearlyUp, let pinky = metrics.pinkyExtensionRatio, pinky <= config.pinkyDipThreshold {
                    let aimPoint = retroactiveAimPoint(at: timestamp)
                    let resolvedSnap = snappedClickTarget ?? lastSnappedClickTarget
                    let clickTarget = resolvedSnap ?? aimPoint
                    rightState = .dipped(startTime: timestamp, lockedCursor: clickTarget)
                    currentCursor = clickTarget
                    clickChainAnchor = nil
                    tracker.syncCursorPosition(clickTarget)
                    tracker.liftHand()
                    filter.reset()
                    visualState = .rightPinched
                    progress = 0.25
                }
            case .dipped(let startTime, let lockedCursor):
                let held = timestamp - startTime
                let lifted = (metrics.pinkyExtensionRatio != nil) && (metrics.pinkyExtensionRatio! >= config.pinkyReleaseThreshold)
                // The pinky can't be read any more (ring curled back into pointing ☝️), or the hand
                // left the open pose in Index Finger mode: drop the pinky hold instead of freezing the
                // pointer until the whole hand opens again.
                let pinkyUnreadable = metrics.pinkyExtensionRatio == nil || (isIndexFingerMode && !metrics.isOpenHand)
                if pinkyUnreadable {
                    rightDipUnreadableSince = rightDipUnreadableSince ?? timestamp
                } else {
                    rightDipUnreadableSince = nil
                }
                let abandoned = pinkyUnreadable && timestamp - (rightDipUnreadableSince ?? timestamp) > 0.15
                if abandoned {
                    rightState = .open
                    rightDipUnreadableSince = nil
                    requireOpenRight = true
                } else if lifted {
                    if held >= config.minDipDuration {
                        events.append(.rightClick(lockedCursor))
                        flashState = (.rightClicked, timestamp + 0.22)
                        visualState = .rightClicked
                        clickChainAnchor = (
                            cursor: lockedCursor,
                            handAnchor: glideAnchor,
                            hardFreezeUntil: timestamp + 0.065,
                            until: timestamp + config.clickChainLockDuration
                        )
                    }
                    rightState = .open
                } else if config.enableRadialHold && held >= config.radialHoldDuration {
                    let smoothed = filter.filter(point: rawAnchor, timestamp: timestamp)
                    tracker.sensitivity = config.sensitivity * 0.85
                    tracker.reset(cursorPosition: lockedCursor)
                    _ = tracker.update(
                        normalizedAnchor: smoothed,
                        timestamp: timestamp,
                        displayBounds: displayBounds,
                        seedCursor: lockedCursor,
                        handScale: smoothedHandScale
                    )
                    resetAimAssist()
                    isAimLocked = false
                    lockedHighlight = nil
                    rightState = .radialOpen(center: lockedCursor)
                    currentCursor = lockedCursor
                    events.append(.radialMenuOpened(lockedCursor))
                    visualState = .radialMenu
                    progress = 1.0
                } else {
                    currentCursor = lockedCursor
                    visualState = .rightPinched
                    progress = min(max(held / max(config.radialHoldDuration, 0.01), 0.25), 0.95)
                }
            case .radialOpen(let center):
                let lifted = (metrics.pinkyExtensionRatio != nil) && (metrics.pinkyExtensionRatio! >= config.pinkyReleaseThreshold)
                if lifted {
                    events.append(.radialMenuCommitted(currentCursor))
                    // Modal wheel: return the pointer to where the wheel was opened.
                    returnPointerFromWheel(center)
                    rightState = .open
                    clickChainAnchor = (
                        cursor: currentCursor,
                        handAnchor: glideAnchor,
                        hardFreezeUntil: timestamp + 0.065,
                        until: timestamp + 0.14
                    )
                    tracker.liftHand()
                    filter.reset()
                    visualState = .tracking
                } else {
                    tracker.reachProfile = .standard
                    tracker.sensitivity = config.sensitivity * 0.85
                    let smoothed = filter.filter(point: rawAnchor, timestamp: timestamp)
                    let nextCursor = tracker.update(
                        normalizedAnchor: smoothed,
                        timestamp: timestamp,
                        displayBounds: displayBounds,
                        seedCursor: currentCursor,
                        handScale: smoothedHandScale
                    )
                    let dx = nextCursor.x - center.x
                    let dy = nextCursor.y - center.y
                    let maxR: CGFloat = 132
                    let dist = hypot(dx, dy)
                    if dist > maxR {
                        let scale = maxR / dist
                        currentCursor = CGPoint(x: center.x + dx * scale, y: center.y + dy * scale)
                    } else {
                        currentCursor = nextCursor
                    }
                    tracker.syncCursorPosition(currentCursor)
                    events.append(.radialMenuMoved(currentCursor))
                    visualState = .radialMenu
                    progress = 1.0
                }
            }
        } else {
            if case .radialOpen(let center) = rightState {
                // Modal wheel: a cancel also returns the pointer to where the wheel opened.
                returnPointerFromWheel(center)
                events.append(.radialMenuCancelled)
            }
            rightState = .open
        }

        if visualState == .tracking, let flash = flashState {
            if timestamp <= flash.until {
                visualState = flash.state
            } else {
                flashState = nil
            }
        }

        return GestureUpdate(
            cursorPosition: currentCursor,
            visualState: visualState,
            progress: progress,
            events: events
        )
    }

    /// How long a held gesture (drag, wheel, scroll) survives the hand briefly vanishing:
    /// at 30 fps a single blurred or occluded frame must not drop what's being dragged.
    public static let missingHandGrace: TimeInterval = 0.15
    /// True while the last update bridged a brief hand dropout instead of ending the gesture.
    public private(set) var isBridgingMissingHand = false
    private var lastHandSeenAt: TimeInterval?

    /// Visual state of a gesture worth bridging across a brief dropout, if one is in progress.
    private var heldGestureVisualState: CursorVisualState? {
        if case .dragging = leftState { return .dragging }
        if case .radialOpen = rightState { return .radialMenu }
        if case .wheelOpen = radialPinchState { return .radialMenu }
        if scrollOrigin != nil { return .scrolling }
        return nil
    }

    /// Where the pointer goes back to when a wheel that was shifted inward (opened near a screen
    /// edge) closes; `nil` when the wheel is centered where it was opened.
    private var radialReturnPoint: CGPoint?

    /// The wheel is drawn shifted inward near screen edges; aim from its drawn center so slices
    /// and the Cancel hub line up with what the user sees.
    public mutating func recenterOpenWheel(at aimCenter: CGPoint) {
        if case .wheelOpen(let original) = radialPinchState {
            radialReturnPoint = radialReturnPoint ?? original
            radialPinchState = .wheelOpen(center: aimCenter)
        } else if case .radialOpen(let original) = rightState {
            radialReturnPoint = radialReturnPoint ?? original
            rightState = .radialOpen(center: aimCenter)
        } else {
            return
        }
        currentCursor = aimCenter
        tracker.syncCursorPosition(aimCenter)
    }

    private mutating func returnPointerFromWheel(_ center: CGPoint) {
        let back = radialReturnPoint ?? center
        radialReturnPoint = nil
        currentCursor = back
        tracker.syncCursorPosition(back)
    }

    private var rightDipUnreadableSince: TimeInterval?

    /// Fist holds (lock / unlock) survive a brief flicker of the fist pose.
    private static let fistFlickerGrace: TimeInterval = 0.15
    private var fistLostAt: TimeInterval?

    private mutating func fistFlickerExpired(at timestamp: TimeInterval) -> Bool {
        guard fistHoldStart != nil || fistHandledLatch else { fistLostAt = nil; return true }
        let lost = fistLostAt ?? timestamp
        fistLostAt = lost
        guard timestamp - lost > Self.fistFlickerGrace else { return false }
        fistLostAt = nil
        return true
    }

    private mutating func missingHand(at timestamp: TimeInterval) -> GestureUpdate {
        if !isLocked,
           let seen = lastHandSeenAt, timestamp - seen <= Self.missingHandGrace,
           let held = heldGestureVisualState {
            // Hold position and state; the gesture continues if the hand is back next frame.
            isBridgingMissingHand = true
            return GestureUpdate(
                cursorPosition: currentCursor,
                visualState: held,
                progress: (held == .radialMenu || held == .dragging) ? 1.0 : 0,
                events: []
            )
        }
        if fistHoldStart != nil, let seen = lastHandSeenAt, timestamp - seen <= Self.missingHandGrace {
            // One dropped frame mid fist-hold must not throw away lock/unlock progress.
            return GestureUpdate(cursorPosition: currentCursor, visualState: isLocked ? .locked : .clutched, progress: 0, events: [])
        }
        isBridgingMissingHand = false
        lastHandSeenAt = nil
        return handleMissingHand()
    }

    private mutating func handleMissingHand() -> GestureUpdate {
        var events: [GestureEvent] = []
        if case .dragging(let lastPoint, _) = leftState {
            events.append(.leftDragEnded(lastPoint))
        }
        if case .radialOpen(let center) = rightState {
            // Modal wheel: a cancel also returns the pointer to where the wheel opened.
            returnPointerFromWheel(center)
            events.append(.radialMenuCancelled)
        }
        if case .wheelOpen(let center) = radialPinchState {
            // Modal wheel: a cancel also returns the pointer to where the wheel opened.
            returnPointerFromWheel(center)
            events.append(.radialMenuCancelled)
        }
        leftState = .open
        rightState = .open
        radialPinchState = .open
        activeIndexClickKind = nil
        thumbSideTapArmed = false
        requireOpenLeft = true
        requireOpenRight = true
        requireOpenPinch = true
        tracker.liftHand()
        filter.reset()
        scrollFilter.reset()
        scrollOrigin = nil
        targetScrollVelocity = .zero
        lastScrollTimestamp = nil
        scrollLostSince = nil
        scrollCandidateSince = nil
        aimHistory.removeAll(keepingCapacity: true)
        clickChainAnchor = nil
        lastSnappedClickTarget = nil
        lastObservedIndexRatio = nil
        lastObservedPinchRatio = nil
        smoothedHandScale = nil
        lastAnchorTag = nil
        fistHoldStart = nil
        fistHandledLatch = false
        resetAimAssist()
        isAimLocked = false
        lockedHighlight = nil
        lastMetrics = MouseHandMetrics(
            indexExtensionRatio: nil,
            pinkyExtensionRatio: nil,
            thumbIndexPinchRatio: nil,
            isParkedFist: false,
            isScrollPose: false
        )
        return GestureUpdate(
            cursorPosition: currentCursor,
            visualState: isLocked ? .locked : .idle,
            progress: 0,
            events: events
        )
    }

    private mutating func advanceOpenPalmCursor(
        rawAnchor: CGPoint,
        timestamp: TimeInterval,
        frameDT: TimeInterval,
        displayBounds: CGRect,
        speedMultiplier: Double,
        targetHighlight: TargetElementHighlight?
    ) {
        let previousCursor = currentCursor
        tracker.reachProfile = config.reachProfile
        tracker.sensitivity = config.sensitivity * speedMultiplier
        let smoothed = filter.filter(point: rawAnchor, timestamp: timestamp)
        let rawNext = tracker.update(
            normalizedAnchor: smoothed,
            timestamp: timestamp,
            displayBounds: displayBounds,
            seedCursor: previousCursor,
            handScale: smoothedHandScale
        )
        let assisted = aimAssist.apply(
            rawTarget: rawNext,
            previousPoint: previousCursor,
            dt: frameDT,
            target: targetHighlight,
            timestamp: timestamp,
            isDragging: false,
            enabled: config.aimAssistStrength.isEnabled
        )
        currentCursor = assisted.cursorPosition
        tracker.syncCursorPosition(currentCursor)
        isAimLocked = assisted.isLockedOn
        lockedHighlight = assisted.effectiveTarget
        lastSnappedClickTarget = assisted.snappedClickTarget
        recordAim(currentCursor, at: timestamp)
    }

    private mutating func recordAim(_ point: CGPoint, at timestamp: TimeInterval) {
        aimHistory.append((timestamp: timestamp, point: point))
        let cutoff = timestamp - 0.26
        while aimHistory.count > 1, let first = aimHistory.first, first.timestamp < cutoff {
            aimHistory.removeFirst()
        }
    }

    /// Returns where the cursor was ~115 ms ago (right before the hand started bending to dip),
    /// canceling pre-dip palm shift with zero hover lag.
    private func retroactiveAimPoint(at timestamp: TimeInterval) -> CGPoint {
        let targetTime = timestamp - 0.115
        if let match = aimHistory.last(where: { $0.timestamp <= targetTime }) {
            return match.point
        }
        return aimHistory.first?.point ?? currentCursor
    }

    /// Computes tilt- and distance-invariant finger-dip & pinch ratios relative to neighboring reference fingers.
    /// Pass `wasScrolling: true` to apply hysteresis to ring/pinky curl so tilting `✌️` up/down never flickers.
    public static func measure(
        frame: HandFrame,
        minConfidence: Float = 0.35,
        wasScrolling: Bool = false,
        controlStyle: MouseHandControlStyle = .wholeHand,
        isLeftPinchActive: Bool = false
    ) -> MouseHandMetrics {
        guard let wrist = frame.wristOrEstimate(minConfidence: minConfidence) else {
            return MouseHandMetrics(
                indexExtensionRatio: nil,
                pinkyExtensionRatio: nil,
                thumbIndexPinchRatio: nil,
                isParkedFist: false
            )
        }

        func distToWrist(_ name: HandJointName) -> Double? {
            guard let j = frame.joint(name, minConfidence: minConfidence) else { return nil }
            return hypot(j.x - wrist.x, j.y - wrist.y)
        }

        let indexTipD = distToWrist(.indexTip)
        let indexPIPD = distToWrist(.indexPIP)
        let indexMCPD = distToWrist(.indexMCP)
        let middleTipD = distToWrist(.middleTip)
        let middlePIPD = distToWrist(.middlePIP)
        let ringTipD = distToWrist(.ringTip)
        let ringPIPD = distToWrist(.ringPIP)
        let littleTipD = distToWrist(.littleTip)
        let littlePIPD = distToWrist(.littlePIP)

        let rawThumbIndex = frame.pinchRatio(between: .thumbTip, and: .indexTip, minConfidence: minConfidence)

        let middleCurled: Bool = {
            guard let t = middleTipD, let p = middlePIPD else { return false }
            return t < p * 1.04
        }()
        let ringCurled: Bool = {
            guard let t = ringTipD, let p = ringPIPD else { return false }
            return t < p * 1.04
        }()
        let indexDeeplyCurled: Bool = {
            guard let t = indexTipD, let p = indexPIPD else { return false }
            let belowPIP = t < p * 0.94
            let nearMCP = indexMCPD.map { t < $0 * 1.20 } ?? true
            return belowPIP && nearMCP
        }()

        let isParkedFist: Bool
        if controlStyle == .indexFinger {
            // In Index Finger mode, a true closed fist ✊ requires index, middle, AND ring all deeply tucked
            // (so a foreshortened pointing finger sliding toward the camera never false-triggers fist/lock).
            let activelyPinching = isLeftPinchActive || ((rawThumbIndex ?? 1.0) <= 0.28 && !indexDeeplyCurled)
            isParkedFist = !activelyPinching && middleCurled && ringCurled && indexDeeplyCurled
        } else {
            isParkedFist = middleCurled && ringCurled
        }

        let extMult = wasScrolling ? 1.04 : 1.10
        let ringCurlMult = wasScrolling ? 1.20 : 1.02
        let pinkyCurlMult = wasScrolling ? 1.24 : 1.04

        let middleExtended: Bool = {
            guard let t = middleTipD, let p = middlePIPD else { return false }
            return t >= p * extMult
        }()
        let indexExtended: Bool = {
            if let t = indexTipD, let p = indexPIPD {
                return t >= p * extMult
            }
            if let idx = indexTipD, let mid = middleTipD, mid > 0.02 {
                return idx >= mid * (wasScrolling ? 0.72 : 0.78)
            }
            return false
        }()
        let ringCurledForScroll: Bool = {
            if let t = ringTipD, let p = ringPIPD {
                return t < p * ringCurlMult
            }
            return wasScrolling
        }()
        let pinkyCurledForScroll: Bool = {
            if let t = littleTipD, let p = littlePIPD {
                return t < p * pinkyCurlMult
            }
            if let lit = littleTipD, let mid = middleTipD, mid > 0.02 {
                return lit < mid * (wasScrolling ? 0.74 : 0.68)
            }
            return ringCurledForScroll
        }()
        let isScrollPose = !isParkedFist && indexExtended && middleExtended && ringCurledForScroll && pinkyCurledForScroll

        let isOpenHand: Bool
        let isIndexPointing: Bool
        if controlStyle == .indexFinger {
            // Require clearly extended middle AND ring fingers to enter Open-Hand Pause (✋),
            // so lazily pointing ☝️ with loosely half-curled middle/ring fingers NEVER freezes the cursor!
            let middleClearlyUp = (middleTipD != nil && middlePIPD != nil)
                && (middleTipD! >= middlePIPD! * 1.18)
                && (indexTipD == nil || middleTipD! >= indexTipD! * 0.85)
            let ringClearlyUp = (ringTipD != nil && ringPIPD != nil)
                && (ringTipD! >= ringPIPD! * 1.12)
            isOpenHand = !isParkedFist && !isScrollPose && middleClearlyUp && ringClearlyUp
            isIndexPointing = !isParkedFist && !isScrollPose && !isOpenHand
        } else {
            isOpenHand = !isParkedFist && !isScrollPose && !middleCurled && !ringCurled
            isIndexPointing = !isParkedFist && !isScrollPose && indexExtended && middleCurled
        }

        var indexRatio: Double?
        if !middleCurled, let idxD = indexTipD, let midD = middleTipD, midD > 0.02 {
            indexRatio = idxD / midD
        }

        var pinkyRatio: Double?
        if !ringCurled, !isScrollPose, let litD = littleTipD, let rngD = ringTipD, rngD > 0.02 {
            pinkyRatio = litD / rngD
        }

        let thumbIndexRatio: Double? = (!isParkedFist && !isScrollPose) ? rawThumbIndex : nil
        let thumbSideTapRatio: Double? = (!isParkedFist && !isScrollPose)
            ? frame.pinchRatio(between: .thumbTip, and: .indexPIP, minConfidence: minConfidence)
            : nil

        return MouseHandMetrics(
            indexExtensionRatio: indexRatio,
            pinkyExtensionRatio: pinkyRatio,
            thumbIndexPinchRatio: thumbIndexRatio,
            thumbSideTapRatio: thumbSideTapRatio,
            isParkedFist: isParkedFist,
            isScrollPose: isScrollPose,
            isIndexPointing: isIndexPointing,
            isOpenHand: isOpenHand
        )
    }
}
