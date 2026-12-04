import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI
import Combine

final class VideoPiP: NSObject, ObservableObject, SCStreamOutput, SCStreamDelegate {
    static let shared = VideoPiP()

    @Published private(set) var active = false
    @Published private(set) var stalled = false
    private(set) var tabId: Int?

    private var stream: SCStream?
    private var panel: NSPanel?
    private let display = AVSampleBufferDisplayLayer()
    private var window: SCWindow?
    private var lastRect: CGRect = .zero
    private var bag = Set<AnyCancellable>()
    private var lastFrame = Date()
    private var watchdog: Timer?
    private let queue = DispatchQueue(label: "inlet.pip")

    func toggle(_ tab: BrowserBridge.TabState) {
        if active, tabId == tab.tabId { stop() } else { start(tab) }
    }

    func start(_ tab: BrowserBridge.TabState) {
        stop()
        guard let box = tab.video else { return }
        guard Permissions.screenRecording else {
            Permissions.requestScreenRecording()
            ActivityStore.shared.upsert(Activity(id: "pip", title: "Picture in Picture needs Screen Recording",
                                                 subtitle: "Allow Inlet in System Settings → Privacy & Security", icon: "pip", state: .info))
            return
        }
        tabId = tab.tabId
        Task { @MainActor in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
            let center = CGPoint(x: box.screenRect.midX, y: box.screenRect.midY)
            let candidates = content.windows.filter {
                $0.owningApplication?.bundleIdentifier == tab.bundleID && $0.windowLayer == 0 && $0.frame.width > 200
            }
            guard let win = candidates.first(where: { $0.frame.contains(center) }) ?? candidates.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return }
            self.window = win
            self.openPanel(aspect: box.w / max(box.h, 1))
            await self.startStream(win, box)
            self.observe()
        }
    }

    func stop() {
        stream?.stopCapture { _ in }
        stream = nil
        watchdog?.invalidate(); watchdog = nil
        bag.removeAll()
        panel?.orderOut(nil)
        panel = nil
        display.flushAndRemoveImage()
        active = false
        tabId = nil
    }

    private func sourceRect(_ win: SCWindow, _ box: BrowserBridge.VideoBox) -> CGRect {
        let r = box.screenRect
        return CGRect(x: r.minX - win.frame.minX, y: r.minY - win.frame.minY, width: r.width, height: r.height)
            .intersection(CGRect(origin: .zero, size: win.frame.size))
    }

    private func config(_ win: SCWindow, _ box: BrowserBridge.VideoBox) -> SCStreamConfiguration {
        let cfg = SCStreamConfiguration()
        let src = sourceRect(win, box)
        lastRect = src
        cfg.sourceRect = src
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        cfg.width = max(2, Int(src.width * scale))
        cfg.height = max(2, Int(src.height * scale))
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        cfg.queueDepth = 4
        cfg.showsCursor = false
        cfg.capturesAudio = false
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.colorSpaceName = CGColorSpace.sRGB
        return cfg
    }

    private func startStream(_ win: SCWindow, _ box: BrowserBridge.VideoBox) async {
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let s = SCStream(filter: filter, configuration: config(win, box), delegate: self)
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await s.startCapture()
            stream = s
            active = true
            lastFrame = Date()
            watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let self else { return }
                let s = Date().timeIntervalSince(self.lastFrame) > 2.5
                if s != self.stalled { self.stalled = s }
            }
        } catch {
            NSLog("Inlet PiP: \(error)")
            stop()
        }
    }

    private func observe() {
        BrowserBridge.shared.$tabs
            .receive(on: RunLoop.main)
            .sink { [weak self] tabs in
                guard let self, let id = self.tabId else { return }
                guard let tab = tabs[id] else { self.stop(); return }
                guard let box = tab.video, let win = self.window, let stream = self.stream else { return }
                Task { @MainActor in
                    if let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
                       let w = content.windows.first(where: { $0.windowID == win.windowID }) { self.window = w }
                    guard let w = self.window else { return }
                    let r = self.sourceRect(w, box)
                    if abs(r.minX - self.lastRect.minX) > 1 || abs(r.minY - self.lastRect.minY) > 1 || abs(r.width - self.lastRect.width) > 1 || abs(r.height - self.lastRect.height) > 1 {
                        try? await stream.updateConfiguration(self.config(w, box))
                    }
                }
            }
            .store(in: &bag)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        DispatchQueue.main.async {
            self.lastFrame = Date()
            if self.display.status == .failed { self.display.flush() }
            self.display.enqueue(sb)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.stop() }
    }

    private func openPanel(aspect: Double) {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let w: CGFloat = 480, h = w / max(aspect, 0.2)
        let vf = screen.visibleFrame
        let p = PiPPanel(contentRect: NSRect(x: vf.maxX - w - 24, y: vf.minY + 24, width: w, height: h),
                         styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isMovableByWindowBackground = true
        p.contentAspectRatio = NSSize(width: aspect, height: 1)
        p.isReleasedWhenClosed = false

        let container = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        container.wantsLayer = true
        container.layer?.cornerRadius = 14
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        display.videoGravity = .resizeAspect
        display.frame = container.bounds
        display.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        container.layer?.addSublayer(display)
        let overlay = NSHostingView(rootView: PiPOverlay(pip: self))
        overlay.frame = container.bounds
        overlay.autoresizingMask = [.width, .height]
        container.addSubview(overlay)
        p.contentView = container
        p.orderFrontRegardless()
        panel = p
    }

    var currentTab: BrowserBridge.TabState? { tabId.flatMap { BrowserBridge.shared.tabs[$0] } }
}

final class PiPPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

struct PiPOverlay: View {
    @ObservedObject var pip: VideoPiP
    @ObservedObject var bridge = BrowserBridge.shared
    @State private var hover = false

    var body: some View {
        let tab = pip.currentTab
        ZStack {
            if pip.stalled {
                VStack(spacing: 6) {
                    Image(systemName: "eye.slash").font(.system(size: 20))
                    Text("The video isn’t being drawn. Keep its tab visible in the browser window (other windows can cover it).")
                        .font(.system(size: 11)).multilineTextAlignment(.center).frame(maxWidth: 260)
                }
                .padding(12).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            }
            if hover {
                LinearGradient(colors: [.black.opacity(0.55), .clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                VStack {
                    HStack {
                        IconButton(symbol: "xmark", size: 12) { pip.stop() }
                        Spacer()
                        Text(tab?.title ?? "").font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        Spacer()
                        IconButton(symbol: "arrow.up.forward.app", size: 12) { if let tab { BrowserBridge.shared.focusTab(tab); pip.stop() } }
                    }
                    Spacer()
                    if let tab {
                        HStack(spacing: 22) {
                            IconButton(symbol: "backward.fill", size: 14) { bridge.command(tab, ["action": "previous"]) }
                            IconButton(symbol: tab.playing ? "pause.fill" : "play.fill", size: 22) { bridge.command(tab, ["action": "toggle"]) }
                            IconButton(symbol: "forward.fill", size: 14) { bridge.command(tab, ["action": "next"]) }
                        }
                    }
                }
                .padding(8)
            }
        }
        .foregroundStyle(.white)
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}
