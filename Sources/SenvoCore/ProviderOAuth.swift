import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ProviderOAuth {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let grant = "chatgpt.tokens.use.direct"
    static let first = "dynamic_agent_client"
    let hostID: String
    let previousID: String?
    let state: String
    let nonce: String
    let verifier: String
    let port: UInt16
    var redirect: String { "http://127.0.0.1:\(port)/auth/callback" }

    static func form(_ fields: [String: String]) -> String {
        let chars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return fields.keys.sorted().map { key in
            key + "=" + (fields[key]?.addingPercentEncoding(withAllowedCharacters: chars) ?? "")
        }.joined(separator: "&")
    }

    func authorize(challenge: String) throws -> URL {
        var fields = [
            "client_id": previousID ?? Self.first, "ext_agent_host_id": hostID,
            "response_type": "code", "redirect_uri": redirect,
            "scope": "openid profile email offline_access resource.invoke " + Self.grant,
            "resource": Self.resource, "state": state, "nonce": nonce,
            "code_challenge_method": "S256", "code_challenge": challenge
        ]
        if previousID == nil { fields["agent_name_hint"] = "Senvo" }
        guard let url = URL(string: Self.issuer + "/api/accounts/authorize?" + Self.form(fields)) else {
            throw ProviderFailure.callback
        }
        return url
    }

    struct Exchange: Equatable { let client: String; let code: String }

    func parse(_ request: String) throws -> Exchange {
        let lines = request.components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ")
        let hosts = lines.filter { $0.lowercased().hasPrefix("host:") }
        guard hosts.count == 1, hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == "127.0.0.1:\(port)",
              first.count == 3, first[0] == "GET", first[2].hasPrefix("HTTP/1."),
              first[1].hasPrefix("/auth/callback?"),
              let parts = URLComponents(string: String(first[1])), parts.fragment == nil,
              let items = parts.queryItems else { throw ProviderFailure.callback }
        var params = [String: String]()
        for item in items {
            guard params[item.name] == nil else { throw ProviderFailure.callback }
            params[item.name] = item.value ?? ""
        }
        guard params["state"] == state, params["iss"] == nil || params["iss"] == Self.issuer else {
            throw ProviderFailure.callback
        }
        if params["error"] != nil { throw ProviderFailure.denied }
        guard let id = params["client_id"] ?? previousID, !id.isEmpty, id != Self.first,
              previousID == nil || previousID == id,
              let code = params["code"], !code.isEmpty else { throw ProviderFailure.callback }
        return Exchange(client: id, code: code)
    }

    private static func post(_ fields: [String: String], revoke: Bool = false) -> URLRequest {
        let path = revoke ? "/api/accounts/oauth/revoke" : "/api/accounts/oauth/token"
        var request = URLRequest(url: URL(string: issuer + path)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form(fields).utf8)
        return request
    }

    func redeem(_ exchange: Exchange) -> URLRequest {
        Self.post(["grant_type": "authorization_code", "code": exchange.code, "client_id": exchange.client,
                   "redirect_uri": redirect, "resource": Self.resource, "code_verifier": verifier])
    }

    static func refresh(client: String, token: String) -> URLRequest {
        post(["grant_type": "refresh_token", "client_id": client, "refresh_token": token, "resource": resource])
    }

    static func revoke(client: String, token: String) -> URLRequest {
        post(["token": token, "client_id": client, "token_type_hint": "refresh_token"], revoke: true)
    }

    struct Tokens: Decodable {
        let access_token: String
        let expires_in: Int
        let token_type: String
        let refresh_token, id_token, scope: String?
        func validate(isRefresh: Bool) throws {
            try ProviderWire.validateSecret(access_token)
            guard token_type.lowercased() == "bearer", expires_in > 0 else { throw ProviderFailure.expired }
            if !isRefresh || scope != nil {
                guard scope?.split(separator: " ").contains(Substring(ProviderOAuth.grant)) == true else {
                    throw ProviderFailure.scope
                }
            }
            if !isRefresh || refresh_token != nil {
                guard let token = refresh_token, !token.isEmpty else { throw ProviderFailure.expired }
            }
        }
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ input: String) throws -> Data {
        var raw = input.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        raw += String(repeating: "=", count: (4 - raw.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: raw), !data.isEmpty, encode(data) == input else {
            throw ProviderFailure.invalidIdentity
        }
        return data
    }

    /// This validator handles claims only. The caller must verify the RS256 signature first.
    func claims(_ data: Data, client: String, now: Date, subject: String?) throws -> (String, String?) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["iss"] as? String == Self.issuer, obj["nonce"] as? String == nonce,
              let sub = obj["sub"] as? String, !sub.isEmpty, subject == nil || subject == sub,
              let exp = obj["exp"] as? Double, exp > now.timeIntervalSince1970 else {
            throw ProviderFailure.invalidIdentity
        }
        let audiences = obj["aud"] as? [String] ?? [obj["aud"] as? String ?? ""]
        guard audiences.contains(client),
              (audiences.count == 1 && obj["azp"] == nil) || obj["azp"] as? String == client else {
            throw ProviderFailure.invalidIdentity
        }
        return (sub, obj["email_verified"] as? Bool == true ? obj["email"] as? String : nil)
    }
}
