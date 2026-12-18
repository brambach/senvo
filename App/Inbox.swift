import SwiftUI

extension MailAccount {
    var symbol: String {
        if demo { return id == SampleMail.work ? "briefcase" : "house" }
        return "person.crop.circle"
    }
    var tint: Color { id == SampleMail.personal ? .orange : .accentColor }
}

struct DesktopBar: View {
    let s: Session
    var body: some View {
        HStack {
            Color.clear.frame(width: 74, height: 1)
            Spacer()
            Button { s.panel = .commands } label: {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass")
                    Text("Search or run a command")
                    Spacer()
                    KeyCap("⌘ K")
                }.padding(.horizontal, 14).frame(width: 297, height: 35)
            }
            .glassEffect(.regular.interactive())
            Spacer()
            Button { s.settings() } label: {
                Label(s.desk.owner?.provider ?? "On device", systemImage: (s.desk.owner?.provider ?? "On device") == "On device" ? "lock" : "cloud")
                    .font(.callout).lineLimit(1).padding(.horizontal, 12).frame(height: 32)
            }.glassEffect(.regular.interactive()).disabled(s.phase != .idle)
            Button { s.panel = .help } label: { Image(systemName: "keyboard") }.help("Keyboard shortcuts")
            Button { s.settings() } label: { Image(systemName: "gearshape") }.help("Accounts and settings")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20).frame(height: 57)
        .disabled(s.phase != .idle)
    }
}

struct KeyCap: View {
    var key: String
    init(_ key: String) { self.key = key }
    var body: some View {
        Text(key).font(.system(size: 11, weight: .medium, design: .rounded))
            .padding(.horizontal, 4).frame(minWidth: 18, minHeight: 18)
            .background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.primary.opacity(0.11)))
    }
}

