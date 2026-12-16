import Foundation
import Testing
import VoxMDCore
import VoxMDHTTP
@testable import VoxMDLLM

actor FakeTransport: HTTPTransport {
    struct Failure: Error {}

    private var responses: [Result<HTTPResponseData, Failure>]
    private(set) var requests: [HTTPRequestData] = []

    init(_ responses: [Result<HTTPResponseData, Failure>]) { self.responses = responses }

    func post(_ request: HTTPRequestData) async throws -> HTTPResponseData {
        requests.append(request)
        return try responses.removeFirst().get()
    }

    /// The `response_format.type` of each request, or `nil` where none was sent.
    var formats: [String?] {
        requests.map { request in
            let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]
            return (json?["response_format"] as? [String: Any])?["type"] as? String
        }
    }
}

private func completion(_ content: String, finishReason: String = "stop") -> Result<HTTPResponseData, FakeTransport.Failure> {
    let body: [String: Any] = ["choices": [["message": ["role": "assistant", "content": content], "finish_reason": finishReason]]]
    return .success(HTTPResponseData(status: 200, body: try! JSONSerialization.data(withJSONObject: body)))
}

private func status(_ code: Int, _ body: String = "{}") -> Result<HTTPResponseData, FakeTransport.Failure> {
    .success(HTTPResponseData(status: code, body: Data(body.utf8)))
}

private let oneTodo = #"{"items":[{"category":"todo","title":"Milk","body":"Buy milk.","tags":[],"project":null,"due":"today"}]}"#
private let transcript = Transcript(id: "T1", text: "buy milk today", createdAt: Date(timeIntervalSince1970: 0))

@Suite struct OrganizerTests {
    private func organizer(_ transport: FakeTransport, key: String? = nil, baseURL: String = "http://llm.test/v1") -> OpenAICompatibleOrganizer {
        OpenAICompatibleOrganizer(
            settings: .init(baseURL: baseURL, model: "test-model", apiKey: key),
            transport: transport
        )
    }

