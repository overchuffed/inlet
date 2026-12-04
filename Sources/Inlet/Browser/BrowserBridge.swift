import AppKit
import Network

final class BrowserBridge: ObservableObject {
    static let shared = BrowserBridge()
    static let port: UInt16 = 7789

    struct QueueItem: Identifiable, Equatable {
        var id: String { "\(index)-\(videoId)" }
        let index: Int
        let videoId: String
        let title: String
        let artist: String
        let duration: String
        let thumb: URL?
        let selected: Bool
    }

    struct VideoBox: Equatable {
        var x, y, w, h, screenX, screenY: Double
        var hidden: Bool
        var videoWidth, videoHeight: Double
        var screenRect: CGRect { CGRect(x: screenX + x, y: screenY + y, width: w, height: h) }
    }

    struct TabState: Identifiable, Equatable {
        var id: Int { tabId }
        let tabId: Int
        let browser: String
        var site: String
        var title: String
        var artist: String
        var art: URL?
        var playing: Bool
        var time: Double
        var duration: Double
        var liked: Bool?
        var queue: [QueueItem]
        var queueCurrent: Int
        var video: VideoBox?
        var tabActive: Bool
        var updated: Date

        var bundleID: String { browser == "firefox" ? "org.mozilla.firefox" : "com.google.Chrome" }
    }

