import Foundation

/// The answers given so far to one request, which may ask several questions in a row.
struct T3QuestionDraft: Equatable, Sendable {
    let requestID: String
    let questions: [T3Question]
    private(set) var index = 0
    /// Options ticked for the current question, when it takes several.
    private(set) var ticked: Set<Int> = []
    private var answers: [String: T3Answer] = [:]

    init(requestID: String, questions: [T3Question]) {
        self.requestID = requestID
        self.questions = questions
    }

    var current: T3Question { questions[min(index, questions.count - 1)] }

    /// The whole answer once the last question has one.
    var completed: [String: T3Answer]? { index >= questions.count ? answers : nil }

    mutating func choose(_ option: Int) {
        guard completed == nil, current.options.indices.contains(option) else { return }
        guard current.allowsSeveral else {
            return finish(.one(current.options[option].answer))
        }
        ticked.formSymmetricDifference([option])
    }

    /// Typed words stand alone, or join the ticked options.
    @discardableResult
    mutating func write(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard completed == nil, !text.isEmpty, current.allowsText else { return false }
        finish(current.allowsSeveral ? .several(chosen + [text]) : .one(text))
        return true
    }

    @discardableResult
    mutating func submitTicked() -> Bool {
        guard completed == nil, current.allowsSeveral, !ticked.isEmpty else { return false }
        finish(.several(chosen))
        return true
    }

    private var chosen: [String] { ticked.sorted().map { current.options[$0].answer } }

    private mutating func finish(_ answer: T3Answer) {
        answers[current.id] = answer
        index += 1
        ticked = []
    }
}
