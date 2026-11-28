import XCTest
@testable import ChatCore

@MainActor private final class MemoryVault: SessionVault {
    var value: ChatSession? = ChatSession(username: "alice", token: "test-token")
    var clears = 0
    func read() throws -> ChatSession? { value }
    func save(_ session: ChatSession) throws { value = session }
    func clear() throws { clears += 1; value = nil }
}

private actor TestAPI: ChatAPI {
    var failure: ChatFailure?
    var failSend = false
    var delay: Duration = .milliseconds(20)
    var sendCalls = 0
    var messageCalls = 0
    var loginCalls = 0
    var channelCalls = 0
    var imageCalls = 0
    var delivered: [ServerMessage] = []
    func configure(failure: ChatFailure? = nil, failSend: Bool = false, delay: Duration = .milliseconds(20)) {
        self.failure = failure; self.failSend = failSend; self.delay = delay
    }
    func counts() -> (send: Int, messages: Int, login: Int, channels: Int, images: Int) {
        (sendCalls, messageCalls, loginCalls, channelCalls, imageCalls)
    }
    func login(username: String, password: String) async throws -> ChatSession {
        loginCalls += 1
        try await Task.sleep(for: delay)
        if password != "correct" { throw ChatFailure.credentials }
        return ChatSession(username: username, token: "test-token")
    }
    func channels(session: ChatSession) async throws -> [String] {
        channelCalls += 1
        try await Task.sleep(for: delay)
        if let failure { throw failure }
        return ["b@channel", "a@channel", "a@channel"]
    }
    func messages(channel: String, cursor: String?, older: Bool, session: ChatSession) async throws -> [ServerMessage] {
        messageCalls += 1
        try await Task.sleep(for: delay)
        if let failure { throw failure }
        let all = (1...55).map {
            ServerMessage(id: String($0), from: "student", to: channel, data: .text("\(channel) \($0)"), time: Double($0))
        } + delivered.filter { $0.to == channel }
        let bound = Int(cursor ?? (older ? "999999" : "0")) ?? 0
        let filtered = all.filter { older ? (Int($0.id) ?? 0) < bound : (Int($0.id) ?? 0) > bound }
        return Array(older ? filtered.reversed().prefix(20) : filtered.prefix(20))
    }
    func send(text: String, channel: String, session: ChatSession) async throws -> String {
        sendCalls += 1
        try await Task.sleep(for: delay)
        if let failure { throw failure }
        if failSend { throw ChatFailure.connection }
        let id = String(1000 + sendCalls)
        delivered.append(ServerMessage(id: id, from: session.username, to: channel, data: .text(text), time: Date().timeIntervalSince1970))
        return id
    }
    func image(path: String, full: Bool, session: ChatSession) async throws -> Data {
        imageCalls += 1
        try await Task.sleep(for: delay)
        if let failure { throw failure }
        return Data([1, 2, 3])
    }
    func logout(session: ChatSession) async {}
}

