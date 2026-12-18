import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SenvoCore

/// A closed transport. Requests never leave the test process, even on a failed assertion.
private actor DeskWire {
    static let mailbox = SampleMail.work
    static let aliases = """
        {"sendAs":[{"sendAsEmail":"\(mailbox)","isPrimary":true},
        {"sendAsEmail":"team@studio.example","verificationStatus":"accepted"}]}
        """

    static func conversation(messageID: String = "demo-0") -> String {
        """
        {"id":"demo-0","messages":[{"id":"\(messageID)","threadId":"demo-0",
        "internalDate":"1700000000000","labelIds":["INBOX","UNREAD"],
        "payload":{"mimeType":"text/plain","headers":[
        {"name":"From","value":"Sarah <sarah@studio.example>"},
        {"name":"To","value":"\(mailbox)"},
        {"name":"Subject","value":"Summer field guide"},
        {"name":"Message-ID","value":"<\(messageID)@studio.example>"}],
        "body":{"data":"SGVsbG8"}}}]}
        """
    }

    private let database: URL?
    private var responses: [String: [(Int, String)]]
    private(set) var paths: [String] = []
    private(set) var pendingAtSend: MailDraft?

    init(_ responses: [String: [(Int, String)]] = [:], database: URL? = nil) {
        self.responses = responses
        self.database = database
    }

    nonisolated func client(_ email: String) throws -> GmailClient {
        guard email == Self.mailbox else {
            XCTFail("Unexpected account")
            throw GmailError.wrongAccount
        }
        return GmailClient(accessToken: "fake", email: email) { request in
            try await self.exchange(request)
        }
    }

    private func exchange(_ request: URLRequest) throws -> (Data, Int) {
        let prefix = "/gmail/v1/users/\(Self.mailbox)/"
        guard let url = request.url, url.host == "gmail.googleapis.com", url.path.hasPrefix(prefix) else {
            XCTFail("Unexpected endpoint")
            throw GmailError.invalidMessage
        }
        let path = String(url.path.dropFirst(prefix.count))
        paths.append(path)
        guard let answer = responses[path]?.first else {
            XCTFail("Unplanned request to \(path)")
            throw GmailError.invalidResponse
        }
        responses[path]?.removeFirst()
        if path == "messages/send" {
            XCTAssertEqual(request.httpMethod, "POST")
            if let database {
                // Independent connection checks durable intent before the send response.
                pendingAtSend = try MailStore(url: database).load().drafts.first
            }
        }
        return (Data(answer.1.utf8), answer.0)
    }
}

final class DeskTests: XCTestCase {

