import AppKit

@MainActor
final class PopoverCloseKey {
    private let onClose: () -> Void
    private var monitor: Any?

    init(_ onClose: @escaping () -> Void) { self.onClose = onClose }

    func start() {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, Self.matches(event) else { return event }
            onClose()
            return nil
        }
    }

    func stop() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }

    static func matches(_ event: NSEvent) -> Bool {
        event.charactersIgnoringModifiers?.lowercased() == "w"
            && event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
    }
}
