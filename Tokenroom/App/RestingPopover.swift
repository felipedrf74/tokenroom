import AppKit

@MainActor
final class RestingPopover: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let content: NSViewController
    var onClose: () -> Void = {}

    init(_ content: NSViewController) {
        self.content = content
        super.init()
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.contentViewController = content
        popover.delegate = self
    }

    var isShown: Bool { popover.isShown }
    var window: NSWindow? { content.view.window }
    var contentSize: NSSize { popover.contentSize }

    func show(relativeTo view: NSView) {
        if popover.contentViewController == nil { popover.contentViewController = content }
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    func close() {
        if popover.isShown { popover.performClose(nil) }
    }

    private func didClose() {
        guard !popover.isShown else { return }
        onClose()
        popover.contentViewController = nil
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        Task { @MainActor in didClose() }
    }
}
