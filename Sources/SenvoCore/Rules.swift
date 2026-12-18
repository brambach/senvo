import Foundation

enum MailIssue: String, LocalizedError {
    case missing = "This account or message is no longer available."
    case changed = "The conversation changed. Read the latest message and start a fresh reply. Your text is saved."
    case identity = "Choose a verified sending address for this account."
    case invalid = "Check the recipient addresses, subject and message."
    case pending = "Delivery is unconfirmed. Check Sent before trying again."
    case attachment = "Choose a smaller attachment. The total limit is 15 MB."
    case cancelled = "Action cancelled. Nothing changed."
    var errorDescription: String? { rawValue }
}

enum Folder: String, CaseIterable {
    case inbox = "Inbox", starred = "Starred", drafts = "Drafts", sent = "Sent"
    case archive = "Archive", trash = "Trash", all = "All mail"
    var icon: String {
        switch self {
        case .inbox: "tray"
        case .starred: "star"
        case .drafts: "doc"
        case .sent: "paperplane"
        case .archive: "archivebox"
        case .trash: "trash"
        case .all: "tray.full"
        }
    }
    var gmailQuery: String? {
        switch self {
        case .inbox: "in:inbox"
        case .starred: "is:starred"
        case .sent: "in:sent"
        case .archive: "-in:inbox -in:sent -in:drafts"
        case .trash: "in:trash"
        case .all: "-in:trash -in:spam"
        case .drafts: nil
        }
    }
    func matches(_ t: MailThread) -> Bool {
        if t.labels.contains("TRASH") { return self == .trash }
        if t.labels.contains("SPAM") { return false }
        switch self {
        case .inbox: return t.labels.contains("INBOX")
        case .starred: return t.starred
        case .sent: return t.labels.contains("SENT")
        case .archive: return t.labels.isDisjoint(with: ["INBOX", "DRAFT", "SENT"])
        case .all: return true
        default: return false
        }
    }
}

enum ReplyMode { case reply, all, forward }
enum Action: String, Identifiable, CaseIterable {
    case star = "Star", archive = "Archive", read = "Mark read", trash = "Trash"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .star: "STARRED"
        case .archive: "INBOX"
        case .read: "UNREAD"
        case .trash: "TRASH"
        }
    }
    var adds: Bool { self == .star || self == .trash }
    var icon: String {
        switch self {
        case .star: "star"
        case .archive: "archivebox"
        case .read: "envelope.open"
        case .trash: "trash"
        }
    }

    // Only an explicit instruction from the user can propose an operation.
    // No recipient, body, model text, or server response is interpreted as a command.
    static func proposals(_ instruction: String, thread: MailThread) -> [Action] {
        let text = instruction.lowercased().replacingOccurrences(of: "’", with: "'")
        return [.star, .archive, .read].filter { action in
            guard thread.labels.contains(action.label) != action.adds else { return false }
            let phrase: String
            switch action {
            case .star: phrase = "star (this|it|the thread|this thread|this message)"
            case .archive: phrase = "archive (this|it|the thread|this thread|this message)"
            case .read: phrase = "mark (this|it|this thread|the thread) (as )?read"
            case .trash: return false
            }
            return text.range(of: "(^|[,.;] *| and )(please )?" + phrase + "([,.!;]| and |$)", options: .regularExpression) != nil
                && !["don't", "do not", "never", "instead of", "not "].contains(where: text.contains)
        }
    }
}

struct Change: Identifiable, Equatable {
    let id = UUID()
    let key: String
    let action: Action
    let add: Bool
    var inverse: Self { Change(key: key, action: action, add: !add) }
}

extension MailState {
    func account(_ id: String) -> MailAccount? { accounts.first { $0.id == id } }
    func thread(_ key: String) -> MailThread? { threads.first { $0.id == key } }

