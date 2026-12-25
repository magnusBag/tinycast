import CryptoKit
import Foundation
import Observation
import Synchronization
import Testing

@testable import Tinycast

/// A chat with its server, clock, waits and Keychain all in the test's hands.
@MainActor
final class T3Bench {
    final class Vault: Sendable {
        let stored = Mutex<[String: T3Credential]>([:])

        var credentials: T3CredentialStore {
            T3CredentialStore(
                load: { id in self.stored.withLock { $0[id] } },
                save: { credential, id in self.stored.withLock { $0[id] = credential } },
                remove: { id in self.stored.withLock { $0[id] = nil } })
        }
    }

    let server = FakeT3Server()
    let waits = ControlledWaits()
    let vault = Vault()
    let clock = ClockBox()
    let scratch: ScratchDirectory
    let chat: T3ChatManager
    let target: T3ChatTarget

    final class ClockBox: Sendable {
        let now = Mutex(Date(timeIntervalSince1970: 1_767_000_000))
    }

    init(tokenLifetime: TimeInterval = 3_600) throws {
        scratch = try ScratchDirectory("t3")
        target = T3ChatTarget(
            address: try #require(T3ServerAddress("https://t3.example.test")), pairingID: "pairing",
            threadID: T3Sample.thread)
        let (vault, clock, waits) = (vault, clock, waits)
        let now: @Sendable () -> Date = { clock.now.withLock { $0 } }
        vault.stored.withLock {
            $0["pairing"] = T3Credential(
                token: "first", expiresAt: now().addingTimeInterval(tokenLifetime), key: .init())
        }
        chat = T3ChatManager(
            environment: .init(
                client: T3Client(transport: server, now: now),
                credentials: vault.credentials,
                outbox: T3OutboxStore(file: scratch.url.appending(path: "outbox.json")),
                now: now, pause: { try await waits.suspend(for: $0) }))
    }

    func grantRenewals() {
        server.answer(
            "/oauth/token", ["access_token": "renewed", "token_type": "DPoP", "expires_in": 3_600])
    }

    /// Connects and brings the chat up to date with `snapshot`.
    @discardableResult
    func connect(_ snapshot: String = T3Sample.snapshot()) async throws -> FakeT3Socket {
        chat.use(target)
        let socket = try await server.nextSocket()
        _ = try await socket.nextRequest()
        socket.chunk("1", snapshot, T3Sample.synchronized)
        await until { self.chat.status == .live }
        return socket
    }

    func until(_ condition: @escaping @MainActor @Sendable () -> Bool) async {
        for await isTrue in Observations({ condition() }) where isTrue { return }
    }

    /// Lets one pause of this length pass; the others keep waiting.
    func pass(_ duration: Duration) async throws {
        while true {
            let wait = try await waits.next()
            guard wait.duration == duration else { continue }
            return wait.release()
        }
    }
}
