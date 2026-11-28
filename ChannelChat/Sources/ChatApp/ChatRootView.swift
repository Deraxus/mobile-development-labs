import SwiftUI

struct ChatRootView: View {
    @Bindable var model: ChatModel
    @State private var landscape = false

    var body: some View {
        GeometryReader { geometry in
            Group {
                if landscape {
                    HStack(spacing: 0) {
                        NavigationStack { ChannelListView(model: model) }
                            .frame(width: min(320, geometry.size.width * 0.34))
                        Divider()
                        NavigationStack {
                            if let channel = model.selectedChannel {
                                ConversationView(model: model, chat: model.state(for: channel), wide: true)
                                    .id(channel)
                            } else {
                                ContentUnavailableView("chat.choose", systemImage: "bubble.left.and.bubble.right")
                            }
                        }
                    }
                    .accessibilityIdentifier("landscapeLayout")
                } else {
                    NavigationStack(path: Binding(get: { model.selectedChannel.map { [$0] } ?? [] },
                                                  set: { model.select($0.last) })) {
                        ChannelListView(model: model)
                            .navigationDestination(for: String.self) { channel in
                                ConversationView(model: model, chat: model.state(for: channel), wide: false)
                                    .id(channel)
                            }
                    }
                }
            }
            .onAppear { landscape = geometry.size.width > geometry.size.height }
            .onChange(of: geometry.size.width) { _, _ in
                landscape = geometry.size.width > geometry.size.height
            }
        }
        .onAppear { model.start() }
        .fullScreenCover(item: $model.photo) { selection in
            PhotoView(model: model, selection: selection)
        }
        .confirmationDialog("send.retry.title", isPresented: Binding(get: { model.retryRequest != nil },
                                                                   set: { if !$0 { model.retryRequest = nil } }),
                            titleVisibility: .visible, presenting: model.retryRequest) { request in
            Button("send.retry.confirm") { model.confirmRetry(request) }
            Button("cancel", role: .cancel) { model.retryRequest = nil }
        } message: { _ in Text("send.retry.warning") }
    }
}

struct ChannelListView: View {
    @Bindable var model: ChatModel
    @Environment(\.demoMode) private var demoMode

    var body: some View {
        List {
            if demoMode { Text("demo.banner").font(.caption).foregroundStyle(.secondary) }
            if model.storageError { Text("error.storage").foregroundStyle(.red) }
            if let error = model.channelsError {
                Section {
                    Label(LocalizedStringKey(error.localizationKey), systemImage: "wifi.exclamationmark")
                        .foregroundStyle(.red)
                    Button("retry") { Task { await model.refreshChannels() } }
                }
            }
            if model.channelsLoading && model.channels.isEmpty {
                ProgressView("channels.loading")
            } else if model.channelsLoaded && model.channels.isEmpty {
                ContentUnavailableView("channels.empty", systemImage: "bubble.left")
            }
            ForEach(model.channels, id: \.self) { channel in
                Button { model.select(channel) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "number.circle.fill").font(.title2).foregroundStyle(.indigo)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(channel).foregroundStyle(.primary)
                            if let state = model.states[channel], !state.draft.isEmpty {
                                Text("draft.label").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        Spacer(minLength: 0)
                        if model.selectedChannel == channel { Image(systemName: "checkmark").foregroundStyle(.indigo) }
                    }
                    .padding(.vertical, 5)
                }
                .listRowBackground(model.selectedChannel == channel ? Color.indigo.opacity(0.08) : Color(uiColor: .secondarySystemGroupedBackground))
                .accessibilityIdentifier("channel_" + channel)
                .accessibilityAddTraits(model.selectedChannel == channel ? .isSelected : [])
            }
        }
        .navigationTitle("channels.title")
        .refreshable { await model.refreshChannels() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("logout") { model.logout() }.accessibilityIdentifier("logout")
            }
            ToolbarItem(placement: .topBarLeading) {
                Button { Task { await model.refreshChannels() } } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel(Text("channels.refresh"))
                    .disabled(model.channelsLoading)
            }
        }
    }
}
