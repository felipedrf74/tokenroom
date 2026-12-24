import SwiftUI

enum ModelPrice {
    static func text(_ value: Double) -> String {
        let value = (value * 1000).rounded() / 1000
        let digits = value == value.rounded() ? 0 : (value < 0.1 ? 3 : 2)
        return value.formatted(.currency(code: "USD").precision(.fractionLength(digits)))
    }
}

struct NewBadge: View {
    var body: some View {
        Text("New")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.primary)
            .accessibilityLabel("New")
    }
}
