@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import os

/// Available video capture device metadata.
public struct CameraDeviceInfo: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let isExternal: Bool

    public init(id: String, name: String, isExternal: Bool) {
        self.id = id
        self.name = name
        self.isExternal = isExternal
    }
}

/// Camera authorization state mirrored from `AVCaptureDevice`.
public enum CameraAuthorizationStatus: String, Sendable {
    case authorized
    case notDetermined
    case denied
    case restricted
}

/// Manages `AVCaptureSession` on a dedicated session queue and feeds frames sequentially
/// into `VisionHandTracker` on a serial high-priority capture queue.
public final class CameraCaptureService: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public typealias FrameHandler = @Sendable (HandFrame?, Double, Double) -> Void

    private let sessionQueue = DispatchQueue(label: "com.aircontrol.camera.session")
    private let frameQueue = DispatchQueue(
        label: "com.aircontrol.camera.frames",
        qos: .userInteractive,
        autoreleaseFrequency: .workItem
    )
    /// Up to two hands are detected so the tracker can stick with the controlling one.
    private let tracker = VisionHandTracker(maximumHandCount: 2)

    /// Wraps `FrameHandler` in a concrete struct so `OSAllocatedUnfairLock<State>` never
    /// applies generic closure reabstraction thunks on every `withLock` read (which otherwise
    /// accumulates one thunk wrapper per frame until stack overflow).
    private struct FrameHandlerBox: Sendable {
        var handler: FrameHandler?
        var lightingHandler: LightingHandler?
        var interruptionHandler: InterruptionHandler?
    }

    /// Called when capture stops on its own (camera unplugged, or a capture runtime error).
    public typealias InterruptionHandler = @Sendable (_ reason: String) -> Void
    /// Notification observers for the running session (session queue only).
    private var sessionObservers: [NSObjectProtocol] = []

    /// Called (on the capture queue) when the scene becomes too dark for reliable fingertips, or bright again.
    public typealias LightingHandler = @Sendable (_ isLowLight: Bool) -> Void

    /// Battery saver: when set, hand detection runs on every 3rd frame (~10 fps) — enough to notice
    /// a hand coming back or a fist to unlock, at a third of the cost.
    private let reducedRate = OSAllocatedUnfairLock(initialState: false)
    private var visionFrameCounter = 0

    public func setReducedRate(_ reduced: Bool) {
        reducedRate.withLock { $0 = reduced }
    }

    /// Forgets where the hand was (zoom window, controlling hand) so the next frame searches the
    /// whole image. Used when hand control wakes from the fist lock.
    public func resetHandTracking() {
        let tracker = self.tracker
        frameQueue.async { tracker.resetTracking() }
    }

    // Low-light detection state (capture queue only).
    private var frameCounter = 0
    private var smoothedLuma: Double = -1
    private var isLowLight = false
    /// Device in use (session queue only), for frame-duration changes.
    private var activeDevice: AVCaptureDevice?
    private var normalFrameDuration = CMTime(value: 1, timescale: 30)

    private var session: AVCaptureSession?
    private let frameHandlerLock = OSAllocatedUnfairLock<FrameHandlerBox>(initialState: FrameHandlerBox(handler: nil))
    private var lastFrameTimestamp: TimeInterval?
    private var smoothedFPS: Double = 0

    public override init() {
        super.init()
    }

    public static func authorizationStatus() -> CameraAuthorizationStatus {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        @unknown default:
            return .denied
        }
    }

    public static func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    public static func availableCameras() -> [CameraDeviceInfo] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
            mediaType: .video,
            position: .unspecified
        )
        return discovery.devices.map { device in
            CameraDeviceInfo(
                id: device.uniqueID,
                name: device.localizedName,
                isExternal: device.deviceType != .builtInWideAngleCamera
            )
        }
    }

    public func start(
        deviceID: String?,
        onLightingChange: LightingHandler? = nil,
        onInterruption: InterruptionHandler? = nil,
        onFrame: @escaping FrameHandler
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.stopInternal()
            self.frameHandlerLock.withLock {
                $0.handler = onFrame
                $0.lightingHandler = onLightingChange
                $0.interruptionHandler = onInterruption
            }
            let tracker = self.tracker
            // Frame-queue state is only ever touched on the frame queue (no data race with captureOutput).
            self.frameQueue.async { [weak self] in
                tracker.resetTracking()
                self?.lastFrameTimestamp = nil
                self?.smoothedFPS = 0
                self?.visionFrameCounter = 0
                self?.frameCounter = 0
                self?.smoothedLuma = -1
                self?.isLowLight = false
            }

            guard Self.authorizationStatus() == .authorized else {
                self.reportInterruption("Camera permission is off")
                return
            }

            let device: AVCaptureDevice?
            if let deviceID, let chosen = AVCaptureDevice(uniqueID: deviceID) {
                device = chosen
            } else {
                device = AVCaptureDevice.default(for: .video)
            }
            guard let captureDevice = device else {
                self.reportInterruption("No camera found")
                return
            }

            // Center Stage pans and zooms the picture to follow your face. Hand tracking turns
            // image motion into cursor motion, so a re-framing camera moves the pointer under a
            // still hand. Keep the frame fixed for AirControl (this doesn't affect other apps).
            if AVCaptureDevice.centerStageControlMode != .app {
                AVCaptureDevice.centerStageControlMode = .app
            }
            if AVCaptureDevice.isCenterStageEnabled {
                AVCaptureDevice.isCenterStageEnabled = false
            }

            let newSession = AVCaptureSession()
            newSession.beginConfiguration()
            if newSession.canSetSessionPreset(.vga640x480) {
                newSession.sessionPreset = .vga640x480
            } else if newSession.canSetSessionPreset(.medium) {
                newSession.sessionPreset = .medium
            }

            guard let input = try? AVCaptureDeviceInput(device: captureDevice),
                  newSession.canAddInput(input) else {
                newSession.commitConfiguration()
                self.reportInterruption("Couldn't start the camera (is another app using it?)")
                return
            }
            newSession.addInput(input)

            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            ]
            output.setSampleBufferDelegate(self, queue: self.frameQueue)

            guard newSession.canAddOutput(output) else {
                newSession.commitConfiguration()
                self.reportInterruption("Couldn't start the camera")
                return
            }
            newSession.addOutput(output)
            newSession.commitConfiguration()

            // Request the fastest frame rate the active format supports (up to 60 fps) for lower latency.
            // Use the range's own exact duration: many USB / virtual cameras advertise 29.97 or 59.94 fps,
            // and a rounded 1/30 s would fall outside the range, which AVFoundation answers with an
            // uncatchable exception.
            self.normalFrameDuration = captureDevice.activeVideoMaxFrameDuration
            if let bestRange = captureDevice.activeFormat.videoSupportedFrameRateRanges
                .max(by: { $0.maxFrameRate < $1.maxFrameRate }), bestRange.maxFrameRate >= 29.0 {
                var duration = bestRange.maxFrameRate <= 60.0 ? bestRange.minFrameDuration : CMTime(value: 1, timescale: 60)
                if CMTimeCompare(duration, bestRange.minFrameDuration) < 0 { duration = bestRange.minFrameDuration }
                if CMTimeCompare(duration, bestRange.maxFrameDuration) > 0 { duration = bestRange.maxFrameDuration }
                if (try? captureDevice.lockForConfiguration()) != nil {
                    captureDevice.activeVideoMinFrameDuration = duration
                    captureDevice.activeVideoMaxFrameDuration = duration
                    captureDevice.unlockForConfiguration()
                    self.normalFrameDuration = duration
                }
            }

            self.session = newSession
            self.activeDevice = captureDevice
            let center = NotificationCenter.default
            self.sessionObservers = [
                center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: captureDevice, queue: nil) { [weak self] _ in
                    self?.reportInterruption("Camera disconnected")
                },
                center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: newSession, queue: nil) { [weak self] _ in
                    self?.reportInterruption("Camera stopped unexpectedly")
                },
            ]
            newSession.startRunning()
        }
    }

    public func stop() {
        sessionQueue.async { [weak self] in
            self?.stopInternal()
        }
    }

    private func reportInterruption(_ reason: String) {
        let handler = frameHandlerLock.withLock { $0.interruptionHandler }
        handler?(reason)
    }

    private func stopInternal() {
        sessionObservers.forEach { NotificationCenter.default.removeObserver($0) }
        sessionObservers = []
        frameHandlerLock.withLock { $0.handler = nil; $0.lightingHandler = nil; $0.interruptionHandler = nil }
        activeDevice = nil
        if let existing = session {
            existing.stopRunning()
            for input in existing.inputs {
                existing.removeInput(input)
            }
            for output in existing.outputs {
                existing.removeOutput(output)
            }
            session = nil
        }
        lastFrameTimestamp = nil
        smoothedFPS = 0
    }

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        // Host uptime: same clock as sample-buffer presentation timestamps.
        let now = ProcessInfo.processInfo.systemUptime
        if let prev = lastFrameTimestamp {
            let dt = now - prev
            if dt > 0.001 {
                let instantFPS = 1.0 / dt
                smoothedFPS = smoothedFPS == 0 ? instantFPS : (smoothedFPS * 0.8 + instantFPS * 0.2)
            }
        }
        lastFrameTimestamp = now

        visionFrameCounter &+= 1
        if reducedRate.withLock({ $0 }), visionFrameCounter % 3 != 0 {
            updateLighting(pixelBuffer)
            return
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        // Built-in cameras stamp frames on the host clock (same as `now`); some external / virtual
        // cameras don't. Gesture timing mixes frame times with `now`, so only trust a PTS that agrees.
        let ptsSeconds = pts.isValid ? CMTimeGetSeconds(pts) : .nan
        let timestamp = (ptsSeconds.isFinite && abs(ptsSeconds - now) < 0.5) ? ptsSeconds : now
        // Drain Vision's autoreleased objects every frame so pixel buffers return to the pool promptly.
        let result = autoreleasepool {
            tracker.detectHandWithTiming(in: pixelBuffer, timestamp: timestamp)
        }

        updateLighting(pixelBuffer)

        let fps = smoothedFPS
        let handler = frameHandlerLock.withLock { $0.handler }
        handler?(result.frame, fps, result.inferenceMs)
    }

    // MARK: Low light

    /// Mean brightness (video-range luma, 16 = black … 235 = white) is sampled a few times a second.
    /// In a dim room the camera is allowed to slow to 20 fps so it can expose longer: a brighter,
    /// cleaner image matters more for fingertips than the last few frames per second.
    private static let lowLightEnterLuma = 52.0
    private static let lowLightExitLuma = 70.0

    private func updateLighting(_ pixelBuffer: CVPixelBuffer) {
        frameCounter &+= 1
        guard frameCounter % 6 == 0, let luma = Self.meanLuma(pixelBuffer) else { return }
        smoothedLuma = smoothedLuma < 0 ? luma : smoothedLuma * 0.8 + luma * 0.2
        let nowLow = isLowLight ? smoothedLuma < Self.lowLightExitLuma : smoothedLuma < Self.lowLightEnterLuma
        guard nowLow != isLowLight else { return }
        isLowLight = nowLow
        frameHandlerLock.withLock { $0.lightingHandler }?(nowLow)
        sessionQueue.async { [weak self] in self?.applyLowLightFrameRate(nowLow) }
    }

    private func applyLowLightFrameRate(_ lowLight: Bool) {
        guard let device = activeDevice else { return }
        let slowest = CMTime(value: 1, timescale: 20)
        let target = lowLight ? slowest : normalFrameDuration
        let supported = device.activeFormat.videoSupportedFrameRateRanges.contains {
            CMTimeCompare(target, $0.maxFrameDuration) <= 0 && CMTimeCompare(target, $0.minFrameDuration) >= 0
        } && CMTimeCompare(target, device.activeVideoMinFrameDuration) >= 0
        guard supported, (try? device.lockForConfiguration()) != nil else { return }
        device.activeVideoMaxFrameDuration = target
        device.unlockForConfiguration()
    }

    /// Averages a sparse grid of the luma plane (~1,200 samples): negligible cost.
    static func meanLuma(_ pixelBuffer: CVPixelBuffer) -> Double? {
        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 1 else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0
        var count = 0
        for y in stride(from: 8, to: height, by: 16) {
            let row = bytes + y * rowBytes
            for x in stride(from: 8, to: width, by: 16) {
                sum += Int(row[x])
                count += 1
            }
        }
        return count > 0 ? Double(sum) / Double(count) : nil
    }
}
