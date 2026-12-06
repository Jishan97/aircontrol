import CoreGraphics
import Foundation

/// Personal tuning for the default Whole Hand style, measured from the user's own hand.
///
/// It sets how far the index finger has to dip to click and how close thumb and index must come
/// for a pinch. It never changes pointer speed: that stays the user's own choice.
public struct CalibrationProfile: Sendable, Codable, Equatable {
    /// Index-extension ratio (`indexTip↔wrist / middleTip↔wrist`) of the relaxed open hand.
    public let restingIndexRatio: Double
    /// Typical index-extension ratio at the bottom of a deliberate click dip.
    public let dippedIndexRatio: Double
    /// Value for `MouseHandConfig.indexDipThreshold` that puts the engine's adaptive click point
    /// partway between the relaxed and dipped finger.
    public let indexDipThreshold: Double
    /// Thumb+index pinch ratio of the relaxed open hand.
    public let openPinchRatio: Double
    /// Thumb+index pinch ratio of a firm pinch.
    public let closedPinchRatio: Double
    /// Pinch ratio at or below which a pinch starts (shortcut wheel, Index Finger clicks).
    public let pinchCloseThreshold: Double
    /// Pinch ratio at or above which a pinch ends.
    public let pinchOpenThreshold: Double
    public let calibratedAt: Date

    public init(
        restingIndexRatio: Double,
        dippedIndexRatio: Double,
        indexDipThreshold: Double,
        openPinchRatio: Double,
        closedPinchRatio: Double,
        pinchCloseThreshold: Double,
        pinchOpenThreshold: Double,
        calibratedAt: Date = Date()
    ) {
        self.restingIndexRatio = restingIndexRatio
        self.dippedIndexRatio = dippedIndexRatio
        self.indexDipThreshold = indexDipThreshold
        self.openPinchRatio = openPinchRatio
        self.closedPinchRatio = closedPinchRatio
        self.pinchCloseThreshold = pinchCloseThreshold
        self.pinchOpenThreshold = pinchOpenThreshold
        self.calibratedAt = calibratedAt
    }

    /// Plain-language summary for the app.
    public var summaryText: String {
        "Tuned to your hand on \(calibratedAt.formatted(date: .abbreviated, time: .omitted))"
    }

    /// The `indexDipThreshold` that makes the engine's adaptive click point land at `target`
    /// for a hand resting at `resting`. Mirrors `MouseHandEngine.effectiveIndexDipThreshold`
    /// (`resting - max(0.11, 0.90 - threshold)`), clamped to the range the app's slider offers.
    public static func dipThreshold(resting: Double, clickAt target: Double) -> Double {
        let drop = max(resting - target, MouseHandEngine.minimumIndexDipDrop)
        return min(max(0.90 - drop, dipThresholdRange.lowerBound), dipThresholdRange.upperBound)
    }

    /// Default pinch start / end ratios (shortcut wheel).
    public static let defaultPinchClose = 0.24
    public static let defaultPinchOpen = 0.36

    /// Pinch thresholds for a user whose firmest pinch reads `closed` and relaxed hand `relaxed`.
    /// Never looser than the defaults: a loose pinch opens the shortcut wheel by accident and
    /// blocks index-dip clicks whenever the thumb drifts near the index. It only loosens, up to
    /// 0.30, when the user's firmest pinch can't reach the default, and always stays clear of
    /// the relaxed hand.
    public static func pinchThresholds(closed: Double, relaxed: Double) -> (close: Double, open: Double) {
        let close = max(min(max(defaultPinchClose, closed + 0.05), 0.30, relaxed * 0.6), 0.12)
        let open = max(min(max(close + 0.12, defaultPinchOpen), relaxed - 0.04), close + 0.05)
        return (close, open)
    }

