import CoreGraphics
import Foundation

/// How clicks are triggered while hovering with hand tracking.
public enum ClickMode: String, CaseIterable, Sendable, Codable {
    case pinch = "Pinch"
    case dwell = "Dwell (Hover)"
    case hoverOnly = "Hover Only"
}

/// Discrete pointer actions emitted by `PinchGestureEngine`.
public enum GestureEvent: Sendable, Equatable {
    case leftClick(CGPoint)
    case leftDoubleClick(CGPoint)
    case leftDragBegan(CGPoint)
    case leftDragMoved(CGPoint)
    case leftDragEnded(CGPoint)
    case rightClick(CGPoint)
    /// Continuous pixel-space scroll delta (CoreGraphics scroll-wheel sign convention).
    case scroll(deltaX: Double, deltaY: Double)
    /// Hands-free dictation trigger (e.g. quick triple index-dip in Mouse Hand mode -> `fn ×2`).
    case dictationTrigger
    /// Kinetic Radial Wheel lifecycle (summoned anywhere on screen via pinky-hold).
    case radialMenuOpened(CGPoint)
    case radialMenuMoved(CGPoint)
    case radialMenuCommitted(CGPoint)
    case radialMenuCancelled
    /// Latched hand-control sleep lock toggled (`true` = locked/ignoring hand, `false` = unlocked/active).
    case lockStateChanged(Bool)
}

extension GestureEvent {
    /// Emitted every frame while a gesture is in progress (as opposed to one-off transitions).
    public var isContinuous: Bool {
        switch self {
        case .leftDragMoved, .scroll, .radialMenuMoved: return true
        default: return false
        }
    }
}

/// Visual state for the on-screen cursor feedback ring and status indicator.
public enum CursorVisualState: String, Sendable, Equatable {
    case idle
    case tracking
    case penReady
    case penGliding
    case pinchApproaching
    case leftPinched
    case dragging
    case leftClicked
    case doubleClicked
    case rightPinched
    case rightClicked
    case scrolling
    case radialMenu
    case dictating
    case dwelling
    case clutched
    case locked
}

/// Output of processing a single hand frame through `PinchGestureEngine`.
public struct GestureUpdate: Sendable, Equatable {
    /// Final screen-space cursor position to apply (may be frozen during click pinch or fist clutch).
    public let cursorPosition: CGPoint?
    public let visualState: CursorVisualState
    /// Normalized `0.0 ... 1.0` fill progress for dwell or pinch confirmation feedback.
    public let progress: Double
    public let events: [GestureEvent]

    public init(
        cursorPosition: CGPoint?,
        visualState: CursorVisualState,
        progress: Double = 0,
        events: [GestureEvent]
    ) {
        self.cursorPosition = cursorPosition
        self.visualState = visualState
        self.progress = progress
        self.events = events
    }
}

/// Configuration for pinch hysteresis, edge-on palm protection, dwell-to-click, and fist clutch.
public struct GestureConfig: Sendable, Equatable {
    public var clickMode: ClickMode
    public var leftCloseThreshold: Double
    public var leftOpenThreshold: Double
    public var rightCloseThreshold: Double
    public var rightOpenThreshold: Double
    public var minPinchDuration: TimeInterval
    public var dragHoldDuration: TimeInterval
    public var dragMoveThresholdPx: Double
    public var enableDoubleClick: Bool
    public var doubleClickInterval: TimeInterval
    public var doubleClickMaxDistancePx: Double
    public var minPalmWidthRatioForPinch: Double
    public var dwellDuration: TimeInterval
    public var dwellRadiusPx: Double
    public var enableFistClutch: Bool

    public init(
        clickMode: ClickMode = .pinch,
        leftCloseThreshold: Double = 0.21,
        leftOpenThreshold: Double = 0.34,
        rightCloseThreshold: Double = 0.21,
        rightOpenThreshold: Double = 0.34,
        minPinchDuration: TimeInterval = 0.08,
        dragHoldDuration: TimeInterval = 0.36,
        dragMoveThresholdPx: Double = 24.0,
        enableDoubleClick: Bool = false,
        doubleClickInterval: TimeInterval = 0.45,
        doubleClickMaxDistancePx: Double = 36.0,
        minPalmWidthRatioForPinch: Double = 0.16,
        dwellDuration: TimeInterval = 0.65,
        dwellRadiusPx: Double = 18.0,
        enableFistClutch: Bool = true
    ) {
        self.clickMode = clickMode
        self.leftCloseThreshold = leftCloseThreshold
        self.leftOpenThreshold = leftOpenThreshold
        self.rightCloseThreshold = rightCloseThreshold
        self.rightOpenThreshold = rightOpenThreshold
        self.minPinchDuration = minPinchDuration
        self.dragHoldDuration = dragHoldDuration
        self.dragMoveThresholdPx = dragMoveThresholdPx
        self.enableDoubleClick = enableDoubleClick
        self.doubleClickInterval = doubleClickInterval
        self.doubleClickMaxDistancePx = doubleClickMaxDistancePx
        self.minPalmWidthRatioForPinch = minPalmWidthRatioForPinch
        self.dwellDuration = dwellDuration
        self.dwellRadiusPx = dwellRadiusPx
        self.enableFistClutch = enableFistClutch
    }
}

