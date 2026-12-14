#if DEBUG
import Foundation
import UIKit

actor DemoChatAPI: ChatAPI {
    let scenario: String
    private var sendCount = 0
    private var newestID: Int64 = 0
    private var sent: [ServerMessage] = []
    init(scenario: String) { self.scenario = scenario }
    @MainActor static var scenario: String? {
        let args = ProcessInfo.processInfo.arguments
        let key = "chat.demo.scenario"
        if let index = args.firstIndex(of: "--demo"), args.indices.contains(index + 1) {
            let scenario = args[index + 1]
            guard scenario.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else { return nil }
            UserDefaults.standard.set(scenario, forKey: key)
            return scenario
        }
        if args.contains("--server") {
            UserDefaults.standard.removeObject(forKey: key)
            return nil
        }
        return UserDefaults.standard.string(forKey: key)
    }
    func login(username: String, password: String) async throws -> ChatSession {
        try await Task.sleep(for: .milliseconds(150))
        guard password == "lab3" else { throw ChatFailure.credentials }
        return ChatSession(username: username, token: "local-demo-token")
    }
    func channels(session: ChatSession) async throws -> [String] {
        try await Task.sleep(for: .milliseconds(150))
        if scenario == "channelsError" { throw ChatFailure.connection }
        if scenario == "empty" { return [] }
        return ["general@channel", "study@channel"]
    }
    func messages(channel: String, cursor: String?, older: Bool, session: ChatSession) async throws -> [ServerMessage] {
        try await Task.sleep(for: .milliseconds(scenario == "slow" ? 800 : 150))
        if scenario == "unauthorized" { throw ChatFailure.unauthorized }
        var all: [ServerMessage] = []
        for index in 1...55 {
            let text = String(localized: "demo.message") + " \(index)"
            let content: MessageContent = index == 53 ? .image("campus.png") : .text(text)
            let time: Double = 1_790_000_000_000 + Double(index) * 60_000
            all.append(ServerMessage(id: String(index), from: "student", to: channel, data: content, time: time))
        }
        all += sent.filter { $0.to == channel }
        let bound = Int(cursor ?? (older ? "999999" : "0")) ?? 0
        let result = all.filter { older ? (Int($0.id) ?? 0) < bound : (Int($0.id) ?? 0) > bound }
        return Array(older ? result.reversed().prefix(20) : result.prefix(20))
    }
    func addMessage(channel: String, excluding username: String) {
        let now = Date().timeIntervalSince1970 * 1000
        let sender = username == "student" ? "classmate" : "student"
        sent.append(ServerMessage(id: nextID(at: now), from: sender, to: channel,
                                  data: .text(String(localized: "demo.new")), time: now))
    }

    func send(text: String, channel: String, session: ChatSession) async throws -> String {
        sendCount += 1
        try await Task.sleep(for: .milliseconds(600))
        if scenario == "sendFailure" && sendCount == 1 { throw ChatFailure.connection }
        let now = Date().timeIntervalSince1970 * 1000
        let id = nextID(at: now)
        sent.append(ServerMessage(id: id, from: session.username, to: channel, data: .text(text), time: now))
        return id
    }
    private func nextID(at time: Double) -> String {
        newestID = max(Int64(time), newestID + 1)
        return String(newestID)
    }

    func image(path: String, full: Bool, session: ChatSession) async throws -> Data {
        if scenario == "imageError" { throw ChatFailure.connection }
        return await MainActor.run {
            let size = CGSize(width: full ? 1000 : 240, height: full ? 700 : 168)
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.pngData { context in
                UIColor.systemIndigo.setFill(); context.fill(CGRect(origin: .zero, size: size))
                UIImage(systemName: "building.2.fill")?.withTintColor(.white, renderingMode: .alwaysOriginal)
                    .draw(in: CGRect(x: size.width * 0.25, y: size.height * 0.2, width: size.width * 0.5, height: size.height * 0.6))
            }
        }
    }
    func logout(session: ChatSession) async {}
}
#endif
