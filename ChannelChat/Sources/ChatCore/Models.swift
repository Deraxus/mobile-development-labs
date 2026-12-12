import Foundation

public struct ChatSession: Codable, Equatable, Sendable {
    public let username: String
    public let token: String
    public init(username: String, token: String) { self.username = username; self.token = token }
}

public enum MessageContent: Codable, Equatable, Sendable {
    case text(String), image(String)
    private enum Keys: String, CodingKey { case Text, Image }
    private struct TextBody: Codable { let text: String }
    private struct ImageBody: Codable { let link: String }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        if let text = try container.decodeIfPresent(TextBody.self, forKey: .Text) { self = .text(text.text) }
        else { self = .image(try container.decode(ImageBody.self, forKey: .Image).link) }
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .text(let text): try container.encode(TextBody(text: text), forKey: .Text)
        case .image(let link): try container.encode(ImageBody(link: link), forKey: .Image)
        }
    }
}

public struct ServerMessage: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let from: String
    public let to: String
    public let data: MessageContent
    public let time: Double
    public init(id: String, from: String, to: String, data: MessageContent, time: Double) {
        self.id = id; self.from = from; self.to = to; self.data = data; self.time = time
    }
    private enum Keys: String, CodingKey { case id, from, to, data, time }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if let number = try? c.decode(Int64.self, forKey: .id) { id = String(number) }
        else { id = try c.decode(String.self, forKey: .id) }
        from = try c.decode(String.self, forKey: .from)
        to = try c.decode(String.self, forKey: .to)
        data = try c.decode(MessageContent.self, forKey: .data)
        if let value = try? c.decode(Double.self, forKey: .time) { time = value }
        else { time = Double(try c.decode(String.self, forKey: .time)) ?? 0 }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id); try c.encode(from, forKey: .from)
        try c.encode(to, forKey: .to); try c.encode(data, forKey: .data); try c.encode(time, forKey: .time)
    }
    public var date: Date { Date(timeIntervalSince1970: time > 100_000_000_000 ? time / 1000 : time) }
}

public enum ChatFailure: String, Error, Equatable, Sendable {
    case credentials, offline, connection, service, unauthorized, invalidResponse, storage, cancelled
    public var localizationKey: String { "error." + rawValue }
    public static func classify(_ error: any Error) -> ChatFailure {
        if let error = error as? ChatFailure { return error }
        if let error = error as? URLError, error.code == .cancelled { return .cancelled }
        if let error = error as? URLError {
            return error.code == .notConnectedToInternet ? .offline : .connection
        }
        if error is CancellationError { return .cancelled }
        return .invalidResponse
    }
}

public enum DeliveryStatus: String, Codable, Sendable { case queued, sending, sent, unconfirmed }

public struct OutgoingMessage: Identifiable, Codable, Sendable {
    public let id: UUID
    public var text: String
    public let date: Date
    public var status: DeliveryStatus
    public var serverID: String?
    public init(text: String) { id = UUID(); self.text = text; date = Date(); status = .queued }
}

public struct ChatRow: Identifiable, Equatable {
    public let id: String
    public let sender: String
    public let content: MessageContent
    public let date: Date
    public let delivery: DeliveryStatus?
    public let outgoingID: UUID?
}

public struct PhotoSelection: Identifiable, Equatable {
    public let channel: String
    public let path: String
    public var id: String { channel + "|" + path }
    public init(channel: String, path: String) { self.channel = channel; self.path = path }
}

public struct RetryRequest: Identifiable {
    public let channel: String
    public let outgoingID: UUID
    public var id: UUID { outgoingID }
}

public protocol ChatAPI: Sendable {
    func login(username: String, password: String) async throws -> ChatSession
    func channels(session: ChatSession) async throws -> [String]
    func messages(channel: String, cursor: String?, older: Bool, session: ChatSession) async throws -> [ServerMessage]
    func send(text: String, channel: String, session: ChatSession) async throws -> String
    func image(path: String, full: Bool, session: ChatSession) async throws -> Data
    func logout(session: ChatSession) async
}

@MainActor public protocol SessionVault {
    func read() throws -> ChatSession?
    func save(_ session: ChatSession) throws
    func clear() throws
}

@MainActor public protocol DraftStorage {
    func load(user: String) throws -> [String: String]
    func save(_ drafts: [String: String], user: String) throws
    func remove(user: String) throws
    func loadOutgoing(user: String) throws -> [String: [OutgoingMessage]]
    func saveOutgoing(_ messages: [String: [OutgoingMessage]], user: String) throws
}

public struct ChannelAlert: Codable, Equatable, Sendable {
    public let account: String
    public let channel: String

    public init(account: String, channel: String) {
        self.account = account
        self.channel = channel
    }
}
