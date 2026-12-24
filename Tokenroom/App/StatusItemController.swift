import AppKit
import SwiftUI

private final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct MenuBarReading: Equatable {
    var meters: [MenuMeter]
    var style: MenuBarStyle

    @MainActor
    init(_ store: QuotaStore) {
        meters = store.menuMeters
        style = store.settings.menuStyle
    }
}

@MainActor
final class StatusItemController: NSObject {
    private let store: QuotaStore
    private let onSettings: (SettingsTab?) -> Void
    private let onNews: (NewsSection) -> Void
    private let item: NSStatusItem
    private let order = PopoverOrder()
    private var popover: RestingPopover?
    private var hosting: PassthroughHostingView<MenuBarLabel>?
    private var lastReading: MenuBarReading?
    private var observation: BatchedObservation<MenuBarReading>?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private lazy var closeKey = PopoverCloseKey { [weak self] in self?.closePopover() }

    init(store: QuotaStore, onSettings: @escaping (SettingsTab?) -> Void, onNews: @escaping (NewsSection) -> Void) {
        self.store = store
        self.onSettings = onSettings
        self.onNews = onNews
        self.item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        item.autosaveName = "Tokenroom"
        item.isVisible = true

        let content = NSHostingController(
            rootView: PopoverView(store: store, order: order, onSettings: { [weak self] tab in
                self?.closePopover()
                onSettings(tab)
            }, onNews: { [weak self] section in
                self?.closePopover()
                onNews(section)
            }, onClose: { [weak self] in
                self?.closePopover()
            })
        )
        content.sizingOptions = [.preferredContentSize]
        let popover = RestingPopover(content)
        popover.onClose = { [weak self] in self?.stopClickMonitors() }
        self.popover = popover

        if let button = item.button {
            button.image = nil
            button.title = ""
            button.imagePosition = .noImage
            button.toolTip = "Tokenroom"
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Tokenroom")
            button.setAccessibilityHelp("Shows how much you have left. Right-click for more actions.")
        }

        let hosted = PassthroughHostingView(rootView: MenuBarLabel(meters: []))
        hosted.translatesAutoresizingMaskIntoConstraints = true
        hosted.clipsToBounds = false
        item.button?.addSubview(hosted)
        hosting = hosted

        let observation = BatchedObservation(
            read: { MenuBarReading(store) },
            apply: { [weak self] in self?.render($0) }
        )
        self.observation = observation
        observation.start()
    }

    private func render(_ reading: MenuBarReading) {
        guard let button = item.button, let hosting else { return }
        if reading == lastReading {
            return
        }
        lastReading = reading
        hosting.rootView = MenuBarLabel(meters: reading.meters, style: reading.style)
        hosting.layoutSubtreeIfNeeded()
        let fitted = hosting.fittingSize
        let height = TokenroomTokens.menuRowHeight
        let width = max(ceil(fitted.width), 36)
        let buttonHeight = max(button.bounds.height, 22)
        let y = ((buttonHeight - height) / 2).rounded(.toNearestOrAwayFromZero)
        let x = ((width - fitted.width) / 2).rounded(.down)
        hosting.frame = NSRect(x: x, y: y, width: fitted.width, height: height)
        item.length = width
        let tooltip = MenuBarLayout.tooltip(for: reading.meters)
        button.toolTip = tooltip
        button.setAccessibilityValue(reading.meters.isEmpty ? "" : tooltip)
    }

    nonisolated static func opensMenu(type: NSEvent.EventType?, modifiers: NSEvent.ModifierFlags) -> Bool {
        type == .rightMouseUp || (type == .leftMouseUp && modifiers.contains(.control))
    }

    @objc
    private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        if Self.opensMenu(type: event?.type, modifiers: event?.modifierFlags ?? []) {
            showMenu()
        } else {
            togglePopover()
        }
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ key: String, _ action: Selector) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.target = self
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(entry)
            return entry
        }
        let refresh = add(store.isRefreshing ? "Checking…" : "Refresh", "arrow.clockwise", "r", #selector(refreshFromMenu))
        refresh.isEnabled = !store.isRefreshing
        _ = add("News", "newspaper", "n", #selector(openNewsFromMenu))
        _ = add("Settings…", "gearshape", ",", #selector(openSettingsFromMenu))
        menu.addItem(.separator())
        _ = add("Quit Tokenroom", "power", "q", #selector(quitFromMenu))
        return menu
    }

    private func showMenu() {
        closePopover()
        item.menu = makeMenu()
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc private func refreshFromMenu() { Task { await store.refreshNow() } }
    @objc private func openNewsFromMenu() { onNews(.today) }
    @objc private func openSettingsFromMenu() { onSettings(nil) }
    @objc private func quitFromMenu() { NSApp.terminate(nil) }

    private func togglePopover() {
        if popover?.isShown == true {
            closePopover()
        } else {
            showPopover()
        }
    }

    func closePopover() {
        stopClickMonitors()
        popover?.close()
    }

    func showPopover() {
        guard item.button != nil else { return }
        NSApp.activate()
        DispatchQueue.main.async { [weak self] in
            guard let self, let button = self.item.button else { return }
            self.order.opened(self.store)
            self.popover?.show(relativeTo: button)
            self.startClickMonitors()
            Task { await self.store.refreshIfStale() }
        }
    }

    private func startClickMonitors() {
        stopClickMonitors()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.closeIfClickOutside()
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            self?.closeIfClickOutside()
        }
        closeKey.start()
    }

    private func stopClickMonitors() {
        closeKey.stop()
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }

    private func closeIfClickOutside() {
        guard let popover, popover.isShown else { return }
        let point = NSEvent.mouseLocation
        if let popoverWindow = popover.window,
           popoverWindow.frame.contains(point) {
            return
        }
        if let button = item.button, let statusWindow = button.window {
            let buttonRect = button.convert(button.bounds, to: nil)
            if statusWindow.convertToScreen(buttonRect).contains(point) {
                return
            }
        }
        closePopover()
    }
}
