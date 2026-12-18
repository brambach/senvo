import Foundation
import CryptoKit
import Security

/// Refuse redirects before a key, bearer token or consented instruction can cross origins.
private final class ProviderRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum ProviderVault {
    static func key(_ provider: CloudProvider, _ account: String) -> String {
        let id = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return provider.rawValue + "." + ProviderOAuth.encode(Data(SHA256.hash(data: Data(id.utf8))))
    }

    static func query(_ id: String) -> [String: Any] {
        var attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: id,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Senvo") + ".private.providers.v1"
        ]
        #if os(macOS)
        attributes[kSecUseDataProtectionKeychain as String] = true
        #endif
        return attributes
    }

    static func load<T: Decodable>(_ id: String) throws -> T? {
        var q = query(id)
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = value as? Data,
              let decoded = try? JSONDecoder().decode(T.self, from: bytes) else {
            throw ProviderFailure.credential
        }
        return decoded
    }

    static func put<T: Encodable>(_ item: T, _ id: String) throws {
        let q = query(id)
        let values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(item),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(q as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let new = q.merging(values) { _, v in v }
            status = SecItemAdd(new as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ProviderFailure.credential }
    }

    static func remove(_ id: String) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ProviderFailure.credential }
    }
}

@MainActor
final class ProviderHub {
    static var canConnectChatGPT: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    private struct Session: Codable {
        let client, subject: String
        let email: String?
        var bearer, refresh, idToken, scopes: String?
        var expires = Date.distantPast
    }

