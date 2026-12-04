import AppKit
import Combine

final class NowPlaying: ObservableObject {
    static let shared = NowPlaying()

    struct Session: Identifiable, Equatable {
        var id: String { bundle }
        let bundle: String
        var pid: pid_t = 0
        var title = ""
        var artist = ""
        var album = ""
        var playing = false
        var artwork: NSImage?
        var artURL: URL?
        var duration: Double = 0
        var elapsed: Double = 0
        var elapsedDate = Date()
        var rate: Double = 1
        var updated = Date()
        let icon: NSImage?
        let name: String

        func elapsed(at date: Date) -> Double {
            let e = elapsed + date.timeIntervalSince(elapsedDate) * (playing ? max(rate, 0) : 0)
            return duration > 0 ? min(e, duration) : e
        }

        static func == (a: Session, b: Session) -> Bool {
            a.bundle == b.bundle && a.title == b.title && a.artist == b.artist && a.playing == b.playing
                && a.artwork === b.artwork && a.elapsed == b.elapsed && a.duration == b.duration
        }
    }

    @Published private(set) var sessions: [Session] = []
    @Published private(set) var selectedBundle: String?
    private var pinned = false
    private var activeBundle: String?

    private var bridge: Process?
    private var bridgeIn: FileHandle?
    private var buffer = Data()
    private var restarts = 0
    private var perApp = false
    private var usingFallback = false
    private let scriptQueue = DispatchQueue(label: "inlet.applescript")
    private var pruneTimer: Timer?
    private var bag = Set<AnyCancellable>()