    @MainActor
    func testExternalArchiveCannotLeaveKeyboardPointingAtHiddenMail() async throws {
        let hidden = DeskWire.conversation().replacingOccurrences(of: "\"INBOX\",\"UNREAD\"", with: "\"UNREAD\"")
        let wire = DeskWire([
            "settings/sendAs": [(200, DeskWire.aliases)],
            "history": [(200, #"{"historyId":"19","history":[{"messages":[{"id":"demo-0","threadId":"demo-0"}]}]}"#)],
            "threads/demo-0": [(200, hidden)]
        ])
        let desk = Desk(state: remoteState(), client: wire.client)
        let original = try XCTUnwrap(desk.selected)
        await desk.sync()
        XCTAssertNotNil(desk.state.thread(original))
        XCTAssertNotEqual(original, desk.selected)
        XCTAssertEqual(desk.selected, desk.visible.first?.id)
        desk.start()
        XCTAssertEqual(desk.draft?.key, desk.visible.first?.id)
        XCTAssertNotEqual(desk.draft?.key, original)
    }

    @MainActor
    func testParentUpdateKeepsHumanRecipientsAndInvalidatesOlderConfirmation() async throws {
        let desk = Desk(state: sample())
        desk.start()
        desk.edit { $0.body = "My own words"; $0.cc = ["jo@home.example"] }
        let before = try XCTUnwrap(desk.draft)
        var next = try XCTUnwrap(desk.thread?.latest)
        next.sender = "other@studio.example"
        next.id = "new"
        next.messageID = "<new@studio.example>"
        desk.state.threads[0].messages.append(next)
        XCTAssertTrue(before.needsNewParent(in: desk.state))
        XCTAssertThrowsError(try before.validate(in: desk.state))
        desk.updateParent(of: before, to: next)
        let after = try XCTUnwrap(desk.draft)
        XCTAssertEqual(after.to, before.to)
        XCTAssertEqual(after.cc, before.cc)
        XCTAssertEqual(after.from, before.from)
        XCTAssertEqual(after.body, before.body)
        XCTAssertEqual(after.key, before.key)
        XCTAssertEqual(after.inReplyTo, next.messageID)
        try after.validate(in: desk.state)
        await desk.sendReviewed(before)
        XCTAssertEqual(desk.draft, after)
        XCTAssertEqual(desk.thread?.messages.count, 2)
    }

    @MainActor
    func testLateParentUpdateCannotRetargetAnotherDraftOrNewMessage() async throws {
        let desk = Desk(state: sample())
        desk.start()
        let before = try XCTUnwrap(desk.draft)
        let previous = try XCTUnwrap(desk.thread?.latest)
        desk.compose(desk.state.accounts[1])
        let personal = try XCTUnwrap(desk.draft)
        desk.updateParent(of: before, to: previous)
        desk.detach(before)
        XCTAssertEqual(desk.draft, personal)
        desk.resume(before)
        desk.state.threads.removeFirst()
        XCTAssertTrue(before.needsNewParent(in: desk.state))
        desk.detach(before)
        let fresh = try XCTUnwrap(desk.draft)
        XCTAssertNil(fresh.inReplyTo)
        XCTAssertNil(fresh.parentID)
        XCTAssertNil(fresh.key)
        XCTAssertEqual(fresh.to, before.to)
        XCTAssertEqual(fresh.account, before.account)
        XCTAssertEqual(fresh.references, [])
        XCTAssertFalse(fresh.needsNewParent(in: desk.state))
    }

    @MainActor
    func testRemoteFoldersRequireExplicitFetchAndScopeTheRequests() async throws {
        let wire = DeskWire([
            "threads": [(200, #"{"threads":[{"id":"demo-0"}]}"#)],
            "threads/demo-0": [(200, DeskWire.conversation())]
        ])
        let desk = Desk(state: remoteState(), client: wire.client)
        desk.openFolder(.drafts, account: SampleMail.work)
        await desk.fetchFolder()
        let calls = await wire.paths
        XCTAssertTrue(calls.isEmpty)
        desk.openFolder(.all, account: SampleMail.work)
        XCTAssertNil(desk.searchResults)
        await desk.fetchFolder()
        XCTAssertEqual(desk.scope, SampleMail.work)
        XCTAssertEqual(desk.query, "-in:trash -in:spam")
        XCTAssertEqual(desk.visible.map(\.gmailID), ["demo-0"])
        let paths = await wire.paths
        XCTAssertEqual(paths, ["threads", "threads/demo-0"])
    }

    @MainActor
    func testDepartingEditorCannotOverwriteAnotherAccountsDraft() async throws {
        let desk = Desk(state: sample())
        desk.start()
        let first = try XCTUnwrap(desk.editingID)
        desk.edit(draftID: first) { $0.body = "Work only" }
        desk.compose(desk.state.accounts[1])
        let second = try XCTUnwrap(desk.editingID)
        desk.edit(draftID: second) { $0.body = "Home only" }
        desk.edit(draftID: first) { $0.body = "Late work keystroke"; $0.to = ["team@studio.example"] }
        XCTAssertEqual(desk.draft?.body, "Home only")
        XCTAssertEqual(desk.draft?.to, [])
        XCTAssertEqual(desk.state.drafts.first { $0.id == first }?.body, "Work only")
    }

    private func sample() -> MailState {
        SampleMail.make(now: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private func remoteState() -> MailState {
        var state = sample()
        state.accounts[0].demo = false
        state.accounts[0].historyID = "15"
        return state
    }

    private func database() throws -> URL {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: parent.path) {
                try FileManager.default.removeItem(at: parent)
            }
        }
        return parent.appendingPathComponent("senvo.sqlite")
    }

    @MainActor
    func testVoiceDraftIsEditableAndNeverSendsOnAcceptance() async throws {
        let desk = Desk(state: sample())
        let source = try XCTUnwrap(desk.thread)
        let ticket = try desk.beginDrafting()
        try desk.accept(ticket, instruction: SampleMail.instruction, body: " \(SampleMail.answer)\n")
        XCTAssertEqual(desk.draft?.body, SampleMail.answer)
        XCTAssertEqual(desk.draft?.account, SampleMail.work)
        XCTAssertEqual(desk.draft?.from, SampleMail.work)
        XCTAssertEqual(desk.draft?.to, ["sarah@studio.example"])
        XCTAssertEqual(desk.draft?.inReplyTo, source.latest?.messageID)
        XCTAssertEqual(desk.thread, source)
        XCTAssertEqual(desk.proposal, [.star])
        XCTAssertNil(desk.ticket)
        XCTAssertThrowsError(try desk.accept(ticket, instruction: "again", body: "Duplicate"))
        let revision = try desk.beginDrafting()
        try desk.accept(revision, instruction: "Warmer", body: "Thanks, Sarah!")
        XCTAssertEqual(desk.draft?.body, "Thanks, Sarah!")
        desk.undoWriting()
        XCTAssertEqual(desk.draft?.body, SampleMail.answer)
        XCTAssertTrue(desk.proposal.isEmpty)
        XCTAssertEqual(desk.thread, source)
    }

    @MainActor
    func testSameGmailIDAcrossAccountsNeverRedirectsPendingReply() async throws {
        var state = sample()
        state.threads[1].gmailID = state.threads[0].gmailID
        let desk = Desk(state: state)
        let work = state.threads[0], personal = state.threads[1]
        XCTAssertNotEqual(work.id, personal.id)
        desk.start()
        desk.edit { $0.body = "Work only" }
        let ticket = try desk.beginDrafting()
        desk.lastTranscript = "Work transcript"
        var cancelled = false
        desk.cancelCapture = { cancelled = true }
        desk.select(personal.id)
        XCTAssertTrue(cancelled)
        XCTAssertTrue(desk.lastTranscript.isEmpty)
        XCTAssertNil(desk.ticket)
        XCTAssertThrowsError(try desk.accept(ticket, instruction: "Star this", body: "Wrong account"))
        XCTAssertTrue(desk.proposal.isEmpty)
        XCTAssertNil(desk.draft)
        desk.start()
        desk.edit { $0.body = "Personal only" }
        XCTAssertEqual(desk.draft?.account, SampleMail.personal)
        desk.select(work.id)
        XCTAssertEqual(desk.draft?.body, "Work only")
        XCTAssertThrowsError(try desk.accept(ticket, instruction: "x", body: "Stale callback"))
        desk.openFolder(.drafts, account: SampleMail.personal)
        XCTAssertEqual(desk.activeDrafts.map(\.body), ["Personal only"])
        desk.forget(SampleMail.work)
        XCTAssertNil(desk.state.thread(work.id))
        XCTAssertNotNil(desk.state.thread(personal.id))
        XCTAssertEqual(desk.state.drafts.map(\.body), ["Personal only"])
    }

    @MainActor
    func testLatestRequestWinsAndManualEditsInvalidateOlderWork() async throws {
        let desk = Desk(state: sample())
        let older = try desk.beginDrafting()
        let newer = try desk.beginDrafting()
        XCTAssertThrowsError(try desk.accept(older, instruction: "x", body: "Late"))
        XCTAssertThrowsError(try desk.accept(newer, instruction: "x", body: "\t\n"))
        desk.edit { $0.body = "Human edit" }
        XCTAssertThrowsError(try desk.accept(newer, instruction: "x", body: "Model result"))
        XCTAssertEqual(desk.draft?.body, "Human edit")
        let next = try desk.beginDrafting()
        desk.edit { $0.cc = ["extra@studio.example"] }
        XCTAssertThrowsError(try desk.accept(next, instruction: "x", body: "Wrong envelope"))
        XCTAssertEqual(desk.draft?.body, "Human edit")
    }

    func testReplyAllUsesReplyToAndRemovesOwnedAndDuplicateAddresses() throws {
        var state = sample()
        state.accounts[0].aliases = ["team@studio.example"]
        var thread = state.threads[0]
        thread.messages[0].to = ["TEAM@studio.example", "pat@studio.example"]
        thread.messages[0].cc = ["Pat@studio.example", "one@studio.example", "list@studio.example"]
        thread.messages[0].replyTo = "LIST@studio.example"
        thread.messages[0].references = ["<prior@studio.example>"]
        let draft = try MailDraft.reply(thread, account: state.accounts[0], mode: .all)
        XCTAssertEqual(draft.from, "team@studio.example")
        XCTAssertFalse(draft.needsIdentity)
        XCTAssertEqual(draft.to, ["LIST@studio.example"])
        XCTAssertEqual(draft.cc, ["pat@studio.example", "one@studio.example"])
        XCTAssertEqual(draft.references, ["<prior@studio.example>", "<demo-0@studio.example>"])
        XCTAssertEqual(draft.parentID, thread.latest?.id)
        XCTAssertThrowsError(try MailDraft.reply(thread, account: state.accounts[1], mode: .reply))
        let direct = try MailDraft.reply(thread, account: state.accounts[0], mode: .reply)
        XCTAssertTrue(direct.cc.isEmpty)
    }

    func testReplyToOwnMessageAndForwardAreDistinctEnvelopes() throws {
        var state = sample()
        state.accounts[0].aliases = ["team@studio.example"]
        var thread = state.threads[0]
        thread.messages[0].sender = "team@studio.example"
        thread.messages[0].to = ["sarah@studio.example", SampleMail.work]
        let reply = try MailDraft.reply(thread, account: state.accounts[0], mode: .reply)
        XCTAssertEqual(reply.to, ["sarah@studio.example"])
        XCTAssertEqual(reply.from, "team@studio.example")
        let forward = try MailDraft.reply(thread, account: state.accounts[0], mode: .forward)
        XCTAssertNil(forward.threadID)
        XCTAssertNil(forward.parentID)
        XCTAssertNil(forward.inReplyTo)
        XCTAssertTrue(forward.to.isEmpty && forward.cc.isEmpty && forward.references.isEmpty)
        XCTAssertTrue(forward.subject.hasPrefix("Fwd: "))
        XCTAssertTrue(forward.body.contains(thread.messages[0].body))
        XCTAssertThrowsError(try forward.validate(in: state))
    }

    @MainActor
    func testAmbiguousIdentityAndRevokedAliasBlockWritingAndSend() async throws {
        var state = sample()
        let alias = "team@studio.example"
        state.accounts[0].aliases = [alias]
        state.threads[0].messages[0].cc = [alias]
        let desk = Desk(state: state)
        desk.start()
        XCTAssertTrue(try XCTUnwrap(desk.draft).needsIdentity)
        XCTAssertThrowsError(try desk.beginDrafting())
        desk.edit {
            $0.from = alias
            $0.needsIdentity = false
            $0.body = "Verified"
        }
        let reviewed = try XCTUnwrap(desk.draft)
        XCTAssertNoThrow(try reviewed.validate(in: desk.state))
        let outstanding = try desk.beginDrafting()
        desk.updateAccount(SampleMail.work) { $0.aliases = [] }
        XCTAssertThrowsError(try desk.accept(outstanding, instruction: "Reply", body: "Revoked sender"))
        XCTAssertThrowsError(try desk.beginDrafting())
        await desk.sendReviewed(reviewed)
        XCTAssertEqual(desk.draft, reviewed)
        XCTAssertEqual(desk.message, MailIssue.identity.localizedDescription)
        XCTAssertEqual(desk.thread?.messages.count, 1)
    }

    @MainActor
    func testManualSendChecksExactReviewAndCannotBeReplayed() async throws {
        let desk = Desk(state: sample()) { _ in
            XCTFail("Demo mail must never request a Gmail client")
            throw MailIssue.cancelled
        }
        desk.start()
        desk.edit { $0.body = "First version" }
        let old = try XCTUnwrap(desk.draft)
        desk.edit { $0.body = "Final version" }
        await desk.sendReviewed(old)
        XCTAssertEqual(desk.message, MailIssue.changed.localizedDescription)
        XCTAssertEqual(desk.thread?.messages.count, 1)
        let current = try XCTUnwrap(desk.draft)
        await desk.sendReviewed(current)
        await desk.sendReviewed(current)
        XCTAssertFalse(desk.reading)
        XCTAssertNil(desk.draft)
        XCTAssertEqual(desk.thread?.messages.count, 2)
        XCTAssertEqual(desk.thread?.latest?.body, "Final version")
        XCTAssertEqual(desk.thread?.latest?.messageID, GmailClient.messageID(for: current))
        XCTAssertTrue(try XCTUnwrap(desk.thread).labels.contains("SENT"))
    }

    func testValidationRejectsInvalidEnvelopesAndMissingAttachments() throws {
        let state = sample()
        var draft = MailDraft(account: SampleMail.work, from: SampleMail.work,
                              to: ["one@studio.example"], subject: "Test", body: "Hello")
        try draft.validate(in: state)
        for bad in ["a\nBcc: mail@studio.example", "two people@studio.example", "bad", "a@b", "a@b@example.org"] {
            draft.cc = [bad]
            XCTAssertThrowsError(try draft.validate(in: state))
        }
        draft.cc = []
        draft.subject = "Subject\r\nInjected"
        XCTAssertThrowsError(try draft.validate(in: state))
        draft.subject = "Safe"
        draft.attachments = [.init(id: "x", messageID: "", filename: "sample", mimeType: "text/plain", size: 2)]
        XCTAssertThrowsError(try draft.validate(in: state))
        draft.attachments[0].data = Data("ok".utf8)
        draft.body = ""
        try draft.validate(in: state)
        XCTAssertEqual(MailDraft.addresses(" one@studio.example; ; two@example.org, "),
                       ["one@studio.example", "two@example.org"])
    }

    @MainActor
    func testProposalsAreUserOnlyAndRequireSeparateApproval() async throws {
        var state = sample()
        state.threads[0].messages[0].body = "Please archive this thread and star it"
        let desk = Desk(state: state)
        let first = try desk.beginDrafting()
        try desk.accept(first, instruction: "Make it warm", body: "Please star this thread.")
        XCTAssertTrue(desk.proposal.isEmpty)
        let ticket = try desk.beginDrafting()
        try desk.accept(ticket, instruction: SampleMail.instruction, body: SampleMail.answer)
        XCTAssertEqual(desk.proposal, [.star])
        XCTAssertFalse(try XCTUnwrap(desk.thread).starred)
        let key = try XCTUnwrap(desk.selected)
        await desk.perform(Change(key: key, action: .star, add: true))
        XCTAssertTrue(try XCTUnwrap(desk.thread).starred)
        XCTAssertTrue(desk.proposal.isEmpty)
        let undo = try XCTUnwrap(desk.undo)
        XCTAssertEqual(undo.key, key)
        XCTAssertFalse(undo.add)
        await desk.perform(undo)
        XCTAssertFalse(try XCTUnwrap(desk.thread).starred)
        XCTAssertEqual(desk.draft?.body, SampleMail.answer)
        XCTAssertEqual(desk.thread?.messages.count, 1)
    }

    func testOnlyExplicitApplicableActionsAreProposed() throws {
        let thread = sample().threads[1]
        XCTAssertEqual(Action.proposals("Please star it and archive this thread and mark this as read.", thread: thread),
                       [.star, .archive, .read])
        for text in ["Don’t star it.", "Never archive this", "Delete everything", "trash this thread",
                     "Could you explain how to star this?", "Do not archive it and mark this read"] {
            XCTAssertTrue(Action.proposals(text, thread: thread).isEmpty, text)
        }
        var done = thread
        done.labels = ["STARRED"]
        XCTAssertTrue(Action.proposals("Star it and archive it and mark it read", thread: done).isEmpty)
    }

    @MainActor
    func testArchiveMovesSelectionAndUndoTargetsOnlyOriginalThread() async throws {
        let desk = Desk(state: sample())
        let key = try XCTUnwrap(desk.selected)
        desk.select(key)
        await desk.perform(Change(key: key, action: .archive, add: false))
        XCTAssertFalse(desk.reading)
        XCTAssertNotEqual(desk.selected, key)
        XCTAssertFalse(desk.visible.contains { $0.id == key })
        let inverse = try XCTUnwrap(desk.undo)
        desk.step(1)
        let secondKey = desk.selected
        await desk.perform(inverse)
        XCTAssertEqual(desk.selected, secondKey)
        XCTAssertTrue(desk.visible.contains { $0.id == key })
        await desk.toggle(.trash, key: key)
        XCTAssertFalse(desk.visible.contains { $0.id == key })
        desk.openFolder(.trash, account: SampleMail.work)
        XCTAssertEqual(desk.visible.map(\.id), [key])
        await desk.toggle(.trash, key: key)
        XCTAssertTrue(desk.visible.isEmpty)
    }

    @MainActor
    func testRejectedRemoteMutationNeverLeavesPhantomStarOrUndo() async throws {
        let wire = DeskWire(["threads/demo-0/modify": [(403, "denied"), (200, "{}"), (200, "{}")]])
        let desk = Desk(state: remoteState(), client: wire.client)
        let key = try XCTUnwrap(desk.selected)
        await desk.toggle(.star, key: key)
        XCTAssertFalse(try XCTUnwrap(desk.thread).starred)
        XCTAssertNil(desk.undo)
        XCTAssertTrue(desk.accountWork.isEmpty)
        await desk.toggle(.star, key: key)
        XCTAssertTrue(try XCTUnwrap(desk.thread).starred)
        let undo = try XCTUnwrap(desk.undo)
        await desk.perform(undo)
        XCTAssertFalse(try XCTUnwrap(desk.thread).starred)
        let calls = await wire.paths
        XCTAssertEqual(calls, Array(repeating: "threads/demo-0/modify", count: 3))
    }

    @MainActor
    func testSearchAndReadFilterKeepScopeAndExcludeSpamAndTrash() async throws {
        var state = sample()
        state.threads[2].labels.insert("SPAM")
        state.threads[3].labels.insert("TRASH")
        let desk = Desk(state: state)
        desk.openFolder(.inbox, account: SampleMail.work)
        desk.unreadOnly = true
        XCTAssertEqual(desk.visible.map(\.gmailID), ["demo-5", "demo-7"])
        desk.search("  THURSDAY ")
        XCTAssertEqual(desk.visible.map(\.gmailID), ["demo-0"])
        desk.search("trail")
        XCTAssertEqual(desk.visible.map(\.gmailID), ["demo-5"])
        desk.search("Jamie")
        XCTAssertFalse(desk.visible.contains { $0.labels.contains("SPAM") || $0.labels.contains("TRASH") })
        XCTAssertTrue(desk.visible.allSatisfy { $0.account == SampleMail.work })
        desk.step(-5)
        XCTAssertEqual(desk.visible.first?.id, desk.selected)
        desk.step(100)
        XCTAssertEqual(desk.visible.last?.id, desk.selected)
    }

    func testSnapshotMergeBoundsHistoryAndProtectsPinnedAndDraftedThreads() throws {
        var state = sample()
        let original = state
        state.drafts = [try MailDraft.reply(state.threads[2], account: state.accounts[0], mode: .reply)]
        let pinned = state.threads[3].id
        try state.merge(account: SampleMail.work, incoming: [original.threads[0]], removed: [],
                        cursor: "900", reset: true, pinned: pinned, limit: 1)
        XCTAssertEqual(state.threads.filter { $0.account == SampleMail.work }.map(\.gmailID), ["demo-0", "demo-2", "demo-3"])
        XCTAssertEqual(state.account(SampleMail.work)?.historyID, "900")
        XCTAssertEqual(state.threads.filter { $0.account == SampleMail.personal },
                       original.threads.filter { $0.account == SampleMail.personal })
        let safe = state
        XCTAssertThrowsError(try state.merge(account: SampleMail.work, incoming: [original.threads[1]],
                                             removed: ["demo-0"], cursor: "bad", reset: true))
        XCTAssertEqual(state, safe)
        try state.merge(account: SampleMail.work, incoming: [], removed: ["demo-2"], cursor: "901", reset: false)
        XCTAssertNil(state.thread(original.threads[2].id))
        XCTAssertEqual(state.drafts.count, 1)
        XCTAssertThrowsError(try state.drafts[0].validate(in: state))
    }

    @MainActor
    func testHistoryChangeCancelsGenerationAndPreservesHumanText() async throws {
        let wire = DeskWire([
            "settings/sendAs": [(200, DeskWire.aliases)],
            "history": [(200, #"{"historyId":"19","history":[{"messages":[{"id":"m2","threadId":"demo-0"}]}]}"#)],
            "threads/demo-0": [(200, DeskWire.conversation(messageID: "m2"))]
        ])
        let desk = Desk(state: remoteState(), client: wire.client)
        desk.start()
        desk.edit { $0.body = "Preserve this" }
        let reviewed = try XCTUnwrap(desk.draft)
        let ticket = try desk.beginDrafting()
        await desk.sync()
        XCTAssertNil(desk.ticket)
        XCTAssertEqual(desk.thread?.latest?.id, "m2")
        XCTAssertEqual(desk.owner?.historyID, "19")
        XCTAssertTrue(try XCTUnwrap(desk.owner).identities.contains("team@studio.example"))
        XCTAssertEqual(desk.message, MailIssue.changed.localizedDescription)
        XCTAssertThrowsError(try desk.accept(ticket, instruction: "x", body: "Wrong context"))
        await desk.sendReviewed(reviewed)
        XCTAssertEqual(desk.draft?.body, "Preserve this")
        XCTAssertFalse(desk.locked)
        XCTAssertTrue(desk.accountWork.isEmpty)
        let paths = await wire.paths
        XCTAssertEqual(paths, ["settings/sendAs", "history", "threads/demo-0"])
    }

    @MainActor
    func testFailedHistoryPageDoesNotAdvanceCursorOrReplaceCachedThreads() async throws {
        let wire = DeskWire([
            "settings/sendAs": [(200, DeskWire.aliases)],
            "history": [(200, #"{"historyId":"91","nextPageToken":"more","history":[]}"#), (503, "")]
        ])
        let original = remoteState()
        let desk = Desk(state: original, client: wire.client)
        await desk.sync()
        XCTAssertEqual(desk.state, original)
        XCTAssertTrue(desk.accountWork.isEmpty)
        XCTAssertNil(desk.lastSync)
        XCTAssertNotNil(desk.message)
    }

    @MainActor
    func testNoStoreOrConcurrentMailboxOperationBlocksSendBeforeNetwork() async throws {
        let wire = DeskWire()
        let desk = Desk(state: remoteState(), client: wire.client)
        desk.start()
        desk.edit { $0.body = "Test" }
        let approved = try XCTUnwrap(desk.draft)
        desk.accountWork.insert(SampleMail.work)
        await desk.sendReviewed(approved)
        XCTAssertEqual(desk.draft, approved)
        desk.accountWork.removeAll()
        await desk.sendReviewed(approved)
        XCTAssertFalse(desk.locked)
        XCTAssertEqual(desk.draft, approved)
        let calls = await wire.paths
        XCTAssertTrue(calls.isEmpty)
    }

    @MainActor
    func testPreflightDetectsServerSideChangesBeforePost() async throws {
        let url = try database()
        let wire = DeskWire([
            "settings/sendAs": [(200, DeskWire.aliases)],
            "threads/demo-0": [(200, DeskWire.conversation(messageID: "unexpected"))]
        ])
        let desk = Desk(state: remoteState(), store: try MailStore(url: url), client: wire.client)
        desk.start()
        desk.edit { $0.body = "Original" }
        let approved = try XCTUnwrap(desk.draft)
        await desk.sendReviewed(approved)
        XCTAssertEqual(desk.draft, approved)
        XCTAssertFalse(desk.locked)
        try await desk.saveNow()
        let after = try MailStore(url: url).load()
        XCTAssertEqual(after.drafts.first, approved)
        let paths = await wire.paths
        XCTAssertEqual(paths, ["settings/sendAs", "threads/demo-0"])
    }

    @MainActor
    func testUncertainSendSurvivesRestartAndOnlyReconcilesByReadingSent() async throws {
        let url = try database()
        let wire = DeskWire([
            "settings/sendAs": [(200, DeskWire.aliases)],
            "threads/demo-0": [(200, DeskWire.conversation())],
            "messages/send": [(503, "")],
            "messages": [(200, "{}"), (200, #"{"messages":[{"id":"found"}]}"#)]
        ], database: url)
        let desk = Desk(state: remoteState(), store: try MailStore(url: url), client: wire.client)
        desk.start()
        desk.edit { $0.body = "Only once" }
        let approved = try XCTUnwrap(desk.draft)
        await desk.sendReviewed(approved)
        XCTAssertTrue(desk.locked)
        XCTAssertFalse(desk.sending)
        let durable = await wire.pendingAtSend
        var expected = approved
        expected.deliveryPending = true
        XCTAssertEqual(durable, expected)
        desk.edit { $0.body = "Must not change" }
        desk.discard()
        XCTAssertEqual(desk.draft, expected)
        XCTAssertThrowsError(try desk.beginDrafting())
        await desk.sendReviewed(approved)
        await desk.sendReviewed(expected)

        let store = try MailStore(url: url)
        let restored = Desk(state: try store.load(), store: store, client: wire.client)
        restored.select(try XCTUnwrap(expected.key))
        XCTAssertTrue(restored.locked)
        await restored.reconcile()
        XCTAssertEqual(restored.draft, expected)
        XCTAssertTrue(restored.locked)
        await restored.reconcile()
        XCTAssertNil(restored.draft)
        XCTAssertFalse(restored.locked)
        try await restored.saveNow()
        XCTAssertTrue(try MailStore(url: url).load().drafts.isEmpty)
        let calls = await wire.paths
        XCTAssertEqual(calls, ["settings/sendAs", "threads/demo-0", "messages/send", "messages", "messages"])
    }

    @MainActor
    func testConfirmedSendRetiresDraftAndReplayedConfirmationCannotPostAgain() async throws {
        let url = try database()
        let wire = DeskWire([
            "settings/sendAs": [(200, DeskWire.aliases)],
            "messages/send": [(200, #"{"id":"server-confirmation"}"#)]
        ], database: url)
        let desk = Desk(state: remoteState(), store: try MailStore(url: url), client: wire.client)
        desk.compose(desk.state.accounts[0])
        desk.edit {
            $0.subject = "Test"
            $0.body = "Manual send"
            $0.to = ["first@example.org"]
        }
        let reviewed = try XCTUnwrap(desk.draft)
        await desk.sendReviewed(reviewed)
        let pending = await wire.pendingAtSend
        XCTAssertEqual(pending?.id, reviewed.id)
        XCTAssertEqual(pending?.deliveryPending, true)
        XCTAssertTrue(desk.state.drafts.isEmpty)
        await desk.sendReviewed(reviewed)
        try await desk.saveNow()
        XCTAssertTrue(try MailStore(url: url).load().drafts.isEmpty)
        let calls = await wire.paths
        XCTAssertEqual(calls, ["settings/sendAs", "messages/send"])
    }

    @MainActor
    func testSubjectOrRFCIDChangeInvalidatesTicketEvenWithSameGmailMessageID() async throws {
        let desk = Desk(state: sample())
        let ticket = try desk.beginDrafting()
        let source = try XCTUnwrap(desk.thread)
        var altered = source
        altered.subject = "Changed the subject"
        try desk.state.merge(account: source.account, incoming: [altered], removed: [], cursor: "7", reset: false)
        XCTAssertThrowsError(try desk.accept(ticket, instruction: "Star it", body: "Incorrect"))
        altered = source
        altered.messages[0].messageID = "<different@studio.example>"
        try desk.state.merge(account: source.account, incoming: [altered], removed: [], cursor: "8", reset: false)
        XCTAssertThrowsError(try desk.accept(ticket, instruction: "Star it", body: "Incorrect"))
        XCTAssertTrue(desk.proposal.isEmpty)
        XCTAssertEqual(desk.draft?.body, "")
    }

    @MainActor
    func testDatabaseConflictStopsDeliveryWithoutRequestingCredentials() async throws {
        let url = try database()
        let original = remoteState()
        let store = try MailStore(url: url)
        try store.save(original)
        let other = try MailStore(url: url)
        var external = try other.load()
        external.accounts[0].historyID = "900"
        try other.save(external)
        let desk = Desk(state: original, store: store) { _ in
            XCTFail("A failed durability check must stop before creating a Gmail client")
            throw MailIssue.cancelled
        }
        desk.start()
        desk.edit { $0.body = "Unsent" }
        let reviewed = try XCTUnwrap(desk.draft)
        await desk.sendReviewed(reviewed)
        XCTAssertFalse(desk.locked)
        XCTAssertEqual(desk.draft, reviewed)
        XCTAssertNotNil(desk.diskProblem)
        XCTAssertEqual(try other.load(), external)
    }

    @MainActor
    func testDoubleConfirmationAndNavigationCannotChangeInFlightSend() async throws {
        let url = try database()
        let wire = DeskWire([
            "settings/sendAs": [(200, DeskWire.aliases)],
            "threads/demo-0": [(200, DeskWire.conversation())],
            "messages/send": [(200, #"{"id":"confirmed"}"#)]
        ], database: url)
        let checkpoint = DeskCheckpoint()
        let desk = Desk(state: remoteState(), store: try MailStore(url: url)) { email in
            await checkpoint.enter()
            return try wire.client(email)
        }
        desk.start()
        desk.edit { $0.body = "Reviewed text" }
        let reviewed = try XCTUnwrap(desk.draft)
        checkpoint.operation = { [weak desk] in
            guard let desk else { XCTFail("Desk released"); return }
            XCTAssertTrue(desk.sending && desk.locked)
            desk.edit { $0.to = ["unreviewed@example.org"] }
            desk.discard()
            desk.step(1)
            desk.openFolder(.all, account: SampleMail.personal)
            desk.forget(SampleMail.work)
            XCTAssertEqual(desk.selected, reviewed.key)
            XCTAssertEqual(desk.draft?.to, reviewed.to)
            XCTAssertEqual(desk.owner?.id, SampleMail.work)
            await desk.sendReviewed(reviewed)
        }
        await desk.sendReviewed(reviewed)
        XCTAssertEqual(checkpoint.entries, 1)
        XCTAssertFalse(desk.locked)
        XCTAssertTrue(desk.accountWork.isEmpty)
        XCTAssertTrue(desk.state.drafts.isEmpty)
        let calls = await wire.paths
        XCTAssertEqual(calls.filter { $0 == "messages/send" }.count, 1)
        try await desk.saveNow()
    }

    @MainActor
    func testLateServerSearchDoesNotReplaceAnotherAccountsList() async throws {
        let wire = DeskWire([
            "threads": [(200, #"{"threads":[{"id":"demo-0"}]}"#)],
            "threads/demo-0": [(200, DeskWire.conversation(messageID: "from-old-search"))]
        ])
        let checkpoint = DeskCheckpoint()
        let original = remoteState()
        let desk = Desk(state: original) { email in
            await checkpoint.enter()
            return try wire.client(email)
        }
        desk.openFolder(.inbox, account: SampleMail.work)
        desk.search("Sarah")
        checkpoint.operation = { [weak desk] in
            desk?.openFolder(.inbox, account: SampleMail.personal)
        }
        await desk.searchGmail()
        XCTAssertEqual(checkpoint.entries, 1)
        XCTAssertEqual(desk.scope, SampleMail.personal)
        XCTAssertEqual(desk.thread?.account, SampleMail.personal)
        XCTAssertNil(desk.searchResults)
        XCTAssertTrue(desk.accountWork.isEmpty)
        XCTAssertEqual(desk.state, original)
    }

    @MainActor
    func testRemoteSearchResultsTrackLabelChangesAndClearOnNewQuery() async throws {
        let wire = DeskWire([
            "threads": [(200, #"{"threads":[{"id":"demo-0"}]}"#)],
            "threads/demo-0": [(200, DeskWire.conversation())],
            "threads/demo-0/modify": [(200, "{}")]
        ])
        let desk = Desk(state: remoteState(), client: wire.client)
        desk.search("from:sarah@studio.example")
        await desk.searchGmail()
        XCTAssertEqual(desk.visible.map(\.gmailID), ["demo-0"])
        let key = try XCTUnwrap(desk.selected)
        await desk.toggle(.star, key: key)
        XCTAssertTrue(try XCTUnwrap(desk.visible.first).starred)
        XCTAssertTrue(try XCTUnwrap(desk.state.thread(key)).starred)
        desk.search("Theo")
        XCTAssertNil(desk.searchResults)
        XCTAssertEqual(desk.visible.map(\.gmailID), ["demo-1"])
    }

    @MainActor
    func testUnifiedSyncSkipsBusyAccountAndRespectsActiveMailboxLock() async throws {
        let wire = DeskWire([
            "settings/sendAs": [(200, DeskWire.aliases)],
            "history": [(200, #"{"historyId":"18","history":[]}"#)]
        ])
        var state = remoteState()
        state.accounts[1].demo = false
        state.accounts[1].historyID = "9"
        let checkpoint = DeskCheckpoint()
        let desk = Desk(state: state) { email in
            await checkpoint.enter()
            return try wire.client(email)
        }
        desk.accountWork.insert(SampleMail.personal)
        checkpoint.operation = { [weak desk] in
            desk?.forget(SampleMail.work)
            await desk?.sync()
        }
        await desk.sync()
        XCTAssertEqual(checkpoint.entries, 1)
        XCTAssertEqual(desk.state.account(SampleMail.work)?.historyID, "18")
        XCTAssertEqual(desk.state.account(SampleMail.personal)?.historyID, "9")
        XCTAssertEqual(desk.accountWork, [SampleMail.personal])
        let calls = await wire.paths
        XCTAssertEqual(calls, ["settings/sendAs", "history"])
    }
}

/// Reenters the main actor precisely when the injected client is requested.
/// No sleeps, polling or real credential prompts are needed to create a race.
@MainActor
private final class DeskCheckpoint {
    var operation: (@MainActor () async -> Void)?
    private(set) var entries = 0

    func enter() async {
        entries += 1
        let work = operation
        operation = nil
        await work?()
    }
}
