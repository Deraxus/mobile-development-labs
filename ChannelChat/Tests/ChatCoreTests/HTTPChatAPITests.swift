import XCTest
@testable import ChatCore

private final class StubState: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: @Sendable (URLRequest) throws -> (Int, Data) = { _ in (200, Data()) }
    func set(_ handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)) {
        lock.lock(); defer { lock.unlock() }; stored = handler
    }
    func get() -> @Sendable (URLRequest) throws -> (Int, Data) {
        lock.lock(); defer { lock.unlock() }; return stored
    }
}

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    static let state = StubState()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.state.get()(request)
            guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class HTTPChatAPITests: XCTestCase {
    private func api() -> HTTPChatAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return HTTPChatAPI(baseURL: URL(string: "https://chat.invalid")!, transport: URLSession(configuration: configuration))
    }
    private let session = ChatSession(username: "student", token: "test-token")

    func testPageRequestUsesTwentyAndEncodesChannel() async throws {
        StubProtocol.state.set { request in
            let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            XCTAssertEqual(request.url?.path, "/channel/a + b@channel")
            let query = Dictionary(uniqueKeysWithValues: parts.queryItems!.map { ($0.name, $0.value!) })
            XCTAssertEqual(query["limit"], "20")
            XCTAssertEqual(query["lastKnownId"], "42")
            XCTAssertEqual(query["reverse"], "true")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Auth-Token"), "test-token")
            return (200, Data("[]".utf8))
        }
        let messages = try await api().messages(channel: "a + b@channel", cursor: "42", older: true, session: session)
        XCTAssertTrue(messages.isEmpty)
    }
    func testLoginUsesServerContractAndPlainTextToken() async throws {
        StubProtocol.state.set { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/login")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            return (200, Data("a-token".utf8))
        }
        let result = try await api().login(username: "student", password: "fake-password")
        XCTAssertEqual(result, ChatSession(username: "student", token: "a-token"))
    }
    func testCredentialsUnauthorizedAndServerErrorsAreDifferent() async {
        StubProtocol.state.set { _ in (401, Data()) }
        do { _ = try await api().login(username: "x", password: "x"); XCTFail() }
        catch { XCTAssertEqual(error as? ChatFailure, .credentials) }
        do { _ = try await api().channels(session: session); XCTFail() }
        catch { XCTAssertEqual(error as? ChatFailure, .unauthorized) }
        StubProtocol.state.set { _ in (503, Data()) }
        do { _ = try await api().channels(session: session); XCTFail() }
        catch { XCTAssertEqual(error as? ChatFailure, .service) }
    }
    func testConnectionErrorIsClassified() async {
        StubProtocol.state.set { _ in throw URLError(.notConnectedToInternet) }
        do { _ = try await api().channels(session: session); XCTFail() }
        catch { XCTAssertEqual(error as? ChatFailure, .connection) }
    }
    func testSendResponseBindsServerIdentifier() async throws {
        StubProtocol.state.set { request in
            XCTAssertEqual(request.url?.path, "/messages")
            XCTAssertEqual(request.httpMethod, "POST")
            return (200, Data("12345".utf8))
        }
        let id = try await api().send(text: "message", channel: "a@channel", session: session)
        XCTAssertEqual(id, "12345")
    }
    func testPreviewAndFullImageHaveDifferentEndpoints() async throws {
        StubProtocol.state.set { request in
            XCTAssertEqual(request.url?.path, "/thumb/folder/picture.png")
            return (200, Data([0]))
        }
        _ = try await api().image(path: "folder/picture.png", full: false, session: session)
        StubProtocol.state.set { request in
            XCTAssertEqual(request.url?.path, "/img/folder/picture.png")
            return (200, Data([0]))
        }
        _ = try await api().image(path: "folder/picture.png", full: true, session: session)
    }
}
