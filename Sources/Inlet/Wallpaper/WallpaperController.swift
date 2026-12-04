import AppKit
import AVFoundation
import QuartzCore

final class WallpaperController: ObservableObject {
    static let shared = WallpaperController()

    enum Scene: String, CaseIterable, Identifiable {
        case aurora, tide, ember, video
        var id: String { rawValue }
        var title: String { ["aurora": "Aurora", "tide": "Tide", "ember": "Ember", "video": "Your video"][rawValue]! }
    }

    private struct Surface {
        let screen: NSScreen
        let window: NSWindow
        let root: CALayer
        var player: AVQueuePlayer?
        var looper: AVPlayerLooper?
        var paused = false
    }

    private var surfaces: [Surface] = []
    private var signature = ""
    private var timer: Timer?
    private var screensAsleep = false
    @Published var manualPause = false { didSet { evaluate() } }
    var isActive: Bool { !surfaces.isEmpty }

    private init() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.screensAsleep = true; self?.evaluate() }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.screensAsleep = false; self?.evaluate() }
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.evaluate() }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in self?.evaluate() }
    }

    func apply() {
        let s = AppSettings.shared
        let sig = [s.wallpaperEnabled.description, s.wallpaperScene, s.wallpaperVideo, s.wallpaperSetStill.description,
                   NSScreen.screens.map { "\($0.frame)" }.joined()].joined(separator: "|")
        if sig != signature { signature = sig; rebuild() } else { evaluate() }
    }

    func rebuild() {
        teardown()
        let s = AppSettings.shared
        guard s.wallpaperEnabled else { restoreDesktopImages(); return }
        let scene = Scene(rawValue: s.wallpaperScene) ?? .aurora
        for screen in NSScreen.screens { surfaces.append(makeSurface(screen, scene)) }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.evaluate() }
        evaluate()
        if s.wallpaperSetStill { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.setDesktopStills(scene) } }
        else { restoreDesktopImages() }
    }

    private func teardown() {
        timer?.invalidate(); timer = nil
        for s in surfaces { s.player?.pause(); s.window.orderOut(nil) }
        surfaces.removeAll()
    }

    private func makeSurface(_ screen: NSScreen, _ scene: Scene) -> Surface {
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        w.ignoresMouseEvents = true
        w.isOpaque = true
        w.hasShadow = false
        w.backgroundColor = .black
        w.isReleasedWhenClosed = false
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        let root = CALayer()
        root.frame = view.bounds
        root.backgroundColor = NSColor.black.cgColor
        view.layer = root
        w.contentView = view
        w.setFrame(screen.frame, display: false)

        var surface = Surface(screen: screen, window: w, root: root)
        let bounds = view.bounds
        let scale = screen.backingScaleFactor
        let url = URL(fileURLWithPath: AppSettings.shared.wallpaperVideo)
        if scene == .video, !AppSettings.shared.wallpaperVideo.isEmpty, FileManager.default.fileExists(atPath: url.path) {
            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer()
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            surface.looper = AVPlayerLooper(player: player, templateItem: item)
            let pl = AVPlayerLayer(player: player)
            pl.videoGravity = .resizeAspectFill
            pl.frame = bounds
            root.addSublayer(pl)
            surface.player = player
            player.play()
        } else {
            root.addSublayer(Scenes.make(scene == .video ? .aurora : scene, bounds: bounds, scale: scale))
        }
        w.orderFront(nil)
        return surface
    }

    private func evaluate() {
        guard !surfaces.isEmpty else { return }
        let s = AppSettings.shared
        let battery = BatteryMonitor.shared
        let globalPause = manualPause || screensAsleep
            || (s.wallpaperPauseOnBattery && battery.hasBattery && !battery.onAC)
            || (s.wallpaperPauseLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled)
        let windows = s.wallpaperPauseCovered ? CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] : nil
        for i in surfaces.indices {
            let pause = globalPause || (windows.map { Self.covered(surfaces[i].screen, $0) } ?? false)
            guard pause != surfaces[i].paused else { continue }
            surfaces[i].paused = pause
            if let p = surfaces[i].player { pause ? p.pause() : p.play() }
            Self.setPaused(surfaces[i].root, pause)
        }
    }

    private static func covered(_ screen: NSScreen, _ windows: [[String: Any]]) -> Bool {
        let primaryH = NSScreen.screens.first?.frame.maxY ?? 0
        let f = screen.frame
        let target = CGRect(x: f.minX, y: primaryH - f.maxY, width: f.width, height: f.height)
        let me = getpid()
        for w in windows {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? pid_t) != me,
                  ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.5,
                  let bd = w[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: bd) else { continue }
            let i = b.intersection(target)
            if !i.isNull, i.width * i.height >= target.width * target.height * 0.9 { return true }
        }
        return false
    }

    private static func setPaused(_ layer: CALayer, _ paused: Bool) {
        if paused {
            guard layer.speed != 0 else { return }
            let t = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.speed = 0
            layer.timeOffset = t
        } else {
            guard layer.speed == 0 else { return }
            let t = layer.timeOffset
            layer.speed = 1
            layer.timeOffset = 0
            layer.beginTime = 0
            layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - t
        }
    }

    private var savedKey: String { "savedDesktopImages" }

    private func setDesktopStills(_ scene: Scene) {
        let dir = ActivityServer.supportDir
        var saved = UserDefaults.standard.dictionary(forKey: savedKey) as? [String: String] ?? [:]
        for (i, s) in surfaces.enumerated() {
            let key = s.screen.localizedName
            if saved[key] == nil, let cur = NSWorkspace.shared.desktopImageURL(for: s.screen), !cur.path.hasPrefix(dir.path) {
                saved[key] = cur.path
            }
            guard let img = still(for: s, scene) else { continue }
            let url = dir.appendingPathComponent("still-\(i)-\(Int(Date().timeIntervalSince1970)).png")
            guard let rep = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { continue }
            try? rep.write(to: url)
            try? NSWorkspace.shared.setDesktopImageURL(url, for: s.screen, options: [:])
        }
        UserDefaults.standard.set(saved, forKey: savedKey)
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey]) {
            let stills = files.filter { $0.lastPathComponent.hasPrefix("still-") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
            for f in stills.dropFirst(surfaces.count * 2) { try? FileManager.default.removeItem(at: f) }
        }
    }

    private func still(for s: Surface, _ scene: Scene) -> CGImage? {
        if let item = s.player?.currentItem {
            let gen = AVAssetImageGenerator(asset: item.asset)
            gen.appliesPreferredTrackTransform = true
            return try? gen.copyCGImage(at: .zero, actualTime: nil)
        }
        let size = s.screen.frame.size
        let scale = s.screen.backingScaleFactor
        guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        let layer = s.root.presentation() ?? s.root
        layer.render(in: ctx)
        return ctx.makeImage()
    }

    private func restoreDesktopImages() {
        guard let saved = UserDefaults.standard.dictionary(forKey: savedKey) as? [String: String], !saved.isEmpty else { return }
        for screen in NSScreen.screens {
            if let p = saved[screen.localizedName] { try? NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: p), for: screen, options: [:]) }
        }
        UserDefaults.standard.removeObject(forKey: savedKey)
    }
}

