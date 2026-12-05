import AppKit
import SwiftUI
import Combine

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class IslandHostingView<V: View>: NSHostingView<V> {
    var onScroll: ((NSEvent) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func scrollWheel(with event: NSEvent) { onScroll?(event) }
}

final class IslandController {
    let model: IslandModel
    private let panel: IslandPanel
    private var screen: NSScreen
    private var monitors: [Any] = []
    private var hoverWork: DispatchWorkItem?
    private var leaveWork: DispatchWorkItem?
    private var pollTimer: Timer?
    private var scrollX: CGFloat = 0
    private var scrollLocked = false
    private var bag = Set<AnyCancellable>()
    private let canvas = CGSize(width: 1040, height: 380)
    private var dragPasteboardCount = NSPasteboard(name: .drag).changeCount

    static func preferredScreen() -> NSScreen {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    init() {
        screen = Self.preferredScreen()
        model = IslandModel(screen: screen)
        panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        panel.isReleasedWhenClosed = false

        let host = IslandHostingView(rootView: IslandView(model: model))
        host.onScroll = { [weak self] e in self?.handleScroll(e) }
        panel.contentView = host
        reposition()
        panel.orderFrontRegardless()

        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp]) { [weak self] e in
            self?.track(e.type)
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp]) { [weak self] e in
            self?.track(e.type); return e
        } as Any)

        model.$layout.sink { [weak self] _ in DispatchQueue.main.async { self?.track(nil) } }.store(in: &bag)

        VolumeMonitor.shared.onChange = { [weak self] v, muted in
            guard AppSettings.shared.islandHUDs else { return }
            self?.model.show(.volume(v, muted))
        }
        BatteryMonitor.shared.onPlugChange = { [weak self] ac in
            guard AppSettings.shared.islandBattery else { return }
            self?.model.show(.power(BatteryMonitor.shared.percent, ac), for: 3)
        }
    }

    func close() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        pollTimer?.invalidate()
        VolumeMonitor.shared.onChange = nil
        BatteryMonitor.shared.onPlugChange = nil
        panel.orderOut(nil)
    }

    func reposition() {
        screen = Self.preferredScreen()
        model.updateScreen(screen)
        let f = screen.frame
        panel.setFrame(NSRect(x: f.midX - canvas.width / 2, y: f.maxY - canvas.height, width: canvas.width, height: canvas.height), display: true)
    }

    func showHUD(title: String, icon: String?) { model.show(.message(title, icon), for: 2.5) }

    private var islandRect: NSRect {
        let s = model.size
        let f = screen.frame
        return NSRect(x: f.midX - s.width / 2, y: f.maxY - s.height, width: s.width, height: max(s.height, 4))
    }

    private func track(_ type: NSEvent.EventType?) {
        let p = NSEvent.mouseLocation
        let rect = islandRect
        let zone: NSRect
        if model.layout == .expanded || model.layout == .ask {
            zone = rect.insetBy(dx: -14, dy: -14)
        } else {
            let base = model.hasNotch ? rect : NSRect(x: rect.midX - model.notch.width / 2, y: screen.frame.maxY - 6, width: model.notch.width, height: 6)
            zone = base.insetBy(dx: -6, dy: -3)
        }
        let inside = zone.contains(p)
        panel.ignoresMouseEvents = !(rect.insetBy(dx: -2, dy: -2).contains(p) || (inside && model.layout != .idle && model.layout != .hud))

        if type == .leftMouseDragged, inside, !model.dragActive {
            let pb = NSPasteboard(name: .drag)
            if pb.changeCount != dragPasteboardCount, pb.types?.contains(where: { [.fileURL, .URL, .string, .png, .tiff].contains($0) }) == true {
                model.dragActive = true
                panel.ignoresMouseEvents = false
            }
        }
        if type == .leftMouseUp {
            dragPasteboardCount = NSPasteboard(name: .drag).changeCount
            if model.dragActive { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.model.dragActive = false } }
        }

        if inside != model.hovering {
            model.hovering = inside
            inside ? entered() : left()
        }
    }

    private func entered() {
        leaveWork?.cancel()
        startPolling()
        guard AppSettings.shared.islandHoverExpand, !model.expanded else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.model.hovering else { return }
            self.model.expanded = true
        }
        hoverWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }

    private func left() {
        hoverWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.model.hovering else { return }
            self.model.expanded = false
            self.stopPolling()
        }
        leaveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.track(nil) }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func handleScroll(_ e: NSEvent) {
        if e.phase == .began || e.phase == .mayBegin { scrollX = 0; scrollLocked = false }
        if e.phase == .ended || e.phase == .cancelled { scrollX = 0; scrollLocked = false; return }
        guard !scrollLocked else { return }
        let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        if abs(dx) > abs(dy) {
            scrollX += dx
            if abs(scrollX) > 70, NowPlaying.shared.hasTrack {
                scrollX > 0 ? NowPlaying.shared.previous() : NowPlaying.shared.next()
                scrollLocked = true
                model.show(.message(scrollX > 0 ? "Previous" : "Next", scrollX > 0 ? "backward.fill" : "forward.fill"), for: 1)
            }
        } else if dy < -6, !model.expanded {
            model.expanded = true; scrollLocked = true
        } else if dy > 6, model.expanded {
            model.expanded = false; scrollLocked = true
        }
    }
}
