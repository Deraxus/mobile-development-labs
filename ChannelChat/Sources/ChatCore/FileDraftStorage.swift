import Foundation

@MainActor
public final class FileDraftStorage: DraftStorage {
    private let directory: URL
    public init(directory: URL) { self.directory = directory }

    public func load(user: String) throws -> [String: String] {
        let url = file(user)
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    }

    public func save(_ drafts: [String: String], user: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(drafts)
        #if os(iOS)
        try data.write(to: file(user), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file(user), options: .atomic)
        #endif
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }

    public func remove(user: String) throws {
        let url = file(user)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        let pending = file(user).appendingPathExtension("outgoing")
        if FileManager.default.fileExists(atPath: pending.path) { try FileManager.default.removeItem(at: pending) }
    }

    public func loadOutgoing(user: String) throws -> [String: [OutgoingMessage]] {
        let url = file(user).appendingPathExtension("outgoing")
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        var result = try JSONDecoder().decode([String: [OutgoingMessage]].self, from: Data(contentsOf: url))
        for key in result.keys {
            result[key] = result[key]?.map { item in
                var item = item
                if item.status == .sending { item.status = .unconfirmed }
                return item
            }
        }
        return result
    }

    public func saveOutgoing(_ messages: [String: [OutgoingMessage]], user: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(messages)
        #if os(iOS)
        try data.write(to: file(user).appendingPathExtension("outgoing"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file(user).appendingPathExtension("outgoing"), options: .atomic)
        #endif
    }

    private func file(_ user: String) -> URL {
        let name = Data(user.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
        return directory.appendingPathComponent(name + ".json")
    }
}
