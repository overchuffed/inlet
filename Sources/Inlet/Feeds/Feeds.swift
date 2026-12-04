import Foundation
import Combine

enum FeedKind: String, CaseIterable, Identifiable {
    case github, vercel, simulator
    var id: String { rawValue }
    var label: String {
        switch self {
        case .github: return "GitHub Actions"
        case .vercel: return "Vercel"
        case .simulator: return "iOS Simulator"
        }
    }
}

final class Feeds: ObservableObject {
    static let shared = Feeds()

    @Published private(set) var status: [FeedKind: String] = [:]

    private var started = false
    private var sub: AnyCancellable?
    private lazy var feeds: [FeedKind: PolledFeed] = [
        .github: GitHubFeed(kind: .github),
        .vercel: VercelFeed(kind: .vercel),
        .simulator: SimulatorFeed(kind: .simulator),
    ]

    func start() {
        precondition(Thread.isMainThread)
        started = true
        if sub == nil {
            sub = FeedSettings.shared.objectWillChange
                .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
                .sink { [weak self] in self?.apply() }
        }
        apply()
    }

    func stop() {
        precondition(Thread.isMainThread)
        started = false
        sub = nil
        for f in feeds.values { f.setEnabled(false) }
    }

    func apply() {
        precondition(Thread.isMainThread)
        if !started { start(); return }
        let s = FeedSettings.shared
        feeds[.github]?.setEnabled(s.githubEnabled)
        feeds[.vercel]?.setEnabled(s.vercelEnabled)
        feeds[.simulator]?.setEnabled(s.simulatorEnabled)
    }

    func checkNow(_ kind: FeedKind) {
        feeds[kind]?.checkNow()
    }

    fileprivate func setStatus(_ kind: FeedKind, _ text: String) {
        DispatchQueue.main.async { self.status[kind] = text }
    }
}

enum FeedShell {
    struct Result {
        var status: Int32
        var out: Data
        var err: String
        var timedOut = false
        var ok: Bool { status == 0 && !timedOut }
        var firstError: String {
            err.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }.map { String($0.prefix(160)) } ?? "exit \(status)"
        }
    }

    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    static func find(_ name: String) -> String? {
        var dirs = ["/opt/homebrew/bin", "/usr/local/bin"]
        let nvm = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            dirs += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin" }
        }
        dirs += ["\(home)/.volta/bin", "\(home)/.npm-global/bin", "\(home)/Library/pnpm", "\(home)/.local/bin", "/usr/bin"]
        return dirs.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 40) -> Result {
        precondition(!Thread.isMainThread)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.currentDirectoryURL = FileManager.default.temporaryDirectory
        var env = ProcessInfo.processInfo.environment
        let dir = (exe as NSString).deletingLastPathComponent
        let path = [dir, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        env["PATH"] = path.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ":")
        env["HOME"] = home
        env["NO_COLOR"] = "1"
        env["FORCE_COLOR"] = "0"
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_UPDATE_NOTIFIER"] = "1"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        p.environment = env

        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch {
            return Result(status: -1, out: Data(), err: error.localizedDescription)
        }

        let lock = NSLock()
        var timedOut = false
        let killer = DispatchWorkItem {
            guard p.isRunning else { return }
            lock.lock(); timedOut = true; lock.unlock()
            p.terminate()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)

        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        killer.cancel()
        lock.lock(); let didTime = timedOut; lock.unlock()
        return Result(status: p.terminationStatus, out: outData,
                      err: String(decoding: errData, as: UTF8.self), timedOut: didTime)
    }

    static func json(_ data: Data) -> Any? {
        if let v = try? JSONSerialization.jsonObject(with: data) { return v }
        guard let i = data.firstIndex(where: { $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "[") }) else { return nil }
        return try? JSONSerialization.jsonObject(with: data[i...])
    }
}

class PolledFeed {
    let kind: FeedKind
    let q: DispatchQueue
    private var timer: DispatchSourceTimer?
    private var enabled = false
    var liveIDs = Set<String>()
    private var noticed = Set<String>()
    private var transientFailures = 0

    init(kind: FeedKind) {
        self.kind = kind
        q = DispatchQueue(label: "inlet.feed.\(kind.rawValue)", qos: .utility)
    }

    func poll() -> TimeInterval { 60 }

    func reset() {}

    final func setEnabled(_ on: Bool) {
        q.async { [self] in
            guard on != enabled else { return }
            enabled = on
            if on {
                schedule(after: 1)
            } else {
                timer?.cancel(); timer = nil
                let ids = liveIDs
                liveIDs.removeAll()
                reset()
                DispatchQueue.main.async { for id in ids { ActivityStore.shared.remove(id: id) } }
                Feeds.shared.setStatus(kind, "Off")
            }
        }
    }

