import AppKit
import SwiftUI

final class SwitcherModel: ObservableObject {
    @Published var items: [WinInfo] = []
    @Published var selected = 0
    let thumbs = ThumbStore()
}

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    static func make(level: NSWindow.Level) -> FloatingPanel {
        let p = FloatingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = level
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isReleasedWhenClosed = false
        return p
    }
}

final class SwitcherController {
    let model = SwitcherModel()
    private let panel = FloatingPanel.make(level: .popUpMenu)
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retry: Timer?
    private var visible = false
    private var opening = false
    private var commitWhenReady = false
    private var pendingSteps = 0

    init() {
        let host = NSHostingView(rootView: SwitcherView(model: model) { [weak self] i in
            self?.model.selected = i; self?.commit()
        })
        panel.contentView = host
        installTap()
        if tap == nil {
            retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] t in
                self?.installTap()
                if self?.tap != nil { t.invalidate() }
            }
        }
    }

    func stop() {
        retry?.invalidate()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil
        hide()
    }

    private func installTap() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: CGEventMask(mask), callback: { _, type, event, refcon in
            let me = Unmanaged<SwitcherController>.fromOpaque(refcon!).takeUnretainedValue()
            return me.handle(type, event)
        }, userInfo: refcon) else { return }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        let flags = event.flags
        if type == .flagsChanged {
            if (visible || opening), !flags.contains(.maskAlternate) {
                DispatchQueue.main.async { self.opening ? (self.commitWhenReady = true) : self.commit() }
            }
            return pass
        }
        guard type == .keyDown else { return pass }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let optionOnly = flags.contains(.maskAlternate) && !flags.contains(.maskCommand) && !flags.contains(.maskControl)
        if key == 48, optionOnly {
            let back = flags.contains(.maskShift)
            DispatchQueue.main.async { self.trigger(forward: !back) }
            return nil
        }
        guard visible else { return pass }
        switch key {
        case 53: DispatchQueue.main.async { self.hide() }
        case 123, 126: DispatchQueue.main.async { self.move(-1) }
        case 124, 125: DispatchQueue.main.async { self.move(1) }
        case 36, 76: DispatchQueue.main.async { self.commit() }
        case 13: DispatchQueue.main.async { self.act { WindowManager.shared.close($0) } }
        case 46: DispatchQueue.main.async { self.act { WindowManager.shared.minimize($0) } }
        case 12: DispatchQueue.main.async { self.act { WindowManager.shared.quit($0) } }
        default: return pass
        }
        return nil
    }

    private func trigger(forward: Bool) {
        if visible { move(forward ? 1 : -1); return }
        if opening { pendingSteps += forward ? 1 : -1; return }
        opening = true
        commitWhenReady = false
        pendingSteps = 0
        Task { @MainActor in
            let wins = await WindowManager.shared.windows()
            self.opening = false
            guard !wins.isEmpty else { return }
            self.model.items = Array(wins.prefix(24))
            let count = self.model.items.count
            let start = count > 1 ? (forward ? 1 : count - 1) : 0
            self.model.selected = ((start + self.pendingSteps) % count + count) % count
            if self.commitWhenReady { self.commit(); return }
            self.present()
            self.model.thumbs.load(self.model.items, maxSide: 360)
        }
    }

    private func present() {
        let count = model.items.count
        let cols = min(count, 6)
        let rows = Int(ceil(Double(count) / Double(cols)))
        let size = NSSize(width: CGFloat(cols) * SwitcherView.cell.width + 36, height: CGFloat(min(rows, 4)) * SwitcherView.cell.height + 36)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0]
        let f = screen.visibleFrame
        panel.setFrame(NSRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2 + f.height * 0.08, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        visible = true
    }

    private func move(_ d: Int) {
        let n = model.items.count
        guard n > 0 else { return }
        model.selected = ((model.selected + d) % n + n) % n
    }

    private func act(_ f: (WinInfo) -> Void) {
        guard model.items.indices.contains(model.selected) else { return }
        let w = model.items[model.selected]
        f(w)
        model.items.removeAll { $0.id == w.id || (NSRunningApplication(processIdentifier: $0.pid)?.isTerminated ?? false) }
        if model.items.isEmpty { hide() } else { model.selected = min(model.selected, model.items.count - 1) }
    }

    private func commit() {
        guard visible || !model.items.isEmpty else { return }
        let target = model.items.indices.contains(model.selected) ? model.items[model.selected] : nil
        hide()
        if let target { WindowManager.shared.focus(target) }
    }

    private func hide() {
        visible = false
        opening = false
        panel.orderOut(nil)
    }
}

struct SwitcherView: View {
    static let cell = CGSize(width: 212, height: 172)
    @ObservedObject var model: SwitcherModel
    @ObservedObject var thumbs: ThumbStore
    let onPick: (Int) -> Void

    init(model: SwitcherModel, onPick: @escaping (Int) -> Void) {
        self.model = model
        self.thumbs = model.thumbs
        self.onPick = onPick
    }

    var body: some View {
        let cols = Array(repeating: GridItem(.fixed(Self.cell.width - 8), spacing: 8), count: max(1, min(model.items.count, 6)))
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { i, w in
                        WindowCard(win: w, image: thumbs.images[w.id], selected: i == model.selected, width: Self.cell.width - 24)
                            .id(i)
                            .onTapGesture { onPick(i) }
                    }
                }
                .padding(14)
            }
            .onChange(of: model.selected) { _, i in proxy.scrollTo(i, anchor: .center) }
        }
        .background(VisualEffect(material: .hudWindow))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
    }
}
