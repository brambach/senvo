import Foundation

struct MailAttachment: Identifiable, Equatable, Codable, Sendable {
    var id: String
    var messageID: String
    var filename: String
    var mimeType: String
    var size: Int
    var data: Data? = nil
}

struct MailMessage: Identifiable, Equatable, Codable, Sendable {
    var id: String
    var sender: String
    var name: String
    var to: [String]
    var cc: [String]
    var replyTo: String?
    var date: Date
    var body: String
    var messageID: String?
    var references: [String]
    var attachments: [MailAttachment]
    var isSent: Bool? = nil
}

struct MailThread: Identifiable, Equatable, Codable, Sendable {
    var account: String
    var gmailID: String
    var subject: String
    var labels: Set<String>
    var messages: [MailMessage]
    var id: String { Self.key(account, gmailID) }
    static func key(_ email: String, _ raw: String) -> String { "\(email.utf8.count):\(email):\(raw)" }
    var latest: MailMessage? { messages.last }
    var modified: Date { latest?.date ?? .distantPast }
    var isUnread: Bool { labels.contains("UNREAD") }
    var starred: Bool { labels.contains("STARRED") }
}

struct MailDraft: Identifiable, Equatable, Codable, Sendable {
    var id = UUID().uuidString
    var account: String
    var from: String
    var to: [String] = []
    var cc: [String] = []
    var subject = ""
    var body = ""
    var threadID: String? = nil
    var inReplyTo: String? = nil
    var references: [String] = []
    var attachments: [MailAttachment] = []
    var parentID: String? = nil
    var deliveryPending = false
    var needsIdentity = false
    var key: String? { threadID.map { MailThread.key(account, $0) } }
}

struct MailAccount: Identifiable, Equatable, Codable, Sendable {
    var id: String
    var name: String
    var demo: Bool
    var aliases: [String] = []
    var historyID: String? = nil
    var style = WritingStyle()
    var provider: String = "On device"
    var identities: [String] { [id] + aliases.filter { $0.lowercased() != id.lowercased() } }
}

struct MailState: Equatable, Codable, Sendable {
    var accounts: [MailAccount] = []
    var threads: [MailThread] = []
    var drafts: [MailDraft] = []
}
