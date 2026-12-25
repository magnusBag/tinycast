import Foundation
import Testing

@testable import Tinycast

extension T3CodeSuite {
    struct Outbox {
        private let now = Date(timeIntervalSince1970: 1_000_000)

        private func outbox(_ text: String = "Hello") -> (T3Outbox, String) {
            var outbox = T3Outbox()
            let message = T3OutgoingMessage(text: text, threadID: T3Sample.thread, createdAt: now)
            outbox.add(message)
            return (outbox, message.id)
        }

        @Test func aMessageIsHandedOverOnce() {
            var (outbox, _) = outbox()
            let first = outbox.takeDue(in: T3Sample.thread, resending: false, now: now)
            let second = outbox.takeDue(in: T3Sample.thread, resending: false, now: now)
            let elsewhere = outbox.takeDue(in: "another", resending: true, now: now)
            #expect(first.count == 1)
            #expect(second.isEmpty)
            #expect(elsewhere.isEmpty)
        }

        @Test func aReconnectRepeatsTheSameCommand() {
            var (outbox, _) = outbox()
            let first = outbox.takeDue(in: T3Sample.thread, resending: false, now: now)
            let second = outbox.takeDue(in: T3Sample.thread, resending: true, now: now)
            #expect(first.map(\.commandID) == second.map(\.commandID))
        }

        @Test func anOldMessageWaitsForTheUser() {
            var (outbox, id) = outbox()
            let later = now.addingTimeInterval(T3Outbox.automaticWindow + 1)
            let due = outbox.takeDue(in: T3Sample.thread, resending: true, now: later)
            #expect(due.isEmpty)
            #expect(outbox.undelivered(in: T3Sample.thread)?.state == .undelivered(.notSent))
            let command = outbox.messages.first?.commandID
            outbox.retry(id: id, now: later)
            #expect(outbox.messages.first?.state == .waiting)
            #expect(outbox.messages.first?.commandID == command)
        }

        @Test func anUnconfirmedMessageIsRepeatedAsItself() {
            var (outbox, id) = outbox()
            _ = outbox.takeDue(in: T3Sample.thread, resending: false, now: now)
            outbox.giveUp()
            #expect(outbox.messages.first?.state == .undelivered(.unconfirmed))
            let command = outbox.messages.first?.commandID
            outbox.retry(id: id, now: now)
            #expect(outbox.messages.first?.commandID == command)
        }

        /// The server remembers the refusal under the command's id and would give it again.
        @Test func aRefusedMessageGetsANewCommand() {
            var (outbox, id) = outbox()
            let command = outbox.messages.first?.commandID
            outbox.refuse(id: id, "No")
            outbox.retry(id: id, now: now)
            #expect(outbox.messages.first?.commandID != command)
            #expect(outbox.messages.first?.id == id)
        }

        @Test func theThreadIsTheProofOfDelivery() throws {
            var (outbox, id) = outbox()
            outbox.accept(id: id)
            #expect(outbox.messages.count == 1)
            outbox.confirm(
                in: try T3Sample.state(
                    T3Sample.snapshot(messages: [T3Sample.message(id, "Hello", from: "user")])))
            #expect(outbox.messages.isEmpty)
        }

        @Test func aRelaunchSendsNothingByItself() throws {
            let scratch = try ScratchDirectory("t3")
            let store = T3OutboxStore(file: scratch.url.appending(path: "folder/outbox.json"))
            var (outbox, _) = outbox("Kept")
            _ = outbox.takeDue(in: T3Sample.thread, resending: false, now: now)
            store.save(outbox)
            let mode = try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions]
            #expect(mode as? Int == 0o600)
            var restored = store.load()
            #expect(restored.messages.first?.text == "Kept")
            #expect(restored.messages.first?.state == .undelivered(.unconfirmed))
            let due = restored.takeDue(in: T3Sample.thread, resending: true, now: now)
            #expect(due.isEmpty)
            store.save(T3Outbox())
            #expect(!FileManager.default.fileExists(atPath: store.file.path))
        }
    }

    struct Transcript {
        private func texts(_ messages: [ChatMessage]) -> [String] { messages.map(\.text) }

        @Test func aThreadReadsAsAConversation() throws {
            let state = try T3Sample.state(
                T3Sample.snapshot(messages: [
                    T3Sample.message("1", "Hello", from: "user", at: 1), T3Sample.message("2", "Hi", at: 2),
                    T3Sample.message("3", "hidden", from: "system", at: 3), T3Sample.message("4", "  ", at: 4)
                ]))
            let messages = T3Transcript.messages(thread: state, outbox: [], isLive: true)
            #expect(texts(messages) == ["Hello", "Hi"])
            #expect(messages.map(\.role) == [.user, .assistant])
            let again = T3Transcript.messages(thread: state, outbox: [], isLive: true)
            #expect(messages.map(\.id) == again.map(\.id))
        }

        @Test func anotherAgentsNoteIsMarkedAndCut() throws {
            let long = String(repeating: "a", count: 900)
            let state = try T3Sample.state(
                T3Sample.snapshot(messages: [T3Sample.message("1", long, from: "user", by: "agent")]))
            let text = try #require(
                T3Transcript.messages(thread: state, outbox: [], isLive: true).first?.text)
            #expect(text.hasPrefix("From another agent:"))
            #expect(text.count < 400)
        }

        @Test func aFailedRunIsShownWithItsReason() throws {
            let state = try T3Sample.state(
                T3Sample.snapshot(
                    messages: [T3Sample.message("1", "Go", from: "user", run: "run-1")],
                    runs: [T3Sample.run("run-1", "failed"), T3Sample.run("run-2", "failed", ordinal: 2)],
                    items: [T3Sample.failure(run: "run-1", "Out of credit")]))
            let failed = T3Transcript.messages(thread: state, outbox: [], isLive: true)
                .filter { $0.state == .failed }
            #expect(failed.count == 2)
            #expect(texts(failed).contains("Out of credit"))
        }

        @Test func workInProgressShowsOneEmptyReply() throws {
            let state = try T3Sample.state(
                T3Sample.snapshot(
                    messages: [T3Sample.message("1", "Go", from: "user")],
                    runs: [T3Sample.run("r", "running")]))
            let live = T3Transcript.messages(thread: state, outbox: [], isLive: true)
            #expect(live.last?.state == .streaming)
            #expect(live.last?.text.isEmpty == true)
            #expect(T3Transcript.messages(thread: state, outbox: [], isLive: false).count == 1)
        }

        @Test func anUndeliveredMessageSaysSo() throws {
            var message = T3OutgoingMessage(text: "Lost?", threadID: "t", createdAt: .now)
            message.state = .undelivered(.unconfirmed)
            let shown = T3Transcript.messages(thread: T3ThreadState(), outbox: [message], isLive: true)
            #expect(shown.map(\.role) == [.user, .assistant])
            #expect(shown.last?.state == .failed)
        }

        @Test func aLongThreadShowsItsRecentPart() throws {
            let many = (0..<200).map { T3Sample.message("\($0)", "Reply \($0)", at: $0 / 4) }
            let state = try T3Sample.state(T3Sample.snapshot(messages: many))
            let shown = T3Transcript.messages(thread: state, outbox: [], isLive: true)
            #expect(shown.count == T3Transcript.messageLimit)
            #expect(shown.last?.text == "Reply 199")
        }
    }
}
