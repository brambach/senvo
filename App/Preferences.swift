import SwiftUI

@MainActor
struct Preferences: View {
    let session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var styleTarget: MailAccount?
    @State private var removal: MailAccount?
    @State private var failure: String?
    @State private var saving = false

    private var desk: Desk { session.desk }
    private var account: MailAccount? {
        session.settingsID.flatMap { desk.state.account($0) } ?? desk.state.accounts.first
    }

    private var occupied: Bool { session.connecting || desk.sending || saving }
    private func busy(_ id: String) -> Bool { occupied || desk.accountWork.contains(id) }
    private var selection: Binding<String> {
        Binding(get: { account?.id ?? "" }, set: { id in
            guard !occupied, desk.state.account(id) != nil else { return }
            session.settingsID = id
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                if let issue = desk.diskProblem {
                    Section {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Button("Retry save") { save() }
                            .disabled(occupied)
                    }
                }
                if let account {
                    mailbox(account)
                    writing(account)
                    ProviderSettings(session: session, account: account)
                        .id(account.id)
                        .disabled(occupied)
                    removalSection(account)
                }
                connections
                samples
            }
            .formStyle(.grouped)
            .navigationTitle("Senvo settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(session.connecting || saving)
                }
            }
        }
        .interactiveDismissDisabled(session.connecting || saving)
        .onAppear { session.settingsID = account?.id }
        .sheet(item: $styleTarget) { target in
            StyleEditor(style: styleBinding(target), samples: sentSamples(target), account: target.id)
                .disabled(busy(target.id))
        }
        .alert("Account settings", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
        #if os(macOS)
        .frame(minWidth: 490, idealWidth: 550, minHeight: 490, idealHeight: 660)
        #endif
    }

    private func mailbox(_ target: MailAccount) -> some View {
        Section {
            Picker("Mailbox", selection: selection) {
                ForEach(desk.state.accounts) { option in
                    Text(option.name == option.id ? option.id : "\(option.name) · \(option.id)")
                        .tag(option.id)
                }
            }
            .pickerStyle(.menu)
            .disabled(busy(target.id))
            LocalName(name: target.name) { name in
                guard !busy(target.id) else { return }
                desk.updateAccount(target.id) { $0.name = name }
            }
            .id(target.id)
            .disabled(busy(target.id))
            LabeledContent(target.demo ? "Sample address" : "Gmail address") {
                Text(target.id).textSelection(.enabled)
            }
            if !target.demo {
                ForEach(Array(target.identities.dropFirst()), id: \.self) { alias in
                    LabeledContent("Verified alias") {
                        Text(alias).textSelection(.enabled)
                    }
                }
            }
        } header: {
            Text("Account")
        } footer: {
            if target.demo {
                Text("Sample mail stays in Senvo. Sending a practice reply only updates the sample mailbox.")
            } else {
                Text("The mailbox name is local. Gmail controls verified sending addresses.")
            }
        }
    }