    @Test func sendsAChatCompletionRequestAndReturnsItems() async throws {
        let transport = FakeTransport([completion(oneTodo)])
        let items = try await organizer(transport).organize(transcript)

        #expect(items == [NoteItem(category: .todo, title: "Milk", body: "Buy milk.", due: "today")])
        let request = try #require(await transport.requests.first)
        #expect(request.url == "http://llm.test/v1/chat/completions")
        let json = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(json["model"] as? String == "test-model")
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages.last == ["role": "user", "content": "buy milk today"])
        #expect(await transport.formats == ["json_schema"])
    }

    @Test func toleratesATrailingSlashInTheBaseURL() async throws {
        let transport = FakeTransport([completion(oneTodo)])
        _ = try await organizer(transport, baseURL: "http://llm.test/v1/").organize(transcript)
        #expect(await transport.requests.first?.url == "http://llm.test/v1/chat/completions")
    }

    @Test func sendsTheKeyAsABearerToken() async throws {
        let transport = FakeTransport([completion(oneTodo)])
        _ = try await organizer(transport, key: "test-key").organize(transcript)
        #expect(await transport.requests.first?.headers["Authorization"] == "Bearer test-key")
    }

    @Test func omitsAuthorizationWithoutAKey() async throws {
        let transport = FakeTransport([completion(oneTodo)])
        _ = try await organizer(transport).organize(transcript)
        #expect(await transport.requests.first?.headers["Authorization"] == nil)
    }

    @Test func fallsBackToJSONObjectAndRemembersIt() async throws {
        let transport = FakeTransport([status(400), completion(oneTodo), completion(oneTodo)])
        let subject = organizer(transport)
        _ = try await subject.organize(transcript)
        _ = try await subject.organize(transcript)
        #expect(await transport.formats == ["json_schema", "json_object", "json_object"])
    }

    @Test func fallsBackToAPlainPrompt() async throws {
        let transport = FakeTransport([status(400), status(422), completion(oneTodo)])
        _ = try await organizer(transport).organize(transcript)
        #expect(await transport.formats == ["json_schema", "json_object", nil])
    }

    @Test func reportsTheLastErrorWhenEveryModeIsRejected() async {
        let transport = FakeTransport([status(400), status(400), status(400, "unknown model")])
        await #expect(throws: LLMError.http(status: 400, message: "unknown model")) {
            try await organizer(transport).organize(transcript)
        }
    }

    @Test(arguments: [401, 403])
    func doesNotRetryOrLeakTheBodyOnAuthFailures(code: Int) async {
        let transport = FakeTransport([status(code, "invalid key sk-secret")])
        do {
            _ = try await organizer(transport).organize(transcript)
            Issue.record("expected a failure")
        } catch {
            #expect(error as? LLMError == .unauthorized(status: code))
            #expect(!String(describing: error).contains("sk-secret"))
        }
        #expect(await transport.requests.count == 1)
    }

    @Test func doesNotFallBackOnServerErrors() async {
        let transport = FakeTransport([status(500, "overloaded")])
        await #expect(throws: LLMError.http(status: 500, message: "overloaded")) {
            try await organizer(transport).organize(transcript)
        }
        #expect(await transport.requests.count == 1)
    }

    @Test func wrapsConnectionFailures() async {
        let transport = FakeTransport([.failure(.init())])
        do {
            _ = try await organizer(transport).organize(transcript)
            Issue.record("expected a failure")
        } catch {
            guard case LLMError.transport = error else {
                Issue.record("unexpected error: \(error)")
                return
            }
        }
    }

    @Test func treatsATruncatedCompletionAsAFailure() async {
        let transport = FakeTransport([completion(oneTodo, finishReason: "length")])
        await #expect(throws: LLMError.truncated) { try await organizer(transport).organize(transcript) }
    }

    @Test func rejectsABodyThatIsNotAChatCompletion() async {
        let transport = FakeTransport([status(200, "<html>gateway</html>")])
        await #expect(throws: LLMError.self) { try await organizer(transport).organize(transcript) }
    }
}

@Suite struct ResponseParserTests {
    @Test(arguments: [
        oneTodo,
        "```json\n\(oneTodo)\n```",
        "Sure, here are your notes:\n\(oneTodo)\nLet me know!",
        "<think>The user wants {braces} here</think>\n\(oneTodo)",
        "For example {\"items\": []}. The answer:\n\(oneTodo)",
    ])
    func findsTheJSON(content: String) throws {
        #expect(try ResponseParser.items(from: content).map(\.title) == ["Milk"])
    }

    @Test func acceptsAnExplicitlyEmptyResult() throws {
        #expect(try ResponseParser.items(from: #"{"items": []}"#).isEmpty)
    }

    @Test(arguments: [
        "I could not process that.",
        "{}",
        #"{"notes": []}"#,
        #"{"items": [{"category": "todo"}]}"#,
        #"{"items": [{"category": "todo", "title": "cut off"#,
        "<think>still thinking about {\"items\": []}",
    ])
    func refusesToTreatABadReplyAsEmpty(content: String) {
        #expect(throws: LLMError.self) { try ResponseParser.items(from: content) }
    }

    @Test func unknownCategoriesBecomeTechNotes() throws {
        let items = try ResponseParser.items(from: #"{"items":[{"category":"musing","title":"Hmm","body":"x"}]}"#)
        #expect(items.map(\.category) == [.techNote])
    }

    @Test func fillsInMissingOptionalFields() throws {
        let items = try ResponseParser.items(from: #"{"items":[{"category":"idea","body":"A digest","project":"","due":"null"}]}"#)
        #expect(items == [NoteItem(category: .idea, title: "A digest", body: "A digest")])
    }

    @Test func bracesInsideStringsDoNotConfuseTheScanner() throws {
        let items = try ResponseParser.items(from: #"{"items":[{"category":"tech_note","title":"Escapes","body":"use \"}\" to close {"}]}"#)
        #expect(items.first?.body == #"use "}" to close {"#)
    }
}
