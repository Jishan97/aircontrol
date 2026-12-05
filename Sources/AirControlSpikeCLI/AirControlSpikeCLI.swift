import AirCore
import CoreGraphics
import Foundation

@main
struct AirControlSpikeCLI {
    static func main() async {
        let args = Set(CommandLine.arguments.dropFirst())
        let runAllDefault = args.isEmpty

        if runAllDefault || args.contains("--check-permissions") {
            printPermissions()
        }

        if runAllDefault || args.contains("--check-dictation-apps") {
            printDictationApps()
        }

        if args.contains("--check-context") {
            printContext()
        }

        if runAllDefault || args.contains("--check-ai") {
            await runAICheck()
        }

        let argv = Array(CommandLine.arguments.dropFirst())
        if let i = argv.firstIndex(of: "--replay"), argv.indices.contains(i + 1) {
            replay(path: argv[i + 1])
        }

        if args.contains("--bench-tracking") {
            await benchTracking(seconds: 150)
        }
    }

    private static func printPermissions() {
        let cam = CameraCaptureService.authorizationStatus()
        let ax = CursorController.isAccessibilityTrusted()
        let cameras = CameraCaptureService.availableCameras()

        print("=== Permissions & Cameras ===")
        print("Camera authorization : \(cam.rawValue)")
        print("Accessibility trusted: \(ax)")
        if cameras.isEmpty {
            print("Available cameras    : (none detected)")
        } else {
            for camera in cameras {
                let kind = camera.isExternal ? "external/continuity" : "built-in"
                print("Camera               : \(camera.name) [\(kind)] id=\(camera.id)")
            }
        }
        print("")
    }

    private static func printDictationApps() {
        let apps = CursorController.detectDictationApps()
        print("=== Dictation Apps ===")
        for app in apps {
            let status = "\(app.isInstalled ? "installed" : "not installed"), \(app.isRunning ? "running" : "stopped")"
            print("- \(app.name) (\(app.bundleIdentifier)): \(status)")
            print("  Hint: \(app.defaultHint)")
        }
        print("")
    }

    private static func printContext() {
        let point = CursorController.currentMouseLocationCG()
        let ctx = AccessibilityContextReader.capture(at: point)
        print("=== Screen Context Under Cursor ===")
        print(ctx.promptSummary)
        print("Target chip: \(ctx.targetChipLabel)")
        print("")
    }

    private static func runAICheck() async {
        let availability = OnDeviceCommandPlanner.availability()
        print("=== On-Device FoundationModels Check ===")
        print("Availability: \(availability.statusDescription)")

        guard availability.isAvailable else {
            print("Skipping benchmark because on-device model is not available.")
            print("")
            return
        }

        print("Running 10-command Spike 5 benchmark...")
        let results = await OnDeviceCommandPlanner.runSpikeBenchmark()
        var passCount = 0
        var latencies: [Double] = []

        for (idx, item) in results.enumerated() {
            if item.passed { passCount += 1 }
            if item.latencyMs > 0 { latencies.append(item.latencyMs) }

            let status = item.passed ? "PASS" : "FAIL"
            let gotText: String
            if let cmd = item.planned {
                gotText = "\(cmd.action) target=\"\(cmd.target)\" dir=\"\(cmd.direction)\" confirm=\(cmd.requiresConfirmation)"
            } else {
                gotText = "ERROR: \(item.errorMessage ?? "unknown")"
            }
            print(
                String(
                    format: "%2d. [%-4@] \"%@\" | expected: %@ | got: %@ | %.0f ms",
                    idx + 1,
                    status,
                    item.utterance,
                    item.expectedDescription,
                    gotText,
                    item.latencyMs
                )
            )
        }

        let sortedLatencies = latencies.sorted()
        let medianLatency: Double
        if sortedLatencies.isEmpty {
            medianLatency = 0
        } else if sortedLatencies.count % 2 == 1 {
            medianLatency = sortedLatencies[sortedLatencies.count / 2]
        } else {
            let mid = sortedLatencies.count / 2
            medianLatency = (sortedLatencies[mid - 1] + sortedLatencies[mid]) / 2.0
        }

        print(
            String(
                format: "Summary: %d/%d passed (%.0f%%) | median latency: %.0f ms",
                passCount,
                results.count,
                results.isEmpty ? 0 : (Double(passCount) / Double(results.count)) * 100.0,
                medianLatency
            )
        )
        print("")
    }

