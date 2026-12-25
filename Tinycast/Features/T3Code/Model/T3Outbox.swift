import Foundation

/// A message on its way. Its ids never change: the server takes the same command only once.
struct T3OutgoingMessage: Codable, Equatable, Sendable, Identifiable {
    enum State: Codable, Equatable, Sendable {
        /// Typed, and not yet handed to the server.
        case waiting
        /// Handed over, with no answer yet.
        case sending
        /// Taken by the server, and about to appear in the thread.
        case accepted
        /// Given up on for now. Only the user sends it again.
        case undelivered(Reason)
    }

    enum Reason: Codable, Equatable, Sendable {
        /// Never left this Mac.
        case notSent
        /// May have arrived: the connection went before the answer came.
        case unconfirmed
        case refused(String?)
    }

    let id: String
    let commandID: String
    let threadID: String
    let text: String
    let createdAt: Date
    var state: State

    init(text: String, threadID: String, createdAt: Date, makeID: () -> String = { UUID().uuidString }) {
        id = "msg:tinycast:\(makeID().lowercased())"
        commandID = "cmd:tinycast:\(makeID().lowercased())"
        self.threadID = threadID
        self.text = text
        self.createdAt = createdAt
        state = .waiting
    }

    /// The server recorded its refusal under the old command, so another try needs a new one.
    fileprivate init(
        renewing message: T3OutgoingMessage, createdAt: Date, makeID: () -> String
    ) {
        id = message.id
        commandID = "cmd:tinycast:\(makeID().lowercased())"
        threadID = message.threadID
        text = message.text
        self.createdAt = createdAt
        state = .waiting
    }

    fileprivate init(retrying message: T3OutgoingMessage, createdAt: Date) {
        id = message.id
        commandID = message.commandID
        threadID = message.threadID
        text = message.text
        self.createdAt = createdAt
        state = message.state == .undelivered(.unconfirmed) ? .sending : .waiting
    }
}

/// Every message the server has not confirmed, so none is lost or doubled unnoticed.
struct T3Outbox: Codable, Equatable, Sendable {
    /// Past this a message is no longer sent by itself: the user has moved on, and must decide.
    static let automaticWindow: TimeInterval = 120

    private(set) var messages: [T3OutgoingMessage] = []

    func messages(in threadID: String) -> [T3OutgoingMessage] {
        messages.filter { $0.threadID == threadID }
    }

    func undelivered(in threadID: String) -> T3OutgoingMessage? {
        messages.first {
            guard $0.threadID == threadID, case .undelivered = $0.state else { return false }
            return true
        }
    }

    mutating func add(_ message: T3OutgoingMessage) { messages.append(message) }

    mutating func remove(id: String) { messages.removeAll { $0.id == id } }

    /// What to hand over, oldest first, marking each as sending. After a reconnect that includes what
    /// was already on its way: the server knows a command it has seen.
    mutating func takeDue(
        in threadID: String, resending: Bool, now: Date
    ) -> [T3OutgoingMessage] {
        expire(now: now)
        var due: [T3OutgoingMessage] = []
        for index in messages.indices where messages[index].threadID == threadID {
            guard messages[index].state == .waiting || (resending && messages[index].state == .sending)
            else { continue }
            messages[index].state = .sending
            due.append(messages[index])
        }
        return due
    }

    mutating func accept(id: String) { update(id) { $0.state = .accepted } }

    mutating func refuse(id: String, _ reason: String?) {
        update(id) { $0.state = .undelivered(.refused(reason)) }
    }

    /// The thread shows these messages, which is the proof that counts.
    mutating func confirm(in state: T3ThreadState) {
        messages.removeAll { state.contains(messageID: $0.id) }
    }

    mutating func retry(id: String, now: Date, makeID: () -> String = { UUID().uuidString }) {
        update(id) {
            if case .undelivered(.refused) = $0.state {
                $0 = T3OutgoingMessage(renewing: $0, createdAt: now, makeID: makeID)
            } else {
                $0 = T3OutgoingMessage(retrying: $0, createdAt: now)
            }
        }
    }

    /// Too old to go on its own.
    mutating func expire(now: Date) {
        for index in messages.indices
        where messages[index].isAutomatic
            && now.timeIntervalSince(messages[index].createdAt) > Self.automaticWindow
        {
            messages[index].giveUp()
        }
    }

    /// No connection will come by itself, so nothing may look as if it were still on its way.
    mutating func giveUp() {
        for index in messages.indices where messages[index].isAutomatic { messages[index].giveUp() }
    }

    /// Read back after a relaunch, nothing goes out unless the user asks again.
    mutating func restore() {
        messages.removeAll { $0.state == .accepted }
        giveUp()
    }

    private mutating func update(_ id: String, _ change: (inout T3OutgoingMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[index])
    }
}

extension T3OutgoingMessage {
    fileprivate var isAutomatic: Bool { state == .waiting || state == .sending }

    fileprivate mutating func giveUp() {
        state = .undelivered(state == .sending ? .unconfirmed : .notSent)
    }
}
