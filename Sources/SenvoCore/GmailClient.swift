import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Never forward a bearer token or a MIME body to a redirected destination.
private final class GmailNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum GmailError: LocalizedError, Equatable {
    case unauthorized, invalidAddress, invalidMessage, staleDraft, sendUncertain
    case http(Int), wrongAccount, missingAttachment, tooLarge, invalidResponse, pageLoop

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "Gmail needs you to sign in again."
        case .wrongAccount: return "Check the sending account and verified From address."
        case .invalidAddress: return "Check each email address. Use a plain address without a display name."
        case .invalidMessage: return "Review the subject, text, and reply headers before sending."
        case .staleDraft: return "The conversation changed. Review the latest message before replying."
        case .sendUncertain: return "Delivery is unconfirmed. Check Sent before trying again."
        case .missingAttachment: return "Download or reattach the missing file before sending."
        case .tooLarge: return "This message or attachment is too large for Senvo."
        case .invalidResponse: return "Gmail returned an unexpected response."
        case .pageLoop: return "Gmail could not finish the page request. Please sync again."
        case .http(403): return "Gmail denied access. Check mail permissions or your account policy."
        case .http(429): return "Gmail is rate limiting requests. Try again later."
        case .http(let code): return "Gmail request failed (HTTP \(code))."
        }
    }
}

struct GmailDelta: Sendable {
    let threads: [MailThread]
    /// Raw Gmail thread IDs, valid only for this account.
    let deletedIDs: [String]
    let historyID: String
    let reset: Bool
}

