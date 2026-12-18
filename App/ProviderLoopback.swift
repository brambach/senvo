#if os(macOS)
import AppKit
import Network
import CryptoKit
import Security

/// Only accept 127.0.0.1 callbacks. Network.framework calls all handlers on .main.
/// Invalid browser probes do not consume the pending sign-in attempt.
@MainActor
final class ProviderLoopback {
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var timeout: Task<Void, Never>?
    private var pending: CheckedContinuation<(ProviderOAuth, ProviderOAuth.Exchange), Error>?
    private var attempt: ProviderOAuth?

    private func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ProviderFailure.callback
        }
        return ProviderOAuth.encode(Data(bytes))
    }

    func run(host: String, previous: String?) async throws -> (ProviderOAuth, ProviderOAuth.Exchange) {
        let settings = NWParameters.tcp
        settings.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: settings, on: .any)
        listener = server
        defer { withExtendedLifetime(self) {} }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                timeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 180_000_000_000) }
                    catch { return }
                    self?.finish(.failure(ProviderFailure.callback))
                }
                server.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self, self.pending != nil else { return }
                        switch state {
                        case .ready: self.begin(host: host, previous: previous)
                        case .failed: self.finish(.failure(ProviderFailure.callback))
                        default: break
                        }
                    }
                }
                server.newConnectionHandler = { [weak self] channel in
                    Task { @MainActor in
                        guard let self, self.pending != nil, self.connections.count < 8 else {
                            channel.cancel()
                            return
                        }
                        self.connections[ObjectIdentifier(channel)] = channel
                        channel.start(queue: .main)
                        self.receive(channel, data: Data())
                        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                            self?.close(channel)
                        }
                    }
                }
                server.start(queue: .main)
                if Task.isCancelled { finish(.failure(CancellationError())) }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func begin(host: String, previous: String?) {
        guard attempt == nil, let port = listener?.port else { return }
        do {
            let flow = try ProviderOAuth(hostID: host, previousID: previous, state: random(),
                                         nonce: random(), verifier: random(), port: port.rawValue)
            attempt = flow
            let challenge = ProviderOAuth.encode(Data(SHA256.hash(data: Data(flow.verifier.utf8))))
            guard NSWorkspace.shared.open(try flow.authorize(challenge: challenge)) else {
                throw ProviderFailure.callback
            }
        } catch { finish(.failure(ProviderFailure.callback)) }
    }

    private func receive(_ channel: NWConnection, data: Data) {
        channel.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] chunk, _, complete, error in
            Task { @MainActor in
                guard let self, let attempt = self.attempt, self.pending != nil,
                      let chunk, error == nil, data.count + chunk.count <= 16384 else {
                    self?.close(channel)
                    return
                }
                let buffer = data + chunk
                guard let header = String(data: buffer, encoding: .utf8),
                      header.contains("\r\n\r\n") else {
                    if complete { self.close(channel) }
                    else { self.receive(channel, data: buffer) }
                    return
                }
                let result: Result<(ProviderOAuth, ProviderOAuth.Exchange), Error>
                do { result = .success((attempt, try attempt.parse(header))) }
                catch ProviderFailure.denied { result = .failure(ProviderFailure.denied) }
                catch { self.close(channel); return }

                let message = "Return to Senvo to check sign-in status. You can close this tab."
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\n"
                    + "Cache-Control: no-store\r\nConnection: close\r\n"
                    + "Content-Length: \(message.utf8.count)\r\n\r\n" + message
                self.connections[ObjectIdentifier(channel)] = nil
                channel.send(content: Data(reply.utf8), completion: .contentProcessed { _ in channel.cancel() })
                self.finish(result)
            }
        }
    }

    private func close(_ channel: NWConnection) {
        connections[ObjectIdentifier(channel)] = nil
        channel.cancel()
    }

    private func finish(_ result: Result<(ProviderOAuth, ProviderOAuth.Exchange), Error>) {
        guard let current = pending else { return }
        pending = nil
        timeout?.cancel()
        listener?.cancel()
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        current.resume(with: result)
    }
}

enum ProviderIdentity {
    /// SecKey expects PKCS#1 DER for public RSA keys.
    private static func tlv(_ tag: UInt8, _ data: Data) -> Data {
        let n = data.count
        let length: [UInt8]
        if n < 128 { length = [UInt8(n)] }
        else if n < 256 { length = [0x81, UInt8(n)] }
        else { length = [0x82, UInt8(n >> 8), UInt8(n & 255)] }
        return Data([tag] + length) + data
    }

    private static func integer(_ data: Data) -> Data {
        let positive = (data.first ?? 0) >= 128 ? Data([0]) + data : data
        return tlv(0x02, positive)
    }

    static func verify(_ jwt: String, jwks: Data) throws -> Data {
        struct Header: Decodable { let alg, kid: String }
        struct Keys: Decodable {
            struct JWK: Decodable { let kid, kty, alg, use, n, e: String? }
            let keys: [JWK]
        }
        let parts = jwt.components(separatedBy: ".")
        guard parts.count == 3,
              let header = try? JSONDecoder().decode(Header.self, from: ProviderOAuth.decode(parts[0])),
              !header.kid.isEmpty, header.alg == "RS256",
              let list = try? JSONDecoder().decode(Keys.self, from: jwks),
              let jwk = list.keys.first(where: { $0.kid == header.kid && $0.kty == "RSA" }),
              jwk.alg == nil || jwk.alg == "RS256", jwk.use == nil || jwk.use == "sig",
              let n = jwk.n, let e = jwk.e else { throw ProviderFailure.invalidIdentity }
        let modulus = try ProviderOAuth.decode(n)
        let exponent = try ProviderOAuth.decode(e)
        guard (256...1024).contains(modulus.count), exponent.count <= 8 else {
            throw ProviderFailure.invalidIdentity
        }
        let encoded = tlv(0x30, integer(modulus) + integer(exponent))
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                         kSecAttrKeyClass as String: kSecAttrKeyClassPublic]
        let message = Data((parts[0] + "." + parts[1]).utf8)
        let signature = try ProviderOAuth.decode(parts[2])
        guard let key = SecKeyCreateWithData(encoded as CFData, attributes as CFDictionary, nil),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, message as CFData,
                                    signature as CFData, nil) else { throw ProviderFailure.invalidIdentity }
        return try ProviderOAuth.decode(parts[1])
    }
}
#endif
