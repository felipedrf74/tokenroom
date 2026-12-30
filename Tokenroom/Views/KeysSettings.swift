import SwiftUI

struct KeysSettings: View {
    @Bindable var store: QuotaStore
    var search = ""
    var closedSheets = 0
    var onAddKey: (Provider) -> Void
    @State private var keyed: Set<Provider> = []
    @State private var budgetRegions: [Provider: String] = [:]
    @State private var budgetClears: [Provider: Int] = [:]

    var body: some View {
        let found = SettingsSearch.providers(Provider.allCases.filter(\.readsWithKey), query: search)
        Form {
            SettingsHeaderSection()
            group("Coding plans", found.filter { $0.access == .codingPlanKey },
                  note: "Tokenroom uses the key your coding tool already has on this Mac (Claude Code settings, the kimi CLI, or OpenCode), or one you add here. Added keys stay in this Mac's Keychain.",
                  row: plainRow)
            group("Official APIs", found.filter { $0.descriptor.fallbackKey != nil },
                  note: "Used when the app's own login is missing or refused: GitHub's documented billing API reads Copilot's AI credits with a fine-grained token.",
                  row: plainRow)
            group("Pay as you go", found.filter { $0.category == .apiBalance },
                  note: "API keys stay in this Mac's Keychain. They're never synced or sent to your iPhone; only the readings are. A reference amount in the key's currency turns a balance into a meter.") {
                keyedProvider($0, budgetLabel: "Reference")
            }
            group("Organization billing", found.filter { $0.category == .orgSpend },
                  note: "Admin and management keys can change your organization. Tokenroom only reads cost and billing with them. Create a dedicated key you can revoke.") {
                keyedProvider($0, budgetLabel: "Monthly budget")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func group<Row: View>(_ title: String, _ providers: [Provider], note: String, @ViewBuilder row: @escaping (Provider) -> Row) -> some View {
        if !providers.isEmpty {
            Section {
                ForEach(providers) { row($0) }
            } header: {
                SettingsSectionTitle(title)
            } footer: {
                Text(note)
            }
        }
    }

    private func plainRow(_ provider: Provider) -> some View {
        KeyRow(provider: provider, keys: CredentialReaders.apiKeys, reload: closedSheets, isEnabled: store.settings.isEnabled(provider)) {
            keyHeader(provider)
        } onAdd: {
            onAddKey(provider)
        } onRemoved: {
            Task { await store.credentialsChanged(for: provider) }
        }
        .padding(.vertical, 2)
    }

    private func keyHeader(_ provider: Provider) -> some View {
        HStack(spacing: 8) {
            ProviderMark(provider: provider, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(provider.displayName)
                Text(store.settings.isEnabled(provider) ? store.accountCaption(provider) : "Off")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func keyedProvider(_ provider: Provider, budgetLabel: String) -> some View {
        let unit = store.budgetUnit(for: provider, region: budgetRegions[provider])
        let reference = store.settings.budgetReference(for: provider)
        return VStack(alignment: .leading, spacing: 8) {
            KeyRow(provider: provider, keys: CredentialReaders.apiKeys, reload: closedSheets, isEnabled: store.settings.isEnabled(provider),
                   onLoaded: { metadata, hasLocalKey in
                       if metadata != nil || hasLocalKey { keyed.insert(provider) } else { keyed.remove(provider) }
                       budgetRegions[provider] = metadata.map { provider.keySpec?.initialChoice(saved: $0) ?? "" }
                   }) {
                keyHeader(provider)
            } onAdd: {
                onAddKey(provider)
            } onRemoved: {
                store.setEnabled(provider, false)
            }
            if keyed.contains(provider) || store.settings.budget(for: provider) != nil {
                BudgetField(label: budgetLabel, currency: unit.uppercased(), resetRevision: budgetClears[provider, default: 0], value: Binding(
                    get: { store.settings.budgetReference(for: provider).flatMap { $0.unit == unit ? $0.amount : nil } },
                    set: { value in
                        store.settings.setBudget(value, for: provider, unit: unit)
                        store.budgetDidChange(for: provider)
                    }
                ))
                .padding(.leading, 28)
            }
            if let reference, reference.unit != unit {
                Text("Saved reference: \(AmountFormat.text(reference.amount, unit: reference.unit)). Enter a new \(unit.uppercased()) amount to replace it; the saved amount only meters \(reference.unit.uppercased()) balances.")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 28)
            } else if let previous = store.settings.budget(for: provider), reference == nil {
                Text("Previous reference: \(previous.formatted(.number)) (currency unknown). Enter it again in \(unit.uppercased()) to activate it.")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 28)
            }
            if store.settings.budget(for: provider) != nil, reference?.unit != unit {
                Button("Clear Saved Reference", role: .destructive) {
                    store.settings.setBudget(nil, for: provider, unit: unit)
                    store.budgetDidChange(for: provider)
                    budgetClears[provider, default: 0] += 1
                }.buttonStyle(.plain).font(.caption).padding(.leading, 28)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct KeyRow<RowLabel: View>: View {
    var provider: Provider
    var keys: APIKeyStore
    var reload = 0
    var isEnabled = false
    var onLoaded: ((APIKeyStore.Metadata?, Bool) -> Void)? = nil
    @ViewBuilder var label: () -> RowLabel
    var onAdd: () -> Void
    var onRemoved: () -> Void
    @State private var metadata: APIKeyStore.Metadata?
    @State private var localKey: String?
    @State private var message: String?
    @State private var removing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                label()
                Spacer(minLength: 8)
                if let metadata {
                    Text("•••• \(metadata.last4)\(metadata.region.map { " · \($0)" } ?? "")")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Button("Replace…", action: onAdd)
                        .disabled(removing)
                        .accessibilityLabel("Replace \(provider.displayName) key")
                    Button(removing ? "Removing…" : "Remove", role: .destructive) {
                        remove()
                    }
                    .disabled(removing)
                    .accessibilityLabel(removing ? "Removing \(provider.displayName) key" : "Remove \(provider.displayName) key")
                } else {
                    Button("Add Key…", action: onAdd)
                        .accessibilityLabel("Add \(provider.displayName) key")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Group {
                if metadata == nil, let localKey {
                    Text(localKey)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if let warning = metadata?.warning {
                    SettingsWarning(warning)
                }
                if let message {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 28)
        }
        .task(id: reload) {
            #if DEBUG
            if UserDefaults.standard.string(forKey: "TokenroomSnapshots") != nil {
                metadata = isEnabled ? .init(last4: "a1b2", addedAt: .now) : nil
                onLoaded?(metadata, false)
                return
            }
            #endif
            let keys = self.keys
            let provider = self.provider
            let loaded = await BlockingIO.run { (keys.metadata(for: provider), LocalKeys.settingsCaption(for: provider)) }
            metadata = loaded.0
            localKey = loaded.1
            onLoaded?(loaded.0, loaded.1 != nil)
        }
    }

    private func remove() {
        guard !removing else { return }
        removing = true
        message = nil
        let keys = self.keys
        let provider = self.provider
        Task {
            defer { removing = false }
            do {
                try await BlockingIO.run { try keys.remove(for: provider) }
                metadata = nil
                onLoaded?(nil, localKey != nil)
                message = nil
                onRemoved()
            } catch {
                message = "Couldn't remove the key from the Keychain."
            }
        }
    }
}

private struct SettingsWarning: View {
    var text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.system(size: 11))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct BudgetField: View {
    var label: String
    var currency: String
    var resetRevision = 0
    @Binding var value: Double?
    @State private var text = ""
    @State private var error: String?
    @State private var edited = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("\(label) (\(currency))").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                TextField("\(label) (\(currency))", text: Binding(get: { text }, set: { text = $0; edited = true }), prompt: Text("None"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder).font(.system(size: 11)).frame(width: 110)
                    .focused($focused).onSubmit(save)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .onAppear { text = value.map { $0.formatted(.number.grouping(.never)) } ?? "" }
        .onChange(of: currency) { _, _ in
            text = value.map { $0.formatted(.number.grouping(.never)) } ?? ""
            edited = false
            error = nil
        }
        .onChange(of: resetRevision) { _, _ in
            text = value.map { $0.formatted(.number.grouping(.never)) } ?? ""
            edited = false
            error = nil
        }
        .onChange(of: focused) { _, focused in if !focused { save() } }
        .onDisappear(perform: save)
    }

    private func save() {
        guard edited else { return }
        switch BudgetInput.parse(text) {
        case .clear: error = nil; value = nil; edited = false
        case .amount(let amount): error = nil; value = amount; edited = false
        case .invalid: error = BudgetInput.error
        }
    }
}

struct AddKeySheet: View {
    var provider: Provider
    var keys: APIKeyStore
    var onSaved: (SavedKeyValidation?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var region: String
    @State private var working = false
    @State private var saving = false
    @State private var validation = KeyValidationRevision()
    @State private var retryWait: RetryWait?
    @State private var message: String?
    @State private var offerSaveAnyway = false
    @State private var acknowledgedAdmin = false
    @State private var warning: String?

    init(provider: Provider, keys: APIKeyStore, onSaved: @escaping () -> Void) {
        self.init(provider: provider, keys: keys) { _ in onSaved() }
    }

    init(provider: Provider, keys: APIKeyStore, onSaved: @escaping (SavedKeyValidation?) -> Void) {
        self.provider = provider
        self.keys = keys
        self.onSaved = onSaved
        _region = State(initialValue: provider.keySpec?.regions.first ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProviderMark(provider: provider, size: 28)
                Text("Add \(provider.displayName) \(provider.keySpec?.label ?? "API key")")
                    .font(.headline)
            }
            SecureField(provider.keySpec?.prefixHint.isEmpty == false ? "\(provider.keySpec!.prefixHint)…" : "Paste your key", text: $key)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 320)
                .disabled(saving)
            if let regions = provider.keySpec?.regions, !regions.isEmpty {
                let picker = Picker(provider.keySpec?.choiceLabel ?? "Account", selection: $region) {
                    ForEach(regions, id: \.self) { Text($0).tag($0) }
                }.disabled(saving)
                if regions.count > 2 {
                    picker.pickerStyle(.menu)
                } else {
                    picker.pickerStyle(.segmented)
                }
            }
            if let url = provider.keySpec?.createURL {
                Link(provider.keySpec?.createTitle ?? "Create a key", destination: url)
                    .font(.system(size: 11))
            }
            if let note = provider.keySpec?.note {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if provider.key?.isAdmin == true {
                VStack(alignment: .leading, spacing: 6) {
                    Text("This is an organization-wide key. It can read and change your organization's settings\(provider == .xaiOrg ? ", billing, and keys" : ""). Tokenroom only reads cost and billing with it, keeps it in this Mac's Keychain, and never sends it to other devices.")
                        .font(.system(size: 11))
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle("I created a dedicated key I can revoke", isOn: $acknowledgedAdmin)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            }
            if let warning {
                SettingsWarning(warning)
            }
            Text(message ?? "Tokenroom only reads your balance and usage with this key. It stays in this Mac's Keychain.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") {
                    guard !saving else { return }
                    invalidateValidation()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(saving)
                if offerSaveAnyway {
                    Button("Save Anyway") { Task { await save() } }
                        .disabled(working || (provider.key?.isAdmin == true && !acknowledgedAdmin))
                }
                Button(working ? (saving ? "Saving…" : "Testing…") : (warning == nil ? "Test & Save" : "Save With This Key")) {
                    if warning == nil {
                        test()
                    } else {
                        Task { await save() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working || (provider.key?.isAdmin == true && !acknowledgedAdmin))
            }
        }
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled(saving)
        .onChange(of: key) { _, _ in invalidateValidation() }
        .onChange(of: region) { _, _ in invalidateValidation() }
        .onDisappear { invalidateValidation() }
        .task {
            guard let spec = provider.keySpec, !spec.regions.isEmpty else { return }
            let keys = self.keys
            let provider = self.provider
            let saved = await BlockingIO.run { keys.metadata(for: provider) }
            if region == spec.initialChoice(saved: nil) {
                region = spec.initialChoice(saved: saved)
            }
        }
    }

    private var regionValue: String? {
        region.isEmpty ? nil : region
    }

    private var credential: APIKeyCredential {
        APIKeyCredential(key: key.trimmingCharacters(in: .whitespacesAndNewlines), region: regionValue)
    }

    private func invalidateValidation() {
        validation.invalidate()
        retryWait = nil
        warning = nil
        message = nil
        offerSaveAnyway = false
    }

    private func test() {
        guard !working else { return }
        working = true
        message = nil
        warning = nil
        offerSaveAnyway = false
        retryWait = nil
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
                if let found = check.warning { warning = found }
                else { await save(snapshot: check.snapshot) }
            case .failure(ProviderError.expired):
                message = provider.keySpec?.wrongKindMessage(for: attempt.credential.key)
                    ?? "Couldn't use this key. Check it and its account, and try again."
            case .failure(ProviderError.notEntitled(let reason)):
                message = reason
            case .failure(ProviderError.unreachable), .failure(ProviderError.rateLimited):
                if case .failure(ProviderError.rateLimited(let until)) = result {
                    let now = Date.now
                    retryWait = RetryWait(until: ProviderStatus.clampedRetry(until, now: now), recordedAt: now)
                }
                message = "Couldn't reach \(provider.displayName) to check the key."
                offerSaveAnyway = true
            case .failure:
                message = "Couldn't read \(provider.displayName)'s answer with this key."
                offerSaveAnyway = true
            }
        }
    }

    private func save(snapshot: QuotaSnapshot? = nil) async {
        guard !working, provider.key?.isAdmin != true || acknowledgedAdmin,
              let attempt = validation.attempt,
              validation.accepts(attempt, current: credential) else { return }
        working = true
        saving = true
        defer { working = false; saving = false }
        let credential = attempt.credential
        let savedWarning = warning
        do {
            let keys = self.keys
            let provider = self.provider
            let outcome = snapshot.map(SavedKeyValidation.Outcome.reading) ?? retryWait.map(SavedKeyValidation.Outcome.limited)
            let saved = try await BlockingIO.run {
                try SavedKeyValidation.save(credential, for: provider, in: keys, warning: savedWarning, outcome: outcome)
            }
            onSaved(saved)
            dismiss()
        } catch {
            message = "Couldn't save the key in the Keychain."
        }
    }

}
