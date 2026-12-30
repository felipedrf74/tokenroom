import SwiftUI

enum SettingsRoute: Hashable {
    case connect
    case keys
    case alerts
    case widgets
    case sync
}

struct MobileSettingsView: View {
    @Bindable var store: MobileStore
    @Binding var path: [SettingsRoute]

    var body: some View {
        let readings = store.readings
        let sync = store.syncStatus()
        NavigationStack(path: $path) {
            Form {
                Section {
                    if store.connectOnIPhone {
                        NavigationLink(value: SettingsRoute.connect) {
                            LabeledContent {
                                if !store.sessionProviders.isEmpty {
                                    Text("\(store.sessionProviders.count)")
                                }
                            } label: {
                                SettingsRowLabel("Plans", symbol: "person.badge.key.fill", tint: .indigo)
                            }
                        }
                    }
                    NavigationLink(value: SettingsRoute.keys) {
                        LabeledContent {
                            if !store.keyedProviders.isEmpty {
                                Text("\(store.keyedProviders.count)")
                            }
                        } label: {
                            SettingsRowLabel("API keys", symbol: "key.fill", tint: .gray)
                        }
                    }
                    NavigationLink(value: SettingsRoute.alerts) {
                        SettingsRowLabel("Alerts", symbol: "bell.badge.fill", tint: .red)
                    }
                    NavigationLink(value: SettingsRoute.widgets) {
                        SettingsRowLabel("Widgets and Watch", symbol: "rectangle.stack.fill", tint: .blue)
                    }
                } footer: {
                    if store.connectOnIPhone {
                        Text("Sign-ins and keys stay in this iPhone's Keychain; they're never synced or sent to your other devices.")
                    } else {
                        Text("Keys stay in this iPhone's Keychain; they're never synced or sent to your other devices.")
                    }
                }

                Section {
                    NavigationLink(value: SettingsRoute.sync) {
                        LabeledContent {
                            Text(sync.text)
                                .foregroundStyle(sync.needsAttention ? AnyShapeStyle(TokenroomTokens.accentText) : AnyShapeStyle(.secondary))
                        } label: {
                            SettingsRowLabel("Sync and devices", symbol: "icloud.fill", tint: sync.tint)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }

                if !store.sampleMode, store.xUsageChoice != .inherited || !store.xConnections.isEmpty {
                    XSubscriptionPicker(choice: $store.xUsageChoice, allowsInheriting: true, available: store.xConnections,
                                        hasWeeklyReading: readings.contains { $0.id == store.xUsageChoice.source?.rawValue && $0.provider.primaryWindow?.windowKind == .weekly })
                }

                Section {
                    Toggle(isOn: $store.sampleMode) {
                        SettingsRowLabel("Sample data", symbol: "sparkles", tint: .orange)
                    }
                } footer: {
                    Text("Shows made-up plans and usage in place of yours.")
                }

                Section {
                    LabeledContent("Version", value: BuildSigning.usesDevelopmentCloud ? "\(TokenroomIdentity.version) (development)" : TokenroomIdentity.version)
                    OutboundRow("Privacy", destination: TokenroomIdentity.privacyURL)
                    OutboundRow("Source code", destination: TokenroomIdentity.repositoryURL)
                } header: {
                    Text("About")
                } footer: {
                    Text("Tokenroom isn't affiliated with any of the providers it shows.")
                }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .connect: ConnectView(store: store)
                case .keys: KeysView(store: store)
                case .alerts: AlertsSettingsView(store: store)
                case .widgets: WidgetsHelpView(store: store)
                case .sync: SyncDevicesView(store: store)
                }
            }
        }
    }
}

struct SyncDevicesView: View {
    var store: MobileStore
    @State private var confirmsDelete = false
    @State private var deleteError: String?
    @State private var deleting = false

