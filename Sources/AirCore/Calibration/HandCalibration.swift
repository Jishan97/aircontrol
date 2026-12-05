import CoreGraphics
import Foundation

/// Personalized hand-tracking calibration saved per user.
public struct CalibrationProfile: Sendable, Codable, Equatable {
    public let openPinchRatio: Double
    public let closedPinchRatio: Double
    public let closeThreshold: Double
    public let openThreshold: Double
    public let comfortPadBounds: ActiveZone
    public let recommendedSensitivity: Double
    public let calibratedAt: Date

    public init(
        openPinchRatio: Double,
        closedPinchRatio: Double,
        closeThreshold: Double,
        openThreshold: Double,
        comfortPadBounds: ActiveZone,
        recommendedSensitivity: Double,
        calibratedAt: Date = Date()
    ) {
        self.openPinchRatio = openPinchRatio
        self.closedPinchRatio = closedPinchRatio
        self.closeThreshold = closeThreshold
        self.openThreshold = openThreshold
        self.comfortPadBounds = comfortPadBounds
        self.recommendedSensitivity = recommendedSensitivity
        self.calibratedAt = calibratedAt
    }

    public var summaryText: String {
        String(
            format: "Calibrated · Pinch %.2f (open %.2f / closed %.2f) · Speed %.1fx",
            closeThreshold,
            openPinchRatio,
            closedPinchRatio,
            recommendedSensitivity
        )
    }
}

/// Interactive step state for the 3-step (~5s) personal calibration flow.
public enum CalibrationPhase: Sendable, Equatable {
    case idle
    case step1OpenPoint(progress: Double)
    case step2FirmPinch(waitingForPinch: Bool, progress: Double)
    case step3ComfortPad(progress: Double, liveBounds: ActiveZone?)
    case completed(CalibrationProfile)
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .step1OpenPoint, .step2FirmPinch, .step3ComfortPad:
            return true
        default:
            return false
        }
    }

    public var title: String {
        switch self {
        case .idle:
            return "Ready to calibrate"
        case .step1OpenPoint:
            return "Step 1 of 3 · Point naturally (☝️) and hold steady"
        case .step2FirmPinch(let waiting, _):
            return waiting
                ? "Step 2 of 3 · Now pinch thumb + index firmly (🤏) and hold"
                : "Step 2 of 3 · Hold your pinch steady…"
        case .step3ComfortPad:
            return "Step 3 of 3 · Draw a small comfortable box (your Air Trackpad)"
        case .completed:
            return "Calibration complete!"
        case .failed(let message):
            return message
        }
    }

    public var progress: Double {
        switch self {
        case .idle, .failed:
            return 0
        case .step1OpenPoint(let p):
            return p / 3.0
        case .step2FirmPinch(_, let p):
            return (1.0 + p) / 3.0
        case .step3ComfortPad(let p, _):
            return (2.0 + p) / 3.0
        case .completed:
            return 1.0
        }
    }
}

/// Deterministic, frame-driven 3-step calibration state machine.
public struct CalibrationSession: Sendable {
    public private(set) var phase: CalibrationPhase = .idle

    private let openDuration: TimeInterval = 1.2
    private let pinchDuration: TimeInterval = 1.0
    private let padDuration: TimeInterval = 2.2

    private var stepStartTime: TimeInterval?
    private var openSamples: [Double] = []
    private var closedSamples: [Double] = []
    private var measuredOpenRatio: Double = 0.70
    private var measuredClosedRatio: Double = 0.20
    private var computedCloseThreshold: Double = 0.25
    private var computedOpenThreshold: Double = 0.37

    private var padLeadInStart: TimeInterval?
    private var padPoints: [CGPoint] = []

    public init() {}

    public mutating func start() {
        stepStartTime = nil
        openSamples = []
        closedSamples = []
        padLeadInStart = nil
        padPoints = []
        phase = .step1OpenPoint(progress: 0)
    }

    public mutating func cancel() {
        stepStartTime = nil
        openSamples = []
        closedSamples = []
        padLeadInStart = nil
        padPoints = []
        phase = .idle
    }