    /// The same profile with pinch thresholds re-derived by the current rules.
    public func withCurrentPinchRules() -> CalibrationProfile {
        let pinch = Self.pinchThresholds(closed: closedPinchRatio, relaxed: openPinchRatio)
        return CalibrationProfile(
            restingIndexRatio: restingIndexRatio,
            dippedIndexRatio: dippedIndexRatio,
            indexDipThreshold: indexDipThreshold,
            openPinchRatio: openPinchRatio,
            closedPinchRatio: closedPinchRatio,
            pinchCloseThreshold: pinch.close,
            pinchOpenThreshold: pinch.open,
            calibratedAt: calibratedAt
        )
    }

    /// Useful `indexDipThreshold` values: above 0.79 the engine's minimum dip takes over anyway.
    public static let dipThresholdRange: ClosedRange<Double> = 0.55...0.79
}

/// Steps of the guided calibration (about 10 seconds).
public enum CalibrationPhase: Sendable, Equatable {
    case idle
    /// Step 1: hold the hand open and relaxed.
    case relaxedHand(progress: Double, handVisible: Bool)
    /// Step 2: dip the index finger three times, like clicking.
    case indexDips(completed: Int, isDipping: Bool)
    /// Step 3: pinch thumb and index together and hold.
    case pinch(waitingForPinch: Bool, progress: Double)
    case completed(CalibrationProfile)
    case failed(String)

    public static let requiredDips = 3

    public var isActive: Bool {
        switch self {
        case .relaxedHand, .indexDips, .pinch:
            return true
        default:
            return false
        }
    }

    /// 1-based step number while active.
    public var stepNumber: Int? {
        switch self {
        case .relaxedHand: return 1
        case .indexDips: return 2
        case .pinch: return 3
        default: return nil
        }
    }

    public var title: String {
        switch self {
        case .idle:
            return "Tune AirControl to your hand"
        case .relaxedHand(_, let visible):
            return visible ? "Hold your hand open and relaxed" : "Raise your open hand in front of the camera"
        case .indexDips(let done, _):
            return "Dip your index finger, like a click (\(done) of \(Self.requiredDips))"
        case .pinch(let waiting, _):
            return waiting ? "Pinch your thumb and index finger together" : "Hold the pinch…"
        case .completed:
            return "Tuned to your hand"
        case .failed(let message):
            return message
        }
    }

    public var instruction: String {
        switch self {
        case .relaxedHand:
            return "Keep your fingers loose, the way you'd hold them while moving the pointer."
        case .indexDips:
            return "Bend just your index finger down and back up, the way you'd click. Keep the other fingers relaxed."
        case .pinch:
            return "Touch thumb and index fingertip firmly. This is the pinch that opens the shortcut wheel."
        case .completed:
            return "Clicks and pinches now match your hand. Try a click."
        default:
            return ""
        }
    }

    public var progress: Double {
        switch self {
        case .idle, .failed:
            return 0
        case .relaxedHand(let p, _):
            return p / 3.0
        case .indexDips(let done, _):
            return (1.0 + Double(done) / Double(Self.requiredDips)) / 3.0
        case .pinch(_, let p):
            return (2.0 + p) / 3.0
        case .completed:
            return 1.0
        }
    }
}

/// Deterministic, frame-driven calibration state machine. Uses the same finger measurements as
/// `MouseHandEngine`, so what it learns maps directly onto how clicks are detected.
public struct CalibrationSession: Sendable {
    public private(set) var phase: CalibrationPhase = .idle

    private let relaxedDuration: TimeInterval = 1.5
    private let pinchHoldDuration: TimeInterval = 0.8
    /// Give up on the dip step after this long without three dips.
    private let dipStepTimeout: TimeInterval = 25
    private let pinchStepTimeout: TimeInterval = 20

    private var stepStartTime: TimeInterval?
    private var restingIndexSamples: [Double] = []
    private var openPinchSamples: [Double] = []
    private var restingIndexRatio: Double = 0.90
    private var openPinchRatio: Double = 0.70

