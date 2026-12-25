import Testing

@testable import Tinycast

extension PaletteSuite {
    @Suite("Tabs")
    struct PaletteTabTests {
        struct Press: CustomTestStringConvertible, Sendable {
            let testDescription: String
            let mode: PaletteMode
            var aiEnabled = true
            var clipboardEnabled = true
            let expected: PaletteTabAction

            var action: PaletteTabAction {
                PaletteTabAction.resolve(mode: mode, aiEnabled: aiEnabled, clipboardEnabled: clipboardEnabled)
            }
        }

        @Test(arguments: [
            Press(
                testDescription: "the launcher hands the typed text to chat as the question, not a draft",
                mode: .launcher, expected: .ask),
            Press(
                testDescription: "chat hands on to the clipboard without carrying the unsent draft",
                mode: .ai, expected: .freshScreen(.clipboard)),
            Press(
                testDescription: "the clipboard closes the ring, and one search narrows both lists",
                mode: .clipboard, expected: .carryQuery(.launcher))
        ])
        func theRingStepsFromTheLauncherToChatToTheClipboard(_ press: Press) {
            #expect(press.action == press.expected)
        }

        /// Off, chat has no launcher command and no hotkey; the ring must not strand a reader there.
        @Test(arguments: [
            Press(
                testDescription: "chat off: the launcher flips straight to the clipboard",
                mode: .launcher, aiEnabled: false, expected: .carryQuery(.clipboard)),
            Press(
                testDescription: "chat off: the clipboard still returns to the launcher",
                mode: .clipboard, aiEnabled: false, expected: .carryQuery(.launcher)),
            Press(
                testDescription: "both off: the launcher rings back onto itself",
                mode: .launcher, aiEnabled: false, clipboardEnabled: false, expected: .carryQuery(.launcher)),
            Press(
                testDescription: "clipboard off: chat returns to the launcher",
                mode: .ai, clipboardEnabled: false, expected: .carryQuery(.launcher))
        ])
        func aStopThatIsOffIsSkipped(_ press: Press) {
            #expect(press.action == press.expected)
        }

        /// A sub-screen is reached by a command or a hotkey, so Tab leaves rather than ringing on.
        @Test(arguments: [
            PaletteMode.aiHistory, .emoji, .fileSearch, .calculatorHistory, .quicklinks, .snippets,
            .customCommands, .extensionCommand
        ])
        func aSubScreenExitsToTheLauncher(_ mode: PaletteMode) {
            #expect(
                PaletteTabAction.resolve(mode: mode, aiEnabled: true, clipboardEnabled: true)
                    == .carryQuery(.launcher))
        }

        /// One press per stop from the launcher has to land back on it, or the ring is a dead end.
        @Test(arguments: [
            (true, [PaletteMode.ai, .clipboard, .launcher]),
            (false, [PaletteMode.clipboard, .launcher])
        ])
        func pressingThroughTheRingReturnsToTheLauncher(_ aiEnabled: Bool, _ stops: [PaletteMode]) {
            var mode = PaletteMode.launcher
            var visited: [PaletteMode] = []
            for _ in stops {
                mode = Self.destination(
                    of: PaletteTabAction.resolve(mode: mode, aiEnabled: aiEnabled, clipboardEnabled: true))
                visited.append(mode)
            }
            #expect(visited == stops)
        }

        /// Asking opens chat, so the ring still steps onto it.
        private static func destination(of action: PaletteTabAction) -> PaletteMode {
            switch action {
            case .carryQuery(let next), .freshScreen(let next): next
            case .ask: .ai
            case .draftToThread: .t3Chat
            }
        }

        // MARK: The T3 Code thread

        /// Presses the key the way the palette does, with Quick AI replaced by a note of what it got.
        @MainActor
        private final class Desk {
            let state = PaletteState()
            var aiEnabled = true
            var clipboardEnabled = true
            var hasThread = true
            private(set) var asked: [String] = []

            func tab() {
                let action = PaletteTabAction.resolve(
                    mode: state.mode, aiEnabled: aiEnabled, clipboardEnabled: clipboardEnabled,
                    hasThread: hasThread)
                state.hop(action) {
                    asked.append($0)
                    state.push(mode: .ai)
                }
            }

