import SwiftUI

struct ConnectView: View {
    private static let commonReason = "Needs Tokenroom on a Mac. This build of Tokenroom can't keep a sign-in on this iPhone."

    var store: MobileStore
    var date: Date = .now
    @State private var signingIn: Provider?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let list = store.connectList(now: date).map { entry in
            guard entry.action == .signIn, store.sessions == nil else { return entry }
            return (entry.provider, PhoneConnect.Action.needsMac(reason: Self.commonReason))
        }
        let signedIn = PhoneSignIn.providers.filter { store.sessionProviders.contains($0) }
        let notOnPlan = PhoneSignIn.providers.filter { provider in
            let owner = PhoneSignIn.sessionOwner(for: provider)
            return owner != provider && store.sessionProviders.contains(owner) && !signedIn.contains(provider)
        }
        let toSignIn = list.filter { $0.action == .signIn && !signedIn.contains($0.provider) && !notOnPlan.contains($0.provider) }
            .sorted { (PhoneSignIn.providers.firstIndex(of: $0.provider) ?? 0) < (PhoneSignIn.providers.firstIndex(of: $1.provider) ?? 0) }
        let fromMac = list.filter { $0.action == .fromMac && !signedIn.contains($0.provider) }
        let needsMac = list.filter { entry in
            if case .needsMac = entry.action { true } else { false }
        }
        List {
            if !signedIn.isEmpty || !notOnPlan.isEmpty {
                Section {
                    ForEach(signedIn) { provider in
                        NavigationLink {
                            PlanSessionView(store: store, provider: provider)
                        } label: {
                            ConnectRow(provider: provider, detail: sessionDetail(for: provider))
                        }
                    }
                    ForEach(notOnPlan) { provider in
                        ConnectRow(provider: provider, detail: "Not on your \(PhoneSignIn.sessionOwner(for: provider).displayName) plan. Tokenroom checks again each day.")
                    }
                } header: {
                    Text("On this iPhone")
                } footer: {
                    Text("These sign-ins stay in this iPhone's Keychain. Only their usage goes to your other devices.")
                }
            }
            if !toSignIn.isEmpty {
                Section {
                    ForEach(toSignIn, id: \.provider) { entry in
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                            : AnyLayout(HStackLayout(spacing: 12))
                        layout {
                            ConnectRow(provider: entry.provider, detail: Self.pitch(for: entry.provider))
                            Button("Sign in") { signingIn = entry.provider }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .fontWeight(.medium)
                                .fixedSize()
                                .frame(minHeight: 44)
                                .accessibilityLabel("Sign in to \(entry.provider.displayName)")
                        }
                    }
                    SettingsDisclosure("How these sign-ins work", text: "Tokenroom reads these plans the way their own apps and command-line tools do, which those companies don't document for other apps. Tokenroom isn't affiliated with OpenAI, xAI, or Cursor.")
                } header: {
                    Text("Sign in on this iPhone")
                } footer: {
                    Text("You sign in on each company's own page; Tokenroom never sees your password. This reading is unofficial, so a sign-in can stop working without notice.")
                }
            }
            keySection
            if !fromMac.isEmpty {
                Section {
                    ForEach(fromMac, id: \.provider) { entry in
                        ConnectRow(provider: entry.provider, detail: CollectorKind.mac.phrase)
                    }
                } header: {
                    Text("From your Mac")
                } footer: {
                    Text("Your Mac reads these with the logins it already has and sends only the usage here.")
                }
            }
            if !needsMac.isEmpty {
                let guidance = Self.macGuidance(
                    for: store.relayPhase, unavailableText: store.relayUnavailableText,
                    includesSignInPlans: needsMac.contains { $0.action == .needsMac(reason: Self.commonReason) }
                )
                Section {
                    ForEach(needsMac, id: \.provider) { entry in
                        if case .needsMac(let reason) = entry.action {
                            ConnectRow(provider: entry.provider, detail: reason == Self.commonReason ? nil : reason.replacingOccurrences(of: "Needs Tokenroom on a Mac. ", with: ""))
                        }
                    }
                    if guidance.offersSetup {
                        macLink
                    }
                } header: {
                    Text("Needs Tokenroom on a Mac")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(guidance.footer)
                        if guidance.offersSetup && BuildSigning.usesDevelopmentCloud {
                            Text(BuildSigning.developmentNotice)
                        }
                    }
                }
            }
        }
        .sheetExitButton()
        .navigationTitle("Plans")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $signingIn) { provider in
            PlanSignInView(store: store, provider: provider)
        }
    }

    private var keySection: some View {
        Section {
            NavigationLink {
                KeysView(store: store)
            } label: {
                SettingsRowLabel("Add an API key", symbol: "key.fill", tint: .gray)
            }
        } footer: {
            Text("Copilot, OpenRouter, DeepSeek, Kimi Code, Z.ai, and more read right from this iPhone with a key. The key stays here.")
        }
    }

    private var macLink: some View {
        Link(destination: TokenroomIdentity.repositoryURL.appendingPathComponent("releases")) {
            LabeledContent {
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            } label: {
                SettingsRowLabel("Get Tokenroom for Mac", symbol: "laptopcomputer", tint: .blue)
            }
        }
        .foregroundStyle(.primary)
    }

    static func macGuidance(
        for phase: MobileStore.RelayPhase, unavailableText: String, includesSignInPlans: Bool
    ) -> (offersSetup: Bool, footer: String) {
        if phase == .unavailable {
            return (false, "\(unavailableText) This iPhone can't receive readings from your Mac.")
        }
        let footer = includesSignInPlans
            ? "This build of Tokenroom can't keep a sign-in on this iPhone. Install Tokenroom on a Mac with the same Apple Account, and usage shows here."
            : "These plans keep their login inside a tool on a Mac, and can't be read by another app on this iPhone. Install Tokenroom on a Mac with the same Apple Account, and their usage shows here."
        return (true, footer)
    }

    static func pitch(for provider: Provider) -> String {
        switch provider {
        case .openai: "ChatGPT plan limits for Codex. Approve a code on OpenAI's page."
        case .grok: "SuperGrok limits for Grok Build. Approve a code on xAI's page."
        case .cursor: "Cursor plan usage. Sign in on Cursor's page, with Grok or X if that's your account. Reads Grok Bot too."
        case .grokBot: "Grok Bot runs on your Cursor account. Sign in on Cursor's page, with Grok or X if that's your account."
        default: "Sign in on this iPhone."
        }
    }

    private func sessionDetail(for provider: Provider) -> String {
        let message = store.reading(id: provider.rawValue)?.provider.message
        if store.refusedSessions.contains(PhoneSignIn.sessionOwner(for: provider))
            || message == PhoneSessionClient.needsSignIn || message == PhoneSessionClient.clientRefused {
            return "Sign in again"
        }
        if store.pausedSessions.contains(provider) {
            return MacCoveragePause.detail(planName: PhoneSignIn.planName(for: provider))
        }
        let sharing = PhoneSignIn.sharingSession(with: provider).filter { $0 != provider }
        guard let other = sharing.first, store.sessionProviders.contains(other) else { return CollectorKind.thisPhone.phrase }
        return "\(CollectorKind.thisPhone.phrase) · same sign-in as \(other.displayName)"
    }
}

