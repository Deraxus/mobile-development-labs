import SwiftUI

struct ConversationView: View {
    @Bindable var model: ChatModel
    @Bindable var chat: ChannelState
    let wide: Bool
    @State private var queuedByUser: UUID?
    @FocusState private var editorFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.demoControls) private var demoControls

    private struct ScrollEnd: Equatable {
        let visible: Bool
        let height: CGFloat
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if chat.loading && !chat.loaded { ProgressView("messages.loading").frame(maxWidth: .infinity) }
                    if chat.loaded && chat.hasOlder {
                        Button("messages.older") { Task { await model.loadMessages(channel: chat.name, older: true) } }
                            .buttonStyle(.bordered).disabled(chat.loading).frame(maxWidth: .infinity)
                            .accessibilityIdentifier("older")
                    }
                    if !chat.loaded && (!model.hasNetworkPath || chat.error != nil) {
                        ContentUnavailableView("chat.uncached", systemImage: "tray")
                    }
                    if chat.loaded && chat.messages.isEmpty {
                        ContentUnavailableView("messages.empty", systemImage: "bubble.left")
                    }
                    ForEach(chat.rows) { row in
                        MessageBubble(model: model, channel: chat.name, row: row)
                            .id(row.id)
                    }
                    Color.clear.frame(height: 1).id("conversationEnd").accessibilityHidden(true)
                }
                .scrollTargetLayout()
                .padding(16)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollGeometryChange(for: ScrollEnd.self) { geometry in
                ScrollEnd(visible: geometry.visibleRect.maxY >= geometry.contentSize.height - 4,
                          height: geometry.contentSize.height)
            } action: { _, end in
                chat.atEnd = end.visible
                if end.visible { model.reachedEnd(channel: chat.name) }
            }
            .onChange(of: model.active) { _, active in
                if active && chat.atEnd { model.reachedEnd(channel: chat.name) }
            }
            .onChange(of: model.photo) { _, photo in
                if photo == nil && chat.atEnd { model.reachedEnd(channel: chat.name) }
            }
            .onChange(of: model.unread(chat.name)) { _, count in
                guard count > 0, chat.atEnd else { return }
                // A short conversation can fit without changing the scroll offset.
                proxy.scrollTo("conversationEnd", anchor: .bottom)
                model.reachedEnd(channel: chat.name)
            }
            .onChange(of: chat.loaded, initial: true) { _, loaded in
                if loaded && chat.scrollAnchor == nil {
                    proxy.scrollTo("conversationEnd", anchor: .bottom)
                }
            }
            .onChange(of: queuedByUser) { _, id in
                if id != nil { proxy.scrollTo("conversationEnd", anchor: .bottom) }
            }
            .scrollPosition(id: Binding(get: { chat.scrollAnchor }, set: { if let value = $0 { chat.scrollAnchor = value } }), anchor: .top)
            .onChange(of: chat.historyRevision) { _, _ in
                if let anchor = chat.historyAnchor {
                    withTransaction(Transaction(animation: nil)) { proxy.scrollTo(anchor, anchor: .top) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await model.loadMessages(channel: chat.name, older: false) }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(chat.name).navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let error = chat.error ?? (model.hasNetworkPath ? nil : .offline) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(LocalizedStringKey(error.localizationKey), systemImage: "wifi.exclamationmark")
                            if chat.loaded { Text("cache.saved").font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 8)
                        Button("retry") { Task { await model.loadMessages(channel: chat.name, older: false) } }
                            .disabled(chat.loading)
                    }
                    .font(.subheadline)
                    .padding(12)
                    .background(.bar)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if model.unread(chat.name) > 0 && !chat.atEnd {
                        Button("messages.new") {
                            withAnimation { proxy.scrollTo("conversationEnd", anchor: .bottom) }
                        }
                        .buttonStyle(.borderedProminent).padding(6)
                        .accessibilityIdentifier("jumpToNew")
                    }
                    composer
                }
            }
            .toolbar {
                if let demoControls {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task {
                                await demoControls.addMessage(chat.name, model.session?.username ?? "")
                                await model.loadMessages(channel: chat.name, older: false)
                            }
                        } label: { Image(systemName: "text.bubble") }
                        .accessibilityLabel(Text("demo.inject \(chat.name)"))
                        .accessibilityIdentifier("demoIncoming")
                        .disabled(!model.hasNetworkPath || !chat.loaded || chat.loading)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.setMuted(!model.isMuted(chat.name), channel: chat.name)
                    } label: {
                        Image(systemName: model.isMuted(chat.name) ? "bell.slash" : "bell")
                    }
                    .accessibilityLabel(Text(model.isMuted(chat.name) ? "notifications.unmute" : "notifications.mute"))
                    .accessibilityIdentifier("muteChannel")
                }
                if wide {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { model.select(nil) } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel(Text("channels.back"))
                            .accessibilityIdentifier("closeChat")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await model.loadMessages(channel: chat.name, older: false) } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(chat.loading).accessibilityLabel(Text("messages.refresh"))
                    .accessibilityIdentifier("refreshMessages")
                }
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if model.storageError { Text("error.storage").font(.caption).foregroundStyle(.red) }
            HStack(alignment: .bottom, spacing: 12) {
                TextField("message.placeholder", text: Binding(get: { chat.draft },
                    set: { model.setDraft($0, channel: chat.name) }), axis: .vertical)
                    .lineLimit(1...(dynamicTypeSize.isAccessibilitySize ? 3 : 6)).padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("draft")
                    .focused($editorFocused)
                Button {
                    if let id = model.sendDraft(channel: chat.name) {
                        editorFocused = false
                        queuedByUser = id
                    }
                } label: {
                    Image(systemName: model.online ? "arrow.up" : "tray.and.arrow.down")
                        .font(.title3.bold()).padding(13)
                        .foregroundStyle(.white).background(.indigo, in: Circle())
                }
                .disabled(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel(Text("send.title")).accessibilityIdentifier("send")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }
}