            @discardableResult
            func type(_ text: String) -> Self {
                state.query = text
                return self
            }
        }

        @Test(arguments: [
            (true, true, [PaletteMode.t3Chat, .ai, .clipboard, .launcher]),
            (false, true, [.t3Chat, .clipboard, .launcher]),
            (true, false, [.t3Chat, .ai, .launcher]),
            (false, false, [.t3Chat, .launcher])
        ])
        @MainActor func theThreadComesBeforeEveryOtherStop(
            _ aiEnabled: Bool, _ clipboardEnabled: Bool, _ stops: [PaletteMode]
        ) {
            let desk = Desk()
            desk.aiEnabled = aiEnabled
            desk.clipboardEnabled = clipboardEnabled
            for _ in 1...2 {
                for stop in stops {
                    desk.tab()
                    #expect(desk.state.mode == stop)
                }
                #expect(!desk.state.canGoBack, "closing the ring never grows the stack")
            }
        }

        @Test @MainActor func withoutAThreadTabAsksQuickAIAsBefore() {
            let desk = Desk().type("why is the sky blue")
            desk.hasThread = false
            desk.tab()
            #expect(desk.state.mode == .ai)
            #expect(desk.asked == ["why is the sky blue"])
            #expect(
                PaletteTabAction.resolve(mode: .t3Chat, aiEnabled: true, clipboardEnabled: true)
                    == .carryQuery(.launcher))
        }

        @Test @MainActor func theTypedTextArrivesAsADraftWithTheCaretBehindIt() {
            let desk = Desk().type("water the beds")
            let caret = desk.state.queryRewriteToken
            desk.tab()
            #expect(desk.state.mode == .t3Chat)
            #expect(desk.state.query == "water the beds")
            #expect(desk.state.queryRewriteToken != caret)
            #expect(desk.asked.isEmpty)
        }

        @Test @MainActor func textThatOnlyPassesThroughReachesTheNextStop() {
            let desk = Desk().type("water the beds")
            desk.tab()
            desk.tab()
            #expect(desk.asked == ["water the beds"])
            #expect(desk.state.pop())
            #expect(desk.state.query.isEmpty, "Quick AI has it now")

            let withoutAI = Desk().type("invoice")
            withoutAI.aiEnabled = false
            withoutAI.tab()
            withoutAI.tab()
            #expect(withoutAI.state.mode == .clipboard)
            #expect(withoutAI.state.query == "invoice")
        }

        @Test @MainActor func aDraftStaysWithTheThread() {
            let desk = Desk()
            desk.tab()
            desk.type("half a message").tab()
            #expect(desk.asked == [""], "an unsent message is never asked elsewhere")
            desk.tab()
            #expect(desk.state.query.isEmpty)
            desk.tab()
            #expect(desk.state.query.isEmpty)
            desk.tab()
            #expect(desk.state.query == "half a message")
        }

        @Test @MainActor func aDraftAndTheTypedTextAreBothKept() {
            let desk = Desk()
            desk.tab()
            desk.type("half a message").state.prepare(mode: .launcher)
            desk.type("water the beds").tab()
            #expect(desk.state.query == "half a message water the beds")
            desk.tab()
            #expect(desk.asked == ["water the beds"])
            #expect(desk.state.pop())
            #expect(desk.state.query == "half a message")
        }

        @Test @MainActor func goingBackAndForthNeverDoublesTheText() {
            let desk = Desk().type("water")
            desk.tab()
            #expect(desk.state.pop())
            #expect(desk.state.query == "water")
            desk.tab()
            #expect(desk.state.query == "water")
            desk.type("water the beds")
            #expect(desk.state.pop())
            #expect(desk.state.query == "water")
            desk.tab()
            #expect(desk.state.query == "water the beds")
        }

        @Test @MainActor func aSentOrClearedDraftDoesNotReturn() {
            let desk = Desk().type("water the beds")
            desk.tab()
            desk.type("").state.prepare(mode: .launcher)
            desk.tab()
            #expect(desk.state.query.isEmpty)
        }
    }
}
