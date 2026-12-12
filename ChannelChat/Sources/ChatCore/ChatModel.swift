import Foundation
import Observation

@MainActor @Observable
public final class ChannelState {
    public let name: String
    public var draft: String
    public var scrollAnchor: String?
    public var atEnd = false
    public private(set) var historyRevision = 0
    public private(set) var historyAnchor: String?
    var messages: [ServerMessage] = []
    var outgoing: [OutgoingMessage] = []
    var loading = false
    var loaded = false
    var hasOlder = true
    var error: ChatFailure?

    init(name: String, draft: String = "") {
        self.name = name
        self.draft = draft
    }

    func restoreHistoryPosition(_ anchor: String?) {
        historyAnchor = anchor
        scrollAnchor = anchor
        historyRevision += 1
    }

    var rows: [ChatRow] {
        let history = messages.map {
            ChatRow(id: $0.id, sender: $0.from, content: $0.data, date: $0.date, delivery: nil, outgoingID: nil)
        }
        let pending = outgoing.map {
            ChatRow(id: "local-" + $0.id.uuidString, sender: "", content: .text($0.text), date: $0.date,
                    delivery: $0.status, outgoingID: $0.id)
        }
        return history + pending
    }

    func merge(_ page: [ServerMessage]) {
        var byID = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        for message in page where message.to == name { byID[message.id] = message }
        messages = byID.values.sorted { idAfter($1.id, $0.id) }
    }
}

private func idAfter(_ lhs: String, _ rhs: String) -> Bool {
    if let left = Int64(lhs), let right = Int64(rhs) { return left > right }
    return lhs > rhs
}

enum ImageState {
    case loading, loaded(Data), failed(ChatFailure)
}

@MainActor @Observable
public final class ChatModel {
    private(set) var session: ChatSession?
    private(set) var signingIn = false
    private(set) var loginError: ChatFailure?
    private(set) var sessionExpired = false
    private(set) var channels: [String] = []
    private(set) var channelsLoaded = false
    private(set) var channelsLoading = false
    private(set) var channelsError: ChatFailure?
    private(set) var storageError = false
    private(set) var states: [String: ChannelState] = [:]
    private(set) var images: [String: ImageState] = [:]
    private(set) var online = true
    private(set) var hasNetworkPath = true
    private(set) var active = true
    var selectedChannel: String?
    var photo: PhotoSelection?
    var retryRequest: RetryRequest?
    var pendingAlert: ChannelAlert?
    @ObservationIgnored var notify: ((ChannelAlert, Int) -> Void)?
    @ObservationIgnored var clearAlerts: ((String) -> Void)?

    @ObservationIgnored private let api: any ChatAPI
    @ObservationIgnored private let vault: any SessionVault
    @ObservationIgnored private let drafts: any DraftStorage
    @ObservationIgnored private let archive: ChatArchive
    @ObservationIgnored private var savedDrafts: [String: String] = [:]
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var polling = false
    @ObservationIgnored private var imageAccess: [String] = []
    private var account = AccountArchive()

    init(api: any ChatAPI, vault: any SessionVault, drafts: any DraftStorage, archive: ChatArchive = ChatArchive()) {
        self.api = api
        self.vault = vault
        self.drafts = drafts
        self.archive = archive
        do {
            if let restored = try vault.read() {
                try restoreAccount(restored.username)
                session = restored
            }
        } catch { storageError = true }
    }

    private func restoreAccount(_ user: String) throws {
        let stored = try archive.load(user: user)
        var restored = stored ?? AccountArchive()
        if stored == nil {
            restored.outgoing = try drafts.loadOutgoing(user: user).mapValues { $0.filter { $0.status != .sent } }
        }
        for channel in restored.outgoing.keys {
            restored.outgoing[channel] = restored.outgoing[channel]?.map { item in
                var item = item
                if item.status == .sending { item.status = .unconfirmed }
                return item
            }
        }
        savedDrafts = try drafts.load(user: user)
        account = restored
        channels = restored.channels ?? []
        channelsLoaded = restored.channels != nil
    }

