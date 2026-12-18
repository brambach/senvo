import SwiftUI

struct SendReview: View {
    let s: Session
    var body: some View {
        if let draft = s.review {
            let practice = s.desk.state.account(draft.account)?.demo == true
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(practice ? "Practice message" : "Ready to send?", systemImage: "paperplane")
                            .font(.title2.bold())
                        if practice { Text("This stays in the sample mailbox.").foregroundStyle(.secondary) }
                        Group {
                            Text("From  " + draft.from)
                            Text("To  " + draft.to.joined(separator: ", "))
                            if !draft.cc.isEmpty { Text("Cc  " + draft.cc.joined(separator: ", ")) }
                            Text(draft.subject.isEmpty ? "(No subject)" : draft.subject).bold()
                        }.textSelection(.enabled)
                        Divider()
                        Text(verbatim: draft.body).textSelection(.enabled)
                        ForEach(draft.attachments) { file in
                            Label(file.filename, systemImage: "paperclip")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .safeAreaInset(edge: .bottom) {
                    HStack {
                        Button("Edit") { s.panel = nil }.keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("review.edit")
                        Spacer()
                        Button(practice ? "Send in demo" : "Send email") {
                            guard s.panel == .send, !s.desk.sending else { return }
                            s.panel = nil
                            s.review = nil
                            Task {
                                await s.desk.sendReviewed(draft)
                                if !practice && s.desk.draft == nil { await s.desk.sync() }
                            }
                        }.buttonStyle(.glassProminent).accessibilityIdentifier("review.confirm")
                    }.padding()
                }
            }
            #if os(macOS)
            .frame(width: 525, height: 460)
            #endif
        }
    }
}

struct DiscardReview: View {
    let s: Session
    var body: some View {
        VStack(spacing: 20) {
            Text("Discard this local draft?").font(.headline)
            HStack {
                Button("Keep editing") { s.panel = nil }.keyboardShortcut(.cancelAction)
                Button("Discard", role: .destructive) { s.desk.discard(); s.panel = nil }
            }
        }.padding(28)
        #if os(iOS)
        .presentationDetents([.height(200)])
        #endif
    }
}

struct ShortcutList: View {
    @Environment(\.dismiss) var dismiss
    private let lines = [
        ("Search and commands", "⌘ K"), ("Next / previous", "J  K"),
        ("Open thread", "Return"), ("Compose", "C"), ("Reply", "R"),
        ("Speak or revise", "Hold V"), ("Review before sending", "⌘ Return"),
        ("All accounts", "1"), ("Choose account", "2–9"), ("Archive / Inbox", "E"),
        ("Star", "S"), ("Read / unread", "U"), ("Settings", "⌘ ,"),
        ("Cancel or back", "Esc")
    ]
    var body: some View {
        VStack(spacing: 15) {
            HStack {
                Text("Shortcuts").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(lines.indices, id: \.self) { i in
                        HStack { Text(lines[i].0); Spacer(); KeyCap(lines[i].1) }
                    }
                }
            }
            Text("While typing, press Escape to leave the editor before using single-letter shortcuts.")
                .font(.callout).foregroundStyle(.secondary)
        }.padding(24)
        #if os(macOS)
        .frame(width: 410, height: 535)
        #endif
    }
}

struct CommandPalette: View {
    let s: Session
    let d: Desk
    @State private var text = ""
    @FocusState private var focus: Bool
    @State private var highlighted: String?

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let icon: String
        let run: () -> Void
        init(_ id: String, _ title: String, _ icon: String, _ run: @escaping () -> Void) {
            self.id = id; self.title = title; self.icon = icon; self.run = run
        }
    }
    private var commands: [Entry] {
        var items = [Entry("new", "Compose", "square.and.pencil") { s.run("c") }]
        if d.thread != nil {
            items += [
                Entry("reply", "Reply", "arrowshape.turn.up.left") { s.run("r") },
                Entry("voice", "Voice reply", "waveform") { s.begin(voice: true) },
                Entry("type", "Type an instruction", "text.cursor") { s.begin(voice: false) },
                Entry("star", "Toggle star", "star") { s.run("s") },
                Entry("archive", "Toggle archive", "archivebox") { s.run("e") }
            ]
            if d.thread?.gmailID == "demo-0" && d.owner?.demo == true {
                items.append(Entry("sample", "Try sample instruction", "play.circle") { s.playSample() })
            }
        }
        items.append(Entry("all", "All accounts", "tray.full") { s.run("1") })
        for account in d.state.accounts {
            items.append(Entry("account-" + account.id, account.name, account.symbol) {
                d.openFolder(.inbox, account: account.id)
            })
        }
        for f in Folder.allCases {
            items.append(Entry("folder-" + f.rawValue, f.rawValue, f.icon) { d.openFolder(f, account: d.scope) })
        }
        items.append(Entry("settings", "Accounts, AI and writing style", "gearshape") { s.settings() })
        #if os(macOS)
        items.append(Entry("keys", "Keyboard shortcuts", "keyboard") { s.panel = .help })
        #endif
        return text.isEmpty ? items : items.filter { $0.title.localizedCaseInsensitiveContains(text) }
    }
    private func invoke(_ item: Entry) {
        let anchor = d.selected
        let identity = d.owner?.id
        let draftID = d.editingID
        s.afterPalette = { [weak s, weak d] in
            guard let s, let d, s.panel == nil, !d.sending, s.phase == .idle else { return }
            guard d.selected == anchor, d.owner?.id == identity, d.editingID == draftID else {
                d.report(MailIssue.changed)
                return
            }
            item.run()
        }
        s.panel = nil
    }
    private func move(_ offset: Int) {
        let items = commands
        let index = items.firstIndex { $0.id == highlighted } ?? -1
        let next = index + offset
        if next < 0 { highlighted = nil }
        else if items.indices.contains(next) { highlighted = items[next].id }
    }
    private func search() {
        if let highlighted, let item = commands.first(where: { $0.id == highlighted }) {
            invoke(item)
            return
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        s.panel = nil
        d.search(text)
    }
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Search mail or run a command", text: $text)
                    .textFieldStyle(.plain).font(.title3).focused($focus).onSubmit { search() }
                    .onChange(of: text) { _, _ in highlighted = nil }
                    #if os(macOS)
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    #endif
                Button("Cancel") { s.panel = nil }.keyboardShortcut(.cancelAction)
            }.padding(14)
            Divider()
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if !text.isEmpty {
                        Button { search() } label: {
                            Label("Search mail for “\(text)”", systemImage: "magnifyingglass")
                                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(11)
                                .background(.thinMaterial, in: .rect(cornerRadius: 10))
                        }
                    }
                    ForEach(commands) { item in
                        Button {
                            invoke(item)
                        } label: {
                            Label(item.title, systemImage: item.icon)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(11).contentShape(Rectangle())
                        }
                        .background(highlighted == item.id ? Color.accentColor.opacity(0.17) : .clear, in: .rect(cornerRadius: 10))
                        .id(item.id)
                    }
                }.buttonStyle(.plain)
            }.onChange(of: highlighted) { _, key in
                if let key { proxy.scrollTo(key) }
            }
            }
        }.padding(14).onAppear { focus = true }
        #if os(macOS)
        .frame(width: 490, height: 440)
        #endif
    }
}
