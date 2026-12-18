import XCTest
@testable import SenvoCore

final class GoogleOAuthTests: XCTestCase {
    private let clientID = "123-synthetic.apps.googleusercontent.com"
    private let scheme = "com.googleusercontent.apps.123-synthetic"
    private var client: GoogleOAuth { GoogleOAuth(clientID: clientID, schemes: [scheme])! }

    func testConfigurationRequiresRegisteredMatchingScheme() {
        XCTAssertNil(GoogleOAuth(clientID: clientID, schemes: []))
        XCTAssertNil(GoogleOAuth(clientID: clientID, schemes: [scheme + "x"]))
        XCTAssertNil(GoogleOAuth(clientID: "", schemes: [""]))
        XCTAssertNil(GoogleOAuth(clientID: "$(SENVO_GOOGLE_CLIENT_ID)", schemes: [scheme]))
        XCTAssertNil(GoogleOAuth(clientID: "../12.apps.googleusercontent.com", schemes: [scheme]))
        XCTAssertNotNil(GoogleOAuth(clientID: clientID, schemes: ["another", scheme]))
    }

    func testAuthorizationOnlyRequestsGmailModify() throws {
        let request = try client.authorizationURL(state: "unique", challenge: "synthetic")
        XCTAssertEqual(request.scheme, "https")
        XCTAssertEqual(request.host, "accounts.google.com")
        XCTAssertEqual(request.path, "/o/oauth2/v2/auth")
        let items = try XCTUnwrap(URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems)
        let params = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(params["client_id"], clientID)
        XCTAssertEqual(params["scope"], "https://www.googleapis.com/auth/gmail.modify")
        XCTAssertEqual(params["redirect_uri"], scheme + ":/oauth2redirect")
        XCTAssertEqual(params["code_challenge_method"], "S256")
        XCTAssertEqual(params["code_challenge"], "synthetic")
        XCTAssertEqual(params["state"], "unique")
        XCTAssertEqual(params["response_type"], "code")
        XCTAssertEqual(params["access_type"], "offline")
        XCTAssertNil(params["code_verifier"])
        XCTAssertNil(params["client_secret"])
    }

    func testCallbackRequiresExactDestinationIssuerStateAndSingleCode() throws {
        let path = client.redirect
        let url = try XCTUnwrap(URL(string: path + "?state=mine&iss=https%3A%2F%2Faccounts.google.com&code=x%2By%2Fz"))
        XCTAssertEqual(try client.validatedCode(url, state: "mine"), "x+y/z")
        let rejected = [
            scheme + "://evil.example/oauth2redirect?state=mine&code=x",
            "other:/oauth2redirect?state=mine&code=x",
            path + "/extra?state=mine&code=x",
            path + "?state=other&code=x",
            path + "?code=x",
            path + "?state=mine&code=",
            path + "?state=mine&code=x&code=y",
            path + "?state=mine&state=other&code=x",
            path + "?state=mine&iss=https%3A%2F%2Fexample.com&code=x",
            path + "?state=mine&code=x#fragment",
            path + "?state=mine&error=access_denied&code=x"
        ]
        for candidate in rejected {
            let input = try XCTUnwrap(URL(string: candidate))
            XCTAssertThrowsError(try client.validatedCode(input, state: "mine"), candidate)
        }
    }

