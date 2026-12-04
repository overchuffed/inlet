import AppKit
import ScreenCaptureKit
import SwiftUI

struct WinInfo: Identifiable, Hashable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let title: String
    let frame: CGRect
    let onScreen: Bool
    let minimized: Bool
    var icon: NSImage? { NSRunningApplication(processIdentifier: pid)?.icon }

    static func == (a: WinInfo, b: WinInfo) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

final class WindowManager {
    static let shared = WindowManager()
    private var scWindows: [CGWindowID: SCWindow] = [:]
    private var thumbCache: [CGWindowID: (NSImage, Date)] = [:]
    private let ignoredBundles: Set<String> = ["com.apple.dock", "com.apple.WindowManager", "com.apple.controlcenter",
                                                "com.apple.notificationcenterui", "com.apple.Spotlight", "com.apple.wallpaper.agent"]

    func windows(pid: pid_t? = nil) async -> [WinInfo] {
        let me = getpid()
        let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let zOrder = Self.zOrder()
        var out: [WinInfo] = []

        if let content {
            var axCache: [pid_t: [CGWindowID: AXUIElement]] = [:]
            for w in content.windows {
                guard w.windowLayer == 0, w.frame.width >= 120, w.frame.height >= 80,
                      let app = w.owningApplication, app.processID != me,
                      pid == nil || app.processID == pid,
                      !ignoredBundles.contains(app.bundleIdentifier) else { continue }
                if axCache[app.processID] == nil {
                    axCache[app.processID] = Dictionary(AX.windows(pid: app.processID), uniquingKeysWith: { a, _ in a })
                }
                let axEl = axCache[app.processID]?[w.windowID]
                guard axEl != nil || w.isOnScreen else { continue }
                if axEl == nil, (w.title ?? "").isEmpty, !Permissions.accessibility { continue }
                let minimized = axEl.flatMap { AX.bool($0, kAXMinimizedAttribute) } ?? false
                scWindows[w.windowID] = w
                out.append(WinInfo(id: w.windowID, pid: app.processID, appName: app.applicationName,
                                   title: w.title ?? "", frame: w.frame, onScreen: w.isOnScreen, minimized: minimized))
            }
        } else {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            for d in list {
                guard (d[kCGWindowLayer as String] as? Int) == 0, let wid = d[kCGWindowNumber as String] as? CGWindowID,
                      let p = d[kCGWindowOwnerPID as String] as? pid_t, p != me, pid == nil || p == pid,
                      let bd = d[kCGWindowBounds as String] as? NSDictionary, let b = CGRect(dictionaryRepresentation: bd),
                      b.width >= 120, b.height >= 80 else { continue }
                let app = NSRunningApplication(processIdentifier: p)
                if let bid = app?.bundleIdentifier, ignoredBundles.contains(bid) { continue }
                out.append(WinInfo(id: wid, pid: p, appName: app?.localizedName ?? "App", title: d[kCGWindowName as String] as? String ?? "",
                                   frame: b, onScreen: true, minimized: false))
            }
        }

        let rank = Dictionary(zOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return out.sorted { a, b in
            if a.minimized != b.minimized { return !a.minimized }
            return (rank[a.id] ?? Int.max) < (rank[b.id] ?? Int.max)
        }
    }

    private static func zOrder() -> [CGWindowID] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
    }

    func thumbnail(_ w: WinInfo, maxSide: CGFloat = 420) async -> NSImage? {
        if let (img, at) = thumbCache[w.id], Date().timeIntervalSince(at) < 2 { return img }
        guard let sc = scWindows[w.id], !w.minimized || w.onScreen else { return thumbCache[w.id]?.0 }
        let filter = SCContentFilter(desktopIndependentWindow: sc)
        let cfg = SCStreamConfiguration()
        let k = min(1, maxSide / max(w.frame.width, w.frame.height)) * 2
        cfg.width = max(1, Int(w.frame.width * k))
        cfg.height = max(1, Int(w.frame.height * k))
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else { return thumbCache[w.id]?.0 }
        let img = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
        thumbCache[w.id] = (img, Date())
        if thumbCache.count > 200 { thumbCache = thumbCache.filter { Date().timeIntervalSince($0.value.1) < 60 } }
        return img
    }

    func focus(_ w: WinInfo) {
        let app = NSRunningApplication(processIdentifier: w.pid)
        let el = AX.window(id: w.id, pid: w.pid)
        if let el {
            if AX.bool(el, kAXMinimizedAttribute) == true {
                AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementSetAttributeValue(el, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(el, kAXRaiseAction as CFString)
        }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(w.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        app?.activate()
        if let el {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { AXUIElementPerformAction(el, kAXRaiseAction as CFString) }
        }
    }

    func close(_ w: WinInfo) {
        guard let el = AX.window(id: w.id, pid: w.pid), let btn = AX.value(el, kAXCloseButtonAttribute) else { return }
        AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString)
    }

    func minimize(_ w: WinInfo) {
        guard let el = AX.window(id: w.id, pid: w.pid) else { return }
        AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
    }

    func quit(_ w: WinInfo) { NSRunningApplication(processIdentifier: w.pid)?.terminate() }
}

final class ThumbStore: ObservableObject {
    @Published var images: [CGWindowID: NSImage] = [:]

    func load(_ wins: [WinInfo], maxSide: CGFloat) {
        for w in wins {
            Task { @MainActor in
                if let img = await WindowManager.shared.thumbnail(w, maxSide: maxSide) { self.images[w.id] = img }
            }
        }
    }
}

struct WindowCard: View {
    let win: WinInfo
    let image: NSImage?
    let selected: Bool
    let width: CGFloat
    var showControls = false
    var onClose: (() -> Void)?
    var onMinimize: (() -> Void)?

    var body: some View {
        let h = width * 0.62
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                    } else {
                        RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.07))
                            .overlay(Image(nsImage: win.icon ?? NSImage()).resizable().frame(width: 48, height: 48))
                    }
                }
                .frame(width: width, height: h)
                .opacity(win.minimized ? 0.55 : 1)
                if showControls {
                    HStack(spacing: 6) {
                        if let onClose { TrafficButton(color: .red, symbol: "xmark", action: onClose) }
                        if let onMinimize { TrafficButton(color: .yellow, symbol: "minus", action: onMinimize) }
                    }
                    .padding(6)
                }
            }
            HStack(spacing: 6) {
                Image(nsImage: win.icon ?? NSImage()).resizable().frame(width: 16, height: 16)
                Text(win.title.isEmpty ? win.appName : win.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                if win.minimized { Image(systemName: "minus.circle").font(.system(size: 10)).foregroundStyle(.secondary) }
            }
            .frame(width: width, alignment: .leading)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Color.accentColor.opacity(0.35) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
    }
}

struct TrafficButton: View {
    let color: Color
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Circle().fill(color).frame(width: 14, height: 14)
                .overlay(Image(systemName: symbol).font(.system(size: 7.5, weight: .black)).foregroundStyle(.black.opacity(0.6)))
        }
        .buttonStyle(.plain)
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}