    private func writing(_ target: MailAccount) -> some View {
        Section {
            Button {
                guard !busy(target.id) else { return }
                styleTarget = target
            } label: {
                HStack {
                    Label("Writing style", systemImage: "waveform")
                    Spacer()
                    Text(target.style.tone.rawValue).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(busy(target.id))
        } header: {
            Text("Personalization")
        } footer: {
            Text("Choose a tone or learn from your own replies on this device. Each account has its own profile.")
        }
    }

    // Bind by the immutable address from the presented sheet. The selected
    // mailbox or its array position can change while a save is in flight.
    private func styleBinding(_ target: MailAccount) -> Binding<WritingStyle> {
        Binding(get: { desk.state.account(target.id)?.style ?? target.style }, set: { value in
            guard !busy(target.id), desk.state.account(target.id) != nil else { return }
            desk.updateAccount(target.id) { $0.style = value }
        })
    }

    private func sentSamples(_ target: MailAccount) -> [String] {
        let senders = Set(target.identities.map { $0.lowercased() })
        return desk.state.threads
            .filter { $0.account == target.id && $0.labels.isDisjoint(with: ["TRASH", "SPAM"]) }
            .flatMap(\.messages)
            .filter { $0.isSent == true && senders.contains($0.sender.lowercased()) }
            .sorted { $0.date > $1.date }
            .prefix(100)
            .map(\.body)
    }

    private func removalSection(_ target: MailAccount) -> some View {
        Section {
            Button(target.demo ? "Remove sample account" : "Disconnect and remove account", role: .destructive) {
                removal = target
            }
            .disabled(busy(target.id))
            .confirmationDialog("Remove this account?", isPresented: Binding(
                get: { removal != nil }, set: { if !$0 { removal = nil } }
            ), titleVisibility: .visible, presenting: removal) { pending in
                Button("Remove from this device", role: .destructive) {
                    Task {
                        guard !busy(pending.id), let current = desk.state.account(pending.id) else { return }
                        do { try await session.remove(current) }
                        catch { failure = error.localizedDescription }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { pending in
                Text(removalNotice(pending))
            }
            if !target.demo, let url = URL(string: "https://myaccount.google.com/connections") {
                Link("Manage Google access", destination: url)
            }
        }
    }

    private func removalNotice(_ target: MailAccount) -> String {
        let local = desk.state.drafts.filter { $0.account == target.id }
        var message = "Senvo will delete cached mail, the writing profile and all local drafts for \(target.id), and disconnect AI providers for this mailbox."
        if !local.isEmpty { message += local.count == 1 ? " One draft will be lost." : " \(local.count) drafts will be lost." }
        if local.contains(where: { $0.deliveryPending }) {
            message += " A send is unconfirmed. Check Sent in Gmail before removing this account."
        }
        if !target.demo {
            message += " Messages in Gmail stay intact. You can revoke Google access separately."
        }
        return message
    }

    private var connections: some View {
        Section {
            if session.connecting {
                ProgressView("Updating accounts…")
            } else if session.auth.configured {
                Button {
                    Task {
                        guard !occupied, desk.accountWork.isEmpty else { return }
                        do { try await session.connect() }
                        catch GoogleAuthError.canceled { return }
                        catch { failure = error.localizedDescription }
                    }
                } label: {
                    Label("Add or reconnect Gmail", systemImage: "plus.circle")
                }
                .disabled(occupied || !desk.accountWork.isEmpty || desk.store == nil)
            } else {
                Label("Gmail setup required", systemImage: "wrench.and.screwdriver")
                Text("Set the Google client ID and URL scheme in Config/Local.xcconfig, then rebuild Senvo. See Docs/Google.md in the source folder.")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
        } header: {
            Text("Google connection")
        } footer: {
            if session.auth.configured {
                Text("Choose an existing account in Google to reconnect it. Senvo requests permission to read, organize and send your mail.")
            }
        }
    }

    @ViewBuilder
    private var samples: some View {
        let workMissing = desk.state.account(SampleMail.work) == nil
        let homeMissing = desk.state.account(SampleMail.personal) == nil
        if workMissing || homeMissing {
            Section {
                if workMissing {
                    Button("Restore Work samples") { restore(SampleMail.work) }
                }
                if homeMissing {
                    Button("Restore Personal samples") { restore(SampleMail.personal) }
                }
            } header: {
                Text("Practice mail")
            } footer: {
                Text("Restore an original fictional inbox. Existing mail and settings stay as they are.")
            }
            .disabled(occupied || !desk.accountWork.isEmpty)
        }
    }

    private func restore(_ id: String) {
        let seed = SampleMail.make()
        guard !occupied, desk.accountWork.isEmpty, desk.state.account(id) == nil,
              let sample = seed.account(id), sample.demo else { return }
        desk.state.accounts.append(sample)
        desk.state.threads.append(contentsOf: seed.threads.filter { $0.account == id })
        session.settingsID = id
        desk.openFolder(.inbox, account: id)
        save()
    }

    private func save() {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do { try await desk.saveNow() }
            catch { failure = error.localizedDescription }
        }
    }
}

private struct LocalName: View {
    let name: String
    let save: (String) -> Void
    @State private var proposed: String

    init(name: String, save: @escaping (String) -> Void) {
        self.name = name
        self.save = save
        _proposed = State(initialValue: name)
    }

    var body: some View {
        let clean = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = !clean.isEmpty && clean.count <= 64 && !clean.contains(where: { $0.isNewline })
        HStack {
            TextField("Mailbox name", text: $proposed)
                .onSubmit { if valid && clean != name { save(clean) } }
            if proposed != name {
                Button("Rename") {
                    proposed = clean
                    save(clean)
                }
                .disabled(!valid)
            }
        }
    }
}
