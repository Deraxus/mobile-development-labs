import CryptoKit
import Foundation

struct SavedChannel: Codable {
    var history: [ServerMessage]? = nil
    var hasOlder = true
    var latestID: String? = nil
    var unread = 0
    var muted = false
    var lastOpened = Date.distantPast
}

struct AccountArchive: Codable {
    var channels: [String]? = nil
    var chats: [String: SavedChannel] = [:]
    var outgoing: [String: [OutgoingMessage]] = [:]
    var notificationsEnabled = false
}

@MainActor
public final class ChatArchive {
    static let historyPerChannel = 200
    static let historyBudget = 8 * 1024 * 1024
    static let imageBudget = 32 * 1024 * 1024

    private let directory: URL?
    private var memory: [String: AccountArchive] = [:]

    public init(directory: URL? = nil) { self.directory = directory }

    func load(user: String) throws -> AccountArchive? {
        guard let file = accountFolder(user)?.appendingPathComponent("account.json") else {
            return memory[user]
        }
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(AccountArchive.self, from: Data(contentsOf: file))
    }

    func save(_ account: AccountArchive, user: String) throws {
        var trimmed = account
        let encoder = JSONEncoder()
        var bytes = 0
        for channel in trimmed.chats.keys.sorted(by: {
            (trimmed.chats[$0]?.lastOpened ?? .distantPast) > (trimmed.chats[$1]?.lastOpened ?? .distantPast)
        }) {
            guard var entry = trimmed.chats[channel], let history = entry.history else { continue }
            let recent = Array(history.suffix(Self.historyPerChannel))
            let size = try encoder.encode(recent).count
            if !recent.isEmpty && bytes + size > Self.historyBudget {
                entry.history = nil
                entry.hasOlder = true
            } else {
                entry.history = recent
                entry.hasOlder = entry.hasOlder || recent.count < history.count
                bytes += size
            }
            trimmed.chats[channel] = entry
        }
        if let file = accountFolder(user)?.appendingPathComponent("account.json") {
            try write(encoder.encode(trimmed), to: file)
        } else {
            memory[user] = trimmed
        }
    }

    func image(user: String, key: String) -> Data? {
        guard let file = imageFolder(user)?.appendingPathComponent(hash(key)),
              let data = try? Data(contentsOf: file) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    func saveImage(_ data: Data, user: String, key: String) throws {
        guard let folder = imageFolder(user), data.count <= Self.imageBudget else { return }
        let file = folder.appendingPathComponent(hash(key))
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.path) {
            let entries = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
                .filter { $0 != file }
                .map { url in
                    let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                    return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
                }.sorted { $0.2 < $1.2 }
            var bytes = data.count + entries.reduce(0) { $0 + $1.1 }
            for (url, size, _) in entries where bytes > Self.imageBudget {
                try fm.removeItem(at: url)
                bytes -= size
            }
        }
        try write(data, to: file)
    }

    func remove(user: String) throws {
        memory.removeValue(forKey: user)
        if let folder = accountFolder(user), FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    private func accountFolder(_ user: String) -> URL? { directory?.appendingPathComponent(hash(user), isDirectory: true) }
    private func imageFolder(_ user: String) -> URL? { accountFolder(user)?.appendingPathComponent("Images", isDirectory: true) }
    private func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func write(_ data: Data, to file: URL) throws {
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
}
