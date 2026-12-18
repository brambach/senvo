import Foundation

/// Keep the Gmail JSON boundary separate from the persisted message model.
struct GmailWireThread: Decodable {
    struct Message: Decodable {
        let id: String
        let threadId: String
        let labelIds: [String]?
        let snippet: String?
        let internalDate: String?
        let payload: GmailPart?
    }
    let id: String
    let messages: [Message]

    func model(account: String) throws -> MailThread {
        guard !messages.isEmpty, messages.allSatisfy({ $0.threadId == id }) else {
            throw GmailError.invalidResponse
        }
        var labels: Set<String> = []
        var subject = ""
        let nonDrafts = messages.filter { !($0.labelIds ?? []).contains("DRAFT") }
        let visible = nonDrafts.isEmpty ? messages : nonDrafts
        let allTrashed = visible.allSatisfy { ($0.labelIds ?? []).contains("TRASH") }
        var items: [MailMessage] = []
        var seen = Set<String>()
        for source in visible {
            guard !source.id.isEmpty, seen.insert(source.id).inserted else { throw GmailError.invalidResponse }
            let part = source.payload
            let from = part?.header("From") ?? ""
            let sender = GmailMIME.addresses(from).first ?? ""
            let name = GmailMIME.displayName(from, fallback: sender)
            let replyTo = part?.header("Reply-To").flatMap { GmailMIME.addresses($0).first }
            let to = GmailMIME.addresses(part?.header("To") ?? "")
            let cc = GmailMIME.addresses(part?.header("Cc") ?? "")
            let rfcID = GmailMIME.identifiers(part?.header("Message-ID") ?? "").first
            let references = GmailMIME.identifiers(part?.header("References") ?? "")
            let milliseconds = Int64(source.internalDate ?? "") ?? 0
            let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            var content = GmailMIME.Content()
            part?.collect(&content, messageID: source.id)
            let text: String
            if content.plain.isEmpty {
                text = content.html.map(GmailMIME.plainText).joined(separator: "\n")
            } else {
                text = content.plain.joined(separator: "\n")
            }
            let body: String
            if !text.isEmpty {
                body = text
            } else if let snippet = source.snippet, !snippet.isEmpty {
                // A very large or unsupported body remains clearly identifiable as a preview.
                body = GmailMIME.entities(snippet) + "\n\n[Preview only · Open in Gmail for the full message.]"
            } else {
                body = ""
            }
            labels.formUnion(source.labelIds ?? [])
            if !allTrashed { labels.remove("TRASH") }
            // Gmail returns messages in order. Keep an original subject for Gmail's
            // thread matching even when subsequent senders add local reply prefixes.
            if items.isEmpty { subject = GmailMIME.decodeWords(part?.header("Subject") ?? "") }
            items.append(MailMessage(id: source.id, sender: sender, name: name, to: to, cc: cc,
                replyTo: replyTo, date: date, body: body, messageID: rfcID,
                references: references, attachments: content.files, isSent: source.labelIds?.contains("SENT") == true))
        }
        return MailThread(account: account, gmailID: id, subject: subject,
                          labels: labels, messages: items.sorted { $0.date < $1.date })
    }
}

struct GmailPart: Decodable {
    struct Header: Decodable {
        let name: String
        let value: String
    }
    struct Body: Decodable {
        let attachmentId: String?
        let size: Int?
        let data: String?
    }
    let partId: String?
    let mimeType: String?
    let filename: String?
    let headers: [Header]?
    let parts: [GmailPart]?
    let body: Body?

    func header(_ key: String) -> String? {
        headers?.first(where: { $0.name.lowercased() == key.lowercased() })?.value
            .replacingOccurrences(of: #"\r?\n[ \t]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func collect(_ result: inout GmailMIME.Content, messageID: String, depth: Int = 0) {
        guard depth < 30 else { return }
        let type = mimeType?.lowercased() ?? "text/plain"
        let provided = filename ?? ""
        if !provided.isEmpty || (header("Content-Disposition")?.lowercased().hasPrefix("attachment") == true) {
            guard result.files.count < 200 else { return }
            let safeName = GmailMIME.cleanFilename(provided)
            let remoteID = body?.attachmentId
            let inline = remoteID == nil ? body?.data.flatMap(GmailMIME.decode) : nil
            result.files.append(MailAttachment(id: remoteID ?? "inline-\(partId ?? String(result.files.count))",
                messageID: messageID, filename: safeName, mimeType: type,
                size: body?.size ?? inline?.count ?? 0, data: inline))
            return
        }
        if let parts, !parts.isEmpty {
            for part in parts { part.collect(&result, messageID: messageID, depth: depth + 1) }
            return
        }
        guard type == "text/plain" || type == "text/html", let encoded = body?.data,
              encoded.utf8.count < 2_000_000, let data = GmailMIME.decode(encoded) else { return }
        let charset = (header("Content-Type") ?? "").lowercased().split(separator: ";")
            .first { $0.contains("charset=") }?.split(separator: "=").last.map(String.init) ?? ""
        let decoded = GmailMIME.text(data, charset: charset)
        let text = decoded.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if type == "text/plain" { result.plain.append(text) }
        else if result.plain.isEmpty {
            // No WebView or network-capable HTML renderer. Never fetch remote images.
            result.html.append(text)
        }
    }
}

enum GmailMIME {
    struct Content {
        var plain: [String] = []
        var html: [String] = []
        var files: [MailAttachment] = []
    }