    var body: some View {
        let readings = store.readings
        Form {
            Section {
                ReadingsStatusCard(store: store)
                if store.syncStatus().canRetry {
                    Button("Try again") { Task { await store.refresh(force: true) } }
                        .disabled(store.isRefreshing)
                }
            }

            Section {
                if store.relaySources.isEmpty {
                    Text("No device has sent readings yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.relaySources) { source in
                    LabeledContent {
                        if let envelope = source.envelope {
                            TimelineView(.periodic(from: .now, by: 60)) { tick in
                                Text(RelativeTime.ago(envelope.checkedAt, now: tick.date))
                            }
                        } else {
                            Text("Needs a newer Tokenroom")
                        }
                    } label: {
                        SettingsRowLabel(source.label, symbol: source.kind == "iphone" ? "iphone" : "laptopcomputer", tint: .gray)
                    }
                }
            } header: {
                Text("Devices")
            } footer: {
                Text(store.connectOnIPhone
                    ? "Only usage, reset times, and plan names are sent, never sign-ins, logins, or keys."
                    : "Only usage, reset times, and plan names are sent, never logins or keys.")
            }

            Section("Activity") {
                if !store.sampleMode {
                    SyncHealthRows(health: store.syncHealth)
                }
                LabeledContent {
                    Text("\(store.widgetReloadCount) in 24 hours")
                } label: {
                    SettingsRowLabel("Widget updates", symbol: "rectangle.stack", tint: .gray)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Busiest widget's updates, last 24 hours")
                .accessibilityValue("\(store.widgetReloadCount)")
            }

            if !store.sampleMode, !readings.isEmpty {
                Section {
                    ForEach(readings) { reading in
                        LabeledContent {
                            Text(reading.origin.phrase)
                        } label: {
                            Label {
                                Text(reading.provider.name)
                            } icon: {
                                ProviderMark(provider: reading.provider, size: 24)
                            }
                        }
                    }
                } header: {
                    Text("Where readings come from")
                } footer: {
                    Text("Keys and logins stay on the device that reads them. Only usage syncs.")
                }
            }

            Section("How it works") {
                SettingsDisclosure("How readings work", text: store.connectOnIPhone
                    ? "Your devices share readings through your iCloud. Plans you sign in to and providers added with keys check on this iPhone; others check while Tokenroom runs on your Mac."
                    : "Your devices share readings through your iCloud. Providers added with keys can check on this iPhone; other providers check while Tokenroom runs on your Mac.")
                SettingsDisclosure("Keeping usage current", text: updatesText)
            }

            Section {
                Button(deleting ? "Deleting…" : "Delete Tokenroom data from iCloud", role: .destructive) {
                    confirmsDelete = true
                }
                .disabled(deleting || store.relayPhase == .unavailable || store.relayPhase == .noAccount)
            } header: {
                Text("iCloud data")
            } footer: {
                Text(deleteError ?? (store.connectOnIPhone
                    ? "Removes every Tokenroom reading and history from your iCloud, for all your devices. Keys and sign-ins on this iPhone stay."
                    : "Removes every Tokenroom reading and history from your iCloud, for all your devices. Keys on this iPhone stay."))
            }
        }
        .navigationTitle("Sync and devices")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete Tokenroom data from iCloud?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard !deleting else { return }
                deleting = true
                deleteError = nil
                Task {
                    defer { deleting = false }
                    do {
                        try await store.deleteICloudData()
                        deleteError = nil
                    } catch {
                        deleteError = "Couldn't delete Tokenroom's data from iCloud. Try again later."
                    }
                }
            }
        } message: {
            Text("Devices that collect usage send fresh readings on their next check.")
        }
    }

    private var updatesText: String {
        let checks = store.canSignInOnIPhone ? "plans you sign in to and keys you add" : "keys you add"
        let widgets = store.canSignInOnIPhone ? " Widgets that show a plan signed in on this iPhone open Tokenroom to refresh it." : ""
        return "While Usage is open, Tokenroom looks for updates every 2 minutes. Each provider sets how often \(checks) can refresh. Tokenroom requests a background check after 30 minutes. iOS decides when it runs and may skip it. To request a check at a set time, open Shortcuts, choose Automation, then Time of Day and add Refresh Local Usage." + widgets
    }
}

private struct OutboundRow: View {
    var title: String
    var destination: URL

