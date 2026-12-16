import Foundation
import Testing
import VoxMDCore
import VoxMDHTTP
@testable import VoxMDWhisper

actor StubTransport: HTTPTransport {
    struct Failure: Error {}

    private let response: Result<HTTPResponseData, Failure>
    private(set) var requests: [HTTPRequestData] = []

    init(status: Int = 200, body: String) {
        response = .success(HTTPResponseData(status: status, body: Data(body.utf8)))
    }

    init(failure: Failure) { response = .failure(failure) }

    func post(_ request: HTTPRequestData) async throws -> HTTPResponseData {
        requests.append(request)
        return try response.get()
    }
}

@Suite struct RemoteTranscriberTests {
    private let clip = AudioClip(samples: [0, 0.5, -0.5])

    private func transcriber(_ transport: StubTransport, key: String? = nil) -> RemoteTranscriber {
        RemoteTranscriber(settings: .init(baseURL: "http://stt.test/v1/", model: "whisper-test", apiKey: key), transport: transport)
    }

    @Test func uploadsTheClipAsMultipartWAV() async throws {
        let transport = StubTransport(body: #"{"text": "hello there"}"#)
        let result = try await transcriber(transport).transcribe(clip, hints: .init(language: "en", initialPrompt: "SwiftPM"))

        #expect(result == RawTranscription(text: "hello there", language: "en"))
        let request = try #require(await transport.requests.first)
        #expect(request.url == "http://stt.test/v1/audio/transcriptions")
        #expect(request.headers["Content-Type"]?.hasPrefix("multipart/form-data; boundary=voxmd-") == true)
        #expect(request.body.range(of: WAV.encode(clip)) != nil)
        let text = String(decoding: request.body, as: UTF8.self)
        #expect(text.contains("name=\"model\"\r\n\r\nwhisper-test\r\n"))
        #expect(text.contains("name=\"language\"\r\n\r\nen\r\n"))
        #expect(text.contains("name=\"prompt\"\r\n\r\nSwiftPM\r\n"))
    }

    @Test func omitsLanguageAndPromptWhenNotGiven() async throws {
        let transport = StubTransport(body: #"{"text": "hi"}"#)
        _ = try await transcriber(transport).transcribe(clip, hints: .init())

        let request = try #require(await transport.requests.first)
        let text = String(decoding: request.body, as: UTF8.self)
        #expect(!text.contains("name=\"language\""))
        #expect(!text.contains("name=\"prompt\""))
        #expect(request.headers["Authorization"] == nil)
    }

    @Test func sendsTheKeyAsABearerToken() async throws {
        let transport = StubTransport(body: #"{"text": "hi"}"#)
        _ = try await transcriber(transport, key: "test-key").transcribe(clip, hints: .init())
        #expect(await transport.requests.first?.headers["Authorization"] == "Bearer test-key")
    }

    @Test func doesNotLeakTheBodyOnAuthFailures() async {
        let transport = StubTransport(status: 401, body: "bad key sk-secret")
        await #expect(throws: TranscriptionError.unauthorized(status: 401)) {
            try await transcriber(transport).transcribe(clip, hints: .init())
        }
    }

    @Test func reportsServerErrors() async {
        let transport = StubTransport(status: 500, body: "overloaded")
        await #expect(throws: TranscriptionError.http(status: 500, message: "overloaded")) {
            try await transcriber(transport).transcribe(clip, hints: .init())
        }
    }

    @Test func rejectsAResponseWithoutText() async {
        let transport = StubTransport(body: "{}")
        await #expect(throws: TranscriptionError.invalidResponse("{}")) {
            try await transcriber(transport).transcribe(clip, hints: .init())
        }
    }

    @Test func wrapsConnectionFailures() async {
        let transport = StubTransport(failure: .init())
        do {
            _ = try await transcriber(transport).transcribe(clip, hints: .init())
            Issue.record("expected a failure")
        } catch {
            guard case TranscriptionError.transport = error else {
                Issue.record("unexpected error: \(error)")
                return
            }
        }
    }
}
