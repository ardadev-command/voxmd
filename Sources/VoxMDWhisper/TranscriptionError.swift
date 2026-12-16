import Foundation

public enum TranscriptionError: Error, Equatable, CustomStringConvertible {
    case transport(String)
    case unauthorized(status: Int)
    case http(status: Int, message: String)
    case invalidResponse(String)
    case modelNotFound(path: String)
    case modelLoadFailed(path: String)
    case inferenceFailed(code: Int32)
    case unsupportedLanguage(String)
    case localBackendUnavailable

    public var description: String {
        switch self {
        case .transport(let reason):
            "Could not reach the transcription server: \(reason)"
        case .unauthorized(let status):
            "The transcription server rejected the credentials (HTTP \(status)). Check the environment variable named by whisper.remote_api_key_env."
        case .http(let status, let message):
            "The transcription server returned HTTP \(status): \(message)"
        case .invalidResponse(let reason):
            "The transcription server's response could not be understood: \(reason)"
        case .modelNotFound(let path):
            "Whisper model not found at \(path). Download a ggml model and set whisper.model_path."
        case .modelLoadFailed(let path):
            "whisper.cpp could not load the model at \(path)."
        case .inferenceFailed(let code):
            "whisper.cpp failed to transcribe the audio (code \(code))."
        case .unsupportedLanguage(let code):
            "Whisper does not know the language \"\(code)\". Use \"auto\" or a code such as \"en\"."
        case .localBackendUnavailable:
            "This build of voxmd has no whisper.cpp support. Run Scripts/build-whisper.sh and build with `--traits Whisper`, or set whisper.backend = \"remote\"."
        }
    }
}
