import CryptoKit
import Foundation

/// The server's HTTP side: pairing, keeping access alive, and the list of threads.
struct T3Client: Sendable {
    let transport: any T3Transport
    var now: @Sendable () -> Date = { Date() }

    private struct Grant: Decodable {
        let token: String
        let type: String
        let lifetime: TimeInterval

        enum CodingKeys: String, CodingKey {
            case token = "access_token"
            case type = "token_type"
            case lifetime = "expires_in"
        }
    }
    private struct Descriptor: Decodable {
        let label: String?
        let orchestrationProtocolVersion: Int?
    }

    /// The server's own name, or nil where it has none. Throws when it is no usable T3 Code server.
    func serverName(at address: T3ServerAddress) async throws -> String? {
        let request = URLRequest(url: address.endpoint("/.well-known/t3/environment"))
        let descriptor: Descriptor = try await read(request)
        guard descriptor.orchestrationProtocolVersion == T3Wire.protocolVersion else {
            throw T3Failure.incompatible
        }
        return descriptor.label
    }

    /// Trades a one-time code for access that can read threads and send messages, and nothing else.
    func pair(
        with address: T3ServerAddress, code: String, clientName: String
    ) async throws -> T3Credential {
        let key = P256.Signing.PrivateKey()
        do {
            return try await exchange(
                [
                    "subject_token": code,
                    "subject_token_type": "urn:t3:params:oauth:token-type:environment-bootstrap",
                    "scope": T3Wire.scopes,
                    "client_label": clientName,
                    "client_device_type": "desktop",
                    "client_os": "macOS"
                ], at: address, key: key)
        } catch T3Failure.accessEnded {
            throw T3Failure.badPairingCode
        } catch T3Failure.unexpected(status: 400) {
            // The code is real but was made without the two permissions the chat needs.
            throw T3Failure.notAllowed
        }
    }

    /// A new token for the same access. The one before it keeps working until its own end.
    func renew(_ credential: T3Credential, at address: T3ServerAddress) async throws -> T3Credential {
        guard let key = try? credential.signingKey else { throw T3Failure.accessEnded }
        return try await exchange(
            [
                "subject_token": credential.token,
                "subject_token_type": "urn:ietf:params:oauth:token-type:access_token"
            ], at: address, key: key)
    }

    func threads(at address: T3ServerAddress, with credential: T3Credential) async throws -> T3ThreadList {
        let url = address.endpoint(
            "/api/orchestration/shell",
            query: [
                URLQueryItem(name: "omitIdleSubagents", value: "true"),
                URLQueryItem(name: "omitOlderSettled", value: "true")
            ])
        return try await read(try authorized(URLRequest(url: url), with: credential))
    }

    func openSocket(at address: T3ServerAddress, with credential: T3Credential) throws -> any T3Socket {
        try transport.openSocket(try authorized(URLRequest(url: address.socket), with: credential))
    }

    private func authorized(_ request: URLRequest, with credential: T3Credential) throws -> URLRequest {
        guard let url = request.url, let key = try? credential.signingKey else {
            throw T3Failure.accessEnded
        }
        var request = request
        let proof = try T3Proof.make(
            method: request.httpMethod ?? "GET", url: url, token: credential.token, key: key, now: now())
        request.setValue("DPoP \(credential.token)", forHTTPHeaderField: "Authorization")
        request.setValue(proof, forHTTPHeaderField: "DPoP")
        request.setValue("\(T3Wire.protocolVersion)", forHTTPHeaderField: T3Wire.protocolHeader)
        return request
    }

    private func exchange(
        _ fields: [String: String], at address: T3ServerAddress, key: P256.Signing.PrivateKey
    ) async throws -> T3Credential {
        let url = address.endpoint("/oauth/token")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(
            try T3Proof.make(method: "POST", url: url, token: nil, key: key, now: now()),
            forHTTPHeaderField: "DPoP")
        let fixed = [
            "grant_type": "urn:ietf:params:oauth:grant-type:token-exchange",
            "requested_token_type": "urn:ietf:params:oauth:token-type:access_token"
        ]
        request.httpBody = Self.form(fields.merging(fixed) { field, _ in field })
        let sent = now()
        let grant: Grant = try await read(request)
        // A token without the key's protection could not be renewed, and would leak more easily.
        guard grant.type.caseInsensitiveCompare("DPoP") == .orderedSame else { throw T3Failure.incompatible }
        return T3Credential(
            token: grant.token, expiresAt: sent.addingTimeInterval(grant.lifetime), key: key)
    }

    private func read<Value: Decodable>(_ request: URLRequest) async throws -> Value {
        let data: Data
        let status: Int
        do {
            (data, status) = try await transport.response(to: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw T3Failure.unreachable
        }
        guard status == 200 else { throw T3Failure.reading(status: status) }
        guard let value = try? JSONDecoder.t3.decode(Value.self, from: data) else {
            throw T3Failure.incompatible
        }
        return value
    }

    static func form(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }
        return Data(encoded.joined(separator: "&").utf8)
    }
}
