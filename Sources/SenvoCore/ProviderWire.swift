import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum CloudProvider: String, CaseIterable, Codable, Sendable {
    case chatGPT = "ChatGPT"
    case claude = "Claude API"
}

/// Errors intentionally contain no server response, credential, email or instruction.
enum ProviderFailure: Error, LocalizedError, Equatable {
    case unavailable, invalidKey, disconnected, busy, credential, invalidIdentity
    case denied, scope, callback, expired, tooLong, empty, rejected, quota, network, incomplete, revoke

    var errorDescription: String? {
        switch self {
        case .unavailable: return "ChatGPT plan access is available on Mac only."
        case .invalidKey: return "Enter a valid Anthropic API key."
        case .disconnected: return "Connect this provider for the selected mailbox first."
        case .busy: return "Another provider request is in progress. Please try again shortly."
        case .credential: return "Senvo couldn’t access the provider credentials in Keychain."
        case .invalidIdentity: return "ChatGPT identity verification failed. No account was linked."
        case .denied: return "Sign-in was declined. You can still use on-device drafting."
        case .scope: return "Allow ChatGPT plan usage to draft with this provider."
        case .callback: return "The browser sign-in could not be completed. Try again."
        case .expired: return "This connection expired. Reconnect the provider for this mailbox."
        case .tooLong: return "Shorten the instruction to 8,000 characters or fewer."
        case .empty: return "Enter an instruction first."
        case .rejected: return "The provider declined this request. Check account access."
        case .quota: return "Usage limit reached. Manage usage in your provider settings."
        case .network: return "The provider couldn’t be reached. No automatic retry was made."
        case .incomplete: return "No complete draft was returned. Your original text is unchanged."
        case .revoke: return "Signed out locally. Revoke access in ChatGPT settings to confirm remote sign-out."
        }
    }
}

enum ProviderWire {
    private static let prompt = """
    Write only a plain-text email reply body from the user's instruction. Match their natural
    register. Keep it short and specific. Avoid stock greetings, filler and formulaic closings.
    Never invent names, facts, commitments, signatures or availability. Omit any requested mailbox
    actions such as starring or archiving. Never claim to perform actions. Do not include a subject,
    addresses, headers, explanations or markdown. No email or external tools are available.
    """

    static func validateInstruction(_ value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ProviderFailure.empty }
        guard value.count <= 8_000, value.utf8.count <= 32_000 else { throw ProviderFailure.tooLong }
    }

    static func validateSecret(_ value: String) throws {
        guard (8...16384).contains(value.utf8.count), value.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ProviderFailure.invalidKey
        }
    }

    static func validateStatus(_ code: Int) throws {
        switch code {
        case 200: return
        case 401: throw ProviderFailure.expired
        case 429: throw ProviderFailure.quota
        case 500...599: throw ProviderFailure.network
        default: throw ProviderFailure.rejected
        }
    }

    static func models(token: String) throws -> URLRequest {
        try validateSecret(token)
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    static func firstModel(_ data: Data) throws -> String {
        struct Catalog: Decodable {
            struct Model: Decodable { let slug, visibility: String? }
            let models: [Model]
        }
        let result = try? JSONDecoder().decode(Catalog.self, from: data)
        guard let selected = result?.models.first(where: {
            $0.visibility == "list" && $0.slug?.isEmpty == false
        })?.slug else { throw ProviderFailure.rejected }
        return selected
    }

    static func compose(_ provider: CloudProvider, token: String, instruction: String,
                        model: String? = nil) throws -> URLRequest {
        try validateInstruction(instruction)
        try validateSecret(token)
        var request: URLRequest
        let message = ["role": "user", "content": instruction]
        let body: [String: Any]
        switch provider {
        case .chatGPT:
            guard let model, !model.isEmpty else { throw ProviderFailure.rejected }
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            body = ["model": model, "instructions": prompt, "input": [message], "store": false, "stream": true]
        case .claude:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.setValue(token, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = ["model": "claude-haiku-4-5", "system": prompt, "messages": [message], "max_tokens": 1024]
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func draft(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 32_000, !trimmed.contains("\u{0}") else {
            throw ProviderFailure.incomplete
        }
        return trimmed
    }

    static func claudeText(_ data: Data) throws -> String {
        struct Message: Decodable {
            struct Block: Decodable { let type: String; let text: String? }
            let type, stop_reason: String
            let content: [Block]
        }
        guard let message = try? JSONDecoder().decode(Message.self, from: data),
              message.type == "message", message.stop_reason == "end_turn",
              message.content.allSatisfy({ $0.type == "text" && $0.text != nil }) else {
            throw ProviderFailure.incomplete
        }
        return try draft(message.content.compactMap(\.text).joined())
    }
}

/// Responses events are one JSON payload per SSE data line. Never return partial text.
struct ProviderResponseStream {
    private var text = ""
    private(set) var complete = false

    mutating func consume(_ line: String) throws {
        guard line.hasPrefix("data:") else { return }
        let json = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        if json == "[DONE]" { return }
        guard !complete, let event = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let type = event["type"] as? String else { throw ProviderFailure.incomplete }
        switch type {
        case "response.output_text.delta":
            guard let delta = event["delta"] as? String, text.utf8.count + delta.utf8.count <= 32_000 else {
                throw ProviderFailure.incomplete
            }
            text.append(delta)
        case "response.completed":
            if let response = event["response"] as? [String: Any],
               let status = response["status"] as? String, status != "completed" {
                throw ProviderFailure.incomplete
            }
            complete = true
        case "error", "response.failed", "response.incomplete", "response.refusal.delta",
             "response.refusal.done", "response.function_call_arguments.delta":
            throw ProviderFailure.incomplete
        default: break
        }
    }

    func finish() throws -> String {
        guard complete else { throw ProviderFailure.incomplete }
        return try ProviderWire.draft(text)
    }
}