/// Deterministic, timestamp-driven state machine translating `HandFrame` pinch ratios,
/// dwell stillness, and fist poses into pointer events.
public struct PinchGestureEngine: Sendable {
    public var config: GestureConfig

    private enum LeftState {
        case open
        case candidate(startTime: TimeInterval, anchor: CGPoint)
        case pinched(startTime: TimeInterval, anchor: CGPoint)
        case dragging(lastPoint: CGPoint)
    }

    private enum RightState {
        case open
        case candidate(startTime: TimeInterval, anchor: CGPoint)
        case pinched(startTime: TimeInterval, anchor: CGPoint)
    }

    private enum DwellState {
        case idle
        case dwelling(startTime: TimeInterval, anchor: CGPoint)
        case lockedAfterClick(anchor: CGPoint)
    }

    private var leftState: LeftState = .open
    private var rightState: RightState = .open
    private var dwellState: DwellState = .idle
    private var lastCursorPoint: CGPoint?
    private var lastLeftClickTime: TimeInterval?
    private var lastLeftClickPoint: CGPoint?
    private var flashState: (state: CursorVisualState, until: TimeInterval)?

    public init(config: GestureConfig = GestureConfig()) {
        self.config = config
    }

    public mutating func reset() -> [GestureEvent] {
        var events: [GestureEvent] = []
        if case .dragging(let lastPoint) = leftState {
            events.append(.leftDragEnded(lastPoint))
        }
        leftState = .open
        rightState = .open
        dwellState = .idle
        lastCursorPoint = nil
        lastLeftClickTime = nil
        lastLeftClickPoint = nil
        flashState = nil
        return events
    }

    /// Processes a new hand frame and its mapped screen position.
    /// Pass `frame: nil` when hand tracking loses the hand.
    public mutating func process(
        frame: HandFrame?,
        mappedCursor: CGPoint?,
        timestamp: TimeInterval
    ) -> GestureUpdate {
        guard let frame, let mappedCursor else {
            var events: [GestureEvent] = []
            if case .dragging(let lastPoint) = leftState {
                events.append(.leftDragEnded(lastPoint))
            }
            leftState = .open
            rightState = .open
            dwellState = .idle
            return GestureUpdate(cursorPosition: nil, visualState: .idle, progress: 0, events: events)
        }

        // Check fist clutch when not actively dragging so user can pause/reposition hand anytime.
        if config.enableFistClutch, case .open = leftState, case .open = rightState {
            if Self.detectFist(in: frame) {
                dwellState = .idle
                return GestureUpdate(cursorPosition: lastCursorPoint, visualState: .clutched, progress: 0, events: [])
            }
        }

        switch config.clickMode {
        case .hoverOnly:
            let cleanup = resetActivePinches()
            dwellState = .idle
            lastCursorPoint = mappedCursor
            return GestureUpdate(cursorPosition: mappedCursor, visualState: .tracking, progress: 0, events: cleanup)

        case .dwell:
            let cleanup = resetActivePinches()
            return processDwell(mappedCursor: mappedCursor, timestamp: timestamp, leadingEvents: cleanup)

        case .pinch:
            dwellState = .idle
            return processPinch(frame: frame, mappedCursor: mappedCursor, timestamp: timestamp)
        }
    }

    private mutating func resetActivePinches() -> [GestureEvent] {
        var events: [GestureEvent] = []
        if case .dragging(let lastPoint) = leftState {
            events.append(.leftDragEnded(lastPoint))
        }
        leftState = .open
        rightState = .open
        return events
    }

