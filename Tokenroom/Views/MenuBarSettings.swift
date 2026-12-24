import SwiftUI

struct MenuBarSettings: View {
    @Bindable var store: QuotaStore

    var body: some View {
        Form {
            SettingsHeaderSection()
            Section {
                PopoverStyleGallery(selection: $store.settings.popoverStyle)
                    .padding(.vertical, 4)
            } header: {
                SettingsSectionTitle("Usage popover")
            } footer: {
                Text("\(store.settings.popoverStyle.summary) You can also switch styles with the palette button in the popover.")
            }
            Section {
                MenuBarPreviewStrip(meters: previewMeters, style: store.settings.menuStyle)
                if store.settings.menuStyle == .meters {
                    MenuBarLegend()
                }
                Picker("Style", selection: $store.settings.menuStyle) {
                    ForEach(MenuBarStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                Picker("Refresh every", selection: Binding(
                    get: { store.settings.refreshMinutes },
                    set: { store.setRefreshMinutes($0) }
                )) {
                    Text("5 minutes").tag(5)
                    Text("10 minutes").tag(10)
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                }
            } header: {
                SettingsSectionTitle("Menu bar")
            } footer: {
                if store.settings.menuStyle == .meters {
                    Text("Height and color both show how much of a limit is used. Two bars side by side are two limits of the same plan, such as weekly and 5-hour. Hover over the menu bar for the exact numbers.")
                }
                if previewMeters.contains(where: { $0.weeklyPair != nil }) {
                    if store.settings.menuStyle == .meters {
                        Text("A lock marks a blocked balance. An hourglass marks a session at its limit.")
                    } else {
                        Text("At a limit, the menu bar shows how much is left on the other quota. A lock means another limit blocks that balance. An hourglass means both a weekly quota and a separate session are full.")
                    }
                }
                if store.menuMeters.count > 6, store.settings.menuStyle != .highest {
                    Text("Many providers are showing. Most urgent only keeps the menu bar narrow so macOS doesn't hide it.")
                }
            }
            Section {
                ForEach(store.popoverProviders) { provider in
                    Toggle(isOn: Binding(
                        get: { store.settings.showsInMenuBar(provider) },
                        set: { store.settings.setShowsInMenuBar(provider, $0) }
                    )) {
                        HStack(spacing: 8) {
                            ProviderMark(provider: provider, size: 18, showsSharedXPlan: store.activeSharedXSource == provider)
                            Text(store.usageTitle(provider))
                        }
                    }
                }
            } header: {
                SettingsSectionTitle("Show in menu bar")
            } footer: {
                Text("Hidden providers stay in the popover. Balances without a limit never show in the menu bar.")
            }
        }
        .formStyle(.grouped)
    }

    private var previewMeters: [MenuMeter] {
        let live = MenuBarLayout.preview(store.menuMeters, style: store.settings.menuStyle)
        if !live.isEmpty { return live }
        let tracks = QuotaTracks(
            outer: RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 78, resetsAt: nil),
            inner: RelayWindow(id: "session", kind: "session", title: "Session", used: 22, resetsAt: nil)
        )
        return [
            MenuMeter(provider: .openai, valueText: "78", usedPercent: 78, isStale: false, isPlaceholder: false,
                      tracks: store.settings.menuStyle == .meters ? tracks : nil, barPace: .onTrack, secondBarPace: .onTrack),
            MenuMeter(provider: .claude, valueText: "64", usedPercent: 64, isStale: false, isPlaceholder: false, barPace: .early(45)),
            MenuMeter(provider: .grok, valueText: "23", usedPercent: 23, isStale: false, isPlaceholder: false, barPace: .onTrack),
        ]
    }
}

private struct MenuBarPreviewStrip: View {
    var meters: [MenuMeter]
    var style: MenuBarStyle
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack {
            Text("Preview")
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            MenuBarLabel(meters: meters, style: style)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    Capsule()
                        .fill(scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.055))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.5)
                )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Menu bar preview, \(style.title)")
    }
}

private struct MenuBarLegend: View {
    private struct Sample: Identifiable {
        var id: String
        var used: Double
        var isStale = false
        var isIndeterminate = false
    }