struct Inbox: View {
    let s: Session
    let d: Desk
    @Environment(\.accessibilityReduceMotion) private var reduce
    var title: String {
        if d.searchResults != nil { return "Gmail search" }
        return d.query.isEmpty ? d.folder.rawValue : "Search"
    }
    var body: some View {
        let items = d.visible
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Menu {
                    ForEach(Folder.allCases, id: \.self) { f in
                        Button { d.openFolder(f, account: d.scope) } label: { Label(f.rawValue, systemImage: f.icon) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(title).font(.title.bold()).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                    }
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .menuIndicator(.hidden).fixedSize()
                #if os(macOS)
                Text("\(items.filter { $0.isUnread }.count) unread").font(.callout).foregroundStyle(.secondary)
                Spacer()
                accountSwitch.frame(maxWidth: 395)
                Divider().frame(height: 20)
                #else
                Spacer()
                Button { s.panel = .commands } label: { Image(systemName: "magnifyingglass") }
                Button { s.settings() } label: { Image(systemName: "gearshape") }
                #endif
                if d.folder != .drafts {
                    Button {
                        d.unreadOnly.toggle()
                        d.selected = d.visible.first?.id
                    } label: {
                        Image(systemName: d.unreadOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }.help("Unread only").disabled(d.searchResults != nil).accessibilityLabel("Unread only")
                }
                Button { Task { await d.sync() } } label: {
                    if !d.accountWork.isEmpty { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                }.disabled(!d.accountWork.isEmpty).help("Refresh").accessibilityLabel("Refresh")
            }
            .buttonStyle(.plain).font(.title3)
            .padding(.horizontal, 21).padding(.top, 10)
            #if os(iOS)
            accountSwitch.padding(.horizontal, 16)
            #endif
            if !d.query.isEmpty {
                HStack {
                    Text(d.query).fontWeight(.medium).lineLimit(1)
                    Spacer()
                    if d.state.accounts.contains(where: { !$0.demo && (d.scope == nil || d.scope == $0.id) }) {
                        Button("Search Gmail") { Task { await d.searchGmail() } }.disabled(!d.accountWork.isEmpty)
                    }
                    Button("Clear") { d.openFolder(.inbox, account: d.scope) }
                }.padding(.horizontal, 22)
            }
            if d.query.isEmpty, d.folder != .drafts, d.folder != .inbox,
               d.state.accounts.contains(where: { !$0.demo && (d.scope == nil || $0.id == d.scope) }) {
                HStack {
                    Text("Cached mail").foregroundStyle(.secondary)
                    Spacer()
                    Button("Find recent mail in Gmail") { Task { await d.fetchFolder() } }
                        .disabled(!d.accountWork.isEmpty)
                }.font(.callout).padding(.horizontal, 22)
            }
            if d.folder == .drafts {
                drafts
            } else if items.isEmpty {
                ContentUnavailableView {
                    Label(d.state.accounts.isEmpty ? "Welcome to Senvo" : "No matching conversations", systemImage: "tray")
                } description: {
                    Text("Search older mail or change the account filter.")
                } actions: {
                    Button("Accounts") { s.settings() }
                    Button("Search") { s.panel = .commands }
                }
            } else {
                rows(items)
            }
            bottom
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder var accountSwitch: some View {
        if d.state.accounts.count <= 2 && d.state.accounts.allSatisfy({ $0.name.count <= 12 }) {
            Picker("Account", selection: Binding<String>(get: { d.scope ?? "" }, set: { id in
                d.openFolder(d.folder, account: id.isEmpty ? nil : id)
            })) {
                Text("All accounts").tag("")
                ForEach(d.state.accounts) { a in Text(a.name).tag(a.id) }
            }.labelsHidden().pickerStyle(.segmented)
        } else {
            Menu {
                Button("All accounts") { d.openFolder(d.folder, account: nil) }
                ForEach(d.state.accounts) { a in
                    Button(a.name == a.id ? a.id : a.name + " · " + a.id) { d.openFolder(d.folder, account: a.id) }
                }
            } label: {
                Label(d.scope.flatMap { d.state.account($0)?.name } ?? "All accounts", systemImage: "person.2")
                    .lineLimit(1)
            }
        }
    }

    var drafts: some View {
        List(d.activeDrafts) { draft in
            Button {
                d.resume(draft)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(draft.subject.isEmpty ? "Untitled draft" : draft.subject).fontWeight(.semibold)
                    Text(draft.from + " → " + draft.to.joined(separator: ", ")).font(.caption)
                    Text(draft.deliveryPending ? "Check delivery before continuing" : draft.body)
                        .lineLimit(1).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).listRowBackground(Color.clear)
        }.scrollContentBackground(.hidden)
        .overlay { if d.activeDrafts.isEmpty { ContentUnavailableView("No local drafts", systemImage: "doc") } }
    }
    func rows(_ items: [MailThread]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, t in
                        let today = Calendar.current.isDateInToday(t.modified)
                        if index == 0 || (Calendar.current.isDateInToday(items[index-1].modified) && !today) {
                            Text(today ? "Today" : "Earlier")
                                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                .textCase(.uppercase).tracking(1.25)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 16)
                                .padding(.top, 15).padding(.bottom, 8)
                        }
                        MailRow(s: s, t: t, account: d.state.account(t.account), selected: t.id == d.selected,
                                draft: d.state.drafts.contains { $0.key == t.id })
                            .id(t.id)
                    }
                }.padding(.horizontal, 10)
            }
            .refreshable { await d.sync() }
            .onChange(of: d.selected, initial: true) { _, key in
                if let key { withAnimation(reduce ? nil : .easeOut(duration: 0.12)) { proxy.scrollTo(key) } }
            }
        }
    }

    @ViewBuilder var compose: some View {
        Menu {
            ForEach(d.state.accounts) { a in
                Button(a.id) { d.compose(a) }
            }
        } label: { Image(systemName: "square.and.pencil").font(.title3).padding(9) }
        .menuIndicator(.hidden).accessibilityLabel("Compose from account")
        .disabled(d.state.accounts.isEmpty)
    }

    var bottom: some View {
        HStack(spacing: 8) {
            #if os(macOS)
            HStack {
                KeyCap("J")
                KeyCap("K")
                Text("Navigate").font(.caption)
            }.foregroundStyle(.secondary)
            #endif
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                #if os(macOS)
                barButton("Open", "envelope", "↵") { s.run("return") }
                barButton("Archive", "archivebox", "E") { s.run("e") }
                barButton("Reply", "arrowshape.turn.up.left", "R") { s.run("r") }
                #endif
                Button { s.begin(voice: true) } label: {
                    HStack {
                        Image(systemName: "waveform")
                        Text("Voice reply").fontWeight(.medium)
                        #if os(macOS)
                        KeyCap("V")
                        #endif
                    }
                    .padding(.horizontal, 14).frame(height: 37)
                    .foregroundStyle(Color(red: 0.08, green: 0.18, blue: 0.17))
                    .background(Color(red: 0.86, green: 0.98, blue: 0.93), in: Capsule())
                }
            }.disabled(d.thread == nil || d.folder == .drafts)
            .font(.callout).buttonStyle(.plain)
            .padding(6).foregroundStyle(.white).background(Color(red: 0.10, green: 0.16, blue: 0.17).opacity(0.94), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.32))).shadow(color: .black.opacity(0.19), radius: 11, y: 5)
            Spacer(minLength: 0)
            if SenvoApp.isolatedTest {
                Text("Test mailbox").font(.caption).accessibilityIdentifier("demo.uitest")
            } else if d.owner?.demo == true {
                Text("Demo").font(.caption).foregroundStyle(.secondary)
            }
            compose
        }.padding(.horizontal, 17).padding(.bottom, 14).padding(.top, 5)
    }
    func barButton(_ title: String, _ symbol: String, _ key: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack { Image(systemName: symbol); Text(title); KeyCap(key) }
                .padding(.horizontal, 10).frame(height: 37).contentShape(Capsule())
        }
    }
}

