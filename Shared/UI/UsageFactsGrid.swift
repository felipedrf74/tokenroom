import SwiftUI

struct UsageFactsGrid: View {
    var facts: [UsageFact]
    var fitsContent = false
    var columns = 2
    var labelFont: Font = .caption2.weight(.medium)
    var valueFont: Font = .subheadline.weight(.semibold)
    var detailFont: Font = .caption2
    var spacing: CGFloat = 12
    var detailLines = 2
    var isStale = false
    var showsDividers = false

    var body: some View {
        if fitsContent {
            let widestIndex = facts.indices.max {
                max(facts[$0].value.count, facts[$0].detail?.count ?? 0) < max(facts[$1].value.count, facts[$1].detail?.count ?? 0)
            }
            HStack(alignment: .top, spacing: spacing) {
                ForEach(Array(facts.enumerated()), id: \.element.id) { index, fact in
                    if index > 0, showsDividers {
                        Rectangle()
                            .fill(TokenroomTokens.quietHairline)
                            .frame(width: 0.5)
                            .padding(.vertical, 2)
                    }
                    let expands = showsDividers && (facts.count <= 2 || index == widestIndex)
                    cell(fact, equalWidth: expands, compactContent: showsDividers && !expands)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if showsDividers, columns == 2, facts.count == 2 {
            HStack(alignment: .top, spacing: spacing) {
                cell(facts[0], equalWidth: true, compactContent: false)
                Rectangle()
                    .fill(TokenroomTokens.quietHairline)
                    .frame(width: 0.5)
                    .padding(.vertical, 2)
                cell(facts[1], equalWidth: true, compactContent: false)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            grid
        }
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .topLeading), count: max(columns, 1)),
                  alignment: .leading, spacing: spacing) {
            ForEach(facts) { fact in
                cell(fact, equalWidth: true, compactContent: false)
            }
        }
    }

    private func cell(_ fact: UsageFact, equalWidth: Bool, compactContent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(fact.label)
                .font(labelFont)
                .foregroundStyle(.secondary)
            Text(fact.value)
                .font(valueFont)
                .monospacedDigit()
                .foregroundStyle(color(fact.severity))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: compactContent, vertical: true)
            if let detail = fact.detail {
                Text(detail)
                    .font(detailFont)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(detailLines)
                    .fixedSize(horizontal: compactContent, vertical: true)
            }
        }
        .frame(minWidth: compactContent ? 44 : nil, maxWidth: equalWidth ? .infinity : nil, maxHeight: equalWidth ? .infinity : nil, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    private func color(_ severity: Pace.Severity?) -> Color {
        isStale ? .secondary : PaceStyle.color(severity ?? .none, calm: .primary)
    }
}

enum PaceStyle {
    static func color(_ severity: Pace.Severity, calm: Color = .secondary) -> Color {
        switch severity {
        case .critical: TokenroomTokens.criticalText
        case .tight: TokenroomTokens.accentText
        case .watch, .none: calm
        }
    }
}
