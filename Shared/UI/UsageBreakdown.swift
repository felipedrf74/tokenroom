import SwiftUI

struct UsageBreakdown: View {
    var provider: RelayProvider
    var date: Date
    var estimatedWindowID: String? = nil

    private struct Section: Identifiable {
        var id: String
        var days: DailySpendSummary?
        var parts: UsagePartsSummary?
    }

    private var sections: [Section] {
        let balances = provider.windows.count { $0.parts?.kind == .balance }
        return provider.windows.flatMap { window -> [Section] in
            let checked = provider.effectiveCheckedAt(for: window)
            let days = DailySpendSummary(window: window, checkedAt: checked, isLive: provider.isLive, namesEstimate: window.id != estimatedWindowID, now: date)
            var parts = UsagePartsSummary(window: window, checkedAt: checked, now: date)
            if window.parts?.kind == .balance, balances == 1 { parts?.total = nil }
            return [days.map { Section(id: "\(window.id)-days", days: $0) }, parts.map { Section(id: "\(window.id)-parts", parts: $0) }].compactMap { $0 }
        }
    }

    var body: some View {
        ForEach(sections) { section in
            #if os(macOS)
            Divider()
            content(section)
            #else
            SwiftUI.Section { content(section).padding(.vertical, 4) }
            #endif
        }
    }

    @ViewBuilder private func content(_ section: Section) -> some View {
        if let days = section.days { DailySpendView(summary: days) }
        if let parts = section.parts { UsagePartsView(summary: parts) }
    }
}

private enum BreakdownFont {
    #if os(macOS)
    static let title = Font.system(size: 13, weight: .semibold)
    static let titleColor = Color.primary
    static let label = Font.system(size: 12)
    static let value = Font.system(size: 13, weight: .medium)
    static let note = Font.system(size: 11)
    #else
    static let title = Font.subheadline.weight(.medium)
    static let titleColor = Color.secondary
    static let label = Font.subheadline
    static let value = Font.subheadline.weight(.medium)
    static let note = Font.caption
    #endif
}

struct DailySpendView: View {
    var summary: DailySpendSummary
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Daily spend")
                .font(BreakdownFont.title)
                .foregroundStyle(BreakdownFont.titleColor)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                UsageFactsGrid(facts: summary.facts, columns: typeSize.isAccessibilitySize ? 1 : 3,
                               labelFont: BreakdownFont.note, valueFont: BreakdownFont.value, detailFont: BreakdownFont.note)
                VStack(alignment: .leading, spacing: 4) {
                    DailyBars(bars: summary.bars, slots: summary.slots, today: summary.today)
                        .frame(height: 36)
                    HStack {
                        Text(summary.firstDay)
                        Spacer(minLength: 8)
                        Text(summary.lastDay)
                    }
                    .font(BreakdownFont.note)
                    .foregroundStyle(.secondary)
                }
                if let highest = summary.highest {
                    Text(highest)
                        .font(BreakdownFont.note)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary.spoken)
            Text(summary.note)
                .font(BreakdownFont.note)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DailyBars: View {
    var bars: [Double]
    var slots: Int
    var today: Int

    var body: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(max(slots, 1))
            let width = max(step * 0.62, 1)
            for slot in 0..<slots {
                let known = bars.indices.contains(slot)
                let height = known && bars[slot] > 0 ? max(CGFloat(bars[slot]) * size.height, 2) : 1
                let bar = CGRect(x: CGFloat(slot) * step + (step - width) / 2, y: size.height - height, width: width, height: height)
                let color = height > 1 ? (slot == today ? Color.primary.opacity(0.7) : TokenroomTokens.chartLine.opacity(0.6))
                    : (known ? TokenroomTokens.chartLine.opacity(0.6) : TokenroomTokens.track)
                context.fill(Path(roundedRect: bar, cornerRadius: min(width / 4, height / 2)), with: .color(color))
            }
        }
    }
}

struct UsagePartsView: View {
    var summary: UsagePartsSummary
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row(summary.title, summary.total, labelFont: BreakdownFont.title, isTitle: true)
            ForEach(summary.rows, id: \.label) { item in
                row(item.label, item.value, labelFont: BreakdownFont.label, isTitle: false)
            }
            if let note = summary.note {
                Text(note)
                    .font(BreakdownFont.note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ label: String, _ value: String?, labelFont: Font, isTitle: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label).font(labelFont).lineLimit(1)
                Spacer(minLength: 0)
                figure(value, isTitle: isTitle).lineLimit(1)
            }
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(labelFont).fixedSize(horizontal: false, vertical: true)
                    figure(value, isTitle: isTitle)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(label).font(labelFont).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    figure(value, isTitle: isTitle).lineLimit(1).fixedSize()
                }
            }
        }
        .foregroundStyle(isTitle ? BreakdownFont.titleColor : .primary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isTitle ? .isHeader : [])
    }

    @ViewBuilder private func figure(_ value: String?, isTitle: Bool) -> some View {
        if let value {
            Text(value).font(isTitle ? BreakdownFont.title : BreakdownFont.value).monospacedDigit()
        }
    }
}
