import Foundation

/// Where each pairing's access is kept: the Keychain, shared by the main app and Settings' process.
struct T3CredentialStore: Sendable {
    let load: @Sendable (_ pairingID: String) throws -> T3Credential?
    let save: @Sendable (T3Credential, _ pairingID: String) throws -> Void
    let remove: @Sendable (_ pairingID: String) throws -> Void

    static let keychain = T3CredentialStore(
        load: { pairingID in
            guard let stored = try KeychainSecretStore.t3Code.secret(for: pairingID) else { return nil }
            return try? JSONDecoder().decode(T3Credential.self, from: Data(stored.utf8))
        },
        save: { credential, pairingID in
            let encoded = String(decoding: try JSONEncoder().encode(credential), as: UTF8.self)
            try KeychainSecretStore.t3Code.setSecret(encoded, for: pairingID)
        },
        remove: { try KeychainSecretStore.t3Code.removeSecret(for: $0) })
}
