import XCTest
@testable import SenvoCore

final class ProviderTests: XCTestCase {
    private func attempt(previous: String? = nil) -> ProviderOAuth {
        ProviderOAuth(hostID: "urn:uuid:synthetic", previousID: previous, state: "rnd", nonce: "N123",
                      verifier: "pkce-123!", port: 22345)
    }

    private func callback(_ query: String, host: String = "127.0.0.1:22345") -> String {
        "GET /auth/callback?" + query + " HTTP/1.1\r\nHost: " + host + "\r\n\r\n"
    }

    func testFirstRegistrationAndReturningID() throws {
        let flow = attempt()
        let auth = try flow.authorize(challenge: "X")
        XCTAssertEqual(auth.host, "auth.openai.com")
        XCTAssertTrue(auth.absoluteString.contains("agent_name_hint=Senvo"))
        XCTAssertTrue(auth.absoluteString.contains("client_id=dynamic_agent_client"))
        XCTAssertFalse(auth.absoluteString.contains(flow.verifier))
        let id = "oaiapp_123"
        let result = try flow.parse(callback("client_id=\(id)&state=rnd&code=x%2By"))
        XCTAssertEqual(result.code, "x+y")
        let exchange = flow.redeem(result)
        let form = String(decoding: try XCTUnwrap(exchange.httpBody), as: UTF8.self)
        XCTAssertTrue(form.contains("code=x%2By"))
        XCTAssertTrue(form.contains("client_id=" + id))
        XCTAssertTrue(form.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A22345%2Fauth%2Fcallback"))
        let returning = attempt(previous: id)
        XCTAssertFalse(try returning.authorize(challenge: "Y").absoluteString.contains("agent_name_hint"))
        XCTAssertEqual(try returning.parse(callback("state=rnd&code=ok")).client, id)
        XCTAssertThrowsError(try returning.parse(callback("state=rnd&code=ok&client_id=other")))
    }

    func testRejectInvalidCallbacks() {
        let f = attempt()
        for q in ["state=rnd&code=x", "state=rnd&client_id=x", "state=rnd&code=x&client_id=dynamic_agent_client",
                  "state=bad&client_id=x&code=x", "state=rnd&client_id=x&code=x&state=bad",
                  "state=rnd&client_id=x&code=x&iss=https://example.invalid"] {
            XCTAssertThrowsError(try f.parse(callback(q)))
        }
        XCTAssertThrowsError(try f.parse(callback("state=rnd&code=x&client_id=c", host: "example.org")))
        XCTAssertThrowsError(try f.parse(callback("state=rnd&error=access_denied"))) {
            XCTAssertEqual($0 as? ProviderFailure, .denied)
        }
    }

    func testOIDCClaimsAndEncoding() throws {
        let flow = attempt()
        let now = Date(timeIntervalSince1970: 1000)
        var fields: [String: Any] = ["sub": "abc", "iss": ProviderOAuth.issuer, "exp": 2000, "nonce": "N123",
                                     "aud": "client", "email": "person@example.com"]
        func claims() throws -> (String, String?) {
            try flow.claims(JSONSerialization.data(withJSONObject: fields), client: "client", now: now, subject: "abc")
        }
        XCTAssertNil(try claims().1)
        fields["email_verified"] = true
        XCTAssertEqual(try claims().1, "person@example.com")
        let bad: [String: Any] = ["iss": "https://example.com", "sub": "new", "nonce": "0", "exp": 1000,
                                  "aud": ["client", "other"], "azp": "other"]
        for (key, value) in bad {
            let old = fields[key]
            fields[key] = value
            XCTAssertThrowsError(try claims())
            fields[key] = old
        }
        let data = Data([0xFA, 0xFF])
        XCTAssertEqual(try ProviderOAuth.decode(ProviderOAuth.encode(data)), data)
        XCTAssertThrowsError(try ProviderOAuth.decode("AA=="))
    }

    func testGrantRequiredForInitialAndRotation() throws {
        func token(scope: String?) -> ProviderOAuth.Tokens {
            .init(access_token: "synthetic", expires_in: 500, token_type: "Bearer",
                  refresh_token: "refresh", id_token: "identity", scope: scope)
        }
        XCTAssertThrowsError(try token(scope: "openid").validate(isRefresh: false))
        XCTAssertThrowsError(try token(scope: "openid").validate(isRefresh: true))
        XCTAssertThrowsError(try token(scope: nil).validate(isRefresh: false))
        XCTAssertNoThrow(try token(scope: nil).validate(isRefresh: true))
        XCTAssertNoThrow(try token(scope: "openid chatgpt.tokens.use.direct").validate(isRefresh: false))
        for request in [ProviderOAuth.refresh(client: "my-id", token: "secret"),
                        ProviderOAuth.revoke(client: "my-id", token: "secret")] {
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.host, "auth.openai.com")
            XCTAssertNil(request.url?.query)
            let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
            XCTAssertTrue(body.contains("client_id=my-id"))
            XCTAssertFalse(body.contains("scope="))
        }
    }

