import Foundation
import Observation

/// Pairs with a server and lists its threads for the settings pane. It never opens the chat itself.
@MainActor
@Observable
final class T3SettingsSession {
    enum Threads {
        case loading
        case loaded(T3ThreadList)
        case failed(T3Failure)
    }

    private(set) var isPairing = false
    /// What was wrong with the last try to connect or disconnect.
    private(set) var problem: String?
    private(set) var threads = Threads.loading

    @ObservationIgnored private let client: T3Client
    @ObservationIgnored private let credentials: T3CredentialStore

    init(
        client: T3Client = T3Client(transport: T3NetworkTransport()),
        credentials: T3CredentialStore = .keychain
    ) {
        self.client = client
        self.credentials = credentials
    }

    /// Takes a pairing link, or a bare code with the server's address beside it.
    func pair(_ input: String, address: String, clientName: String, settings: T3ChatSettings) async {
        guard !isPairing else { return }
        problem = nil
        guard let input = T3PairingInput(input) else {
            problem = String(localized: "Paste the pairing link or code from T3 Code.")
            return
        }
        guard let address = input.address ?? T3ServerAddress(address) else {
            problem = String(
                localized: "Enter the server’s address. It must start with https:// unless it is this Mac.")
            return
        }
        isPairing = true
        defer { isPairing = false }
        do {
            let name = try await client.serverName(at: address)
            let credential = try await client.pair(with: address, code: input.code, clientName: clientName)
            let pairingID = UUID().uuidString
            do { try credentials.save(credential, pairingID) } catch { throw T3Failure.keychain }
            let previous = settings.connection
            // Pairing again with the same server keeps the thread that was chosen.
            let keepsThread = previous?.address == address.text
            settings.connection = T3ChatConnection(
                pairingID: pairingID, address: address.text, serverName: name,
                threadID: keepsThread ? previous?.threadID : nil,
                threadTitle: keepsThread ? previous?.threadTitle : nil)
            if let previous { try? credentials.remove(previous.pairingID) }
        } catch {
            problem = (error as? T3Failure ?? .unreachable).message
        }
    }

    func disconnect(_ settings: T3ChatSettings) {
        guard let connection = settings.connection else { return }
        do {
            try credentials.remove(connection.pairingID)
            problem = nil
            settings.connection = nil
        } catch {
            problem = T3Failure.keychain.message
        }
    }

    func loadThreads(of connection: T3ChatConnection) async {
        threads = .loading
        do {
            let list = try await list(connection)
            guard !Task.isCancelled else { return }
            threads = .loaded(list)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            threads = .failed(error as? T3Failure ?? .unreachable)
        }
    }

    private func list(_ connection: T3ChatConnection) async throws -> T3ThreadList {
        guard let address = T3ServerAddress(connection.address) else { throw T3Failure.unreachable }
        let stored: T3Credential?
        do { stored = try credentials.load(connection.pairingID) } catch { throw T3Failure.keychain }
        guard var credential = stored else { throw T3Failure.accessEnded }
        if credential.needsRenewal(at: client.now()) {
            // The main app may renew at the same moment; the server keeps both tokens valid.
            credential = try await client.renew(credential, at: address)
            try Task.checkCancellation()
            do { try credentials.save(credential, connection.pairingID) } catch { throw T3Failure.keychain }
        }
        return try await client.threads(at: address, with: credential)
    }
}
