import Foundation

@main @MainActor
enum SessionChecks {
    private static var scenarios = 0
    private static var failures = 0

    private static func expect(_ condition: @autoclosure () -> Bool, _ reason: String, line: Int = #line) {
        if !condition() {
            failures += 1
            print("FAIL line \(line) — \(reason)")
        }
    }

    private static func scenario(_ title: String, _ body: (Session) async throws -> Void) async {
        let previous = failures
        scenarios += 1
        LocalWriter.inputs = []
        LocalWriter.hook = nil
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            LocalWriter.hook = nil
            try? FileManager.default.removeItem(at: folder)
        }
        do {
            var state = SampleMail.make(now: Date(timeIntervalSince1970: 1_700_000_000))
            state.accounts[0].style.tone = .direct
            let s = Session(state: state, store: try MailStore(url: folder.appendingPathComponent("mail.sqlite")))
            try await body(s)
            expect(s.auth.requests.isEmpty, "Unexpected attempt to obtain a Gmail token")
            expect(!s.desk.sending, "Session must never initiate delivery while drafting")
            s.abort()
            try await s.desk.saveNow()
        } catch {
            failures += 1
            print("FAIL unexpected error \(error)")
        }
        print((previous == failures ? "PASS " : "FAIL ") + title)
    }

    private static func prompt(_ s: Session, _ provider: CloudProvider, text: String = "Ask for an agenda") {
        s.desk.updateAccount(SampleMail.work) { $0.provider = provider.rawValue }
        s.begin(voice: false)
        s.instruction = text
        s.submit()
        expect(s.phase == .consent && s.cloud == provider, "A new draft needs a separate consent step")
        expect(s.hub.requests.isEmpty && LocalWriter.inputs.isEmpty, "No model may run before consent")
    }

    static func main() async {
        await scenario("Hold V, transcribe, draft locally and open manual review") { s in
            let thread = s.desk.thread
            s.run("v")
            expect(s.phase == .preparing && s.holding, "Hold starts preparation")
            await s.work?.value
            expect(s.phase == .recording, "Speech failed to start")
            s.speech.partial?("Thursday")
            expect(s.instruction == "Thursday", "Live text missing")
            s.run("v")
            s.run("j")
            s.run("send")
            expect(s.speech.starts == 1 && s.panel == nil && s.desk.thread == thread, "Shortcut escaped capture")
            s.finish()
            s.finish()
            expect(!s.holding && s.phase == .finishing, "Release did not finalize")
            await s.work?.value // finish() starts a separate writer task
            await s.work?.value
            let expected = LocalWriter.Input(instruction: SampleMail.instruction, context: thread?.latest?.body ?? "",
                                             existing: "", style: s.desk.state.accounts[0].style.guidance)
            expect(s.speech.stops == 1 && LocalWriter.inputs == [expected], "Expected exactly one local draft")
            expect(s.hub.requests.isEmpty && s.phase == .idle, "Local writing must stay on device")
            expect(s.desk.draft?.body == SampleMail.answer && s.desk.proposal == [.star], "Incorrect suggestion")
            expect(s.desk.draft?.key == thread?.id && s.desk.draft?.from == SampleMail.work, "Wrong reply identity")
            s.run("send")
            expect(s.panel == .send && s.review == s.desk.draft && s.desk.thread == thread, "Review changed mail")
            s.desk.edit { $0.body = "Changed after review" }
            expect(s.review?.body == SampleMail.answer, "Review must be an immutable snapshot")
        }

        await scenario("Very short key press cancels before permission prompt") { s in
            s.run("v")
            let pending = s.work
            s.finish()
            await pending?.value
            expect(s.phase == .idle && !s.holding && s.desk.ticket == nil, "Preparation leaked")
            expect(s.speech.starts == 0, "Released key still reached the microphone service")
        }

        await scenario("Release during permission prompt cannot reopen recording") { s in
            s.speech.startHook = { [weak s] in s?.finish() }
            s.run("v")
            await s.work?.value
            expect(s.phase == .idle && s.desk.ticket == nil && !s.holding, "Delayed permission reopened capture")
            expect(LocalWriter.inputs.isEmpty && s.speech.stops == 0, "Early release triggered writing")
        }

        await scenario("Permission denial, blank text and manual reply") { s in
            s.speech.startHook = { throw SimulatedError.offline }
            s.run("v")
            await s.work?.value
            expect(s.phase == .typed && s.lastError != nil && !s.holding, "Typed fallback unavailable")
            s.instruction = " \n "
            s.submit()
            expect(s.phase == .typed && LocalWriter.inputs.isEmpty, "Blank instruction accepted")
            s.instruction = "Please star this thread."
            s.write(verbatim: true)
            await s.work?.value
            expect(s.desk.draft?.body == s.instruction && s.desk.proposal.isEmpty, "Dictated text triggered an action")
            expect(s.hub.requests.isEmpty && LocalWriter.inputs.isEmpty, "Verbatim path called a model")
        }

        await scenario("Interruption hands control to the typist") { s in
            s.begin(voice: true)
            await s.work?.value
            let late = s.speech.partial
            late?("Thursday works")
            s.speech.onInterruption?(SimulatedError.offline)
            expect(s.phase == .typed && s.lastError != nil && s.instruction == "Thursday works", "Partial lost")
            s.instruction = "I meant Friday"
            late?("Old transcript")
            expect(s.instruction == "I meant Friday", "Late transcript replaced manual instruction")
            s.run("escape")
            expect(s.instruction.isEmpty && s.lastError == nil && s.desk.ticket == nil, "Cancel failed to clear input")
        }

        await scenario("Old transcript cannot enter another account") { s in
            s.run("v")
            await s.work?.value
            let previous = s.speech.partial
            s.desk.openFolder(.inbox, account: SampleMail.personal)
            s.begin(voice: false)
            s.instruction = "Personal only"
            previous?("Work only")
            expect(s.instruction == "Personal only" && s.desk.draft?.from == SampleMail.personal, "Account leak")
        }

        await scenario("Cancel while finishing discards the final transcript") { s in
            s.begin(voice: true)
            await s.work?.value
            s.speech.stopHook = { [weak s] in s?.run("escape") }
            s.finish()
            await s.work?.value
            expect(s.phase == .idle && s.instruction.isEmpty && LocalWriter.inputs.isEmpty, "Stale final started writing")
        }

        await scenario("Recognition failure keeps editable partial text") { s in
            s.begin(voice: true)
            await s.work?.value
            s.speech.partial?("Keep these words")
            s.speech.stopHook = { throw SimulatedError.offline }
            s.finish()
            await s.work?.value
            expect(s.phase == .typed && s.instruction == "Keep these words" && s.lastError != nil, "Lost speech fallback")
            expect(LocalWriter.inputs.isEmpty && s.hub.requests.isEmpty, "Transcription failure started generation")
        }

        await scenario("Late local result after switching accounts") { s in
            s.begin(voice: false)
            s.instruction = SampleMail.instruction
            LocalWriter.hook = { [weak s] in s?.desk.openFolder(.inbox, account: SampleMail.personal) }
            s.submit()
            await s.work?.value
            expect(s.phase == .idle && s.desk.scope == SampleMail.personal, "Stale result stole focus")
            expect(s.desk.state.drafts.allSatisfy { $0.body.isEmpty } && s.desk.proposal.isEmpty, "Stale body applied")
        }

        await scenario("Revisions stay local, even with a cloud preference") { s in
            s.desk.updateAccount(SampleMail.work) { $0.provider = CloudProvider.claude.rawValue }
            s.desk.start()
            s.desk.edit { $0.body = "Private original" }
            s.begin(voice: false)
            s.instruction = "Shorten it"
            LocalWriter.hook = { throw SimulatedError.offline }
            s.submit()
            await s.work?.value
            expect(s.phase == .typed && s.lastError != nil && s.desk.draft?.body == "Private original", "Revision lost")
            expect(LocalWriter.inputs.first?.existing == "Private original" && s.hub.requests.isEmpty, "Revision leaked")
            LocalWriter.hook = nil
            s.submit()
            await s.work?.value
            expect(s.desk.draft?.body == SampleMail.answer && s.phase == .idle, "Retry did not write")
            s.desk.undoWriting()
            expect(s.desk.draft?.body == "Private original", "Undo lost prior text")
        }

        for provider in CloudProvider.allCases {
            await scenario("Only the approved instruction goes to \(provider.rawValue)") { s in
                prompt(s, provider)
                s.write(using: provider)
                await s.work?.value
                let expected = ProviderHub.Request(provider: provider, account: SampleMail.work,
                                                   instruction: "Ask for an agenda")
                expect(s.hub.requests == [expected] && LocalWriter.inputs.isEmpty, "Incorrect external request")
                expect(s.desk.draft?.body == "See you Thursday." && s.cloud == nil, "Consent did not expire")
                s.write(using: provider)
                await s.work?.value
                expect(s.hub.requests.count == 1, "Consent reused")
            }
        }

        await scenario("Allow once is bound to the provider and mailbox") { s in
            prompt(s, .claude)
            s.write(using: .chatGPT)
            await s.work?.value
            expect(s.phase == .idle && s.hub.requests.isEmpty, "Provider substitution succeeded")
            prompt(s, .chatGPT)
            s.desk.updateAccount(SampleMail.work) { $0.provider = "On device" }
            s.write(using: .chatGPT)
            await s.work?.value
            expect(s.hub.requests.isEmpty && s.phase == .idle, "Revoked preference ignored")
            prompt(s, .claude)
            s.desk.openFolder(.inbox, account: SampleMail.personal)
            s.write(using: .claude)
            await s.work?.value
            expect(s.hub.requests.isEmpty && s.cloud == nil, "Consent crossed accounts")
        }

        await scenario("Keep local and cancel both prevent upload") { s in
            prompt(s, .chatGPT)
            s.abort()
            expect(s.cloud == nil && s.instruction.isEmpty, "Cancel did not clear consent")
            prompt(s, .chatGPT)
            s.write()
            await s.work?.value
            expect(s.hub.requests.isEmpty && LocalWriter.inputs.count == 1 && s.cloud == nil, "Keep local failed")
        }

        await scenario("Esc before a queued request runs prevents dispatch") { s in
            prompt(s, .claude)
            s.write(using: .claude)
            let pending = s.work
            s.run("escape")
            await pending?.value
            expect(s.hub.requests.isEmpty && s.phase == .idle, "Cancelled task still contacted the provider")
        }

        await scenario("The consent display ignores delayed speech callbacks") { s in
            s.desk.updateAccount(SampleMail.work) { $0.provider = CloudProvider.claude.rawValue }
            s.begin(voice: true)
            await s.work?.value
            let late = s.speech.partial
            s.finish()
            await s.work?.value
            expect(s.phase == .consent && s.instruction == SampleMail.instruction, "Expected completed transcript")
            late?("Unexpected text")
            expect(s.instruction == SampleMail.instruction, "Prompt changed after consent appeared")
        }

        await scenario("Provider errors need a fresh approval and cannot silently fall back") { s in
            prompt(s, .claude)
            s.hub.writeHook = { throw SimulatedError.offline }
            s.write(using: .claude)
            await s.work?.value
            expect(s.phase == .typed && s.lastError != nil && LocalWriter.inputs.isEmpty, "Missing error or fallback")
            s.submit()
            expect(s.phase == .consent && s.hub.requests.count == 1, "Automatic retry sent a prompt")
            s.hub.writeHook = { [weak s] in s?.settings() }
            s.write(using: .claude)
            await s.work?.value
            expect(s.phase == .idle && s.panel == .settings && s.desk.draft?.body == "", "Late cloud result applied")
        }

        await scenario("Demo bypasses all services and keyboard panels guard capture") { s in
            s.run("?")
            s.run("v")
            expect(s.phase == .idle && s.panel == .help, "Voice began behind help")
            s.panel = nil
            s.playSample()
            expect(s.desk.draft?.body == SampleMail.answer && s.phase == .idle, "Sample failed")
            expect(s.speech.starts == 0 && s.hub.requests.isEmpty && LocalWriter.inputs.isEmpty, "Sample called services")
            s.run("escape")
            s.run("3")
            expect(s.desk.scope == SampleMail.personal, "Account shortcut failed")
            s.run("1")
            expect(s.desk.scope == nil, "Unified shortcut failed")
        }

        await scenario("Account teardown fails closed and releases the busy lock") { s in
            let account = s.desk.state.accounts[0]
            s.hub.disconnectHook = { throw SimulatedError.offline }
            do {
                try await s.remove(account)
                expect(false, "Failed disconnect removed the account")
            } catch SimulatedError.offline {}
            expect(s.desk.accountWork.isEmpty && !s.connecting && s.desk.state.account(account.id) != nil, "Cleanup failed")
            s.hub.disconnectHook = nil
            try await s.remove(account)
            expect(s.hub.removed == CloudProvider.allCases.map { account.id + "/" + $0.rawValue }, "Provider not removed")
            expect(s.auth.removed.isEmpty && s.desk.state.account(account.id) == nil, "Demo changed Google credentials")
            expect(s.desk.thread?.account == SampleMail.personal, "Selection retained removed account")
        }

        await scenario("Send review waits for file selection and attachment bytes") { s in
            s.playSample()
            s.choosingFile = true
            s.run("send")
            expect(s.panel == nil && s.review == nil, "Send panel opened during file selection")
            s.choosingFile = false
            s.importingDraftID = s.desk.draft?.id
            s.showSend()
            expect(s.panel == nil && s.review == nil, "Draft reviewed before file bytes were ready")
            s.desk.edit {
                $0.attachments = [MailAttachment(id: "sample", messageID: "", filename: "note.txt",
                                                 mimeType: "text/plain", size: 2, data: Data("ok".utf8))]
            }
            s.importingDraftID = nil
            s.run("send")
            expect(s.panel == .send && s.review?.attachments.first?.data == Data("ok".utf8),
                   "Ready attachment missing from manual review")
        }

        await scenario("Immediate cancellation after release skips queued stop") { s in
            s.run("v")
            await s.work?.value
            s.finish()
            let finishing = s.work
            s.abort()
            await finishing?.value
            expect(s.speech.stops == 0 && s.phase == .idle, "Queued stop outlived capture")
            expect(LocalWriter.inputs.isEmpty && s.hub.requests.isEmpty, "Cancelled stop submitted text")
        }

        await scenario("Editing a draft during generation keeps the human version") { s in
            s.begin(voice: false)
            s.instruction = "Please send a short answer"
            LocalWriter.hook = { [weak s] in s?.desk.edit { $0.body = "Newer human edit" } }
            s.submit()
            await s.work?.value
            expect(s.desk.draft?.body == "Newer human edit" && s.desk.proposal.isEmpty, "Human edit overwritten")
        }
        print("\(scenarios) session scenarios, \(failures) failed assertions")
        if failures > 0 { exit(1) }
    }
}
