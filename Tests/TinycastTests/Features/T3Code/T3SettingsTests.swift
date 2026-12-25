import Foundation
import Synchronization
import Testing

@testable import Tinycast

extension T3CodeSuite {
    @MainActor
    @Suite("Settings")
    struct Settings {
        private let scratch: ScratchDefaults
        private let settings: T3ChatSettings
        private let server = FakeT3Server()
        private let vault = T3Bench.Vault()
        private let session: T3SettingsSession

        init() throws {
            scratch = try ScratchDefaults("t3")
            settings = T3ChatSettings(defaults: scratch.defaults)
            session = T3SettingsSession(
                client: T3Client(transport: server), credentials: vault.credentials)
            server.answer(
                "/.well-known/t3/environment", ["label": "Desk", "orchestrationProtocolVersion": 2])
            server.answer("/oauth/token", ["access_token": "a", "token_type": "DPoP", "expires_in": 3_600])
        }

        private func pair(_ link: String = "https://t3.example.test/pair#token=ONE") async {
            await session.pair(link, address: "", clientName: "Test", settings: settings)
        }

        @Test func theChatIsOffUntilTheUserTurnsItOn() {
            #expect(!settings.isEnabled)
            #expect(settings.connection == nil)
        }

        @Test func pairingKeepsTheSecretOutOfTheDefaults() async throws {
            await pair()
            let connection = try #require(settings.connection)
            #expect(connection.displayName == "Desk")
            #expect(connection.target == nil)
            #expect(vault.stored.withLock { $0[connection.pairingID]?.token } == "a")
            let data = try #require(scratch.defaults.data(forKey: "t3ChatConnection"))
            let stored = String(decoding: data, as: UTF8.self)
            #expect(!stored.contains("ONE"))
            #expect(T3ChatSettings(defaults: scratch.defaults).connection == connection)
        }

        @Test func anotherProcessesChangeIsAdopted() async {
            let other = T3ChatSettings(defaults: scratch.defaults)
            await pair()
            settings.isEnabled = true
            other.reload()
            #expect(other.isEnabled)
            #expect(other.connection == settings.connection)
        }

        @Test func pairingAgainKeepsTheThreadAndDropsTheOldAccess() async throws {
            await pair()
            let first = try #require(settings.connection?.pairingID)
            settings.connection?.threadID = T3Sample.thread
            await pair()
            #expect(settings.connection?.threadID == T3Sample.thread)
            #expect(settings.connection?.pairingID != first)
            #expect(vault.stored.withLock { $0.count } == 1)
            await pair("https://other.example.test/pair#token=TWO")
            #expect(settings.connection?.threadID == nil)
        }

        @Test func aFailedPairingChangesNothing() async throws {
            await pair()
            let before = settings.connection
            server.answer("/oauth/token", status: 401)
            await pair()
            #expect(session.problem == T3Failure.badPairingCode.message)
            #expect(settings.connection == before)
            #expect(vault.stored.withLock { $0.count } == 1)
        }

        @Test func onlyAChosenThreadOnAnEnabledChatIsActive() async {
            settings.isEnabled = true
            #expect(settings.activeTarget == nil)
            await pair()
            #expect(settings.activeTarget == nil)
            settings.connection?.threadID = T3Sample.thread
            #expect(settings.activeTarget?.threadID == T3Sample.thread)
            settings.isEnabled = false
            #expect(settings.activeTarget == nil)
        }

        @Test func aBareCodeNeedsAnAddress() async {
            await pair("ONE")
            #expect(session.problem != nil)
            #expect(server.requests.isEmpty)
        }

        @Test func disconnectingDeletesTheAccess() async {
            await pair()
            session.disconnect(settings)
            #expect(settings.connection == nil)
            #expect(vault.stored.withLock { $0.isEmpty })
        }
    }

    @MainActor
    @Suite("Screen")
    struct Screen {
        private let vm = PaletteState()

        private func screen(_ bench: T3Bench) -> T3ChatScreen {
            T3ChatScreen(
                vm: vm, chat: bench.chat, title: "Garden plan",
                effects: .init(stopRun: {}, copyLastReply: {}, showSettings: {}))
        }

        private var asked: String {
            T3Sample.snapshot(
                requests: [T3Sample.request("r")], items: [T3Sample.question(request: "r")])
        }

        @Test func returnSendsAndClearsTheField() async throws {
            let bench = try T3Bench()
            let socket = try await bench.connect()
            #expect(!screen(bench).hasPrimaryAction(at: 0))
            vm.query = "Hello"
            #expect(screen(bench).hasPrimaryAction(at: 0))
            screen(bench).activate(at: 0)
            #expect(vm.query.isEmpty)
            #expect(try await socket.nextRequest()?.payload?.text == "Hello")
        }

        @Test func anOpenQuestionsOptionsAreTheRows() async throws {
            let bench = try T3Bench()
            _ = try await bench.connect(asked)
            #expect(screen(bench).rows.count == 2)
            #expect(screen(bench).perform(.favoriteSlot(1), at: 0))
            #expect(bench.chat.isAnswering)
            // Words typed while the answer is on its way stay in the field.
            vm.query = "Next"
            screen(bench).activate(at: 0)
            #expect(vm.query == "Next")
        }

        @Test func typedWordsAnswerTheQuestion() async throws {
            let bench = try T3Bench()
            let socket = try await bench.connect(asked)
            vm.query = "Red"
            screen(bench).activate(at: 0)
            #expect(try await socket.nextRequest()?.payload?.type == "runtime-request.respond")
            #expect(vm.query.isEmpty)
        }

        @Test func anUndeliveredMessageCanBeTakenBack() async throws {
            let bench = try T3Bench()
            let socket = try await bench.connect()
            bench.chat.send("Lost")
            socket.fail(try #require(try await socket.nextRequest()?.id), "No")
            await bench.until { bench.chat.undelivered != nil }
            vm.query = "and more"
            #expect(screen(bench).perform(.delete, at: 0))
            #expect(vm.query == "Lost and more")
            #expect(bench.chat.pendingMessages.isEmpty)
        }
    }
}
