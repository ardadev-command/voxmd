import Foundation
import VoxMDCore
import VoxMDHTTP

/// Transcribes through any server that implements OpenAI's `/audio/transcriptions`.
/// The audio is uploaded to that server, so this backend is opt-in.
public struct RemoteTranscriber: Transcriber {
    public struct Settings: Sendable {
        public var baseURL: String
        public var model: String
        public var apiKey: String?
        public var timeoutSeconds: Int

        public init(baseURL: String, model: String, apiKey: String?, timeoutSeconds: Int = 120) {
            self.baseURL = baseURL
            self.model = model
            self.apiKey = apiKey
            self.timeoutSeconds = timeoutSeconds
        }
    }

    private let settings: Settings
    private let transport: any HTTPTransport

    public init(settings: Settings, transport: any HTTPTransport = AsyncHTTPTransport()) {
        self.settings = settings
        self.transport = transport
    }

    public func transcribe(_ clip: AudioClip, hints: TranscriptionHints) async throws -> RawTranscription {
        let boundary = "voxmd-\(UUID().uuidString)"
        var fields = [("model", settings.model), ("response_format", "json")]
        if let language = hints.language { fields.append(("language", language)) }
        if let prompt = hints.initialPrompt, !prompt.isEmpty { fields.append(("prompt", prompt)) }

        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(WAV.encode(clip))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var headers = ["Content-Type": "multipart/form-data; boundary=\(boundary)"]
        if let key = settings.apiKey, !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }

        var base = settings.baseURL
        while base.hasSuffix("/") { base.removeLast() }

        let response: HTTPResponseData
        do {
            response = try await transport.post(HTTPRequestData(
                url: base + "/audio/transcriptions",
                headers: headers,
                body: body,
                timeoutSeconds: settings.timeoutSeconds
            ))
        } catch {
            throw TranscriptionError.transport(String(describing: error))
        }

        let text = String(decoding: response.body.prefix(300), as: UTF8.self)
        switch response.status {
        case 200..<300:
            break
        case 401, 403:
            throw TranscriptionError.unauthorized(status: response.status)
        default:
            throw TranscriptionError.http(status: response.status, message: text)
        }

        struct Reply: Decodable {
            var text: String
            var language: String?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: response.body) else {
            throw TranscriptionError.invalidResponse(text)
        }
        return RawTranscription(text: reply.text, language: reply.language ?? hints.language)
    }
}
