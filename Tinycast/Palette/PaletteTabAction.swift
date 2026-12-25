import Foundation

/// Tab rings the surfaces a reader opens directly; a sub-screen exits to the launcher.
enum PaletteTabAction: Equatable {
    /// The typed text rides along, because both ends narrow their own list by the same query.
    case carryQuery(PaletteMode)
    /// A fresh screen: chat's field holds a half-written message, which is nobody else's search.
    case freshScreen(PaletteMode)
    /// The typed text is the question, so chat opens on the answer rather than an empty composer.
    case ask
    /// The typed text becomes a draft: a message to the T3 Code thread starts real work.
    case draftToThread

    static func resolve(
        mode: PaletteMode, aiEnabled: Bool, clipboardEnabled: Bool, hasThread: Bool = false
    ) -> Self {
        switch mode {
        case .launcher where hasThread: return .draftToThread
        case .t3Chat where !hasThread: return .carryQuery(.launcher)
        // The thread is a stop before the others, so Tab goes on as if from the launcher.
        // A stop that is off leaves the ring, so Tab skips it rather than opening nothing.
        case .launcher, .t3Chat:
            if aiEnabled { return .ask }
            return clipboardEnabled ? .carryQuery(.clipboard) : .carryQuery(.launcher)
        case .ai:
            return clipboardEnabled ? .freshScreen(.clipboard) : .carryQuery(.launcher)
        case .clipboard: return .carryQuery(.launcher)
        default: return .carryQuery(.launcher)
        }
    }
}
