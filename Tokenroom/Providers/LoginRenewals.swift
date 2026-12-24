import Foundation
import os

enum LoginRenewals {
    private static let most = 16
    private static let steps = OSAllocatedUnfairLock(initialState: [(from: String, to: String)]())

    static func note(from before: String, to after: String) {
        steps.withLock { $0 = $0.suffix(most - 1) + [(before, after)] }
    }

    static func lead(from login: String, to current: String) -> Bool {
        steps.withLock { steps in
            steps.reduce(login) { reached, step in reached == current || step.from != reached ? reached : step.to } == current
        }
    }
}
