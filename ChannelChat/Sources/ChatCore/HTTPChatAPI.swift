import Foundation

public final class HTTPChatAPI: ChatAPI, Sendable {
    public let baseURL: URL
    private let transport: URLSession

    public init(baseURL: URL = URL(string: "https://faerytea.name")!, transport: URLSession? = nil) {
        self.baseURL = baseURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 35
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        self.transport = transport ?? URLSession(configuration: configuration)
    }

    public func login(username: String, password: String) async throws -> ChatSession {
        struct Body: Encodable { let name: String; let pwd: String }
        var request = makeRequest("login")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(name: username, pwd: password))
        let data = try await execute(request, login: true)
        let token = (try? JSONDecoder().decode(String.self, from: data)) ??
            String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else { throw ChatFailure.invalidResponse }
        return ChatSession(username: username, token: token)
    }

    public func channels(session: ChatSession) async throws -> [String] {
        let data = try await execute(makeRequest("channels", session: session))
        return try JSONDecoder().decode([String].self, from: data)
    }

    public func messages(channel: String, cursor: String?, older: Bool, session: ChatSession) async throws -> [ServerMessage] {
        var components = URLComponents(url: baseURL.appendingPathComponent("channel").appendingPathComponent(channel), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "lastKnownId", value: cursor ?? (older ? "281474976710655" : "0")),
            URLQueryItem(name: "reverse", value: older ? "true" : "false")
        ]
        guard let url = components?.url else { throw ChatFailure.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue(session.token, forHTTPHeaderField: "X-Auth-Token")
        let data = try await execute(request)
        return try JSONDecoder().decode([ServerMessage].self, from: data)
    }

    public func send(text: String, channel: String, session: ChatSession) async throws -> String {
        struct Body: Encodable { let from: String; let to: String; let data: MessageContent }
        var request = makeRequest("messages", session: session)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(from: session.username, to: channel, data: .text(text)))
        let response = try await execute(request)
        if let id = try? JSONDecoder().decode(Int64.self, from: response) { return String(id) }
        if let id = try? JSONDecoder().decode(String.self, from: response), !id.isEmpty { return id }
        guard let id = String(data: response, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty, Int64(id) != nil else { throw ChatFailure.invalidResponse }
        return id
    }

    public func image(path: String, full: Bool, session: ChatSession) async throws -> Data {
        let parts = path.split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains("..") else { throw ChatFailure.invalidResponse }
        var url = baseURL.appendingPathComponent(full ? "img" : "thumb")
        for part in parts { url.appendPathComponent(part) }
        var request = URLRequest(url: url)
        request.setValue(session.token, forHTTPHeaderField: "X-Auth-Token")
        return try await execute(request)
    }

    public func logout(session: ChatSession) async {
        var request = makeRequest("logout", session: session)
        request.httpMethod = "POST"
        _ = try? await execute(request)
    }

    private func makeRequest(_ path: String, session: ChatSession? = nil) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        if let session { request.setValue(session.token, forHTTPHeaderField: "X-Auth-Token") }
        return request
    }

    private func execute(_ request: URLRequest, login: Bool = false) async throws -> Data {
        do {
            let (data, response) = try await transport.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw ChatFailure.invalidResponse }
            switch response.statusCode {
            case 200..<300: return data
            case 401: throw login ? ChatFailure.credentials : ChatFailure.unauthorized
            case 403 where login: throw ChatFailure.credentials
            case 500...599: throw ChatFailure.service
            default: throw ChatFailure.invalidResponse
            }
        } catch { throw ChatFailure.classify(error) }
    }
}
