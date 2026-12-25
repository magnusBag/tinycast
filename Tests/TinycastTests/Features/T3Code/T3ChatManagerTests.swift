import Foundation
import Testing

@testable import Tinycast

extension T3CodeSuite {
    @MainActor
    @Suite("Chat")
    struct Chat {
        @Test func aThreadIsShownAndKeepsUp() async throws {
            let bench = try T3Bench()
            let socket = try await bench.connect(
                T3Sample.snapshot(messages: [T3Sample.message("1", "Welcome")]))
            #expect(bench.chat.thread.title == "Garden plan")
            // A reply that arrives long after, with nobody asking.
            socket.chunk("1", T3Sample.event(11, "message.updated", T3Sample.message("2", "Done", at: 9)))
            await bench.until { bench.chat.thread.messages.count == 2 }
            #expect(bench.chat.thread.messages.last?.text == "Done")
        }

        @Test func aMessageIsSentAndConfirmedByTheThread() async throws {
            let bench = try T3Bench()
            let socket = try await bench.connect()
            #expect(!bench.chat.send("   "))
            #expect(bench.chat.send(" Hello "))
            let sent = try #require(try await socket.nextRequest())
            let (id, message) = try (#require(sent.id), #require(sent.payload?.messageId))
            #expect(sent.payload?.text == "Hello")
            #expect(bench.chat.pendingMessages.map(\.state) == [.sending])
            socket.chunk(
                "1", T3Sample.event(11, "message.updated", T3Sample.message(message, "Hello", from: "user")))
            socket.succeed(id)
            await bench.until { bench.chat.pendingMessages.isEmpty }
            #expect(bench.chat.thread.messages.map(\.text) == ["Hello"])
        }

        /// The line goes between sending and the answer: the same command, so the server counts it once.
        @Test func aLostAnswerRepeatsTheSameCommandAfterReconnecting() async throws {
            let bench = try T3Bench()
            let first = try await bench.connect()
            bench.chat.send("Hello")
            let sent = try #require(try await first.nextRequest()?.payload)
            first.drop()
            await bench.until { bench.chat.status == .interrupted(.dropped) }
            try await bench.pass(.milliseconds(500))
            let second = try await bench.server.nextSocket()
            let subscription = try #require(try await second.nextRequest())
            #expect(subscription.payload?.afterSequence == 10)
            second.chunk("1", T3Sample.synchronized)
            let repeated = try #require(try await second.nextRequest()?.payload)
            #expect(repeated.commandId == sent.commandId)
            #expect(repeated.messageId == sent.messageId)
        }

        /// The message did arrive, and the thread says so before anything is sent again.
        @Test func aMessageTheThreadAlreadyShowsIsNotRepeated() async throws {
            let bench = try T3Bench()
            let first = try await bench.connect()
            bench.chat.send("Hello")
            let id = try #require(try await first.nextRequest()?.payload?.messageId)
            first.drop()
            try await bench.pass(.milliseconds(500))
            let second = try await bench.server.nextSocket()
            _ = try await second.nextRequest()
            second.chunk(
                "1", T3Sample.event(11, "message.updated", T3Sample.message(id, "Hello", from: "user")),
                T3Sample.synchronized)
            await bench.until { bench.chat.status == .live }
            #expect(bench.chat.pendingMessages.isEmpty)
            bench.chat.send("Next")
            #expect(try await second.nextRequest()?.payload?.text == "Next")
        }

        @Test func aRefusedMessageIsKeptForTheUser() async throws {
            let bench = try T3Bench()
            let socket = try await bench.connect()
            bench.chat.send("Hello")
            socket.fail(try #require(try await socket.nextRequest()?.id), "Thread is archived")
            await bench.until { bench.chat.undelivered != nil }
            let message = try #require(bench.chat.undelivered)
            #expect(message.state == .undelivered(.refused("Thread is archived")))
            #expect(bench.chat.discard(id: message.id) == "Hello")
            #expect(bench.chat.pendingMessages.isEmpty)
        }

        @Test func aMessageWrittenOfflineGoesOutWithTheConnection() async throws {
            let bench = try T3Bench()
            bench.chat.use(bench.target)
            let socket = try await bench.server.nextSocket()
            bench.chat.send("Early")
            #expect(bench.chat.pendingMessages.map(\.state) == [.waiting])
            _ = try await socket.nextRequest()
            socket.chunk("1", T3Sample.snapshot(), T3Sample.synchronized)
            #expect(try await socket.nextRequest()?.payload?.text == "Early")
        }

        @Test func aServerThatIsAwayIsTriedAgain() async throws {
            let bench = try T3Bench()
            bench.chat.use(bench.target)
            for wait in [500, 1_000, 2_000] {
                try await bench.server.nextSocket().drop()
                try await bench.pass(.milliseconds(wait))
            }
            #expect(T3ChatManager.delay(afterAttempt: 50) == .seconds(30))
        }

        /// Sleep can leave a connection that looks open and never speaks again.
        @Test func aSilentLineIsReplaced() async throws {
            let bench = try T3Bench()
            _ = try await bench.connect()
            try await bench.pass(T3ChatManager.silenceLimit)
            try await bench.pass(T3ChatManager.silenceLimit)
            await bench.until { bench.chat.status != .live }
        }

        @Test func anExpiringTokenIsRenewedFirst() async throws {
            let bench = try T3Bench(tokenLifetime: 60)
            bench.grantRenewals()
            try await bench.connect()
            let renewal = try #require(bench.server.requests(to: "/oauth/token").first)
            let body = String(decoding: try #require(renewal.httpBody), as: UTF8.self)
            #expect(body.contains("subject_token=first"))
            #expect(!body.contains("scope="))
            #expect(
                bench.server.requests(to: "/ws").first?.value(forHTTPHeaderField: "Authorization")
                    == "DPoP renewed")
            #expect(bench.vault.stored.withLock { $0["pairing"]?.token } == "renewed")
        }

        @Test func endedAccessStopsAndSaysSo() async throws {
            let bench = try T3Bench()
            bench.server.answer("/oauth/token", status: 401)
            bench.chat.use(bench.target)
            try await bench.server.nextSocket().refuse(with: 401)
            await bench.until { bench.chat.status == .stopped(.accessEnded) }
            // Nothing will send this by itself, so it must not look as if something would.
            bench.chat.send("Hello")
            #expect(bench.chat.undelivered?.state == .undelivered(.notSent))
        }

        @Test func aMissingThreadStopsInsteadOfRetrying() async throws {
            let bench = try T3Bench()
            bench.chat.use(bench.target)
            let socket = try await bench.server.nextSocket()
            _ = try await socket.nextRequest()
            socket.fail("1", "Thread not found")
            await bench.until { bench.chat.status == .stopped(.threadMissing) }
        }

        @Test func textThatDoesNotFitLoadsTheThreadAnew() async throws {
            let bench = try T3Bench()
            let first = try await bench.connect(
                T3Sample.snapshot(messages: [T3Sample.message("1", "Hi", streaming: true)]))
            first.chunk("1", T3Sample.delta(11, "1", offset: 40, "lost"))
            try await bench.pass(.milliseconds(500))
            let second = try await bench.server.nextSocket()
            let subscription = try #require(try await second.nextRequest())
            #expect(subscription.payload?.afterSequence == nil)
        }

        @Test func aQuestionIsAnsweredOnce() async throws {
            let bench = try T3Bench()
            let socket = try await bench.connect(
                T3Sample.snapshot(
                    requests: [T3Sample.request("r")], items: [T3Sample.question(request: "r")]))
            #expect(bench.chat.questionDraft?.current.question == "Which colour?")
            bench.chat.choose(option: 0)
            bench.chat.choose(option: 1)
            let answer = try #require(try await socket.nextRequest())
            #expect(answer.payload?.type == "runtime-request.respond")
            #expect(answer.payload?.requestId == "r")
            #expect(bench.chat.isAnswering)
            socket.succeed(try #require(answer.id))
            socket.chunk(
                "1",
                T3Sample.event(
                    11, "runtime-request.updated", T3Sample.request("r", status: "resolved")))
            await bench.until { bench.chat.questionDraft == nil }
            bench.chat.send("After")
            #expect(try await socket.nextRequest()?.payload?.text == "After")
        }

        @Test func aRefusedAnswerCanBeGivenAgain() async throws {
            let bench = try T3Bench()
            let socket = try await bench.connect(
                T3Sample.snapshot(
                    requests: [T3Sample.request("r")], items: [T3Sample.question(request: "r")]))
            bench.chat.answer("Red")
            socket.fail(try #require(try await socket.nextRequest()?.id), "Too late")
            await bench.until { bench.chat.answerRefusal == "Too late" }
            #expect(!bench.chat.isAnswering)
        }

        @Test func theRunCanBeStopped() async throws {
            let bench = try T3Bench()
            let socket = try await bench.connect(T3Sample.snapshot(runs: [T3Sample.run("run-1", "running")]))
            #expect(bench.chat.canStop)
            async let stopped = bench.chat.stopRun()
            let sent = try #require(try await socket.nextRequest())
            #expect(sent.payload?.type == "run.interrupt")
            #expect(sent.payload?.runId == "run-1")
            socket.succeed(try #require(sent.id))
            #expect(await stopped)
        }

        @Test func anotherThreadStartsEmpty() async throws {
            let bench = try T3Bench()
            _ = try await bench.connect(T3Sample.snapshot(messages: [T3Sample.message("1", "Hi")]))
            bench.chat.use(
                T3ChatTarget(address: bench.target.address, pairingID: "pairing", threadID: "thread-2"))
            #expect(bench.chat.thread.messages.isEmpty)
            let request = try await bench.server.nextSocket().nextRequest()
            #expect(request?.payload?.threadId == "thread-2")
            bench.chat.use(nil)
            #expect(bench.chat.status == .off)
        }
    }

    struct Client {
        private let server = FakeT3Server()
        private var client: T3Client { T3Client(transport: server) }
        private let address = T3ServerAddress("https://t3.example.test")

        @Test func pairingAsksForNoMoreThanTheChatNeeds() async throws {
            server.answer("/oauth/token", ["access_token": "a", "token_type": "DPoP", "expires_in": 3_600])
            let credential = try await client.pair(
                with: try #require(address), code: "A+B", clientName: "Test")
            #expect(credential.token == "a")
            let request = try #require(server.requests.first)
            let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
            #expect(body.contains("scope=orchestration%3Aread%20orchestration%3Aoperate"))
            #expect(body.contains("subject_token=A%2BB"))
            #expect(request.value(forHTTPHeaderField: "DPoP") != nil)
        }

        @Test(arguments: [
            (401, T3Failure.badPairingCode), (400, .notAllowed), (500, .unexpected(status: 500))
        ])
        func aRefusedPairingSaysWhy(_ status: Int, _ failure: T3Failure) async throws {
            server.answer("/oauth/token", status: status)
            await #expect(throws: failure) {
                try await client.pair(with: try #require(address), code: "x", clientName: "Test")
            }
        }

        @Test func aServerThatIsAwayIsNamedAsThat() async throws {
            await #expect(throws: T3Failure.unreachable) {
                try await client.serverName(at: try #require(address))
            }
        }

        @Test func anotherProtocolVersionIsNotUsed() async throws {
            server.answer(
                "/.well-known/t3/environment", ["label": "Desk", "orchestrationProtocolVersion": 3])
            await #expect(throws: T3Failure.incompatible) {
                try await client.serverName(at: try #require(address))
            }
        }
    }
}
