import Foundation

/// The T3 Code server's origin. Plain HTTP is accepted only where the traffic never leaves the Mac.
struct T3ServerAddress: Equatable, Sendable {
    let url: URL

    init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let components = URLComponents(string: text), let host = components.host, !host.isEmpty,
            let scheme = components.scheme?.lowercased(),
            scheme == "https" || (scheme == "http" && Self.isLoopback(host))
        else { return nil }
        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host.lowercased()
        origin.port = components.port
        guard let url = origin.url else { return nil }
        self.url = url
    }

    var text: String { url.absoluteString }

    /// The name shown for the server until it has told us its own.
    var host: String { url.host() ?? text }

    func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents()
        components.scheme = url.scheme
        components.host = url.host()
        components.port = url.port
        components.percentEncodedPath = path
        if !query.isEmpty { components.queryItems = query }
        return components.url ?? url
    }

    var socket: URL {
        var components = URLComponents()
        components.scheme = url.scheme == "http" ? "ws" : "wss"
        components.host = url.host()
        components.port = url.port
        components.path = "/ws"
        components.queryItems = [
            URLQueryItem(name: "orchestrationProtocol", value: "\(T3Wire.protocolVersion)")
        ]
        return components.url ?? url
    }

    private static func isLoopback(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
    }
}

/// What the pairing field accepts: a whole `…/pair#token=…` link, or the bare code.
struct T3PairingInput: Equatable, Sendable {
    let address: T3ServerAddress?
    let code: String

    init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard text.contains("://") else {
            guard !text.contains(where: \.isWhitespace) else { return nil }
            address = nil
            code = text
            return
        }
        guard let components = URLComponents(string: text) else { return nil }
        var values = URLComponents()
        values.percentEncodedQuery = components.percentEncodedFragment
        let items = (values.queryItems ?? []) + (components.queryItems ?? [])
        guard let token = items.first(where: { $0.name == "token" })?.value, !token.isEmpty else {
            return nil
        }
        // A hosted pairing page names the real server in `host`.
        let host = items.first { $0.name == "host" }?.value
        address = T3ServerAddress(host ?? text)
        code = token
    }
}
