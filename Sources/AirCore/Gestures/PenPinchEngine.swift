import CoreGraphics
import Foundation

/// Configuration for Pen-Pinch mode:
/// - Hand open: cursor frozen (no drift, no fist needed)
/// - Pinch & move (or hold > `tapMaxDuration` for fine nudging): glide cursor like a pen; release never clicks
/// - Quick stationary pinch: Left Click on the frozen spot
/// - Two quick stationary pinches: Double Click
/// - Quick pinch + immediate pinch-and-move: Drag (trackpad tap-and-drag)
/// - Quick thumb+middle pinch: Right Click
public struct PenPinchConfig: Sendable, Equatable {
    public var closeThreshold: Double
    public var openThreshold: Double
    public var rightCloseThreshold: Double
    public var rightOpenThreshold: Double
    public var minTapDuration: TimeInterval
    public var tapMaxDuration: TimeInterval
    public var moveStartThresholdNormalized: Double
    public var doubleTapWindow: TimeInterval
    /// Grace window for brief fingertip occlusion (`leftRatio == nil`) while gliding so motion blur never drops a glide or triggers a click.
    public var occlusionGraceDuration: TimeInterval
    /// Consecutive clearly-open duration required to end a glide so a 1-frame landmark bounce never drops out of glide.
    public var glideReleaseConfirmDuration: TimeInterval
    /// Cooldown after ending a glide/drag during which a quick re-pinch resumes gliding instead of firing an accidental click.
    public var postGlideClickCooldown: TimeInterval
    public var sensitivity: Double

    public init(
        closeThreshold: Double = 0.26,
        openThreshold: Double = 0.38,
        rightCloseThreshold: Double = 0.22,
        rightOpenThreshold: Double = 0.35,
        minTapDuration: TimeInterval = 0.055,
        tapMaxDuration: TimeInterval = 0.24,
        moveStartThresholdNormalized: Double = 0.012,
        doubleTapWindow: TimeInterval = 0.45,
        occlusionGraceDuration: TimeInterval = 0.18,
        glideReleaseConfirmDuration: TimeInterval = 0.065,
        postGlideClickCooldown: TimeInterval = 0.25,
        sensitivity: Double = 1.60
    ) {
        self.closeThreshold = closeThreshold
        self.openThreshold = openThreshold
        self.rightCloseThreshold = rightCloseThreshold
        self.rightOpenThreshold = rightOpenThreshold
        self.minTapDuration = minTapDuration
        self.tapMaxDuration = tapMaxDuration
        self.moveStartThresholdNormalized = moveStartThresholdNormalized
        self.doubleTapWindow = doubleTapWindow
        self.occlusionGraceDuration = occlusionGraceDuration
        self.glideReleaseConfirmDuration = glideReleaseConfirmDuration
        self.postGlideClickCooldown = postGlideClickCooldown
        self.sensitivity = sensitivity
    }
}

/// Pen-like air trackpad engine where pinching engages stylus navigation and quick stationary pinches click.
public struct PenPinchEngine: Sendable {
    public var config: PenPinchConfig {
        didSet {
            tracker.sensitivity = config.sensitivity
        }
    }

    private enum LeftState {
        case open
        case pinchDown(startTime: TimeInterval, startAnchor: CGPoint, lockedCursor: CGPoint, isSecondTap: Bool)
        case gliding(openSince: TimeInterval?, occludedSince: TimeInterval?)
        case dragging(lastPoint: CGPoint, openSince: TimeInterval?, occludedSince: TimeInterval?)
    }

    private enum RightState {
        case open
        case pinched(startTime: TimeInterval, lockedCursor: CGPoint)
    }

    private var leftState: LeftState = .open
    private var rightState: RightState = .open
    private var tracker: RelativeCursorTracker
    private var filter = OneEuroFilter2D(minCutoff: 0.90, beta: 0.55, dCutoff: 1.0, deadZone: 0.0009)
    private var currentCursor: CGPoint = .zero
    private var hasSeededCursor = false
    private var lastTapReleaseTime: TimeInterval?
    private var lastGlideEndTime: TimeInterval?
    private var flashState: (state: CursorVisualState, until: TimeInterval)?

    public init(config: PenPinchConfig = PenPinchConfig()) {
        self.config = config
        self.tracker = RelativeCursorTracker(sensitivity: config.sensitivity, microDeadZone: 0.0009)
    }

    public mutating func seedCursor(_ point: CGPoint) {
        currentCursor = point
        hasSeededCursor = true
        tracker.reset(cursorPosition: point)
        filter.reset()
    }