struct GmailClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    let email: String
    private let token: String
    private let transport: Transport
    var onUnauthorized: (@Sendable () async -> Void)?

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 75
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config, delegate: GmailNoRedirect(), delegateQueue: nil)
    }()

    init(accessToken: String, email: String, transport: Transport? = nil) {
        self.email = email.lowercased()
        self.token = accessToken
        self.transport = transport ?? { request in
            let (data, response) = try await GmailClient.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw GmailError.invalidResponse }
            return (data, http.statusCode)
        }
    }

    private func request(_ route: [String], query: [String: String] = [:],
                         post: Data? = nil, sending: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        guard GmailMIME.validAddress(email) else { throw GmailError.wrongAccount }
        guard !token.isEmpty, !token.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            throw GmailError.unauthorized
        }
        guard route.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." &&
            $0.utf8.allSatisfy({ (45...46).contains($0) || (48...57).contains($0) ||
                                 (65...90).contains($0) || $0 == 95 || (97...122).contains($0) }) })
        else { throw GmailError.invalidMessage }

        // Use the explicit mailbox in the path, not a token-dependent "me".
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "gmail.googleapis.com"
        parts.path = "/gmail/v1/users/" + email + "/" + route.joined(separator: "/")
        if !query.isEmpty {
            parts.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
            // Gmail treats '+' as a form separator, including plus-addressed queries.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = parts.url else { throw GmailError.invalidMessage }
        var r = URLRequest(url: url)
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let post {
            r.httpMethod = "POST"
            r.httpBody = post
            r.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, status: Int
        do {
            (data, status) = try await transport(r)
        } catch {
            if sending { throw GmailError.sendUncertain }
            throw error
        }
        if status == 401 {
            await onUnauthorized?()
            throw GmailError.unauthorized
        }
        if sending, status >= 500 || status == 408 { throw GmailError.sendUncertain }
        guard (200...299).contains(status) else { throw GmailError.http(status) }
        guard data.count <= 38_000_000 else {
            throw sending ? GmailError.sendUncertain : GmailError.tooLarge
        }
        return data
    }

    private func get<T: Decodable>(_ path: [String], _ query: [String: String] = [:]) async throws -> T {
        let data = try await request(path, query: query)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw GmailError.invalidResponse }
    }

    private struct SenderList: Decodable {
        struct Sender: Decodable {
            let sendAsEmail: String
            let verificationStatus: String?
            let isPrimary: Bool?
        }
        let sendAs: [Sender]
    }

    func aliases() async throws -> [String] {
        let records: SenderList = try await get(["settings", "sendAs"])
        guard records.sendAs.contains(where: {
            $0.isPrimary == true && $0.sendAsEmail.lowercased() == email
        }) else { throw GmailError.wrongAccount }
        var seen = Set([email]), result = [email]
        for sender in records.sendAs where sender.verificationStatus == "accepted" {
            let address = sender.sendAsEmail.lowercased()
            if GmailMIME.validAddress(address), seen.insert(address).inserted { result.append(address) }
        }
        return result
    }

    func modify(_ id: String, add: [String], remove: [String]) async throws {
        guard !add.isEmpty || !remove.isEmpty else { return }
        let body = try JSONEncoder().encode(["addLabelIds": add, "removeLabelIds": remove])
        _ = try await request(["threads", id, "modify"], post: body)
    }

    func trash(_ id: String, trashed: Bool) async throws {
        _ = try await request(["threads", id, trashed ? "trash" : "untrash"], post: Data())
    }

    func attachment(messageID: String, id: String) async throws -> Data {
        let part: GmailPart.Body = try await get(["messages", messageID, "attachments", id])
        guard let encoded = part.data, let data = GmailMIME.decode(encoded),
              part.size == nil || data.count == part.size else { throw GmailError.invalidResponse }
        return data
    }

    func thread(_ id: String) async throws -> MailThread {
        let wire: GmailWireThread = try await get(["threads", id], ["format": "full"])
        guard wire.id == id else { throw GmailError.invalidResponse }
        return try wire.model(account: email)
    }

    private struct Profile: Decodable {
        let emailAddress: String
        let historyId: String
    }
    private struct Ref: Decodable {
        let id: String
        let threadId: String?
    }
    private struct Page: Decodable {
        let threads: [Ref]?
        let messages: [Ref]?
        let nextPageToken: String?
    }
    private struct Changes: Decodable {
        struct Event: Decodable {
            struct Change: Decodable { let message: Ref }
            let messages: [Ref]?
            let messagesAdded: [Change]?
            let messagesDeleted: [Change]?
            let labelsAdded: [Change]?
            let labelsRemoved: [Change]?
            var all: [Ref] {
                var result = messages ?? []
                for items in [messagesAdded, messagesDeleted, labelsAdded, labelsRemoved] {
                    if let items { result.append(contentsOf: items.map(\.message)) }
                }
                return result
            }
        }
        let history: [Event]?
        let historyId: String
        let nextPageToken: String?
    }

    /// The caller commits the cursor and mail atomically after all pages succeed.
    /// A fresh bounded snapshot is preferable to replaying an unbounded change log.
    func sync(historyID: String?, limit: Int = 40) async throws -> GmailDelta {
        let capacity = min(200, max(1, limit))
        if let historyID, !historyID.isEmpty {
            var ids = Set<String>(), pages = Set<String>()
            var query = ["startHistoryId": historyID, "maxResults": "200"]
            while true {
                let page: Changes
                do { page = try await get(["history"], query) }
                catch GmailError.http(404) { break }
                guard !page.historyId.isEmpty else { throw GmailError.invalidResponse }
                for event in page.history ?? [] {
                    for ref in event.all {
                        guard let id = ref.threadId else { return try await snapshot(capacity) }
                        ids.insert(id)
                    }
                }
                if ids.count > capacity * 3 || pages.count >= 20 { break }
                guard let next = page.nextPageToken, !next.isEmpty else {
                    let (mail, gone) = try await load(ids.sorted())
                    return GmailDelta(threads: mail, deletedIDs: gone, historyID: page.historyId, reset: false)
                }
                guard pages.insert(next).inserted else { throw GmailError.pageLoop }
                query["pageToken"] = next
            }
        }
        return try await snapshot(capacity)
    }

    private func snapshot(_ capacity: Int) async throws -> GmailDelta {
        // Capture before listing. Changes racing the list are replayed at the next sync.
        let profile: Profile = try await get(["profile"])
        guard profile.emailAddress.lowercased() == email else { throw GmailError.wrongAccount }
        guard !profile.historyId.isEmpty else { throw GmailError.invalidResponse }
        let threads = try await search("in:inbox", limit: capacity)
        return GmailDelta(threads: threads, deletedIDs: [], historyID: profile.historyId, reset: true)
    }

    func search(_ query: String, limit: Int = 25) async throws -> [MailThread] {
        guard limit > 0 else { return [] }
        let cap = min(limit, 200)
        var params = ["q": query]
        let needsTrash = query.lowercased().split(whereSeparator: \.isWhitespace).contains {
            ["in:trash", "in:spam", "in:anywhere"].contains(String($0))
        }
        if needsTrash { params["includeSpamTrash"] = "true" }
        var pages = Set<String>(), seen = Set<String>(), ids: [String] = []
        repeat {
            params["maxResults"] = String(cap - ids.count)
            let page: Page = try await get(["threads"], params)
            for ref in page.threads ?? [] where seen.insert(ref.id).inserted {
                ids.append(ref.id)
                if ids.count == cap { break }
            }
            guard let next = page.nextPageToken, !next.isEmpty else { break }
            guard pages.insert(next).inserted, pages.count < 50 else { throw GmailError.pageLoop }
            params["pageToken"] = next
        } while ids.count < cap
        return try await load(ids).0
    }

    private func load(_ ids: [String]) async throws -> ([MailThread], [String]) {
        var found: [String: MailThread] = [:]
        // Limit parallel response buffers, particularly on iPhone.
        for start in stride(from: 0, to: ids.count, by: 3) {
            try await withThrowingTaskGroup(of: MailThread?.self) { group in
                for id in ids[start..<min(start + 3, ids.count)] {
                    group.addTask {
                        do { return try await self.thread(id) }
                        catch GmailError.http(404) { return nil }
                    }
                }
                for try await value in group {
                    if let value { found[value.gmailID] = value }
                }
            }
        }
        return (ids.compactMap { found[$0] }, ids.filter { found[$0] == nil })
    }

    /// Stable across an interrupted delivery. Never blindly retry a POST.
    static func messageID(for draft: MailDraft) -> String {
        "<senvo.\(GmailMIME.encode(Data(draft.id.utf8)))@senvo.invalid>"
    }

    func sentID(for draft: MailDraft) async throws -> String? {
        guard draft.account.lowercased() == email else { throw GmailError.wrongAccount }
        let identifier = Self.messageID(for: draft).dropFirst().dropLast()
        let page: Page = try await get(["messages"], ["q": "in:sent rfc822msgid:\(identifier)", "maxResults": "1"])
        return page.messages?.first?.id
    }

    func send(_ draft: MailDraft) async throws -> String {
        guard !draft.needsIdentity, draft.account.lowercased() == email else { throw GmailError.wrongAccount }
        let mime = try GmailMIME.write(draft)
        guard try await aliases().contains(draft.from.lowercased()) else { throw GmailError.wrongAccount }
        var envelope = ["raw": GmailMIME.encode(mime)]
        if let tid = draft.threadID {
            let current = try await thread(tid)
            guard let latest = current.latest, let parent = draft.inReplyTo,
                  latest.messageID == parent, draft.parentID == nil || latest.id == draft.parentID,
                  draft.subject == current.subject else {
                throw GmailError.staleDraft
            }
            envelope["threadId"] = tid
        }
        let response = try await request(["messages", "send"], post: JSONEncoder().encode(envelope), sending: true)
        guard let sent = try? JSONDecoder().decode(Ref.self, from: response), !sent.id.isEmpty
        else { throw GmailError.sendUncertain }
        return sent.id
    }
}
