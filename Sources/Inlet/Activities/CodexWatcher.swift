import Foundation

final class CodexWatcher {
    static let shared = CodexWatcher()

    private struct FileState {
        var offset: UInt64 = 0
        var cwd: String?
        var lastUser: String?
        var running = false
        var started: Date?
        var partial = Data()
    }

    private var stream: FSEventStreamRef?
    private var files: [String: FileState] = [:]
    private let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions").path
    private var staleTimer: Timer?

    func setEnabled(_ on: Bool) { on ? start() : stop() }

    private func start() {
        guard stream == nil, FileManager.default.fileExists(atPath: root) else { return }
        for path in recentFiles(within: 1800) { read(path, announce: false) }
        for (path, st) in files where st.running { post(path, st, running: true, message: nil) }

        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, paths, _, _ in
            let me = Unmanaged<CodexWatcher>.fromOpaque(info!).takeUnretainedValue()
            for p in (unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []) where p.hasSuffix(".jsonl") { me.read(p, announce: true) }
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
        staleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.expireStale() }
    }

    private func stop() {
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) }
        stream = nil
        staleTimer?.invalidate(); staleTimer = nil
    }

    private func recentFiles(within seconds: TimeInterval) -> [String] {
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        let cutoff = Date().addingTimeInterval(-seconds)
        return e.compactMap { $0 as? URL }.filter {
            $0.pathExtension == "jsonl" && ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > cutoff
        }.map(\.path)
    }

    private func read(_ path: String, announce: Bool) {
        guard let h = FileHandle(forReadingAtPath: path) else { return }
        defer { try? h.close() }
        var st = files[path] ?? FileState()
        let size = (try? h.seekToEnd()) ?? 0
        if size < st.offset { st = FileState() }
        try? h.seek(toOffset: st.offset)
        var data = st.partial
        data.append(h.readDataToEndOfFile())
        st.offset = size
        if let lastNL = data.lastIndex(of: 0x0a) {
            st.partial = Data(data[data.index(after: lastNL)...])
            data = Data(data[..<lastNL])
        } else {
            st.partial = data
            files[path] = st
            return
        }
        for line in data.split(separator: 0x0a) {
            guard let j = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            let type = j["type"] as? String
            let p = j["payload"] as? [String: Any] ?? [:]
            switch (type, p["type"] as? String) {
            case ("session_meta", _), ("turn_context", _):
                if let cwd = p["cwd"] as? String { st.cwd = cwd }
            case ("response_item", "message") where (p["role"] as? String) == "user":
                if let content = p["content"] as? [[String: Any]],
                   let text = content.compactMap({ $0["text"] as? String }).last(where: { !$0.hasPrefix("<") }) {
                    st.lastUser = text
                }
            case ("event_msg", "task_started"):
                st.running = true
                st.started = Date()
                if announce { post(path, st, running: true, message: nil) }
            case ("event_msg", "task_complete"):
                let was = st.running
                st.running = false
                if announce && was { post(path, st, running: false, message: p["last_agent_message"] as? String) }
            case ("event_msg", let t?) where t.hasSuffix("approval_request"):
                if announce { post(path, st, waiting: true) }
            default: break
            }
        }
        files[path] = st
    }

    private func id(_ path: String) -> String {
        "codex-" + String(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent.suffix(12))
    }

    private static func clip(_ s: String?, _ n: Int) -> String? {
        guard let s else { return nil }
        let flat = s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        return flat.count > n ? String(flat.prefix(n)) + "…" : flat
    }

    private func post(_ path: String, _ st: FileState, running: Bool = false, message: String? = nil, waiting: Bool = false) {
        let project = st.cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Codex"
        let a: Activity
        if waiting {
            a = Activity(id: id(path), title: "Codex needs approval · \(project)", subtitle: Self.clip(st.lastUser, 90),
                         icon: "hand.raised.fill", tint: "teal", state: .waiting, source: "Codex")
        } else if running {
            a = Activity(id: id(path), title: "Codex is working · \(project)", subtitle: Self.clip(st.lastUser, 90),
                         icon: "sparkles", tint: "teal", state: .running, source: "Codex")
        } else {
            let mins = st.started.map { Int(Date().timeIntervalSince($0) / 60) }
            let title = "Codex finished · \(project)" + (mins.map { $0 > 0 ? " · \($0)m" : "" } ?? "")
            a = Activity(id: id(path), title: title, subtitle: Self.clip(message, 110), icon: "sparkles",
                         tint: "teal", state: .success, source: "Codex", ttl: 30)
        }
        DispatchQueue.main.async { ActivityStore.shared.upsert(a) }
    }

    private func expireStale() {
        for (path, st) in files where st.running {
            let mod = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
            if Date().timeIntervalSince(mod) > 1200 {
                files[path]?.running = false
                ActivityStore.shared.remove(id: id(path))
            }
        }
    }
}
