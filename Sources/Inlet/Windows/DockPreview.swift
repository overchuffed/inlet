import AppKit
import SwiftUI

final class DockPreviewModel: ObservableObject {
    @Published var appName = ""
    @Published var items: [WinInfo] = []
    let thumbs = ThumbStore()
}

final class DockPreviewController {
    private let model = DockPreviewModel()
    private let panel = FloatingPanel.make(level: .popUpMenu)
    private var monitors: [Any] = []
    private var currentPID: pid_t?
    private var hoverWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var lastHitTest = Date.distantPast
    private var iconFrame: NSRect = .zero
    private let systemWide = AXUIElementCreateSystemWide()

    init() {
        panel.contentView = NSHostingView(rootView: DockPreviewView(model: model, onPick: { [weak self] w in
            self?.hide(); WindowManager.shared.focus(w)
        }, onClose: { [weak self] w in
            WindowManager.shared.close(w); self?.drop(w)
        }, onMinimize: { [weak self] w in
            WindowManager.shared.minimize(w); self?.hide()
        }))
        panel.acceptsMouseMovedEvents = true
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in self?.mouseMoved() } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] e in self?.mouseMoved(); return e } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
            self.hide()
        } as Any)
    }

    func stop() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        hide()
    }

    private var dockOrientation: String {
        UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation") ?? "bottom"
    }

    private func nearDock(_ p: NSPoint) -> Bool {
        guard let s = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) else { return false }
        let band: CGFloat = 130
        switch dockOrientation {
        case "left": return p.x - s.frame.minX < band
        case "right": return s.frame.maxX - p.x < band
        default: return p.y - s.frame.minY < band
        }
    }

    private func mouseMoved() {
        let p = NSEvent.mouseLocation
        if panel.isVisible, panel.frame.insetBy(dx: -10, dy: -10).contains(p) || iconFrame.insetBy(dx: -4, dy: -4).contains(p) {
            hideWork?.cancel()
            return
        }
        guard nearDock(p) else { scheduleHide(); hoverWork?.cancel(); currentPID = nil; return }
        guard Date().timeIntervalSince(lastHitTest) > 0.04 else { return }
        lastHitTest = Date()

        guard let (app, frame) = dockApp(at: p) else { scheduleHide(); hoverWork?.cancel(); currentPID = nil; return }
        if app.processIdentifier == currentPID { return }
        currentPID = app.processIdentifier
        hoverWork?.cancel()
        let delay = panel.isVisible ? 0.05 : AppSettings.shared.dockHoverDelay
        let w = DispatchWorkItem { [weak self] in self?.show(app, iconFrame: frame) }
        hoverWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func dockApp(at p: NSPoint) -> (NSRunningApplication, NSRect)? {
        let ax = AX.toAX(p)
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(ax.x), Float(ax.y), &el) == .success, let el else { return nil }
        guard AX.string(el, kAXRoleAttribute) == "AXDockItem", AX.string(el, kAXSubroleAttribute) == "AXApplicationDockItem",
              let url = AX.value(el, kAXURLAttribute) as? URL, let frame = AX.frame(el) else { return nil }
        let path = url.standardizedFileURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let app = NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.standardizedFileURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == path
        }
        return app.map { ($0, AX.fromAX(frame)) }
    }

    private func show(_ app: NSRunningApplication, iconFrame: NSRect) {
        Task { @MainActor in
            let wins = await WindowManager.shared.windows(pid: app.processIdentifier)
            guard self.currentPID == app.processIdentifier else { return }
            guard !wins.isEmpty else { self.hide(); return }
            self.iconFrame = iconFrame
            self.model.appName = app.localizedName ?? ""
            self.model.items = Array(wins.prefix(8))
            self.layout()
            self.panel.orderFrontRegardless()
            self.model.thumbs.load(self.model.items, maxSide: 320)
        }
    }

    private func layout() {
        let n = CGFloat(model.items.count)
        let size = NSSize(width: n * DockPreviewView.cardWidth + (n - 1) * 6 + 28, height: DockPreviewView.cardWidth * 0.62 + 78)
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(iconFrame) }) ?? NSScreen.main else { return }
        let vf = screen.visibleFrame, f = screen.frame
        var origin: NSPoint
        switch dockOrientation {
        case "left": origin = NSPoint(x: iconFrame.maxX + 8, y: iconFrame.midY - size.height / 2)
        case "right": origin = NSPoint(x: iconFrame.minX - size.width - 8, y: iconFrame.midY - size.height / 2)
        default: origin = NSPoint(x: iconFrame.midX - size.width / 2, y: max(iconFrame.maxY, vf.minY) + 6)
        }
        origin.x = min(max(origin.x, f.minX + 8), f.maxX - size.width - 8)
        origin.y = min(max(origin.y, f.minY + 8), f.maxY - size.height - 8)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private func drop(_ w: WinInfo) {
        model.items.removeAll { $0.id == w.id }
        model.items.isEmpty ? hide() : layout()
    }

    private func scheduleHide() {
        guard panel.isVisible, hideWork == nil || hideWork!.isCancelled else { return }
        let w = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    func hide() {
        hideWork?.cancel(); hideWork = nil
        currentPID = nil
        panel.orderOut(nil)
    }
}

struct DockPreviewView: View {
    static let cardWidth: CGFloat = 200
    @ObservedObject var model: DockPreviewModel
    @ObservedObject var thumbs: ThumbStore
    let onPick: (WinInfo) -> Void
    let onClose: (WinInfo) -> Void
    let onMinimize: (WinInfo) -> Void
    @State private var hovered: CGWindowID?

    init(model: DockPreviewModel, onPick: @escaping (WinInfo) -> Void, onClose: @escaping (WinInfo) -> Void, onMinimize: @escaping (WinInfo) -> Void) {
        self.model = model
        self.thumbs = model.thumbs
        self.onPick = onPick
        self.onClose = onClose
        self.onMinimize = onMinimize
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(model.items) { w in
                WindowCard(win: w, image: thumbs.images[w.id], selected: hovered == w.id, width: Self.cardWidth - 16,
                           showControls: true, onClose: { onClose(w) }, onMinimize: { onMinimize(w) })
                    .onHover { hovered = $0 ? w.id : (hovered == w.id ? nil : hovered) }
                    .onTapGesture { onPick(w) }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VisualEffect(material: .hudWindow))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
    }
}
