import SwiftUI

struct LoginView: View {
    @Bindable var model: ChatModel
    @State private var username = ""
    @State private var password = ""
    @Environment(\.demoMode) private var demoMode
    @FocusState private var field: LoginField?
    private enum LoginField { case username, password }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.system(size: 44)).foregroundStyle(.indigo).accessibilityHidden(true)
                        Text("login.title").font(.largeTitle.bold())
                        Text("login.subtitle").foregroundStyle(.secondary)
                        if demoMode { Text("demo.banner").font(.caption).foregroundStyle(.secondary) }
                    }
                    VStack(spacing: 16) {
                        TextField("login.username", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled().accessibilityIdentifier("username")
                            .focused($field, equals: .username)
                        Divider()
                        SecureField("login.password", text: $password)
                            .accessibilityIdentifier("password")
                            .focused($field, equals: .password)
                            .submitLabel(.go).onSubmit { submit() }
                    }
                    .padding(20).background(.background, in: RoundedRectangle(cornerRadius: 18))
                    if model.sessionExpired {
                        Label("error.expired", systemImage: "lock.circle").foregroundStyle(.orange)
                    }
                    if let error = model.loginError {
                        Label(LocalizedStringKey(error.localizationKey), systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red).accessibilityIdentifier("loginError")
                    }
                    if model.storageError && model.loginError != .storage { Text("error.storage").foregroundStyle(.red) }
                    Button { submit() } label: {
                        HStack {
                            Spacer()
                            if model.signingIn { ProgressView().tint(.white) }
                            Text(model.signingIn ? LocalizedStringKey("login.loading") : LocalizedStringKey("login.submit"))
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(model.signingIn || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                    .accessibilityIdentifier("login")
                    Link("login.register", destination: URL(string: "https://faerytea.name/adduser.html")!)
                        .font(.subheadline)
                    Text("login.registration.help").font(.caption).foregroundStyle(.secondary)
                }
                .padding(24).frame(maxWidth: 480).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor: .systemGroupedBackground))
        }
        .onChange(of: model.session?.username) { _, user in
            if user != nil { field = nil; password = "" }
        }
    }

    private func submit() {
        field = nil
        let name = username
        let secret = password
        Task { await model.login(username: name, password: secret) }
    }
}
