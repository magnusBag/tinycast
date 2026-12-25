import Foundation

/// The part of T3 Code's orchestration protocol this client speaks. Unknown fields are ignored.
enum T3Wire {
    static let protocolVersion = 2
    static let protocolHeader = "x-t3-orchestration-protocol"
    static let scopes = "orchestration:read orchestration:operate"
}

struct T3Message: Decodable, Equatable, Sendable, Identifiable {
    enum Role: String, Decodable, Sendable { case user, assistant, system }

    let id: String
    let role: Role
    var text: String
    var streaming: Bool
    let createdAt: Date
    let createdBy: String?
    let runId: String?

    /// Another agent's or the server's message in the user's place, never typed by the user.
    var isFromAgent: Bool { role == .user && createdBy != "user" }
}

struct T3Run: Decodable, Equatable, Sendable, Identifiable {
    let id: String
    let ordinal: Int
    let status: String

    var isActive: Bool {
        ["preparing", "queued", "starting", "running", "waiting"].contains(status)
    }
    var isFailed: Bool { status == "failed" }
}

struct T3RuntimeRequest: Decodable, Equatable, Sendable, Identifiable {
    struct Capability: Decodable, Equatable, Sendable { let type: String }

    let id: String
    let kind: String
    let status: String
    let responseCapability: Capability
    let createdAt: Date

    var isPending: Bool { status == "pending" }
    var isQuestion: Bool { kind == "user_input" }
    var canAnswer: Bool { responseCapability.type != "not_resumable" }
}

struct T3Question: Decodable, Equatable, Sendable, Identifiable {
    struct Option: Decodable, Equatable, Sendable {
        let label: String
        let description: String
        let value: String?

        var answer: String { value ?? label }
    }

    let id: String
    let header: String
    let question: String
    let options: [Option]
    let multiSelect: Bool?
    let allowCustomAnswer: Bool?

    var allowsSeveral: Bool { multiSelect ?? false }
    var allowsText: Bool { allowCustomAnswer ?? true }
}

/// The turn items the chat shows; tool calls and the rest stay in T3 Code.
struct T3TurnItem: Decodable, Equatable, Sendable, Identifiable {
    enum Content: Equatable, Sendable {
        case questions(requestID: String, [T3Question])
        case approval(requestID: String, prompt: String?)
        case secret(label: String, isPending: Bool)
        case failure(message: String)
        case other
    }

    let id: String
    let runId: String?
    let startedAt: Date?
    let updatedAt: Date?
    let content: Content

    private enum Key: String, CodingKey {
        case id, runId, startedAt, updatedAt, type, requestId, questions, prompt, reason, label
        case secretStatus, linkStatus, failure
    }
    private struct Failure: Decodable { let message: String }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        id = try values.decode(String.self, forKey: .id)
        runId = try values.decodeIfPresent(String.self, forKey: .runId)
        startedAt = try values.decodeIfPresent(Date.self, forKey: .startedAt)
        updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt)
        switch try values.decode(String.self, forKey: .type) {
        case "user_input_request":
            content = .questions(
                requestID: try values.decode(String.self, forKey: .requestId),
                try values.decode([T3Question].self, forKey: .questions))
        case "approval_request":
            let prompt =
                try values.decodeIfPresent(String.self, forKey: .prompt)
                ?? values.decodeIfPresent(String.self, forKey: .reason)
            content = .approval(
                requestID: try values.decode(String.self, forKey: .requestId), prompt: prompt)
        case "secret_request":
            content = .secret(
                label: try values.decode(String.self, forKey: .label),
                isPending: try values.decode(String.self, forKey: .secretStatus) == "pending")
        case "link_request":
            content = .secret(
                label: try values.decode(String.self, forKey: .reason),
                isPending: try values.decode(String.self, forKey: .linkStatus) == "pending")
        case "error":
            content = .failure(
                message: try values.decode(Failure.self, forKey: .failure).message)
        default:
            content = .other
        }
    }
}

/// A list that drops what it cannot read, so one unfamiliar entry never hides a whole thread.
struct T3LossyList<Element: Decodable & Sendable>: Decodable, Sendable {
    let elements: [Element]

    private struct Entry: Decodable {
        let value: Element?
        init(from decoder: any Decoder) throws { value = try? Element(from: decoder) }
    }

    init(from decoder: any Decoder) throws {
        elements = try decoder.singleValueContainer().decode([Entry].self).compactMap(\.value)
    }
}

extension T3LossyList: Equatable where Element: Equatable {}

struct T3Projection: Decodable, Equatable, Sendable {
    struct Thread: Decodable, Equatable, Sendable { let title: String }
    private struct VisibleItem: Decodable { let item: T3TurnItem }

    let thread: Thread
    let messages: [T3Message]
    let runs: [T3Run]
    let requests: [T3RuntimeRequest]
    let items: [T3TurnItem]

