import Foundation
import Observation

/// The app owns all state transitions. Services return data, never executable UI actions.
@MainActor @Observable
final class Desk {
    var state: MailState
    var scope: String?
    var folder: Folder = .inbox
    var query = ""
    var unreadOnly = false
    var selected: String?
    var reading = false
    var editingID: String?
    var accountWork: Set<String> = []
    var message: String?
    var undo: Change?
    var sending = false
    var diskProblem: String?
    var syncStatus = ""
    var searchResults: [MailThread]?
    var proposal: [Action] = []
    var previousBody: String?
    var ticket: DraftTicket?
    var lastInstruction = ""
    var lastTranscript = ""
    var lastSync: Date?
    @ObservationIgnored let store: MailStore?
    @ObservationIgnored let client: (String) async throws -> GmailClient
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var tail: Task<Void, Error>?
    @ObservationIgnored var cancelCapture: (() -> Void)?

    init(state: MailState, store: MailStore? = nil,
         client: @escaping (String) async throws -> GmailClient = { _ in throw MailIssue.missing }) {
        self.state = state
        self.store = store
        self.client = client
        selected = visible.first?.id
    }

    var visible: [MailThread] {
        if let searchResults { return searchResults }
        return state.visible(account: scope, folder: folder, unread: unreadOnly, search: query)
    }
    var thread: MailThread? {
        guard let selected else { return nil }
        return state.thread(selected)
    }
    var draft: MailDraft? {
        guard let editingID else { return nil }
        return state.drafts.first { $0.id == editingID }
    }
    var owner: MailAccount? {
        let address = draft?.account ?? thread?.account ?? scope
        return address.flatMap { state.account($0) } ?? state.accounts.first
    }
    var activeDrafts: [MailDraft] { state.drafts.filter { scope == nil || scope == $0.account } }
    var locked: Bool { sending || draft?.deliveryPending == true }