    private mutating func processDwell(
        mappedCursor: CGPoint,
        timestamp: TimeInterval,
        leadingEvents: [GestureEvent]
    ) -> GestureUpdate {
        var events = leadingEvents
        var visualState: CursorVisualState = .tracking
        var progress = 0.0

        switch dwellState {
        case .idle:
            dwellState = .dwelling(startTime: timestamp, anchor: mappedCursor)
            visualState = .tracking

        case .dwelling(let startTime, let anchor):
            let dist = hypot(mappedCursor.x - anchor.x, mappedCursor.y - anchor.y)
            if dist > config.dwellRadiusPx {
                dwellState = .dwelling(startTime: timestamp, anchor: mappedCursor)
                visualState = .tracking
                progress = 0
            } else {
                let elapsed = max(0, timestamp - startTime)
                let normalized = min(elapsed / max(config.dwellDuration, 0.1), 1.0)
                if normalized >= 1.0 {
                    events.append(.leftClick(anchor))
                    dwellState = .lockedAfterClick(anchor: anchor)
                    flashState = (.leftClicked, timestamp + 0.22)
                    visualState = .leftClicked
                    progress = 1.0
                } else if elapsed >= 0.12 {
                    visualState = .dwelling
                    progress = normalized
                }
            }

        case .lockedAfterClick(let anchor):
            // Wait until cursor moves away before arming the next dwell click so resting never spams clicks.
            let dist = hypot(mappedCursor.x - anchor.x, mappedCursor.y - anchor.y)
            if dist > config.dwellRadiusPx * 1.4 {
                dwellState = .dwelling(startTime: timestamp, anchor: mappedCursor)
            }
            if let flash = flashState, timestamp <= flash.until {
                visualState = flash.state
            } else {
                flashState = nil
                visualState = .tracking
            }
        }

        lastCursorPoint = mappedCursor
        return GestureUpdate(cursorPosition: mappedCursor, visualState: visualState, progress: progress, events: events)
    }

    private mutating func processPinch(
        frame: HandFrame,
        mappedCursor: CGPoint,
        timestamp: TimeInterval
    ) -> GestureUpdate {
        var events: [GestureEvent] = []
        let leftRatio = frame.pinchRatio(between: .thumbTip, and: .indexTip)
        let rightRatio = frame.pinchRatio(between: .thumbTip, and: .middleTip)

        // Guard against 2D depth illusion when hand turns edge-on to the webcam.
        let palmWidthOK: Bool
        if let palmWidth = frame.palmWidthRatio() {
            palmWidthOK = palmWidth >= config.minPalmWidthRatioForPinch
        } else {
            palmWidthOK = true
        }

        var outputCursor: CGPoint = mappedCursor
        var visualState: CursorVisualState = .tracking
        var progress = 0.0

        // MARK: Left pinch (click / optional double-click / drag)
        switch leftState {
        case .open:
            if palmWidthOK, let ratio = leftRatio, ratio <= config.leftCloseThreshold {
                let anchor = lastCursorPoint ?? mappedCursor
                leftState = .candidate(startTime: timestamp, anchor: anchor)
                outputCursor = anchor
                visualState = .pinchApproaching
                progress = 0.25
            } else if palmWidthOK, let ratio = leftRatio, ratio <= config.leftOpenThreshold {
                visualState = .pinchApproaching
                let span = max(config.leftOpenThreshold - config.leftCloseThreshold, 0.01)
                progress = min(max((config.leftOpenThreshold - ratio) / span * 0.25, 0), 0.25)
            }

        case .candidate(let startTime, let anchor):
            if let ratio = leftRatio, ratio <= config.leftOpenThreshold {
                outputCursor = anchor
                let held = timestamp - startTime
                if held >= config.minPinchDuration {
                    leftState = .pinched(startTime: startTime, anchor: anchor)
                    visualState = .leftPinched
                    progress = 1.0
                } else {
                    visualState = .pinchApproaching
                    progress = 0.25 + 0.75 * min(held / max(config.minPinchDuration, 0.01), 1.0)
                }
            } else {
                leftState = .open
            }

        case .pinched(let startTime, let anchor):
            let stillPinched = (leftRatio ?? 1.0) <= config.leftOpenThreshold
            if stillPinched {
                let heldFor = timestamp - startTime
                let movedPx = hypot(mappedCursor.x - anchor.x, mappedCursor.y - anchor.y)
                if heldFor >= config.dragHoldDuration || movedPx >= config.dragMoveThresholdPx {
                    leftState = .dragging(lastPoint: mappedCursor)
                    events.append(.leftDragBegan(anchor))
                    if movedPx > 1.0 {
                        events.append(.leftDragMoved(mappedCursor))
                    }
                    outputCursor = mappedCursor
                    visualState = .dragging
                    progress = 1.0
                } else {
                    outputCursor = anchor
                    visualState = .leftPinched
                    progress = 1.0
                }
            } else {
                let isDoubleClick: Bool
                if config.enableDoubleClick,
                   let prevTime = lastLeftClickTime,
                   let prevPoint = lastLeftClickPoint,
                   timestamp - prevTime <= config.doubleClickInterval,
                   hypot(anchor.x - prevPoint.x, anchor.y - prevPoint.y) <= config.doubleClickMaxDistancePx {
                    isDoubleClick = true
                } else {
                    isDoubleClick = false
                }

                if isDoubleClick {
                    events.append(.leftDoubleClick(anchor))
                    lastLeftClickTime = nil
                    lastLeftClickPoint = nil
                    flashState = (.doubleClicked, timestamp + 0.24)
                    visualState = .doubleClicked
                } else {
                    events.append(.leftClick(anchor))
                    lastLeftClickTime = timestamp
                    lastLeftClickPoint = anchor
                    flashState = (.leftClicked, timestamp + 0.20)
                    visualState = .leftClicked
                }
                leftState = .open
                outputCursor = anchor
                progress = 1.0
            }

        case .dragging(let lastPoint):
            let stillPinched = (leftRatio ?? 1.0) <= config.leftOpenThreshold
            if stillPinched {
                leftState = .dragging(lastPoint: mappedCursor)
                if hypot(mappedCursor.x - lastPoint.x, mappedCursor.y - lastPoint.y) >= 0.5 {
                    events.append(.leftDragMoved(mappedCursor))
                }
                outputCursor = mappedCursor
                visualState = .dragging
                progress = 1.0
            } else {
                events.append(.leftDragEnded(mappedCursor))
                leftState = .open
                outputCursor = mappedCursor
                visualState = .tracking
                progress = 0
            }
        }

        // MARK: Right pinch (thumb + middle) only when left pinch is clearly open
        if case .open = leftState {
            let leftClearlyOpen = (leftRatio ?? 1.0) > config.leftOpenThreshold
            switch rightState {
            case .open:
                if palmWidthOK, leftClearlyOpen, let r = rightRatio, r <= config.rightCloseThreshold {
                    let anchor = lastCursorPoint ?? mappedCursor
                    rightState = .candidate(startTime: timestamp, anchor: anchor)
                    outputCursor = anchor
                    visualState = .rightPinched
                    progress = 0.4
                }

            case .candidate(let startTime, let anchor):
                if let r = rightRatio, r <= config.rightOpenThreshold {
                    outputCursor = anchor
                    visualState = .rightPinched
                    let held = timestamp - startTime
                    progress = min(held / max(config.minPinchDuration, 0.01), 1.0)
                    if held >= config.minPinchDuration {
                        rightState = .pinched(startTime: startTime, anchor: anchor)
                    }
                } else {
                    rightState = .open
                }

            case .pinched(_, let anchor):
                if let r = rightRatio, r <= config.rightOpenThreshold {
                    outputCursor = anchor
                    visualState = .rightPinched
                    progress = 1.0
                } else {
                    events.append(.rightClick(anchor))
                    flashState = (.rightClicked, timestamp + 0.22)
                    visualState = .rightClicked
                    rightState = .open
                    outputCursor = anchor
                    progress = 1.0
                }
            }
        } else {
            rightState = .open
        }

        if visualState == .tracking, let flash = flashState {
            if timestamp <= flash.until {
                visualState = flash.state
            } else {
                flashState = nil
            }
        }

        lastCursorPoint = outputCursor
        return GestureUpdate(cursorPosition: outputCursor, visualState: visualState, progress: progress, events: events)
    }