    private var dipMinimums: [Double] = []
    private var currentDipMinimum: Double?
    /// Consecutive frames below the dip line; one noisy frame is not a dip.
    private var framesBelowDipLine = 0
    private var dipStepStart: TimeInterval?

    private var pinchSamples: [Double] = []
    private var pinchStepStart: TimeInterval?

    public init() {}

    public mutating func start() {
        reset()
        phase = .relaxedHand(progress: 0, handVisible: false)
    }

    public mutating func cancel() {
        reset()
        phase = .idle
    }

    private mutating func reset() {
        stepStartTime = nil
        restingIndexSamples = []
        openPinchSamples = []
        dipMinimums = []
        currentDipMinimum = nil
        framesBelowDipLine = 0
        dipStepStart = nil
        pinchSamples = []
        pinchStepStart = nil
    }

    @discardableResult
    public mutating func ingest(frame: HandFrame?, timestamp: TimeInterval) -> CalibrationPhase {
        guard phase.isActive else { return phase }

        switch phase {
        case .relaxedHand:
            ingestRelaxed(frame: frame, timestamp: timestamp)
        case .indexDips:
            ingestDips(frame: frame, timestamp: timestamp)
        case .pinch:
            ingestPinch(frame: frame, timestamp: timestamp)
        default:
            break
        }
        return phase
    }

    // MARK: Step 1 · relaxed open hand

    private mutating func ingestRelaxed(frame: HandFrame?, timestamp: TimeInterval) {
        guard let frame else {
            // Hand left the frame: start the hold again when it comes back.
            stepStartTime = nil
            restingIndexSamples = []
            openPinchSamples = []
            phase = .relaxedHand(progress: 0, handVisible: false)
            return
        }
        let metrics = MouseHandEngine.measure(frame: frame)
        guard metrics.isOpenHand, let index = metrics.indexExtensionRatio,
              MouseHandEngine.restingIndexRange.contains(index) else {
            stepStartTime = nil
            restingIndexSamples = []
            openPinchSamples = []
            phase = .relaxedHand(progress: 0, handVisible: false)
            return
        }
        if stepStartTime == nil { stepStartTime = timestamp }
        restingIndexSamples.append(index)
        if let pinch = metrics.thumbIndexPinchRatio { openPinchSamples.append(pinch) }

        let elapsed = max(0, timestamp - (stepStartTime ?? timestamp))
        if elapsed >= relaxedDuration && restingIndexSamples.count >= 8 {
            restingIndexRatio = Self.median(restingIndexSamples)
            openPinchRatio = openPinchSamples.isEmpty ? 0.70 : Self.median(openPinchSamples)
            stepStartTime = nil
            dipStepStart = timestamp
            phase = .indexDips(completed: 0, isDipping: false)
        } else {
            phase = .relaxedHand(progress: min(elapsed / relaxedDuration, 1), handVisible: true)
        }
    }

    // MARK: Step 2 · three index dips

    private mutating func ingestDips(frame: HandFrame?, timestamp: TimeInterval) {
        if let start = dipStepStart, timestamp - start > dipStepTimeout {
            phase = .failed("Couldn't see three clear dips. Bend just your index finger a little further and try again.")
            return
        }
        guard let frame, let index = MouseHandEngine.measure(frame: frame).indexExtensionRatio else {
            // Hand gone or closed: an unfinished dip doesn't count.
            currentDipMinimum = nil
            framesBelowDipLine = 0
            phase = .indexDips(completed: dipMinimums.count, isDipping: false)
            return
        }
        // A dip must bend clearly past the smallest dip the engine can click on (0.11), held for
        // two frames, and ends once the finger is nearly straight again.
        let enterBelow = restingIndexRatio - (MouseHandEngine.minimumIndexDipDrop + 0.03)
        let exitAbove = restingIndexRatio - 0.06

        if let minimum = currentDipMinimum {
            if index >= exitAbove {
                dipMinimums.append(minimum)
                currentDipMinimum = nil
                framesBelowDipLine = 0
            } else {
                currentDipMinimum = min(minimum, index)
            }
        } else if index <= enterBelow {
            framesBelowDipLine += 1
            if framesBelowDipLine >= 2 { currentDipMinimum = index }
        } else {
            framesBelowDipLine = 0
        }

        if dipMinimums.count >= CalibrationPhase.requiredDips {
            pinchStepStart = timestamp
            stepStartTime = nil
            pinchSamples = []
            phase = .pinch(waitingForPinch: true, progress: 0)
        } else {
            phase = .indexDips(completed: dipMinimums.count, isDipping: currentDipMinimum != nil)
        }
    }

