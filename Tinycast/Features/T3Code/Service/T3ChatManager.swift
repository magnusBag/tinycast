import Foundation
import Observation

/// Keeps one thread of a T3 Code server open for as long as the feature is on, so the chat is
/// already there when the palette opens and late replies have arrived by then.
@MainActor
@Observable
final class T3ChatManager {
    enum Status: Equatable, Sendable {
        case off
        case connecting
        case live
        /// Being tried again without the user.
        case interrupted(T3Failure)
        /// Stays until the user acts or opens the chat again.
        case stopped(T3Failure)
    }

    struct Environment: Sendable {
        var client: T3Client
        var credentials: T3CredentialStore
        var outbox: T3OutboxStore
        var now: @Sendable () -> Date = { Date() }
        var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    }

    /// The server writes at least every 20 seconds, so silence through one of these is a dead line.
    static let silenceLimit = Duration.seconds(45)

    private(set) var status: Status = .off
    private(set) var thread = T3ThreadState()
    private(set) var outbox: T3Outbox
    private(set) var questionDraft: T3QuestionDraft?
    /// The server refused an answer; cleared by the next one.
    private(set) var answerRefusal: String?

    @ObservationIgnored private let environment: Environment
    @ObservationIgnored private(set) var target: T3ChatTarget?
    @ObservationIgnored private var connection: Task<Void, Never>?
    @ObservationIgnored private var link: T3ThreadLink?
    @ObservationIgnored private var answerCommand: (id: String, isSending: Bool)?

    /// The text of the server's snapshot no longer fits what followed it.
    private struct OutOfStep: Error {}

    init(environment: Environment) {
        self.environment = environment
        outbox = environment.outbox.load()
    }

    isolated deinit { connection?.cancel() }

    // MARK: - Lifetime

    func use(_ target: T3ChatTarget?) {
        guard target != self.target else { return }
        let sameThread =
            target?.threadID == self.target?.threadID && target?.address == self.target?.address
        self.target = target
        if !sameThread {
            thread = T3ThreadState()
            questionDraft = nil
            answerCommand = nil
            answerRefusal = nil
        }
        restart()
    }

    /// Opening the chat and waking the Mac are both worth an immediate try.
    func reconnect(evenIfLive: Bool = false) {
        guard target != nil, evenIfLive || status != .live else { return }
        restart()
    }

    private func restart() {
        connection?.cancel()
        connection = nil
        link?.close()
        link = nil
        guard let target else {
            status = .off
            return
        }
        status = .connecting
        connection = Task { [weak self] in await self?.run(target) }
    }

    private func run(_ target: T3ChatTarget) async {
        var attempt = 0
        while !Task.isCancelled {
            do {
                try await connect(to: target)
                return
            } catch {
                guard !Task.isCancelled else { return }
                if error is OutOfStep {
                    // Not a reset of `attempt`: text that never fits must not reload without pause.
                    thread.forgetPosition()
                } else {
                    if status == .live { attempt = 0 }
                    let failure = error as? T3Failure ?? .dropped
                    status = failure.needsUser ? .stopped(failure) : .interrupted(failure)
                }
                if case .stopped = status { return changeOutbox { $0.giveUp() } }
                changeOutbox { $0.expire(now: environment.now()) }
            }
            guard (try? await environment.pause(Self.delay(afterAttempt: attempt))) != nil else { return }
            attempt += 1
        }
    }

    static func delay(afterAttempt attempt: Int) -> Duration {
        .milliseconds(min(30_000, 500 << min(attempt, 6)))
    }

    private func connect(to target: T3ChatTarget) async throws {
        var credential = try loadCredential(for: target)
        var isFresh = false
        if credential.needsRenewal(at: environment.now()) {
            credential = try await renew(credential, for: target)
            isFresh = true
        }
        do {
            try await follow(target, with: credential)
        } catch T3Failure.accessEnded where !isFresh {
            // A token can be turned down before its time, as after a clock change; renew once.
            credential = try await renew(credential, for: target)
            try await follow(target, with: credential)
        }
    }

    private func follow(_ target: T3ChatTarget, with credential: T3Credential) async throws {
        let socket = try environment.client.openSocket(at: target.address, with: credential)
        let link = T3ThreadLink(socket: socket, pause: environment.pause)
        self.link = link
        let watch = Task { await self.watch(link) }
        let renewal = Task { await self.keepRenewed(credential, for: target) }
        defer {
            watch.cancel()
            renewal.cancel()
            link.close()
            if self.link === link { self.link = nil }
        }
        try await withTaskCancellationHandler {
            try await link.follow(threadID: target.threadID, after: thread.sequence) { item in
                guard self.link === link else { throw CancellationError() }
                try self.take(item)
            }
        } onCancel: {
            socket.close()
        }
    }

    private func watch(_ link: T3ThreadLink) async {
        var heard = link.framesHeard
        while (try? await environment.pause(Self.silenceLimit)) != nil {
            guard link.framesHeard != heard else { return link.close() }
            heard = link.framesHeard
        }
    }

    /// Renewing also moves the open connection's own end, so nothing has to reconnect for it.
    private func keepRenewed(_ credential: T3Credential, for target: T3ChatTarget) async {
        var credential = credential
        while true {
            let wait =
                credential.expiresAt.timeIntervalSince(environment.now()) - T3Credential.renewalMargin
            guard (try? await environment.pause(.seconds(max(wait, 30)))) != nil else { return }
            guard !Task.isCancelled, self.target == target else { return }
            // A failure here is retried; if the access is gone, the server ends the connection itself.
            if let renewed = try? await renew(credential, for: target) { credential = renewed }
        }
    }

