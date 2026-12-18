import AuthenticationServices
import CryptoKit
import Foundation
import Security
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Only the interactive Google consent screen opens in a browser. Redirects on
/// requests carrying a bearer token or a refresh token are never followed.
private final class GoogleNoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class GoogleAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let window: ASPresentationAnchor

    @MainActor
    init?(activeWindow: ASPresentationAnchor?) {
        guard let activeWindow else { return nil }
        window = activeWindow
        super.init()
    }

    @MainActor
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
}

/// The refresh token is the only credential stored on disk. Access tokens are
/// in memory, partitioned by the primary address returned by Gmail itself.
@MainActor
final class GoogleAuth {
    private let credentials = GoogleAccessCache()
    private let configuration: GoogleOAuth?
    private var activeSignIn = false
    private var browser: ASWebAuthenticationSession?
    private var pending: CheckedContinuation<URL, Error>?
    private var loginID: UUID?
    private var changeNumber: UInt = 0
    private static let transport: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.urlCache = nil
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        settings.timeoutIntervalForRequest = 30
        settings.timeoutIntervalForResource = 45
        return URLSession(configuration: settings, delegate: GoogleNoRedirects(), delegateQueue: nil)
    }()

    var configured: Bool { configuration != nil }

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        configuration = GoogleOAuth(clientID: info["SenvoGoogleClientID"] as? String ?? "", schemes: schemes)
    }

    /// No other method initiates sign-in or opens a consent screen.
    func connect() async throws -> String {
        guard let configuration else { throw GoogleAuthError.unconfigured }
        guard !activeSignIn else { throw GoogleAuthError.busy }
        activeSignIn = true
        defer { activeSignIn = false }
        let startChange = changeNumber
        let verifier = try Self.randomString()
        let state = try Self.randomString()
        let challenge = Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let url = try configuration.authorizationURL(state: state, challenge: challenge)
        let callback = try await authorize(url, scheme: configuration.scheme)
        let code = try configuration.validatedCode(callback, state: state)
        let request = configuration.exchange(code: code, verifier: verifier)
        let (result, address) = try await exchange(request, expectedAddress: nil)
        guard startChange == changeNumber else { throw GoogleAuthError.identityChanged }
        guard let offline = result.refresh_token else { throw GoogleAuthError.noRefreshToken }
        try GoogleKeychain.save(offline, for: address, clientID: configuration.clientID)
        credentials.replace(result, for: address)
        return address
    }

    func token(for email: String) async throws -> String {
        guard let configuration else { throw GoogleAuthError.unconfigured }
        let address = email.lowercased()
        return try await credentials.token(for: address) { [self] in
            let saved = try GoogleKeychain.load(for: address, clientID: configuration.clientID)
            let (grant, _) = try await self.exchange(configuration.refresh(saved), expectedAddress: address)
            return grant
        } persist: { rotated in
            try GoogleKeychain.save(rotated, for: address, clientID: configuration.clientID)
        }
    }

    /// For a 401, discard only the rejected access token. Never auto-retry sends.
    func reject(_ token: String, for email: String) {
        credentials.reject(token, for: email)
    }

    /// Sign out locally. Revoking a grant at Google can affect other devices.
    func disconnect(_ email: String) throws {
        changeNumber &+= 1
        let address = email.lowercased()
        credentials.invalidate(address)
        try GoogleKeychain.remove(for: address)
    }

    private func exchange(_ request: URLRequest, expectedAddress: String?) async throws -> (GoogleOAuth.Tokens, String) {
        let (body, code) = try await requestData(request)
        let tokens = try GoogleOAuth.tokens(from: body, status: code, connecting: expectedAddress == nil)
        let (profile, status) = try await requestData(GoogleOAuth.profileRequest(accessToken: tokens.access_token))
        let address = try GoogleOAuth.primaryAddress(from: profile, status: status, expected: expectedAddress)
        return (tokens, address)
    }

    private func requestData(_ request: URLRequest) async throws -> (Data, Int) {
        try Task.checkCancellation()
        let received: (Data, URLResponse)
        do {
            received = try await Self.transport.data(for: request)
        } catch {
            throw GoogleAuthError.unavailable
        }
        try Task.checkCancellation()
        guard let http = received.1 as? HTTPURLResponse, received.0.count <= 65_536 else {
            throw GoogleAuthError.response
        }
        return (received.0, http.statusCode)
    }

    private func authorize(_ url: URL, scheme: String) async throws -> URL {
        #if os(macOS)
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        #else
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }?.keyWindow
        #endif
        guard let context = GoogleAnchor(activeWindow: window) else { throw GoogleAuthError.noWindow }
        defer { withExtendedLifetime(context) {} }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let session = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme)) { [weak self] url, _ in
                    Task { @MainActor in self?.finishLogin(id, result: url, failure: .canceled) }
                }
                loginID = id
                pending = continuation
                browser = session
                session.presentationContextProvider = context
                if !session.start() { finishLogin(id, result: nil, failure: .sessionFailed) }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                guard let self, self.loginID == id else { return }
                self.browser?.cancel()
                self.finishLogin(id, result: nil, failure: .canceled)
            }
        }
    }

    private func finishLogin(_ id: UUID, result: URL?, failure: GoogleAuthError) {
        guard id == loginID, let waiting = pending else { return }
        browser = nil
        pending = nil
        loginID = nil
        if let result { waiting.resume(returning: result) }
        else { waiting.resume(throwing: failure) }
    }

    private static func randomString() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { ptr in
            SecRandomCopyBytes(kSecRandomDefault, ptr.count, ptr.baseAddress!)
        }
        guard status == errSecSuccess else { throw GoogleAuthError.sessionFailed }
        return base64url(Data(bytes))
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

private enum GoogleKeychain {
    private struct Grant: Codable {
        let clientID: String
        let refreshToken: String
    }

    private static func query(_ email: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: email,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "senvo") + ".gmail.oauth",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false
        ]
    }

    static func save(_ token: String, for email: String, clientID: String) throws {
        let value = try JSONEncoder().encode(Grant(clientID: clientID, refreshToken: token))
        let attributes: [String: Any] = [kSecValueData as String: value,
                                         kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let item = query(email)
        var result = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(item.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw GoogleAuthError.keychain }
    }

    static func load(for email: String, clientID: String) throws -> String {
        var item = query(email)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var raw: CFTypeRef?
        let result = SecItemCopyMatching(item as CFDictionary, &raw)
        if result == errSecItemNotFound { throw GoogleAuthError.missingGrant }
        guard result == errSecSuccess, let data = raw as? Data,
              let grant = try? JSONDecoder().decode(Grant.self, from: data) else { throw GoogleAuthError.keychain }
        guard grant.clientID == clientID, !grant.refreshToken.isEmpty else { throw GoogleAuthError.missingGrant }
        return grant.refreshToken
    }

    static func remove(for email: String) throws {
        let result = SecItemDelete(query(email) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw GoogleAuthError.keychain }
    }
}
