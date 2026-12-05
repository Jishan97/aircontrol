import CoreVideo
import Testing
@testable import AirCore

@Suite("Low light detection")
struct LowLightTests {
    private func makeBuffer(luma: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer)
        let pixelBuffer = try #require(status == kCVReturnSuccess ? buffer : nil)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0))
        memset(base, Int32(luma), CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) * CVPixelBufferGetHeightOfPlane(pixelBuffer, 0))
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        return pixelBuffer
    }

    @Test func measuresDarkAndBrightFrames() throws {
        let dark = try #require(CameraCaptureService.meanLuma(try makeBuffer(luma: 30)))
        let bright = try #require(CameraCaptureService.meanLuma(try makeBuffer(luma: 150)))
        #expect(abs(dark - 30) < 0.5)
        #expect(abs(bright - 150) < 0.5)
    }
}
