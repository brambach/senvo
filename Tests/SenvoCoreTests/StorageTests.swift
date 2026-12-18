import Foundation
import XCTest
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
@testable import SenvoCore

final class StorageTests: XCTestCase {
    private func database() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("Senvo.sqlite")
    }

    private func fixture() -> MailState {
        let work = "work@example.test"
        let home = "home@example.test"
        var accounts = [
            MailAccount(id: work, name: "O'Connor", demo: true, aliases: ["studio@example.test"], historyID: "88"),
            MailAccount(id: home, name: "Home", demo: true, historyID: "42")
        ]
        accounts[0].style.learn(from: ["Thursday works. Could you send the agenda?"])
        let threads = [work, home].map { address in
            let message = MailMessage(id: "msg", sender: "test@example.test", name: "Test", to: [address],
                                      cc: [], replyTo: nil, date: Date(timeIntervalSince1970: 17),
                                      body: "Reply to \(address)", messageID: "<test@example.test>",
                                      references: [], attachments: [])
            return MailThread(account: address, gmailID: "same-id", subject: "こんにちは",
                              labels: ["INBOX", "UNREAD"], messages: [message])
        }
        let attachment = MailAttachment(id: "bin", messageID: "", filename: "a.bin",
                                        mimeType: "application/octet-stream", size: 3, data: Data([0, 1, 255]))
        let drafts = [
            MailDraft(id: "first", account: work, from: "studio@example.test", body: "café\n🍵",
                      threadID: "same-id", attachments: [attachment], deliveryPending: true),
            MailDraft(id: "second", account: home, from: home, body: "Home mail", threadID: "same-id")
        ]
        return MailState(accounts: accounts, threads: threads, drafts: drafts)
    }

    private func execute(_ url: URL, _ sql: String) throws {
        var db: OpaquePointer?
        let code = sqlite3_open(url.path, &db)
        defer { sqlite3_close(db) }
        guard code == SQLITE_OK else { throw MailStoreError.database(code) }
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw MailStoreError.database(result) }
    }

    func testOfflineRelaunchPreservesIdentityStyleHistoryDraftBytesAndPendingSend() throws {
        let url = database(), state = fixture()
        let store = try MailStore(url: url)
        XCTAssertEqual(try store.load(), MailState())
        try store.save(state)
        let reopened = try MailStore(url: url).load()
        XCTAssertEqual(reopened, state)
        XCTAssertNotEqual(reopened.threads.first?.id, reopened.threads.last?.id)
        XCTAssertEqual(reopened.drafts.first?.key, reopened.threads.first?.id)
        XCTAssertEqual(reopened.accounts.map(\.style.sampleCount), [1, 0])
    }

    func testIncrementalWriteAndReorderSkipUnchangedPayloads() throws {
        let url = database(), store = try MailStore(url: url)
        var state = fixture()
        try store.save(state)
        try execute(url, """
          CREATE TRIGGER unchanged BEFORE UPDATE OF payload ON threads
          BEGIN SELECT RAISE(ABORT, 'Unexpected payload rewrite'); END;
          """)
        state.threads.reverse()
        state.drafts[1].body += " Edited offline."
        state.accounts[0].historyID = "90"
        try store.save(state)
        XCTAssertEqual(try store.load(), state)
    }

    func testRemovingAccountPurgesOnlyItsRows() throws {
        let url = database(), store = try MailStore(url: url)
        var state = fixture()
        try store.save(state)
        state.accounts.removeFirst()
        state.threads.removeFirst()
        state.drafts.removeFirst()
        try store.save(state)
        XCTAssertEqual(try MailStore(url: url).load(), state)
        try store.save(MailState())
        XCTAssertEqual(try MailStore(url: url).load(), MailState())
    }

    func testRejectDuplicateIDsAndUnknownOwner() throws {
        let store = try MailStore(url: database())
        var state = fixture()
        state.threads.append(state.threads[0])
        XCTAssertThrowsError(try store.save(state))
        state = fixture()
        state.drafts[0].account = "unknown@example.test"
        XCTAssertThrowsError(try store.save(state))
        state = fixture()
        state.drafts[1].id = "first"
        XCTAssertThrowsError(try store.save(state))
        XCTAssertEqual(try store.load(), MailState())
    }

    func testDraftCannotChangeAccountsAndFailedUpdateRollsBackCursor() throws {
        let url = database(), store = try MailStore(url: url), original = fixture()
        try store.save(original)
        var invalid = original
        invalid.accounts[0].historyID = "99"
        invalid.threads[1].labels = []
        invalid.drafts[0].account = invalid.accounts[1].id
        XCTAssertThrowsError(try store.save(invalid)) {
            XCTAssertEqual($0 as? MailStoreError, .invalidRecord)
        }
        XCTAssertEqual(try MailStore(url: url).load(), original)
        var retry = original
        retry.drafts[0].body = "Recovered draft"
        try store.save(retry)
        XCTAssertEqual(try store.load(), retry)
    }

    func testStaleConnectionMustReloadBeforeReplacingDrafts() throws {
        let url = database(), first = try MailStore(url: url), second = try MailStore(url: url)
        _ = try second.load()
        let state = fixture()
        try first.save(state)
        XCTAssertThrowsError(try second.save(MailState())) {
            XCTAssertEqual($0 as? MailStoreError, .staleSnapshot)
        }
        XCTAssertEqual(try second.load(), state)
        try second.save(state)
    }

    func testNoChangesDoNotInvalidateAnotherReader() throws {
        let url = database(), first = try MailStore(url: url), second = try MailStore(url: url)
        let state = fixture()
        try first.save(state)
        var change = try second.load()
        try first.save(state)
        change.drafts[1].body = "Still current"
        try second.save(change)
        XCTAssertEqual(try first.load(), change)
    }

    func testDatabaseErrorCannotAdvanceHistoryOrLoseDraft() throws {
        let url = database(), store = try MailStore(url: url), state = fixture()
        try store.save(state)
        try execute(url, """
          CREATE TRIGGER interrupt BEFORE UPDATE ON drafts
          BEGIN SELECT RAISE(ABORT, 'Simulated failure'); END;
          """)
        var changed = state
        changed.accounts[0].historyID = "101"
        changed.drafts[0].body = "In progress"
        XCTAssertThrowsError(try store.save(changed))
        XCTAssertEqual(try store.load(), state)
        try execute(url, "DROP TRIGGER interrupt")
        try store.save(changed)
        XCTAssertEqual(try store.load(), changed)
    }

    func testMalformedIdentifiersAreRejected() throws {
        let store = try MailStore(url: database())
        let initial = fixture()
        try store.save(initial)
        var changed = initial
        changed.drafts[0].id = "first\0spoof"
        XCTAssertThrowsError(try store.save(changed))
        XCTAssertEqual(try store.load(), initial)
    }

    func testCorruptedOwnershipFailsClosed() throws {
        let url = database(), store = try MailStore(url: url)
        try store.save(fixture())
        try execute(url, "UPDATE drafts SET owner='home@example.test' WHERE id='first'")
        XCTAssertThrowsError(try store.load()) {
            XCTAssertEqual($0 as? MailStoreError, .invalidRecord)
        }
    }

    func testNewerDatabaseCannotBeOverwritten() throws {
        let url = database()
        _ = try MailStore(url: url)
        try execute(url, "PRAGMA user_version=9999")
        XCTAssertThrowsError(try MailStore(url: url)) {
            XCTAssertEqual($0 as? MailStoreError, .unsupportedSchema)
        }
    }

    func testConcurrentReadersAndWritersSeeOnlyWholeSnapshots() throws {
        let store = try MailStore(url: database()), initial = fixture()
        try store.save(initial)
        DispatchQueue.concurrentPerform(iterations: 24) { n in
            do {
                var state = initial
                state.accounts[0].historyID = String(n)
                state.drafts[0].body = "saved \(n)"
                try store.save(state)
                let loaded = try store.load()
                XCTAssertEqual(loaded.drafts[0].body, "saved " + (loaded.accounts[0].historyID ?? ""))
            } catch { XCTFail("Concurrent database operation failed: \(error)") }
        }
    }
}
