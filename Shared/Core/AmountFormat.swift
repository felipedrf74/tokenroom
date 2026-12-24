import Foundation

enum AmountFormat {
    static func text(_ value: Double, unit: String, locale: Locale = .current) -> String {
        switch unit {
        case "usd":
            return value.formatted(.currency(code: "USD").locale(locale))
        case "cny":
            return value.formatted(.currency(code: "CNY").locale(locale))
        default:
            let number = value.formatted(.number.precision(.fractionLength(0...1)).locale(locale))
            return unit.isEmpty ? number : "\(number) \(unit)"
        }
    }

    static func projected(_ value: Double, unit: String) -> String {
        spent(value < 1 ? value : value.rounded(), unit: unit)
    }

    static func spent(_ value: Double, unit: String) -> String {
        let smallest = unit == "usd" || unit == "cny" ? 0.01 : 0.1
        return value > 0 && value < smallest / 2 ? "<\(text(smallest, unit: unit))" : text(value, unit: unit)
    }
}