    func login(username: String, password: String) async {
        guard !signingIn, session == nil else { return }
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !password.isEmpty else { loginError = .credentials; return }
        signingIn = true
        loginError = nil
        let ticket = generation
        defer { if generation == ticket { signingIn = false } }
        do {
            let result = try await api.login(username: name, password: password)
            guard generation == ticket else { return }
            do {
                try restoreAccount(result.username)
                try vault.save(result)
            } catch {
                loginError = .storage
                return
            }
            session = result
            online = true
            sessionExpired = false
            storageError = false
            openPendingAlert()
        } catch {
            guard generation == ticket else { return }
            loginError = ChatFailure.classify(error)
        }
    }

    func state(for channel: String) -> ChannelState {
        if let state = states[channel] { return state }
        let state = ChannelState(name: channel, draft: savedDrafts[channel] ?? "")
        if let saved = account.chats[channel], let history = saved.history {
            state.messages = history
            state.loaded = true
            state.hasOlder = saved.hasOlder
        }
        state.outgoing = account.outgoing[channel] ?? []
        states[channel] = state
        return state
    }

    func select(_ channel: String?) {
        guard channel != selectedChannel else { return }
        if let previous = selectedChannel { states[previous]?.atEnd = false }
        selectedChannel = channel
        guard let channel, session != nil else { return }
        if account.chats[channel] != nil {
            account.chats[channel]?.lastOpened = Date()
            persist()
        }
        Task { await loadMessages(channel: channel, older: false) }
    }

    func openPendingAlert() {
        guard let alert = pendingAlert, alert.account == session?.username else { return }
        pendingAlert = nil
        photo = nil
        select(alert.channel)
    }

    func setActive(_ value: Bool) { active = value }

    func setNetworkPath(_ available: Bool) {
        hasNetworkPath = available
        if !available { online = false }
    }

