import SwiftUI

/// A provider belongs to one mailbox. Connecting makes the provider selectable.
/// Only the choice in the picker enables a cloud drafting request.
@MainActor
struct ProviderSettings: View {
    let session: Session
    let account: MailAccount

    @Environment(\.openURL) private var openURL
    @State private var chatLabel: String?
    @State private var hasClaude = false
    @State private var secret = ""
    @State private var editingKey = false
    @State private var problem: String?
    @State private var welcome = false
    @State private var pendingRemoval: CloudProvider?
    @State private var operation: Task<Void, Never>?
    @AppStorage("senvo.chatgpt.plan.welcome.v1") private var welcomeShown = false

    private let usageURL = URL(string: "https://chatgpt.com/settings/usage")!
    private let localName = "On device"

    private var busy: Bool {
        operation != nil || session.connecting || session.desk.accountWork.contains(account.id)
    }

    private var selection: Binding<String> {
        Binding(
            get: { session.desk.state.account(account.id)?.provider ?? localName },
            set: { name in
                session.desk.updateAccount(account.id) { $0.provider = name }
                problem = nil
            }
        )
    }

    private func refresh() {
        chatLabel = session.hub.chatGPTLabel(account: account.id)
        hasClaude = session.hub.isConnected(.claude, account: account.id)
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        let id = account.id
        session.desk.accountWork.insert(id)
        problem = nil
        operation = Task { @MainActor in
            defer {
                session.desk.accountWork.remove(id)
                operation = nil
                refresh()
            }
            do {
                try Task.checkCancellation()
                try await action()
            } catch is CancellationError {
                return
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func saveKey() {
        do {
            try session.hub.setClaudeKey(secret, account: account.id)
            secret = ""
            editingKey = false
            problem = nil
            refresh()
        } catch {
            secret = ""
            problem = error.localizedDescription
        }
    }

    private func disconnect(_ provider: CloudProvider, forget: Bool) {
        perform {
            // Fail closed if the remote revocation cannot be confirmed.
            if selection.wrappedValue == provider.rawValue {
                selection.wrappedValue = localName
            }
            try await session.hub.disconnect(provider, account: account.id, forgetRegistration: forget)
        }
    }

    var body: some View {
        Section {
            Picker("Draft with", selection: selection) {
                Text(localName).tag(localName)
                if ProviderHub.canConnectChatGPT {
                    Text("ChatGPT").tag(CloudProvider.chatGPT.rawValue)
                        .disabled(chatLabel == nil)
                }
                Text("Claude API").tag(CloudProvider.claude.rawValue)
                    .disabled(!hasClaude)
            }
            .disabled(busy)
            if ProviderHub.canConnectChatGPT {
                chatGPTControls
            }
            claudeControls
            if operation != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Updating connection…")
                    Spacer()
                    Button("Cancel") { operation?.cancel() }
                }
            }
            if let problem {
                Text(problem).foregroundStyle(.red).font(.callout)
            }
        } header: {
            Text("AI for \(account.name)")
        } footer: {
            Text("On-device drafting is the default. Connect a service and select it above for new drafts. Senvo asks before sending your instruction each time. Revisions, audio, mailbox content and your writing profile stay local. Your instruction may contain sensitive details.")
        }
        .onAppear { refresh() }
        .onDisappear {
            operation?.cancel()
            secret = ""
        }
        .alert("Your ChatGPT plan is available", isPresented: $welcome) {
            Button("Manage usage") { openURL(usageURL) }
            Button("Continue", role: .cancel) {}
        } message: {
            Text("Choose ChatGPT above to use your plan or credits for eligible requests. Review limits in ChatGPT settings.")
        }
        .confirmationDialog(
            "Disconnect \(pendingRemoval?.rawValue ?? "provider") from \(account.id)?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            presenting: pendingRemoval
        ) { provider in
            Button("Disconnect", role: .destructive) { disconnect(provider, forget: false) }
            if provider == .chatGPT {
                Button("Disconnect and forget account", role: .destructive) {
                    disconnect(provider, forget: true)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { provider in
            if provider == .chatGPT {
                Text("Disconnect signs out. Forget the registration too if you want to link a different ChatGPT account.")
            } else {
                Text("This removes the key from this device. To revoke it everywhere, use Anthropic Console.")
            }
        }
    }

    @ViewBuilder
    private var chatGPTControls: some View {
        if let chatLabel {
            VStack(alignment: .leading, spacing: 6) {
                Text(chatLabel).textSelection(.enabled)
                Text(selection.wrappedValue == CloudProvider.chatGPT.rawValue
                     ? "Using ChatGPT plan" : "ChatGPT plan connected")
                    .foregroundStyle(.secondary).font(.callout)
                Link("Manage usage", destination: usageURL)
            }
            HStack {
                Button("Reconnect") { signIn() }
                Spacer()
                Button("Disconnect ChatGPT", role: .destructive) { pendingRemoval = .chatGPT }
            }.disabled(busy)
        } else {
            Button("Continue with ChatGPT") { signIn() }
                .disabled(busy)
            Text("Available to eligible ChatGPT users. Sign in through your browser and allow plan usage. Requests may use credits.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func signIn() {
        perform {
            try await session.hub.connectChatGPT(account: account.id)
            if !welcomeShown {
                welcomeShown = true
                welcome = true
            }
        }
    }

    @ViewBuilder
    private var claudeControls: some View {
        if editingKey {
            SecureField("Anthropic API key", text: $secret)
                .autocorrectionDisabled()
                .disabled(busy)
            Text("Anthropic bills this API key separately. Senvo stores it in Keychain on this device. The first approved request tests the key.")
                .foregroundStyle(.secondary).font(.callout)
            HStack {
                Button("Save key") { saveKey() }
                    .disabled(secret.isEmpty || busy)
                Spacer()
                Button("Cancel") { secret = ""; editingKey = false }
            }
        } else {
            HStack {
                Button(hasClaude ? "Replace API key" : "Connect Claude API") { editingKey = true }
                if hasClaude {
                    Spacer()
                    Button("Remove key", role: .destructive) { pendingRemoval = .claude }
                }
            }.disabled(busy)
        }
    }
}
