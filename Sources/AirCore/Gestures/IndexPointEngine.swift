import CoreGraphics
import Foundation

/// Configuration for Index-Point Air Trackpad mode:
/// - Point with index finger (`☝️`, index extended & middle curled): compact air-trackpad gliding
/// - Open palm (`✋`) or closed fist (`✊`): freezes cursor dead-still ("lift finger off trackpad")
/// - Quick thumb + index pinch: Left Click (locks cursor during approach & pinch so clicks never wobble)
/// - Two quick pinches: Double Click
/// - Pinch & hold > `dragHoldDuration` + move: Drag
///
/// Note: Thumb+middle right-click is intentionally disabled in Index Point mode because
/// curling your middle finger while pointing naturally places it right beside your thumb.
public struct IndexPointConfig: Sendable, Equatable {
    public var closeThreshold: Double
    public var openThreshold: Double
    public var minPinchDuration: TimeInterval
    public var dragHoldDuration: TimeInterval
    public var doubleClickWindow: TimeInterval
    public var occlusionGraceDuration: TimeInterval
    public var dragReleaseConfirmDuration: TimeInterval
    public var sensitivity: Double

    public init(
        closeThreshold: Double = 0.25,
        openThreshold: Double = 0.37,
        minPinchDuration: TimeInterval = 0.05,
        dragHoldDuration: TimeInterval = 0.36,
        doubleClickWindow: TimeInterval = 0.48,
        occlusionGraceDuration: TimeInterval = 0.18,
        dragReleaseConfirmDuration: TimeInterval = 0.065,
        sensitivity: Double = 2.25
    ) {
        self.closeThreshold = closeThreshold
        self.openThreshold = openThreshold
        self.minPinchDuration = minPinchDuration
        self.dragHoldDuration = dragHoldDuration
        self.doubleClickWindow = doubleClickWindow
        self.occlusionGraceDuration = occlusionGraceDuration
        self.dragReleaseConfirmDuration = dragReleaseConfirmDuration
        self.sensitivity = sensitivity
    }
}

/// Clean 1-hand Air Trackpad engine separating pointing (`☝️`) from clicking (`🤏`) and pausing (`✋`/`✊`).
public struct IndexPointEngine: Sendable {
    public var config: IndexPointConfig {
        didSet {
            tracker.sensitivity = config.sensitivity
        }
    }

    private enum PinchState {
        case open
        case pinched(startTime: TimeInterval, lockedCursor: CGPoint)
        case dragging(lastPoint: CGPoint, openSince: TimeInterval?, occludedSince: TimeInterval?)
    }

    private var pinchState: PinchState = .open
    private var tracker: RelativeCursorTracker
    private var filter = OneEuroFilter2D(minCutoff: 0.85, beta: 0.55, dCutoff: 1.0, deadZone: 0.0010)
    private var currentCursor: CGPoint = .zero
    private var hasSeededCursor = false
    private var lastClickReleaseTime: TimeInterval?
    private var lastClickPoint: CGPoint?
    private var flashState: (state: CursorVisualState, until: TimeInterval)?

    public init(config: IndexPointConfig = IndexPointConfig()) {
        self.config = config
        self.tracker = RelativeCursorTracker(sensitivity: config.sensitivity, microDeadZone: 0.0010)
    }

    public mutating func seedCursor(_ point: CGPoint) {
        currentCursor = point
        hasSeededCursor = true
        tracker.reset(cursorPosition: point)
        filter.reset()
    }

    public mutating func reset(seedCursor: CGPoint? = nil) -> [GestureEvent] {
        var events: [GestureEvent] = []
        if case .dragging(let lastPoint, _, _) = pinchState {
            events.append(.leftDragEnded(lastPoint))
        }
        pinchState = .open
        lastClickReleaseTime = nil
        lastClickPoint = nil
        flashState = nil
        filter.reset()
        if let seedCursor {
            currentCursor = seedCursor
            hasSeededCursor = true
            tracker.reset(cursorPosition: seedCursor)
        } else {
            tracker.liftHand()
        }
        return events
    }

