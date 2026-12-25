import Foundation

/// Why the server could not be used, in the terms the user can act on.
enum T3Failure: Error, Equatable, Sendable {
    case unreachable
    /// The access ran out, was revoked, or its key is gone; only pairing again helps.
    case accessEnded
    /// The Keychain would not hand over the access, or would not keep it.
    case keychain
    case badPairingCode
    case notAllowed
    case threadMissing
    case incompatible
    /// The connection broke or went quiet.
    case dropped
    case unexpected(status: Int)

    /// Trying again by itself cannot help with these.
    var needsUser: Bool {
        switch self {
        case .accessEnded, .keychain, .badPairingCode, .notAllowed, .threadMissing, .incompatible: true
        case .unreachable, .dropped, .unexpected: false
        }
    }

    static func reading(status: Int) -> T3Failure {
        switch status {
        case 401: .accessEnded
        case 403: .notAllowed
        case 404: .threadMissing
        case 426: .incompatible
        default: .unexpected(status: status)
        }
    }

    var message: String {
        switch self {
        case .unreachable:
            String(
                localized:
                    "The T3 Code server doesn’t answer. Check that it runs and that this Mac can reach it.")
        case .accessEnded:
            String(localized: "Access to T3 Code has ended. Pair this Mac again in Settings.")
        case .keychain:
            String(localized: "Tinycast couldn’t use the Keychain, where its access to T3 Code is kept.")
        case .badPairingCode:
            String(
                localized:
                    "The pairing code isn’t valid. Codes work once and expire quickly, so make a new one.")
        case .notAllowed:
            String(localized: "This pairing may not read and send messages. Pair this Mac again in Settings.")
        case .threadMissing:
            String(localized: "The chosen thread no longer exists. Pick another one in Settings.")
        case .incompatible:
            String(localized: "This T3 Code server uses a version Tinycast can’t talk to.")
        case .dropped:
            String(localized: "The connection to T3 Code was lost.")
        case .unexpected(let status):
            String(localized: "The T3 Code server answered with an error (\(status)).")
        }
    }
}
