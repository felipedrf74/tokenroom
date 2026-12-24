import Foundation
import Network

@MainActor
final class NetworkWatcher {
    private let monitor = NWPathMonitor()
    private var hasSeenAPath = false

    func start(onReturn: @escaping @MainActor () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            let isUp = path.status == .satisfied
            MainActor.assumeIsolated {
                guard let self else { return }
                if isUp, self.hasSeenAPath { onReturn() }
                self.hasSeenAPath = true
            }
        }
        monitor.start(queue: .main)
    }

    func stop() { monitor.cancel() }
}