    init(_ title: String, destination: URL) {
        self.title = title
        self.destination = destination
    }

    var body: some View {
        Link(destination: destination) {
            LabeledContent(title) {
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.primary)
    }
}

struct SettingsDisclosure: View {
    var title: String
    var symbol: String?
    var tint: Color
    var text: String

    init(_ title: String, symbol: String? = nil, tint: Color = .gray, text: String) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.text = text
    }

    var body: some View {
        DisclosureGroup {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            if let symbol {
                SettingsRowLabel(title, symbol: symbol, tint: tint)
            } else {
                Text(title)
            }
        }
        .disclosureGroupStyle(QuietDisclosure())
    }
}

private struct QuietDisclosure: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { configuration.isExpanded.toggle() }
            } label: {
                HStack {
                    configuration.label.foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

struct SettingsRowLabel: View {
    var title: String
    var symbol: String
    var tint: Color

    init(_ title: String, symbol: String, tint: Color) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            SettingsTile(symbol: symbol, tint: tint)
        }
    }
}

struct SettingsTile: View {
    var symbol: String
    var tint: Color
    var size: CGFloat = 29

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(tint.gradient))
            .accessibilityHidden(true)
    }
}

private struct SyncHealthRows: View {
    var health: SyncHealth

    var body: some View {
        ForEach(Self.rows, id: \.channel) { row in
            if let entry = health.entry(row.channel) {
                LabeledContent {
                    TimelineView(.periodic(from: .now, by: 60)) { tick in
                        Text(Self.summary(entry, now: tick.date))
                            .foregroundStyle(entry.code == .ok ? AnyShapeStyle(.secondary) : AnyShapeStyle(TokenroomTokens.accentText))
                    }
                } label: {
                    SettingsRowLabel(row.title, symbol: row.symbol, tint: .gray)
                }
                .accessibilityIdentifier("tokenroom.sync.\(row.channel.rawValue)")
            }
        }
    }

    private static let rows: [(channel: SyncHealth.Channel, title: String, symbol: String)] = [
        (.cloudRead, "Last iCloud read", "icloud.and.arrow.down"),
        (.cloudWrite, "Last iCloud send", "icloud.and.arrow.up"),
        (.backgroundRefresh, "Last background refresh", "clock.arrow.circlepath"),
    ]

    static func summary(_ entry: SyncHealth.Entry, now: Date) -> String {
        if entry.code == .ok { return RelativeTime.ago(entry.at, now: now) }
        let attempt = "\(label(entry.code)) \(RelativeTime.ago(entry.at, now: now))"
        guard let lastOK = entry.lastOK else { return attempt }
        return "\(attempt) · worked \(RelativeTime.ago(lastOK, now: now))"
    }

    private static func label(_ code: SyncHealth.Code) -> String {
        switch code {
        case .timedOut: "Timed out"
        case .noAccount: "No account"
        case .unavailable: "Unavailable"
        default: "Failed"
        }
    }
}

private struct ReadingsStatusCard: View {
    var store: MobileStore

