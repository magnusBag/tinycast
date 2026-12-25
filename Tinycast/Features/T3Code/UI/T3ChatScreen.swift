import SwiftUI

/// The palette's search field writes to the thread; an open question's options are its rows.
struct T3ChatScreen: PaletteScreen {
    let vm: PaletteState
    let chat: T3ChatManager
    let title: String
    let effects: Effects

    /// What reaches past the chat itself, so the screen can be tested without the app around it.
    struct Effects {
        let stopRun: () -> Void
        let copyLastReply: () -> Void
        let showSettings: () -> Void
    }

    struct Row: Identifiable {
        let id: String
    }

    private var isSetUp: Bool { chat.status != .off }

    /// The question the user can answer now; gone while an answer is on its way.
    private var question: T3Question? {
        guard let draft = chat.questionDraft, draft.completed == nil else { return nil }
        return draft.current
    }

    var rows: [Row] {
        guard let question, !question.options.isEmpty else { return [Row(id: "chat")] }
        return question.options.indices.map { Row(id: "\(question.id):\($0)") }
    }

    private var hasText: Bool { !vm.query.allSatisfy(\.isWhitespace) }

    var primaryActionTitle: String {
        guard isSetUp else { return String(localized: "Open Settings") }
        guard let question else { return String(localized: "Send") }
        if hasText, question.allowsText { return String(localized: "Answer") }
        return question.allowsSeveral ? String(localized: "Select") : String(localized: "Answer")
    }

    func hasPrimaryAction(at selection: Int) -> Bool {
        !isSetUp || hasText || question?.options.isEmpty == false
    }

    func hasActions(at selection: Int) -> Bool { true }

    func activate(at selection: Int) {
        guard isSetUp else { return effects.showSettings() }
        if let question {
            if hasText, question.allowsText {
                if chat.answer(vm.query) { vm.query = "" }
            } else if question.options.indices.contains(selection) {
                chat.choose(option: selection)
            }
        } else if chat.questionDraft == nil, chat.send(vm.query) {
            vm.query = ""
        }
    }

    /// Hands in what was ticked, where a question takes several answers.
    func secondary(at selection: Int) -> Bool { chat.submitTicked() }

    func actions(at selection: Int) -> PopoverMenuContent? {
        var items: [PopoverMenuItem] = []
        if chat.canStop {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Stop Agent"), systemImage: "stop.fill", shortcut: "⌘."
                ) { effects.stopRun() })
        }
        if chat.undelivered != nil {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Send Again"), systemImage: "arrow.clockwise", shortcut: "⌘R"
                ) { retryUndelivered() })
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Take Back Message"),
                    systemImage: "arrow.uturn.backward", shortcut: "⌃X"
                ) { takeBackUndelivered() })
        } else if isSetUp, chat.status != .live {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Reconnect"), systemImage: "arrow.clockwise", shortcut: "⌘R"
                ) { chat.reconnect() })
        }
        if chat.lastReply != nil {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Copy Last Response"), systemImage: "doc.on.doc",
                    startsSection: !items.isEmpty, shortcut: "⇧⌘C"
                ) { effects.copyLastReply() })
        }
        items.append(
            PopoverMenuItem(
                title: String(localized: "T3 Code Settings"), systemImage: "slider.horizontal.3",
                startsSection: !items.isEmpty, shortcut: "⌥⌘,"
            ) { effects.showSettings() })
        return PopoverMenuContent(header: title, items: items)
    }

    func perform(_ shortcut: PaletteShortcut, at selection: Int) -> Bool {
        switch shortcut {
        case .pin where chat.canStop: effects.stopRun()
        case .restart where chat.undelivered != nil: retryUndelivered()
        case .restart where isSetUp && chat.status != .live: chat.reconnect()
        case .delete where chat.undelivered != nil: takeBackUndelivered()
        case .copyFile where chat.lastReply != nil: effects.copyLastReply()
        case .favoriteSlot(let slot) where question?.options.indices.contains(slot) == true:
            chat.choose(option: slot)
        case .settings: effects.showSettings()
        default: return false
        }
        return true
    }

    private func retryUndelivered() {
        guard let message = chat.undelivered else { return }
        chat.retry(id: message.id)
    }

    /// The text goes back to the field, ahead of anything typed since.
    private func takeBackUndelivered() {
        guard let message = chat.undelivered, let text = chat.discard(id: message.id) else { return }
        vm.query = vm.query.isEmpty ? text : text + " " + vm.query
    }

    func body(selection: Int, scroll: ScrollIntent) -> AnyView {
        AnyView(
            T3ChatView(
                chat: chat, title: title, selection: selection,
                onRetry: retryUndelivered, onTakeBack: takeBackUndelivered,
                onSettings: effects.showSettings))
    }
}
