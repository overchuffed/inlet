import Foundation

enum CLI {
    static let usage = """
    inlet — post Live Activities to the Inlet notch island

      inlet post  --title T [--id ID] [--subtitle S] [--icon sf.symbol] [--tint orange|#hex]
                  [--state running|waiting|success|failure|info] [--progress 0.4]
                  [--source NAME] [--url URL] [--ttl SECONDS]
      inlet done  --id ID [--title T] [--subtitle S] [--failed]
      inlet clear --id ID
      inlet quit
      inlet hud   --title T [--icon sf.symbol]
      inlet ask   --title T [--subtitle S] [--detail D] [--actions "Allow,Deny"] [--timeout 120]
                  prints the chosen action; exit 0 = first action, 1 = another, 2 = no answer
      inlet run   [--title T] [--source S] -- command args…
                  shows the command as a live activity, then success/failure with its duration
      inlet hook  claude-permission | claude-start | claude-stop | claude-notify | codex '<json>'
                  integrations for Claude Code hooks and Codex `notify` (see README)
    """

    static func run(_ args: [String]) -> Int32 {
        let cmd = args[0]
        let rest = Array(args.dropFirst())
        switch cmd {
        case "post": return post(options(rest))
        case "done": return done(options(rest))
        case "clear":
            let o = options(rest)
            guard let id = o["id"] else { return fail("--id is required") }
            return request("DELETE", "/activity/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)", nil) == nil ? 1 : 0
        case "hud":
            let o = options(rest)
            return request("POST", "/hud", ["title": o["title"] ?? "", "icon": o["icon"] as Any]) == nil ? 1 : 0
        case "ask": return ask(options(rest))
        case "run": return runCommand(rest)
        case "hook": return Hooks.run(rest)
        case "render-previews": return MainActor.assumeIsolated { PreviewRenderer.run(rest.first ?? "previews") }
        case "quit":
            _ = request("POST", "/quit", [:], quiet: true)
            return 0
        case "help", "--help", "-h": print(usage); return 0
        default:
            FileHandle.standardError.write(Data((usage + "\n").utf8))
            return 64
        }
    }

    static func post(_ o: [String: String]) -> Int32 {
        guard o["title"] != nil else { return fail("--title is required") }
        var body: [String: Any] = [:]
        for k in ["id", "title", "subtitle", "icon", "tint", "state", "source", "url"] { if let v = o[k] { body[k] = v } }
        if let p = o["progress"].flatMap(Double.init) { body["progress"] = p }
        if let t = o["ttl"].flatMap(Double.init) { body["ttl"] = t }
        guard let r = request("POST", "/activity", body) else { return 1 }
        if o["id"] == nil, let id = r["id"] as? String { print(id) }
        return 0
    }

    static func done(_ o: [String: String]) -> Int32 {
        guard let id = o["id"] else { return fail("--id is required") }
        let failed = o["failed"] != nil
        var body: [String: Any] = ["id": id, "title": o["title"] ?? (failed ? "Failed" : "Done"),
                                   "state": failed ? "failure" : "success"]
        for k in ["subtitle", "icon", "source", "url", "tint"] { if let v = o[k] { body[k] = v } }
        return request("POST", "/activity", body) == nil ? 1 : 0
    }

    static func ask(_ o: [String: String]) -> Int32 {
        guard let title = o["title"] else { return fail("--title is required") }
        let actions = (o["actions"] ?? "OK").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let timeout = Double(o["timeout"] ?? "120") ?? 120
        var body: [String: Any] = ["title": title, "actions": actions, "timeout": timeout]
        for k in ["subtitle", "detail", "icon", "source"] { if let v = o[k] { body[k] = v } }
        guard let r = request("POST", "/ask", body, timeout: timeout + 5), let choice = r["choice"] as? String else { return 2 }
        print(choice)
        return choice == actions.first ? 0 : 1
    }

