import SwiftUI

struct XSubscriptionPicker: View {
    @Binding var choice: XSubscription.Choice
    var allowsInheriting = false
    var available: [Provider]
    var hasWeeklyReading: Bool

    var body: some View {
        Section {
            Picker("Weekly usage source", selection: $choice) {
                if allowsInheriting { Text("Use collector settings").tag(XSubscription.Choice.inherited) }
                Text("Separate plans").tag(XSubscription.Choice.separate)
                ForEach(XSubscription.connections.filter { available.contains($0) || $0 == choice.source }) { connection in
                    Text(connection.displayName).tag(XSubscription.Choice(source: connection))
                }
            }
        } header: {
            Text(XSubscription.name)
        } footer: {
            if let source = choice.source, !hasWeeklyReading {
                Text("Showing individual readings until \(source.displayName) reports a weekly allowance.")
            } else {
                Text("If Grok Build, Grok Bot and Cursor use the same subscription, choose the connection that reports its weekly usage. Choose Separate plans for different accounts or legacy plans.")
            }
        }
    }
}

struct SharedXPlanCaption: View {
    var source: Provider

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: -4) {
                ForEach(XSubscription.connections) { provider in
                    ProviderMark(provider: provider, size: 22)
                        .accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(XSubscription.members).font(.subheadline.weight(.medium))
                Text("Weekly usage from \(source.displayName)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
