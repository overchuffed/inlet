import AppKit
import CoreAudio
import AudioToolbox
import IOKit.ps

extension NSImage {
    var averageColor: NSColor? {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
    }
}

extension NSColor {
    var brightened: NSColor {
        guard let c = usingColorSpace(.deviceRGB) else { return self }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: min(1, s * 1.2), brightness: max(0.75, b), alpha: 1)
    }
}

final class VolumeMonitor {
    static let shared = VolumeMonitor()
    var onChange: ((Float, Bool) -> Void)?
    private var device = AudioDeviceID(0)
    private let started = Date()
    private var lastValue: (Float, Bool)?

    private var volumeAddr = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private var muteAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                      mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)

    init() {
        var defaultAddr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, .main) { [weak self] _, _ in
            self?.attach()
        }
        attach()
    }

    private func attach() {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        guard id != device else { return }
        device = id
        AudioObjectAddPropertyListenerBlock(id, &volumeAddr, .main) { [weak self] _, _ in self?.fire() }
        AudioObjectAddPropertyListenerBlock(id, &muteAddr, .main) { [weak self] _, _ in self?.fire() }
        lastValue = read()
    }

    func read() -> (Float, Bool) {
        var vol = Float32(0), size = UInt32(MemoryLayout<Float32>.size)
        AudioObjectGetPropertyData(device, &volumeAddr, 0, nil, &size, &vol)
        var mute = UInt32(0); size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(device, &muteAddr, 0, nil, &size, &mute)
        return (vol, mute != 0)
    }

    private func fire() {
        let v = read()
        defer { lastValue = v }
        guard Date().timeIntervalSince(started) > 1.5 else { return }
        if let l = lastValue, abs(l.0 - v.0) < 0.001, l.1 == v.1 { return }
        onChange?(v.0, v.1)
    }
}

final class BatteryMonitor: ObservableObject {
    static let shared = BatteryMonitor()
    @Published private(set) var percent = 100
    @Published private(set) var charging = false
    @Published private(set) var onAC = true
    @Published private(set) var hasBattery = false
    var onPlugChange: ((Bool) -> Void)?

    init() {
        update(initial: true)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            Unmanaged<BatteryMonitor>.fromOpaque(ctx!).takeUnretainedValue().update(initial: false)
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }
    }

    private func update(initial: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        let wasAC = onAC
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (d["Type"] as? String) == "InternalBattery" else { continue }
            hasBattery = true
            let cur = d["Current Capacity"] as? Int ?? 100
            let max = d["Max Capacity"] as? Int ?? 100
            percent = max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur
            charging = d["Is Charging"] as? Bool ?? false
            onAC = (d["Power Source State"] as? String) == "AC Power"
        }
        if !initial, wasAC != onAC { onPlugChange?(onAC) }
    }
}

final class FocusTimer: ObservableObject {
    static let shared = FocusTimer()
    @Published private(set) var remaining: TimeInterval = 0
    @Published private(set) var total: TimeInterval = 0
    private var end: Date?
    private var timer: Timer?

    var running: Bool { end != nil }

    func start(minutes: Double) {
        total = minutes * 60
        end = Date().addingTimeInterval(total)
        remaining = total
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
    }

    func stop() {
        timer?.invalidate(); timer = nil; end = nil; remaining = 0
    }

    private func tick() {
        guard let end else { return }
        remaining = max(0, end.timeIntervalSinceNow)
        if remaining <= 0 {
            stop()
            ActivityStore.shared.upsert(Activity(id: "timer", title: "Timer finished", subtitle: "\(Int(total / 60)) minutes",
                                                 icon: "timer", tint: "orange", state: .success, source: "Timer", ttl: 10))
            NSSound(named: "Glass")?.play()
        }
    }

    var label: String {
        let s = Int(remaining.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
