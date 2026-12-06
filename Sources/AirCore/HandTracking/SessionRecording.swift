import Foundation

/// One line of a hand-tracking session recording (JSON Lines). Recordings let gesture bugs be
/// replayed exactly, offline, through the real engines (`AirControlSpikeCLI --replay <file>`).
public struct RecordedFrame: Codable, Sendable {
    /// Host-uptime timestamp used for gesture timing.
    public let t: Double
    public let frame: HandFrame?
    /// `CursorVisualState` the live engine produced for this frame.
    public let state: String?
    /// Gesture events the live engine emitted for this frame.
    public let events: [String]?

    public init(t: Double, frame: HandFrame?, state: String?, events: [String]?) {
        self.t = t
        self.frame = frame
        self.state = state
        self.events = events
    }
}

/// Appends `RecordedFrame`s to a file on a background queue (never blocks the main thread).
public final class SessionRecorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.aircontrol.session-recorder", qos: .utility)
    private var handle: FileHandle?
    private let encoder = JSONEncoder()
    private var bytesWritten = 0
    public static let maxBytes = 25 * 1024 * 1024

    public init() {}

    public static var recordingsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AirControl/Recordings", isDirectory: true)
    }

    /// Starts a new recording file and returns its URL. The first line is a `#` header comment.
    @discardableResult
    public func start(header: String) -> URL {
        let dir = Self.recordingsDirectory
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = dir.appendingPathComponent("session-\(stamp).jsonl")
        queue.async { [self] in
            try? handle?.close()
            try? FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            let headerData = Data("# \(header)\n".utf8)
            FileManager.default.createFile(atPath: url.path, contents: headerData, attributes: [.posixPermissions: 0o600])
            handle = try? FileHandle(forWritingTo: url)
            _ = try? handle?.seekToEnd()
            bytesWritten = headerData.count
        }
        return url
    }

    public func record(_ frame: RecordedFrame) {
        queue.async { [self] in
            guard let handle, var data = try? encoder.encode(frame) else { return }
            data.append(0x0A)
            // Hard cap so a forgotten recording can't fill the disk (~10 minutes of tracking).
            guard bytesWritten + data.count <= Self.maxBytes else {
                try? handle.close()
                self.handle = nil
                return
            }
            try? handle.write(contentsOf: data)
            bytesWritten += data.count
        }
    }

    public func stop() {
        queue.async { [self] in
            try? handle?.close()
            handle = nil
        }
    }
}
