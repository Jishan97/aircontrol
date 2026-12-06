import Darwin
import Foundation
import os

#if DEBUG

/// Detects main-thread stalls and records *where* the main thread was stuck.
///
/// A background thread pings the main queue every ~15 ms. When a ping goes unanswered for longer
/// than `stallThreshold`, it briefly suspends the main thread, copies its frame-pointer chain (no
/// allocation or locks while suspended), resumes it, and later symbolicates the most frequent stack.
/// One line per stall goes to `onStall`, which is called on the watchdog thread (so a report can be
/// written even while the main thread is still hung).
final class MainThreadWatchdog: @unchecked Sendable {
    struct Stall: Sendable {
        let durationMs: Double
        let section: String
        let frames: [String]
    }

    private struct State {
        var section: StaticString = "runloop"
        var armed = false
        var pingOutstanding = false
        var pingSentAt: TimeInterval = 0
        var lastAnswer: TimeInterval = 0
        /// Identifies the outstanding ping, so a stale answer (from before a restart) is ignored.
        var pingSeq: UInt64 = 0
        /// Bumped by every start(): an older watchdog thread that wakes late exits instead of running.
        var generation = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let mainThreadPort: thread_act_t
    private let stallThreshold: TimeInterval
    private let onStall: @Sendable (Stall) -> Void
    private var thread: Thread?

    /// Must be created on the main thread.
    init(stallThreshold: TimeInterval = 0.07, onStall: @escaping @Sendable (Stall) -> Void) {
        precondition(Thread.isMainThread)
        mainThreadPort = mach_thread_self()
        self.stallThreshold = stallThreshold
        self.onStall = onStall
    }

    deinit {
        mach_port_deallocate(mach_task_self_, mainThreadPort)
    }

    @MainActor
    func start() {
        guard thread == nil else { return }
        let generation = state.withLock { s -> Int in
            s.armed = true
            s.pingOutstanding = false
            s.generation += 1
            return s.generation
        }
        let t = Thread { [weak self] in self?.run(generation: generation) }
        t.name = "AirControl.MainThreadWatchdog"
        // Must not be lower priority than main: a preempted watchdog between suspend/resume
        // would itself freeze the main thread.
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
    }

    @MainActor
    func stop() {
        state.withLock { $0.armed = false; $0.generation += 1 }
        thread?.cancel()
        thread = nil
    }

    /// Labels what the main thread is doing, so a stall can be attributed even without symbols.
    func enter(_ section: StaticString) {
        state.withLock { $0.section = section }
    }

    func leave() {
        state.withLock { $0.section = "runloop" }
    }

    private func answerPing(generation: Int, seq: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        state.withLock { s in
            guard s.generation == generation, s.pingSeq == seq else { return }
            s.pingOutstanding = false
            s.lastAnswer = now
        }
    }

    private func run(generation: Int) {
        let maxDepth = 48
        let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: maxDepth)
        defer { buffer.deallocate() }
        var stallStart: TimeInterval?
        var sections: [String: Int] = [:]
        var stacks: [[UInt]: Int] = [:]
        var samplesThisStall = 0
        let maxSamplesPerStall = 12
        var reportedLongStall = false

        func resetStall() {
            stallStart = nil
            samplesThisStall = 0
            reportedLongStall = false
            sections.removeAll(keepingCapacity: true)
            stacks.removeAll(keepingCapacity: true)
        }

