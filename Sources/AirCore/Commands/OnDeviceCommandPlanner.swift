import Foundation
import FoundationModels

public enum OnDeviceAIAvailability: Sendable, Equatable {
    case available
    case unavailable(String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    public var statusDescription: String {
        switch self {
        case .available:
            return "Available (Apple Intelligence ready)"
        case .unavailable(let reason):
            return "Unavailable: \(reason)"
        }
    }
}

public struct BenchmarkCase: Sendable {
    public let utterance: String
    public let expectedAction: String
    public let expectedDirection: String?
    public let expectedTargetSubstring: String?
    public let expectedConfirmation: Bool?

    public init(
        utterance: String,
        expectedAction: String,
        expectedDirection: String? = nil,
        expectedTargetSubstring: String? = nil,
        expectedConfirmation: Bool? = nil
    ) {
        self.utterance = utterance
        self.expectedAction = expectedAction
        self.expectedDirection = expectedDirection
        self.expectedTargetSubstring = expectedTargetSubstring
        self.expectedConfirmation = expectedConfirmation
    }
}

public struct BenchmarkResult: Sendable, Identifiable {
    public let id = UUID()
    public let utterance: String
    public let expectedDescription: String
    public let planned: PlannedCommand?
    public let latencyMs: Double
    public let passed: Bool
    public let errorMessage: String?

    public init(
        utterance: String,
        expectedDescription: String,
        planned: PlannedCommand?,
        latencyMs: Double,
        passed: Bool,
        errorMessage: String? = nil
    ) {
        self.utterance = utterance
        self.expectedDescription = expectedDescription
        self.planned = planned
        self.latencyMs = latencyMs
        self.passed = passed
        self.errorMessage = errorMessage
    }
}

/// Tier 1 command planner powered by Apple's on-device Foundation Models framework.
public struct OnDeviceCommandPlanner: Sendable {
    public init() {}