    public mutating func reset(seedCursor: CGPoint? = nil) -> [GestureEvent] {
        var events: [GestureEvent] = []
        if case .dragging(let lastPoint, _, _) = leftState {
            events.append(.leftDragEnded(lastPoint))
        }
        leftState = .open
        rightState = .open
        lastTapReleaseTime = nil
        lastGlideEndTime = nil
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

    public mutating func process(
        frame: HandFrame?,
        displayBounds: CGRect,
        seedCursor: CGPoint,
        timestamp: TimeInterval
    ) -> GestureUpdate {
        if !hasSeededCursor {
            currentCursor = seedCursor
            hasSeededCursor = true
            tracker.reset(cursorPosition: seedCursor)
        }

        // Track the stable fixed knuckle (middleMCP) for motion so touching fingertips never cause blur jumps.
        guard let frame, let rawAnchor = frame.anchorPoint() ?? frame.penTipPoint() else {
            var events: [GestureEvent] = []
            if case .dragging(let lastPoint, _, _) = leftState {
                events.append(.leftDragEnded(lastPoint))
                lastGlideEndTime = timestamp
            } else if case .gliding = leftState {
                lastGlideEndTime = timestamp
            }
            leftState = .open
            rightState = .open
            tracker.liftHand()
            filter.reset()
            return GestureUpdate(cursorPosition: currentCursor, visualState: .idle, progress: 0, events: events)
        }

        let leftRatio = frame.pinchRatio(between: .thumbTip, and: .indexTip)
        let rightRatio = frame.pinchRatio(between: .thumbTip, and: .middleTip)
        var events: [GestureEvent] = []
        var visualState: CursorVisualState = .penReady
        var progress = 0.0

        switch leftState {
        case .open:
            tracker.liftHand()
            filter.reset()

            if let ratio = leftRatio, ratio <= config.closeThreshold {
                let smoothedStart = filter.filter(point: rawAnchor, timestamp: timestamp)
                let inPostGlideCooldown: Bool
                if let glideEnd = lastGlideEndTime, timestamp - glideEnd < config.postGlideClickCooldown {
                    inPostGlideCooldown = true
                } else {
                    inPostGlideCooldown = false
                }

                if inPostGlideCooldown {
                    // Immediate re-pinch right after gliding resumes gliding rather than firing an accidental click.
                    tracker.reset(cursorPosition: currentCursor)
                    _ = tracker.update(
                        normalizedAnchor: smoothedStart,
                        timestamp: timestamp,
                        displayBounds: displayBounds,
                        seedCursor: currentCursor
                    )
                    leftState = .gliding(openSince: nil, occludedSince: nil)
                    visualState = .penGliding
                    progress = 1.0
                } else {
                    let isSecondTap: Bool
                    if let prevTap = lastTapReleaseTime, timestamp - prevTap <= config.doubleTapWindow {
                        isSecondTap = true
                    } else {
                        isSecondTap = false
                    }
                    leftState = .pinchDown(
                        startTime: timestamp,
                        startAnchor: smoothedStart,
                        lockedCursor: currentCursor,
                        isSecondTap: isSecondTap
                    )
                    visualState = .leftPinched
                    progress = 0.35
                }
            }

        case .pinchDown(let startTime, let startAnchor, let lockedCursor, let isSecondTap):
            let smoothed = filter.filter(point: rawAnchor, timestamp: timestamp)
            let held = timestamp - startTime
            let movedNorm = hypot(smoothed.x - startAnchor.x, smoothed.y - startAnchor.y)

            // Only treat an EXPLICITLY observed open ratio (> openThreshold) as a tap release.
            // Brief fingertip occlusion (leftRatio == nil) must NEVER fire a phantom click.
            let explicitlyOpened = (leftRatio != nil) && (leftRatio! > config.openThreshold)

            if !explicitlyOpened {
                if movedNorm >= config.moveStartThresholdNormalized || held >= config.tapMaxDuration {
                    lastTapReleaseTime = nil
                    tracker.reset(cursorPosition: lockedCursor)
                    _ = tracker.update(
                        normalizedAnchor: startAnchor,
                        timestamp: startTime,
                        displayBounds: displayBounds,
                        seedCursor: lockedCursor
                    )
                    let nextCursor = tracker.update(
                        normalizedAnchor: smoothed,
                        timestamp: timestamp,
                        displayBounds: displayBounds,
                        seedCursor: lockedCursor
                    )
                    currentCursor = nextCursor

                    if isSecondTap {
                        leftState = .dragging(lastPoint: nextCursor, openSince: nil, occludedSince: nil)
                        events.append(.leftDragBegan(lockedCursor))
                        if hypot(nextCursor.x - lockedCursor.x, nextCursor.y - lockedCursor.y) >= 1.0 {
                            events.append(.leftDragMoved(nextCursor))
                        }
                        visualState = .dragging
                    } else {
                        leftState = .gliding(openSince: nil, occludedSince: nil)
                        visualState = .penGliding
                    }
                    progress = 1.0
                } else {
                    currentCursor = lockedCursor
                    visualState = .leftPinched
                    progress = min(max(held / max(config.tapMaxDuration, 0.01), 0.25), 0.95)
                }
            } else {
                // Explicitly opened quickly without moving -> Click or Double-Click at exact lockedCursor!
                currentCursor = lockedCursor
                if held >= config.minTapDuration {
                    if isSecondTap {
                        events.append(.leftDoubleClick(lockedCursor))
                        lastTapReleaseTime = nil
                        flashState = (.doubleClicked, timestamp + 0.25)
                        visualState = .doubleClicked
                    } else {
                        events.append(.leftClick(lockedCursor))
                        lastTapReleaseTime = timestamp
                        flashState = (.leftClicked, timestamp + 0.20)
                        visualState = .leftClicked
                    }
                } else {
                    visualState = .penReady
                }
                leftState = .open
                tracker.liftHand()
                filter.reset()
            }

        case .gliding(let openSince, let occludedSince):
            let evaluation = evaluateHoldRelease(
                ratio: leftRatio,
                openThreshold: config.openThreshold,
                openSince: openSince,
                occludedSince: occludedSince,
                timestamp: timestamp
            )
            if evaluation.shouldRelease {
                leftState = .open
                lastTapReleaseTime = nil
                lastGlideEndTime = timestamp
                tracker.liftHand()
                filter.reset()
                visualState = .penReady
            } else {
                // Freeze cursor the moment fingers begin opening so releasing never nudges off target.
                if evaluation.nextOpenSince == nil {
                    let smoothed = filter.filter(point: rawAnchor, timestamp: timestamp)
                    currentCursor = tracker.update(
                        normalizedAnchor: smoothed,
                        timestamp: timestamp,
                        displayBounds: displayBounds,
                        seedCursor: currentCursor
                    )
                }
                leftState = .gliding(
                    openSince: evaluation.nextOpenSince,
                    occludedSince: evaluation.nextOccludedSince
                )
                visualState = .penGliding
                progress = 1.0
            }

        case .dragging(let lastPoint, let openSince, let occludedSince):
            let evaluation = evaluateHoldRelease(
                ratio: leftRatio,
                openThreshold: config.openThreshold,
                openSince: openSince,
                occludedSince: occludedSince,
                timestamp: timestamp
            )
            if evaluation.shouldRelease {
                events.append(.leftDragEnded(currentCursor))
                leftState = .open
                lastTapReleaseTime = nil
                lastGlideEndTime = timestamp
                tracker.liftHand()
                filter.reset()
                visualState = .penReady
            } else {
                let smoothed = filter.filter(point: rawAnchor, timestamp: timestamp)
                let nextCursor = tracker.update(
                    normalizedAnchor: smoothed,
                    timestamp: timestamp,
                    displayBounds: displayBounds,
                    seedCursor: currentCursor
                )
                currentCursor = nextCursor
                leftState = .dragging(
                    lastPoint: nextCursor,
                    openSince: evaluation.nextOpenSince,
                    occludedSince: evaluation.nextOccludedSince
                )
                if hypot(nextCursor.x - lastPoint.x, nextCursor.y - lastPoint.y) >= 0.5 {
                    events.append(.leftDragMoved(nextCursor))
                }
                visualState = .dragging
                progress = 1.0
            }
        }

        // Right-click via quick thumb + middle pinch ONLY when index finger is explicitly visible & wide open,
        // and not immediately after a glide.
        if case .open = leftState {
            let postGlideSafe = lastGlideEndTime.map { timestamp - $0 >= config.postGlideClickCooldown } ?? true
            let leftClearlyOpen = (leftRatio ?? 0.0) > (config.openThreshold + 0.08)
            switch rightState {
            case .open:
                if postGlideSafe, leftClearlyOpen, let r = rightRatio, r <= config.rightCloseThreshold {
                    rightState = .pinched(startTime: timestamp, lockedCursor: currentCursor)
                    visualState = .rightPinched
                    progress = 0.7
                }
            case .pinched(let startTime, let lockedCursor):
                if let r = rightRatio, r > config.rightOpenThreshold {
                    if timestamp - startTime >= config.minTapDuration {
                        events.append(.rightClick(lockedCursor))
                        flashState = (.rightClicked, timestamp + 0.22)
                        visualState = .rightClicked
                    }
                    rightState = .open
                } else {
                    visualState = .rightPinched
                    progress = 1.0
                }
            }
        } else {
            rightState = .open
        }

        if visualState == .penReady, let flash = flashState {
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

    private func evaluateHoldRelease(
        ratio: Double?,
        openThreshold: Double,
        openSince: TimeInterval?,
        occludedSince: TimeInterval?,
        timestamp: TimeInterval
    ) -> (shouldRelease: Bool, nextOpenSince: TimeInterval?, nextOccludedSince: TimeInterval?) {
        guard let ratio else {
            // Fingertip temporarily occluded while tightly pinched -> stay gliding within occlusion grace window.
            let start = occludedSince ?? timestamp
            let expired = (timestamp - start) >= config.occlusionGraceDuration
            return (expired, nil, start)
        }

        if ratio > openThreshold {
            let start = openSince ?? timestamp
            let confirmed = (timestamp - start) >= config.glideReleaseConfirmDuration
            return (confirmed, start, nil)
        } else {
            return (false, nil, nil)
        }
    }
}
