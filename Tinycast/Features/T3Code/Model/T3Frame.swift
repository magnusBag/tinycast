import Foundation

/// One frame from the server's socket. Values stay raw until the request they answer reads them.
enum T3Frame: Sendable {
    case items(requestID: String, [T3StreamItem])
    case exit(requestID: String, T3Exit)
    /// The server gave up on the connection as a whole.
    case fatal
    /// Heartbeats and anything newer than this client; proof of life and nothing more.
    case alive

    private struct Envelope: Decodable {
        let tag: String
        let requestId: String?
        let values: [T3StreamItem]?
        let exit: T3Exit?

        enum CodingKeys: String, CodingKey {
            case tag = "_tag"
            case requestId, values, exit
        }
    }

    static func decode(_ text: String) throws -> [T3Frame] {
        let data = Data(text.utf8)
        let decoder = JSONDecoder.t3
        let envelopes =
            text.first == "["
            ? try decoder.decode([Envelope].self, from: data)
            : [try decoder.decode(Envelope.self, from: data)]
        return envelopes.map { envelope in
            switch (envelope.tag, envelope.requestId) {
            case ("Chunk", let id?): .items(requestID: id, envelope.values ?? [])
            case ("Exit", let id?): .exit(requestID: id, envelope.exit ?? .lost)
            case ("Defect", _), ("ClientProtocolError", _): .fatal
            default: .alive
            }
        }
    }
}

/// How a request ended.
enum T3Exit: Decodable, Equatable, Sendable {
    case success
    /// The server read the request and refused it, so nothing came of it.
    case refused(String?)
    /// The request may or may not have taken effect.
    case lost

    private struct Cause: Decodable {
        struct Problem: Decodable { let message: String? }
        let tag: String
        let error: Problem?

        enum CodingKeys: String, CodingKey {
            case tag = "_tag"
            case error
        }
    }
    private enum Key: String, CodingKey {
        case tag = "_tag"
        case cause
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        guard try values.decode(String.self, forKey: .tag) != "Success" else {
            self = .success
            return
        }
        let causes = (try? values.decode(T3LossyList<Cause>.self, forKey: .cause).elements) ?? []
        guard let failure = causes.first(where: { $0.tag == "Fail" }) else {
            self = .lost
            return
        }
        self = .refused(failure.error?.message)
    }
}

/// The commands this client may send, spelled as the server's schema spells them.
enum T3Command: Encodable, Sendable {
    case send(T3OutgoingMessage, threadID: String)
    case answer(commandID: String, threadID: String, requestID: String, [String: T3Answer])
    case interrupt(commandID: String, threadID: String, runID: String)

    private struct DispatchMode: Encodable { let type = "start_immediately" }
    private enum Key: String, CodingKey {
        case type, commandId, createdBy, creationSource, threadId, messageId, text, attachments
        case deliveryIntent, dispatchMode, requestId, answers, runId
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        switch self {
        case .send(let message, let threadID):
            try values.encode("message.dispatch", forKey: .type)
            try values.encode(message.commandID, forKey: .commandId)
            try values.encode("user", forKey: .createdBy)
            // The schema has no name for other clients; `web` is what a person at a desk sends.
            try values.encode("web", forKey: .creationSource)
            try values.encode(threadID, forKey: .threadId)
            try values.encode(message.id, forKey: .messageId)
            try values.encode(message.text, forKey: .text)
            try values.encode([String](), forKey: .attachments)
            try values.encode("auto", forKey: .deliveryIntent)
            try values.encode(DispatchMode(), forKey: .dispatchMode)
        case .answer(let commandID, let threadID, let requestID, let answers):
            try values.encode("runtime-request.respond", forKey: .type)
            try values.encode(commandID, forKey: .commandId)
            try values.encode(threadID, forKey: .threadId)
            try values.encode(requestID, forKey: .requestId)
            try values.encode(answers, forKey: .answers)
        case .interrupt(let commandID, let threadID, let runID):
            try values.encode("run.interrupt", forKey: .type)
            try values.encode(commandID, forKey: .commandId)
            try values.encode(threadID, forKey: .threadId)
            try values.encode(runID, forKey: .runId)
        }
    }
}

enum T3Answer: Encodable, Equatable, Sendable {
    case one(String)
    case several([String])

    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .one(let text): try value.encode(text)
        case .several(let texts): try value.encode(texts)
        }
    }
}

/// What the client writes to the socket.
enum T3ClientFrame: Encodable, Sendable {
    case subscribe(id: String, threadID: String, after: Int?)
    case dispatch(id: String, T3Command)
    case acknowledge(requestID: String)

    private struct Subscription: Encodable {
        let threadId: String
        let afterSequence: Int?
        let acceptBoundedSnapshot = true
        let acceptTextDeltas = true
        let requestCompletionMarker = true
    }
    private enum Key: String, CodingKey {
        case tag = "_tag"
        case method = "tag"
        case id, payload, headers, requestId
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        switch self {
        case .subscribe(let id, let threadID, let sequence):
            try request(
                id, "orchestration.subscribeThread",
                Subscription(threadId: threadID, afterSequence: sequence), in: &values)
        case .dispatch(let id, let command):
            try request(id, "orchestration.dispatchCommand", command, in: &values)
        case .acknowledge(let requestID):
            try values.encode("Ack", forKey: .tag)
            try values.encode(requestID, forKey: .requestId)
        }
    }

    private func request(
        _ id: String, _ method: String, _ payload: some Encodable,
        in values: inout KeyedEncodingContainer<Key>
    ) throws {
        try values.encode("Request", forKey: .tag)
        try values.encode(id, forKey: .id)
        try values.encode(method, forKey: .method)
        try values.encode(payload, forKey: .payload)
        try values.encode([[String]](), forKey: .headers)
    }

    var text: String {
        get throws { String(decoding: try JSONEncoder().encode(self), as: UTF8.self) }
    }
}
