import AppKit
import SwiftUI

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    /// Owns the optional menu-bar status item. Nil until the monitor is enabled.
    private var menuBarController: MenuBarController?

    /// Normally PureMac quits when its window closes. When the menu-bar system
    /// monitor is enabled the app stays resident so the meters keep updating in
    /// the menu bar; "Open PureMac" in that menu reopens the window.
    /// Closing the last regular window while the menu-bar item is on drops the
    /// Dock icon instead of leaving a window-less app in the Dock.
    @objc private func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow,
              AppPresence.isRegularWindow(closing) else { return }
        // Wait a runloop turn so the closing window no longer counts as visible.
        DispatchQueue.main.async {
            if AppPresence.statusItemActive, !AppPresence.hasRegularWindow {
                AppPresence.enterBackground()
            }
        }
    }

    /// Relaunch from Finder/Spotlight while running in the background: bring the
    /// Dock icon and main window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppPresence.enterForeground()
        WindowOpener.shared.showMainWindow()
        // Handled here; returning true would let SwiftUI open a second window.
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !AppPresence.statusItemActive
    }

    override init() {
        // Register before anything reads the key so the menu-bar item is on by
        // default for fresh installs while still honoring an explicit opt-out.
        MenuBarSettings.registerDefaults()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        // Set early so notification actions work after a relaunch-from-notification.
        if NSClassFromString("XCTestCase") == nil {
            PureMacNotificationDelegate.shared.install()
        }
#if DEBUG
        if CleanupUITestFixture.home != nil { return }
#endif

        // Install the menu-bar monitor if the user has it enabled. Never under
        // XCTest — the status-item machinery would stall the test-host run loop.
        if NSClassFromString("XCTestCase") == nil {
            syncMenuBarMonitor()
            NotificationCenter.default.addObserver(
                self, selector: #selector(syncMenuBarMonitor),
                name: .pureMacMenuBarMonitorChanged, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowWillClose(_:)),
                name: NSWindow.willCloseNotification, object: nil
            )
        }
        // Touch TCC-protected paths so macOS registers PureMac in the
        // Full Disk Access pane on first launch (fixes issue #75).
        FullDiskAccessManager.shared.triggerRegistration()
        // Register the Finder Services provider so "Uninstall with PureMac"
        // appears when an .app bundle is right-clicked (issue #109).
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    /// Finder Services entry point. Declared in Info.plist as NSMessage
    /// `uninstallApp`; receives the right-clicked .app via the pasteboard and
    /// hands it to AppState through a notification. Brings PureMac forward so
    /// the user lands on the uninstall scan.
    @objc func uninstallApp(_ pboard: NSPasteboard,
                            userData: String?,
                            error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self],
                                       options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard let appURL = urls.first(where: { $0.pathExtension == "app" }) else {
            error?.pointee = String(localized: "Select an application (.app) to uninstall.") as NSString
            return
        }
        // A background (accessory) app has no window to consume the request:
        // restore the Dock icon and bring the main window up first.
        AppPresence.enterForeground()
        WindowOpener.shared.showMainWindow()
        // Buffer the path for the cold-launch case (AppState may not exist yet,
        // and NotificationCenter does not replay); AppState drains it in init.
        ExternalUninstallBuffer.pendingPath = appURL.path
        NotificationCenter.default.post(
            name: .pureMacExternalUninstall,
            object: nil,
            userInfo: ["path": appURL.path]
        )
    }

    /// Create or tear down the menu-bar status item to match the current
    /// Settings toggle. Posted to whenever the toggle flips so it takes effect
    /// without a relaunch.
    @objc func syncMenuBarMonitor() {
        let enabled = UserDefaults.standard.bool(forKey: MenuBarSettings.enabledKey)
        if enabled, menuBarController == nil {
            menuBarController = MenuBarController()
        } else if !enabled, let controller = menuBarController {
            controller.teardown()
            menuBarController = nil
        }
        // Without the menu-bar item a background app would have no UI at all.
        if !enabled { AppPresence.enterForeground(activate: false) }
    }
}

