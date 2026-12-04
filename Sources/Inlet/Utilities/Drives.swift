import AppKit

final class Drives: ObservableObject {
    static let shared = Drives()

    struct Volume: Identifiable, Equatable {
        var id: String { name }
        let name: String
        let url: URL?
        let total: Int64
        let free: Int64
        let ejectable: Bool
        let internalDisk: Bool
        let isRoot: Bool
        let network: Bool
        var mounted: Bool { url != nil }
        var used: Double { total > 0 ? Double(total - free) / Double(total) : 0 }
        var low: Bool { mounted && total > 0 && (free < 15_000_000_000 || Double(free) / Double(total) < 0.08) }
        var icon: NSImage? { url.map { NSWorkspace.shared.icon(forFile: $0.path) } }
    }

    @Published private(set) var volumes: [Volume] = []
    @Published private(set) var ejecting: Set<String> = []
    @Published var pinned: [String] = UserDefaults.standard.stringArray(forKey: "drives.pinned") ?? [] {
        didSet { UserDefaults.standard.set(pinned, forKey: "drives.pinned"); refresh() }
    }

    private var timer: Timer?
    private var warnedLow: [String: Date] = [:]
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] n in
            self?.refresh()
            if let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { self?.announce(mounted: url) }
        }
        nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] n in
            let name = (n.userInfo?[NSWorkspace.localizedVolumeNameUserInfoKey] as? String)
                ?? (n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.lastPathComponent ?? "Drive"
            self?.refresh()
            ActivityStore.shared.upsert(Activity(id: "drive-\(name)", title: "\(name) ejected", subtitle: "Safe to unplug",
                                                 icon: "eject.fill", tint: "gray", state: .info, source: "Drives", ttl: 5))
        }
        nc.addObserver(forName: NSWorkspace.didRenameVolumeNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 10
        refresh()
    }

    private static let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                                 .volumeAvailableCapacityKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey,
                                                 .volumeIsBrowsableKey, .volumeIsRootFileSystemKey, .volumeIsLocalKey]

    func refresh() {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Self.keys, options: [.skipHiddenVolumes]) ?? []
        var list: [Volume] = []
        for url in urls {
            guard let v = try? url.resourceValues(forKeys: Set(Self.keys)), v.volumeIsBrowsable != false else { continue }
            let path = url.path
            if path.hasPrefix("/System/Volumes") || path.contains("CoreSimulator") || path.hasPrefix("/Library/Developer") { continue }
            let isRoot = v.volumeIsRootFileSystem ?? (path == "/")
            let free = v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0)
            list.append(Volume(name: v.volumeLocalizedName ?? url.lastPathComponent, url: url, total: Int64(v.volumeTotalCapacity ?? 0),
                               free: free, ejectable: !isRoot && ((v.volumeIsEjectable ?? false) || (v.volumeIsRemovable ?? false) || v.volumeIsLocal == false || v.volumeIsInternal == false),
                               internalDisk: v.volumeIsInternal ?? false, isRoot: isRoot, network: v.volumeIsLocal == false))
        }
        list.sort { a, b in a.isRoot != b.isRoot ? a.isRoot : a.name.localizedStandardCompare(b.name) == .orderedAscending }
        for name in pinned where !list.contains(where: { $0.name == name }) {
            list.append(Volume(name: name, url: nil, total: 0, free: 0, ejectable: false, internalDisk: false, isRoot: false, network: false))
        }
        if list != volumes { volumes = list }
        checkLow()
    }

    private func announce(mounted url: URL) {
        guard let vol = volumes.first(where: { $0.url?.standardizedFileURL == url.standardizedFileURL }) else { return }
        ActivityStore.shared.upsert(Activity(id: "drive-\(vol.name)", title: "\(vol.name) connected",
                                             subtitle: "\(Cleaner.format(vol.free)) free of \(Cleaner.format(vol.total))",
                                             icon: vol.network ? "server.rack" : "externaldrive.fill", tint: "blue", state: .info,
                                             source: "Drives", url: url.absoluteString, ttl: 6))
    }

    private func checkLow() {
        for v in volumes where v.low {
            if let last = warnedLow[v.name], Date().timeIntervalSince(last) < 6 * 3600 { continue }
            warnedLow[v.name] = Date()
            ActivityStore.shared.upsert(Activity(id: "drive-low-\(v.name)", title: "\(v.name) is almost full",
                                                 subtitle: "\(Cleaner.format(v.free)) left", icon: "externaldrive.badge.exclamationmark",
                                                 tint: "red", state: .failure, source: "Drives", ttl: 20))
        }
    }

    func eject(_ v: Volume) {
        guard let url = v.url, v.ejectable, !ejecting.contains(v.name) else { return }
        ejecting.insert(v.name)
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String?
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: url) } catch { failure = error.localizedDescription }
            DispatchQueue.main.async {
                self.ejecting.remove(v.name)
                self.refresh()
                if let failure {
                    ActivityStore.shared.upsert(Activity(id: "drive-\(v.name)", title: "Couldn’t eject \(v.name)", subtitle: failure,
                                                         icon: "eject.fill", tint: "red", state: .failure, source: "Drives", ttl: 10))
                }
            }
        }
    }

    func ejectAll() { volumes.filter { $0.ejectable && $0.mounted }.forEach(eject) }

    func togglePin(_ v: Volume) {
        if pinned.contains(v.name) { pinned.removeAll { $0 == v.name } } else { pinned.append(v.name) }
    }

    var ejectableCount: Int { volumes.filter { $0.ejectable && $0.mounted }.count }
}
