import SwiftUI

struct ConversationView: View {
    @Bindable var model: ChatModel
    @Bindable var chat: ChannelState
    let wide: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if chat.loading { ProgressView("messages.loading").frame(maxWidth: .infinity) }
                    if chat.loaded && chat.hasOlder {
                        Button("messages.older") { Task { await model.loadMessages(channel: chat.name, older: true) } }
                            .buttonStyle(.bordered).disabled(chat.loading).frame(maxWidth: .infinity)
                            .accessibilityIdentifier("older")
                    }
                    if let error = chat.error {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(LocalizedStringKey(error.localizationKey), systemImage: "exclamationmark.circle")
                                .foregroundStyle(.red)
                            Button("retry") { Task { await model.loadMessages(channel: chat.name, older: false) } }
                                .disabled(chat.loading)
                        }
                        .padding().frame(maxWidth: .infinity, alignment: .leading)
                        .background(.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                    }
                    if chat.loaded && chat.rows.isEmpty {
                        ContentUnavailableView("messages.empty", systemImage: "bubble.left")
                    }
                    ForEach(chat.rows) { row in
                        MessageBubble(model: model, channel: chat.name, row: row)
                            .id(row.id).accessibilityIdentifier("message_" + row.id)
                    }
                }
                .scrollTargetLayout()
                .padding(16)
            }
            .defaultScrollAnchor(.bottom)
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
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .toolbar {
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
                Button { model.sendDraft(channel: chat.name) } label: {
                    Image(systemName: chat.sending ? "ellipsis" : "arrow.up")
                        .font(.title3.bold()).padding(13)
                        .foregroundStyle(.white).background(.indigo, in: Circle())
                }
                .disabled(chat.sending || chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
                if delivery == .unconfirmed, let id = row.outgoingID {
                    ViewThatFits(in: .horizontal) {
                        HStack { retryActions(id) }
                        VStack(alignment: .leading) { retryActions(id) }
                    }
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder private func retryActions(_ id: UUID) -> some View {
        Button("send.retry") { model.requestRetry(channel: channel, id: id) }
            .buttonStyle(.bordered).disabled(model.state(for: channel).sending)
        Button("send.restore") { model.returnToEditor(channel: channel, id: id) }
            .buttonStyle(.bordered)
    }
}