    // Serialize transactions even if a background autosave and Send race.
    func saveNow() async throws {
        pendingSave?.cancel()
        pendingSave = nil
        guard let store else { return }
        let copy = state
        let previous = tail
        let work = Task.detached(priority: .utility) {
            _ = await previous?.result
            try store.save(copy)
        }
        tail = work
        do { try await work.value; diskProblem = nil }
        catch { diskProblem = "Local save failed. Keep Senvo open and retry."; throw error }
    }
    func saveSoon() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
            try? await self?.saveNow()
        }
    }
    func show(_ text: String, undo: Change? = nil) {
        self.message = text
        self.undo = undo
    }
    func report(_ error: Error) {
        guard !(error is CancellationError) else { return }
        show(error.localizedDescription)
    }

    func updateAccount(_ id: String, _ mutate: (inout MailAccount) -> Void) {
        guard let i = state.accounts.firstIndex(where: { $0.id == id }) else { return }
        mutate(&state.accounts[i])
        saveSoon()
    }
    func forget(_ id: String) {
        guard !sending, !accountWork.contains(id) else { return }
        cancelInput()
        state.removeAccount(id)
        openFolder(.inbox, account: nil)
        undo = nil
        saveSoon()
    }
    func openFolder(_ newFolder: Folder, account: String?) {
        guard !sending else { return }
        cancelInput()
        scope = account
        query = ""
        searchResults = nil
        unreadOnly = false
        folder = newFolder
        editingID = nil
        reading = false
        selected = visible.first?.id
    }
    func search(_ text: String) {
        guard !sending else { return }
        openFolder(.all, account: scope)
        query = text
        selected = visible.first?.id
    }
    func fetchFolder() async {
        guard !sending, !reading, accountWork.isEmpty, query.isEmpty, let request = folder.gmailQuery else { return }
        search(request)
        await searchGmail()
    }
    func searchGmail() async {
        let text = query, filter = scope
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        var results = [MailThread]()
        for account in state.accounts where !account.demo && (filter == nil || filter == account.id) {
            let id = account.id
            guard state.account(id)?.demo == false, !accountWork.contains(id) else { show("Syncing. Please try again shortly."); return }
            accountWork.insert(id)
            defer { accountWork.remove(id) }
            do {
                let hits = try await client(id).search(text)
                guard text == query, filter == scope, !reading else { return }
                try state.merge(account: id, incoming: hits, removed: [], cursor: nil, reset: false)
                // Search can return older messages outside the recent cache.
                for hit in hits where state.thread(hit.id) == nil { state.threads.append(hit) }
                results += hits
                saveSoon()
            } catch { report(error); return }
        }
        guard text == query, filter == scope, !reading else { return }
        searchResults = results.sorted { $0.modified > $1.modified }
        selected = searchResults?.first?.id
    }
    func step(_ offset: Int) {
        guard !sending else { return }
        let items = visible
        guard !items.isEmpty else { return }
        let n = (items.firstIndex { $0.id == selected } ?? 0) + offset
        select(items[min(max(n, 0), items.count - 1)].id, open: reading)
    }
    func select(_ key: String, open: Bool = true) {
        guard !sending, state.thread(key) != nil else { return }
        cancelInput()
        selected = key
        reading = open
        editingID = open ? state.drafts.first { $0.key == key }?.id : nil
    }
    func back() {
        guard !sending else { return }
        cancelInput()
        editingID = nil
        reading = false
        alignSelection()
        saveSoon()
    }
    private func alignSelection() {
        let items = visible
        if !items.contains(where: { $0.id == selected }) { selected = items.first?.id }
    }

    func start(_ mode: ReplyMode = .reply) {
        guard !sending, let t = thread, let account = state.account(t.account) else { return }
        cancelInput()
        if mode != .forward, let d = state.drafts.first(where: { $0.key == t.id }) {
            resume(d)
            if mode == .all { show("Resumed your existing draft. Check recipients before sending.") }
            return
        }
        do {
            let draft = try MailDraft.reply(t, account: account, mode: mode)
            state.drafts.insert(draft, at: 0)
            resume(draft)
            saveSoon()
        } catch { report(error) }
    }
    func compose(_ account: MailAccount) {
        guard !sending, state.account(account.id) != nil else { return }
        let d = MailDraft(account: account.id, from: account.id)
        state.drafts.insert(d, at: 0)
        resume(d)
        saveSoon()
    }
    func resume(_ draft: MailDraft) {
        guard !sending else { return }
        cancelInput()
        selected = draft.key
        reading = true
        editingID = draft.id
    }
    func edit(draftID: String? = nil, _ update: (inout MailDraft) -> Void) {
        // A disappearing text editor can commit a final change after an account switch.
        guard draftID == nil || draftID == editingID else { return }
        guard !locked, let index = state.drafts.firstIndex(where: { $0.id == editingID }) else { return }
        update(&state.drafts[index])
        saveSoon()
    }
    /// Manual recovery for a new message arriving while the user was writing.
    /// Only thread headers may change. Keep the exact recipients and reviewed From address.
    func updateParent(of original: MailDraft, to latest: MailMessage) {
        guard !locked, original == draft, let t = thread, original.key == t.id,
              t.latest == latest, t.account == original.account, latest.messageID != nil,
              !accountWork.contains(t.account), !original.deliveryPending else {
            report(MailIssue.changed)
            return
        }
        cancelInput()
        edit {
            $0.parentID = latest.id
            $0.inReplyTo = latest.messageID
            $0.references = latest.references + [latest.messageID].compactMap { $0 }
            $0.subject = t.subject
        }
        show("Reply updated. Your recipients stayed the same. Review them before sending.")
    }

    func detach(_ original: MailDraft) {
        guard !locked, original == draft, original.key != nil, !accountWork.contains(original.account) else { return }
        cancelInput()
        edit {
            $0.threadID = nil
            $0.parentID = nil
            $0.references = []
            $0.inReplyTo = nil
        }
        selected = nil
        show("Copied into a new message. Check the subject and recipients.")
    }

    func discard() {
        guard !locked else { return }
        cancelInput()
        state.drafts.removeAll { $0.id == editingID }
        editingID = nil
        if thread == nil || folder == .drafts { back() }
        saveSoon()
    }
    func cancelInput() {
        cancelCapture?()
        ticket = nil
        lastInstruction = ""
        lastTranscript = ""
        proposal = []
        previousBody = nil
    }
    func beginDrafting() throws -> DraftTicket {
        if draft == nil { start() }
        guard let draft, !locked, let account = state.account(draft.account),
              account.identities.contains(draft.from), !draft.needsIdentity else { throw MailIssue.identity }
        let request = DraftTicket(draft, in: state)
        guard request.matches(draft, in: state) else { throw MailIssue.changed }
        ticket = request
        return request
    }
    func accept(_ request: DraftTicket, instruction: String, body: String) throws {
        guard ticket == request, request.matches(draft, in: state), !sending else { throw MailIssue.changed }
        let result = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw MailIssue.invalid }
        previousBody = draft?.body
        lastInstruction = instruction
        ticket = nil
        edit { $0.body = result }
        if let thread { proposal = Action.proposals(instruction, thread: thread) }
    }
    func undoWriting() {
        guard let old = previousBody else { return }
        edit { $0.body = old }
        previousBody = nil
        proposal = []
    }
    func sync() async {
        let accounts = state.accounts.filter { !$0.demo }
        guard !accounts.isEmpty else { syncStatus = "Sample inbox · Stored on this device"; return }
        for id in accounts.map(\.id) {
            if Task.isCancelled { return }
            guard let a = state.account(id), !a.demo, !accountWork.contains(id) else { continue }
            accountWork.insert(id)
            defer { accountWork.remove(id) }
            do {
                let api = try await client(id)
                let addresses = try await api.aliases()
                let delta = try await api.sync(historyID: a.historyID)
                try state.merge(account: id, incoming: delta.threads, removed: delta.deletedIDs,
                                cursor: delta.historyID, reset: delta.reset, pinned: selected)
                updateAccount(id) { $0.aliases = addresses }
                if let searchResults {
                    self.searchResults = searchResults.compactMap { state.thread($0.id) }
                }
                if !reading { alignSelection() }
                if let draft, draft.account == id, let key = draft.key,
                   state.thread(key)?.latest?.id != draft.parentID {
                    cancelInput()
                    show(MailIssue.changed.localizedDescription)
                }
                lastSync = Date()
                syncStatus = "Synced " + Date().formatted(date: .omitted, time: .shortened)
            } catch {
                syncStatus = "Refresh failed for " + a.name
                show(a.name + " · " + error.localizedDescription)
            }
        }
    }
    func toggle(_ action: Action, key: String) async {
        guard let t = state.thread(key) else { return }
        await perform(Change(key: key, action: action, add: !t.labels.contains(action.label)))
    }
    func perform(_ change: Change) async {
        guard let t = state.thread(change.key), let a = state.account(t.account),
              !sending, !accountWork.contains(a.id) else { show("This mailbox is busy. Try again shortly."); return }
        guard t.labels.contains(change.action.label) != change.add else { return }
        accountWork.insert(a.id)
        defer { accountWork.remove(a.id) }
        do {
            if !a.demo {
                let api = try await client(a.id)
                if change.action == .trash { try await api.trash(t.gmailID, trashed: change.add) }
                else {
                    try await api.modify(t.gmailID, add: change.add ? [change.action.label] : [],
                                         remove: change.add ? [] : [change.action.label])
                }
            }
            let index = visible.firstIndex { $0.id == t.id } ?? 0
            try state.apply(change)
            if let results = searchResults { searchResults = results.compactMap { state.thread($0.id) } }
            if selected == t.id {
                proposal.removeAll { $0 == change.action }
                let items = visible
                if !items.contains(where: { $0.id == t.id }) && folder != .drafts {
                    back()
                    selected = items.isEmpty ? nil : items[min(index, items.count-1)].id
                }
            }
            saveSoon()
            let status: String
            switch change.action {
            case .archive: status = change.add ? "Moved to Inbox" : "Archived"
            case .star: status = change.add ? "Starred" : "Star removed"
            case .read: status = change.add ? "Marked unread" : "Marked read"
            case .trash: status = change.add ? "Moved to Trash" : "Restored"
            }
            show(status + " · " + a.name, undo: change.inverse)
        } catch { report(error) }
    }
    // Called only from the explicit review/send confirmation. Mark durable intent
    // before making a request so a crash or timeout cannot silently resubmit.
    func sendReviewed(_ reviewed: MailDraft) async {
        guard !sending, reviewed == draft, let a = state.account(reviewed.account),
              let i = state.drafts.firstIndex(where: { $0.id == reviewed.id }) else { show(MailIssue.changed.localizedDescription); return }
        guard !accountWork.contains(a.id) else { show("Wait for sync to finish, then review again."); return }
        do { try reviewed.validate(in: state) } catch { report(error); return }
        sending = true
        accountWork.insert(a.id)
        defer { sending = false; accountWork.remove(a.id) }
        state.drafts[i].deliveryPending = true
        do {
            if !a.demo {
                guard store != nil else { throw MailIssue.cancelled }
                try await saveNow()
                let api = try await client(a.id)
                _ = try await api.send(reviewed)
            } else {
                let msg = MailMessage(id: reviewed.id, sender: reviewed.from, name: "You", to: reviewed.to,
                                      cc: reviewed.cc, replyTo: nil, date: Date(), body: reviewed.body,
                                      messageID: GmailClient.messageID(for: reviewed),
                                      references: reviewed.references, attachments: reviewed.attachments, isSent: true)
                if let idx = state.threads.firstIndex(where: { $0.id == reviewed.key }) {
                    state.threads[idx].messages.append(msg)
                    state.threads[idx].labels.insert("SENT")
                } else {
                    state.threads.insert(MailThread(account: a.id, gmailID: reviewed.id, subject: reviewed.subject,
                                                    labels: ["SENT"], messages: [msg]), at: 0)
                }
            }
            finishDelivery(reviewed.id)
            show(a.demo ? "Practice reply saved to Sent. No email left Senvo." : "Sent from " + reviewed.from)
        } catch GmailError.sendUncertain {
            show(MailIssue.pending.localizedDescription)
        } catch {
            if let index = state.drafts.firstIndex(where: { $0.id == reviewed.id }) {
                state.drafts[index].deliveryPending = false
            }
            saveSoon()
            report(error)
        }
    }

    private func finishDelivery(_ id: String) {
        state.drafts.removeAll { $0.id == id }
        if editingID == id {
            editingID = nil
            cancelInput()
            reading = false
            alignSelection()
        }
        saveSoon()
    }
    func reconcile() async {
        guard let d = draft, d.deliveryPending, !accountWork.contains(d.account) else { return }
        accountWork.insert(d.account)
        defer { accountWork.remove(d.account) }
        do {
            if try await client(d.account).sentID(for: d) != nil {
                finishDelivery(d.id)
                show("Confirmed in Gmail Sent.")
            } else { show("Not confirmed yet. Check Sent in Gmail. Senvo won’t retry automatically.") }
        } catch { report(error) }
    }
}