    init() {
        startBridge()
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.prune() }
        BrowserBridge.shared.$tabs.receive(on: RunLoop.main).sink { [weak self] _ in self?.adoptBridgeArt() }.store(in: &bag)
    }

    var current: Session? { sessions.first { $0.bundle == selectedBundle } ?? sessions.first }
    var title: String { current?.title ?? "" }
    var artist: String { current?.artist ?? "" }
    var playing: Bool { current?.playing ?? false }
    var artwork: NSImage? { current?.artwork }
    var sourceIcon: NSImage? { current?.icon }
    var sourceName: String { current?.name ?? "" }
    var duration: Double { current?.duration ?? 0 }
    var hasTrack: Bool { !title.isEmpty }
    var anyPlaying: Bool { sessions.contains { $0.playing } }
    var tint: NSColor { (current?.artwork ?? current?.icon)?.averageColor?.brightened ?? .white }
    func elapsed(at date: Date = Date()) -> Double { current?.elapsed(at: date) ?? 0 }

    func select(_ bundle: String) {
        selectedBundle = bundle
        pinned = true
    }

    private func startBridge() {
        guard let res = Bundle.main.resourceURL,
              FileManager.default.fileExists(atPath: res.appendingPathComponent("MediaRemoteBridge.dylib").path) else {
            startFallback(); return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [res.appendingPathComponent("MediaRemoteBridge.pl").path, res.appendingPathComponent("MediaRemoteBridge.dylib").path]
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardInput = inp
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            DispatchQueue.main.async { self?.consume(d) }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self, self.bridge === proc else { return }
                self.bridge = nil
                self.restarts += 1
                if self.restarts <= 3 { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.startBridge() } }
                else { self.startFallback() }
            }
        }
        do {
            try p.run()
            bridge = p
            bridgeIn = inp.fileHandleForWriting
        } catch {
            startFallback()
        }
    }

    func stopBridge() {
        let b = bridge
        bridge = nil
        b?.terminate()
    }

    private func consume(_ d: Data) {
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0a) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let j = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let caps = j["caps"] as? [String: Any] { perApp = (caps["perApp"] as? Bool) ?? false; continue }
            if j["ack"] != nil { continue }
            apply(j)
        }
    }

    private func apply(_ j: [String: Any]) {
        restarts = 0
        guard let bundle = j["bundle"] as? String, !bundle.isEmpty else {
            if let a = activeBundle { update(a) { $0.playing = false } }
            return
        }
        let title = j["title"] as? String ?? ""
        let previousActive = activeBundle
        activeBundle = bundle

        var s = sessions.first { $0.bundle == bundle } ?? Self.newSession(bundle)
        let trackChanged = s.title != title || s.artist != (j["artist"] as? String ?? "")
        s.pid = (j["pid"] as? NSNumber)?.int32Value ?? s.pid
        s.title = title
        s.artist = j["artist"] as? String ?? ""
        s.album = j["album"] as? String ?? ""
        s.playing = ((j["playing"] as? NSNumber)?.boolValue ?? false) && !title.isEmpty
        s.duration = (j["duration"] as? NSNumber)?.doubleValue ?? 0
        s.rate = (j["rate"] as? NSNumber)?.doubleValue ?? 1
        s.elapsed = (j["elapsed"] as? NSNumber)?.doubleValue ?? 0
        s.elapsedDate = (j["timestamp"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } ?? Date()
        s.updated = Date()
        if trackChanged { s.artURL = nil; if j["artwork"] == nil { s.artwork = nil } }
        if let b64 = j["artwork"] as? String {
            s.artwork = b64.isEmpty ? nil : Data(base64Encoded: b64).flatMap(NSImage.init(data:))
        }

        sessions.removeAll { $0.bundle == bundle }
        if !title.isEmpty { sessions.insert(s, at: 0) }

        let sel = sessions.first { $0.bundle == selectedBundle }
        if pinned, sel?.playing != true { pinned = false }
        if sel == nil || (s.playing && !(pinned && selectedBundle != bundle)) { selectedBundle = bundle }
        _ = previousActive
        if s.artwork == nil, !title.isEmpty, AppSettings.shared.artworkLookup { lookupArtwork(for: s) }
    }

    private static func newSession(_ bundle: String) -> Session {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
        return Session(bundle: bundle, icon: url.map { NSWorkspace.shared.icon(forFile: $0.path) },
                       name: url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundle)
    }

    fileprivate func setArtURL(_ bundle: String, _ url: URL) { update(bundle) { $0.artURL = url } }
    fileprivate func setArt(_ bundle: String, title: String, _ img: NSImage) { update(bundle) { if $0.title == title { $0.artwork = img } } }

    private func update(_ bundle: String, _ f: (inout Session) -> Void) {
        guard let i = sessions.firstIndex(where: { $0.bundle == bundle }) else { return }
        f(&sessions[i])
    }

    private func prune() {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let before = sessions.count
        sessions.removeAll { !running.contains($0.bundle) || (!$0.playing && Date().timeIntervalSince($0.updated) > 1800) }
        if sessions.count != before, let sel = selectedBundle, !sessions.contains(where: { $0.bundle == sel }) {
            selectedBundle = sessions.first?.bundle
            pinned = false
        }
    }

    private func send(_ verb: String) {
        guard let target = current else { return }
        if let h = bridgeIn, bridge != nil {
            let line = (target.bundle == activeBundle || !perApp) ? verb : "app \(target.bundle) \(verb)"
            h.write(Data((line + "\n").utf8))
            if verb == "toggle" {
                update(target.bundle) { s in
                    s.elapsed = s.elapsed(at: Date()); s.elapsedDate = Date(); s.playing.toggle(); s.updated = Date()
                }
            }
        } else {
            let verbs = ["toggle": "playpause", "next": "next track", "previous": "previous track"]
            let app = target.bundle == "com.spotify.client" ? "Spotify" : "Music"
            if let v = verbs[verb] { scriptQueue.async { _ = Self.script("tell application \"\(app)\" to \(v)") } }
        }
    }

    func playPause() { send("toggle") }
    func next() { send("next") }
    func previous() { send("previous") }

    func openPlayer() {
        if let b = current?.bundle, let app = NSRunningApplication.runningApplications(withBundleIdentifier: b).first {
            app.activate()
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music") {
            NSWorkspace.shared.open(url)
        }
    }

    private var artCache: [String: NSImage] = [:]
    private var artPending = Set<String>()

    private func lookupArtwork(for s: Session) {
        let key = "\(s.artist)|\(s.title)".lowercased()
        let bundle = s.bundle
        let apply: (NSImage) -> Void = { [weak self] img in
            self?.update(bundle) { if $0.artURL == nil, "\($0.artist)|\($0.title)".lowercased() == key { $0.artwork = img } }
        }
        if let img = artCache[key] { apply(img); return }
        guard !artPending.contains(key) else { return }
        artPending.insert(key)
        let cleanTitle = s.title.replacingOccurrences(of: #"\s*[\(\[].*?[\)\]]"#, with: "", options: .regularExpression)
        let cleanArtist = s.artist.replacingOccurrences(of: " - Topic", with: "")
        let album = s.album
        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [.init(name: "term", value: "\(cleanArtist) \(cleanTitle)"), .init(name: "entity", value: "song"), .init(name: "limit", value: "5")]
        URLSession.shared.dataTask(with: comps.url!) { [weak self] data, _, _ in
            let results = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["results"] as? [[String: Any]] ?? []
            let best = results.first { ($0["collectionName"] as? String)?.caseInsensitiveCompare(album) == .orderedSame } ?? results.first
            guard let small = best?["artworkUrl100"] as? String,
                  let url = URL(string: small.replacingOccurrences(of: "100x100bb", with: "600x600bb")) else {
                DispatchQueue.main.async { self?.artPending.remove(key) }
                return
            }
            URLSession.shared.dataTask(with: url) { data, _, _ in
                DispatchQueue.main.async {
                    self?.artPending.remove(key)
                    guard let data, let img = NSImage(data: data) else { return }
                    self?.artCache[key] = img
                    apply(img)
                }
            }.resume()
        }.resume()
    }

    private func startFallback() {
        guard !usingFallback else { return }
        usingFallback = true
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: Notification.Name("com.apple.Music.playerInfo"), object: nil, queue: .main) { [weak self] n in
            self?.fallbackUpdate(n.userInfo, bundle: "com.apple.Music")
        }
        dnc.addObserver(forName: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main) { [weak self] n in
            self?.fallbackUpdate(n.userInfo, bundle: "com.spotify.client")
        }
    }

    private func fallbackUpdate(_ info: [AnyHashable: Any]?, bundle: String) {
        guard let info else { return }
        let state = info["Player State"] as? String ?? ""
        var j: [String: Any] = ["bundle": bundle, "playing": state == "Playing"]
        if state != "Stopped" {
            j["title"] = info["Name"] as? String ?? ""
            j["artist"] = info["Artist"] as? String ?? ""
            j["album"] = info["Album"] as? String ?? ""
            if let ms = info["Total Time"] as? Double { j["duration"] = ms / 1000 }
            if let pos = info["Playback Position"] as? Double { j["elapsed"] = pos }
        }
        apply(j)
    }

    private static func script(_ src: String) -> NSAppleEventDescriptor? {
        var err: NSDictionary?
        return NSAppleScript(source: src)?.executeAndReturnError(&err)
    }
}

extension NowPlaying {
    fileprivate func adoptBridgeArt() {
        for s in sessions where !s.title.isEmpty {
            guard let tab = BrowserBridge.shared.tab(forBundle: s.bundle, title: s.title),
                  tab.title.lowercased() == s.title.lowercased(), let url = tab.art, url != s.artURL else { continue }
            let bundle = s.bundle, title = s.title
            setArtURL(bundle, url)
            URLSession.shared.dataTask(with: url) { [weak self] d, _, _ in
                guard let d, let img = NSImage(data: d) else { return }
                DispatchQueue.main.async { self?.setArt(bundle, title: title, img) }
            }.resume()
        }
    }
}
