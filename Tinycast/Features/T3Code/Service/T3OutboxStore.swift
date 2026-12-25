import Foundation
import os

/// Keeps unconfirmed messages through a relaunch, so quitting mid-send never loses one silently.
struct T3OutboxStore: Sendable {
    let file: URL

    private static let logger = Logger(subsystem: "com.tinycast", category: "T3Code")

    func load() -> T3Outbox {
        guard let data = try? Data(contentsOf: file),
            var outbox = try? JSONDecoder().decode(T3Outbox.self, from: data)
        else { return T3Outbox() }
        outbox.restore()
        return outbox
    }

    func save(_ outbox: T3Outbox) {
        do {
            guard !outbox.messages.isEmpty else {
                if FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.removeItem(at: file)
                }
                return
            }
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(outbox).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            Self.logger.error("Unsent messages could not be saved: \(error.localizedDescription)")
        }
    }
}