    /// Processes one hand frame. Pass `speedMultiplier < 1.0` (e.g. `0.55`) when hovering over a
    /// highlighted clickable button for gentle magnetic precision.
    public mutating func process(
        frame: HandFrame?,
        displayBounds: CGRect,
        seedCursor: CGPoint,
        timestamp: TimeInterval,
        speedMultiplier: Double = 1.0
    ) -> GestureUpdate {
        if !hasSeededCursor {
            currentCursor = seedCursor
            hasSeededCursor = true
            tracker.reset(cursorPosition: seedCursor)
        }

        guard let frame else {
            var events: [GestureEvent] = []
            if case .dragging(let lastPoint, _, _) = pinchState {
                events.append(.leftDragEnded(lastPoint))
            }
            pinchState = .open
            tracker.liftHand()
            filter.reset()
            return GestureUpdate(cursorPosition: currentCursor, visualState: .idle, progress: 0, events: events)
        }

        guard let pointerAnchor = frame.indexPointerPoint() else {
            // Hand seen but the fingertip isn't: treat it like a lost hand, and never leave the
            // mouse button held down mid-drag.
            var events: [GestureEvent] = []
            if case .dragging(let lastPoint, _, _) = pinchState {
                events.append(.leftDragEnded(lastPoint))
            }
            pinchState = .open
            tracker.liftHand()
            filter.reset()
            return GestureUpdate(cursorPosition: currentCursor, visualState: .idle, progress: 0, events: events)
        }
        let dragAnchor = frame.joint(.indexMCP)?.cgPoint ?? frame.anchorPoint() ?? pointerAnchor

        let leftRatio = frame.pinchRatio(between: .thumbTip, and: .indexTip)
        let pose = Self.classifyPose(in: frame)

        var events: [GestureEvent] = []
        var visualState: CursorVisualState = .clutched
        var progress = 0.0

        switch pinchState {
        case .open:
            let palmWidthOK = (frame.palmWidthRatio(minConfidence: 0.35) ?? 0.0) >= 0.14
            if pose != .fist, palmWidthOK, let ratio = leftRatio, ratio <= config.closeThreshold {
                pinchState = .pinched(startTime: timestamp, lockedCursor: currentCursor)
                tracker.liftHand()
                filter.reset()
                visualState = .leftPinched
                progress = 0.4
            } else if pose != .fist, palmWidthOK, let ratio = leftRatio, ratio <= config.openThreshold {
                // Pre-pinch approach brake: freeze cursor the moment thumb & index begin closing
                // so curling the index fingertip to click causes zero aim drift.
                tracker.liftHand()
                filter.reset()
                visualState = .pinchApproaching
                let span = max(config.openThreshold - config.closeThreshold, 0.01)
                progress = min(max((config.openThreshold - ratio) / span * 0.35, 0.05), 0.35)
            } else {
                switch pose {
                case .pointing:
                    tracker.sensitivity = config.sensitivity * speedMultiplier
                    let smoothed = filter.filter(point: pointerAnchor, timestamp: timestamp)
                    currentCursor = tracker.update(
                        normalizedAnchor: smoothed,
                        timestamp: timestamp,
                        displayBounds: displayBounds,
                        seedCursor: currentCursor
                    )
                    visualState = .tracking

                case .openPalm, .fist:
                    tracker.liftHand()
                    filter.reset()
                    visualState = .clutched
                }
            }

        case .pinched(let startTime, let lockedCursor):
            // Only an EXPLICITLY observed open ratio (> openThreshold) fires a click;
            // brief fingertip occlusion (leftRatio == nil) never triggers a phantom click.
            let explicitlyOpened = (leftRatio != nil) && (leftRatio! > config.openThreshold)
            let held = timestamp - startTime

            if explicitlyOpened {
                currentCursor = lockedCursor
                if held >= config.minPinchDuration {
                    let isDouble: Bool
                    if let prevTime = lastClickReleaseTime,
                       let prevPt = lastClickPoint,
                       timestamp - prevTime <= config.doubleClickWindow,
                       hypot(lockedCursor.x - prevPt.x, lockedCursor.y - prevPt.y) <= 44.0 {
                        isDouble = true
                    } else {
                        isDouble = false
                    }

                    if isDouble {
                        events.append(.leftDoubleClick(lockedCursor))
                        lastClickReleaseTime = nil
                        lastClickPoint = nil
                        flashState = (.doubleClicked, timestamp + 0.25)
                        visualState = .doubleClicked
                    } else {
                        events.append(.leftClick(lockedCursor))
                        lastClickReleaseTime = timestamp
                        lastClickPoint = lockedCursor
                        flashState = (.leftClicked, timestamp + 0.20)
                        visualState = .leftClicked
                    }
                } else {
                    visualState = .tracking
                }
                pinchState = .open
                tracker.liftHand()
                filter.reset()
            } else if held >= config.dragHoldDuration {
                let smoothed = filter.filter(point: dragAnchor, timestamp: timestamp)
                tracker.sensitivity = config.sensitivity
                tracker.reset(cursorPosition: lockedCursor)
                _ = tracker.update(
                    normalizedAnchor: smoothed,
                    timestamp: timestamp,
                    displayBounds: displayBounds,
                    seedCursor: lockedCursor
                )
                pinchState = .dragging(lastPoint: lockedCursor, openSince: nil, occludedSince: nil)
                events.append(.leftDragBegan(lockedCursor))
                currentCursor = lockedCursor
                visualState = .dragging
                progress = 1.0
            } else {
                currentCursor = lockedCursor
                visualState = .leftPinched
                progress = min(max(held / max(config.dragHoldDuration, 0.01), 0.3), 0.95)
            }

        case .dragging(let lastPoint, let openSince, let occludedSince):
            let eval = evaluateDragRelease(
                ratio: leftRatio,
                openSince: openSince,
                occludedSince: occludedSince,
                timestamp: timestamp
            )
            if eval.shouldRelease {
                events.append(.leftDragEnded(currentCursor))
                pinchState = .open
                lastClickReleaseTime = nil
                tracker.liftHand()
                filter.reset()
                visualState = .tracking
            } else {
                if eval.nextOpenSince == nil {
                    tracker.sensitivity = config.sensitivity
                    let smoothed = filter.filter(point: dragAnchor, timestamp: timestamp)
                    let nextCursor = tracker.update(
                        normalizedAnchor: smoothed,
                        timestamp: timestamp,
                        displayBounds: displayBounds,
                        seedCursor: currentCursor
                    )
                    currentCursor = nextCursor
                    if hypot(nextCursor.x - lastPoint.x, nextCursor.y - lastPoint.y) >= 0.5 {
                        events.append(.leftDragMoved(nextCursor))
                    }
                }
                pinchState = .dragging(
                    lastPoint: currentCursor,
                    openSince: eval.nextOpenSince,
                    occludedSince: eval.nextOccludedSince
                )
                visualState = .dragging
                progress = 1.0
            }
        }

        if (visualState == .tracking || visualState == .clutched), let flash = flashState {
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

    public enum HandPose: Sendable, Equatable {
        case pointing
        case openPalm
        case fist
    }

    /// Classifies `☝️` pointing vs `✋` open palm vs `✊` fist in a scale- and rotation-invariant way.
    public static func classifyPose(in frame: HandFrame, minConfidence: Float = 0.35) -> HandPose {
        guard let wrist = frame.joint(.wrist, minConfidence: minConfidence) else {
            return .openPalm
        }

        func isExtended(tip: HandJointName, pip: HandJointName, mcp: HandJointName) -> Bool? {
            guard
                let tipJ = frame.joint(tip, minConfidence: minConfidence),
                let pipJ = frame.joint(pip, minConfidence: minConfidence),
                let mcpJ = frame.joint(mcp, minConfidence: minConfidence)
            else {
                return nil
            }
            let tipD = hypot(tipJ.x - wrist.x, tipJ.y - wrist.y)
            let pipD = hypot(pipJ.x - wrist.x, pipJ.y - wrist.y)
            let mcpD = hypot(mcpJ.x - wrist.x, mcpJ.y - wrist.y)
            return tipD > pipD * 1.08 && tipD > mcpD * 1.26
        }

        let indexExt = isExtended(tip: .indexTip, pip: .indexPIP, mcp: .indexMCP) ?? false
        let middleExt = isExtended(tip: .middleTip, pip: .middlePIP, mcp: .middleMCP) ?? false
        let ringExt = isExtended(tip: .ringTip, pip: .ringPIP, mcp: .ringMCP) ?? false

        if !indexExt && !middleExt {
            return .fist
        }
        if indexExt && !middleExt {
            return .pointing
        }
        if indexExt && middleExt && ringExt {
            return .openPalm
        }
        return .openPalm
    }

    private func evaluateDragRelease(
        ratio: Double?,
        openSince: TimeInterval?,
        occludedSince: TimeInterval?,
        timestamp: TimeInterval
    ) -> (shouldRelease: Bool, nextOpenSince: TimeInterval?, nextOccludedSince: TimeInterval?) {
        guard let ratio else {
            let start = occludedSince ?? timestamp
            let expired = (timestamp - start) >= config.occlusionGraceDuration
            return (expired, nil, start)
        }
        if ratio > config.openThreshold {
            let start = openSince ?? timestamp
            let confirmed = (timestamp - start) >= config.dragReleaseConfirmDuration
            return (confirmed, start, nil)
        }
        return (false, nil, nil)
    }
}