    @Published private(set) var tabs: [Int: TabState] = [:]
    @Published private(set) var connectedBrowsers: Set<String> = []

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: (conn: NWConnection, browser: String?)] = [:]
    private let token = ActivityServer.loadOrCreateToken()

    func tab(forBundle bundle: String?, title: String) -> TabState? {
        let candidates = tabs.values.filter { bundle == nil || $0.bundleID == bundle }
        let t = title.lowercased()
        return candidates.first { !t.isEmpty && $0.title.lowercased() == t }
            ?? candidates.filter(\.playing).max { $0.updated < $1.updated }
            ?? candidates.max { $0.updated < $1.updated }
    }

    var anyVideoTab: TabState? {
        tabs.values.filter { $0.video != nil }.max { a, b in (a.playing ? 1 : 0, a.updated) < (b.playing ? 1 : 0, b.updated) }
    }

    func command(_ tab: TabState, _ cmd: [String: Any]) {
        sendTo(browser: tab.browser, ["type": "cmd", "tabId": tab.tabId, "cmd": cmd])
    }

    func playQueueItem(_ tab: TabState, _ item: QueueItem) {
        command(tab, ["action": "playQueue", "videoId": item.videoId, "index": item.index])
    }

    func focusTab(_ tab: TabState) {
        sendTo(browser: tab.browser, ["type": "focusTab", "tabId": tab.tabId])
        NSRunningApplication.runningApplications(withBundleIdentifier: tab.bundleID).first?.activate()
    }

    private func sendTo(browser: String, _ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        for (_, c) in connections where c.browser == browser {
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let ctx = NWConnection.ContentContext(identifier: "cmd", metadata: [meta])
            c.conn.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
        }
    }

    func start() {
        guard listener == nil else { return }
        exportExtension()
        let params = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        guard let l = try? NWListener(using: params) else { NSLog("Inlet: browser bridge port busy"); return }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: .main)
        listener = l
    }

    func stop() {
        listener?.cancel(); listener = nil
        connections.values.forEach { $0.conn.cancel() }
        connections.removeAll()
        tabs.removeAll()
        connectedBrowsers.removeAll()
    }

    private func accept(_ c: NWConnection) {
        let key = ObjectIdentifier(c)
        connections[key] = (c, nil)
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.drop(key)
            default: break
            }
        }
        c.start(queue: .main)
        receive(c, key)
    }

    private func drop(_ key: ObjectIdentifier) {
        guard let entry = connections.removeValue(forKey: key) else { return }
        if let b = entry.browser {
            if !connections.values.contains(where: { $0.browser == b }) {
                connectedBrowsers.remove(b)
                tabs = tabs.filter { $0.value.browser != b }
            }
        }
    }

    private func receive(_ c: NWConnection, _ key: ObjectIdentifier) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { self.handle(j, key) }
            if error == nil, self.connections[key] != nil { self.receive(c, key) } else { c.cancel() }
        }
    }

    private func handle(_ j: [String: Any], _ key: ObjectIdentifier) {
        guard let entry = connections[key] else { return }
        let type = j["type"] as? String
        if type == "hello" {
            guard (j["token"] as? String) == token, let b = j["browser"] as? String else { entry.conn.cancel(); return }
            connections[key] = (entry.conn, b)
            connectedBrowsers.insert(b)
            return
        }
        guard let browser = entry.browser else { entry.conn.cancel(); return }
        switch type {
        case "state":
            guard let tabId = (j["tabId"] as? NSNumber)?.intValue, let s = j["state"] as? [String: Any] else { return }
            tabs[tabId] = Self.parse(tabId, browser, s)
        case "gone":
            if let tabId = (j["tabId"] as? NSNumber)?.intValue { tabs[tabId] = nil }
        default: break
        }
    }

    private static func parse(_ tabId: Int, _ browser: String, _ s: [String: Any]) -> TabState {
        let q = s["queue"] as? [String: Any]
        let items = (q?["items"] as? [[String: Any]] ?? []).map {
            QueueItem(index: ($0["index"] as? NSNumber)?.intValue ?? 0, videoId: $0["videoId"] as? String ?? "",
                      title: $0["title"] as? String ?? "", artist: $0["artist"] as? String ?? "",
                      duration: $0["duration"] as? String ?? "", thumb: ($0["thumb"] as? String).flatMap(URL.init(string:)),
                      selected: $0["selected"] as? Bool ?? false)
        }
        var video: VideoBox?
        if let v = s["video"] as? [String: Any] {
            func d(_ k: String) -> Double { (v[k] as? NSNumber)?.doubleValue ?? 0 }
            video = VideoBox(x: d("x"), y: d("y"), w: d("w"), h: d("h"), screenX: d("screenX"), screenY: d("screenY"),
                             hidden: v["hidden"] as? Bool ?? false, videoWidth: d("videoWidth"), videoHeight: d("videoHeight"))
        }
        let art = (s["art"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        return TabState(tabId: tabId, browser: browser, site: s["site"] as? String ?? "youtube",
                        title: s["title"] as? String ?? "", artist: s["artist"] as? String ?? "", art: art,
                        playing: s["playing"] as? Bool ?? false, time: (s["time"] as? NSNumber)?.doubleValue ?? 0,
                        duration: (s["duration"] as? NSNumber)?.doubleValue ?? 0, liked: s["liked"] as? Bool,
                        queue: items, queueCurrent: (q?["current"] as? NSNumber)?.intValue ?? 0, video: video,
                        tabActive: s["tabActive"] as? Bool ?? true, updated: Date())
    }

    static var extensionDir: URL { ActivityServer.supportDir.appendingPathComponent("Extension", isDirectory: true) }

    func exportExtension() {
        guard let src = Bundle.main.resourceURL?.appendingPathComponent("Extension") else { return }
        let fm = FileManager.default
        for browser in ["firefox", "chrome"] {
            let dest = Self.extensionDir.appendingPathComponent(browser)
            try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
            for f in ["page.js", "content.js", "background.js"] {
                let to = dest.appendingPathComponent(f)
                try? fm.removeItem(at: to)
                try? fm.copyItem(at: src.appendingPathComponent(f), to: to)
            }
            let manifest = dest.appendingPathComponent("manifest.json")
            try? fm.removeItem(at: manifest)
            try? fm.copyItem(at: src.appendingPathComponent("manifest.\(browser).json"), to: manifest)
            let config = "const INLET_TOKEN = \"\(token)\";\nconst INLET_BROWSER = \"\(browser)\";\n"
            try? config.write(to: dest.appendingPathComponent("config.js"), atomically: true, encoding: .utf8)
        }
    }
}
