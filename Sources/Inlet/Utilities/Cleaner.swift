import AppKit
import SwiftUI

final class Cleaner: ObservableObject {
    static let shared = Cleaner()

    struct Target: Identifiable {
        let id: String
        let title: String
        let detail: String
        var bytes: Int64 = 0
        var selected: Bool
        let paths: () -> [URL]
        var command: [String]? = nil
    }

    @Published var targets: [Target] = []
    @Published private(set) var scanning = false
    @Published private(set) var cleaning = false
    @Published private(set) var freeBytes: Int64 = 0
    @Published var lastResult: String?

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var panel: NSPanel?

    init() {
        refreshFree()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refreshFree() }
    }

    func refreshFree() {
        let v = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        freeBytes = v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    private func makeTargets() -> [Target] {
        let dev = home.appendingPathComponent("Library/Developer")
        let caches = home.appendingPathComponent("Library/Caches")
        func kids(_ dir: URL, except keep: Set<String> = []) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { !keep.contains($0.lastPathComponent) && !$0.lastPathComponent.hasPrefix(".") }
        }
        return [
            Target(id: "derived", title: "Xcode DerivedData", detail: "Build products and indexes. Xcode rebuilds them; the next build is slower.",
                   selected: true, paths: { kids(dev.appendingPathComponent("Xcode/DerivedData")) }),
            Target(id: "sims", title: "Unavailable simulators", detail: "Simulators for runtimes that are no longer installed (simctl delete unavailable).",
                   selected: true, paths: { [] }, command: ["/usr/bin/xcrun", "simctl", "delete", "unavailable"]),
            Target(id: "simcaches", title: "Simulator caches", detail: "CoreSimulator caches and logs.",
                   selected: true, paths: { kids(dev.appendingPathComponent("CoreSimulator/Caches")) + [self.home.appendingPathComponent("Library/Logs/CoreSimulator")] }),
            Target(id: "devicesupport", title: "Old device support", detail: "iOS / watchOS DeviceSupport except the newest version of each.",
                   selected: true, paths: {
                       ["iOS DeviceSupport", "watchOS DeviceSupport", "tvOS DeviceSupport", "visionOS DeviceSupport"].flatMap { name -> [URL] in
                           let all = kids(dev.appendingPathComponent("Xcode/\(name)")).sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
                           return Array(all.dropLast())
                       }
                   }),
            Target(id: "previews", title: "SwiftUI previews", detail: "Xcode preview simulators' data.",
                   selected: true, paths: { kids(dev.appendingPathComponent("Xcode/UserData/Previews")) }),
            Target(id: "spm", title: "Swift Package caches", detail: "Downloaded package checkouts; refetched when needed.",
                   selected: true, paths: { [caches.appendingPathComponent("org.swift.swiftpm"), caches.appendingPathComponent("com.apple.dt.Xcode")] }),
            Target(id: "brew", title: "Homebrew downloads", detail: "Old bottles and downloads (brew cleanup -s).",
                   selected: true, paths: { [caches.appendingPathComponent("Homebrew")] }, command: ["/opt/homebrew/bin/brew", "cleanup", "-s", "--prune=all"]),
            Target(id: "npm", title: "npm cache", detail: "~/.npm/_cacache.",
                   selected: false, paths: { [self.home.appendingPathComponent(".npm/_cacache")] }),
            Target(id: "archives", title: "Xcode archives older than 60 days", detail: "Keep these if you might need old dSYMs.",
                   selected: false, paths: {
                       kids(dev.appendingPathComponent("Xcode/Archives")).flatMap { kids($0) }.filter {
                           ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()) < Date().addingTimeInterval(-60 * 86400)
                       }
                   }),
        ]
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        lastResult = nil
        var t = makeTargets()
        let previous = Dictionary(targets.map { ($0.id, $0.selected) }, uniquingKeysWith: { a, _ in a })
        for i in t.indices { if let s = previous[t[i].id] { t[i].selected = s } }
        targets = t
        DispatchQueue.global(qos: .utility).async {
            var sized = t
            for i in sized.indices { sized[i].bytes = sized[i].paths().reduce(0) { $0 + Self.size(of: $1) } }
            DispatchQueue.main.async {
                self.targets = sized
                self.scanning = false
            }
        }
    }

    var selectedBytes: Int64 { targets.filter(\.selected).reduce(0) { $0 + $1.bytes } }

    func clean() {
        guard !cleaning else { return }
        cleaning = true
        let chosen = targets.filter(\.selected)
        let before = freeBytes
        DispatchQueue.global(qos: .utility).async {
            for t in chosen {
                if let cmd = t.command, FileManager.default.isExecutableFile(atPath: cmd[0]) {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: cmd[0])
                    p.arguments = Array(cmd.dropFirst())
                    p.standardOutput = FileHandle.nullDevice
                    p.standardError = FileHandle.nullDevice
                    try? p.run()
                    p.waitUntilExit()
                }
                for url in t.paths() { try? FileManager.default.removeItem(at: url) }
            }
            DispatchQueue.main.async {
                self.cleaning = false
                self.refreshFree()
                let freed = max(0, self.freeBytes - before)
                let msg = "Freed \(Self.format(freed)) · \(Self.format(self.freeBytes)) free"
                self.lastResult = msg
                ActivityStore.shared.upsert(Activity(id: "clean", title: "Cleaned up", subtitle: msg, icon: "sparkles",
                                                     tint: "mint", state: .success, source: "Inlet", ttl: 10))
                self.scan()
            }
        }
    }

    static func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        var total: Int64 = 0
        if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey], options: [], errorHandler: { _, _ in true }) {
            for case let f as URL in e {
                total += Int64((try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
            }
        }
        return total
    }

    static func short(_ b: Int64) -> String {
        let gb = Double(b) / 1_000_000_000
        return gb >= 1000 ? String(format: "%.1f TB", gb / 1000) : String(format: "%.0f GB", gb)
    }

    static func format(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    func show() {
        scan()
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 520), styleMask: [.titled, .closable, .fullSizeContentView],
                            backing: .buffered, defer: false)
            p.title = "Clean Up"
            p.titlebarAppearsTransparent = true
            p.isReleasedWhenClosed = false
            p.level = .floating
            p.contentView = NSHostingView(rootView: CleanerView(cleaner: self))
            p.center()
            panel = p
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }
}

struct CleanerView: View {
    @ObservedObject var cleaner: Cleaner

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Clean Up").font(.title2.bold())
                Spacer()
                Text("\(Cleaner.format(cleaner.freeBytes)) free").foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach($cleaner.targets) { $t in
                        Toggle(isOn: $t.selected) {
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.title)
                                    Text(t.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                Text(cleaner.scanning && t.bytes == 0 ? "…" : Cleaner.format(t.bytes)).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(.vertical, 4)
                        Divider()
                    }
                }
            }
            if let r = cleaner.lastResult { Text(r).font(.callout).foregroundStyle(.green) }
            HStack {
                Text("Deleted permanently; all of it is rebuilt or redownloaded when needed. Quit Xcode first for DerivedData.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(cleaner.cleaning ? "Cleaning…" : "Clean \(Cleaner.format(cleaner.selectedBytes))") { cleaner.clean() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(cleaner.cleaning || cleaner.scanning || cleaner.selectedBytes == 0)
            }
        }
        .padding(20)
        .frame(width: 460, height: 520)
    }
}
