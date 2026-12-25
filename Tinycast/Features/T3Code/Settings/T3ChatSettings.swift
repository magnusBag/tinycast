import Foundation
import Observation

/// Settings writes these and the main app follows. Kept out of backups and settings.json: they
/// name one machine's access to one server.
@MainActor
@Observable
final class T3ChatSettings {
    private enum Key {
        static let isEnabled = "t3ChatEnabled"
        static let connection = "t3ChatConnection"
    }

    private let defaults: UserDefaults

    var isEnabled: Bool {
        didSet { if isEnabled != oldValue { defaults.set(isEnabled, forKey: Key.isEnabled) } }
    }
    var connection: T3ChatConnection? {
        didSet { if connection != oldValue { persistConnection() } }
    }

    /// The thread to follow. Without one the chat is no stop for Tab in the launcher.
    var activeTarget: T3ChatTarget? { isEnabled ? connection?.target : nil }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Key.isEnabled)
        connection = Self.connection(in: defaults)
    }

    /// Adopts what another process stored.
    func reload() {
        let enabled = defaults.bool(forKey: Key.isEnabled)
        if enabled != isEnabled { isEnabled = enabled }
        let stored = Self.connection(in: defaults)
        if stored != connection { connection = stored }
    }

    private func persistConnection() {
        guard let connection, let data = try? JSONEncoder().encode(connection) else {
            return defaults.removeObject(forKey: Key.connection)
        }
        defaults.set(data, forKey: Key.connection)
    }

    private static func connection(in defaults: UserDefaults) -> T3ChatConnection? {
        defaults.data(forKey: Key.connection)
            .flatMap { try? JSONDecoder().decode(T3ChatConnection.self, from: $0) }
    }
}