    final func checkNow() {
        q.async { [self] in
            let next = poll()
            if enabled { schedule(after: next) }
        }
    }

    private func schedule(after delay: TimeInterval) {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + max(delay, 2), leeway: .seconds(2))
        t.setEventHandler { [weak self] in
            guard let self, self.enabled else { return }
            let next = self.poll()
            if self.enabled { self.schedule(after: next) }
        }
        timer = t
        t.resume()
    }

    final func post(_ a: Activity) {
        if a.isLive { liveIDs.insert(a.id) } else { liveIDs.remove(a.id) }
        DispatchQueue.main.async { ActivityStore.shared.upsert(a) }
    }

    final func remove(_ id: String) {
        liveIDs.remove(id)
        DispatchQueue.main.async { ActivityStore.shared.remove(id: id) }
    }

    final func status(_ text: String) {
        Feeds.shared.setStatus(kind, text)
    }

    final func checked(_ detail: String) {
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
        status("Checked \(time) · \(detail)")
    }

    final func notice(_ key: String, _ title: String, _ subtitle: String, icon: String = "exclamationmark.triangle.fill") {
        status(subtitle)
        guard !noticed.contains(key) else { return }
        noticed.insert(key)
        post(Activity(id: "feed-notice-\(kind.rawValue)", title: title, subtitle: subtitle, icon: icon,
                      tint: "orange", state: .info, source: kind.label, ttl: 20))
    }

    final func transient(_ detail: String) {
        transientFailures += 1
        status("Couldn't check: \(detail)")
        if transientFailures >= 3 { notice("transient", "\(kind.label) isn't responding", detail) }
    }

    final func succeeded() {
        transientFailures = 0
        noticed.removeAll()
    }

    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func date(_ any: Any?) -> Date? {
        if let n = any as? NSNumber { return Date(timeIntervalSince1970: n.doubleValue / 1000) }
        guard let s = any as? String, !s.isEmpty else { return nil }
        return iso.date(from: s) ?? isoFrac.date(from: s)
    }

    static func duration(_ s: TimeInterval) -> String {
        let s = max(0, Int(s.rounded()))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }

    static func isSignedOut(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["auth login", "not logged in", "no existing credentials", "vercel login", "authentication required",
                "token is not valid", "invalid token", "bad credentials", "please log in"].contains { t.contains($0) }
    }
}

final class GitHubFeed: PolledFeed {
    private var seen: [String: String] = [:]

    override func reset() { seen = seen.filter { $0.value == "completed" } }

    override func poll() -> TimeInterval {
        let s = FeedSettings.shared
        let slow = max(15, s.githubInterval), fast = max(5, s.githubFastInterval)
        guard let gh = FeedShell.find("gh") else {
            notice("missing", "GitHub CLI not found", "Install it with brew install gh, then run gh auth login.")
            return max(slow, 300)
        }
        let repos = s.githubRepos
        guard !repos.isEmpty else { status("Add a repository to watch."); return slow }

        var running = 0, problems = 0
        for repo in repos {
            let r = FeedShell.run(gh, ["run", "list", "--repo", repo, "--limit", "8", "--json",
                                       "databaseId,status,conclusion,displayTitle,workflowName,headBranch,url,updatedAt,createdAt"])
            if !r.ok {
                problems += 1
                if Self.isSignedOut(r.err) {
                    notice("auth", "GitHub CLI isn't signed in", "Run gh auth login in Terminal.")
                    return max(slow, 300)
                } else if r.err.contains("Could not resolve") || r.err.contains("HTTP 404") || r.err.contains("Not Found") {
                    notice("repo-\(repo)", "Can't see \(repo)", "Check the name, or that gh's account can read it.")
                } else {
                    transient(r.timedOut ? "gh timed out" : r.firstError)
                }
                continue
            }
            guard let runs = FeedShell.json(r.out) as? [[String: Any]] else { problems += 1; transient("gh returned something unexpected"); continue }
            running += handle(repo: repo, runs: runs)
        }
        if problems == 0 {
            succeeded()
            checked(running == 0 ? "nothing running" : "\(running) run\(running == 1 ? "" : "s") in progress")
        }
        return running > 0 ? fast : slow
    }

