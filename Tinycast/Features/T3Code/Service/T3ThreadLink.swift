import Foundation

/// One open socket: the thread's subscription, and the commands sent beside it.
@MainActor
final class T3ThreadLink {
    /// The server resends nothing it was not asked for, so an unanswered command ends here.
    private static let answerLimit = Duration.seconds(60)

    private let socket: any T3Socket
    private let pause: @Sendable (Duration) async throws -> Void
    private var lastID = 0
    private var subscription: String?
    private var waiting: [String: CheckedContinuation<T3Exit, Never>] = [:]
    private var isClosed = false
    /// Counts every frame, heartbeats included; a count that stands still means a dead line.
    private(set) var framesHeard = 0

    init(socket: any T3Socket, pause: @escaping @Sendable (Duration) async throws -> Void) {
        self.socket = socket
        self.pause = pause
    }

    /// Follows the thread until the socket ends, which always ends in an error.
    func follow(
        threadID: String, after sequence: Int?, onItem: (T3StreamItem) throws -> Void
    ) async throws {
        let id = makeID()
        subscription = id
        do {
            try await socket.send(
                try T3ClientFrame.subscribe(id: id, threadID: threadID, after: sequence).text)
            while true {
                let frames = try await Self.decode(try await socket.receive())
                try Task.checkCancellation()
                framesHeard += 1
                for frame in frames { try await handle(frame, onItem: onItem) }
            }
        } catch let error as DecodingError {
            // The server is fine but speaks differently; trying again would read the same.
            _ = error
            throw T3Failure.incompatible
        } catch {
            try Task.checkCancellation()
            guard let status = socket.refusal else { throw error }
            throw T3Failure.reading(status: status)
        }
    }

    func dispatch(_ command: T3Command) async -> T3Exit {
        let id = makeID()
        guard !isClosed, let text = try? T3ClientFrame.dispatch(id: id, command).text else { return .lost }
        let limit = Task { [pause] in
            guard (try? await pause(Self.answerLimit)) != nil else { return }
            // Silence this long is a broken line: ending it leads to a reconnect and a clear answer.
            close()
        }
        defer { limit.cancel() }
        return await withCheckedContinuation { continuation in
            waiting[id] = continuation
            Task {
                do { try await socket.send(text) } catch { finish(id, .lost) }
            }
        }
    }

    func close() {
        isClosed = true
        socket.close()
        for id in Array(waiting.keys) { finish(id, .lost) }
    }

    private func handle(_ frame: T3Frame, onItem: (T3StreamItem) throws -> Void) async throws {
        switch frame {
        case .items(let id, let items):
            if id == subscription { for item in items { try onItem(item) } }
            try await socket.send(try T3ClientFrame.acknowledge(requestID: id).text)
        case .exit(let id, let exit):
            guard id == subscription else { return finish(id, exit) }
            if case .refused = exit { throw T3Failure.threadMissing }
            throw T3Failure.dropped
        case .fatal: throw T3Failure.dropped
        case .alive: break
        }
    }

    private func finish(_ id: String, _ exit: T3Exit) {
        waiting.removeValue(forKey: id)?.resume(returning: exit)
    }

    private func makeID() -> String {
        lastID += 1
        return "\(lastID)"
    }

    /// A long thread's snapshot is large enough to stall typing if it were read on the main actor.
    @concurrent
    private nonisolated static func decode(_ text: String) async throws -> [T3Frame] {
        try T3Frame.decode(text)
    }
}
