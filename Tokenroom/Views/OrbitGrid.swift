import SwiftUI

struct OrbitGrid: View {
    var cards: [ProviderCard]
    var numbers: [Provider: Int]
    var isDense: Bool
    var showRemaining: Bool
    var showResets: Bool
    @Binding var preview: Provider?
    var open: (Provider) -> Void

    private struct Entry: Identifiable {
        let id: Provider
        let card: ProviderCard
        let reading: RelayProvider
        let plan: UsageBoard.Plan?
        let limits: [PlanLimit]
        let status: String?

        @MainActor init(_ card: ProviderCard) {
            id = card.provider
            self.card = card
            var reading = card.reading
            reading.name = card.title
            if card.showsSharedXPlan {
                reading.sharedXConnections = XSubscription.connections.filter { $0 != card.provider }.map(\.rawValue)
            }
            self.reading = reading
            status = ProviderCard.compactNote(card.status, provider: card.provider, checkedAt: card.checkedAt, now: card.date)?.text
            if PopoverProviderView.usesStyledReading(card.status) {
                plan = UsageBoard([(reading, [:], "", .mac)], showsAllClose: true, now: card.date,
                                  pacesByProvider: [reading.id: card.windowPaces]).plans.first
            } else {
                plan = nil
            }
            limits = plan.map { OrbitLimits(provider: reading, plan: $0, now: card.date).limits } ?? []
        }

        var columns: Int {
            if plan?.summary.lead != nil { return 3 }
            if plan?.summary.balance != nil { return 2 }
            return 1
        }

        @MainActor var visibleStatus: String? {
            if columns == 3 {
                switch card.status {
                case .stale, .unreachable: return nil
                default: break
                }
            }
            return status
        }

        @MainActor var spoken: String {
            var parts = [card.title]
            if card.showsSharedXPlan { parts.append(XSubscription.members) }
            if let balance = plan?.summary.balance {
                parts.append(ReadingText.headline(balance, now: card.date))
                parts.append(ReadingText.caption(balance, now: card.date))
            }
            for limit in limits {
                let window = limit.window
                if limit.isAwaiting {
                    parts.append(window.displayTitle)
                    parts.append("Reset · awaiting reading")
                    parts.append(OrbitLimits.lastReading(window, provider: reading, now: card.date))
                    continue
                }
                if !limit.isCurrent { parts.append(OrbitLimits.lastReading(window, provider: reading, now: card.date)) }
                parts.append("\(window.displayTitle) \(ReadingText.usedPercentText(window))% used")
                if let left = PopoverInsights.remaining(window, now: card.date) { parts.append(left) }
                if let block = limit.blockNote { parts.append(block) }
                if limit.isReached { parts.append("Limit reached") }
                if let reset = ReadingText.reset(window, now: card.date) { parts.append(reset) }
            }
            if let status { parts.append(status) }
            return parts.joined(separator: ", ")
        }
    }

    private struct Row {
        let first: Entry
        var rest: [Entry] = []
        var entries: [Entry] { [first] + rest }
    }