    private func handle(repo: String, runs: [[String: Any]]) -> Int {
        let now = Date()
        var present = Set<String>()
        var live = 0
        for run in runs {
            guard let num = run["databaseId"] as? NSNumber else { continue }
            let key = "\(repo)#\(num)"
            present.insert(key)
            let status = run["status"] as? String ?? ""
            let prev = seen[key]
            let workflow = run["workflowName"] as? String ?? "Workflow"
            let branch = run["headBranch"] as? String ?? ""
            let title = run["displayTitle"] as? String ?? ""
            let display = title == workflow ? "" : title
            let url = run["url"] as? String
            let id = "gh-\(num)"

            if status == "completed" {
                seen[key] = "completed"
                if prev == "completed" { continue }
                let updated = Self.date(run["updatedAt"]) ?? .distantPast
                guard prev != nil || now.timeIntervalSince(updated) < 180 else { continue }
                let took = Self.date(run["createdAt"]).map { Self.duration(updated.timeIntervalSince($0)) }
                let subtitle = [branch, display, took].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                let conclusion = (run["conclusion"] as? String ?? "").lowercased()
                switch conclusion {
                case "success":
                    post(Activity(id: id, title: "\(workflow) passed", subtitle: subtitle, icon: "arrow.triangle.branch",
                                  tint: "green", state: .success, source: "GitHub", url: url, ttl: 15))
                case "failure", "timed_out", "startup_failure":
                    post(Activity(id: id, title: "\(workflow) failed", subtitle: subtitle, icon: "arrow.triangle.branch",
                                  tint: "red", state: .failure, source: "GitHub", url: url, ttl: 60))
                case "cancelled":
                    post(Activity(id: id, title: "\(workflow) cancelled", subtitle: subtitle, icon: "arrow.triangle.branch",
                                  tint: "gray", state: .info, source: "GitHub", url: url, ttl: 10))
                case "action_required":
                    post(Activity(id: id, title: "\(workflow) needs approval", subtitle: subtitle, icon: "arrow.triangle.branch",
                                  tint: "orange", state: .info, source: "GitHub", url: url, ttl: 120))
                default:
                    if prev != nil { remove(id) }
                }
            } else {
                live += 1
                guard prev != status else { continue }
                seen[key] = status
                let queued = status != "in_progress"
                let subtitle = [display, queued ? status.replacingOccurrences(of: "_", with: " ") : ""].filter { !$0.isEmpty }.joined(separator: " · ")
                post(Activity(id: id, title: branch.isEmpty ? workflow : "\(workflow) · \(branch)", subtitle: subtitle,
                              icon: "arrow.triangle.branch", tint: queued ? "gray" : "blue", state: .running,
                              source: "GitHub", url: url, ttl: 3 * 3600))
            }
        }
        for (key, st) in seen where key.hasPrefix("\(repo)#") && !present.contains(key) {
            if st != "completed", let num = key.split(separator: "#").last { remove("gh-\(num)") }
            seen[key] = nil
        }
        return live
    }
}

final class VercelFeed: PolledFeed {
    private var seen: [String: String] = [:]
    private var activityFor: [String: String] = [:]
    private static let building: Set<String> = ["QUEUED", "INITIALIZING", "BUILDING"]

    override func reset() { seen = seen.filter { !Self.building.contains($0.value) } }

