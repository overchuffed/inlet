import AppKit
import IOKit.pwr_mgt

final class Utilities: ObservableObject {
    static let shared = Utilities()
    let clipboard = ClipboardHistory()
    private var assertion: IOPMAssertionID = 0

    @Published var keepAwake = false {
        didSet {
            guard keepAwake != oldValue else { return }
            if keepAwake {
                IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                            IOPMAssertionLevel(kIOPMAssertionLevelOn), "Inlet keep awake" as CFString, &assertion)
            } else if assertion != 0 {
                IOPMAssertionRelease(assertion)
                assertion = 0
            }
        }
    }

    func start() {
        SystemStats.shared.start()
    }
}

final class ClipboardHistory: ObservableObject {
    @Published private(set) var items: [String] = []
    private var timer: Timer?
    private var lastCount = NSPasteboard.general.changeCount
    private let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    var enabled = false {
        didSet {
            guard enabled != oldValue else { return }
            timer?.invalidate(); timer = nil
            if enabled {
                lastCount = NSPasteboard.general.changeCount
                timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in self?.poll() }
            } else { items.removeAll() }
        }
    }

    private func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastCount else { return }
        lastCount = pb.changeCount
        if let types = pb.types, types.contains(concealed) || types.contains(transient) { return }
        guard let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        items.removeAll { $0 == s }
        items.insert(s, at: 0)
        if items.count > 30 { items.removeLast() }
    }

    func copy(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
        lastCount = pb.changeCount
        items.removeAll { $0 == s }
        items.insert(s, at: 0)
    }

    func clear() { items.removeAll() }
}

final class SystemStats: ObservableObject {
    static let shared = SystemStats()
    @Published private(set) var cpu: Double = 0
    @Published private(set) var memory: Double = 0
    private var prev: (UInt64, UInt64)?
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.sample() }
        timer?.tolerance = 0.5
    }

    private func sample() {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        if kr == KERN_SUCCESS {
            let t = info.cpu_ticks
            let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
            let total = busy + UInt64(t.2)
            if let (pb, pt) = prev, total > pt { cpu = Double(busy - pb) / Double(total - pt) }
            prev = (busy, total)
        }

        var vm = vm_statistics64()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr2 = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vmCount) }
        }
        if kr2 == KERN_SUCCESS {
            let page = UInt64(getpagesize())
            let used = (UInt64(vm.active_count) + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * page
            memory = Double(used) / Double(ProcessInfo.processInfo.physicalMemory)
        }
    }
}
