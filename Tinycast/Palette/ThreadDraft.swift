/// The unsent text of the T3 Code chat, kept while another screen is open.
struct ThreadDraft {
    private(set) var text = ""
    /// What Tab last brought along from the launcher, and the draft it was added to.
    private var carried = ""
    private var original = ""

    /// Adds what was typed in the launcher, and returns what the chat's field shows.
    mutating func open(carrying typed: String) -> String {
        let typed = typed.allSatisfy(\.isWhitespace) ? "" : typed
        // Going back restores the launcher's text, so the same words can arrive a second time.
        guard typed.isEmpty || typed != carried || !text.contains(typed) else { return text }
        original = text
        carried = typed
        text = Self.join(original, carried)
        return text
    }

    mutating func keep(_ field: String) {
        text = field
    }

    /// The launcher's text, if nothing was changed since: it only passed through, so it moves on.
    mutating func pass(_ field: String) -> String? {
        guard !carried.isEmpty, field == Self.join(original, carried) else { return nil }
        text = original
        defer { carried = "" }
        return carried
    }

    private static func join(_ first: String, _ second: String) -> String {
        [first, second].filter { !$0.isEmpty }.joined(separator: " ")
    }
}
