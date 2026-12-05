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
            #if os(macOS)
            Text(XSubscription.name)
                .font(.headline)
                .foregroundStyle(.primary)
                .padding(.top, 10)
            #else
            Text(XSubscription.name)
            #endif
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
    var markSize: CGFloat = 22
    var showsMarks = true

    private var haloColor: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #elseif os(iOS)
        Color(.secondarySystemGroupedBackground)
        #else
        Color.black
        #endif
    }

    var body: some View {
        HStack(spacing: 10) {
            if showsMarks {
                SharedXMarkCluster(size: markSize, haloColor: haloColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(XSubscription.members)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Weekly usage from \(source.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct SharedXMarkCluster: View {
    var size: CGFloat = 22
    var haloColor: Color

    var body: some View {
        HStack(spacing: -5) {
            ForEach(Array(XSubscription.connections.enumerated()), id: \.element.id) { index, provider in
                let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                ProviderMark(provider: provider, size: size)
                    .padding(1.5)
                    .background(haloColor, in: shape)
                    .zIndex(Double(XSubscription.connections.count - index))
                    .accessibilityHidden(true)
            }
        }
    }
}