    private static var inFlight: Set<String> = []
    private let transport: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        transport = URLSession(configuration: config, delegate: ProviderRedirectGuard(), delegateQueue: nil)
    }

    deinit { transport.invalidateAndCancel() }

    private func begin(_ key: String) throws {
        guard Self.inFlight.insert(key).inserted else { throw ProviderFailure.busy }
    }

    func chatGPTLabel(account: String) -> String? {
        guard let item: Session = try? ProviderVault.load(ProviderVault.key(.chatGPT, account)),
              item.bearer != nil else { return nil }
        return (item.email ?? "ChatGPT") + " · " + String(item.client.suffix(6))
    }

    func isConnected(_ provider: CloudProvider, account: String) -> Bool {
        switch provider {
        case .chatGPT: return Self.canConnectChatGPT && chatGPTLabel(account: account) != nil
        case .claude:
            let key: String? = try? ProviderVault.load(ProviderVault.key(provider, account))
            return key?.isEmpty == false
        }
    }

    func setClaudeKey(_ key: String, account: String) throws {
        guard !account.isEmpty else { throw ProviderFailure.disconnected }
        let record = ProviderVault.key(.claude, account)
        try begin(record)
        defer { Self.inFlight.remove(record) }
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try ProviderWire.validateSecret(clean)
        guard clean.hasPrefix("sk-ant-") else { throw ProviderFailure.invalidKey }
        try ProviderVault.put(clean, record)
    }

    func connectChatGPT(account: String) async throws {
        #if os(macOS)
        guard !account.isEmpty else { throw ProviderFailure.disconnected }
        let record = ProviderVault.key(.chatGPT, account)
        try begin(record)
        defer { Self.inFlight.remove(record) }
        let previous: Session? = try ProviderVault.load(record)
        let hostKey = "oauth-host"
        var host: String? = try ProviderVault.load(hostKey)
        if host == nil {
            let uuid = "urn:uuid:" + UUID().uuidString.lowercased()
            try ProviderVault.put(uuid, hostKey)
            host = uuid
        }
        guard let host else { throw ProviderFailure.credential }
        let (attempt, exchange) = try await ProviderLoopback().run(host: host, previous: previous?.client)
        let issued = try await tokenResponse(attempt.redeem(exchange), refreshing: false)
        guard let idToken = issued.id_token else { throw ProviderFailure.invalidIdentity }
        let jwks = try await data(URLRequest(url: URL(string: ProviderOAuth.issuer + "/.well-known/jwks.json")!))
        let payload = try ProviderIdentity.verify(idToken, jwks: jwks)
        let (subject, email) = try attempt.claims(payload, client: exchange.client,
                                                  now: Date(), subject: previous?.subject)
        try Task.checkCancellation()
        let connection = Session(client: exchange.client, subject: subject, email: email,
                                 bearer: issued.access_token, refresh: issued.refresh_token, idToken: idToken,
                                 scopes: issued.scope, expires: Date().addingTimeInterval(Double(issued.expires_in)))
        try ProviderVault.put(connection, record)
        #else
        throw ProviderFailure.unavailable
        #endif
    }

    /// A normal sign-out keeps only the registration pointer. A full mailbox
    /// deletion can pass forgetRegistration to remove that association too.
    func disconnect(_ provider: CloudProvider, account: String, forgetRegistration: Bool = false) async throws {
        let record = ProviderVault.key(provider, account)
        try begin(record)
        defer { Self.inFlight.remove(record) }
        if provider == .claude { try ProviderVault.remove(record); return }
        guard let connection: Session = try ProviderVault.load(record) else { return }
        var revoked = true
        if let token = connection.refresh {
            let request = ProviderOAuth.revoke(client: connection.client, token: token)
            revoked = false
            for attempt in 0..<2 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 700_000_000) }
                do { _ = try await data(request); revoked = true; break }
                catch ProviderFailure.network { continue }
                catch { break }
            }
        }
        if forgetRegistration { try ProviderVault.remove(record) }
        else {
            let signedOut = Session(client: connection.client, subject: connection.subject, email: nil)
            try ProviderVault.put(signedOut, record)
        }
        if !revoked { throw ProviderFailure.revoke }
    }

    func write(_ provider: CloudProvider, account: String, instruction: String) async throws -> String {
        guard !account.isEmpty else { throw ProviderFailure.disconnected }
        try ProviderWire.validateInstruction(instruction)
        let record = ProviderVault.key(provider, account)
        try begin(record)
        defer { Self.inFlight.remove(record) }
        let request: URLRequest
        switch provider {
        case .claude:
            guard let key: String = try ProviderVault.load(record) else { throw ProviderFailure.disconnected }
            request = try ProviderWire.compose(.claude, token: key, instruction: instruction)
        case .chatGPT:
            guard Self.canConnectChatGPT else { throw ProviderFailure.unavailable }
            let token = try await chatToken(record)
            let catalog = try await data(ProviderWire.models(token: token))
            let model = try ProviderWire.firstModel(catalog)
            request = try ProviderWire.compose(.chatGPT, token: token, instruction: instruction, model: model)
        }
        try Task.checkCancellation()
        if provider == .claude {
            let result = try await data(request)
            try Task.checkCancellation()
            return try ProviderWire.claudeText(result)
        }
        do {
            let (bytes, response) = try await transport.bytes(for: request)
            defer { bytes.task.cancel() }
            try ProviderWire.validateStatus((response as? HTTPURLResponse)?.statusCode ?? 0)
            var stream = ProviderResponseStream()
            var length = 0
            for try await line in bytes.lines {
                try Task.checkCancellation()
                length += line.utf8.count
                guard length <= 4_194_304 else { throw ProviderFailure.incomplete }
                try stream.consume(line)
                if stream.complete { return try stream.finish() }
            }
            throw ProviderFailure.incomplete
        } catch let error as ProviderFailure { throw error }
        catch { try Task.checkCancellation(); throw ProviderFailure.network }
    }

    private func data(_ request: URLRequest) async throws -> Data {
        do {
            try Task.checkCancellation()
            let (data, response) = try await transport.data(for: request)
            try ProviderWire.validateStatus((response as? HTTPURLResponse)?.statusCode ?? 0)
            guard data.count <= 4_194_304 else { throw ProviderFailure.incomplete }
            return data
        } catch let error as ProviderFailure { throw error }
        catch { try Task.checkCancellation(); throw ProviderFailure.network }
    }

    private func tokenResponse(_ request: URLRequest, refreshing: Bool) async throws -> ProviderOAuth.Tokens {
        let raw = try await data(request)
        guard let result = try? JSONDecoder().decode(ProviderOAuth.Tokens.self, from: raw) else {
            throw ProviderFailure.invalidIdentity
        }
        try result.validate(isRefresh: refreshing)
        return result
    }

    private func chatToken(_ record: String) async throws -> String {
        guard var connection: Session = try ProviderVault.load(record),
              let bearer = connection.bearer, let secret = connection.refresh else {
            throw ProviderFailure.disconnected
        }
        guard connection.scopes?.split(separator: " ").contains(Substring(ProviderOAuth.grant)) == true else {
            throw ProviderFailure.scope
        }
        if connection.expires.timeIntervalSinceNow > 90 { return bearer }
        let request = ProviderOAuth.refresh(client: connection.client, token: secret)
        let renewed = try await tokenResponse(request, refreshing: true)
        connection.bearer = renewed.access_token
        connection.refresh = renewed.refresh_token ?? secret
        connection.scopes = renewed.scope ?? connection.scopes
        connection.expires = Date().addingTimeInterval(Double(renewed.expires_in))
        try ProviderVault.put(connection, record)
        return renewed.access_token
    }
}