    func refreshChannels() async {
        guard let session, !channelsLoading else { return }
        guard hasNetworkPath else { channelsError = .offline; return }
        let ticket = generation
        channelsLoading = true
        defer { if generation == ticket { channelsLoading = false } }
        do {
            let result = try await api.channels(session: session)
            guard generation == ticket else { return }
            let sorted = Array(Set(result)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            channels = sorted
            channelsLoaded = true
            channelsError = nil
            online = true
            if account.channels != sorted {
                account.channels = sorted
                persist()
            }
        } catch {
            guard generation == ticket else { return }
            let failure = handle(error)
            if generation == ticket && failure != .cancelled { channelsError = failure }
        }
    }

    func sync() async {
        while polling && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard let session, active, !Task.isCancelled else { return }
        let ticket = generation
        polling = true
        defer { polling = false }
        await refreshChannels()
        guard stillSyncing(ticket) else { return }
        if let selectedChannel { await loadMessages(channel: selectedChannel, older: false) }
        guard stillSyncing(ticket), online else { return }
        let pending = account.outgoing.keys.sorted()
        for channel in pending { flush(channel) }
        let remaining = channels.filter { $0 != selectedChannel }
        for start in stride(from: 0, to: remaining.count, by: 6) {
            guard stillSyncing(ticket), online, session.username == self.session?.username else { break }
            let batch = remaining[start..<min(start + 6, remaining.count)]
            await withTaskGroup(of: Void.self) { group in
                for channel in batch {
                    group.addTask { await self.loadMessages(channel: channel, older: false, polling: true) }
                }
            }
            if start + 6 < remaining.count { try? await Task.sleep(for: .milliseconds(350)) }
        }
    }

    private func stillSyncing(_ ticket: UUID) -> Bool {
        generation == ticket && active && hasNetworkPath && !Task.isCancelled
    }

    func loadMessages(channel: String, older: Bool, polling: Bool = false) async {
        guard let session else { return }
        let chat = state(for: channel)
        guard !chat.loading, !older || (chat.loaded && chat.hasOlder) else { return }
        guard hasNetworkPath else { chat.error = .offline; return }
        let ticket = generation
        let anchor = chat.scrollAnchor ?? chat.rows.first?.id
        chat.loading = true
        defer { if generation == ticket { chat.loading = false } }
        var entry = account.chats[channel] ?? SavedChannel()
        var newCount = 0
        do {
            if older || entry.latestID == nil {
                let page = try await api.messages(channel: channel, cursor: older ? chat.messages.first?.id : nil,
                                                  older: true, session: session)
                guard generation == ticket else { return }
                chat.merge(page)
                chat.hasOlder = page.count == 20
                if !older {
                    entry.latestID = page.filter { $0.to == channel }.map(\.id).max(by: { idAfter($1, $0) }) ?? "0"
                }
                if older { chat.restoreHistoryPosition(anchor) }
                if !polling || selectedChannel == channel || !page.isEmpty { chat.loaded = true }
                else if !chat.loaded { chat.hasOlder = false }
            } else {
                for _ in 0..<10 {
                    guard let cursor = entry.latestID else { break }
                    let page = try await api.messages(channel: channel, cursor: cursor, older: false, session: session)
                    guard generation == ticket else { return }
                    let fresh = Dictionary(page.filter {
                        $0.to == channel && idAfter($0.id, cursor)
                    }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    chat.merge(page)
                    newCount += fresh.values.filter { $0.from != session.username }.count
                    if let newest = fresh.keys.max(by: { idAfter($1, $0) }) { entry.latestID = newest }
                    if page.count < 20 || fresh.isEmpty { break }
                }
                if !chat.loaded && !polling {
                    let page = try await api.messages(channel: channel, cursor: nil, older: true, session: session)
                    guard generation == ticket else { return }
                    chat.merge(page)
                    chat.hasOlder = page.count == 20 || chat.messages.count > page.count
                    chat.loaded = true
                } else if !chat.messages.isEmpty {
                    chat.loaded = true
                }
            }
            chat.error = nil
            online = true
        } catch {
            guard generation == ticket else { return }
            let failure = handle(error)
            guard generation == ticket else { return }
            if failure != .cancelled { chat.error = failure }
        }
        if !chat.messages.isEmpty { chat.loaded = true }
        entry.unread += newCount
        if let current = account.chats[channel] {
            entry.muted = current.muted
            entry.lastOpened = current.lastOpened
            entry.unread = current.unread + newCount
        }
        if selectedChannel == channel && entry.lastOpened == .distantPast { entry.lastOpened = Date() }
        entry.history = chat.loaded ? chat.messages : nil
        entry.hasOlder = chat.hasOlder
        let changed = account.chats[channel]?.latestID != entry.latestID ||
            account.chats[channel]?.history != entry.history || account.chats[channel]?.hasOlder != entry.hasOlder
        if changed || newCount > 0 {
            account.chats[channel] = entry
            let saved = persist()
            if saved, newCount > 0, active, selectedChannel != channel, !entry.muted, account.notificationsEnabled {
                notify?(ChannelAlert(account: session.username, channel: channel), newCount)
            }
        }
        if chat.loaded && online { flush(channel) }
    }

    func hasDraft(_ channel: String) -> Bool { !(savedDrafts[channel] ?? "").isEmpty }

    var notificationsEnabled: Bool { account.notificationsEnabled }
    func unread(_ channel: String) -> Int { account.chats[channel]?.unread ?? 0 }
    func isMuted(_ channel: String) -> Bool { account.chats[channel]?.muted ?? false }
    func setMuted(_ muted: Bool, channel: String) {
        account.chats[channel, default: SavedChannel()].muted = muted
        persist()
    }

    func setNotifications(_ enabled: Bool) {
        account.notificationsEnabled = enabled
        persist()
    }

    func reachedEnd(channel: String) {
        guard active, photo == nil, selectedChannel == channel, unread(channel) > 0 else { return }
        account.chats[channel]?.unread = 0
        persist()
    }

    func setDraft(_ text: String, channel: String) {
        guard let user = session?.username else { return }
        state(for: channel).draft = text
        savedDrafts[channel] = text.isEmpty ? nil : text
        do { try drafts.save(savedDrafts, user: user); storageError = false }
        catch { storageError = true }
    }

    @discardableResult
    func sendDraft(channel: String) -> UUID? {
        guard session != nil else { return nil }
        let chat = state(for: channel)
        guard !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let item = OutgoingMessage(text: chat.draft)
        guard updateQueue(chat.outgoing + [item], channel: channel) else { return nil }
        setDraft("", channel: channel)
        flush(channel)
        return item.id
    }

    func editQueued(channel: String, id: UUID, text: String) {
        var items = state(for: channel).outgoing
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let index = items.firstIndex(where: { $0.id == id && $0.status == .queued }) else { return }
        items[index].text = text
        if updateQueue(items, channel: channel) { flush(channel) }
    }

    func removeOutgoing(channel: String, id: UUID) {
        let items = state(for: channel).outgoing
        guard items.contains(where: { $0.id == id && $0.status != .sending }) else { return }
        if updateQueue(items.filter { $0.id != id }, channel: channel) { flush(channel) }
    }

    func requestRetry(channel: String, id: UUID) {
        guard state(for: channel).outgoing.first?.id == id,
              state(for: channel).outgoing.first?.status == .unconfirmed else { return }
        retryRequest = RetryRequest(channel: channel, outgoingID: id)
    }

    func confirmRetry(_ confirmedRequest: RetryRequest? = nil) {
        guard let request = confirmedRequest ?? retryRequest else { return }
        retryRequest = nil
        var items = state(for: request.channel).outgoing
        guard items.first?.id == request.outgoingID, items.first?.status == .unconfirmed else { return }
        items[0].status = .queued
        guard updateQueue(items, channel: request.channel) else { return }
        if online { flush(request.channel) }
        else if hasNetworkPath { Task { await loadMessages(channel: request.channel, older: false) } }
    }

    private func updateQueue(_ items: [OutgoingMessage], channel: String) -> Bool {
        let previous = account.outgoing[channel]
        account.outgoing[channel] = items.isEmpty ? nil : items
        guard persist() else {
            account.outgoing[channel] = previous
            return false
        }
        state(for: channel).outgoing = items
        return true
    }

    private func flush(_ channel: String) {
        guard active, online, hasNetworkPath, let session,
              account.outgoing[channel]?.first?.status == .queued else { return }
        let chat = state(for: channel)
        var items = chat.outgoing
        items[0].status = .sending
        guard updateQueue(items, channel: channel) else { return }
        let item = items[0]
        let ticket = generation
        Task { await transmit(item, chat: chat, session: session, ticket: ticket) }
    }

    private func transmit(_ item: OutgoingMessage, chat: ChannelState, session: ChatSession, ticket: UUID) async {
        guard generation == ticket else { return }
        guard active && hasNetworkPath else {
            var pending = chat.outgoing
            pending[0].status = .queued
            _ = updateQueue(pending, channel: chat.name)
            return
        }
        do {
            let id = try await api.send(text: item.text, channel: chat.name, session: session)
            guard generation == ticket else { return }
            chat.merge([ServerMessage(id: id, from: session.username, to: chat.name, data: .text(item.text),
                                      time: item.date.timeIntervalSince1970 * 1000)])
            chat.loaded = true
            account.chats[chat.name, default: SavedChannel()].history = chat.messages
            let remaining = Array(chat.outgoing.dropFirst())
            if updateQueue(remaining, channel: chat.name) { flush(chat.name) }
            else {
                chat.outgoing = remaining
                account.outgoing[chat.name] = remaining.isEmpty ? nil : remaining
            }
        } catch {
            guard generation == ticket else { return }
            let failure = ChatFailure.classify(error)
            let next: DeliveryStatus = failure == .unauthorized || failure == .offline ? .queued : .unconfirmed
            chat.outgoing[0].status = next
            account.outgoing[chat.name] = chat.outgoing
            persist()
            _ = handle(failure)
        }
    }

    func imageKey(path: String, full: Bool) -> String { (full ? "full/" : "thumb/") + path }

    func loadImage(path: String, full: Bool, retry: Bool = false) {
        guard let session else { return }
        let key = imageKey(path: path, full: full)
        if case .loading = images[key] { return }
        if case .loaded = images[key] { return }
        if !retry, case .failed = images[key] { return }
        if let data = archive.image(user: session.username, key: key) {
            keepImage(data, key: key)
            return
        }
        guard hasNetworkPath else { images[key] = .failed(.offline); return }
        images[key] = .loading
        let ticket = generation
        Task {
            do {
                let data = try await api.image(path: path, full: full, session: session)
                guard generation == ticket else { return }
                guard data.count <= ChatArchive.imageBudget else { throw ChatFailure.invalidResponse }
                do { try archive.saveImage(data, user: session.username, key: key) }
                catch { storageError = true }
                keepImage(data, key: key)
            } catch {
                guard generation == ticket else { return }
                let failure = handle(error)
                if generation == ticket { images[key] = .failed(failure) }
            }
        }
    }

    private func keepImage(_ data: Data, key: String) {
        images[key] = .loaded(data)
        imageAccess.removeAll { $0 == key }
        imageAccess.append(key)
        var bytes = imageAccess.reduce(0) { total, key in
            if case .loaded(let image) = images[key] { return total + image.count }
            return total
        }
        while bytes > ChatArchive.imageBudget && imageAccess.count > 1 {
            let oldest = imageAccess.removeFirst()
            if case .loaded(let image) = images.removeValue(forKey: oldest) { bytes -= image.count }
        }
    }

    func logout() {
        guard let oldSession = session else { return }
        do { try archive.remove(user: oldSession.username) } catch { storageError = true }
        do { try drafts.remove(user: oldSession.username) } catch { storageError = true }
        clearAlerts?(oldSession.username)
        if pendingAlert?.account == oldSession.username { pendingAlert = nil }
        endSession(expired: false)
        Task { await api.logout(session: oldSession) }
    }

    @discardableResult private func persist() -> Bool {
        guard let user = session?.username else { return false }
        do {
            try archive.save(account, user: user)
            storageError = false
            return true
        } catch {
            storageError = true
            return false
        }
    }

    private func handle(_ error: any Error) -> ChatFailure {
        let failure = ChatFailure.classify(error)
        if failure == .connection || failure == .offline { online = false }
        if failure == .unauthorized { endSession(expired: true) }
        return failure
    }

    private func endSession(expired: Bool) {
        guard let oldSession = session else { return }
        if expired {
            for channel in account.outgoing.keys {
                account.outgoing[channel] = account.outgoing[channel]?.map { item in
                    var item = item
                    if item.status == .sending { item.status = .unconfirmed }
                    return item
                }
            }
            do { try archive.save(account, user: oldSession.username) }
            catch { storageError = true }
        }
        generation = UUID()
        do { try vault.clear() } catch { storageError = true }
        session = nil
        signingIn = false
        sessionExpired = expired
        account = AccountArchive()
        savedDrafts = [:]
        states = [:]
        images = [:]
        imageAccess = []
        channels = []
        channelsLoaded = false
        channelsLoading = false
        channelsError = nil
        selectedChannel = nil
        photo = nil
        retryRequest = nil
    }
}
