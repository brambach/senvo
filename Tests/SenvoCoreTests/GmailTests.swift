import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SenvoCore

// Every request is handled by an in-memory actor. This suite is safe offline.
private actor GmailStub {
    enum Failure: Error { case unexpected, disconnected }
    private var responses: [String: [(Int, String)]]
    private(set) var calls: [URLRequest] = []
    private(set) var rejections = 0
    func reject() { rejections += 1 }

    init(_ responses: [String: [(Int, String)]]) { self.responses = responses }

    func exchange(_ r: URLRequest) throws -> (Data, Int) {
        calls.append(r)
        let prefix = "/gmail/v1/users/user@example.org/"
        guard let url = r.url, url.scheme == "https", url.host == "gmail.googleapis.com",
              url.path.hasPrefix(prefix), r.value(forHTTPHeaderField: "Authorization") == "Bearer fictional"
        else { throw Failure.unexpected }
        let path = String(url.path.dropFirst(prefix.count))
        guard let response = responses[path]?.first else { throw Failure.unexpected }
        responses[path]?.removeFirst()
        if response.0 < 0 { throw Failure.disconnected }
        return (Data(response.1.utf8), response.0)
    }

    nonisolated var api: GmailClient {
        GmailClient(accessToken: "fictional", email: "user@example.org", transport: { try await self.exchange($0) })
    }
}

final class GmailTests: XCTestCase {
    private let aliases = """
    {"sendAs":[
      {"sendAsEmail":"user@example.org","isPrimary":true},
      {"sendAsEmail":"other@example.org","verificationStatus":"pending"},
      {"sendAsEmail":"team@example.org","verificationStatus":"accepted"}
    ]}
    """
    private let source = """
    {"id":"t1","messages":[
      {"id":"m1","threadId":"t1","internalDate":"1000","labelIds":["INBOX","UNREAD"],"payload":{
        "mimeType":"multipart/mixed","headers":[
          {"name":"from","value":"=?utf-8?Q?Ren=C3=A9_West?= <rene@example.org>"},
          {"name":"tO","value":"Team <team@example.org>, \\"Baker, C.\\" <chris@example.org>"},
          {"name":"reply-to","value":"List <list@example.org>"},
          {"name":"CC","value":"user@example.org"},
          {"name":"subject","value":"=?UTF-8?B?SGk=?="},
          {"name":"message-id","value":"<parent@example.org>"},
          {"name":"references","value":"<old@example.org> <second@example.org>"}],
        "parts":[
          {"mimeType":"multipart/alternative","parts":[
            {"mimeType":"text/html","body":{"data":"PGI-SFRNTDwvYj4"}},
            {"mimeType":"text/plain","body":{"data":"SGVsbG8"}}]},
          {"filename":"../total.pdf","mimeType":"application/pdf","body":{"size":4,"attachmentId":"a1"}},
          {"partId":"3","filename":"note.txt","mimeType":"text/plain","body":{"size":3,"data":"YWJj"}}
        ]
      }}]}
    """
    private var draft: MailDraft {
        MailDraft(account: "user@example.org", from: "team@example.org", to: ["list@example.org"],
                  cc: ["chris@example.org"], subject: "Hi", body: "Sounds good.\nThank you!", threadID: "t1",
                  inReplyTo: "<parent@example.org>", references: ["<old@example.org>", "<parent@example.org>"],
                  parentID: "m1")
    }
    private func query(_ request: URLRequest, _ key: String) -> String? {
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            .flatMap { $0.first { $0.name == key }?.value }
    }

    func testUnauthorizedEvictsThatClientTokenAndNeverReplaysRequest() async throws {
        let stub = GmailStub(["history": [(401, ""), (403, "")]])
        var api = stub.api
        api.onUnauthorized = { await stub.reject() }
        do { _ = try await api.sync(historyID: "2"); XCTFail("Expected rejected credentials") }
        catch { XCTAssertEqual(error as? GmailError, .unauthorized) }
        let first = await stub.calls
        XCTAssertEqual(first.count, 1)
        do { _ = try await api.sync(historyID: "2"); XCTFail("Expected forbidden scope") }
        catch { XCTAssertEqual(error as? GmailError, .http(403)) }
        let rejections = await stub.rejections
        XCTAssertEqual(rejections, 1)
    }

