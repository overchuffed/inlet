import AppKit
import EventKit

final class XcodeWatcher {
    static let shared = XcodeWatcher()
    private var stream: FSEventStreamRef?
    private var seen = Set<String>()
    private var building: String?
    private var lastFinish = Date.distantPast
    private var staleWork: DispatchWorkItem?
    private let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Developer/Xcode/DerivedData").path

    func setEnabled(_ on: Bool) { on ? start() : stop() }

    private func start() {
        guard stream == nil, FileManager.default.fileExists(atPath: root) else { return }
        if let projects = try? FileManager.default.contentsOfDirectory(atPath: root) {
            for p in projects { seen.formUnion(Self.logs(at: "\(root)/\(p)/Logs/Build/LogStoreManifest.plist").keys) }
        }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, paths, _, _ in
            let me = Unmanaged<XcodeWatcher>.fromOpaque(info!).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            me.handle(list)
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    private func stop() {
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) }
        stream = nil
    }

    private static func logs(at path: String) -> [String: [String: Any]] {
        guard let d = NSDictionary(contentsOfFile: path) as? [String: Any] else { return [:] }
        return d["logs"] as? [String: [String: Any]] ?? [:]
    }

    private static func projectName(_ path: String) -> String? {
        guard let r = path.range(of: "/DerivedData/") else { return nil }
        let folder = path[r.upperBound...].split(separator: "/").first.map(String.init) ?? ""
        return folder.split(separator: "-").dropLast().joined(separator: "-")
    }

    private func handle(_ paths: [String]) {
        for path in paths where path.hasSuffix("/Logs/Build/LogStoreManifest.plist") { finished(path) }
        if building == nil, Date().timeIntervalSince(lastFinish) > 4,
           let p = paths.first(where: { $0.contains("/Build/Intermediates.noindex/") && !$0.contains("/Previews/") && !$0.contains("Index.noindex") }),
           let name = Self.projectName(p) {
            building = name
            ActivityStore.shared.upsert(Activity(id: "xcode-build", title: "Building \(name)", subtitle: "Xcode",
                                                 icon: "hammer.fill", tint: "blue", state: .running, source: "Xcode"))
            staleWork?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.building = nil; ActivityStore.shared.remove(id: "xcode-build") }
            staleWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 900, execute: w)
        }
    }

    private func finished(_ manifest: String) {
        for (key, log) in Self.logs(at: manifest) where !seen.contains(key) {
            seen.insert(key)
            let stop = (log["timeStoppedRecording"] as? NSNumber)?.doubleValue ?? 0
            let start = (log["timeStartedRecording"] as? NSNumber)?.doubleValue ?? stop
            guard Date().timeIntervalSinceReferenceDate - stop < 300 else { continue }
            let obs = log["primaryObservable"] as? [String: Any] ?? [:]
            let status = obs["highLevelStatus"] as? String ?? "S"
            let errors = (obs["totalNumberOfErrors"] as? NSNumber)?.intValue ?? 0
            let warnings = (obs["totalNumberOfWarnings"] as? NSNumber)?.intValue ?? 0
            let title = (log["title"] as? String) ?? "Build"
            let scheme = (log["schemeIdentifier-schemeName"] as? String) ?? Self.projectName(manifest) ?? "Xcode"
            let failed = status == "E" || errors > 0
            var parts = [scheme, CLI.duration(stop - start)]
            if errors > 0 { parts.append("\(errors) error\(errors == 1 ? "" : "s")") }
            if warnings > 0 { parts.append("\(warnings) warning\(warnings == 1 ? "" : "s")") }
            let verb = title.split(separator: " ").first.map(String.init) ?? "Build"
            ActivityStore.shared.upsert(Activity(id: "xcode-build", title: failed ? "\(verb) failed" : "\(verb) succeeded",
                                                 subtitle: parts.joined(separator: " · "), icon: "hammer.fill",
                                                 tint: failed ? "red" : "green", state: failed ? .failure : .success,
                                                 source: "Xcode", ttl: 15))
            building = nil
            lastFinish = Date()
            staleWork?.cancel()
        }
    }
}

final class DownloadsWatcher {
    static let shared = DownloadsWatcher()
    private var source: DispatchSourceFileSystemObject?
    private var known = Set<String>()
    private let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]

    func setEnabled(_ on: Bool) {
        if on, source == nil { start() } else if !on { source?.cancel(); source = nil }
    }

    private func list() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []) }

    private func start() {
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        known = list()
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        s.setEventHandler { [weak self] in self?.scan() }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    private func scan() {
        let now = list()
        let added = now.subtracting(known)
        known = now
        let partial = ["download", "crdownload", "part", "partial", "tmp"]
        for name in added where !name.hasPrefix(".") && !partial.contains((name as NSString).pathExtension.lowercased()) {
            let url = dir.appendingPathComponent(name)
            ActivityStore.shared.upsert(Activity(id: "download-\(name)", title: "Downloaded", subtitle: name,
                                                 icon: "arrow.down.circle.fill", tint: "green", state: .success,
                                                 source: "Downloads", url: url.absoluteString, ttl: 10))
        }
    }
}

final class CalendarWatcher: ObservableObject {
    static let shared = CalendarWatcher()

    struct Meeting: Equatable {
        var title: String
        var start: Date
        var end: Date
        var joinURL: URL?
        var color: NSColor?
    }

    @Published private(set) var next: Meeting?
    @Published private(set) var now = Date()
    private let store = EKEventStore()
    private var timer: Timer?

    var soon: Meeting? {
        guard let n = next else { return nil }
        let mins = n.start.timeIntervalSince(now) / 60
        return mins <= 10 && n.end > now ? n : nil
    }

    func setEnabled(_ on: Bool) {
        if on, timer == nil {
            store.requestFullAccessToEvents { [weak self] granted, _ in
                DispatchQueue.main.async {
                    guard granted, let self, self.timer == nil else { return }
                    self.timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
                    self.refresh()
                }
            }
        } else if !on {
            timer?.invalidate(); timer = nil; next = nil
        }
    }

    private func refresh() {
        now = Date()
        let pred = store.predicateForEvents(withStart: now.addingTimeInterval(-3600), end: now.addingTimeInterval(12 * 3600), calendars: nil)
        let e = store.events(matching: pred)
            .filter { !$0.isAllDay && $0.endDate > now && $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
            .first { $0.startDate > now.addingTimeInterval(-5 * 60) }
        next = e.map { Meeting(title: $0.title ?? "Event", start: $0.startDate, end: $0.endDate,
                               joinURL: Self.joinURL($0), color: $0.calendar.map { NSColor(cgColor: $0.cgColor) ?? .systemBlue }) }
    }

    private static func joinURL(_ e: EKEvent) -> URL? {
        let text = [e.url?.absoluteString, e.location, e.notes].compactMap { $0 }.joined(separator: " ")
        guard let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return e.url }
        let urls = det.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url)
        let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "webex.com", "around.co", "whereby.com", "facetime.apple.com"]
        return urls.first { u in hosts.contains { u.host?.contains($0) == true } } ?? e.url
    }
}
