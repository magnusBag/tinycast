import Foundation

/// The thread as last heard from the server: one snapshot, then each change in order.
struct T3ThreadState: Equatable, Sendable {
    /// The last change taken in, which is where a new connection resumes.
    private(set) var sequence: Int?
    private(set) var title = ""
    private(set) var messages: [T3Message] = []
    private(set) var runs: [T3Run] = []
    private(set) var requests: [T3RuntimeRequest] = []
    private(set) var items: [T3TurnItem] = []

    enum Outcome: Equatable, Sendable {
        case applied
        /// Sent again after a reconnect, and already counted.
        case duplicate
        /// Text arrived that does not continue what is here; only a new snapshot can mend it.
        case outOfStep
    }

    mutating func replace(with projection: T3Projection, sequence: Int) {
        self.sequence = sequence
        title = projection.thread.title
        messages = Self.ordered(projection.messages)
        runs = projection.runs.sorted { $0.ordinal < $1.ordinal }
        requests = projection.requests
        items = projection.items.filter { $0.content != .other }
    }

    mutating func apply(_ change: T3StreamItem.Change, sequence: Int) -> Outcome {
        guard sequence > self.sequence ?? -1 else { return .duplicate }
        switch change {
        case .thread(let title): self.title = title
        case .message(let message):
            let isNew = !messages.contains { $0.id == message.id }
            Self.upsert(message, in: &messages)
            if isNew { messages = Self.ordered(messages) }
        case .run(let run):
            Self.upsert(run, in: &runs)
            runs.sort { $0.ordinal < $1.ordinal }
        case .request(let request): Self.upsert(request, in: &requests)
        case .item(let item):
            if item.content != .other { Self.upsert(item, in: &items) }
        case .text(let delta):
            guard append(delta) else { return .outOfStep }
        case .ignored: break
        }
        self.sequence = sequence
        return .applied
    }

    /// The next connection then asks for a whole snapshot. What is shown stays until it comes.
    mutating func forgetPosition() { sequence = nil }

    func contains(messageID: String) -> Bool { messages.contains { $0.id == messageID } }

    var activeRun: T3Run? { runs.last { $0.isActive } }

    /// The oldest question still open, with what it asks.
    var openQuestion: (request: T3RuntimeRequest, questions: [T3Question])? {
        for request in requests.sorted(by: { $0.createdAt < $1.createdAt })
        where request.isPending && request.isQuestion && request.canAnswer {
            for case .questions(request.id, let questions) in items.map(\.content)
            where !questions.isEmpty {
                return (request, questions)
            }
        }
        return nil
    }

    /// Something waits for the user that this client cannot answer.
    var needsT3Code: T3Attention? {
        for request in requests where request.isPending && !(request.isQuestion && request.canAnswer) {
            if request.isQuestion { return .question }
            let prompts = items.compactMap { item -> String? in
                guard case .approval(request.id, let prompt) = item.content else { return nil }
                return prompt
            }
            return .approval(prompts.last)
        }
        for item in items {
            if case .secret(let label, isPending: true) = item.content { return .secret(label) }
        }
        return nil
    }

    private mutating func append(_ delta: T3TextDelta) -> Bool {
        guard delta.target == "message" else { return true }
        guard let index = messages.firstIndex(where: { $0.id == delta.id }) else {
            // Only the start of a reply can be shown without the text before it.
            guard delta.offset == 0 else { return false }
            messages.append(
                T3Message(
                    id: delta.id, role: .assistant, text: delta.chunk, streaming: delta.done != true,
                    createdAt: delta.occurredAt, createdBy: "agent", runId: activeRun?.id))
            return true
        }
        guard messages[index].text.utf16.count == delta.offset else { return false }
        messages[index].text += delta.chunk
        messages[index].streaming = delta.done != true
        return true
    }

    private static func upsert<Element: Identifiable>(_ element: Element, in list: inout [Element]) {
        if let index = list.firstIndex(where: { $0.id == element.id }) {
            list[index] = element
        } else {
            list.append(element)
        }
    }

    /// By time, and by arrival where two share one.
    private static func ordered(_ messages: [T3Message]) -> [T3Message] {
        messages.enumerated()
            .sorted { ($0.element.createdAt, $0.offset) < ($1.element.createdAt, $1.offset) }
            .map(\.element)
    }
}

enum T3Attention: Equatable, Sendable {
    case question
    case approval(String?)
    case secret(String)
}