    var body: some View {
        HStack(spacing: 14) {
            SettingsTile(symbol: "icloud.fill", tint: store.syncStatus().tint, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("iCloud")
                    .font(.headline)
                Text(store.relayStatusText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                detailView
                if store.needsNewerApp {
                    Text("Update Tokenroom on this iPhone: another device sends readings this version can't read.")
                        .font(.footnote)
                        .foregroundStyle(TokenroomTokens.accentText)
                }
                if BuildSigning.usesDevelopmentCloud {
                    Text(BuildSigning.developmentNotice)
                        .font(.footnote)
                        .foregroundStyle(TokenroomTokens.tight)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var detailView: some View {
        let readings = store.readings
        if !readings.isEmpty {
            let count = readings.count == 1 ? "1 provider" : "\(readings.count) providers"
            if store.sampleMode {
                Text("Sample data · \(count)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if case .ready = store.relayPhase {
                if let checked = readings.lastChecked {
                    TimelineView(.periodic(from: .now, by: 60)) { tick in
                        Text("\(count) · checked \(RelativeTime.ago(checked, now: tick.date))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(count)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct KeysView: View {
    @Bindable var store: MobileStore
    @State private var search = ""

    private let groups: [(title: String, providers: [Provider])] = [
        ("Coding plans", Provider.allCases.filter { $0.access == .codingPlanKey || $0.descriptor.fallbackKey != nil }),
        ("Pay as you go", Provider.allCases.filter { $0.access == .pastedKey && $0.category == .apiBalance }),
        ("Organization billing", Provider.allCases.filter { $0.category == .orgSpend }),
    ]

    var body: some View {
        List {
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.providers.filter { NewsSearch.matches(search, title: $0.displayName, source: $0.rawValue) }) { provider in
                        NavigationLink {
                            KeyEditorView(store: store, provider: provider)
                        } label: {
                            KeyRowLabel(store: store, provider: provider)
                        }
                    }
                }
            }
        }
        .sheetExitButton()
        .navigationTitle("API keys")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Search providers")
    }
}

private struct KeyRowLabel: View {
    var store: MobileStore
    var provider: Provider
    @State private var lookup: APIKeyStore.Lookup?

    var body: some View {
        HStack(spacing: 12) {
            ProviderMark(provider: provider, size: 30)
            Text(provider.displayName)
            Spacer()
            Group {
                switch lookup {
                case nil: Text("Checking…")
                case .unreadable: Text("Unavailable")
                case .some(.none): Text("Add")
                case .found(let metadata): Text("•••• \(metadata.last4)").font(.body.monospaced())
                }
            }
            .foregroundStyle(.secondary)
        }
        .task(id: store.keyedProviders) {
            let result = await store.keyLookup(for: provider)
            guard !Task.isCancelled else { return }
            lookup = result
        }
    }
}

struct KeyEditorView: View {
    var store: MobileStore
    var provider: Provider
    @Environment(\.dismiss) private var dismiss
    @State private var lookup: APIKeyStore.Lookup?
    @State private var key = ""
    @State private var region: String
    @State private var replacing = false
    @State private var working = false
    @State private var saving = false
    @State private var validation = KeyValidationRevision()
    @State private var tested: MobileKeyValidation?
    @State private var message: String?
    @State private var offerSaveAnyway = false
    @State private var acknowledgedAdmin = false
    @State private var budgetText = ""
    @State private var budgetError: String?
    @State private var budgetEdited = false
    @State private var warning: String?

    init(store: MobileStore, provider: Provider) {
        self.store = store
        self.provider = provider
        _region = State(initialValue: provider.keySpec?.regions.first ?? "")
        let unit = store.budgetUnit(for: provider, region: provider.keySpec?.regions.first)
        let reference = store.budgetReference(for: provider)
        _budgetText = State(initialValue: reference?.unit == unit ? reference!.amount.formatted(.number.grouping(.never)) : "")
    }

    private var spec: KeySpec? { provider.keySpec }
    private var budgetUnit: String { store.budgetUnit(for: provider, region: regionValue) }

    var body: some View {
        Form {
            switch lookup {
            case nil:
                ProgressView("Checking for a saved key…")
                    .task {
                        let result = await store.keyLookup(for: provider)
                        guard !Task.isCancelled else { return }
                        if case .found(let metadata) = result, let spec {
                            region = spec.initialChoice(saved: metadata)
                        }
                        lookup = result
                    }
            case .unreadable:
                Section {
                    Text("Couldn't check for a saved key on this iPhone.")
                    Button("Try again") { lookup = nil }
                }
            case .found(let metadata) where !replacing:
                Section {
                    LabeledContent("Key", value: "•••• \(metadata.last4)\(metadata.region.map { " · \($0)" } ?? "")")
                    if let warning = metadata.warning {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.primary)
                    }
                    Button("Replace key") {
                        invalidateValidation()
                        replacing = true
                    }
                    .disabled(working)
                    Button(working ? "Removing…" : "Remove key", role: .destructive) { remove() }
                        .disabled(working)
                } footer: {
                    Text(message ?? "Added \(metadata.addedAt.formatted(date: .abbreviated, time: .omitted)).")
                }
            case .some(.none), .found:
                Section {
                    SecureField(spec?.prefixHint.isEmpty == false ? "\(spec!.prefixHint)…" : "Paste your key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        .disabled(saving)
                    if let regions = spec?.regions, !regions.isEmpty {
                        Picker(spec?.choiceLabel ?? "Account", selection: $region) {
                            ForEach(regions, id: \.self) { Text($0).tag($0) }
                        }.disabled(saving)
                    }
                    if let url = spec?.createURL {
                        Link(spec?.createTitle ?? "Create a key", destination: url)
                    }
                } header: {
                    Text(spec?.label ?? "API key")
                } footer: {
                    Text(message ?? [spec?.note, "Tokenroom only reads usage, balance, or spend with this key. It stays in this iPhone's Keychain."].compactMap { $0 }.joined(separator: " "))
                }
                if let warning {
                    Section {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.primary)
                    }
                }
                if spec?.isAdmin == true {
                    Section {
                        Text("This is an organization-wide key. It can read and change your organization's settings. Tokenroom only reads cost and billing with it.")
                            .font(.footnote)
                        Toggle("I created a dedicated key I can revoke", isOn: $acknowledgedAdmin)
                    }
                }
                Section {
                    Button(working ? (saving ? "Saving…" : "Testing…") : (warning == nil ? "Test and save" : "Save with this key")) {
                        if warning == nil { test() } else { Task { await save() } }
                    }
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working || (spec?.isAdmin == true && !acknowledgedAdmin))
                    if offerSaveAnyway {
                        Button("Save anyway") { Task { await save() } }
                            .disabled(working || (spec?.isAdmin == true && !acknowledgedAdmin))
                    }
                }
            }
            if provider.category != .subscription, lookup != nil, lookup != .unreadable {
                Section {
                    TextField("None", text: Binding(get: { budgetText }, set: { budgetText = $0; budgetEdited = true }))
                        .keyboardType(.decimalPad)
                        .onSubmit(saveBudget)
                        .onChange(of: budgetText) { _, text in
                            budgetError = BudgetInput.parse(text) == .invalid ? BudgetInput.error : nil
                        }
                    if let budgetError { Text(budgetError).font(.footnote).foregroundStyle(.red) }
                    if store.budget(for: provider) != nil, store.budgetReference(for: provider)?.unit != budgetUnit {
                        Button("Clear saved reference", role: .destructive) {
                            store.setBudget(nil, for: provider, unit: budgetUnit)
                            budgetText = ""
                            budgetEdited = false
                            budgetError = nil
                        }
                    }
                } header: {
                    Text(provider.category == .orgSpend ? "Monthly budget (\(budgetUnit.uppercased()))" : "Reference (\(budgetUnit.uppercased()))")
                } footer: {
                    Text(provider.category == .orgSpend
                        ? "A budget turns this month's spend into a meter, with alerts at 80% and 95%."
                        : "The amount you topped up to. It turns the balance into a meter, with an alert when it runs low.")
                    if let reference = store.budgetReference(for: provider), reference.unit != budgetUnit {
                        Text("Saved reference: \(AmountFormat.text(reference.amount, unit: reference.unit)). Enter a new \(budgetUnit.uppercased()) amount to replace it; the saved amount only meters \(reference.unit.uppercased()) balances.")
                    } else if store.budget(for: provider) != nil, store.budgetReference(for: provider) == nil {
                        Text("Previous reference: \(store.budget(for: provider)!.formatted(.number)) (currency unknown). Enter it again in \(budgetUnit.uppercased()) to activate it.")
                    }
                }
            }
        }
        .sheetExitButton()
        .navigationTitle(provider.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: key) { _, _ in invalidateValidation() }
        .onChange(of: region) { _, _ in invalidateValidation() }
        .onChange(of: budgetUnit) { _, unit in
            let reference = store.budgetReference(for: provider)
            budgetText = reference?.unit == unit ? reference!.amount.formatted(.number.grouping(.never)) : ""
            budgetEdited = false
            budgetError = nil
        }
        .onDisappear { invalidateValidation() }
        .onDisappear(perform: saveBudget)
    }

    private var regionValue: String? {
        region.isEmpty ? nil : region
    }

    private var credential: APIKeyCredential {
        APIKeyCredential(key: key.trimmingCharacters(in: .whitespacesAndNewlines), region: regionValue)
    }

    private func invalidateValidation() {
        validation.invalidate()
        tested = nil
        warning = nil
        message = nil
        offerSaveAnyway = false
    }

    private func test() {
        guard store.allowsExternalEffects, !working else { return }
        working = true
        invalidateValidation()
        let attempt = validation.begin(credential)
        Task {
            let result: Result<APIKeyClient.KeyCheck, Error>
            do {
                result = .success(try await APIKeyClient.check(for: provider, key: attempt.credential.key, region: attempt.credential.region))
            } catch { result = .failure(error) }
            working = false
            guard validation.accepts(attempt, current: credential) else { return }
            switch result {
            case .success(let check):
                tested = MobileKeyValidation(provider: provider, attempt: attempt, result: .success(check.snapshot), checkedAt: check.snapshot.fetchedAt)
                if let found = check.warning { warning = found }
                else { await save() }
            case .failure(ProviderError.expired):
                message = spec?.wrongKindMessage(for: attempt.credential.key)
                    ?? "Couldn't use this key. Check it and its account, and try again."
            case .failure(ProviderError.notEntitled(let reason)):
                message = reason
            case .failure(ProviderError.rateLimited(let until)):
                tested = MobileKeyValidation(provider: provider, attempt: attempt, result: .failure(.rateLimited(until: until)), checkedAt: .now)
                fallthrough
            case .failure(ProviderError.unreachable):
                message = "Couldn't reach \(provider.displayName) to check the key."
                offerSaveAnyway = true
            case .failure:
                message = "Couldn't read \(provider.displayName)'s answer with this key."
                offerSaveAnyway = true
            }
        }
    }

    private func save() async {
        guard !working, provider.key?.isAdmin != true || acknowledgedAdmin,
              let attempt = validation.attempt,
              validation.accepts(attempt, current: credential) else { return }
        working = true
        saving = true
        defer { working = false; saving = false }
        let credential = attempt.credential
        let savedWarning = warning
        do {
            try await store.saveKey(credential.key, for: provider, region: credential.region, warning: savedWarning,
                                    validation: tested?.attempt == attempt ? tested : nil)
            dismiss()
        } catch {
            message = "Couldn't save the key in the Keychain."
        }
    }
    private func remove() {
        guard !working else { return }
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                try await store.removeKey(for: provider)
                lookup = APIKeyStore.Lookup.none
                key = ""
                invalidateValidation()
            } catch {
                message = "Couldn't remove the key from the Keychain."
            }
        }
    }

    private func saveBudget() {
        guard provider.category != .subscription, budgetEdited else { return }
        switch BudgetInput.parse(budgetText) {
        case .clear:
            budgetError = nil
            store.setBudget(nil, for: provider, unit: budgetUnit)
            budgetEdited = false
        case .amount(let value):
            budgetError = nil
            if store.budgetReference(for: provider) != BudgetReference(amount: value, unit: budgetUnit) {
                store.setBudget(value, for: provider, unit: budgetUnit)
            }
            budgetEdited = false
        case .invalid: budgetError = BudgetInput.error
        }
    }
}

struct WidgetsHelpView: View {
    @Bindable var store: MobileStore

    var body: some View {
        List {
            WidgetProvidersSection(store: store)
            Section("How to add them") {
                HelpRow(symbol: "square.grid.2x2", title: "Home Screen widgets", text: "Touch and hold the Home Screen, tap Edit, then Add Widget, and search for Tokenroom. Small shows one provider; Medium and Large show several, with a week of history on Large. Touch and hold a widget and tap Edit Widget to choose its style, a list or tiles, or the one provider it leads with.")
                HelpRow(symbol: "lock.rectangle", title: "Lock Screen widgets", text: "Touch and hold the Lock Screen, tap Customize, then Lock Screen, and add Tokenroom's ring, list, or one-line widget.")
                HelpRow(symbol: "timer", title: "Follow a reset", text: "When a session, or a busy week, resets within 8 hours, open the provider, tap Follow, and choose the limit. A countdown stays on the Lock Screen and in the Dynamic Island until it resets.")
                HelpRow(symbol: "switch.2", title: "Control Center and the Action button", text: "Add the Follow Usage control to Control Center, or assign it to the Action button, to follow the most urgent reset with one press.")
                HelpRow(symbol: "applewatch", title: "Apple Watch", text: "Install Tokenroom from the Watch app on this iPhone. The Watch reads your iCloud directly, so it keeps working when this iPhone is away. Add a Tokenroom complication to a watch face, and the Smart Stack shows a limit as it nears its reset.")
            }
        }
        .navigationTitle("Widgets and Watch")
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.editMode, .constant(store.widgetArrangement.order == .manual ? .active : .inactive))
    }
}

private struct WidgetProvidersSection: View {
    @Bindable var store: MobileStore

    private struct Row: Identifiable {
        var id: String
        var name: String
        var mark: ProviderMark
    }

    private var rows: [Row] {
        let present = store.readings.map { Row(id: $0.id, name: $0.provider.name, mark: ProviderMark(provider: $0.provider, size: 28)) }
        let absent = store.widgetArrangement.hidden.subtracting(present.map(\.id)).sorted()
            .compactMap(Provider.init(rawValue:))
            .map { Row(id: $0.rawValue, name: $0.displayName, mark: ProviderMark(provider: $0, size: 28)) }
        let all = present + absent
        return store.widgetArrangement.order == .manual ? store.widgetArrangement.listed(all, id: \.id) : all
    }

    var body: some View {
        let rows = rows
        Section {
            if rows.isEmpty {
                Text("Providers show here once they have a reading.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Order", selection: order(rows)) {
                        Text("Most urgent first").tag(WidgetArrangement.Order.urgency)
                        Text("My order").tag(WidgetArrangement.Order.manual)
                    }
                    .pickerStyle(.segmented)
                    Text(store.widgetArrangement.order == .manual ? "Drag a provider by its handle to move it." : "Limits reached come first, then the most urgent, then the most used.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .moveDisabled(true)
                ForEach(rows) { row in
                    Toggle(isOn: shown(row.id)) {
                        Label {
                            Text(row.name)
                                .foregroundStyle(store.widgetArrangement.isShown(row.id) ? .primary : .secondary)
                        } icon: {
                            row.mark
                                .opacity(store.widgetArrangement.isShown(row.id) ? 1 : 0.45)
                        }
                    }
                }
                .onMove { source, destination in
                    store.widgetArrangement = store.widgetArrangement.moving(rows.map(\.id), from: source, to: destination)
                }
            }
        } header: {
            Text("Providers in widgets")
        } footer: {
            Text("Applies to every Tokenroom widget on this iPhone. A widget set to one provider still shows it.")
        }
    }

    private func shown(_ id: String) -> Binding<Bool> {
        Binding {
            store.widgetArrangement.isShown(id)
        } set: { isOn in
            store.widgetArrangement = store.widgetArrangement.setting(id, shown: isOn)
        }
    }

    private func order(_ rows: [Row]) -> Binding<WidgetArrangement.Order> {
        Binding {
            store.widgetArrangement.order
        } set: { order in
            var arrangement = store.widgetArrangement
            if order == .manual {
                arrangement = arrangement.placing(rows.map(\.id))
            }
            arrangement.order = order
            store.widgetArrangement = arrangement
        }
    }
}

private struct HelpRow: View {
    var symbol: String
    var title: String
    var text: String

    var body: some View {
        SettingsDisclosure(title, symbol: symbol, tint: .blue, text: text)
    }
}
