import Foundation

/// What the chat connects to.
struct T3ChatTarget: Equatable, Sendable {
    let address: T3ServerAddress
    /// Changes with every pairing, so a new one is taken up even for the same server.
    let pairingID: String
    let threadID: String
}

/// The server this Mac is paired with and the thread the chat opens on. Holds no secret.
struct T3ChatConnection: Codable, Equatable, Sendable {
    /// Names the access in the Keychain, and is new with every pairing.
    var pairingID: String
    var address: String
    var serverName: String?
    var threadID: String?
    var threadTitle: String?

    var target: T3ChatTarget? {
        guard let threadID, let address = T3ServerAddress(address) else { return nil }
        return .init(address: address, pairingID: pairingID, threadID: threadID)
    }

    var displayName: String {
        if let serverName, !serverName.isEmpty { return serverName }
        return T3ServerAddress(address)?.host ?? address
    }
}
