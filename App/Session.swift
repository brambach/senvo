import Foundation
import Observation

enum Capture: Equatable {
    case idle, preparing, recording, finishing, typed, consent, writing
}

enum Panel: String, Identifiable {
    case settings, commands, help, send, cover, removeDraft
    var id: String { rawValue }
}

@MainActor @Observable
final class Session {
    let desk: Desk
    let auth: GoogleAuth
    let hub = ProviderHub()
    let speech = LocalSpeech()
    var panel: Panel?
    var phase = Capture.idle
    var instruction = ""
    var cloud: CloudProvider?
    var started = Date()
    var holding = false
    var connecting = false
    var coast = false
    var review: MailDraft?
    var choosingFile = false
    var importingDraftID: String?
    var busyWithFile: Bool { choosingFile || importingDraftID != nil }
    var settingsID: String?
    var lastError: String?
    @ObservationIgnored var afterPalette: (() -> Void)?
    @ObservationIgnored var work: Task<Void, Never>?

    init(state: MailState, store: MailStore) {
        let auth = GoogleAuth()
        self.auth = auth
        desk = Desk(state: state, store: store) { email in
            let token = try await auth.token(for: email)
            var client = GmailClient(accessToken: token, email: email)
            client.onUnauthorized = { await auth.reject(token, for: email) }
            return client
        }
        desk.cancelCapture = { [weak self] in self?.abort() }
        speech.onInterruption = { [weak self] error in
            guard let self, phase == .recording || phase == .preparing || phase == .finishing else { return }
            holding = false
            lastError = error.localizedDescription
            phase = .typed
        }
    }

    func abort() {
        work?.cancel()
        work = nil
        speech.cancel()
        phase = .idle
        holding = false
        instruction = ""
        lastError = nil
        cloud = nil
        desk.ticket = nil
    }

    func settings(_ id: String? = nil) {
        abort()
        settingsID = id ?? desk.owner?.id
        panel = .settings
    }

    func connect() async throws {
        guard !connecting, !desk.sending else { return }
        connecting = true
        defer { connecting = false }
        let email = try await auth.connect()
        guard !email.hasSuffix(".example") else { throw MailIssue.identity }
        if desk.state.account(email) == nil {
            desk.state.accounts.append(MailAccount(id: email, name: email, demo: false))
        }
        desk.openFolder(.inbox, account: email)
        settingsID = email
        try await desk.saveNow()
        await desk.sync()
    }

    func remove(_ account: MailAccount) async throws {
        guard !connecting, !desk.accountWork.contains(account.id), !desk.sending else { throw MailIssue.cancelled }
        connecting = true
        defer { connecting = false }
        desk.accountWork.insert(account.id)
        do {
            for provider in CloudProvider.allCases {
                try await hub.disconnect(provider, account: account.id, forgetRegistration: true)
            }
            if !account.demo { try auth.disconnect(account.id) }
        } catch { desk.accountWork.remove(account.id); throw error }
        desk.accountWork.remove(account.id)
        desk.forget(account.id)
        settingsID = desk.state.accounts.first?.id
        try await desk.saveNow()
    }

    func begin(voice: Bool, hold: Bool = false) {
        guard phase == .idle, panel == nil, !busyWithFile, !desk.locked else { return }
        do {
            let token = try desk.beginDrafting()
            instruction = ""
            lastError = nil
            guard voice else { phase = .typed; return }
            phase = .preparing
            holding = hold
            work = Task {
                guard !Task.isCancelled, desk.ticket == token, phase == .preparing else { return }
                do {
                    try await speech.start { [weak self] words in
                        guard let self, desk.ticket == token,
                              phase == .preparing || phase == .recording || phase == .finishing else { return }
                        instruction = words
                    }
                    guard desk.ticket == token, phase == .preparing else { return }
                    started = Date()
                    phase = .recording
                } catch {
                    guard desk.ticket == token else { return }
                    lastError = error.localizedDescription
                    phase = .typed
                    holding = false
                }
            }
        } catch { desk.report(error) }
    }

