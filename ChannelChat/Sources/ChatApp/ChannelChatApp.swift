import Network
import SwiftUI

@main
struct ChannelChatApp: App {
    @UIApplicationDelegateAdaptor(ChatNotifications.self) private var notifications
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ChatModel
    @State private var revision = 0
    private let demo: DemoControls?

    init() {
        let support = URL.applicationSupportDirectory.appendingPathComponent("ChatDrafts", isDirectory: true)
        #if DEBUG
        if let scenario = DemoChatAPI.scenario {
            let directory = support.appendingPathComponent("Tests-" + scenario)
            let vault = KeychainSessionVault(service: "ru.deraxus.mobilelabs.channelchat.tests." + scenario)
            if ProcessInfo.processInfo.arguments.contains("--reset-test-session") {
                try? vault.clear()
                try? FileManager.default.removeItem(at: directory)
            }
            let api = DemoChatAPI(scenario: scenario)
            let model = ChatModel(api: api, vault: vault, drafts: FileDraftStorage(directory: directory),
                                  archive: ChatArchive(directory: directory.appendingPathComponent("Archive")))
            model.setNetworkPath(!ProcessInfo.processInfo.arguments.contains("--offline-demo"))
            _model = State(initialValue: model)
            demo = DemoControls(addMessage: { channel, user in await api.addMessage(channel: channel, excluding: user) })
            return
        }
        #endif
        demo = nil
        _model = State(initialValue: ChatModel(api: HTTPChatAPI(), vault: KeychainSessionVault(),
                                              drafts: FileDraftStorage(directory: support),
                                              archive: ChatArchive(directory: support.appendingPathComponent("Archive"))))
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                LoginView(model: model)
                    .opacity(model.session == nil ? 1 : 0)
                    .allowsHitTesting(model.session == nil)
                    .accessibilityHidden(model.session != nil)
                if model.session != nil { ChatRootView(model: model) }
            }
            .tint(.indigo)
            .environment(\.demoMode, demo != nil)
            .environment(\.demoControls, demo)
            .task { await monitorNetwork() }
            .onChange(of: model.session?.username, initial: true) { _, _ in
                deliverRoute()
                revision += 1
            }
            .onReceive(notifications.$route) { route in
                guard route != nil else { return }
                Task { @MainActor in deliverRoute() }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                model.setActive(phase == .active)
                revision += 1
            }
            .onChange(of: model.hasNetworkPath) { _, _ in revision += 1 }
            .onAppear {
                model.notify = notifications.show
                model.clearAlerts = notifications.clear
            }
            .task(id: revision) {
                guard scenePhase == .active, model.session != nil else { return }
                while !Task.isCancelled {
                    await model.sync()
                    do { try await Task.sleep(for: .seconds(30)) } catch { break }
                }
            }
        }
    }

    private func deliverRoute() {
        guard let route = notifications.route else { return }
        model.pendingAlert = route
        model.openPendingAlert()
        if model.pendingAlert == nil { notifications.route = nil }
    }

    private func monitorNetwork() async {
        guard demo == nil else { return }
        let monitor = NWPathMonitor()
        let paths = AsyncStream<Bool> { continuation in
            monitor.pathUpdateHandler = { path in continuation.yield(path.status == .satisfied) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "Chat.NetworkMonitor"))
        }
        for await available in paths { model.setNetworkPath(available) }
    }
}

struct DemoControls: Sendable {
    let addMessage: @Sendable (String, String) async -> Void
}

private struct DemoModeKey: EnvironmentKey { static let defaultValue = false }
private struct DemoControlsKey: EnvironmentKey { static let defaultValue: DemoControls? = nil }

extension EnvironmentValues {
    var demoMode: Bool {
        get { self[DemoModeKey.self] }
        set { self[DemoModeKey.self] = newValue }
    }

    var demoControls: DemoControls? {
        get { self[DemoControlsKey.self] }
        set { self[DemoControlsKey.self] = newValue }
    }
}
