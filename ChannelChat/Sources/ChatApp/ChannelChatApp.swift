import SwiftUI

@main
struct ChannelChatApp: App {
    @State private var model: ChatModel
    @State private var demoMode = false

    init() {
        let support = URL.applicationSupportDirectory.appendingPathComponent("ChatDrafts", isDirectory: true)
        #if DEBUG
        if let scenario = DemoChatAPI.scenario {
            _demoMode = State(initialValue: true)
            let vault = KeychainSessionVault(service: "ru.deraxus.mobilelabs.channelchat.tests." + scenario)
            if ProcessInfo.processInfo.arguments.contains("--reset-test-session") {
                try? vault.clear()
                try? FileManager.default.removeItem(at: support.appendingPathComponent("Tests-" + scenario))
            }
            let storage = FileDraftStorage(directory: support.appendingPathComponent("Tests-" + scenario))
            _model = State(initialValue: ChatModel(api: DemoChatAPI(scenario: scenario), vault: vault, drafts: storage))
            return
        }
        #endif
        _model = State(initialValue: ChatModel(api: HTTPChatAPI(), vault: KeychainSessionVault(),
                                              drafts: FileDraftStorage(directory: support)))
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
            .environment(\.demoMode, demoMode)
        }
    }
}

private struct DemoModeKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var demoMode: Bool {
        get { self[DemoModeKey.self] }
        set { self[DemoModeKey.self] = newValue }
    }
}
