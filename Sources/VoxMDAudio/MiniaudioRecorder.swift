import CMiniaudio
import Foundation
import VoxMDCore

public enum AudioCaptureError: Error, Equatable, CustomStringConvertible {
    case alreadyRecording
    case notRecording
    case deviceNotFound(String)
    case openFailed
    case startFailed
    case outOfMemory

    public var description: String {
        switch self {
        case .alreadyRecording: "a recording is already in progress"
        case .notRecording: "no recording is in progress"
        case .deviceNotFound(let name):
            "no audio input device named \"\(name)\". `voxmd doctor` lists the available ones."
        case .openFailed:
            "the audio input could not be opened. Check that the microphone is connected and that this program "
                + "is allowed to use it (System Settings > Privacy & Security > Microphone)."
        case .startFailed: "the audio input could not be started"
        case .outOfMemory: "not enough memory for the recording buffer"
        }
    }
}

/// Records the microphone with miniaudio as 16 kHz mono audio, which is what Whisper expects.
///
/// The device is opened on `start()` and closed on `stop()`, so the operating system's microphone indicator
/// is only on while a recording is running. The audio callback runs in C and only copies samples into a
/// buffer sized for the longest allowed recording.
public actor MiniaudioRecorder: AudioRecorder {
    private let deviceName: String
    private let maximumFrames: Int
    private var capture: CaptureHandle?

    /// - Parameters:
    ///   - deviceName: `"default"` or the name of an input device (case-insensitive).
    ///   - maximumSeconds: the longest recording that is kept in full; later audio is dropped.
    public init(deviceName: String = "default", maximumSeconds: Int = 120) {
        self.deviceName = deviceName
        self.maximumFrames = max(1, maximumSeconds) * AudioClip.defaultSampleRate
    }

    public func start() async throws {
        guard capture == nil else { throw AudioCaptureError.alreadyRecording }
        var code: Int32 = 0
        guard let started = vx_capture_start(deviceName, UInt32(AudioClip.defaultSampleRate), maximumFrames, &code)
        else { throw Self.error(for: code, device: deviceName) }
        capture = CaptureHandle(started)
    }

    public func stop() async throws -> AudioClip {
        guard let capture else { throw AudioCaptureError.notRecording }
        self.capture = nil
        vx_capture_stop(capture.pointer)
        let count = vx_capture_frame_count(capture.pointer)
        guard count > 0, let samples = vx_capture_samples(capture.pointer) else { return AudioClip(samples: []) }
        return AudioClip(samples: Array(UnsafeBufferPointer(start: samples, count: count)))
    }

    /// Names of the audio input devices, for `voxmd doctor`.
    public static func inputDeviceNames() -> [String] {
        var names: [String] = []
        var buffer = [CChar](repeating: 0, count: 256)
        var index: UInt32 = 0
        while vx_capture_device_name(index, &buffer, buffer.count) != 0 {
            let length = buffer.firstIndex(of: 0) ?? buffer.count
            names.append(String(decoding: buffer[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self))
            index += 1
        }
        return names
    }

    static func error(for code: Int32, device: String) -> AudioCaptureError {
        switch Int(code) {
        case VX_ERROR_NO_DEVICE: .deviceNotFound(device)
        case VX_ERROR_START_FAILED: .startFailed
        case VX_ERROR_OUT_OF_MEMORY: .outOfMemory
        default: .openFailed
        }
    }
}

/// Owns a `vx_capture` and destroys it when released, so an abandoned recorder cannot leave the microphone open.
/// `@unchecked Sendable`: only the owning `MiniaudioRecorder` actor ever touches the pointer.
private final class CaptureHandle: @unchecked Sendable {
    let pointer: OpaquePointer

    init(_ pointer: OpaquePointer) { self.pointer = pointer }

    deinit { vx_capture_destroy(pointer) }
}
