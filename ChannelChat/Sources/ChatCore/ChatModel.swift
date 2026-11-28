import Foundation
import Observation

@MainActor @Observable
public final class ChannelState {
    public let name: String
    public var draft: String
    public var scrollAnchor: String?
    public private(set) var historyRevision = 0
    public private(set) var historyAnchor: String?
    public private(set) var draftRevision = 0
    public internal(set) var messages: [ServerMessage] = []
    public internal(set) var outgoing: [OutgoingMessage] = []
    public internal(set) var loading = false
    public internal(set) var loaded = false
    public internal(set) var hasOlder = true
    public internal(set) var error: ChatFailure?

    public init(name: String, draft: String = "") { self.name = name; self.draft = draft }
    public var sending: Bool { outgoing.contains { $0.status == .sending } }
    public func updateDraft(_ text: String) { draft = text; draftRevision += 1 }
    func restoreHistoryPosition(_ anchor: String?) {
        historyAnchor = anchor
        scrollAnchor = anchor
        historyRevision += 1
    }
    public var rows: [ChatRow] {
        var rows = messages.map { message in
            let local = outgoing.first { $0.serverID == message.id }
            return ChatRow(id: local.map { "local-" + $0.id.uuidString } ?? message.id,
                           sender: message.from, content: message.data, date: message.date,
                           delivery: local?.status, outgoingID: local?.id)
        }
        let serverIDs = Set(messages.map(\.id))
        rows += outgoing.filter { $0.serverID.map { !serverIDs.contains($0) } ?? true }.map {
            ChatRow(id: "local-" + $0.id.uuidString, sender: "", content: .text($0.text), date: $0.date,
                    delivery: $0.status, outgoingID: $0.id)
        }
        return rows.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
    }
    func merge(_ page: [ServerMessage]) {
        var byID = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        for message in page where message.to == name { byID[message.id] = message }
        messages = byID.values.sorted { (Int64($0.id) ?? 0) < (Int64($1.id) ?? 0) }
    }
}

public enum ImageState {
    case loading, loaded(Data), failed(ChatFailure)
}

@MainActor @Observable
public final class ChatModel {
    public private(set) var session: ChatSession?
    public private(set) var signingIn = false
    public private(set) var loginError: ChatFailure?
    public private(set) var sessionExpired = false
    public private(set) var channels: [String] = []
    public private(set) var channelsLoaded = false
    public private(set) var channelsLoading = false
    public private(set) var channelsError: ChatFailure?
    public private(set) var storageError = false
    public private(set) var states: [String: ChannelState] = [:]
    public private(set) var images: [String: ImageState] = [:]
    public var selectedChannel: String?
    public var photo: PhotoSelection?
    public var retryRequest: RetryRequest?
    @ObservationIgnored private let api: any ChatAPI
    @ObservationIgnored private let vault: any SessionVault
    @ObservationIgnored private let drafts: any DraftStorage
    @ObservationIgnored private var savedDrafts: [String: String] = [:]
    @ObservationIgnored private var savedOutgoing: [String: [OutgoingMessage]] = [:]
    @ObservationIgnored private var generation = UUID()

    public init(api: any ChatAPI, vault: any SessionVault, drafts: any DraftStorage) {
        self.api = api; self.vault = vault; self.drafts = drafts
        do {
            session = try vault.read()
            if let user = session?.username {
                savedDrafts = try drafts.load(user: user)
                savedOutgoing = try drafts.loadOutgoing(user: user)
            }
        } catch { storageError = true }
    }

    public func login(username: String, password: String) async {
        guard !signingIn, session == nil else { return }
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !password.isEmpty else { loginError = .credentials; return }
        signingIn = true; loginError = nil; sessionExpired = false
        let ticket = generation
        defer { if generation == ticket { signingIn = false } }
        do {
            let result = try await api.login(username: name, password: password)
            guard generation == ticket else { return }
            do {
                try vault.save(result)
                savedDrafts = try drafts.load(user: result.username)
                savedOutgoing = try drafts.loadOutgoing(user: result.username)
            } catch { loginError = .storage; return }
            session = result
            storageError = false
        } catch {
            guard generation == ticket else { return }
            loginError = ChatFailure.classify(error)
        }
    }

    public func state(for channel: String) -> ChannelState {
        if let state = states[channel] { return state }
        let state = ChannelState(name: channel, draft: savedDrafts[channel] ?? "")
        state.outgoing = savedOutgoing[channel] ?? []
        states[channel] = state
        return state
    }

    public func select(_ channel: String?) {
        selectedChannel = channel
        if let channel { ensureMessages(channel) }
    }

    public func start() {
        guard session != nil, !channelsLoaded, !channelsLoading else { return }
        Task { await refreshChannels() }
    }