    static func runCommand(_ args: [String]) -> Int32 {
        guard let dash = args.firstIndex(of: "--"), dash + 1 < args.count else { return fail("usage: inlet run [--title T] -- command args…") }
        let o = options(Array(args[..<dash]))
        let command = Array(args[(dash + 1)...])
        let id = "run-\(getpid())"
        let title = o["title"] ?? command.joined(separator: " ")
        let source = o["source"] ?? "Terminal"
        _ = request("POST", "/activity", ["id": id, "title": title, "subtitle": "Running…", "state": "running",
                                          "icon": o["icon"] ?? "terminal.fill", "source": source], quiet: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = command
        let start = Date()
        do { try p.run() } catch { return fail("could not run \(command[0]): \(error.localizedDescription)") }
        p.waitUntilExit()
        let secs = Date().timeIntervalSince(start)
        let ok = p.terminationStatus == 0
        _ = request("POST", "/activity", ["id": id, "title": title,
                                          "subtitle": ok ? "Finished in \(duration(secs))" : "Exit \(p.terminationStatus) after \(duration(secs))",
                                          "state": ok ? "success" : "failure", "icon": o["icon"] ?? "terminal.fill",
                                          "source": source, "ttl": 20], quiet: true)
        return p.terminationStatus
    }

    static func duration(_ s: Double) -> String {
        s < 60 ? String(format: "%.1fs", s) : "\(Int(s) / 60)m \(Int(s) % 60)s"
    }

    static func options(_ a: [String]) -> [String: String] {
        var out: [String: String] = [:]
        var i = 0
        while i < a.count {
            let k = a[i]
            if k.hasPrefix("--") {
                let key = String(k.dropFirst(2))
                if i + 1 < a.count, !a[i + 1].hasPrefix("--") { out[key] = a[i + 1]; i += 2 } else { out[key] = "true"; i += 1 }
            } else { i += 1 }
        }
        return out
    }

    static func fail(_ msg: String) -> Int32 {
        FileHandle.standardError.write(Data("inlet: \(msg)\n".utf8))
        return 64
    }

    static func request(_ method: String, _ path: String, _ body: [String: Any]?, timeout: TimeInterval = 5, quiet: Bool = false) -> [String: Any]? {
        guard let token = try? String(contentsOf: ActivityServer.tokenURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
            if !quiet { _ = fail("Inlet has not been launched yet (no API token)") }
            return nil
        }
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(ActivityServer.port)\(path)")!)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue(token, forHTTPHeaderField: "X-Inlet-Token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { req.httpBody = try? JSONSerialization.data(withJSONObject: body.compactMapValues { $0 is NSNull ? nil : $0 }) }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: cfg)
        let sem = DispatchSemaphore(value: 0)
        var result: [String: Any]?
        var status = 0
        session.dataTask(with: req) { data, resp, err in
            status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if let data { result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }
            if err != nil { result = nil }
            sem.signal()
        }.resume()
        sem.wait()
        if result == nil {
            if !quiet { _ = fail("Inlet is not running") }
            return nil
        }
        if status != 200 {
            if !quiet { _ = fail((result?["error"] as? String) ?? "HTTP \(status)") }
            return nil
        }
        return result
    }
}