    private let samples = [
        Sample(id: "Under 50%", used: 30),
        Sample(id: "50% or more", used: 60),
        Sample(id: "75% or more", used: 82),
        Sample(id: "90% or more", used: 96),
        Sample(id: "Old reading", used: 60, isStale: true),
        Sample(id: "No reading", used: 0, isIndeterminate: true),
    ]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(samples) { sample in
                VStack(spacing: 5) {
                    MenuUsageBar(usedPercent: sample.used, color: TokenroomTokens.usageColor(usedPercent: sample.used, isStale: sample.isStale),
                                 isIndeterminate: sample.isIndeterminate)
                    Text(sample.id).font(.system(size: 11)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bar colors: blue under 50% used, yellow from 50%, orange from 75%, red from 90%, gray for an old reading, a dash for no reading")
    }
}

private struct PopoverStyleGallery: View {
    @Binding var selection: PopoverStyle
    @Environment(\.colorScheme) private var colorScheme

    private let columns = [GridItem(.adaptive(minimum: 90, maximum: 120), spacing: 10)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            ForEach(PopoverStyle.allCases) { style in
                let selected = selection == style
                Button {
                    selection = style
                } label: {
                    VStack(spacing: 6) {
                        thumbnail(for: style)
                            .frame(height: 58)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        selected ? TokenroomTokens.control : TokenroomTokens.quietHairline,
                                        lineWidth: selected ? 2 : 0.75
                                    )
                            )
                        Text(style.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .primary : .secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(style.title) popover style")
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
    }

    @ViewBuilder
    private func thumbnail(for style: PopoverStyle) -> some View {
        switch style {
        case .orbit:
            VStack(spacing: 6) {
                orbitRow(fraction: 0.78, color: TokenroomTokens.usageTight)
                Divider().opacity(0.5)
                orbitRow(fraction: 0.35, color: TokenroomTokens.usageHealthy)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        case .instrument:
            VStack(spacing: 6) {
                instrumentRow(filled: 15, color: TokenroomTokens.usageTight)
                instrumentRow(filled: 7, color: TokenroomTokens.usageHealthy)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(TokenroomTokens.instrumentSurface)
        case .strata:
            VStack(spacing: 0) {
                strataRow(fraction: 0.78, color: TokenroomTokens.usageTight, fill: TokenroomTokens.strataBandAlt)
                Rectangle().fill(TokenroomTokens.quietHairline).frame(height: 0.5)
                strataRow(fraction: 0.38, color: TokenroomTokens.usageHealthy, fill: TokenroomTokens.strataBand)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .aurora:
            VStack(spacing: 6) {
                auroraRow(fraction: 0.78, color: TokenroomTokens.usageTight)
                Rectangle().fill(TokenroomTokens.quietHairline).frame(height: 0.5)
                auroraRow(fraction: 0.35, color: TokenroomTokens.usageHealthy)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    LinearGradient(
                        colors: [
                            Color(red: 0.45, green: 0.64, blue: 0.88).opacity(colorScheme == .dark ? 0.14 : 0.16),
                            Color(red: 0.56, green: 0.72, blue: 0.86).opacity(colorScheme == .dark ? 0.04 : 0.05),
                            Color.clear
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
        case .classic:
            VStack(spacing: 5) {
                classicCard(fraction: 0.78, color: TokenroomTokens.usageTight)
                classicCard(fraction: 0.35, color: TokenroomTokens.usageHealthy)
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    private func orbitRow(fraction: CGFloat, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .stroke(TokenroomTokens.track, lineWidth: 2.5)
                .overlay(
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                )
                .frame(width: 14, height: 14)
            VStack(alignment: .leading, spacing: 2.5) {
                Capsule().fill(Color.primary.opacity(0.45)).frame(width: 34, height: 3)
                Capsule().fill(Color.primary.opacity(0.16)).frame(width: 24, height: 2.5)
            }
            Spacer(minLength: 0)
        }
    }

    private func instrumentRow(filled: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Capsule().fill(Color.white.opacity(0.55)).frame(width: 28, height: 2.5)
                Spacer()
                Capsule().fill(Color.white.opacity(0.7)).frame(width: 12, height: 2.5)
            }
            HStack(spacing: 1) {
                ForEach(0..<10, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 0.75)
                        .fill(index * 2 < filled ? color : Color.white.opacity(0.12))
                        .frame(height: 4)
                }
            }
            .padding(1)
            .background(TokenroomTokens.instrumentWell, in: RoundedRectangle(cornerRadius: 2))
        }
    }

    private func strataRow(fraction: CGFloat, color: Color, fill: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Capsule().fill(Color.primary.opacity(0.5)).frame(width: 28, height: 2.5)
                Spacer()
                Capsule().fill(Color.primary.opacity(0.65)).frame(width: 12, height: 2.5)
            }
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 1.5).fill(TokenroomTokens.track)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: geo.size.width * fraction)
                    }
            }
            .frame(height: 5)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .frame(maxHeight: .infinity)
        .background(fill)
    }

    private func auroraRow(fraction: CGFloat, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Capsule().fill(Color.primary.opacity(0.5)).frame(width: 26, height: 2.5)
                Spacer()
                Capsule().fill(Color.primary.opacity(0.6)).frame(width: 10, height: 2.5)
            }
            GeometryReader { geo in
                Capsule().fill(TokenroomTokens.track)
                    .overlay(alignment: .leading) {
                        Capsule().fill(color).frame(width: geo.size.width * fraction)
                    }
            }
            .frame(height: 3.5)
        }
    }

    private func classicCard(fraction: CGFloat, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Capsule().fill(Color.primary.opacity(0.45)).frame(width: 24, height: 2.5)
                Spacer()
                Capsule().fill(Color.primary.opacity(0.55)).frame(width: 11, height: 2.5)
            }
            GeometryReader { geo in
                Capsule().fill(TokenroomTokens.track)
                    .overlay(alignment: .leading) {
                        Capsule().fill(color).frame(width: geo.size.width * fraction)
                    }
            }
            .frame(height: 3.5)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4.5)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}