    func testSecretsStayInFormBodyAndSpecialBytesAreEscaped() throws {
        let request = client.exchange(code: "x&+=%# /", verifier: "private_verifier")
        XCTAssertEqual(request.url?.absoluteString, "https://oauth2.googleapis.com/token")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("code=x%26%2B%3D%25%23%20%2F"))
        XCTAssertTrue(body.contains("code_verifier=private_verifier"))
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertFalse(body.contains("client_secret"))
        let refresh = client.refresh("synthetic/+&")
        XCTAssertNil(refresh.url?.query)
        let refreshBody = String(decoding: try XCTUnwrap(refresh.httpBody), as: UTF8.self)
        XCTAssertTrue(refreshBody.contains("grant_type=refresh_token"))
        XCTAssertTrue(refreshBody.contains("refresh_token=synthetic%2F%2B%26"))
        XCTAssertFalse(refreshBody.contains("client_secret"))
    }

    func testTokenResponsesRejectInvalidGrantsAndInsufficientPermissions() throws {
        let payload = #"{"token_type":"Bearer","expires_in":3600,"access_token":"demo_access"}"#
        let body = Data(payload.utf8)
        XCTAssertThrowsError(try GoogleOAuth.tokens(from: body, status: 200, connecting: true)) {
            XCTAssertEqual($0 as? GoogleAuthError, .noRefreshToken)
        }
        let refreshed = try GoogleOAuth.tokens(from: body, status: 200, connecting: false)
        XCTAssertEqual(refreshed.access_token, "demo_access")
        XCTAssertNil(refreshed.refresh_token)
        let grant = Data(#"{"token_type":"bearer","expires_in":3600,"access_token":"access","refresh_token":"rotate","scope":"https://www.googleapis.com/auth/gmail.modify"}"#.utf8)
        XCTAssertEqual(try GoogleOAuth.tokens(from: grant, status: 200, connecting: true).refresh_token, "rotate")
        let less = Data(#"{"token_type":"Bearer","expires_in":3600,"access_token":"access","scope":"https://www.googleapis.com/auth/gmail.modify.other"}"#.utf8)
        XCTAssertThrowsError(try GoogleOAuth.tokens(from: less, status: 200, connecting: false)) {
            XCTAssertEqual($0 as? GoogleAuthError, .missingGrant)
        }
        XCTAssertThrowsError(try GoogleOAuth.tokens(from: Data(#"{"error":"invalid_grant"}"#.utf8), status: 400, connecting: false)) {
            XCTAssertEqual($0 as? GoogleAuthError, .missingGrant)
        }
        for invalid in [payload.replacingOccurrences(of: "Bearer", with: "DPoP"),
                        payload.replacingOccurrences(of: "3600", with: "0"),
                        payload.replacingOccurrences(of: "demo_access", with: "invalid token"), "{}"] {
            XCTAssertThrowsError(try GoogleOAuth.tokens(from: Data(invalid.utf8), status: 200, connecting: false))
        }
    }

    func testVerifiedProfileMustMatchAccountOnRefresh() throws {
        let request = GoogleOAuth.profileRequest(accessToken: "synthetic")
        XCTAssertEqual(request.url?.absoluteString, "https://gmail.googleapis.com/gmail/v1/users/me/profile")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic")
        let body = Data(#"{"emailAddress":"Jamie@studio.example"}"#.utf8)
        XCTAssertEqual(try GoogleOAuth.primaryAddress(from: body, status: 200), "jamie@studio.example")
        XCTAssertThrowsError(try GoogleOAuth.primaryAddress(from: body, status: 200, expected: "jamie@home.example")) {
            XCTAssertEqual($0 as? GoogleAuthError, .identityChanged)
        }
        XCTAssertThrowsError(try GoogleOAuth.primaryAddress(from: body, status: 401))
        XCTAssertThrowsError(try GoogleOAuth.primaryAddress(from: Data(#"{"emailAddress":"@invalid"}"#.utf8), status: 200))
    }
}

final class GoogleAccessCacheTests: XCTestCase {
    private let work = "jamie@studio.example"
    private let home = "jamie@home.example"

    private func grant(_ value: String, lifetime: Int = 3600) -> GoogleOAuth.Tokens {
        GoogleOAuth.Tokens(access_token: value, refresh_token: "next-" + value,
                           token_type: "Bearer", expires_in: lifetime, scope: GoogleOAuth.scope)
    }

    @MainActor
    func testOverlappingRefreshCoalescesAndKeepsAccountIdentity() async throws {
        let cache = GoogleAccessCache()
        cache.replace(grant("home"), for: home)
        var count = 0
        var rotations: [String] = []
        let calls = (0..<12).map { i in
            Task { @MainActor in
                try await cache.token(for: i.isMultiple(of: 2) ? self.work : self.work.uppercased()) {
                    count += 1
                    await Task.yield()
                    return self.grant("work")
                } persist: { rotations.append($0) }
            }
        }
        for call in calls {
            let result = try await call.value
            XCTAssertEqual(result, "work")
        }
        let personal = try await cache.token(for: home, load: { throw GoogleAuthError.unavailable }, persist: { _ in XCTFail() })
        XCTAssertEqual(personal, "home")
        XCTAssertEqual(count, 1)
        XCTAssertEqual(rotations, ["next-work"])
    }

    @MainActor
    func testDisconnectDuringRefreshPreventsLateWrite() async throws {
        let cache = GoogleAccessCache()
        let barrier = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let call = Task { @MainActor in
            try await cache.token(for: self.work) {
                await withCheckedContinuation { pause in
                    barrier.continuation.yield(pause)
                    barrier.continuation.finish()
                }
                return self.grant("stale")
            } persist: { _ in XCTFail("A canceled refresh persisted a credential") }
        }
        var signals = barrier.stream.makeAsyncIterator()
        let paused = await signals.next()
        let continuation = try XCTUnwrap(paused)
        cache.invalidate(work)
        cache.replace(grant("replacement"), for: work)
        continuation.resume()
        do {
            _ = try await call.value
            XCTFail("The old token escaped after sign-out")
        } catch {
            XCTAssertEqual(error as? GoogleAuthError, .identityChanged)
        }
        let current = try await cache.token(for: work, load: { throw GoogleAuthError.unavailable }, persist: { _ in XCTFail() })
        XCTAssertEqual(current, "replacement")
    }

    @MainActor
    func testExpiryAndFailedRotationDoNotPoisonCache() async throws {
        let cache = GoogleAccessCache()
        cache.replace(grant("expiring", lifetime: 30), for: work)
        do {
            _ = try await cache.token(for: work, load: { self.grant("lost") }, persist: { _ in throw GoogleAuthError.keychain })
            XCTFail("A failed credential write was ignored")
        } catch {
            XCTAssertEqual(error as? GoogleAuthError, .keychain)
        }
        let next = try await cache.token(for: work, load: { self.grant("new") }, persist: { _ in })
        XCTAssertEqual(next, "new")
        cache.reject("expiring", for: work)
        let preserved = try await cache.token(for: work, load: { throw GoogleAuthError.unavailable }, persist: { _ in XCTFail() })
        XCTAssertEqual(preserved, "new")
        cache.reject("new", for: work)
        let refreshed = try await cache.token(for: work, load: { self.grant("after-401") }, persist: { _ in })
        XCTAssertEqual(refreshed, "after-401")
    }
}