    func testThreadMultipartAlternativeAndAttachments() async throws {
        let stub = GmailStub(["threads/t1": [(200, source)], "messages/m1/attachments/a1": [(200, #"{"size":4,"data":"YWJjZA"}"#)]])
        let t = try await stub.api.thread("t1")
        let msg = try XCTUnwrap(t.latest)
        XCTAssertEqual(t.account, "user@example.org")
        XCTAssertEqual(t.gmailID, "t1")
        XCTAssertEqual(t.subject, "Hi")
        XCTAssertTrue(t.isUnread)
        XCTAssertEqual(msg.body, "Hello")
        XCTAssertEqual(msg.name, "René West")
        XCTAssertEqual(msg.date, Date(timeIntervalSince1970: 1))
        XCTAssertEqual(msg.sender, "rene@example.org")
        XCTAssertEqual(msg.to, ["team@example.org","chris@example.org"])
        XCTAssertEqual(msg.cc, ["user@example.org"])
        XCTAssertEqual(msg.replyTo, "list@example.org")
        XCTAssertEqual(msg.messageID, "<parent@example.org>")
        XCTAssertEqual(msg.references, ["<old@example.org>", "<second@example.org>"])
        XCTAssertEqual(msg.attachments.map(\.filename), ["total.pdf", "note.txt"])
        XCTAssertNil(msg.attachments.first?.data)
        XCTAssertEqual(msg.attachments.last?.data, Data("abc".utf8))
        let bytes = try await stub.api.attachment(messageID: "m1", id: "a1")
        XCTAssertEqual(bytes, Data("abcd".utf8))
    }

    func testExpiredHistoryRebuildsAtPreListCursor() async throws {
        let stub = GmailStub([
            "history": [(404, "")], "profile": [(200, #"{"emailAddress":"user@example.org","historyId":"530"}"#)],
            "threads": [(200, #"{"threads":[{"id":"t1"}],"nextPageToken":"p+"}"#),
                        (200, #"{"threads":[{"id":"t1"},{"id":"t2"}]}"#)],
            "threads/t1": [(200, source)], "threads/t2": [(404, "")]
        ])
        let change = try await stub.api.sync(historyID: "4")
        XCTAssertTrue(change.reset)
        XCTAssertEqual(change.historyID, "530")
        XCTAssertEqual(change.threads.map(\.gmailID), ["t1"])
        let requests = await stub.calls
        XCTAssertEqual(requests.count, 6)
        XCTAssertEqual(requests[1].url?.lastPathComponent, "profile")
        XCTAssertEqual(query(requests[2], "q"), "in:inbox")
        XCTAssertEqual(query(requests[3], "pageToken"), "p+")
        XCTAssertTrue(requests[3].url?.absoluteString.contains("p%2B") == true)
    }

    func testHistoryPagesDedupeAndResolveDeletedThread() async throws {
        let stub = GmailStub([
            "history": [
                (200, #"{"historyId":"8","nextPageToken":"two","history":[{"messages":[{"id":"m1","threadId":"t1"}]}]}"#),
                (200, #"{"historyId":"9","history":[{"labelsAdded":[{"message":{"id":"m1","threadId":"t1"}}],"messagesDeleted":[{"message":{"id":"m2","threadId":"t2"}}]}]}"#)],
            "threads/t1": [(200, source)], "threads/t2": [(404,"")]
        ])
        let change = try await stub.api.sync(historyID: "2")
        XCTAssertFalse(change.reset)
        XCTAssertEqual(change.historyID, "9")
        XCTAssertEqual(change.threads.map(\.gmailID), ["t1"])
        XCTAssertEqual(change.deletedIDs, ["t2"])
        let requests = await stub.calls
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(query(requests[1], "startHistoryId"), "2")
        XCTAssertEqual(query(requests[1], "pageToken"), "two")
    }

    func testHistoryFailureDoesNotReturnPartialDelta() async throws {
        let stub = GmailStub(["history": [(200, #"{"historyId":"9","history":[{"messages":[{"id":"m","threadId":"t1"}]}]}"#)],
                              "threads/t1": [(429, "sensitive provider payload")]])
        do { _ = try await stub.api.sync(historyID: "3"); XCTFail("Partial result returned") }
        catch { XCTAssertEqual(error as? GmailError, .http(429))
            XCTAssertFalse(error.localizedDescription.contains("sensitive")) }
    }

    func testHistoryFailsClosedOnPaginationLoop() async throws {
        let samePage = (200, #"{"historyId":"4","nextPageToken":"same"}"#)
        let stub = GmailStub(["history": [samePage, samePage]])
        do { _ = try await stub.api.sync(historyID: "3"); XCTFail("Loop went undetected") }
        catch { XCTAssertEqual(error as? GmailError, .pageLoop) }
    }

    func testVerifiedAliasesOnly() async throws {
        let stub = GmailStub(["settings/sendAs": [(200, aliases)]])
        let list = try await stub.api.aliases()
        XCTAssertEqual(list, ["user@example.org", "team@example.org"])
    }

    func testWrongAccountOrUnverifiedFromNeverPosts() async throws {
        let stub = GmailStub(["settings/sendAs": [(200, aliases)]])
        var other = draft
        other.from = "other@example.org"
        var wrong = draft
        wrong.account = "other@example.org"
        for message in [wrong, other] {
            do { _ = try await stub.api.send(message); XCTFail("Wrong identity accepted") }
            catch { XCTAssertEqual(error as? GmailError, .wrongAccount) }
        }
        let requests = await stub.calls
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.httpMethod, "GET")
    }

    func testSendHeadersAndEnvelope() async throws {
        let stub = GmailStub(["settings/sendAs": [(200, aliases)], "threads/t1": [(200, source)],
                              "messages/send": [(200, #"{"id":"sent1","threadId":"t1"}"#)]])
        let value = draft
        let sent = try await stub.api.send(value)
        XCTAssertEqual(sent, "sent1")
        let calls = await stub.calls
        let post = try XCTUnwrap(calls.last)
        XCTAssertEqual(post.httpMethod, "POST")
        let raw = try JSONDecoder().decode([String:String].self, from: XCTUnwrap(post.httpBody))
        XCTAssertEqual(raw["threadId"], "t1")
        let bytes = try XCTUnwrap(raw["raw"].flatMap(GmailMIME.decode))
        let rfc = String(decoding: bytes, as: UTF8.self)
        XCTAssertTrue(rfc.contains("From: team@example.org\r\nTo: list@example.org\r\nCc: chris@example.org"))
        XCTAssertTrue(rfc.contains("Subject: Hi\r\n"))
        XCTAssertTrue(rfc.contains("Message-ID: \(GmailClient.messageID(for: value))\r\n"))
        XCTAssertTrue(rfc.contains("In-Reply-To: <parent@example.org>\r\n"))
        XCTAssertTrue(rfc.contains("References: <old@example.org>\r\n <parent@example.org>\r\n"))
        XCTAssertTrue(rfc.contains(Data("Sounds good.\r\nThank you!".utf8).base64EncodedString()))
    }

    func testReplyRejectsNewParentEvenWithSameRFCID() async throws {
        let stub = GmailStub(["settings/sendAs": [(200, aliases)], "threads/t1": [(200, source)]])
        var message = draft
        message.parentID = "older"
        do { _ = try await stub.api.send(message); XCTFail("Stale reply accepted") }
        catch { XCTAssertEqual(error as? GmailError, .staleDraft) }
        let calls = await stub.calls
        XCTAssertFalse(calls.contains { $0.httpMethod == "POST" })
    }

    func testAmbiguousDeliveryIsNotRetriedAndReconcilesByStableIdentifier() async throws {
        for status in [-1, 200, 503, 408] {
            let stub = GmailStub(["settings/sendAs": [(200, aliases)], "threads/t1": [(200, source)],
                                  "messages/send": [(status, "")], "messages": [(200, #"{"messages":[{"id":"sent"}]}"#)]])
            let value = draft
            do { _ = try await stub.api.send(value); XCTFail("Unconfirmed delivery accepted") }
            catch { XCTAssertEqual(error as? GmailError, .sendUncertain) }
            let match = try await stub.api.sentID(for: value)
            XCTAssertEqual(match, "sent")
            let calls = await stub.calls
            XCTAssertEqual(calls.filter { $0.httpMethod == "POST" }.count, 1)
            let id = GmailClient.messageID(for: value).dropFirst().dropLast()
            XCTAssertEqual(query(try XCTUnwrap(calls.last), "q"), "in:sent rfc822msgid:\(id)")
        }
    }

    func testRejectsHeaderAndPathInjection() async throws {
        for field in [\MailDraft.from, \MailDraft.subject, \MailDraft.account] {
            var message = draft
            message[keyPath: field] += "\r\nBcc: unwanted@example.org"
            let stub = GmailStub([:])
            do { _ = try await stub.api.send(message); XCTFail("Header injection accepted") }
            catch { XCTAssertTrue(error is GmailError) }
            let calls = await stub.calls
            XCTAssertTrue(calls.isEmpty)
        }
        var message = draft
        message.to = ["a@example.org,b@example.org"]
        XCTAssertThrowsError(try GmailMIME.write(message))
        message = draft
        message.inReplyTo = "<message@example.org>\nCc: x@example.org"
        XCTAssertThrowsError(try GmailMIME.write(message))
        message = draft
        message.references.append("<evil@example.org>\n")
        XCTAssertThrowsError(try GmailMIME.write(message))
        let stub = GmailStub([:])
        do { _ = try await stub.api.thread("../profile"); XCTFail("Path traversal allowed") }
        catch { XCTAssertEqual(error as? GmailError, .invalidMessage) }
    }

    func testUnicodeHeadersHTMLAndBinaryEncoding() throws {
        let original = String(repeating: "Feliz día 👩🏽‍💻 " , count: 12)
        var message = draft
        message.subject = original
        message.attachments = [.init(id: "a", messageID: "", filename: "résumé\r\nBcc: injected.txt",
                                     mimeType: "text/plain\nX-Injected: yes", size: 3, data: Data([255,0,255]))]
        let text = String(decoding: try GmailMIME.write(message), as: UTF8.self)
        let afterSubject = try XCTUnwrap(text.components(separatedBy: "Subject: ").last)
        let encoded = try XCTUnwrap(afterSubject.components(separatedBy: "\r\nMIME-Version:").first)
        XCTAssertEqual(GmailMIME.decodeWords(encoded), original)
        XCTAssertTrue(text.contains("application/octet-stream"))
        XCTAssertFalse(text.contains("\nBcc:"))
        XCTAssertFalse(text.contains("X-Injected:"))
        XCTAssertTrue(text.contains("/wD/"))
        XCTAssertEqual(GmailMIME.plainText("<head><style>bad</style></head><p>Hello &amp; bye<br>here.</p><script>bad</script>"), "Hello & bye\nhere.")
        let allBytes = Data((0...255).map(UInt8.init))
        XCTAssertEqual(GmailMIME.decode(GmailMIME.encode(allBytes)), allBytes)
    }

    func testModifyTrashAndRestore() async throws {
        let stub = GmailStub(["threads/t1/modify": [(200, "{}")], "threads/t1/trash": [(200, "{}")],
                              "threads/t1/untrash": [(200, "{}")]])
        try await stub.api.modify("t1", add: ["STARRED"], remove: ["UNREAD"])
        try await stub.api.trash("t1", trashed: true)
        try await stub.api.trash("t1", trashed: false)
        let calls = await stub.calls
        XCTAssertEqual(calls.map(\.httpMethod), ["POST","POST","POST"])
        let changes = try JSONDecoder().decode([String:[String]].self, from: XCTUnwrap(calls.first?.httpBody))
        XCTAssertEqual(changes, ["addLabelIds":["STARRED"],"removeLabelIds":["UNREAD"]])
    }

    func testMissingMessagesAndAuthErrorsAreDistinct() async throws {
        let stub = GmailStub(["history": [(401, "")], "threads/t1": [(200, #"{"id":"t1","messages":[]}"#)]])
        do { _ = try await stub.api.sync(historyID: "1"); XCTFail("Unexpected sync") }
        catch { XCTAssertEqual(error as? GmailError, .unauthorized) }
        do { _ = try await stub.api.thread("t1"); XCTFail("An empty conversation should not be cached") }
        catch { XCTAssertEqual(error as? GmailError, .invalidResponse) }
        let calls = await stub.calls
        XCTAssertEqual(calls.count, 2)
    }

    func testTrashSearchExplicitAndBounded() async throws {
        let stub = GmailStub(["threads": [(200, "{}"), (200, "{}")]])
        let empty = try await stub.api.search("in:trash", limit: 2)
        XCTAssertTrue(empty.isEmpty)
        _ = try await stub.api.search("from:joe+foo@example.org", limit: 10_000)
        let calls = await stub.calls
        XCTAssertEqual(query(calls[0], "includeSpamTrash"), "true")
        XCTAssertNil(query(calls[1], "includeSpamTrash"))
        XCTAssertEqual(query(calls[1], "q"), "from:joe+foo@example.org")
        XCTAssertEqual(query(calls[1], "maxResults"), "200")
    }

    func testIdleHistoryNeedsNoThreadFetch() async throws {
        let stub = GmailStub(["history": [(200, #"{"historyId":"999"}"#)]])
        let delta = try await stub.api.sync(historyID: "998")
        XCTAssertEqual(delta.historyID, "999")
        XCTAssertFalse(delta.reset)
        XCTAssertTrue(delta.threads.isEmpty)
        let calls = await stub.calls
        XCTAssertEqual(calls.count, 1)
    }

    func testNewMessageWithNoReplyHeadersOrThreadID() async throws {
        let stub = GmailStub(["settings/sendAs": [(200, aliases)], "messages/send": [(200, #"{"id":"new"}"#)]])
        let compose = MailDraft(account: "user@example.org", from: "user@example.org",
                                to: ["hi+there@example.net"], subject: "Welcome", body: "Hi")
        _ = try await stub.api.send(compose)
        let calls = await stub.calls
        XCTAssertEqual(calls.count, 2)
        let body = try XCTUnwrap(calls.last?.httpBody)
        let json = try JSONDecoder().decode([String:String].self, from: body)
        XCTAssertNil(json["threadId"])
        let wire = String(decoding: try XCTUnwrap(json["raw"].flatMap(GmailMIME.decode)), as: UTF8.self)
        XCTAssertFalse(wire.contains("In-Reply-To:"))
        XCTAssertFalse(wire.contains("References:"))
        XCTAssertTrue(wire.contains("To: hi+there@example.net"))
    }

    func testUnsentDraftDoesNotBecomeReplyParent() async throws {
        let data = """
        {"id":"t1","messages":[
          {"id":"m","threadId":"t1","internalDate":"1000","labelIds":["INBOX"],"snippet":"A preview"},
          {"id":"d","threadId":"t1","internalDate":"2000","labelIds":["DRAFT"],"snippet":"Private unsent text"}
        ]}
        """
        let stub = GmailStub(["threads/t1": [(200, data)]])
        let t = try await stub.api.thread("t1")
        XCTAssertEqual(t.latest?.id, "m")
        XCTAssertTrue(t.latest?.body.contains("Preview only") == true)
        XCTAssertFalse(t.labels.contains("DRAFT"))
    }

    func testMalformedAttachmentAndOversizedBody() async throws {
        let stub = GmailStub(["messages/m1/attachments/a1": [(200, #"{"size":20,"data":"YQ"}"#)]])
        do {
            _ = try await stub.api.attachment(messageID: "m1", id: "a1")
            XCTFail("Truncated bytes accepted")
        } catch { XCTAssertEqual(error as? GmailError, .invalidResponse) }
        var value = draft
        value.attachments = [.init(id: "x", messageID: "y", filename: "file", mimeType: "text/plain", size: 5)]
        XCTAssertThrowsError(try GmailMIME.write(value)) { XCTAssertEqual($0 as? GmailError, .missingAttachment) }
        let veryLong = String(repeating: "x", count: 4100)
        value.subject = veryLong
        XCTAssertThrowsError(try GmailMIME.write(value)) { XCTAssertEqual($0 as? GmailError, .invalidMessage) }
    }
}