    /// Runs the real camera + Vision pipeline headless and prints throughput every 10 s,
    /// so slow-downs over minutes (thermal throttling, leaks) show up as numbers.
    private static func benchTracking(seconds: Int) async {
        final class Stats: @unchecked Sendable {
            let lock = NSLock()
            var frames = 0, hands = 0, inference = 0.0, maxInference = 0.0, fps = 0.0
        }
        let stats = Stats()
        let service = CameraCaptureService()
        service.start(deviceID: nil) { frame, fps, ms in
            stats.lock.lock()
            stats.frames += 1
            if frame != nil { stats.hands += 1 }
            stats.inference += ms
            stats.maxInference = max(stats.maxInference, ms)
            stats.fps = fps
            stats.lock.unlock()
        }
        print("=== Tracking bench (\(seconds)s) ===")
        for tick in 1...(seconds / 10) {
            try? await Task.sleep(for: .seconds(10))
            let line: String = stats.lock.withLock {
            let n = max(stats.frames, 1)
            let text = String(format: "t=%3ds frames/s=%5.1f avgVision=%5.1fms maxVision=%5.1fms handSeen=%3.0f%%",
                              tick * 10, Double(stats.frames) / 10, stats.inference / Double(n), stats.maxInference,
                              Double(stats.hands) / Double(n) * 100)
            stats.frames = 0; stats.hands = 0; stats.inference = 0; stats.maxInference = 0
            return text
            }
            var info = rusage(); getrusage(RUSAGE_SELF, &info)
            print(line, String(format: "cpuTotal=%.1fs", Double(info.ru_utime.tv_sec + info.ru_stime.tv_sec)))
        }
        service.stop()
    }

    /// Re-runs a recorded session through `MouseHandEngine` and prints every state change and
    /// event, flagging frames where the replayed decision differs from what was recorded live.
    private static func replay(path: String) {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            print("Cannot read \(path)")
            return
        }
        let decoder = JSONDecoder()
        var engine = MouseHandEngine()
        let bounds = CursorMapper.mainDisplayBounds()
        var cursor = CGPoint(x: bounds.midX, y: bounds.midY)
        var lastState = ""
        var frames = 0, mismatches = 0
        var start: Double?
        var engineTime = 0.0
        print("=== Replay \((path as NSString).lastPathComponent) ===")
        for line in text.split(separator: "\n") {
            if line.hasPrefix("#") { print(line); continue }
            guard let rec = try? decoder.decode(RecordedFrame.self, from: Data(line.utf8)) else { continue }
            frames += 1
            if start == nil { start = rec.t }
            let t0 = CFAbsoluteTimeGetCurrent()
            let update = engine.process(frame: rec.frame, displayBounds: bounds, seedCursor: cursor, timestamp: rec.t)
            engineTime += CFAbsoluteTimeGetCurrent() - t0
            if let p = update.cursorPosition { cursor = p }
            let state = update.visualState.rawValue
            let rel = String(format: "%7.3fs", rec.t - (start ?? rec.t))
            if state != lastState || !update.events.isEmpty {
                let ev = update.events.map { "\($0)" }.joined(separator: ", ")
                print("\(rel) \(state)\(ev.isEmpty ? "" : " → " + ev)")
                lastState = state
            }
            if let recorded = rec.state, recorded != state {
                mismatches += 1
                if mismatches <= 20 { print("\(rel)   ≠ live engine said \(recorded)") }
            }
        }
        print(String(format: "frames=%d mismatches=%d engine=%.3fms/frame", frames, mismatches, engineTime / Double(max(frames, 1)) * 1000))
    }
}
