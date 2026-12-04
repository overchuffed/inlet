import AppKit
import SwiftUI
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?

    private(set) var island: IslandController?
    private var switcher: SwitcherController?
    private var dock: DockPreviewController?
    let server = ActivityServer()
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var bag = Set<AnyCancellable>()
    private let s = AppSettings.shared

    func applicationWillTerminate(_ notification: Notification) {
        NowPlaying.shared.stopBridge()
        VideoPiP.shared.stop()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        let fd = open(ActivityServer.supportDir.appendingPathComponent("app.lock").path, O_CREAT | O_RDWR, 0o600)
        if fd < 0 || flock(fd, LOCK_EX | LOCK_NB) != 0 { NSApp.terminate(nil); return }

        Utilities.shared.start()
        server.onHUD = { [weak self] title, icon in self?.island?.showHUD(title: title, icon: icon) }
        setupStatusItem()
        applyAll()
        s.objectWillChange
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] in self?.applyAll() }
            .store(in: &bag)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.island?.reposition()
            WallpaperController.shared.apply()
        }
        if !s.onboarded {
            s.onboarded = true
            openSettings()
        }
    }

    func applyAll() {
        if s.islandEnabled { if island == nil { island = IslandController() } } else { island?.close(); island = nil }
        s.apiEnabled ? server.start() : server.stop()
        WallpaperController.shared.apply()
        if s.switcherEnabled { if switcher == nil { switcher = SwitcherController() } } else { switcher?.stop(); switcher = nil }
        if s.dockPreviewsEnabled { if dock == nil { dock = DockPreviewController() } } else { dock?.stop(); dock = nil }
        XcodeWatcher.shared.setEnabled(s.xcodeEnabled)
        CodexWatcher.shared.setEnabled(s.codexEnabled)
        s.browserBridgeEnabled ? BrowserBridge.shared.start() : BrowserBridge.shared.stop()
        CalendarWatcher.shared.setEnabled(s.calendarEnabled)
        DownloadsWatcher.shared.setEnabled(s.downloadsEnabled)
        Utilities.shared.clipboard.enabled = s.clipboardEnabled
        Drives.shared.start()
        Feeds.shared.apply()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "capsule.portrait.tophalf.filled", accessibilityDescription: "Inlet")
            ?? NSImage(systemSymbolName: "capsule.fill", accessibilityDescription: "Inlet")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let utils = Utilities.shared
        let wp = WallpaperController.shared

        menu.addItem(item("Keep Awake", on: utils.keepAwake) { utils.keepAwake.toggle() })
        if wp.isActive { menu.addItem(item("Pause Wallpaper", on: wp.manualPause) { wp.manualPause.toggle() }) }

        let timerMenu = NSMenu()
        for m in [5, 15, 25, 50] { timerMenu.addItem(item("\(m) minutes") { FocusTimer.shared.start(minutes: Double(m)) }) }
        if FocusTimer.shared.running { timerMenu.addItem(.separator()); timerMenu.addItem(item("Stop timer") { FocusTimer.shared.stop() }) }
        let timerItem = NSMenuItem(title: FocusTimer.shared.running ? "Timer · \(FocusTimer.shared.label)" : "Timer", action: nil, keyEquivalent: "")
        timerItem.submenu = timerMenu
        menu.addItem(timerItem)

        if s.clipboardEnabled {
            let clipMenu = NSMenu()
            let items = utils.clipboard.items
            if items.isEmpty { clipMenu.addItem(NSMenuItem(title: "Nothing copied yet", action: nil, keyEquivalent: "")) }
            for (i, text) in items.prefix(20).enumerated() {
                let title = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
                let mi = item(String(title.prefix(60)) + (title.count > 60 ? "…" : "")) { utils.clipboard.copy(text) }
                if i < 9 { mi.keyEquivalent = "\(i + 1)"; mi.keyEquivalentModifierMask = [] }
                clipMenu.addItem(mi)
            }
            if !items.isEmpty { clipMenu.addItem(.separator()); clipMenu.addItem(item("Clear History") { utils.clipboard.clear() }) }
            let clipItem = NSMenuItem(title: "Clipboard History", action: nil, keyEquivalent: "")
            clipItem.submenu = clipMenu
            menu.addItem(clipItem)
        }

        if let tab = BrowserBridge.shared.anyVideoTab {
            let pip = VideoPiP.shared
            menu.addItem(item(pip.active ? "Close Picture in Picture" : "Picture in Picture: \(String(tab.title.prefix(40)))") { pip.toggle(tab) })
        }
        menu.addItem(item("Clean Up… (\(Cleaner.format(Cleaner.shared.freeBytes)) free)") { Cleaner.shared.show() })

        let live = ActivityStore.shared.activities
        if !live.isEmpty {
            menu.addItem(.separator())
            for a in live.prefix(5) {
                let mi = NSMenuItem(title: a.title + (a.subtitle.map { " — \($0)" } ?? ""), action: nil, keyEquivalent: "")
                mi.image = NSImage(systemSymbolName: a.symbol, accessibilityDescription: nil)
                menu.addItem(mi)
            }
            menu.addItem(item("Clear Finished Activities") { ActivityStore.shared.clearFinished() })
        }

        menu.addItem(.separator())
        let settings = item("Settings…") { [weak self] in self?.openSettings() }
        settings.keyEquivalent = ","
        menu.addItem(settings)
        let quit = item("Quit Inlet") { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func item(_ title: String, on: Bool? = nil, _ action: @escaping () -> Void) -> NSMenuItem {
        let mi = ClosureMenuItem(title: title, action: action)
        if let on { mi.state = on ? .on : .off }
        return mi
    }

    func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 560), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Inlet"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView())
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}
