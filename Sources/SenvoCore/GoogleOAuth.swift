import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Protocol-only OAuth handling. UI, entropy, hashing and Keychain live in the Apple target.
enum GoogleAuthError: LocalizedError, Equatable {
    case unconfigured, canceled, busy, invalidCallback, missingGrant, noRefreshToken
    case noWindow, sessionFailed, unavailable, keychain, response, identityChanged

    var errorDescription: String? {
        switch self {
        case .unconfigured: return "Configure the Google client ID and matching callback scheme in Xcode first."
        case .canceled: return "Sign-in was canceled."
        case .busy: return "A Google sign-in is already in progress."
        case .invalidCallback: return "The Google sign-in response could not be verified. Try again."
        case .missingGrant: return "Reconnect this account and grant Gmail access."
        case .noRefreshToken: return "Google did not grant offline access. Reconnect to continue."
        case .noWindow: return "Open a Senvo window before connecting an account."
        case .sessionFailed: return "Could not open Google sign-in. Try again."
        case .unavailable: return "Google is unavailable. Check your connection and retry."
        case .keychain: return "Could not access the secure credential store. Unlock your device and check app signing."
        case .response: return "Google could not complete this request. Check Gmail and OAuth settings."
        case .identityChanged: return "The Google account changed. Reconnect before continuing."
        }
    }
}

struct GoogleOAuth: Sendable {
    static let scope = "https://www.googleapis.com/auth/gmail.modify"
    static let profileURL = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/profile")!
    private static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    private static let redirectPath = "/oauth2redirect"
    let clientID: String
    let scheme: String
    var redirect: String { scheme + ":" + Self.redirectPath }

    init?(clientID: String, schemes: [String]) {
        let suffix = ".apps.googleusercontent.com"
        let prefix = clientID.dropLast(suffix.count)
        guard clientID.hasSuffix(suffix), prefix.first?.isNumber == true,
              prefix.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) || $0 == 45 })
        else { return nil }
        let reversed = "com.googleusercontent.apps." + prefix
        guard schemes.contains(reversed) else { return nil }
        self.clientID = clientID
        self.scheme = reversed
    }

    func authorizationURL(state: String, challenge: String) throws -> URL {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "accounts.google.com"
        url.path = "/o/oauth2/v2/auth"
        url.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "select_account consent"),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge)
        ]
        guard let result = url.url else { throw GoogleAuthError.unconfigured }
        return result
    }

    func validatedCode(_ url: URL, state: String) throws -> String {
        guard !state.isEmpty,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == scheme, parts.host == nil, parts.port == nil, parts.user == nil,
              parts.password == nil, parts.fragment == nil, parts.percentEncodedPath == Self.redirectPath,
              let items = parts.queryItems else { throw GoogleAuthError.invalidCallback }
        let fields = Dictionary(grouping: items, by: \.name)
        guard fields.values.allSatisfy({ $0.count == 1 }),
              fields["state"]?.first?.value == state else { throw GoogleAuthError.invalidCallback }
        if let issuer = fields["iss"], issuer.first?.value != "https://accounts.google.com" {
            throw GoogleAuthError.invalidCallback
        }
        if fields["error"] != nil {
            throw fields["error"]?.first?.value == "access_denied" ? GoogleAuthError.canceled : .missingGrant
        }
        guard let code = fields["code"]?.first?.value, !code.isEmpty else { throw GoogleAuthError.invalidCallback }
        return code
    }

    func exchange(code: String, verifier: String) -> URLRequest {
        form(["client_id": clientID, "redirect_uri": redirect, "grant_type": "authorization_code",
              "code": code, "code_verifier": verifier])
    }

    func refresh(_ token: String) -> URLRequest {
        form(["client_id": clientID, "refresh_token": token, "grant_type": "refresh_token"])
    }

    /// Encode '+' and '&' as well as spaces. Query encoding alone is not form encoding.
    private func form(_ fields: [String: String]) -> URLRequest {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let encoded = fields.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }
        request.httpBody = Data(encoded.joined(separator: "&").utf8)
        return request
    }

    static func profileRequest(accessToken: String) -> URLRequest {
        var request = URLRequest(url: profileURL)
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        return request
    }

    struct Tokens: Decodable, Sendable {
        let access_token: String
        let refresh_token: String?
        let token_type: String
        let expires_in: Int
        let scope: String?
    }

    static func tokens(from data: Data, status: Int, connecting: Bool) throws -> Tokens {
        guard status == 200 else {
            if status == 429 || status >= 500 { throw GoogleAuthError.unavailable }
            struct Denial: Decodable { let error: String }
            if (try? JSONDecoder().decode(Denial.self, from: data).error) == "invalid_grant" {
                throw GoogleAuthError.missingGrant
            }
            throw GoogleAuthError.response
        }
        guard let result = try? JSONDecoder().decode(Tokens.self, from: data),
              result.token_type.lowercased() == "bearer",
              result.expires_in > 0, !result.access_token.isEmpty,
              result.access_token.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw GoogleAuthError.response }
        if let granted = result.scope, !granted.split(separator: " ").contains(Substring(scope)) {
            throw GoogleAuthError.missingGrant
        }
        if connecting && (result.refresh_token ?? "").isEmpty { throw GoogleAuthError.noRefreshToken }
        if result.refresh_token?.isEmpty == true { throw GoogleAuthError.response }
        return result
    }

    static func primaryAddress(from data: Data, status: Int, expected: String? = nil) throws -> String {
        struct Profile: Decodable { let emailAddress: String }
        if status == 401 || status == 403 { throw GoogleAuthError.missingGrant }
        guard status == 200, let profile = try? JSONDecoder().decode(Profile.self, from: data),
              profile.emailAddress.utf8.allSatisfy({ (33...126).contains($0) }),
              profile.emailAddress.split(separator: "@", omittingEmptySubsequences: false).count == 2,
              !profile.emailAddress.hasPrefix("@"), !profile.emailAddress.hasSuffix("@")
        else { throw GoogleAuthError.response }
        let address = profile.emailAddress.lowercased()
        if let expected, address != expected.lowercased() { throw GoogleAuthError.identityChanged }
        return address
    }
}

