import CryptoKit
import Foundation

/// Turns the thread and the outbox into the messages Tinycast's own transcript draws.
enum T3Transcript {
    /// Notes between agents can run to pages; the whole text stays in T3 Code.
    static let agentNoteLimit = 280
    /// The transcript lays out every row it is given, so a long thread shows its recent part.
    static let messageLimit = 80

    static func messages(
        thread: T3ThreadState, outbox: [T3OutgoingMessage], isLive: Bool
    ) -> [ChatMessage] {
        var entries = thread.messages.compactMap(message)
        entries += failures(in: thread)
        // Stable, so entries of one moment keep the order they came in.
        entries = Array(
            entries.enumerated()
                .sorted { ($0.element.sentAt, $0.offset) < ($1.element.sentAt, $1.offset) }
                .map(\.element)
                .suffix(messageLimit))
        for message in outbox where !thread.contains(messageID: message.id) {
            entries.append(
                ChatMessage(
                    id: identity(message.id), role: .user, text: message.text, sentAt: message.createdAt))
            if case .undelivered(let reason) = message.state {
                entries.append(
                    ChatMessage(
                        id: identity(message.id + ":state"), role: .assistant, text: note(on: reason),
                        state: .failed, sentAt: message.createdAt))
            }
        }
        if showsProgress(after: entries.last, thread: thread, outbox: outbox, isLive: isLive) {
            // An empty streaming reply is how the transcript draws its progress line.
            entries.append(
                ChatMessage(
                    id: identity("progress"), role: .assistant, text: "", state: .streaming,
                    sentAt: entries.last?.sentAt ?? .distantPast))
        }
        return entries
    }

    static func status(thread: T3ThreadState, outbox: [T3OutgoingMessage]) -> String {
        if outbox.contains(where: { $0.state == .waiting }) {
            return String(localized: "Waiting for the connection…")
        }
        if outbox.contains(where: { $0.state == .sending }) { return String(localized: "Sending…") }
        if thread.needsT3Code != nil || thread.openQuestion != nil {
            return String(localized: "Waiting for you…")
        }
        return String(localized: "Working…")
    }

    /// The transcript keys rows by UUID, so each id maps to one that never changes.
    static func identity(_ id: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(id.utf8)).prefix(16))
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    private static func message(_ message: T3Message) -> ChatMessage? {
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard message.role != .system, !text.isEmpty else { return nil }
        return ChatMessage(
            id: identity(message.id), role: message.role == .user ? .user : .assistant,
            text: message.isFromAgent ? agentNote(text) : message.text,
            state: message.streaming ? .streaming : .complete, sentAt: message.createdAt)
    }

    private static func agentNote(_ text: String) -> String {
        let shown =
            text.count > agentNoteLimit
            ? text.prefix(agentNoteLimit).trimmingCharacters(in: .whitespacesAndNewlines) + "…" : text
        return String(localized: "From another agent:") + "\n" + shown
    }

    private static func failures(in thread: T3ThreadState) -> [ChatMessage] {
        let failed = Set(thread.runs.filter(\.isFailed).map(\.id))
        var explained: Set<String> = []
        var entries: [ChatMessage] = []
        // The last word on a run is the one that ended it.
        for item in thread.items.reversed() {
            guard case .failure(let message) = item.content, let run = item.runId,
                failed.contains(run), explained.insert(run).inserted
            else { continue }
            entries.append(
                failure(run, message, at: item.updatedAt ?? item.startedAt ?? end(of: run, in: thread)))
        }
        for run in failed.subtracting(explained) {
            entries.append(
                failure(
                    run, String(localized: "The agent stopped because of an error."),
                    at: end(of: run, in: thread)))
        }
        return entries
    }

    private static func failure(_ run: String, _ text: String, at date: Date) -> ChatMessage {
        ChatMessage(
            id: identity("failure:" + run), role: .assistant, text: text, state: .failed, sentAt: date)
    }

    private static func end(of run: String, in thread: T3ThreadState) -> Date {
        thread.messages.last { $0.runId == run }?.createdAt ?? .distantPast
    }

    private static func note(on reason: T3OutgoingMessage.Reason) -> String {
        switch reason {
        case .notSent: String(localized: "Not sent: there was no connection.")
        case .unconfirmed:
            String(localized: "Not confirmed: the connection was lost before T3 Code answered.")
        case .refused(let detail?): String(localized: "T3 Code refused the message: \(detail)")
        case .refused(nil): String(localized: "T3 Code refused the message.")
        }
    }

    private static func showsProgress(
        after last: ChatMessage?, thread: T3ThreadState, outbox: [T3OutgoingMessage], isLive: Bool
    ) -> Bool {
        if outbox.contains(where: { $0.state == .waiting || $0.state == .sending }) { return true }
        return isLive && thread.activeRun != nil && last?.state != .streaming
    }
}