    override func poll() -> TimeInterval {
        let s = FeedSettings.shared
        let slow = max(20, s.vercelInterval), fast = max(5, s.vercelFastInterval)
        guard let vercel = FeedShell.find("vercel") else {
            notice("missing", "Vercel CLI not found", "Install it with npm i -g vercel, then run vercel login.")
            return max(slow, 300)
        }
        let r = FeedShell.run(vercel, ["ls", "--all", "--format", "json", "--non-interactive"])
        if !r.ok {
            if Self.isSignedOut(r.err) {
                notice("auth", "Vercel CLI isn't signed in", "Run vercel login in Terminal.")
                return max(slow, 300)
            }
            transient(r.timedOut ? "vercel timed out" : r.firstError)
            return slow
        }
        guard let root = FeedShell.json(r.out) as? [String: Any], let deps = root["deployments"] as? [[String: Any]] else {
            transient("vercel returned something unexpected")
            return slow
        }
        succeeded()

        let now = Date()
        var present = Set<String>()
        var live = 0
        for d in deps {
            guard let host = d["url"] as? String, let name = d["name"] as? String else { continue }
            present.insert(host)
            let state = ((d["state"] as? String) ?? (d["readyState"] as? String) ?? "").uppercased()
            let prev = seen[host]
            seen[host] = state
            let target = (d["target"] as? String) ?? "preview"
            let meta = d["meta"] as? [String: Any] ?? [:]
            let message = ((meta["githubCommitMessage"] ?? meta["gitCommitMessage"]) as? String)?
                .split(separator: "\n").first.map(String.init)
            let id = "vercel-\(name)-\(target)"
            activityFor[host] = id
            let link = "https://\(host)"

            if Self.building.contains(state) {
                live += 1
                guard prev != state else { continue }
                let sub = [target, message].compactMap { $0 }.joined(separator: " · ")
                post(Activity(id: id, title: "Deploying \(name)", subtitle: sub, icon: "triangle.fill",
                              tint: state == "BUILDING" ? "blue" : "gray", state: .running, source: "Vercel", url: link, ttl: 3600))
                continue
            }
            guard prev != state else { continue }
            let finished = Self.date(d["ready"]) ?? Self.date(d["createdAt"]) ?? .distantPast
            let watched = prev.map { Self.building.contains($0) } ?? false
            guard watched || (prev == nil && now.timeIntervalSince(finished) < 180) else { continue }
            let took = (Self.date(d["buildingAt"]) ?? Self.date(d["createdAt"])).map { Self.duration(finished.timeIntervalSince($0)) }
            let sub = [target, took].compactMap { $0 }.joined(separator: " · ")
            switch state {
            case "READY":
                post(Activity(id: id, title: "Deployed \(name)", subtitle: sub, icon: "triangle.fill", tint: "green",
                              state: .success, source: "Vercel", url: link, ttl: 20))
            case "ERROR":
                post(Activity(id: id, title: "Deploy failed: \(name)", subtitle: [target, message].compactMap { $0 }.joined(separator: " · "),
                              icon: "triangle.fill", tint: "red", state: .failure, source: "Vercel", url: link, ttl: 60))
            case "CANCELED":
                post(Activity(id: id, title: "Deploy cancelled: \(name)", subtitle: target, icon: "triangle.fill", tint: "gray",
                              state: .info, source: "Vercel", url: link, ttl: 10))
            default:
                if watched { remove(id) }
            }
        }
        for (host, st) in seen where !present.contains(host) {
            if Self.building.contains(st), let id = activityFor[host] { remove(id) }
            seen[host] = nil
            activityFor[host] = nil
        }
        checked(live == 0 ? "nothing deploying" : "\(live) deploying")
        return live > 0 ? fast : slow
    }
}

final class SimulatorFeed: PolledFeed {
    private var booted: [String: (name: String, runtime: String, iPad: Bool)]?

    override func reset() { booted = nil }

    override func poll() -> TimeInterval {
        let interval = max(5, FeedSettings.shared.simulatorInterval)
        let r = FeedShell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "booted", "-j"], timeout: 20)
        guard r.ok, let root = FeedShell.json(r.out) as? [String: Any], let devices = root["devices"] as? [String: [[String: Any]]] else {
            if r.ok || r.err.contains("unable to find utility") || r.err.contains("xcode-select") || r.err.contains("developer directory") {
                notice("missing", "Simulator isn't available", "simctl needs Xcode selected: sudo xcode-select -s /Applications/Xcode.app")
                return max(interval, 600)
            }
            transient(r.timedOut ? "simctl timed out" : r.firstError)
            return interval
        }
        succeeded()

        var now: [String: (name: String, runtime: String, iPad: Bool)] = [:]
        for (runtimeKey, list) in devices {
            let runtime = Self.runtimeName(runtimeKey)
            for d in list where (d["state"] as? String) == "Booted" {
                guard let udid = d["udid"] as? String else { continue }
                let type = d["deviceTypeIdentifier"] as? String ?? ""
                now[udid] = (d["name"] as? String ?? "Simulator", runtime, type.contains("iPad"))
            }
        }
        if let before = booted {
            for (udid, d) in now where before[udid] == nil {
                post(Activity(id: "sim-\(udid)", title: "Simulator booted", subtitle: "\(d.name) · \(d.runtime)",
                              icon: d.iPad ? "ipad" : "iphone", tint: "blue", state: .info, source: "Simulator", ttl: 8))
            }
            for (udid, d) in before where now[udid] == nil {
                post(Activity(id: "sim-\(udid)", title: "Simulator shut down", subtitle: d.name,
                              icon: d.iPad ? "ipad" : "iphone", tint: "gray", state: .info, source: "Simulator", ttl: 6))
            }
        }
        booted = now
        checked(now.isEmpty ? "none booted" : now.values.map(\.name).sorted().joined(separator: ", "))
        return interval
    }

    static func runtimeName(_ key: String) -> String {
        let tail = key.components(separatedBy: "SimRuntime.").last ?? key
        let parts = tail.split(separator: "-").map(String.init)
        guard let os = parts.first, parts.count > 1 else { return tail }
        return "\(os) \(parts.dropFirst().joined(separator: "."))"
    }
}
