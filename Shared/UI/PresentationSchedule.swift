import SwiftUI

struct PresentationSchedule: TimelineSchedule {
    var boundaries: [Date]
    var interval: TimeInterval = 60

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var pending = Set(boundaries.filter { $0 > startDate }).sorted()[...]
        var tick = startDate
        var started = false
        let interval = interval
        return AnyIterator {
            guard started else {
                started = true
                return startDate
            }
            let minute = tick.addingTimeInterval(interval)
            if let boundary = pending.first, boundary <= minute {
                pending.removeFirst()
                if boundary < minute { return boundary }
            }
            tick = minute
            return minute
        }
    }
}