    private func loadCredential(for target: T3ChatTarget) throws -> T3Credential {
        let stored: T3Credential?
        do { stored = try environment.credentials.load(target.pairingID) } catch { throw T3Failure.keychain }
        guard let stored else { throw T3Failure.accessEnded }
        return stored
    }

    private func renew(_ credential: T3Credential, for target: T3ChatTarget) async throws -> T3Credential {
        let renewed = try await environment.client.renew(credential, at: target.address)
        // The Mac may have been paired again or disconnected while the request ran.
        guard !Task.isCancelled, self.target == target else { throw CancellationError() }
        do { try environment.credentials.save(renewed, target.pairingID) } catch { throw T3Failure.keychain }
        return renewed
    }

    // MARK: - Receiving

    private func take(_ item: T3StreamItem) throws {
        switch item {
        case .snapshot(let sequence, let projection):
            thread.replace(with: projection, sequence: sequence)
        case .change(let sequence, let change):
            guard thread.apply(change, sequence: sequence) != .outOfStep else { throw OutOfStep() }
        case .synchronized:
            status = .live
            deliver(resending: true)
            sendAnswer()
        case .unknown: break
        }
        changeOutbox { $0.confirm(in: thread) }
        followQuestion()
    }

    private func followQuestion() {
        guard let open = thread.openQuestion else {
            questionDraft = nil
            answerCommand = nil
            answerRefusal = nil
            return
        }
        guard questionDraft?.requestID != open.request.id else { return }
        questionDraft = T3QuestionDraft(requestID: open.request.id, questions: open.questions)
        answerCommand = nil
        answerRefusal = nil
    }

    // MARK: - Sending

    var pendingMessages: [T3OutgoingMessage] {
        target.map { outbox.messages(in: $0.threadID) } ?? []
    }

    var undelivered: T3OutgoingMessage? { target.flatMap { outbox.undelivered(in: $0.threadID) } }

    var lastReply: String? {
        thread.messages.last { $0.role == .assistant && !$0.streaming && !$0.text.isEmpty }?.text
    }

    @discardableResult
    func send(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target, !text.isEmpty else { return false }
        changeOutbox {
            $0.add(
                T3OutgoingMessage(text: text, threadID: target.threadID, createdAt: environment.now()))
        }
        if case .stopped = status { changeOutbox { $0.giveUp() } }
        deliver(resending: false)
        return true
    }

    func retry(id: String) {
        changeOutbox { $0.retry(id: id, now: environment.now()) }
        // A retried message may count as sent already, and this is the user asking for it again.
        deliver(resending: true)
        reconnect()
    }

    /// Hands back the text, so discarding never destroys what the user wrote.
    func discard(id: String) -> String? {
        let text = outbox.messages.first { $0.id == id }?.text
        changeOutbox { $0.remove(id: id) }
        return text
    }

    private func deliver(resending: Bool) {
        guard status == .live, let link, let target else { return }
        var due: [T3OutgoingMessage] = []
        changeOutbox {
            due = $0.takeDue(in: target.threadID, resending: resending, now: environment.now())
        }
        for message in due {
            // Each ends with its link at the latest: closing one answers everything it waits for.
            Task {
                let exit = await link.dispatch(.send(message, threadID: target.threadID))
                changeOutbox {
                    switch exit {
                    case .success: $0.accept(id: message.id)
                    case .refused(let reason): $0.refuse(id: message.id, reason)
                    // Stays as it is: the next connection sends the same command, which is harmless.
                    case .lost: break
                    }
                    $0.confirm(in: thread)
                }
            }
        }
    }

    private func changeOutbox(_ change: (inout T3Outbox) -> Void) {
        var changed = outbox
        change(&changed)
        guard changed != outbox else { return }
        outbox = changed
        environment.outbox.save(changed)
    }

    // MARK: - Answering and stopping

    func choose(option: Int) {
        questionDraft?.choose(option)
        sendAnswer()
    }

    @discardableResult
    func answer(_ text: String) -> Bool {
        guard questionDraft?.write(text) == true else { return false }
        sendAnswer()
        return true
    }

    @discardableResult
    func submitTicked() -> Bool {
        guard questionDraft?.submitTicked() == true else { return false }
        sendAnswer()
        return true
    }

    /// Given in full and on its way, until the thread shows the question as answered.
    var isAnswering: Bool { questionDraft?.completed != nil }

    private func sendAnswer() {
        guard let draft = questionDraft, let answers = draft.completed, let target,
            answerCommand?.isSending != true
        else { return }
        answerRefusal = nil
        // The same command after a reconnect, so an answer that did arrive is not given twice.
        let id = answerCommand?.id ?? "cmd:tinycast:\(UUID().uuidString.lowercased())"
        answerCommand = (id, false)
        guard status == .live, let link else { return }
        answerCommand = (id, true)
        Task {
            let exit = await link.dispatch(
                .answer(
                    commandID: id, threadID: target.threadID, requestID: draft.requestID, answers))
            guard answerCommand?.id == id else { return }
            answerCommand = (id, false)
            guard case .refused(let reason) = exit else { return }
            answerCommand = nil
            answerRefusal = reason ?? String(localized: "T3 Code refused the answer.")
            questionDraft = T3QuestionDraft(requestID: draft.requestID, questions: draft.questions)
        }
    }

    var canStop: Bool { status == .live && thread.activeRun != nil }

    /// False when the server did not take it, so the caller can say so.
    func stopRun() async -> Bool {
        guard canStop, let link, let target, let run = thread.activeRun else { return false }
        let id = "cmd:tinycast:\(UUID().uuidString.lowercased())"
        return await link.dispatch(.interrupt(commandID: id, threadID: target.threadID, runID: run.id))
            == .success
    }
}
