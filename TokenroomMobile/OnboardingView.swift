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
                    Button(exit.title, action: exit.action)
                }
            }
        }
        .environment(\.sheetExit, exit)
        .modifier(SnapshotAppearanceMarker())
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Image("AppMark")
                        .resizable()
                        .frame(width: 56, height: 56)
                        .padding(.bottom, 4)
                        .accessibilityHidden(true)
                    Text("Welcome to Tokenroom")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("See how much of your AI plans you've used, and when they reset.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Feature(symbol: "chart.line.uptrend.xyaxis", text: "How much is left, and when you'd run out")
                    Feature(symbol: "bell.badge", text: "Alerts before a limit runs out")
                    Feature(symbol: "rectangle.stack", text: "Widgets, Live Activity, and Watch")
                    Feature(symbol: "newspaper", text: "New models and official releases")
                }
            }

            VStack(alignment: .leading, spacing: 16) {
                if leadsWithLocal {
                    localPrimary
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        NavigationLink {
                            ConnectMacView(store: store)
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
                                ConnectMacView(store: store)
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
        .padding(.top, 4)
        .padding(.bottom, 24)
    }

    private var exit: SheetExit { Self.exit(from: store) { dismiss() } }

    static func exit(from store: MobileStore, dismiss: @escaping () -> Void) -> SheetExit {
        SheetExit(isDone: store.hasConnection, action: dismiss)
    }

    private var relayIsUnavailable: Bool { store.relayPhase == .unavailable }

    private var leadsWithLocal: Bool { relayIsUnavailable || store.canSignInOnIPhone }

    @ViewBuilder
    private var keyRow: some View {
        if store.connectOnIPhone {
            OptionRow(symbol: "key", title: "Add an API key", text: "Copilot, OpenRouter, and more.")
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
                    Text("Add an API key")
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
    @ScaledMetric(relativeTo: .title3) private var iconWidth = 30

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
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

struct ConnectMacView: View {
    var store: MobileStore

    var body: some View {
        List {
            Section {
                Step(number: 1, text: store.relayPhase == .noAccount
                    ? "On this iPhone, open Settings and sign in to iCloud with the same Apple Account you use on your Mac."
                    : "Use the same Apple Account on your Mac and this iPhone.")
                Step(number: 2, text: "Install Tokenroom on your Mac.", showsDownload: true)
                Step(number: 3, text: "Open Tokenroom, then click it on the right side of the menu bar. Go to Settings › iPhone & Watch to see when it last sent readings to iCloud.")
                Step(number: 4, text: store.canSignInOnIPhone
                    ? "Keep Tokenroom running on your Mac to keep its providers current. Plans you sign in to and keys you add on this iPhone check here directly."
                    : "Keep Tokenroom running on your Mac to keep these providers' usage current. API keys added on this iPhone can check here directly.")
            } footer: {
                Text("Your Mac sends only usage, reset times, and plan names. Logins and keys never leave it.")
            }
        }
        .navigationTitle("Connect your Mac")
        .navigationBarTitleDisplayMode(.inline)
        .sheetExitButton()
    }

    private struct Step: View {
        var number: Int
        var text: String
        var showsDownload = false

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text("\(number)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Step \(number)")
                VStack(alignment: .leading, spacing: 10) {
                    Text(text)
                        .fixedSize(horizontal: false, vertical: true)
                    if showsDownload {
                        Link("Get Tokenroom for Mac", destination: TokenroomIdentity.repositoryURL.appendingPathComponent("releases"))
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}
