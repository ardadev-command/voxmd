import Testing
import VoxMDCore
@testable import VoxMDAudio

@Suite struct MiniaudioRecorderTests {
    @Test func stoppingWithoutStartingFails() async {
        let recorder = MiniaudioRecorder()
        await #expect(throws: AudioCaptureError.notRecording) { try await recorder.stop() }
    }

    @Test func errorCodesMapToReadableErrors() {
        #expect(MiniaudioRecorder.error(for: 1, device: "USB Mic") == .deviceNotFound("USB Mic"))
        #expect(MiniaudioRecorder.error(for: 2, device: "default") == .openFailed)
        #expect(MiniaudioRecorder.error(for: 3, device: "default") == .startFailed)
        #expect(AudioCaptureError.deviceNotFound("USB Mic").description.contains("USB Mic"))
    }

    @Test func listingDevicesDoesNotCrashWithoutHardware() {
        // CI machines have no audio devices; the call must simply return a (possibly empty) list.
        _ = MiniaudioRecorder.inputDeviceNames()
    }
}