    func visible(account filter: String?, folder: Folder, unread: Bool, search: String) -> [MailThread] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return threads.filter { t in
            guard filter == nil || filter == t.account, !unread || t.isUnread else { return false }
            guard !query.isEmpty else { return folder.matches(t) }
            return (folder == .trash ? Folder.trash : .all).matches(t) &&
                (t.subject.localizedCaseInsensitiveContains(query) || t.messages.contains {
                    $0.sender.localizedCaseInsensitiveContains(query) || $0.name.localizedCaseInsensitiveContains(query)
                    || $0.body.localizedCaseInsensitiveContains(query)
                })
        }.sorted { $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified }
    }

    // Keep drafts, other accounts and pinned messages intact on a cursor reset.
    mutating func merge(account owner: String, incoming: [MailThread], removed: [String],
                        cursor: String?, reset: Bool, pinned: String? = nil, limit: Int = 250) throws {
        guard let index = accounts.firstIndex(where: { $0.id == owner }),
              incoming.allSatisfy({ $0.account == owner && !$0.messages.isEmpty }) else { throw MailIssue.missing }
        let deleted = Set(removed)
        let protected = Set(drafts.compactMap(\.key) + [pinned].compactMap { $0 })
        var batch = [String: MailThread]()
        for t in threads where t.account == owner && (!reset || protected.contains(t.id)) {
            if !deleted.contains(t.gmailID) { batch[t.gmailID] = t }
        }
        for t in incoming { batch[t.gmailID] = t }
        let sorted = batch.values.sorted { $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified }
        threads.removeAll { $0.account == owner }
        for (n,t) in sorted.enumerated() where n < limit || protected.contains(t.id) { threads.append(t) }
        if let cursor { accounts[index].historyID = cursor }
    }

    mutating func apply(_ change: Change) throws {
        guard let i = threads.firstIndex(where: { $0.id == change.key }) else { throw MailIssue.missing }
        if change.add { threads[i].labels.insert(change.action.label) }
        else { threads[i].labels.remove(change.action.label) }
    }

    mutating func removeAccount(_ id: String) {
        threads.removeAll { $0.account == id }
        drafts.removeAll { $0.account == id }
        accounts.removeAll { $0.id == id }
    }
}

extension MailDraft {
    static func reply(_ thread: MailThread, account: MailAccount, mode: ReplyMode) throws -> Self {
        guard account.id == thread.account, let last = thread.latest else { throw MailIssue.missing }
        let owned = Set(account.identities.map { $0.lowercased() })
        let sent = owned.contains(last.sender.lowercased())
        let addressed = Set((sent ? [last.sender] : last.to + last.cc).map { $0.lowercased() }).intersection(owned)
        let identity = account.identities.first { addressed.contains($0.lowercased()) } ?? account.id
        var d = MailDraft(account: account.id, from: identity)
        d.needsIdentity = addressed.count != 1 && owned.count > 1
        if mode == .forward {
            d.subject = "Fwd: " + thread.subject
            d.body = "\n\n---------- Forwarded message ----------\nFrom: \(last.sender)\nSubject: \(thread.subject)\n\n\(last.body)"
            return d
        }
        d.subject = thread.subject
        d.threadID = thread.gmailID
        d.parentID = last.id
        d.inReplyTo = last.messageID
        d.references = last.references + [last.messageID].compactMap { $0 }
        var seen = owned
        func unique(_ candidates: [String]) -> [String] {
            candidates.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        }
        d.to = unique(sent ? last.to : [last.replyTo ?? last.sender])
        if mode == .all { d.cc = unique(last.to + last.cc) }
        return d
    }

    static func addresses(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func needsNewParent(in state: MailState) -> Bool {
        guard let key else { return false }
        guard let t = state.thread(key), let latest = t.latest, inReplyTo != nil else { return true }
        return latest.id != parentID || subject != t.subject || latest.messageID != inReplyTo
    }

    func validate(in state: MailState) throws {
        guard !deliveryPending else { throw MailIssue.pending }
        guard let a = state.account(account), !needsIdentity, a.identities.contains(from) else { throw MailIssue.identity }
        guard !needsNewParent(in: state) else { throw MailIssue.changed }
        guard !to.isEmpty, !(body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty),
              !subject.contains(where: { $0.isNewline }), (to + cc).allSatisfy({ address in
            address.range(of: #"^[^\s@<>,;:]+@[^\s@<>,;:]+\.[^\s@<>,;:]+$"#, options: .regularExpression) != nil
                && !address.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }) else { throw MailIssue.invalid }
        guard attachments.allSatisfy({ $0.data != nil }), attachments.reduce(0, { $0 + ($1.data?.count ?? 0) }) <= 15_000_000 else {
            throw MailIssue.attachment
        }
    }
}

struct DraftTicket: Equatable {
    let id = UUID()
    let draft: MailDraft
    let key: String?
    let parent: String?
    init(_ draft: MailDraft, in state: MailState) {
        self.draft = draft
        key = draft.key
        parent = draft.key.flatMap { state.thread($0)?.latest?.id }
    }
    func matches(_ current: MailDraft?, in state: MailState) -> Bool {
        guard current == draft, let account = state.account(draft.account), account.identities.contains(draft.from), !draft.needsIdentity, !draft.deliveryPending else { return false }
        guard let key else { return true }
        guard let t = state.thread(key), t.subject == draft.subject, t.latest?.messageID == draft.inReplyTo else { return false }
        return parent != nil && t.latest?.id == parent && draft.parentID == parent
    }
}