struct PlanSessionView: View {
    var store: MobileStore
    var provider: Provider
    @Environment(\.dismiss) private var dismiss
    @State private var metadata: PhoneSessionMetadata?
    @State private var signingIn = false
    @State private var confirmsSignOut = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: metadata?.state == .rejected ? "Needs a new sign-in" : CollectorKind.thisPhone.phrase)
                if let metadata {
                    LabeledContent("Signed in", value: metadata.addedAt.formatted(date: .abbreviated, time: .shortened))
                }
                if let message = store.reading(id: provider.rawValue)?.provider.message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Tokenroom reads only this plan's usage with this sign-in, and renews it on its own. It stays in this iPhone's Keychain, and never goes to iCloud, your Watch, or your other devices.")
            }
            Section {
                Button("Sign in again") { signingIn = true }
                Button("Sign out on this iPhone", role: .destructive) { confirmsSignOut = true }
            } footer: {
                Text(error ?? signOutNote)
            }
        }
        .sheetExitButton()
        .navigationTitle(provider.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.sessionProviders) {
            metadata = await store.sessionMetadata(for: provider)
        }
        .sheet(isPresented: $signingIn) {
            PlanSignInView(store: store, provider: provider)
        }
        .confirmationDialog("Sign out of \(signOutNames) on this iPhone?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                Task {
                    do {
                        try await store.removeSession(for: provider)
                        dismiss()
                    } catch {
                        self.error = "Couldn't sign out. Try again."
                    }
                }
            }
        }
    }
}

extension PlanSessionView {
    var signOutNames: String {
        PhoneSignIn.sharingSession(with: provider).map(\.displayName).joined(separator: " and ")
    }

    var signOutNote: String {
        "Signing out deletes this iPhone's sign-in for \(signOutNames). It doesn't sign you out anywhere else."
    }
}

private struct ConnectRow: View {
    var provider: Provider
    var detail: String?

    var body: some View {
        HStack(alignment: detail == nil ? .center : .top, spacing: 12) {
            ProviderMark(provider: provider, size: 30)
            if let detail {
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.displayName)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(provider.displayName)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        .accessibilityElement(children: .combine)
    }
}
