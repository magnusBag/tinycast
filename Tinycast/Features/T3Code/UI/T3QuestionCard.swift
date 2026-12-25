import SwiftUI

/// The agent's question, answered with the arrow keys, a click, or the palette's own field.
struct T3QuestionCard: View {
    @Environment(\.metrics) private var metrics
    let draft: T3QuestionDraft
    let refusal: String?
    let selection: Int
    let onChoose: (Int) -> Void
    let onSubmit: () -> Void

    /// Past this the options scroll, so the transcript above keeps some room.
    private static let heightShare: CGFloat = 0.5

    private var question: T3Question { draft.current }

    var body: some View {
        ViewThatFits(in: .vertical) {
            card
            ScrollViewReader { proxy in
                ScrollView { card }
                    .onChange(of: selection) { proxy.scrollTo(selection) }
            }
        }
        .frame(maxHeight: metrics.size.panelHeight * Self.heightShare)
        .fixedSize(horizontal: false, vertical: true)
        .t3Card(metrics)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text(question.question)
                    .font(metrics.typography.panelTitle)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: metrics.spacing.md)
                if draft.questions.count > 1 {
                    Text("\(draft.index + 1) of \(draft.questions.count)")
                        .font(metrics.typography.rowTrailing)
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            ForEach(question.options.indices, id: \.self) { index in
                T3QuestionOption(
                    option: question.options[index], number: index + 1,
                    isTicked: question.allowsSeveral ? draft.ticked.contains(index) : nil,
                    isSelected: selection == index
                ) { onChoose(index) }
                .id(index)
            }
            if let refusal {
                Text(refusal).font(metrics.typography.rowTrailing).foregroundStyle(.orange)
            }
            HStack {
                if question.allowsText {
                    Text(
                        question.options.isEmpty
                            ? "Type your answer above." : "Or type your own answer above."
                    )
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(Theme.Colors.textSecondary)
                }
                Spacer()
                if question.allowsSeveral, !draft.ticked.isEmpty {
                    Button("Send Answer  ⌘↵", action: onSubmit)
                }
            }
        }
    }
}

private struct T3QuestionOption: View {
    @Environment(\.metrics) private var metrics
    let option: T3Question.Option
    let number: Int
    /// Nil where only one can be chosen, which then needs no box to tick.
    let isTicked: Bool?
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: metrics.spacing.lg) {
                if let isTicked {
                    Image(systemName: isTicked ? "checkmark.square.fill" : "square")
                }
                VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                    Text(option.label).font(metrics.typography.rowTitle)
                    if !option.description.isEmpty {
                        Text(option.description)
                            .font(metrics.typography.rowTrailing)
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if number <= 9 { KeyCapChip(text: "⌘\(number)") }
            }
            .padding(.horizontal, metrics.spacing.lg)
            .padding(.vertical, metrics.spacing.sm)
            .background(fill, in: RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isTicked == true || isSelected ? .isSelected : [])
    }

    private var fill: Color {
        if isSelected { return Theme.Colors.selection }
        return isHovered ? Theme.Colors.rowHover : .clear
    }
}
