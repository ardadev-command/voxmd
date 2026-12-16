import Foundation
import VoxMDCore
import VoxMDHTTP

/// Organises transcripts with any server that implements OpenAI's `/chat/completions`.
public actor OpenAICompatibleOrganizer: Organizer {
    public struct Settings: Sendable {
        public var baseURL: String
        public var model: String
        /// Sent as a bearer token when present. Local servers usually need none.
        public var apiKey: String?
        public var temperature: Double
        public var timeoutSeconds: Int

        public init(baseURL: String, model: String, apiKey: String?, temperature: Double = 0.2, timeoutSeconds: Int = 60) {
            self.baseURL = baseURL
            self.model = model
            self.apiKey = apiKey
            self.temperature = temperature
            self.timeoutSeconds = timeoutSeconds
        }
    }

    /// Ways of asking for JSON, strongest first. Servers differ in what they accept.
    enum OutputMode: CaseIterable {
        case jsonSchema
        case jsonObject
        case promptOnly
    }

    /// Statuses that may mean "I do not support this `response_format`".
    private static let unsupportedFormatStatuses: Set<Int> = [400, 422, 501]

    private let settings: Settings
    private let transport: any HTTPTransport
    /// The first mode this server accepted, so later calls skip the ones it rejects.
    private var acceptedMode: OutputMode?

    public init(settings: Settings, transport: any HTTPTransport = AsyncHTTPTransport()) {
        self.settings = settings
        self.transport = transport
    }

    public func organize(_ transcript: Transcript) async throws -> [NoteItem] {
        let modes = acceptedMode.map { [$0] } ?? OutputMode.allCases
        var lastError: LLMError?

        for mode in modes {
            let response = try await send(transcript, mode: mode)
            switch response.status {
            case 200..<300:
                acceptedMode = mode
                return try ResponseParser.items(from: content(of: response.body))
            case 401, 403:
                throw LLMError.unauthorized(status: response.status)
            default:
                let error = LLMError.http(
                    status: response.status,
                    message: ResponseParser.snippet(String(decoding: response.body, as: UTF8.self))
                )
                guard Self.unsupportedFormatStatuses.contains(response.status) else { throw error }
                lastError = error
            }
        }
        throw lastError ?? LLMError.invalidResponse("no request was made")
    }

    private func send(_ transcript: Transcript, mode: OutputMode) async throws -> HTTPResponseData {
        var payload: [String: Any] = [
            "model": settings.model,
            "temperature": settings.temperature,
            "stream": false,
            "messages": [
                ["role": "system", "content": Prompt.system],
                ["role": "user", "content": transcript.text],
            ],
        ]
        switch mode {
        case .jsonSchema:
            payload["response_format"] = [
                "type": "json_schema",
                "json_schema": ["name": "voxmd_notes", "strict": true, "schema": Prompt.responseSchema] as [String: Any],
            ] as [String: Any]
        case .jsonObject:
            payload["response_format"] = ["type": "json_object"]
        case .promptOnly:
            break
        }

        var headers = ["Content-Type": "application/json"]
        if let key = settings.apiKey, !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }

        var base = settings.baseURL
        while base.hasSuffix("/") { base.removeLast() }

        let request = HTTPRequestData(
            url: base + "/chat/completions",
            headers: headers,
            body: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
            timeoutSeconds: settings.timeoutSeconds
        )
        do {
            return try await transport.post(request)
        } catch {
            throw LLMError.transport(String(describing: error))
        }
    }

    private func content(of body: Data) throws -> String {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { var content: String? }
                var message: Message
                var finishReason: String?

                enum CodingKeys: String, CodingKey {
                    case message
                    case finishReason = "finish_reason"
                }
            }
            var choices: [Choice]
        }

        guard let completion = try? JSONDecoder().decode(Completion.self, from: body),
              let choice = completion.choices.first
        else {
            throw LLMError.invalidResponse("not a chat completion: \(ResponseParser.snippet(String(decoding: body, as: UTF8.self)))")
        }
        if choice.finishReason == "length" { throw LLMError.truncated }
        guard let content = choice.message.content, !content.isEmpty else {
            throw LLMError.invalidResponse("the completion has no content")
        }
        return content
    }
}