    static func decode(_ str: String) -> Data? {
        var normalized = str.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard normalized.count % 4 != 1 else { return nil }
        normalized += String(repeating: "=", count: (4 - normalized.count % 4) % 4)
        return Data(base64Encoded: normalized)
    }

    static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func text(_ bytes: Data, charset: String) -> String {
        let lower = charset.lowercased()
        if lower.contains("8859-1") || lower.contains("latin1") { return String(String.UnicodeScalarView(bytes.map { UnicodeScalar($0) })) }
        if lower.contains("1252"), let string = String(data: bytes, encoding: .windowsCP1252) { return string }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func entities(_ str: String) -> String {
        var value = str
        for (from, to) in [("&nbsp;", " "), ("&#39;", "'"), ("&apos;", "'"), ("&quot;", "\""),
                           ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            value = value.replacingOccurrences(of: from, with: to)
        }
        return value
    }

    static func plainText(_ html: String) -> String {
        let text = html
            .replacingOccurrences(of: #"(?is)<(script|style|head)\b[^>]*>.*?</\1\s*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)<(?:br\b[^>]*|/(?:div|p|li|tr|h[1-6]))>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]{0,16384}>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\n\s*\n+"#, with: "\n\n", options: .regularExpression)
        return entities(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// RFC 2047 encoded words, including adjacent UTF-8 B and Q parts.
    static func decodeWords(_ value: String) -> String {
        guard value.contains("=?"),
              let regex = try? NSRegularExpression(pattern: #"=\?([A-Za-z0-9._-]+)\?([BbQq])\?([^?\s]+)\?="#)
        else { return value }
        let source = value as NSString
        var result = "", start = 0
        for match in regex.matches(in: value, range: NSRange(location: 0, length: source.length)) {
            let payload = source.substring(with: match.range(at: 3))
            let charset = source.substring(with: match.range(at: 1))
            let bytes: Data?
            if source.substring(with: match.range(at: 2)).lowercased() == "b" {
                bytes = Data(base64Encoded: payload)
            } else {
                let input = Array(payload.utf8)
                var raw = Data(), i = 0
                while i < input.count {
                    if input[i] == 61, i + 2 < input.count,
                       let octet = UInt8(String(decoding: input[i+1...i+2], as: UTF8.self), radix: 16) {
                        raw.append(octet)
                        i += 3
                    } else {
                        raw.append(input[i] == 95 ? 32 : input[i])
                        i += 1
                    }
                }
                bytes = raw
            }
            guard let bytes else { continue }
            let gap = source.substring(with: NSRange(location: start, length: match.range.location - start))
            if start == 0 || !gap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result += gap }
            result += text(bytes, charset: charset)
            start = NSMaxRange(match.range)
        }
        return result + source.substring(from: start)
    }

    static func displayName(_ source: String, fallback: String) -> String {
        guard let angle = source.firstIndex(of: "<") else { return fallback }
        let raw = String(source[..<angle]).trimmingCharacters(in: CharacterSet(charactersIn: " \"\t"))
        return raw.isEmpty ? fallback : decodeWords(raw)
    }

    static func validAddress(_ email: String) -> Bool {
        guard email.utf8.count <= 254, email.utf8.allSatisfy({ $0 > 32 && $0 < 127 }),
              !email.contains(".."), !email.hasPrefix("."), !email.contains(".@"),
              let at = email.firstIndex(of: "@"), email[..<at].utf8.count <= 64 else { return false }
        // Conservative ASCII dot-atom subset. Quoted or ambiguous destinations
        // require correction, never reinterpret a string as extra recipients.
        return email.range(of: #"^[a-zA-Z0-9!#$%&'*+^_~|{}=.-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?)+$"#,
                           options: .regularExpression) != nil
    }

    static func addresses(_ value: String) -> [String] {
        var quoted = false, escaped = false
        var pieces = [String](), part = ""
        for c in value {
            if c == "," && !quoted { pieces.append(part); part = ""; continue }
            if c == "\"" && !escaped { quoted.toggle() }
            escaped = !escaped && c == "\\"
            part.append(c)
        }
        pieces.append(part)
        return pieces.compactMap { item in
            var address = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = address.lastIndex(of: "<"), address.hasSuffix(">") {
                address = String(address[address.index(after: i)...].dropLast())
            }
            return validAddress(address) ? address : nil
        }
    }

    static func identifiers(_ value: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"<[^<>\s@]+@[^<>\s@]+>"#) else { return [] }
        let source = value as NSString
        return regex.matches(in: value, range: NSRange(location: 0, length: source.length))
            .map { source.substring(with: $0.range) }.filter(validIdentifier)
    }

    private static func validIdentifier(_ value: String) -> Bool {
        value.count <= 512 && value.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) &&
        value.range(of: #"^<[^<>\s@]+@[^<>\s@]+>$"#, options: .regularExpression) != nil
    }

    static func cleanFilename(_ file: String) -> String {
        let basename = file.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? ""
        let safe = String(basename.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0)
        }.prefix(128))
        return safe.isEmpty || safe.hasPrefix(".") ? "attachment" : safe
    }

    private static func subjectHeader(_ subject: String) -> String {
        if subject.count < 66 && subject.utf8.allSatisfy({ $0 < 127 }) && !subject.contains("=?") { return subject }
        var words = [String](), chunk = Data()
        for scalar in subject.unicodeScalars {
            let bytes = String(scalar).utf8
            if chunk.count + bytes.count > 39 {
                words.append("=?UTF-8?B?\(chunk.base64EncodedString())?=")
                chunk = Data()
            }
            chunk.append(contentsOf: bytes)
        }
        if !chunk.isEmpty { words.append("=?UTF-8?B?\(chunk.base64EncodedString())?=") }
        return words.joined(separator: "\r\n ")
    }

    /// RFC 5322, RFC 2047 and RFC 2231. All user text is either validated or
    /// encoded before it crosses from a MIME body into a header field.
    static func write(_ draft: MailDraft) throws -> Data {
        let recipients = draft.to + draft.cc
        guard !draft.to.isEmpty, recipients.count <= 100,
              ([draft.from] + recipients).allSatisfy(validAddress) else { throw GmailError.invalidAddress }
        guard !draft.id.isEmpty, draft.id.utf8.count <= 180,
              draft.subject.unicodeScalars.allSatisfy({
                  $0.value >= 32 && !(127...159).contains($0.value) && !CharacterSet.newlines.contains($0)
              }),
              draft.subject.utf8.count < 4096,
              !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty
        else { throw GmailError.invalidMessage }
        var lines = ["From: " + draft.from, "To: " + draft.to.joined(separator: ",\r\n ")]
        if !draft.cc.isEmpty { lines.append("Cc: " + draft.cc.joined(separator: ",\r\n ")) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        lines += ["Date: " + formatter.string(from: Date()), "Message-ID: " + GmailClient.messageID(for: draft),
                  "Subject: " + subjectHeader(draft.subject), "MIME-Version: 1.0"]
        if let thread = draft.threadID {
            guard !thread.isEmpty, let reply = draft.inReplyTo, validIdentifier(reply),
                  draft.references.allSatisfy(validIdentifier) else { throw GmailError.invalidMessage }
            let refs = Array(draft.references.filter { $0 != reply }.suffix(25)) + [reply]
            lines += ["In-Reply-To: " + reply, "References: " + refs.joined(separator: "\r\n ")]
        } else if draft.inReplyTo != nil || !draft.references.isEmpty {
            throw GmailError.invalidMessage
        }
        let newline = "\r\n"
        let body = draft.body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\n", with: newline)
        let boundary = "senvo-" + UUID().uuidString
        let options: Data.Base64EncodingOptions = [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]
        var total = body.utf8.count
        guard total <= 18_000_000 else { throw GmailError.tooLarge }
        if !draft.attachments.isEmpty {
            lines += ["Content-Type: multipart/mixed; boundary=\"\(boundary)\"", "", "--" + boundary]
        }
        lines += ["Content-Type: text/plain; charset=utf-8", "Content-Transfer-Encoding: base64", "",
                  Data(body.utf8).base64EncodedString(options: options)]
        for attachment in draft.attachments {
            guard let bytes = attachment.data, bytes.count == attachment.size else {
                throw GmailError.missingAttachment
            }
            total += bytes.count
            guard total <= 18_000_000 else { throw GmailError.tooLarge }
            let safe = cleanFilename(attachment.filename)
            let encoded = safe.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "attachment"
            let type = attachment.mimeType
            let valid = type.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) && type.count < 128 &&
                type.range(of: #"^[a-zA-Z0-9._+-]+/[a-zA-Z0-9._+-]+$"#, options: .regularExpression) != nil
            guard encoded.count <= 860 else { throw GmailError.invalidMessage }
            lines += ["--" + boundary, "Content-Type: " + (valid ? type : "application/octet-stream"),
                      "Content-Disposition: attachment; filename*=UTF-8''" + encoded,
                      "Content-Transfer-Encoding: base64", "", bytes.base64EncodedString(options: options)]
        }
        if !draft.attachments.isEmpty { lines.append("--" + boundary + "--") }
        return Data((lines.joined(separator: newline) + newline).utf8)
    }
}