    private var rows: [Row] {
        var result: [Row] = []
        for card in cards {
            let entry = Entry(card)
            if let last = result.last, last.first.columns == entry.columns, last.entries.count < entry.columns {
                result[result.count - 1].rest.append(entry)
            } else {
                result.append(Row(first: entry))
            }
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows, id: \.first.id) { row in
                if row.first.id != cards.first?.provider {
                    Divider().padding(.horizontal, 20).opacity(0.7)
                }
                if row.first.columns == 1 {
                    let card = row.first.card
                    PopoverProviderView(card: card, style: .orbit, isDense: isDense, shortcut: numbers[card.provider]) {
                        open(card.provider)
                    }
                } else {
                    gridRow(row)
                        .padding(.horizontal, 14)
                }
            }
        }
    }

    @ViewBuilder private func gridRow(_ row: Row) -> some View {
        let entries = row.entries
        HStack(alignment: .top, spacing: 0) {
            ForEach(entries) { entry in
                tile(entry, horizontal: entries.count == 1)
                    .overlay(alignment: .leading) {
                        if entry.id != row.first.id {
                            Rectangle().fill(TokenroomTokens.quietHairline).frame(width: 0.5).padding(.vertical, 14)
                        }
                    }
            }
        }
        if let selected = entries.first(where: { $0.id == preview }) {
            inspector(selected)
                .padding(.bottom, 18)
                .id(selected.id.rawValue)
        }
        ForEach(entries) { entry in
            if let plan = entry.plan, entry.limits.contains(where: { OrbitLimits.runOut($0, now: entry.card.date) != nil }) {
                Button { open(entry.id) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "bell").accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            OrbitNotice(provider: entry.reading, plan: plan, now: entry.card.date)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 3)
            }
        }
    }

    private func tile(_ entry: Entry, horizontal: Bool) -> some View {
        let card = entry.card
        let selected = card.provider == preview
        let shortcut = numbers[card.provider].map { " (⌘\($0) for full details)" } ?? ""
        return Button {
            preview = selected ? nil : card.provider
        } label: {
            VStack(spacing: 6) {
                if let plan = entry.plan, plan.summary.lead != nil {
                    OrbitMeter(provider: entry.reading, plan: plan, now: card.date, showRemaining: showRemaining,
                               showResets: showResets, side: isDense ? 76 : 84, horizontal: horizontal)
                } else if let balance = entry.plan?.summary.balance {
                    wallet(card, balance)
                }
                if let status = entry.visibleStatus {
                    Text(status).font(.system(size: 11)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 10)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(OrbitTileStyle(selected: selected))
        .help("\(selected ? "Hide" : "Preview") \(card.title) limits\(shortcut)")
        .accessibilityRepresentation {
            Button(card.title) { open(card.provider) }
                .accessibilityLabel(entry.spoken)
                .accessibilityHint("Opens every limit and the last 7 days")
                .accessibilityAction(named: selected ? "Close preview" : "Preview limits") {
                    preview = selected ? nil : card.provider
                }
        }
    }

    private func wallet(_ card: ProviderCard, _ window: RelayWindow) -> some View {
        HStack(spacing: 8) {
            ProviderMark(provider: card.provider, size: 23)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Text(ReadingText.headline(window, now: card.date))
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(card.status.isStale ? Color.secondary : Color.primary)
                if let reset = ReadingText.reset(window, now: card.date) {
                    Text(reset).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func inspector(_ entry: Entry) -> some View {
        let card = entry.card
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(card.title).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                Button { open(card.provider) } label: {
                    HStack(spacing: 4) {
                        Text("Full details")
                        Image(systemName: "chevron.right").imageScale(.small)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                Button { preview = nil } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .keyboardShortcut("[", modifiers: .command)
                .accessibilityLabel("Close preview")
            }
            .buttonStyle(.plain)
            if let balance = entry.plan?.summary.balance {
                Text(ReadingText.caption(balance, now: card.date))
                Text(ReadingText.headline(balance, now: card.date)).fontWeight(.semibold)
            }
            ForEach(entry.limits) { limit in
                Divider()
                let window = limit.window
                let reset = PopoverInsights.exactReset(window, now: card.date) ?? "No reset time"
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(window.displayTitle).fontWeight(.medium)
                        Spacer(minLength: 0)
                        if !limit.isAwaiting {
                            Text("\(OrbitLimits.value(limit, remaining: showRemaining)) \(showRemaining ? "left" : "used")")
                                .monospacedDigit()
                                .foregroundStyle(TokenroomTokens.ink(remaining: 100 - window.used,
                                                                    isStale: !limit.isCurrent || limit.blockedBy != nil))
                        }
                    }
                    if showRemaining {
                        Text(reset).foregroundStyle(.secondary)
                    } else {
                        LimitLine(window: window, now: card.date, isDimmed: !limit.isCurrent,
                                  isBlocked: limit.blockedBy != nil, text: reset)
                    }
                    if let block = limit.blockNote {
                        Text(block).foregroundStyle(.secondary)
                    } else if !limit.isCurrent {
                        Text(OrbitLimits.lastReading(window, provider: entry.reading, now: card.date)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .font(.system(size: 12))
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct OrbitTileStyle: ButtonStyle {
    var selected: Bool
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                let shape = RoundedRectangle(cornerRadius: 12)
                shape.fill(Color.primary.opacity(hovered || selected || configuration.isPressed ? 0.055 : 0))
                    .overlay { shape.strokeBorder(Color.secondary.opacity(selected ? 0.65 : 0), lineWidth: 1) }
            }
            .onHover { hovered = $0 }
    }
}