final class ChatModelTests: XCTestCase {
    @MainActor private func make() -> (ChatModel, TestAPI, MemoryVault, FileDraftStorage, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = FileDraftStorage(directory: directory)
        let vault = MemoryVault()
        let api = TestAPI()
        return (ChatModel(api: api, vault: vault, drafts: storage), api, vault, storage, directory)
    }
    @MainActor private func waitUntil(_ predicate: () -> Bool) async {
        for _ in 0..<300 {
            if predicate() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for state")
    }

    @MainActor func testRestoresSessionAndDoesNotRepeatChannelLoading() async {
        let (model, api, _, _, _) = make()
        XCTAssertEqual(model.session?.username, "alice")
        model.start(); model.start()
        await waitUntil { model.channelsLoaded }
        model.start()
        let calls = await api.counts()
        XCTAssertEqual(calls.channels, 1)
        XCTAssertEqual(model.channels, ["a@channel", "b@channel"])
    }

    @MainActor func testLoginErrorAndDuplicateTap() async {
        let (model, api, vault, _, _) = make()
        model.logout()
        async let first: Void = model.login(username: "alice", password: "wrong")
        async let second: Void = model.login(username: "alice", password: "wrong")
        _ = await (first, second)
        XCTAssertEqual(model.loginError, .credentials)
        let counts = await api.counts()
        XCTAssertEqual(counts.login, 1)
        await model.login(username: "alice", password: "correct")
        XCTAssertEqual(vault.value?.username, "alice")
        XCTAssertNotNil(model.session)
    }

    @MainActor func testPaginationMergesWithoutDuplicatesAndKeepsAnchor() async {
        let (model, _, _, _, _) = make()
        let state = model.state(for: "a@channel")
        await model.loadMessages(channel: state.name, older: false)
        XCTAssertEqual(state.messages.count, 20)
        XCTAssertEqual(state.messages.first?.id, "36")
        state.scrollAnchor = "40"
        await model.loadMessages(channel: state.name, older: true)
        XCTAssertEqual(state.messages.count, 40)
        XCTAssertEqual(state.scrollAnchor, "40")
        await model.loadMessages(channel: state.name, older: true)
        XCTAssertEqual(state.messages.count, 55)
        XCTAssertFalse(state.hasOlder)
        await model.loadMessages(channel: state.name, older: false)
        XCTAssertEqual(Set(state.messages.map(\.id)).count, 55)
    }

    @MainActor func testRefreshAndOlderFailureKeepLoadedMessages() async {
        let (model, api, _, _, _) = make()
        let state = model.state(for: "a@channel")
        await model.loadMessages(channel: state.name, older: false)
        await api.configure(failure: .connection)
        await model.loadMessages(channel: state.name, older: true)
        XCTAssertEqual(state.messages.count, 20)
        XCTAssertEqual(state.error, .connection)
        await model.loadMessages(channel: state.name, older: false)
        XCTAssertEqual(state.messages.count, 20)
    }

    @MainActor func testDraftsSurviveRestartAndAreSeparatedByUserAndChannel() async throws {
        let (model, api, vault, storage, _) = make()
        model.setDraft("first", channel: "a@channel")
        model.setDraft("second", channel: "b@channel")
        let restored = ChatModel(api: api, vault: vault, drafts: storage)
        XCTAssertEqual(restored.state(for: "a@channel").draft, "first")
        XCTAssertEqual(restored.state(for: "b@channel").draft, "second")
        vault.value = ChatSession(username: "bob", token: "other")
        let other = ChatModel(api: api, vault: vault, drafts: storage)
        XCTAssertEqual(other.state(for: "a@channel").draft, "")
        XCTAssertEqual(try storage.load(user: "alice")["a@channel"], "first")
    }

    @MainActor func testLogoutDeletesOnlyCurrentUsersLocalData() throws {
        let (model, _, vault, storage, _) = make()
        try storage.save(["a": "bob draft"], user: "bob")
        model.setDraft("alice draft", channel: "a")
        model.logout()
        XCTAssertNil(vault.value)
        XCTAssertTrue(try storage.load(user: "alice").isEmpty)
        XCTAssertEqual(try storage.load(user: "bob")["a"], "bob draft")
        XCTAssertTrue(model.states.isEmpty)
    }

    @MainActor func testWhitespaceDoesNotSendAndRapidTapSendsOnce() async {
        let (model, api, _, _, _) = make()
        model.setDraft(" \n \t", channel: "a")
        model.sendDraft(channel: "a")
        model.setDraft("hello", channel: "a")
        model.sendDraft(channel: "a"); model.sendDraft(channel: "a")
        await waitUntil { model.state(for: "a").outgoing.first?.status == .sent }
        let counts = await api.counts()
        XCTAssertEqual(counts.send, 1)
        XCTAssertEqual(model.state(for: "a").draft, "")
    }

    @MainActor func testNewDraftTypedDuringSendingIsNotCleared() async {
        let (model, api, _, _, _) = make()
        await api.configure(delay: .milliseconds(100))
        model.setDraft("old text", channel: "a")
        model.sendDraft(channel: "a")
        model.setDraft("new text", channel: "a")
        await waitUntil { model.state(for: "a").outgoing.first?.status == .sent }
        XCTAssertEqual(model.state(for: "a").draft, "new text")
    }

    @MainActor func testUnconfirmedSendNeedsManualConfirmationAndKeepsLocalID() async {
        let (model, api, _, _, _) = make()
        await api.configure(failSend: true)
        model.setDraft("keep me", channel: "a")
        model.sendDraft(channel: "a")
        await waitUntil { model.state(for: "a").outgoing.first?.status == .unconfirmed }
        let id = model.state(for: "a").outgoing[0].id
        XCTAssertEqual(model.state(for: "a").draft, "keep me")
        model.sendDraft(channel: "a")
        XCTAssertNotNil(model.retryRequest)
        let before = await api.counts()
        XCTAssertEqual(before.send, 1)
        await api.configure()
        model.confirmRetry()
        await waitUntil { model.state(for: "a").outgoing.first?.status == .sent }
        XCTAssertEqual(model.state(for: "a").outgoing.count, 1)
        XCTAssertEqual(model.state(for: "a").outgoing[0].id, id)
        let after = await api.counts()
        XCTAssertEqual(after.send, 2)
    }

    @MainActor func testConfirmedSendDoesNotDuplicateWhenHistoryRefreshes() async {
        let (model, _, _, _, _) = make()
        model.setDraft("hello", channel: "a")
        model.sendDraft(channel: "a")
        await waitUntil { model.state(for: "a").outgoing.first?.status == .sent }
        await model.loadMessages(channel: "a", older: false)
        let rows = model.state(for: "a").rows.filter { $0.content == .text("hello") }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.delivery, .sent)
    }