    /// Detects a closed fist (index + remaining visible fingers folded close to the wrist/palm,
    /// tolerating up to one occluded fingertip such as the pinky hidden behind the knuckles).
    private static func detectFist(in frame: HandFrame, minConfidence: Float = 0.4) -> Bool {
        guard let wrist = frame.joint(.wrist, minConfidence: minConfidence),
              let scale = frame.handScale(minConfidence: minConfidence),
              let indexTip = frame.joint(.indexTip, minConfidence: minConfidence),
              let indexPIP = frame.joint(.indexPIP, minConfidence: minConfidence) else {
            return false
        }

        let indexTipDist = hypot(indexTip.x - wrist.x, indexTip.y - wrist.y)
        let indexPIPDist = hypot(indexPIP.x - wrist.x, indexPIP.y - wrist.y)
        guard indexTipDist < indexPIPDist * 1.05 && indexTipDist < scale * 1.25 else {
            return false
        }

        let otherFingers: [(tip: HandJointName, pip: HandJointName)] = [
            (.middleTip, .middlePIP),
            (.ringTip, .ringPIP),
            (.littleTip, .littlePIP),
        ]

        var observedCount = 1
        var curledCount = 1
        for finger in otherFingers {
            guard
                let tip = frame.joint(finger.tip, minConfidence: minConfidence),
                let pip = frame.joint(finger.pip, minConfidence: minConfidence)
            else {
                continue
            }
            observedCount += 1
            let tipDist = hypot(tip.x - wrist.x, tip.y - wrist.y)
            let pipDist = hypot(pip.x - wrist.x, pip.y - wrist.y)
            if tipDist < pipDist * 1.05 && tipDist < scale * 1.25 {
                curledCount += 1
            }
        }

        return observedCount >= 3 && curledCount == observedCount
    }
}