    func testProviderRequestIsolation() throws {
        let secret = "synthetic-only"
        let instruction = "Say yes."
        let catalog = #"{"models":[{"slug":"priv","visibility":"private"},{"slug":"ok","visibility":"list"}]}"#
        let name = try ProviderWire.firstModel(Data(catalog.utf8))
        XCTAssertEqual(name, "ok")
        for p in CloudProvider.allCases {
            let req = try ProviderWire.compose(p, token: secret, instruction: instruction, model: name)
            let data = try XCTUnwrap(req.httpBody)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(secret))
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNil(obj["tools"])
            let messages = try XCTUnwrap(obj[p == .claude ? "messages" : "input"] as? [[String: String]])
            XCTAssertEqual(messages, [["role": "user", "content": instruction]])
            switch p {
            case .chatGPT:
                XCTAssertEqual(req.url?.host, "api.openai.com")
                XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer " + secret)
                XCTAssertNil(req.value(forHTTPHeaderField: "x-api-key"))
                XCTAssertEqual(obj["store"] as? Bool, false)
                XCTAssertEqual(obj["stream"] as? Bool, true)
            case .claude:
                XCTAssertEqual(req.url?.host, "api.anthropic.com")
                XCTAssertEqual(req.value(forHTTPHeaderField: "x-api-key"), secret)
                XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
            }
        }
        XCTAssertThrowsError(try ProviderWire.validateSecret("sample\ninjection"))
        XCTAssertThrowsError(try ProviderWire.validateInstruction(" "))
        XCTAssertThrowsError(try ProviderWire.validateInstruction(String(repeating: "x", count: 8001)))
        XCTAssertThrowsError(try ProviderWire.validateStatus(429)) { XCTAssertEqual($0 as? ProviderFailure, .quota) }
        XCTAssertThrowsError(try ProviderWire.validateStatus(302))
    }

    func testStreamCompleteness() throws {
        var stream = ProviderResponseStream()
        try stream.consume("event: response.output_text.delta")
        try stream.consume(#"data: {"type":"response.output_text.delta","delta":"Ça "}"#)
        try stream.consume(#"data: {"type":"response.output_text.delta","delta":"marche."}"#)
        XCTAssertThrowsError(try stream.finish())
        try stream.consume(#"data: {"type":"response.completed","response":{"status":"completed"}}"#)
        XCTAssertEqual(try stream.finish(), "Ça marche.")
        for type in ["response.failed", "response.incomplete", "response.refusal.delta", "error"] {
            var failed = ProviderResponseStream()
            XCTAssertThrowsError(try failed.consume("data: {\"type\":\"\(type)\"}"))
        }
    }

    func testClaudeRejectsTruncatedOrActionResponses() throws {
        let raw = #"{"type":"message","stop_reason":"end_turn","content":[{"type":"text","text":" Hi "}]}"#
        XCTAssertEqual(try ProviderWire.claudeText(Data(raw.utf8)), "Hi")
        XCTAssertThrowsError(try ProviderWire.claudeText(Data(raw.replacingOccurrences(of: "end_turn", with: "max_tokens").utf8)))
        XCTAssertThrowsError(try ProviderWire.claudeText(Data(raw.replacingOccurrences(of: "text", with: "tool_use").utf8)))
    }
}
