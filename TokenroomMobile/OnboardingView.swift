import SwiftUI

struct OnboardingView: View {
    @Bindable var store: MobileStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    content
                        .frame(minHeight: proxy.size.height, alignment: .top)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not Now") { dismiss() }
                }
            }
        }
        .modifier(SnapshotAppearanceMarker())
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(TokenroomTokens.quietHairline, lineWidth: 0.75)
                            )
                            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    .frame(width: 52, height: 52)
                    .padding(.bottom, 4)
                    .accessibilityHidden(true)
                    Text("Welcome to Tokenroom")
                        .font(.title.bold())
                    Text("See how much of your AI plans you've used, and when they reset.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 0) {
                    Feature(symbol: "chart.line.uptrend.xyaxis", text: "Pace, and when you'd run out")
                    Divider().padding(.leading, 52)
                    Feature(symbol: "bell.badge", text: "Alerts before a limit runs out")
                    Divider().padding(.leading, 52)
                    Feature(symbol: "rectangle.stack", text: "Widgets, Live Activity, and Watch")
                    Divider().padding(.leading, 52)
                    Feature(symbol: "newspaper", text: "New models and official releases")
                }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 16) {
                if leadsWithLocal {
                    localPrimary
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        NavigationLink {
                            ConnectMacView(store: store) { dismiss() }
                        } label: {
                            Text("Connect your Mac")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        Text("Claude, Codex, Cursor, Copilot, and more, from Tokenroom on your Mac through your iCloud.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                VStack(spacing: 0) {
                    if !relayIsUnavailable || store.canSignInOnIPhone {
                        NavigationLink {
                            KeysView(store: store)
                        } label: {
                            keyRow
                        }
                        Divider().padding(.leading, 56)
                    }
                    if leadsWithLocal {
                        if relayIsUnavailable {
                            OptionRow(symbol: "laptopcomputer", title: "Connect your Mac",
                                      text: store.relayUnavailableText,
                                      showsChevron: false)
                                .accessibilityElement(children: .combine)
                        } else {
                            NavigationLink {
                                ConnectMacView(store: store) { dismiss() }
                            } label: {
                                OptionRow(symbol: "laptopcomputer", title: "Connect your Mac", text: "Optional. Adds Claude and more through your iCloud.")
                            }
                        }
                        Divider().padding(.leading, 56)
                    }
                    Button {
                        store.sampleMode = true
                        dismiss()
                    } label: {
                        OptionRow(symbol: "sparkles", title: "Try sample data", text: "Turn it off any time in Settings.")
                    }
                }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                Text("Tokenroom isn't affiliated with any of the providers it shows.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    private var relayIsUnavailable: Bool { store.relayPhase == .unavailable }

    private var leadsWithLocal: Bool { relayIsUnavailable || store.canSignInOnIPhone }

    @ViewBuilder
    private var keyRow: some View {
        if store.connectOnIPhone {
            OptionRow(symbol: "key", title: "Add a key on this iPhone", text: "Copilot, OpenRouter, and more.")
        } else {
            OptionRow(symbol: "key", title: "Add an API key", text: "OpenRouter, DeepSeek, and more.")
        }
    }

    private var localPrimary: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.canSignInOnIPhone {
                NavigationLink {
                    ConnectView(store: store)
                } label: {
                    Text("Sign in to a plan")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text("Codex, Grok Build, Cursor, and Grok Bot. This iPhone checks them itself, no Mac needed.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                NavigationLink {
                    KeysView(store: store)
                } label: {
                    Text(store.connectOnIPhone ? "Add a key on this iPhone" : "Add an API key")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text(store.connectOnIPhone ? "Copilot, OpenRouter, and more, read on this iPhone." : "OpenRouter, DeepSeek, and more, read on this iPhone.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct Feature: View {
    var symbol: String
    var text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct OptionRow: View {
    var symbol: String
    var title: String
    var text: String
    var showsChevron = true
    @ScaledMetric(relativeTo: .title3) private var iconWidth = 30

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .foregroundStyle(.primary)
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

private struct ConnectMacView: View {
    var store: MobileStore
    var close: () -> Void

    var body: some View {
        List {
            Section {
                Step(number: 1, text: "Install Tokenroom on your Mac.")
                Link("Get Tokenroom for Mac", destination: TokenroomIdentity.repositoryURL.appendingPathComponent("releases"))
                Step(number: 2, text: "Open it. It sends its readings to your iCloud on its own (Settings › iPhone & Watch).")
                Step(number: 3, text: "Use the same Apple Account on your Mac and this iPhone.")
                Step(number: 4, text: store.canSignInOnIPhone
                    ? "Keep Tokenroom running on your Mac to keep its providers current. Plans you sign in to and keys you add on this iPhone check here directly."
                    : "Keep Tokenroom running on your Mac to keep these providers' usage current. API keys added on this iPhone can check here directly.")
            } footer: {
                Text("Your Mac sends only usage, reset times, and plan names. Logins and keys never leave it.")
            }
        }
        .navigationTitle("Connect your Mac")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    store.hasOnboarded = true
                    Task { await store.refresh(force: true) }
                    close()
                }
            }
        }
    }

    private struct Step: View {
        var number: Int
        var text: String

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(number)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(text)
            }
        }
    }
}
