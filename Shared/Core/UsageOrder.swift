import Observation

@Observable
@MainActor
final class UsageOrder<Groups: HoldableGroups, Choice: Equatable> {
    var showsAll = false
    private var rankings = 0
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private var held = HeldGroups<Groups, Choice>()

    func beginVisit() {
        visit += 1
        showsAll = false
        rank()
    }

    func rank() {
        held = HeldGroups()
        rankings += 1
    }

    func rank(_ work: () async -> Void) async {
        let started = visit
        await work()
        if started == visit { rank() }
    }

    func showing(_ latest: Groups, for choice: Choice) -> Groups {
        _ = rankings
        held = held.showing(latest, for: choice)
        return held.groups
    }
}