struct MailRow: View {
    let s: Session
    let t: MailThread
    let account: MailAccount?
    let selected: Bool
    let draft: Bool
    var who: String {
        guard let m = t.latest else { return "Unknown" }
        if m.isSent == true { return "You" }
        return m.name.isEmpty ? m.sender : m.name
    }

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(t.isUnread ? Color.accentColor : .clear).frame(width: 7, height: 7)
            #if os(macOS)
            Button { s.requestAction(.star, thread: t) } label: {
                Image(systemName: t.starred ? "star.fill" : "star")
                    .foregroundStyle(t.starred ? Color.orange : Color.secondary.opacity(0.56))
            }.buttonStyle(.plain).accessibilityLabel(t.starred ? "Unstar" : "Star")
            #endif
            Button { s.desk.select(t.id) } label: {
                #if os(macOS)
                HStack(spacing: 15) {
                    Text(who).frame(width: 149, alignment: .leading)
                    HStack(spacing: 8) {
                        if draft { Text("Draft").foregroundStyle(Color.accentColor).font(.callout) }
                        Text(t.subject.isEmpty ? "(No subject)" : t.subject).layoutPriority(1)
                        if t.latest?.attachments.isEmpty == false || t.gmailID == "demo-0" { Image(systemName: "paperclip") }
                        Text("— " + excerpt).foregroundStyle(.secondary).fontWeight(.regular)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    badge.frame(width: 100, alignment: .leading)
                    timestamp.frame(width: 70, alignment: .trailing)
                }
                .font(.system(size: 14)).fontWeight(t.isUnread || selected ? .semibold : .regular)
                .lineLimit(1).frame(minHeight: 51).contentShape(Rectangle())
                #else
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(who).fontWeight(t.isUnread ? .bold : .medium)
                        Spacer()
                        if t.starred { Image(systemName: "star.fill").foregroundStyle(.orange) }
                        timestamp
                    }
                    HStack {
                        if draft { Text("Draft").foregroundStyle(Color.accentColor) }
                        Text(t.subject.isEmpty ? "(No subject)" : t.subject).font(.subheadline).fontWeight(.medium)
                        Spacer()
                        badge
                    }
                    Text(excerpt).font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading).lineLimit(1).padding(.vertical, 12).contentShape(Rectangle())
                #endif
            }.buttonStyle(.plain)
            .accessibilityIdentifier(account?.demo == true && t.gmailID == "demo-0" ? "demo.sarah" : "inbox.thread")
        }
        .padding(.horizontal, 13)
        .background {
            if selected { RoundedRectangle(cornerRadius: 14).fill(.thinMaterial)
                .glassEffect(.regular, in: .rect(cornerRadius: 14)) }
        }
        .overlay(alignment: .bottom) { if !selected { Divider().opacity(0.6).padding(.horizontal, 12) } }
        .contextMenu {
            Button(t.starred ? "Remove star" : "Star") { s.requestAction(.star, thread: t) }
            Button(t.isUnread ? "Mark read" : "Mark unread") { s.requestAction(.read, thread: t) }
            Button(t.labels.contains("INBOX") ? "Archive" : "Move to Inbox") { s.requestAction(.archive, thread: t) }
            Button(t.labels.contains("TRASH") ? "Restore" : "Move to Trash", role: .destructive) { s.requestAction(.trash, thread: t) }
        }
    }
    var excerpt: String { String((t.latest?.body ?? "").prefix(125)).replacingOccurrences(of: "\n", with: " ") }
    var badge: some View {
        HStack(spacing: 5) {
            Image(systemName: account?.symbol ?? "person").foregroundStyle(account?.tint ?? .accentColor)
            Text(account?.name ?? t.account).lineLimit(1)
        }.font(.caption).foregroundStyle(.secondary).fontWeight(.regular)
    }
    var timestamp: some View {
        Text(Calendar.current.isDateInToday(t.modified)
             ? t.modified.formatted(date: .omitted, time: .shortened)
             : t.modified.formatted(.dateTime.month(.abbreviated).day()))
            .font(.caption).monospacedDigit().foregroundStyle(.secondary).fontWeight(.regular)
    }
}
