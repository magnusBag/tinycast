import CryptoKit
import Foundation

/// This Mac's access to one server: a token that only works together with the key kept beside it.
struct T3Credential: Codable, Equatable, Sendable {
    /// Renewed this long before the token ends, so an open connection never sees it end.
    static let renewalMargin: TimeInterval = 300

    var token: String
    var expiresAt: Date
    private let key: Data

    init(token: String, expiresAt: Date, key: P256.Signing.PrivateKey) {
        self.token = token
        self.expiresAt = expiresAt
        self.key = key.rawRepresentation
    }

    var signingKey: P256.Signing.PrivateKey {
        get throws { try P256.Signing.PrivateKey(rawRepresentation: key) }
    }

    func needsRenewal(at now: Date) -> Bool {
        expiresAt.timeIntervalSince(now) < Self.renewalMargin
    }
}

/// A DPoP proof (RFC 9449): shows the server that a request comes from the key's owner.
enum T3Proof {
    private struct Header: Encodable {
        struct Key: Encodable {
            let kty = "EC"
            let crv = "P-256"
            let x: String
            let y: String
        }
        let typ = "dpop+jwt"
        let alg = "ES256"
        let jwk: Key
    }
    private struct Claims: Encodable {
        let htm: String
        let htu: String
        let jti: String
        let iat: Int
        let ath: String?
    }

    static func make(
        method: String, url: URL, token: String?, key: P256.Signing.PrivateKey, now: Date,
        id: String = UUID().uuidString
    ) throws -> String {
        let point = key.publicKey.rawRepresentation
        let header = Header(
            jwk: .init(x: base64URL(point.prefix(32)), y: base64URL(point.suffix(32))))
        let claims = Claims(
            htm: method, htu: target(url), jti: id, iat: Int(now.timeIntervalSince1970),
            ath: token.map { base64URL(Data(SHA256.hash(data: Data($0.utf8)))) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let signed = base64URL(try encoder.encode(header)) + "." + base64URL(try encoder.encode(claims))
        let signature = try key.signature(for: Data(signed.utf8))
        return signed + "." + base64URL(signature.rawRepresentation)
    }

    /// The server compares against its HTTP address, so a socket is named by that and has no query.
    private static func target(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.query = nil
        components.fragment = nil
        switch components.scheme {
        case "wss": components.scheme = "https"
        case "ws": components.scheme = "http"
        default: break
        }
        return components.string ?? url.absoluteString
    }

    private static func base64URL(_ data: some DataProtocol) -> String {
        Data(data).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