enum Hooks {
    static func run(_ args: [String]) -> Int32 {
        guard let kind = args.first else { return CLI.fail("usage: inlet hook <kind>") }
        switch kind {
        case "claude-permission": return claudePermission(stdinJSON())
        case "claude-start": return claudeActivity(stdinJSON(), state: "running", title: "Claude is working")
        case "claude-stop": return claudeActivity(stdinJSON(), state: "success", title: "Claude finished")
        case "claude-notify":
            let j = stdinJSON()
            return claudeActivity(j, state: "waiting", title: (j["message"] as? String) ?? "Claude needs you")
        case "codex":
            let raw = args.count > 1 ? args[1] : String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8) ?? "{}"
            let j = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
            guard (j["type"] as? String) == "agent-turn-complete" else { return 0 }
            let msg = (j["last-assistant-message"] as? String).map { String($0.prefix(140)) }
            let project = (j["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
            _ = CLI.request("POST", "/activity", ["id": "codex-\((j["thread-id"] as? String)?.prefix(8) ?? "turn")",
                                                  "title": "Codex finished" + (project.map { " · \($0)" } ?? ""),
                                                  "subtitle": msg ?? "", "state": "success", "icon": "sparkles",
                                                  "tint": "teal", "source": "Codex"], quiet: true)
            return 0
        default: return CLI.fail("unknown hook \(kind)")
        }
    }

    static func stdinJSON() -> [String: Any] {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func project(_ j: [String: Any]) -> String? {
        (j["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    static func claudeActivity(_ j: [String: Any], state: String, title: String) -> Int32 {
        let session = (j["session_id"] as? String).map { String($0.prefix(8)) } ?? "session"
        var body: [String: Any] = ["id": "claude-\(session)", "title": title, "state": state,
                                   "icon": state == "waiting" ? "bell.badge.fill" : "asterisk", "tint": "orange", "source": "Claude"]
        if let p = project(j) { body["subtitle"] = p }
        if state == "success" { body["ttl"] = 15 }
        _ = CLI.request("POST", "/activity", body, quiet: true)
        return 0
    }

    static func claudePermission(_ j: [String: Any]) -> Int32 {
        let tool = (j["tool_name"] as? String) ?? "a tool"
        let input = (j["tool_input"] as? [String: Any]) ?? [:]
        var detail = (input["command"] as? String) ?? (input["file_path"] as? String) ?? (input["url"] as? String)
            ?? (input["pattern"] as? String)
        if detail == nil, !input.isEmpty,
           let d = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]) {
            detail = String(data: d, encoding: .utf8)
        }
        let askID = "claude-" + UUID().uuidString
        var body: [String: Any] = ["id": askID, "title": "Claude wants to use \(tool)", "actions": ["Allow", "Deny"],
                                   "icon": "asterisk", "source": "Claude", "timeout": 55]
        if let p = project(j) { body["subtitle"] = p }
        if let detail { body["detail"] = String(detail.prefix(400)) }
        logPayloadShape(j)

        let watcher = TranscriptWatcher(path: j["transcript_path"] as? String, toolUseID: j["tool_use_id"] as? String,
                                        tool: tool, input: input)
        var result: [String: Any]?
        var finished = false
        let lock = NSLock()
        Thread.detachNewThread {
            let r = CLI.request("POST", "/ask", body, timeout: 60, quiet: true)
            lock.lock(); result = r; finished = true; lock.unlock()
        }
        while true {
            lock.lock(); let done = finished; lock.unlock()
            if done { break }
            if watcher.resolved() {
                _ = CLI.request("DELETE", "/ask/\(askID)", nil, timeout: 2, quiet: true)
                return 0
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        guard let choice = result?["choice"] as? String else { return 0 }
        var decision: [String: Any] = ["behavior": choice == "Allow" ? "allow" : "deny"]
        if choice != "Allow" { decision["message"] = "Denied from the Inlet island." }
        let out: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
        if let d = try? JSONSerialization.data(withJSONObject: out) { FileHandle.standardOutput.write(d) }
        return 0
    }

    static func logPayloadShape(_ j: [String: Any]) {
        let shape: [String: Any] = ["keys": j.keys.sorted(), "hasToolUseID": j["tool_use_id"] != nil, "at": Date().description]
        if let d = try? JSONSerialization.data(withJSONObject: shape, options: [.prettyPrinted]) {
            try? d.write(to: ActivityServer.supportDir.appendingPathComponent("last-permission-request.json"))
        }
    }
}

final class TranscriptWatcher {
    private let path: String?
    private var toolUseID: String?
    private var offset: UInt64 = 0
    private var partial = Data()
    private let tool: String
    private let wanted: String

    init(path: String?, toolUseID: String?, tool: String, input: [String: Any]) {
        self.path = path
        self.toolUseID = toolUseID
        self.tool = tool
        self.wanted = Self.normalized(input)
        guard let path, let h = FileHandle(forReadingAtPath: path) else { return }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        offset = size
        guard self.toolUseID == nil else { return }
        let tail: UInt64 = 2_000_000
        try? h.seek(toOffset: size > tail ? size - tail : 0)
        let data = h.readDataToEndOfFile()
        var pending: [String] = []
        var answered = Set<String>()
        let wanted = Self.normalized(input)
        for line in data.split(separator: 0x0a) {
            guard let j = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let content = (j["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for b in content {
                if b["type"] as? String == "tool_use", b["name"] as? String == tool, let id = b["id"] as? String,
                   Self.normalized(b["input"] as? [String: Any] ?? [:]) == wanted { pending.append(id) }
                if b["type"] as? String == "tool_result", let id = b["tool_use_id"] as? String { answered.insert(id) }
            }
        }
        self.toolUseID = pending.last { !answered.contains($0) }
    }

    private static func normalized(_ d: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    func resolved() -> Bool {
        guard let path, let h = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        guard size > offset else { return false }
        try? h.seek(toOffset: offset)
        var data = partial
        data.append(h.readDataToEndOfFile())
        offset = size
        if let nl = data.lastIndex(of: 0x0a) {
            partial = Data(data[data.index(after: nl)...])
            data = Data(data[..<nl])
        } else {
            partial = data
            return false
        }
        if toolUseID == nil {
            for line in data.split(separator: 0x0a) {
                guard let j = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                      let content = (j["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
                for b in content where b["type"] as? String == "tool_use" && b["name"] as? String == tool
                    && Self.normalized(b["input"] as? [String: Any] ?? [:]) == wanted {
                    toolUseID = b["id"] as? String
                }
            }
        }
        guard let id = toolUseID else { return false }
        let needle = Data("\"tool_use_id\":\"\(id)\"".utf8)
        return data.range(of: needle) != nil
    }
}