extension Notification.Name {
    /// Posted when the "Show PureMac in menu bar" Settings toggle flips,
    /// so AppDelegate can add/remove the status item live.
    static let pureMacMenuBarMonitorChanged = Notification.Name("PureMac.MenuBarMonitorChanged")
}

@main
struct PureMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var appState = PureMacApp.makeAppState()
    @StateObject private var theme = ThemeManager.shared
    @State private var showingSetupGuide = false
    @AppStorage(MenuBarSettings.enabledKey) private var menuBarEnabled = true

    private static let interfaceDirection: LayoutDirection = {
        if UserDefaults.standard.bool(forKey: "NSForceRightToLeftWritingDirection") { return .rightToLeft }
        let language = Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }()

    @MainActor
    private static func makeAppState() -> AppState {
#if DEBUG
        if let home = CleanupUITestFixture.home {
            let state = CleanupUITestFixture.makeState(home: home)
            MenuBarBridge.shared.appState = state
            return state
        }
#endif
        let state = AppState(performStartupTasks: NSClassFromString("XCTestCase") == nil)
        MenuBarBridge.shared.appState = state
        return state
    }

    init() {
        // Enter CLI mode only when the first arg is a known command. Xcode and
        // LaunchServices inject args like -NSDocumentRevisionsDebugMode and
        // -psn_<pid> that must not be interpreted as CLI commands.
        if let first = CommandLine.arguments.dropFirst().first,
           CLI.isKnownCommand(first) {
            CLI.run()
        }
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            MainWindow()
                .environmentObject(appState)
                .sheet(isPresented: $showingSetupGuide) {
                    OnboardingView { showingSetupGuide = false }
                }
                .environmentObject(theme)
                // Record the openWindow action so the menu-bar popover can reopen
                // this window after it's been closed (the popover lives outside the
                // scene graph and can't use openWindow itself).
                .background(WindowOpenerCapture())
                .modifier(InterfaceMotion())
                .environment(\.layoutDirection, Self.interfaceDirection)
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // With the menu-bar item on, ⌘Q backgrounds PureMac instead of
            // quitting; ⌥⌘Q (and the menu-bar item's Quit) really terminate.
            CommandGroup(replacing: .appTermination) {
                Button("Quit PureMac") {
                    if menuBarEnabled, AppPresence.statusItemActive {
                        AppPresence.quitToBackground()
                    } else {
                        NSApp.terminate(nil)
                    }
                }
                .keyboardShortcut("q", modifiers: .command)
                if menuBarEnabled, AppPresence.statusItemActive {
                    Button("Quit PureMac Completely") {
                        NSApp.terminate(nil)
                    }
                    .keyboardShortcut("q", modifiers: [.command, .option])
                }
            }
            CommandGroup(after: .help) {
                Button("Setup guide…") {
                    WindowOpener.shared.showMainWindow()
                    showingSetupGuide = true
                }
            }
            CommandMenu("Updates") {
                Button("Check for Updates") {
                    appState.showUpdateSettings = true
                    WindowOpener.shared.showMainWindow()
                    NSApp.activate(ignoringOtherApps: true)
                    UpdateService.shared.checkForUpdates()
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView(standalone: true)
                .modifier(InterfaceMotion())
                .environmentObject(appState)
                .environmentObject(theme)
                .environment(\.layoutDirection, Self.interfaceDirection)
                .frame(minWidth: 680, idealWidth: 760, minHeight: 580, idealHeight: 700)
        }

        // The menu-bar command center is an AppKit NSStatusItem managed
        // by AppDelegate/MenuBarController rather than a SwiftUI MenuBarExtra:
        // a conditional `.window`-style MenuBarExtra fails to type-check, and an
        // unconditional one sets up status-item machinery that hangs the XCTest
        // host. The AppKit controller is only created when enabled and never
        // under tests, sidestepping both problems.
    }
}