    func finish() {
        holding = false
        if phase == .preparing { abort(); return }
        guard phase == .recording, let token = desk.ticket else { return }
        phase = .finishing
        work = Task {
            guard !Task.isCancelled, desk.ticket == token, phase == .finishing else { return }
            do {
                let words = try await speech.stop()
                guard desk.ticket == token, phase == .finishing else { return }
                instruction = words
                submit()
            } catch {
                guard desk.ticket == token else { return }
                lastError = error.localizedDescription
                phase = .typed
            }
        }
    }

    func submit() {
        guard !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            phase = .typed
            return
        }
        guard let account = desk.owner else { abort(); return }
        // Revisions always stay local. Sending a revision remotely would also
        // require explicit approval to transmit the existing reply.
        if let choice = CloudProvider(rawValue: account.provider), desk.draft?.body.isEmpty == true {
            cloud = choice
            phase = .consent
        } else { write() }
    }

    func write(using provider: CloudProvider? = nil, verbatim: Bool = false) {
        guard let token = desk.ticket, token.matches(desk.draft, in: desk.state),
              let a = desk.state.account(token.draft.account) else {
            abort()
            desk.report(MailIssue.changed)
            return
        }
        if let provider, phase != .consent || provider != cloud || provider.rawValue != a.provider { abort(); return }
        let text = instruction
        let prior = token.draft.body
        let context = desk.thread?.latest?.body ?? ""
        lastError = nil
        phase = .writing
        work = Task {
            guard !Task.isCancelled, desk.ticket == token, phase == .writing else { return }
            do {
                let body: String
                if verbatim { body = text }
                else if let provider {
                    body = try await hub.write(provider, account: a.id, instruction: text)
                } else {
                    body = try await LocalWriter.write(instruction: text, context: context, existing: prior, style: a.style.guidance)
                }
                try Task.checkCancellation()
                guard desk.ticket == token else { return }
                try desk.accept(token, instruction: verbatim ? "" : text, body: body)
                phase = .idle
                cloud = nil
            } catch {
                guard desk.ticket == token else { return }
                phase = .typed
                lastError = error.localizedDescription
            }
        }
    }

    func playSample() {
        guard desk.thread?.gmailID == "demo-0", desk.owner?.demo == true, !desk.locked else { return }
        if phase == .idle { begin(voice: false) }
        guard let ticket = desk.ticket, ticket.draft.body.isEmpty else { return }
        instruction = SampleMail.instruction
        do {
            try desk.accept(ticket, instruction: instruction, body: SampleMail.answer)
            phase = .idle
            desk.show("Sample reply · No model or microphone used")
        } catch { abort(); desk.report(error) }
    }
    func showSend() {
        guard phase == .idle, panel == nil, !busyWithFile, !desk.sending, let d = desk.draft else { return }
        do {
            try d.validate(in: desk.state)
            review = d
            panel = .send
        } catch { desk.report(error) }
    }
    func requestAction(_ action: Action, thread: MailThread) {
        guard phase == .idle else { return }
        Task { await desk.toggle(action, key: thread.id) }
    }

    func run(_ key: String) {
        guard panel == nil, !busyWithFile, !desk.sending else { return }
        if key == "escape" {
            if phase != .idle { abort() }
            else if desk.reading { desk.back() }
            else if !desk.query.isEmpty { desk.openFolder(.inbox, account: desk.scope) }
            else { desk.message = nil }
            return
        }
        guard phase == .idle else { return }
        switch key {
        case "j", "down": desk.step(1)
        case "k", "up": desk.step(-1)
        case "return": if let t = desk.thread, !desk.reading { desk.select(t.id) }
        case "r": desk.start()
        case "c": if let account = desk.owner { desk.compose(account) }
        case "e": if let t = desk.thread { requestAction(.archive, thread: t) }
        case "s": if let t = desk.thread { requestAction(.star, thread: t) }
        case "u": if let t = desk.thread { requestAction(.read, thread: t) }
        case "v": begin(voice: true, hold: true)
        case "1": desk.openFolder(.inbox, account: nil)
        case "?", "help": panel = .help
        case "/", "commands": panel = .commands
        case "send": showSend()
        case "settings": settings()
        default:
            if let n = Int(key), n >= 2, desk.state.accounts.indices.contains(n-2) {
                desk.openFolder(.inbox, account: desk.state.accounts[n-2].id)
            }
        }
    }
}
