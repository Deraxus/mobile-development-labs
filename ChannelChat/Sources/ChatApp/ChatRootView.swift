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
        .fullScreenCover(item: $model.photo) { selection in
            PhotoView(model: model, selection: selection)
        }
        .alert("send.retry.title", isPresented: Binding(get: { model.retryRequest != nil },
                                                       set: { if !$0 { model.retryRequest = nil } }),
               presenting: model.retryRequest) { request in
            Button("send.retry.confirm") { model.confirmRetry(request) }
            Button("cancel", role: .cancel) { model.retryRequest = nil }
        } message: { _ in
            Text("send.retry.warning")
        }
    }
}

struct ChannelListView: View {
    @Bindable var model: ChatModel
    @Environment(\.demoMode) private var demoMode
    @Environment(\.demoControls) private var demoControls
    @State private var permissionDenied = false

    var body: some View {
        List {
            if demoMode { Text("demo.banner").font(.caption).foregroundStyle(.secondary) }
            if model.storageError { Text("error.storage").foregroundStyle(.red) }
            if let error = model.channelsError {
                Section {
                    Label(LocalizedStringKey(error.localizationKey), systemImage: "wifi.exclamationmark")
                        .foregroundStyle(.red)
                    if model.channelsLoaded { Text("cache.saved").font(.caption).foregroundStyle(.secondary) }
                    Button("retry") { Task { await model.sync() } }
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
                            if model.hasDraft(channel) {
                                Text("draft.label").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        Spacer(minLength: 0)
                        if model.isMuted(channel) {
                            Image(systemName: "bell.slash").foregroundStyle(.secondary)
                                .accessibilityLabel(Text("notifications.muted"))
                        }
                        if model.unread(channel) > 0 {
                            Text(model.unread(channel), format: .number)
                                .font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                                .foregroundStyle(.white).background(.indigo, in: Capsule())
                                .accessibilityLabel(Text("unread.count \(model.unread(channel))"))
                                .accessibilityIdentifier("unread_" + channel)
                        }
                        if model.selectedChannel == channel { Image(systemName: "checkmark").foregroundStyle(.indigo) }
                    }
                    .padding(.vertical, 5)
                }
                .contextMenu {
                    Button(model.isMuted(channel) ? "notifications.unmute" : "notifications.mute") {
                        model.setMuted(!model.isMuted(channel), channel: channel)
                    }
                }
                .listRowBackground(model.selectedChannel == channel ? Color.indigo.opacity(0.08) : Color(uiColor: .secondarySystemGroupedBackground))
                .accessibilityIdentifier("channel_" + channel)
                .accessibilityAddTraits(model.selectedChannel == channel ? .isSelected : [])
            }
        }
        .navigationTitle("channels.title")
        .refreshable { await model.sync() }
        .alert("notifications.denied", isPresented: $permissionDenied) {
            Button("notifications.settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("close", role: .cancel) {}
        } message: { Text("notifications.denied.help") }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("logout") { model.logout() }.accessibilityIdentifier("logout")
            }
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Button { Task { await model.sync() } } label: {
                        Label("channels.refresh", systemImage: "arrow.clockwise")
                    }
                    Button {
                        guard let account = model.session?.username else { return }
                        if model.notificationsEnabled {
                            model.setNotifications(false)
                        } else {
                            Task {
                                let granted = await ChatNotifications.requestPermission()
                                guard model.session?.username == account else { return }
                                model.setNotifications(granted)
                                permissionDenied = !granted
                            }
                        }
                    } label: {
                        Label(LocalizedStringKey(model.notificationsEnabled ? "notifications.disable" : "notifications.enable"),
                              systemImage: model.notificationsEnabled ? "bell.slash" : "bell")
                    }
                    .accessibilityIdentifier("toggleNotifications")
                    if let demoControls {
                        Button(model.hasNetworkPath ? "demo.disconnect" : "demo.connect") {
                            model.setNetworkPath(!model.hasNetworkPath)
                        }
                        .accessibilityIdentifier("demoNetwork")
                        ForEach(model.channels, id: \.self) { channel in
                            Button {
                                Task {
                                    await demoControls.addMessage(channel, model.session?.username ?? "")
                                    await model.loadMessages(channel: channel, older: false)
                                }
                            } label: { Text("demo.inject \(channel)") }
                            .disabled(!model.hasNetworkPath)
                            .accessibilityIdentifier("demoNew_" + channel)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .accessibilityLabel(Text("channels.actions"))
                }
                .accessibilityIdentifier("channelActions")
            }
        }
    }
}
