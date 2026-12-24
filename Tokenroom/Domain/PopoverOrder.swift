import Observation

@MainActor
final class PopoverOrder {
    private struct Choice: Equatable {
        var enabled: Set<Provider>
        var sharedXSource: Provider?

        @MainActor
        init(_ store: QuotaStore) {
            enabled = store.settings.enabled
            sharedXSource = store.settings.sharedXSource
        }
    }

    private let order = UsageOrder<PopoverGroups, Choice>()

    var showsAllUrgent: Bool {
        get { order.showsAll }
        set { order.showsAll = newValue }
    }

    func opened(_ store: QuotaStore) {
        order.beginVisit()
        _ = groups(store)
    }

    func refresh(_ store: QuotaStore) async {
        await order.rank { await store.refreshNow() }
    }

    func groups(_ store: QuotaStore) -> PopoverGroups {
        order.showing(store.popoverGroups, for: Choice(store))
    }
}