    @discardableResult
    public mutating func ingest(frame: HandFrame?, timestamp: TimeInterval) -> CalibrationPhase {
        guard phase.isActive else { return phase }
        guard let frame else { return phase }

        switch phase {
        case .step1OpenPoint:
            guard let ratio = frame.pinchRatio(between: .thumbTip, and: .indexTip) else {
                return phase
            }
            if stepStartTime == nil {
                stepStartTime = timestamp
            }
            openSamples.append(ratio)
            let elapsed = max(0, timestamp - (stepStartTime ?? timestamp))
            let progress = min(elapsed / openDuration, 1.0)
            if elapsed >= openDuration && openSamples.count >= 8 {
                measuredOpenRatio = Self.median(openSamples)
                stepStartTime = nil
                closedSamples = []
                phase = .step2FirmPinch(waitingForPinch: true, progress: 0)
            } else {
                phase = .step1OpenPoint(progress: progress)
            }

        case .step2FirmPinch:
            guard let ratio = frame.pinchRatio(between: .thumbTip, and: .indexTip) else {
                return phase
            }
            // Wait until the user brings thumb + index visibly closer before counting the 1.0s hold.
            let pinchEngageCutoff = max(measuredOpenRatio * 0.78, 0.36)
            if stepStartTime == nil {
                if ratio <= pinchEngageCutoff {
                    stepStartTime = timestamp
                    closedSamples.append(ratio)
                    phase = .step2FirmPinch(waitingForPinch: false, progress: 0.05)
                } else {
                    phase = .step2FirmPinch(waitingForPinch: true, progress: 0)
                }
                return phase
            }

            closedSamples.append(ratio)
            let elapsed = max(0, timestamp - (stepStartTime ?? timestamp))
            let progress = min(elapsed / pinchDuration, 1.0)
            if elapsed >= pinchDuration && closedSamples.count >= 6 {
                measuredClosedRatio = Self.median(closedSamples)
                let gap = measuredOpenRatio - measuredClosedRatio
                guard gap >= 0.08 else {
                    phase = .failed("Open (\(String(format: "%.2f", measuredOpenRatio))) and pinched (\(String(format: "%.2f", measuredClosedRatio))) were too close — pinch firmly and retry.")
                    return phase
                }
                let closeT = min(max(measuredClosedRatio + gap * 0.36, 0.14), 0.36)
                let openT = min(max(measuredClosedRatio + gap * 0.64, closeT + 0.08), 0.60)
                computedCloseThreshold = closeT
                computedOpenThreshold = openT

                stepStartTime = nil
                padLeadInStart = timestamp
                padPoints = []
                phase = .step3ComfortPad(progress: 0, liveBounds: nil)
            } else {
                phase = .step2FirmPinch(waitingForPinch: false, progress: progress)
            }

        case .step3ComfortPad:
            guard let ptr = frame.indexPointerPoint() else { return phase }
            let ratio = frame.pinchRatio(between: .thumbTip, and: .indexTip) ?? measuredOpenRatio

            // Short lead-in until user releases the pinch from Step 2 (or 0.5s elapses).
            if stepStartTime == nil {
                let leadElapsed = timestamp - (padLeadInStart ?? timestamp)
                if ratio >= computedOpenThreshold * 0.85 || leadElapsed >= 0.5 {
                    stepStartTime = timestamp
                } else {
                    return phase
                }
            }

            padPoints.append(ptr)
            let liveBounds = Self.computeBounds(from: padPoints)
            let elapsed = max(0, timestamp - (stepStartTime ?? timestamp))
            let progress = min(elapsed / padDuration, 1.0)

            if elapsed >= padDuration && padPoints.count >= 10 {
                let finalBounds = liveBounds ?? ActiveZone(minX: 0.35, maxX: 0.65, minY: 0.35, maxY: 0.65)
                let spanX = finalBounds.maxX - finalBounds.minX
                let spanY = finalBounds.maxY - finalBounds.minY
                let effectiveSpan = max(max(spanX, spanY), 0.10)
                let recommendedSpeed = min(max(0.50 / effectiveSpan, 1.30), 3.60)

                let profile = CalibrationProfile(
                    openPinchRatio: measuredOpenRatio,
                    closedPinchRatio: measuredClosedRatio,
                    closeThreshold: computedCloseThreshold,
                    openThreshold: computedOpenThreshold,
                    comfortPadBounds: finalBounds,
                    recommendedSensitivity: recommendedSpeed
                )
                phase = .completed(profile)
            } else {
                phase = .step3ComfortPad(progress: progress, liveBounds: liveBounds)
            }

        default:
            break
        }

        return phase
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

    private static func computeBounds(from points: [CGPoint]) -> ActiveZone? {
        guard !points.isEmpty else { return nil }
        var minX = 1.0
        var maxX = 0.0
        var minY = 1.0
        var maxY = 0.0
        for p in points {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        let cx = (minX + maxX) * 0.5
        let cy = (minY + maxY) * 0.5
        let halfW = max((maxX - minX) * 0.5, 0.06)
        let halfH = max((maxY - minY) * 0.5, 0.06)

        return ActiveZone(
            minX: min(max(cx - halfW, 0.05), 0.85),
            maxX: min(max(cx + halfW, 0.15), 0.95),
            minY: min(max(cy - halfH, 0.05), 0.85),
            maxY: min(max(cy + halfH, 0.15), 0.95)
        )
    }
}

/// Persists the user's `CalibrationProfile` in `UserDefaults`.
public enum CalibrationStore {
    private static let storageKey = "com.aircontrol.calibrationProfile.v1"

    public static func load() -> CalibrationProfile? {
        guard let data = UserDefaults.standard.data(forKey: storageKey) else {
            return nil
        }
        return try? JSONDecoder().decode(CalibrationProfile.self, from: data)
    }

    public static func save(_ profile: CalibrationProfile) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    public static func clear() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }
}
