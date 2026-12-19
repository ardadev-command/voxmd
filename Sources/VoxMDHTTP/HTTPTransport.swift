import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1

public struct HTTPRequestData: Sendable {
    public var url: String
    public var headers: [String: String]
    public var body: Data
    public var timeoutSeconds: Int

    public init(url: String, headers: [String: String], body: Data, timeoutSeconds: Int) {
        self.url = url
        self.headers = headers
        self.body = body
        self.timeoutSeconds = timeoutSeconds
    }
}

public struct HTTPResponseData: Sendable {
    public var status: Int
    public var body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

/// Sends a `POST` request. Behind a protocol so clients can be tested without a network.
public protocol HTTPTransport: Sendable {
    func post(_ request: HTTPRequestData) async throws -> HTTPResponseData
}

public struct AsyncHTTPTransport: HTTPTransport {
    private static let maximumResponseBytes = 16 * 1024 * 1024

    /// On macOS, AsyncHTTPClient's default is to wait for a refused connection to become possible instead of
    /// failing, so a server that is not running kept a recording "filing" until the whole request timeout ran
    /// out (one to two minutes). A refusal has to fail at once: the recording is kept and retried later.
    /// A process-wide client, like `HTTPClient.shared`, so it is never deallocated before a shutdown.
    private static let client: HTTPClient = {
        var configuration = HTTPClient.Configuration()
        configuration.networkFrameworkWaitForConnectivity = false
        return HTTPClient(eventLoopGroupProvider: .singleton, configuration: configuration)
    }()

    public init() {}

    public func post(_ request: HTTPRequestData) async throws -> HTTPResponseData {
        var outgoing = HTTPClientRequest(url: request.url)
        outgoing.method = .POST
        for (name, value) in request.headers {
            outgoing.headers.add(name: name, value: value)
        }
        outgoing.body = .bytes(ByteBuffer(bytes: request.body))

        let response = try await Self.client.execute(
            outgoing, timeout: .seconds(Int64(request.timeoutSeconds))
        )
        let buffer = try await response.body.collect(upTo: Self.maximumResponseBytes)
        return HTTPResponseData(status: Int(response.status.code), body: Data(buffer.readableBytesView))
    }
}