enum Scenes {
    static func make(_ scene: WallpaperController.Scene, bounds: CGRect, scale: CGFloat) -> CALayer {
        switch scene {
        case .tide: return tide(bounds, scale)
        case .ember: return ember(bounds, scale)
        default: return aurora(bounds, scale)
        }
    }

    private static func color(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
    }

    private static func base(_ b: CGRect, _ colors: [Int]) -> CAGradientLayer {
        let g = CAGradientLayer()
        g.frame = b
        g.colors = colors.map { color($0) }
        g.startPoint = CGPoint(x: 0.5, y: 1)
        g.endPoint = CGPoint(x: 0.5, y: 0)
        return g
    }

    private static func blob(_ hex: Int, diameter: CGFloat, alpha: CGFloat) -> CAGradientLayer {
        let l = CAGradientLayer()
        l.type = .radial
        l.colors = [color(hex, alpha), color(hex, alpha * 0.45), color(hex, 0)]
        l.locations = [0, 0.45, 1]
        l.startPoint = CGPoint(x: 0.5, y: 0.5)
        l.endPoint = CGPoint(x: 1, y: 1)
        l.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        return l
    }

    private static func wander(_ layer: CALayer, in b: CGRect, duration: Double, seed: Int) {
        var rng = SeededRandom(seed: UInt64(seed + 1))
        let pts = (0..<6).map { _ in NSValue(point: CGPoint(x: b.width * rng.next(0.05, 0.95), y: b.height * rng.next(0.1, 0.95))) }
        layer.position = pts[0].pointValue
        let a = CAKeyframeAnimation(keyPath: "position")
        a.values = pts + [pts[0]]
        a.duration = duration
        a.calculationMode = .cubic
        a.repeatCount = .infinity
        layer.add(a, forKey: "wander")

        let s = CABasicAnimation(keyPath: "transform.scale")
        s.fromValue = rng.next(0.8, 0.95)
        s.toValue = rng.next(1.1, 1.35)
        s.duration = duration / 3
        s.autoreverses = true
        s.repeatCount = .infinity
        s.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(s, forKey: "breathe")
    }