/// Only one token exchange may own a given account at a time. A late response
/// must never restore a disconnected account or overwrite a newer login.
@MainActor
final class GoogleAccessCache {
    private struct Access {
        let token: String
        let expiration: Date
    }
    private var access: [String: Access] = [:]
    private var refreshes: [String: (id: UUID, work: Task<String, Error>)] = [:]

    func replace(_ grant: GoogleOAuth.Tokens, for email: String) {
        invalidate(email)
        cache(grant, for: email.lowercased())
    }

    func reject(_ token: String, for email: String) {
        let address = email.lowercased()
        if access[address]?.token == token { access[address] = nil }
    }

    func invalidate(_ email: String) {
        let address = email.lowercased()
        refreshes.removeValue(forKey: address)?.work.cancel()
        access[address] = nil
    }

    private func cache(_ grant: GoogleOAuth.Tokens, for address: String) {
        access[address] = Access(token: grant.access_token,
                                 expiration: Date().addingTimeInterval(TimeInterval(grant.expires_in)))
    }

    func token(for email: String, load: @escaping @MainActor () async throws -> GoogleOAuth.Tokens,
               persist: @escaping @MainActor (String) throws -> Void) async throws -> String {
        try Task.checkCancellation()
        let address = email.lowercased()
        if let existing = access[address], existing.expiration.timeIntervalSinceNow > 90 {
            return existing.token
        }
        let work: Task<String, Error>
        if let active = refreshes[address] {
            work = active.work
        } else {
            let id = UUID()
            work = Task { @MainActor () throws -> String in
                defer {
                    if refreshes[address]?.id == id { refreshes[address] = nil }
                }
                try Task.checkCancellation()
                let grant = try await load()
                guard refreshes[address]?.id == id else { throw GoogleAuthError.identityChanged }
                if let rotated = grant.refresh_token { try persist(rotated) }
                cache(grant, for: address)
                return grant.access_token
            }
            refreshes[address] = (id, work)
        }
        let result = try await work.value
        try Task.checkCancellation()
        guard access[address]?.token == result else { throw GoogleAuthError.identityChanged }
        return result
    }
}
