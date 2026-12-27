import AppKit
import Combine
import SwiftUI
import MooringsCore

/// The menu bar item, its popover and the settings window.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private let model = AppModel()
    private let popover = NSPopover()
    private var item: NSStatusItem!
    /// On the corner of the icon while an agent waits for its user. A view, for the icon to keep the color of the menu bar.
    private let badge = NSView(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
    private var hotKey: HotKey!
    private var settings: NSWindow?
    private let selection = SettingsSelection()
    private var changes: AnyCancellable?
    private var previousApp: NSRunningApplication?
    private var closed = Date.distantPast

    static func main() {
        let app = NSApplication.shared
        // The former version would keep polling, and answer the same shortcut. The servers it launched carry on.
        for old in NSRunningApplication.runningApplications(withBundleIdentifier: Legacy.bundleIdentifier) { old.terminate() }
        Stored.importLegacy()
        TerminalCommand.replaceFormer()
        AgentSkill.replaceFormer()
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.mainMenu()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(click)
        item.button?.sendAction(on: .leftMouseDown)
        item.button?.imagePosition = .imageLeading
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.systemOrange.cgColor
        badge.layer?.cornerRadius = 3.5
        badge.isHidden = true
        item.button?.addSubview(badge)
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        hotKey = HotKey { [weak self] in self?.toggle() }
        model.openMenu = { [weak self] in self?.showMenu() }
        model.openSettings = { [weak self] in self?.showSettings($0) }
        model.startPolling()
        updateItem()
        // Sent before the change: read the new values on the next turn.
        changes = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.updateItem() }
    }

    /// Opened again from the Finder or Spotlight, when the menu bar is too full to show the item.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showSettings(nil) }
        return true
    }

    private func updateItem() {
        guard let button = item.button else { return }
        let running = model.servers.filter(\.isUp).count
        let others = model.otherServers.filter(\.isUp).count
        let symbol = model.errors.isEmpty ? "server.rack" : "exclamationmark.triangle"
        let quotas = model.watchedServices.compactMap(model.quota)
        let title = Self.title(running: running, quota: Quota.headline(Stored.barQuota.services.compactMap(model.quota), now: model.now))
        if button.attributedTitle != title { button.attributedTitle = title }
        button.toolTip = tr(running, one: "\(running) serveur lancé", many: "\(running) serveurs lancés")
            + (others > 0 ? tr(", dont \(others) hors projets suivis") : "")
            + (model.calling.isEmpty ? "" : "\n" + Format.calling(model.callingAgents))
            + quotas.map { "\n" + Format.summary($0, now: model.now) }.joined()
        if button.image?.name() != symbol {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: Brand.name)
            image?.setName(symbol)
            button.image = image
        }
        badge.isHidden = model.unseen.isEmpty
        if !badge.isHidden, let cell = button.cell as? NSButtonCell {
            button.layoutSubtreeIfNeeded()
            let icon = cell.imageRect(forBounds: button.bounds)
            badge.setFrameOrigin(NSPoint(x: icon.maxX - 4, y: button.isFlipped ? icon.minY - 2 : icon.maxY - 5))
        }
    }

    /// ` 2  46 %`: running servers, then the quota, in color only when it needs attention.
    static func title(running: Int, quota: Quota.Figure?) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let title = NSMutableAttributedString(string: running > 0 ? " \(running)" : "", attributes: [.font: font])
        guard let quota else { return title }
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if quota.level != .calm { attributes[.foregroundColor] = quota.level == .fast ? NSColor.systemOrange : .systemRed }
        title.append(NSAttributedString(string: (running > 0 ? "  " : " ") + Format.percent(quota.used), attributes: attributes))
        return title
    }

    // MARK: Menu

    @objc private func click() {
        // The click that closes a transient popover also reaches the button.
        if Date().timeIntervalSince(closed) > 0.2 { toggle() }
    }

    private func toggle() {
        if popover.isShown { popover.performClose(nil) } else { showMenu() }
    }

    private func showMenu() {
        guard !popover.isShown, let button = item.button else { return }
        // A new view each time: page, search and open logs start afresh, and nothing is drawn while closed.
        let content = NSHostingController(rootView: MenuView(model: model, close: { [weak self] in self?.popover.performClose(nil) }))
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content
        model.isMenuOpen = true
        previousApp = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        content.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        closed = Date()
        model.isMenuOpen = false
        popover.contentViewController = nil
        // Gives the keyboard back to the app that was in front. Hiding this one would do it too, but a menu opened again
        // right after would then stay invisible.
        if settings == nil, NSApp.isActive, NSApp.modalWindow == nil, let previousApp, previousApp != .current {
            NSApp.yieldActivation(to: previousApp)
            previousApp.activate(from: .current)
        }
        previousApp = nil
    }

    // MARK: Settings

    private func showSettings(_ project: String?) {
        if let project { selection.page = .project(project) }
        if settings == nil {
            let window = NSWindow(contentViewController: NSHostingController(
                rootView: SettingsView(model: model, hotKey: hotKey, selection: selection)))
            window.title = tr("Réglages de \(Brand.name)")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.setContentSize(NSSize(width: 780, height: 600))
            window.contentMinSize = NSSize(width: 660, height: 420)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("settings")
            settings = window
        }
        // In the Dock and ⌘Tab while it is open, so that it cannot get lost behind other windows.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
        if popover.isShown { popover.performClose(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        // Removing the view saves what was being typed.
        settings?.makeFirstResponder(nil)
        settings?.contentViewController = nil
        settings = nil
        NSApp.setActivationPolicy(.accessory)
    }

    /// Never shown in the menu bar while the app has no window, but it is what makes ⌘C, ⌘V and ⌘W work.
    private static func mainMenu() -> NSMenu {
        func menu(_ title: String, _ items: [(String, Selector, String)]) -> NSMenuItem {
            let submenu = NSMenu(title: title)
            for (title, action, key) in items { submenu.addItem(withTitle: title, action: action, keyEquivalent: key) }
            let item = NSMenuItem()
            item.submenu = submenu
            return item
        }
        let main = NSMenu()
        main.addItem(menu(Brand.name, [
            (tr("Masquer \(Brand.name)"), #selector(NSApplication.hide(_:)), "h"),
            (tr("Quitter (les serveurs continuent)"), #selector(NSApplication.terminate(_:)), "q")
        ]))
        main.addItem(menu(tr("Édition"), [
            (tr("Annuler la modification"), Selector(("undo:")), "z"), (tr("Rétablir"), Selector(("redo:")), "Z"),
            (tr("Couper"), #selector(NSText.cut(_:)), "x"), (tr("Copier"), #selector(NSText.copy(_:)), "c"),
            (tr("Coller"), #selector(NSText.paste(_:)), "v"), (tr("Tout sélectionner"), #selector(NSText.selectAll(_:)), "a")
        ]))
        main.addItem(menu(tr("Fenêtre"), [(tr("Fermer"), #selector(NSWindow.performClose(_:)), "w")]))
        return main
    }
}