    public func refreshChannels() async {
        guard let session, !channelsLoading else { return }
        let ticket = generation
        channelsLoading = true; channelsError = nil
        defer { if generation == ticket { channelsLoading = false } }
        do {
            let result = try await api.channels(session: session)
            guard generation == ticket else { return }
            channels = Array(Set(result)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            channelsLoaded = true
        } catch {
            guard generation == ticket else { return }
            channelsError = handle(error)
        }
    }

    public func ensureMessages(_ channel: String) {
        let state = state(for: channel)
        guard !state.loaded, !state.loading else { return }
        Task { await loadMessages(channel: channel, older: false) }
    }

    public func loadMessages(channel: String, older: Bool) async {
        guard let session else { return }
        let state = state(for: channel)
        guard !state.loading, !older || state.hasOlder else { return }
        let ticket = generation
        let position = state.scrollAnchor ?? state.rows.first?.id
        state.loading = true; state.error = nil
        defer { if generation == ticket { state.loading = false } }
        do {
            let initial = !state.loaded || state.messages.isEmpty
            var cursor = older ? state.messages.first?.id : (initial ? nil : state.messages.last?.id)
            var rounds = 0
            repeat {
                let page = try await api.messages(channel: channel, cursor: cursor, older: older || initial, session: session)
                guard generation == ticket else { return }
                state.merge(page)
                if older { state.restoreHistoryPosition(position) }
                state.loaded = true
                if older || initial { state.hasOlder = page.count == 20; break }
                let next = state.messages.last?.id
                if page.count < 20 || next == cursor { break }
                cursor = next
                rounds += 1
            } while rounds < 50
        } catch {
            guard generation == ticket else { return }
            state.error = handle(error)
        }
    }

    public func setDraft(_ text: String, channel: String) {
        guard let user = session?.username else { return }
        state(for: channel).updateDraft(text)
        if text.isEmpty { savedDrafts.removeValue(forKey: channel) } else { savedDrafts[channel] = text }
        do { try drafts.save(savedDrafts, user: user); storageError = false }
        catch { storageError = true }
    }

    public func sendDraft(channel: String) {
        guard session != nil else { return }
        let state = state(for: channel)
        guard !state.sending, !state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let pending = state.outgoing.first(where: { $0.status == .unconfirmed && $0.text == state.draft }) {
            retryRequest = RetryRequest(channel: channel, outgoingID: pending.id)
            return
        }
        let message = OutgoingMessage(text: state.draft)
        let revision = state.draftRevision
        state.error = nil
        state.outgoing.append(message)
        saveOutgoing()
        state.scrollAnchor = "local-" + message.id.uuidString
        Task { await transmit(channel: channel, id: message.id, revision: revision) }
    }

    public func requestRetry(channel: String, id: UUID) {
        guard state(for: channel).outgoing.contains(where: { $0.id == id && $0.status == .unconfirmed }) else { return }
        retryRequest = RetryRequest(channel: channel, outgoingID: id)
    }

    public func confirmRetry(_ confirmedRequest: RetryRequest? = nil) {
        guard let request = confirmedRequest ?? retryRequest else { return }
        retryRequest = nil
        let state = state(for: request.channel)
        guard !state.sending, let index = state.outgoing.firstIndex(where: { $0.id == request.outgoingID }) else { return }
        state.outgoing[index].status = .sending
        state.error = nil
        saveOutgoing()
        let revision = state.draftRevision
        Task { await transmit(channel: request.channel, id: request.outgoingID, revision: revision) }
    }

    public func returnToEditor(channel: String, id: UUID) {
        let state = state(for: channel)
        guard let message = state.outgoing.first(where: { $0.id == id && $0.status == .unconfirmed }) else { return }
        if state.draft != message.text {
            setDraft(state.draft.isEmpty ? message.text : state.draft + "\n\n" + message.text, channel: channel)
        }
    }

    private func transmit(channel: String, id: UUID, revision: Int) async {
        guard let session else { return }
        let state = state(for: channel)
        guard let item = state.outgoing.first(where: { $0.id == id }) else { return }
        let ticket = generation
        do {
            let serverID = try await api.send(text: item.text, channel: channel, session: session)
            guard generation == ticket, let index = state.outgoing.firstIndex(where: { $0.id == id }) else { return }
            state.outgoing[index].status = .sent
            state.error = nil
            state.outgoing[index].serverID = serverID
            saveOutgoing()
            state.merge([ServerMessage(id: serverID, from: session.username, to: channel, data: .text(item.text),
                                       time: item.date.timeIntervalSince1970 * 1000)])
            if state.draftRevision == revision && state.draft == item.text { setDraft("", channel: channel) }
        } catch {
            guard generation == ticket, let index = state.outgoing.firstIndex(where: { $0.id == id }) else { return }
            state.outgoing[index].status = .unconfirmed
            saveOutgoing()
            state.error = handle(error)
        }
    }

    public func imageKey(path: String, full: Bool) -> String { (full ? "full/" : "thumb/") + path }

    public func loadImage(path: String, full: Bool, retry: Bool = false) {
        guard let session else { return }
        let key = imageKey(path: path, full: full)
        if !retry, images[key] != nil { return }
        if case .loading = images[key] { return }
        images[key] = .loading
        let ticket = generation
        Task {
            do {
                let data = try await api.image(path: path, full: full, session: session)
                guard generation == ticket else { return }
                images[key] = .loaded(data)
            } catch {
                guard generation == ticket else { return }
                images[key] = .failed(handle(error))
            }
        }
    }

    public func logout() {
        guard let oldSession = session else { return }
        endSession(expired: false)
        Task { await api.logout(session: oldSession) }
    }

    private func saveOutgoing() {
        guard let user = session?.username else { return }
        for (name, state) in states { savedOutgoing[name] = state.outgoing }
        do { try drafts.saveOutgoing(savedOutgoing, user: user) }
        catch { storageError = true }
    }

    private func handle(_ error: any Error) -> ChatFailure {
        let failure = ChatFailure.classify(error)
        if failure == .unauthorized { endSession(expired: true) }
        return failure
    }

    private func endSession(expired: Bool) {
        guard let oldSession = session else { return }
        generation = UUID()
        do { try vault.clear() } catch { storageError = true }
        do { try drafts.remove(user: oldSession.username) } catch { storageError = true }
        session = nil; signingIn = false; sessionExpired = expired
        states = [:]; images = [:]; savedDrafts = [:]; savedOutgoing = [:]; channels = []
        channelsLoaded = false; channelsLoading = false; channelsError = nil
        selectedChannel = nil; photo = nil; retryRequest = nil
    }
}