    // MARK: Step 3 · firm pinch

    private mutating func ingestPinch(frame: HandFrame?, timestamp: TimeInterval) {
        if let start = pinchStepStart, timestamp - start > pinchStepTimeout {
            phase = .failed("Couldn't see a pinch. Touch thumb and index fingertip together and try again.")
            return
        }
        guard let frame, let ratio = MouseHandEngine.measure(frame: frame).thumbIndexPinchRatio else {
            return
        }
        // A real pinch is clearly tighter than the relaxed hand.
        let engageBelow = min(openPinchRatio * 0.65, 0.30)
        guard ratio <= engageBelow else {
            stepStartTime = nil
            pinchSamples = []
            phase = .pinch(waitingForPinch: true, progress: 0)
            return
        }
        if stepStartTime == nil { stepStartTime = timestamp }
        pinchSamples.append(ratio)
        let elapsed = max(0, timestamp - (stepStartTime ?? timestamp))
        if elapsed >= pinchHoldDuration && pinchSamples.count >= 6 {
            phase = .completed(makeProfile(closedPinch: Self.median(pinchSamples)))
        } else {
            phase = .pinch(waitingForPinch: false, progress: min(elapsed / pinchHoldDuration, 1))
        }
    }

    private func makeProfile(closedPinch: Double) -> CalibrationProfile {
        let dipped = Self.median(dipMinimums)
        // Click halfway down the user's deliberate dip: deep enough to ignore finger jitter,
        // shallow enough that lazier everyday dips still reach it.
        let clickAt = dipped + (restingIndexRatio - dipped) * 0.5
        let dipThreshold = CalibrationProfile.dipThreshold(resting: restingIndexRatio, clickAt: clickAt)

        let pinch = CalibrationProfile.pinchThresholds(closed: closedPinch, relaxed: openPinchRatio)
        return CalibrationProfile(
            restingIndexRatio: restingIndexRatio,
            dippedIndexRatio: dipped,
            indexDipThreshold: dipThreshold,
            openPinchRatio: openPinchRatio,
            closedPinchRatio: closedPinch,
            pinchCloseThreshold: pinch.close,
            pinchOpenThreshold: pinch.open
        )
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) * 0.5
    }
}

/// Persists the user's `CalibrationProfile` in `UserDefaults`.
public enum CalibrationStore {
    /// v2: Whole Hand dip + pinch tuning. v1 (pinch + comfort pad + pointer speed) is discarded.
    private static let storageKey = "com.aircontrol.calibrationProfile.v2"
    private static let legacyKeys = ["com.aircontrol.calibrationProfile.v1"]

    public static func load() -> CalibrationProfile? {
        for key in legacyKeys { UserDefaults.standard.removeObject(forKey: key) }
        guard let data = UserDefaults.standard.data(forKey: storageKey) else {
            return nil
        }
        // Profiles saved by earlier builds may carry a pinch that is too loose.
        return (try? JSONDecoder().decode(CalibrationProfile.self, from: data))?.withCurrentPinchRules()
    }

    public static func save(_ profile: CalibrationProfile) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    public static func clear() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }
}