    static func aurora(_ b: CGRect, _ scale: CGFloat) -> CALayer {
        let root = base(b, [0x05060f, 0x0b0f2a, 0x1a0f33])
        let palette = [0x2fd1c5, 0x6a5cff, 0xff4fa3, 0x3aa0ff, 0x9b5cff, 0x18e0a0]
        let d = max(b.width, b.height)
        for (i, hex) in palette.enumerated() {
            let l = blob(hex, diameter: d * (i % 2 == 0 ? 0.75 : 0.6), alpha: 0.55)
            l.compositingFilter = "screenBlendMode"
            wander(l, in: b, duration: 60 + Double(i) * 13, seed: i)
            root.addSublayer(l)
        }
        let v = CAGradientLayer()
        v.type = .radial
        v.frame = b.insetBy(dx: -b.width * 0.2, dy: -b.height * 0.2)
        v.colors = [color(0, 0), color(0, 0.55)]
        v.locations = [0.55, 1]
        v.startPoint = CGPoint(x: 0.5, y: 0.5)
        v.endPoint = CGPoint(x: 1, y: 1)
        root.addSublayer(v)
        return root
    }

    static func tide(_ b: CGRect, _ scale: CGFloat) -> CALayer {
        let root = base(b, [0x021526, 0x0b3a5b, 0xf6a96b])
        let sun = blob(0xffd29a, diameter: b.height * 0.7, alpha: 0.8)
        sun.position = CGPoint(x: b.width * 0.68, y: b.height * 0.52)
        root.addSublayer(sun)
        let layers: [(Int, CGFloat, CGFloat, Double)] = [
            (0x0e4c6e, 0.46, 26, 11), (0x0a3c58, 0.38, 34, 14), (0x082c44, 0.29, 42, 17), (0x051c2e, 0.19, 52, 21),
        ]
        for (i, (hex, level, amp, dur)) in layers.enumerated() {
            let shape = CAShapeLayer()
            shape.frame = b
            shape.contentsScale = scale
            shape.fillColor = color(hex, 0.92)
            let p1 = wave(b, level: level, amp: amp, phase: CGFloat(i) * 0.9, length: b.width / (1.2 + CGFloat(i) * 0.3))
            let p2 = wave(b, level: level + 0.015, amp: amp * 1.25, phase: CGFloat(i) * 0.9 + .pi, length: b.width / (1.2 + CGFloat(i) * 0.3))
            shape.path = p1
            let a = CABasicAnimation(keyPath: "path")
            a.fromValue = p1
            a.toValue = p2
            a.duration = dur
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            shape.add(a, forKey: "swell")
            root.addSublayer(shape)
        }
        return root
    }

    private static func wave(_ b: CGRect, level: CGFloat, amp: CGFloat, phase: CGFloat, length: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let y0 = b.height * level
        p.move(to: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: 0, y: y0))
        var x: CGFloat = 0
        while x <= b.width + 8 {
            p.addLine(to: CGPoint(x: x, y: y0 + sin(x / length * 2 * .pi + phase) * amp))
            x += 8
        }
        p.addLine(to: CGPoint(x: b.width, y: 0))
        p.closeSubpath()
        return p
    }

    static func ember(_ b: CGRect, _ scale: CGFloat) -> CALayer {
        let root = base(b, [0x1a0703, 0x0c0507, 0x05040a])
        let glow = blob(0xff6a2b, diameter: b.width * 0.9, alpha: 0.35)
        glow.position = CGPoint(x: b.width * 0.5, y: -b.height * 0.05)
        wander(glow, in: CGRect(x: b.width * 0.3, y: -b.height * 0.1, width: b.width * 0.4, height: b.height * 0.15), duration: 40, seed: 9)
        root.addSublayer(glow)

        let emitter = CAEmitterLayer()
        emitter.frame = b
        emitter.emitterShape = .line
        emitter.emitterPosition = CGPoint(x: b.width / 2, y: -20)
        emitter.emitterSize = CGSize(width: b.width, height: 1)
        emitter.renderMode = .additive
        let cell = CAEmitterCell()
        cell.contents = dot(32)
        cell.birthRate = 7
        cell.lifetime = 40
        cell.velocity = 28
        cell.velocityRange = 18
        cell.emissionLongitude = .pi / 2
        cell.emissionRange = .pi / 8
        cell.xAcceleration = 1.5
        cell.scale = 0.22
        cell.scaleRange = 0.18
        cell.alphaSpeed = -0.02
        cell.color = color(0xffa14a, 0.85)
        cell.redRange = 0.1
        cell.greenRange = 0.2
        emitter.emitterCells = [cell]
        root.addSublayer(emitter)
        return root
    }

    private static func dot(_ size: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let c = CGFloat(size) / 2
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [color(0xffffff, 1), color(0xffffff, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: c, y: c), startRadius: 0, endCenter: CGPoint(x: c, y: c), endRadius: c, options: [])
        return ctx.makeImage()
    }
}

struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
    mutating func next(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return lo + (hi - lo) * CGFloat(state >> 11) / CGFloat(UInt64(1) << 53)
    }
}
