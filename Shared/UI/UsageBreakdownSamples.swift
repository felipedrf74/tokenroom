#if DEBUG
import SwiftUI

struct UsageBreakdownSamples {
    var name: String
    var provider: RelayProvider
    var date: Date

    static var all: [UsageBreakdownSamples] {
        func utc(_ day: Int, _ hour: Int = 12) -> Date {
            Calendar.gregorianUTC.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
        }
        func reading(_ provider: Provider, _ window: QuotaWindow, at date: Date) -> RelayProvider {
            RelayProvider(provider: provider, status: .live(try! .headlined(by: [window], provider: provider, fetchedAt: date)), checkedAt: date)
        }
        func spend(_ totals: [Double], at date: Date) -> RelayProvider {
            reading(.anthropicOrg, QuotaWindow(id: "spend-month", kind: .monthly, title: "This month", usedPercent: 0, resetsAt: utc(32, 0), startsAt: utc(1, 0),
                                               amount: QuotaAmount(used: totals.reduce(0, +), unit: "usd"), metered: false,
                                               days: DailySpend(start: utc(1, 0), totals: totals)), at: date)
        }
        let month: [Double] = (0..<31).map { (day: Int) -> Double in
            if day == 2 { return 1_284.4 }
            if day % 7 > 4 { return 12.5 }
            return 118 + Double(day * 37 % 90)
        }
        let models = UsageParts(kind: .models, items: [("Claude Sonnet 4.5 (Extended Thinking)", 4_125.5), ("GPT-5.3-Codex-Spark (Preview)", 1_870.3), ("Gemini 3 Pro", 660),
                                                       ("Code review", 41), ("Claude Haiku 4.5", 12), ("GPT-5 mini", 3)], billed: 128.4)
        return [
            UsageBreakdownSamples(name: "one-day", provider: spend([4.2], at: utc(1)), date: utc(1)),
            UsageBreakdownSamples(name: "month", provider: spend(month, at: utc(31)), date: utc(31)),
            UsageBreakdownSamples(name: "zero", provider: spend(Array(repeating: 0, count: 9), at: utc(9)), date: utc(9)),
            UsageBreakdownSamples(name: "old", provider: spend(Array(month.prefix(12)), at: utc(12, 22)), date: utc(13, 4)),
            UsageBreakdownSamples(name: "long-labels", provider: reading(.copilot, QuotaWindow(id: "premium_interactions", kind: .monthly, title: "AI credits", usedPercent: 96,
                resetsAt: utc(32, 0), startsAt: utc(1, 0), amount: QuotaAmount(used: 6_711.8, limit: 7_000, remaining: 288.2, unit: "credits"), parts: models), at: utc(20)), date: utc(20)),
        ]
    }
}

#if os(iOS)
struct UsageBreakdownGallery: View {
    var body: some View {
        List {
            ForEach(UsageBreakdownSamples.all, id: \.name) { sample in
                UsageBreakdown(provider: sample.provider, date: sample.date)
            }
        }
    }
}
#endif
#endif
