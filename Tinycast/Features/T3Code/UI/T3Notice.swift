import SwiftUI

/// One line about the connection or the thread, with what can be done about it.
struct T3Notice<Actions: View>: View {
    @Environment(\.metrics) private var metrics
    let symbol: String
    let text: String
    var detail: String?
    var isUrgent = false
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: metrics.spacing.lg) {
            Image(systemName: symbol)
                .foregroundStyle(isUrgent ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                Text(text)
                    .lineLimit(3)
                if let detail {
                    Text(detail).foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: metrics.spacing.md)
            actions
        }
        .font(metrics.typography.rowTrailing)
        .t3Card(metrics)
        .accessibilityElement(children: .contain)
    }
}

extension T3Notice where Actions == EmptyView {
    init(symbol: String, text: String, detail: String? = nil, isUrgent: Bool = false) {
        self.init(symbol: symbol, text: text, detail: detail, isUrgent: isUrgent) { EmptyView() }
    }
}

extension View {
    /// Glass, since the transcript scrolls beneath it; behind the content, so it keeps its colors.
    func t3Card(_ metrics: InterfaceMetrics) -> some View {
        let shape = RoundedRectangle(cornerRadius: metrics.radius.card, style: .continuous)
        return
            padding(.horizontal, metrics.spacing.lg)
            .padding(.vertical, metrics.spacing.md)
            .background(Theme.Colors.cardFill, in: shape)
            .background { Color.clear.glassEffect(.regular, in: shape) }
            .padding(.horizontal, metrics.spacing.lg)
            .padding(.vertical, metrics.spacing.sm)
    }
}
