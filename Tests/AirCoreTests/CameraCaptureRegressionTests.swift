import AirCore
import Foundation
import os
import Testing

@Suite("CameraCaptureRegression")
struct CameraCaptureRegressionTests {
    private struct Box: Sendable {
        var handler: CameraCaptureService.FrameHandler?
    }

    @Test("Reading boxed FrameHandler from OSAllocatedUnfairLock 10,000 times does not accumulate recursion thunks")
    func boxedHandlerDoesNotOverflowStack() {
        let counter = OSAllocatedUnfairLock<Int>(initialState: 0)
        let lock = OSAllocatedUnfairLock<Box>(initialState: Box(handler: { _, _, _ in
            counter.withLock { $0 += 1 }
        }))

        // Unboxed OSAllocatedUnfairLock<FrameHandler?> crashed around ~4,750 iterations on macOS arm64.
        for _ in 0..<10_000 {
            let handler = lock.withLock { $0.handler }
            handler?(nil, 30.0, 4.0)
        }

        #expect(counter.withLock { $0 } == 10_000)
    }
}
