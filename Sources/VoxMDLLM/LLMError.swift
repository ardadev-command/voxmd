import Foundation

public enum LLMError: Error, Equatable, CustomStringConvertible {
    case transport(String)
    case unauthorized(status: Int)
    case http(status: Int, message: String)
    case truncated
    case invalidResponse(String)

    public var description: String {
        switch self {
        case .transport(let reason):
            "Could not reach the LLM server: \(reason)"
        case .unauthorized(let status):
            // The response body is left out on purpose: some servers echo part of the key.
            "The LLM server rejected the credentials (HTTP \(status)). Check the environment variable named by llm.api_key_env."
        case .http(let status, let message):
            "The LLM server returned HTTP \(status): \(message)"
        case .truncated:
            "The LLM response was cut off before it finished (finish_reason = length)."
        case .invalidResponse(let reason):
            "The LLM response could not be understood: \(reason)"
        }
    }
}