    @MainActor func testUnconfirmedMessageAlsoSurvivesRestart() async {
        let (model, api, vault, storage, _) = make()
        await api.configure(failSend: true)
        model.setDraft("old", channel: "a")
        model.sendDraft(channel: "a")
        await waitUntil { model.state(for: "a").outgoing.first?.status == .unconfirmed }
        model.setDraft("new", channel: "a")
        let restored = ChatModel(api: api, vault: vault, drafts: storage)
        XCTAssertEqual(restored.state(for: "a").draft, "new")
        XCTAssertEqual(restored.state(for: "a").outgoing.first?.text, "old")
        XCTAssertEqual(restored.state(for: "a").outgoing.first?.status, .unconfirmed)
    }

    @MainActor func testReturnToEditorPreservesExistingText() async {
        let (model, api, _, _, _) = make()
        await api.configure(failSend: true)
        model.setDraft("old", channel: "a"); model.sendDraft(channel: "a")
        await waitUntil { model.state(for: "a").outgoing.first?.status == .unconfirmed }
        model.setDraft("new", channel: "a")
        model.returnToEditor(channel: "a", id: model.state(for: "a").outgoing[0].id)
        XCTAssertEqual(model.state(for: "a").draft, "new\n\nold")
    }

    @MainActor func testLateChannelResponseCannotReplaceCurrentChat() async {
        let (model, api, _, _, _) = make()
        await api.configure(delay: .milliseconds(100))
        model.select("a"); model.select("b")
        await waitUntil { model.state(for: "a").loaded && model.state(for: "b").loaded }
        XCTAssertEqual(model.selectedChannel, "b")
        XCTAssertTrue(model.state(for: "b").messages.allSatisfy { $0.to == "b" })
    }

    @MainActor func testLateResponseAfterLogoutIsDiscarded() async {
        let (model, api, _, _, _) = make()
        await api.configure(delay: .milliseconds(100))
        let loading = Task { await model.refreshChannels() }
        try? await Task.sleep(for: .milliseconds(10))
        model.logout()
        await loading.value
        XCTAssertNil(model.session)
        XCTAssertTrue(model.channels.isEmpty)
    }

    @MainActor func testSimultaneousUnauthorizedResponsesClearSessionOnce() async {
        let (model, api, vault, _, _) = make()
        await api.configure(failure: .unauthorized)
        async let channels: Void = model.refreshChannels()
        async let a: Void = model.loadMessages(channel: "a", older: false)
        async let b: Void = model.loadMessages(channel: "b", older: false)
        _ = await (channels, a, b)
        XCTAssertNil(model.session)
        XCTAssertTrue(model.sessionExpired)
        XCTAssertEqual(vault.clears, 1)
    }

    @MainActor func testCachedImagesAndChatSelectionDoNotTriggerNewRequests() async {
        let (model, api, _, _, _) = make()
        model.select("a")
        await waitUntil { model.state(for: "a").loaded }
        model.select("a"); model.ensureMessages("a")
        model.loadImage(path: "p", full: true)
        await waitUntil { if case .loaded = model.images["full/p"] { return true }; return false }
        model.loadImage(path: "p", full: true)
        let counts = await api.counts()
        XCTAssertEqual(counts.messages, 1)
        XCTAssertEqual(counts.images, 1)
    }

    @MainActor func testInterruptedSendRestoresAsUnconfirmed() throws {
        let (_, _, _, storage, _) = make()
        try storage.saveOutgoing(["a": [OutgoingMessage(text: "interrupted")]], user: "alice")
        let restored = try storage.loadOutgoing(user: "alice")
        XCTAssertEqual(restored["a"]?.first?.status, .unconfirmed)
    }

    func testServerModelsDecodeNumericAndStringIdentifiers() throws {
        let numeric = Data(#"{"id":12,"from":"a","to":"b","data":{"Text":{"text":"hello"}},"time":1790000000000}"#.utf8)
        let string = Data(#"{"id":"13","from":"a","to":"b","data":{"Image":{"link":"photo.png"}},"time":"1790000000"}"#.utf8)
        let first = try JSONDecoder().decode(ServerMessage.self, from: numeric)
        let second = try JSONDecoder().decode(ServerMessage.self, from: string)
        XCTAssertEqual(first.id, "12")
        XCTAssertEqual(first.date, second.date)
        XCTAssertEqual(second.data, .image("photo.png"))
    }
}
