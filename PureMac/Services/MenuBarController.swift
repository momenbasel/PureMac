import AppKit
import SwiftUI
import Combine

/// Captures SwiftUI's `openWindow` action so AppKit surfaces (the menu-bar
/// popover, which lives outside the scene graph and has no working `openWindow`
/// environment) can reopen the main window after it has been closed. The main
/// window records the action on appear; the closure stays valid for the app's
/// lifetime even once the window is gone.
@MainActor
final class WindowOpener {
    static let shared = WindowOpener()
    var open: ((String) -> Void)?
    weak var mainWindow: NSWindow?
    weak var appState: AppState?

    func showMainWindow() {
        if let mainWindow, mainWindow.isVisible || mainWindow.isMiniaturized {
            mainWindow.deminiaturize(nil)
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            open?("main")
        }
    }
    private init() {}
}

/// AppKit-backed menu-bar system monitor. A SwiftUI `MenuBarExtra` was avoided
/// here: a conditional `.window`-style `MenuBarExtra` fails to type-check, and
/// an unconditional one stalls the XCTest host's run loop. An `NSStatusItem`
/// driving an `NSPopover` (which hosts the existing SwiftUI `MenuBarMonitorView`)
/// gives the same UI with full create/destroy control and no test-host impact.
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let monitor = SystemMonitor.shared
    private let monitorOwner = UUID()
    private let metrics = MenuBarMetrics()
    private let processes = ProcessResourceMonitor()
    private var cancellable: AnyCancellable?

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        // Persist the user's show/hide choice and ensure the item is requested
        // visible (it defaults hidden when restored from a prior autosave state).
        statusItem.autosaveName = "PureMacSystemMonitor"
        statusItem.isVisible = true

        monitor.start(owner: monitorOwner)

        if let button = statusItem.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover)
            updateTitle()
        }

        popover.behavior = .transient
        popover.delegate = self
        cancellable = monitor.$latestReading
            .compactMap { $0 }
            .sink { [weak self] reading in
                guard let self else { return }
                self.metrics.record(reading, diskUsed: self.monitor.diskUsed, diskTotal: self.monitor.diskTotal)
                self.updateTitle()
            }
    }

    func popoverDidClose(_ notification: Notification) {
        metrics.visible = false
        processes.setActive(false)
        popover.contentViewController = nil
    }

    /// Remove the status item and release the monitor observer. Called by
    /// AppDelegate before dropping the controller so teardown runs on the main
    /// actor (a `@MainActor` deinit cannot touch isolated state safely).
    func teardown() {
        cancellable?.cancel()
        cancellable = nil
        if popover.isShown { popover.performClose(nil) }
        NSStatusBar.system.removeStatusItem(statusItem)
        processes.setActive(false)
        metrics.stop()
        monitor.stop(owner: monitorOwner)
    }

    private func updateTitle() {
        guard let button = statusItem.button else { return }
        let display = metrics.display
        let sample = metrics.sample
        let text = display.text(for: sample)
        let symbol = sample.alert == nil ? display.symbol : "exclamationmark.triangle"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.title = text.isEmpty ? "" : " " + text
        let title = display == .icon ? String(localized: "System Monitor") : NSLocalizedString(display.rawValue, comment: "")
        let description = [title, text, sample.alert].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        button.toolTip = description
        button.setAccessibilityLabel(description)
    }

    private func open(_ section: AppSection?, scan: Bool) {
        popover.performClose(nil)
        let opener = WindowOpener.shared
        NSApp.activate(ignoringOtherApps: true)
        opener.showMainWindow()
        guard let state = opener.appState, let section, opener.mainWindow?.attachedSheet == nil else { return }
        state.requestedSection = section
        if section == .settings { state.showMenuBarSettings = true }
        if scan { state.performMenuScanAction() }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            metrics.visible = true
            processes.setActive(true)
            let height = min(535, max(280, (button.window?.screen?.visibleFrame.height ?? 700) - 48))
            let content = MenuBarMonitorView(metrics: metrics, processes: processes, appState: WindowOpener.shared.appState) { [weak self] section, scan in
                self?.open(section, scan: scan)
            }
            .frame(width: 350, height: height)
            .environment(\.layoutDirection, PureMacApp.interfaceDirection)
            popover.contentViewController = NSHostingController(rootView: content)
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}