        while true {
            usleep(15_000)
            let now = ProcessInfo.processInfo.systemUptime
            let snapshot = state.withLock { s -> (current: Bool, outstanding: Bool, sentAt: TimeInterval, answeredAt: TimeInterval, section: StaticString) in
                let current = !Thread.current.isCancelled && s.armed && s.generation == generation
                return (current, s.pingOutstanding, s.pingSentAt, s.lastAnswer, s.section)
            }
            guard snapshot.current else { break }

            if !snapshot.outstanding {
                // Previous ping answered: if we were in a stall, it just ended.
                if let start = stallStart {
                    let duration = (snapshot.answeredAt - start) * 1000
                    let topSection = sections.max { $0.value < $1.value }?.key ?? "?"
                    let topStack = stacks.max { $0.value < $1.value }?.key ?? []
                    let alreadyReported = reportedLongStall
                    resetStall()
                    if !alreadyReported {
                        onStall(Stall(durationMs: duration, section: topSection, frames: Self.symbolicate(topStack)))
                    }
                }
                // Arm the next ping only after reporting, so symbolication time can't count against it.
                // Re-check ownership atomically: a stop()/start() may have happened while reporting,
                // and arming a ping for a dead generation would wedge the new one.
                let seq: UInt64? = state.withLock { s in
                    guard !Thread.current.isCancelled, s.armed, s.generation == generation else { return nil }
                    s.pingSeq &+= 1
                    s.pingOutstanding = true
                    s.pingSentAt = ProcessInfo.processInfo.systemUptime
                    return s.pingSeq
                }
                guard let seq else { break }
                DispatchQueue.main.async { [weak self] in self?.answerPing(generation: generation, seq: seq) }
                continue
            }

            let age = now - snapshot.sentAt
            guard age >= stallThreshold else { continue }
            if stallStart == nil { stallStart = snapshot.sentAt }
            sections["\(snapshot.section)", default: 0] += 1
            // A handful of samples identifies the culprit; don't keep suspending main.
            if samplesThisStall < maxSamplesPerStall {
                samplesThisStall += 1
                let depth = captureMainStack(into: buffer, maxDepth: maxDepth)
                if depth > 0 {
                    let key = Array(UnsafeBufferPointer(start: buffer, count: depth))
                    stacks[key, default: 0] += 1
                }
            }
            // Report very long stalls (menu tracking, modal, real hang) without waiting for recovery.
            if age > 2.0, !reportedLongStall, let start = stallStart {
                reportedLongStall = true
                let topSection = sections.max { $0.value < $1.value }?.key ?? "?"
                let topStack = stacks.max { $0.value < $1.value }?.key ?? []
                onStall(Stall(durationMs: (now - start) * 1000, section: topSection + " (ongoing)", frames: Self.symbolicate(topStack)))
            }
        }
    }

    /// Suspends the main thread just long enough to copy its PC/LR and frame-pointer chain.
    /// Nothing in here allocates or takes locks while the main thread is suspended.
    private func captureMainStack(into buffer: UnsafeMutablePointer<UInt>, maxDepth: Int) -> Int {
        #if arch(arm64)
        guard thread_suspend(mainThreadPort) == KERN_SUCCESS else { return 0 }
        defer { thread_resume(mainThreadPort) }

        var threadState = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<UInt32>.size)
        let kr = withUnsafeMutablePointer(to: &threadState) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(mainThreadPort, ARM_THREAD_STATE64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }

        let mask: UInt = 0x0000_7FFF_FFFF_FFFF // strip pointer-authentication bits
        var depth = 0
        buffer[depth] = UInt(threadState.__pc) & mask; depth += 1
        buffer[depth] = UInt(threadState.__lr) & mask; depth += 1
        var fp = UInt(threadState.__fp) & mask
        while depth < maxDepth, fp != 0, fp & 0x7 == 0 {
            var frame = (next: UInt(0), ret: UInt(0))
            var readSize: vm_size_t = 0
            let ok = withUnsafeMutableBytes(of: &frame) { raw in
                vm_read_overwrite(mach_task_self_, vm_address_t(fp), vm_size_t(16),
                                  vm_address_t(UInt(bitPattern: raw.baseAddress)), &readSize) == KERN_SUCCESS
            }
            guard ok, readSize == 16 else { break }
            let ret = frame.ret & mask
            if ret == 0 { break }
            buffer[depth] = ret; depth += 1
            let next = frame.next & mask
            // Frames must walk up the stack, and stay within a sane distance (corrupt chain guard).
            if next <= fp || next - fp > 8 * 1024 * 1024 { break }
            fp = next
        }
        return depth
        #else
        return 0
        #endif
    }

    private static func symbolicate(_ addresses: [UInt]) -> [String] {
        var result: [String] = []
        var lastLine = ""
        for address in addresses.prefix(40) {
            var info = Dl_info()
            guard let pointer = UnsafeRawPointer(bitPattern: address), dladdr(pointer, &info) != 0 else {
                continue
            }
            let image = info.dli_fname.map { String(cString: $0) }.map { ($0 as NSString).lastPathComponent } ?? "?"
            let base = UInt(bitPattern: info.dli_fbase)
            guard address >= base else { continue }
            let line: String
            if let sym = info.dli_sname {
                line = "\(image)`\(String(cString: sym))"
            } else {
                // No symbol (e.g. stripped app code): keep the image offset for `atos`.
                line = String(format: "%@+0x%lx", image, address - base)
            }
            if line != lastLine { result.append(line) }
            lastLine = line
        }
        return result
    }
}

#else

/// Release builds: no stall sampling at all (no thread suspension, no Mach thread APIs in the
/// binary). Same API as the debug watchdog so call sites don't change.
final class MainThreadWatchdog: @unchecked Sendable {
    struct Stall: Sendable {
        let durationMs: Double
        let section: String
        let frames: [String]
    }

    init(stallThreshold: TimeInterval = 0.07, onStall: @escaping @Sendable (Stall) -> Void) {}
    @MainActor func start() {}
    @MainActor func stop() {}
    @inline(__always) func enter(_ section: StaticString) {}
    @inline(__always) func leave() {}
}

#endif