private struct MessageBubble: View {
    @Bindable var model: ChatModel
    let channel: String
    let row: ChatRow
    @State private var editing = false
    @State private var retrying = false
    @State private var editedText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(row.sender.isEmpty ? model.session?.username ?? "" : row.sender)
                    .font(.caption.weight(.semibold)).foregroundStyle(.indigo)
                Spacer()
                Text(row.date, style: .time).font(.caption2).foregroundStyle(.secondary)
            }
            switch row.content {
            case .text(let text): Text(text).textSelection(.enabled)
            case .image(let path):
                if case .loaded(let data) = model.images[model.imageKey(path: path, full: false)], UIImage(data: data) != nil {
                    Button { model.photo = PhotoSelection(channel: channel, path: path) } label: {
                        ChatImage(model: model, path: path, full: false)
                            .frame(minHeight: 100, maxHeight: 190).frame(maxWidth: .infinity).clipped()
                    }
                    .buttonStyle(.plain).accessibilityLabel(Text("image.open"))
                    .accessibilityIdentifier("image_" + path)
                } else {
                    ChatImage(model: model, path: path, full: false)
                        .frame(minHeight: 100, maxHeight: 190).frame(maxWidth: .infinity)
                }
            }
            if let delivery = row.delivery {
                Text(LocalizedStringKey("delivery." + delivery.rawValue))
                    .font(.caption).foregroundStyle(delivery == .unconfirmed ? .orange : .secondary)
                if delivery == .unconfirmed { Text("send.checkHistory").font(.caption).foregroundStyle(.secondary) }
                if let id = row.outgoingID, delivery != .sending {
                    VStack(alignment: .leading) { queueActions(id, delivery: delivery) }
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder private func queueActions(_ id: UUID, delivery: DeliveryStatus) -> some View {
        if delivery == .queued {
            Button("queue.edit") {
                if case .text(let text) = row.content { editedText = text }
                editing = true
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("editQueued")
            .sheet(isPresented: $editing) {
                NavigationStack {
                    Form {
                        TextField("message.placeholder", text: $editedText, axis: .vertical)
                            .accessibilityIdentifier("queuedEditText")
                    }
                    .navigationTitle("queue.edit")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("cancel") { editing = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("queue.save") {
                                model.editQueued(channel: channel, id: id, text: editedText)
                                editing = false
                            }
                            .disabled(editedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
        } else {
            Button("send.retry") { retrying = true }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("retryOutgoing")
                .alert("send.retry.title", isPresented: $retrying) {
                    Button("send.retry.confirm") {
                        model.confirmRetry(RetryRequest(channel: channel, outgoingID: id))
                    }
                    Button("cancel", role: .cancel) {}
                } message: {
                    Text("send.retry.warning")
                }
        }
        Button(delivery == .queued ? "queue.cancel" : "queue.remove", role: .destructive) {
            model.removeOutgoing(channel: channel, id: id)
        }
        .buttonStyle(.bordered)
    }
}
