import SwiftUI

struct T3ChatView: View {
    @Environment(\.metrics) private var metrics
    let chat: T3ChatManager
    let title: String
    let selection: Int
    let onRetry: () -> Void
    let onTakeBack: () -> Void
    let onSettings: () -> Void

    var body: some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) { trouble }
            .safeAreaInset(edge: .bottom, spacing: 0) { waiting }
    }

    @ViewBuilder private var content: some View {
        let pending = chat.pendingMessages
        let messages = T3Transcript.messages(
            thread: chat.thread, outbox: pending, isLive: chat.status == .live)
        if !messages.isEmpty {
            ChatTranscriptView(
                messages: messages, status: T3Transcript.status(thread: chat.thread, outbox: pending),
                usage: nil, surface: .palette)
        } else if chat.status == .off {
            EmptyResults(
                text: String(localized: "Connect to T3 Code"),
                detail: String(localized: "Pair this Mac with your server and choose a thread in Settings."),
                systemImage: CommandID.t3Chat.sfSymbol)
        } else if chat.status == .live {
            EmptyResults(
                text: title, detail: String(localized: "No messages yet."),
                systemImage: CommandID.t3Chat.sfSymbol)
        } else {
            EmptyResults(text: title, systemImage: CommandID.t3Chat.sfSymbol)
        }
    }

    /// Why nothing arrives. A chat that is up to date shows nothing here.
    @ViewBuilder private var trouble: some View {
        switch chat.status {
        case .off, .live: EmptyView()
        case .connecting:
            T3Notice(symbol: "arrow.triangle.2.circlepath", text: String(localized: "Connecting…"))
        case .interrupted(let failure):
            T3Notice(
                symbol: "wifi.exclamationmark", text: failure.message,
                detail: String(localized: "Trying again on its own.")
            ) { Button("Try Again") { chat.reconnect() } }
        case .stopped(let failure):
            T3Notice(symbol: "exclamationmark.triangle.fill", text: failure.message, isUrgent: true) {
                Button("Try Again") { chat.reconnect() }
                Button("Open Settings", action: onSettings)
            }
        }
    }

    /// What the thread, or a message, needs from the user next.
    @ViewBuilder private var waiting: some View {
        if chat.undelivered != nil {
            T3Notice(
                symbol: "exclamationmark.bubble.fill",
                text: String(localized: "A message was not delivered."), isUrgent: true
            ) {
                Button("Send Again", action: onRetry)
                Button("Take Back", action: onTakeBack)
            }
        } else if let draft = chat.questionDraft {
            if draft.completed == nil {
                T3QuestionCard(
                    draft: draft, refusal: chat.answerRefusal, selection: selection,
                    onChoose: { chat.choose(option: $0) }, onSubmit: { chat.submitTicked() })
            } else {
                T3Notice(symbol: "paperplane.fill", text: String(localized: "Sending your answer…"))
            }
        } else if let attention = chat.thread.needsT3Code {
            T3Notice(
                symbol: "hand.raised.fill", text: attention.message,
                detail: String(localized: "Answer this in T3 Code."), isUrgent: true)
        }
    }
}

extension T3Attention {
    fileprivate var message: String {
        switch self {
        case .question: String(localized: "The agent asks a question.")
        case .approval(let prompt?): String(localized: "The agent asks for approval: \(prompt)")
        case .approval(nil): String(localized: "The agent asks for approval.")
        case .secret(let label): String(localized: "The agent asks for a secret: \(label)")
        }
    }
}