    public static func availability() -> OnDeviceAIAvailability {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .unavailable("Device not eligible for Apple Intelligence")
            case .appleIntelligenceNotEnabled:
                return .unavailable("Apple Intelligence is not enabled in System Settings")
            case .modelNotReady:
                return .unavailable("On-device model is still downloading or preparing")
            @unknown default:
                return .unavailable("Unknown availability reason")
            }
        }
    }

    public func plan(utterance: String, context: ScreenContext) async throws -> CommandPlanResult {
        let start = CFAbsoluteTimeGetCurrent()
        let session = LanguageModelSession(
            model: .default,
            instructions: Self.systemInstructions
        )

        let prompt = """
        User command: "\(utterance)"

        Pointer & Screen Context:
        \(context.promptSummary)
        """

        let response = try await session.respond(
            to: prompt,
            generating: PlannedCommand.self,
            options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 160)
        )
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        return CommandPlanResult(command: response.content, source: .onDeviceAI, latencyMs: elapsedMs)
    }

    /// Routes Tier 0 keyword commands instantly and falls back to Tier 1 on-device AI.
    public func route(utterance: String, context: ScreenContext) async throws -> CommandPlanResult {
        let start = CFAbsoluteTimeGetCurrent()
        if let matched = KeywordCommandMatcher.match(utterance) {
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return CommandPlanResult(command: matched, source: .keyword, latencyMs: elapsedMs)
        }
        return try await plan(utterance: utterance, context: context)
    }

    public static let spikeBenchmarkCases: [BenchmarkCase] = [
        BenchmarkCase(utterance: "close this", expectedAction: "close_window", expectedConfirmation: true),
        BenchmarkCase(utterance: "move this to the left half", expectedAction: "snap_window", expectedDirection: "left"),
        BenchmarkCase(utterance: "snap this right", expectedAction: "snap_window", expectedDirection: "right"),
        BenchmarkCase(utterance: "make this full screen", expectedAction: "fullscreen_window"),
        BenchmarkCase(utterance: "minimize this window", expectedAction: "minimize_window"),
        BenchmarkCase(utterance: "click Save", expectedAction: "press_element", expectedTargetSubstring: "Save"),
        BenchmarkCase(utterance: "open Safari", expectedAction: "open_app", expectedTargetSubstring: "Safari"),
        BenchmarkCase(utterance: "switch space to the right", expectedAction: "switch_space", expectedDirection: "right"),
        BenchmarkCase(utterance: "show mission control", expectedAction: "mission_control"),
        BenchmarkCase(utterance: "scroll down", expectedAction: "scroll", expectedDirection: "down"),
    ]

    public static func runSpikeBenchmark() async -> [BenchmarkResult] {
        let sampleContext = ScreenContext(
            frontAppName: "TextEdit",
            frontAppBundleID: "com.apple.TextEdit",
            windowUnderCursorTitle: "Untitled",
            windowUnderCursorApp: "TextEdit",
            elementRole: "AXWindow",
            elementTitle: "Untitled",
            elementDescription: "Document Window",
            cursorX: 640,
            cursorY: 420,
            visibleButtons: ["Save", "Cancel", "Share"]
        )

        let planner = OnDeviceCommandPlanner()
        var results: [BenchmarkResult] = []
        results.reserveCapacity(spikeBenchmarkCases.count)

        for testCase in spikeBenchmarkCases {
            var expectedParts = [testCase.expectedAction]
            if let dir = testCase.expectedDirection { expectedParts.append("dir=\(dir)") }
            if let tgt = testCase.expectedTargetSubstring { expectedParts.append("target~=\(tgt)") }
            if let conf = testCase.expectedConfirmation { expectedParts.append("confirm=\(conf)") }
            let expectedDesc = expectedParts.joined(separator: ", ")

            do {
                let result = try await planner.plan(utterance: testCase.utterance, context: sampleContext)
                let cmd = result.command
                var passed = cmd.action == testCase.expectedAction
                if let expectedDir = testCase.expectedDirection {
                    passed = passed && cmd.direction.lowercased() == expectedDir.lowercased()
                }
                if let expectedTarget = testCase.expectedTargetSubstring {
                    passed = passed && cmd.target.localizedCaseInsensitiveContains(expectedTarget)
                }
                if let expectedConfirm = testCase.expectedConfirmation {
                    passed = passed && (cmd.requiresConfirmation == expectedConfirm)
                }
                results.append(
                    BenchmarkResult(
                        utterance: testCase.utterance,
                        expectedDescription: expectedDesc,
                        planned: cmd,
                        latencyMs: result.latencyMs,
                        passed: passed
                    )
                )
            } catch {
                results.append(
                    BenchmarkResult(
                        utterance: testCase.utterance,
                        expectedDescription: expectedDesc,
                        planned: nil,
                        latencyMs: 0,
                        passed: false,
                        errorMessage: error.localizedDescription
                    )
                )
            }
        }

        return results
    }

    private static let systemInstructions = """
    You map a macOS user's short spoken/typed desktop command plus pointer context into a single PlannedCommand.
    Rules:
    - "this" or "this window" refers to the window under the cursor in the context.
    - Closing a window, quitting an app, or deleting items must set action="close_window" (or appropriate) with requiresConfirmation=true.
    - Moving or snapping a window to half/corner/center uses action="snap_window" with direction in left, right, top, bottom, full, or center.
    - Making a window full screen uses action="fullscreen_window".
    - Minimizing a window uses action="minimize_window".
    - Clicking a named UI button from Visible buttons/menus uses action="press_element" and target set to that exact button label.
    - Opening an application uses action="open_app" and target set to the app name.
    - Switching macOS Spaces / desktops uses action="switch_space" and direction left or right.
    - Mission Control uses action="mission_control".
    - Scrolling uses action="scroll" and direction up, down, left, or right.
    - If truly unrelated or impossible, use action="unknown".
    """
}