    private enum Key: String, CodingKey {
        case thread, messages, runs, runtimeRequests, turnItems
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        thread = try values.decode(Thread.self, forKey: .thread)
        messages = try values.decode(T3LossyList<T3Message>.self, forKey: .messages).elements
        runs = try values.decode(T3LossyList<T3Run>.self, forKey: .runs).elements
        requests =
            try values.decode(T3LossyList<T3RuntimeRequest>.self, forKey: .runtimeRequests).elements
        items = try values.decode(T3LossyList<T3TurnItem>.self, forKey: .turnItems).elements
    }
}

struct T3TextDelta: Decodable, Equatable, Sendable {
    let target: String
    let id: String
    /// Where the chunk belongs, counted in UTF-16 units as the server counts them.
    let offset: Int
    let chunk: String
    let done: Bool?
    let occurredAt: Date
}

/// One value of the thread subscription.
enum T3StreamItem: Decodable, Equatable, Sendable {
    enum Change: Equatable, Sendable {
        case thread(title: String)
        case message(T3Message)
        case run(T3Run)
        case request(T3RuntimeRequest)
        case item(T3TurnItem)
        case text(T3TextDelta)
        /// Something this client has no use for; only its place in the order counts.
        case ignored
    }

    case snapshot(sequence: Int, T3Projection)
    case change(sequence: Int, Change)
    case synchronized
    case unknown

    private enum Key: String, CodingKey { case kind, snapshotSequence, projection, sequence, event }
    private enum EventKey: String, CodingKey { case type, payload }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        switch try values.decode(String.self, forKey: .kind) {
        case "snapshot":
            self = .snapshot(
                sequence: try values.decode(Int.self, forKey: .snapshotSequence),
                try values.decode(T3Projection.self, forKey: .projection))
        case "text-delta":
            self = .change(
                sequence: try values.decode(Int.self, forKey: .sequence),
                .text(try T3TextDelta(from: decoder)))
        case "event":
            self = .change(
                sequence: try values.decode(Int.self, forKey: .sequence),
                try Self.change(in: values.nestedContainer(keyedBy: EventKey.self, forKey: .event)))
        case "synchronized":
            self = .synchronized
        default:
            self = .unknown
        }
    }

    private static func change(in event: KeyedDecodingContainer<EventKey>) throws -> Change {
        switch try event.decode(String.self, forKey: .type) {
        case "message.updated": .message(try event.decode(T3Message.self, forKey: .payload))
        case "run.created", "run.updated": .run(try event.decode(T3Run.self, forKey: .payload))
        case "runtime-request.updated":
            .request(try event.decode(T3RuntimeRequest.self, forKey: .payload))
        case "turn-item.updated":
            // An item of a kind added later is of no use here, so it must not end the stream.
            (try? event.decode(T3TurnItem.self, forKey: .payload)).map { .item($0) } ?? .ignored
        case "thread.metadata-updated":
            (try? event.decode(T3Projection.Thread.self, forKey: .payload))
                .map { .thread(title: $0.title) } ?? .ignored
        default: .ignored
        }
    }
}

/// A thread as the picker lists it.
struct T3ThreadSummary: Decodable, Equatable, Sendable, Identifiable {
    struct Lineage: Decodable, Equatable, Sendable { let relationshipToParent: String? }

    let id: String
    let title: String
    let projectId: String?
    let updatedAt: Date
    let archivedAt: Date?
    let pinnedAt: Date?
    let lineage: Lineage?
}

struct T3ThreadList: Decodable, Sendable {
    private struct Project: Decodable, Sendable {
        let id: String
        let title: String
    }
    private enum Key: String, CodingKey { case threads, projects }

    /// Conversations a person would pick: no archived ones and no subagents, pinned ones first.
    let threads: [T3ThreadSummary]
    private let projects: [String: String]

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        threads = try values.decode(T3LossyList<T3ThreadSummary>.self, forKey: .threads).elements
            .filter { $0.archivedAt == nil && $0.lineage?.relationshipToParent != "subagent" }
            .sorted {
                ($0.pinnedAt != nil ? 1 : 0, $0.updatedAt) > ($1.pinnedAt != nil ? 1 : 0, $1.updatedAt)
            }
        let projects =
            try values.decodeIfPresent(T3LossyList<Project>.self, forKey: .projects)?.elements ?? []
        self.projects = Dictionary(projects.map { ($0.id, $0.title) }) { first, _ in first }
    }

    func project(of thread: T3ThreadSummary) -> String? { thread.projectId.flatMap { projects[$0] } }

    func matching(_ query: String) -> [T3ThreadSummary] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return threads }
        return threads.filter {
            $0.title.localizedStandardContains(query)
                || project(of: $0)?.localizedStandardContains(query) == true
        }
    }
}

extension JSONDecoder {
    /// Dates arrive as ISO 8601 with or without fractions.
    static var t3: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            if let date = (try? fractional.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text)) {
                return date
            }
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Not an ISO 8601 date"))
        }
        return decoder
    }
}
