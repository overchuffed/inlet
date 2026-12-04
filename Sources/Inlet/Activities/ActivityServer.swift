import AppKit
import Foundation
import Network

final class ActivityServer {
    static let port: UInt16 = 7788
    static var supportDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Inlet", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static var tokenURL: URL { supportDir.appendingPathComponent("token") }

    static func loadOrCreateToken() -> String {
        if let t = try? String(contentsOf: tokenURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t
        }
        let t = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        try? t.write(to: tokenURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
        return t
    }

    private var listener: NWListener?
    private let token = ActivityServer.loadOrCreateToken()
    var onHUD: ((String, String?) -> Void)?
    var isRunning: Bool { listener != nil }

    func start() {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        guard let l = try? NWListener(using: params) else { NSLog("Inlet: could not bind API port"); return }
        l.newConnectionHandler = { [weak self] c in
            c.start(queue: .main)
            self?.receive(c, Data())
        }
        l.stateUpdateHandler = { state in
            if case .failed(let e) = state { NSLog("Inlet API failed: \(e)") }
        }
        l.start(queue: .main)
        listener = l
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private struct Request {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
    }

    private func receive(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let req = Self.parse(buf) {
                self.handle(req, c)
            } else if done || error != nil || buf.count > 1_000_000 {
                c.cancel()
            } else {
                self.receive(c, buf)
            }
        }
    }

    private static func parse(_ buf: Data) -> Request? {
        guard let sep = buf.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: buf[..<sep.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let i = line.firstIndex(of: ":") else { continue }
            headers[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = sep.upperBound
        guard buf.count - bodyStart >= length else { return nil }
        return Request(method: String(first[0]), path: String(first[1]), headers: headers,
                       body: buf.subdata(in: bodyStart..<(bodyStart + length)))
    }

    private func respond(_ c: NWConnection, _ status: Int, _ obj: Any) {
        let body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 503: "Unavailable"][status] ?? "OK"
        var out = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        out.append(body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    private func handle(_ r: Request, _ c: NWConnection) {
        if r.path == "/health" { return respond(c, 200, ["ok": true, "app": "Inlet"]) }
        if r.headers["origin"] != nil { return respond(c, 403, ["error": "browser requests are not allowed"]) }
        let auth = r.headers["x-inlet-token"] ?? r.headers["authorization"]?.replacingOccurrences(of: "Bearer ", with: "")
        guard auth == token else { return respond(c, 401, ["error": "missing or wrong X-Inlet-Token"]) }
        guard AppSettings.shared.apiEnabled else { return respond(c, 503, ["error": "API disabled in Inlet settings"]) }

        let store = ActivityStore.shared
        switch (r.method, r.path) {
        case ("GET", "/activities"):
            respond(c, 200, store.activities.map { ["id": $0.id, "title": $0.title, "state": $0.state.rawValue] })

        case ("GET", "/asks"):
            respond(c, 200, store.asks.map { ["id": $0.id, "title": $0.title] })

        case ("POST", "/activity"):
            guard let a = Activity(json: r.json) else { return respond(c, 400, ["error": "title is required"]) }
            store.upsert(a)
            respond(c, 200, ["ok": true, "id": a.id])

        case ("DELETE", let p) where p.hasPrefix("/activity/"):
            store.remove(id: String(p.dropFirst("/activity/".count)).removingPercentEncoding ?? "")
            respond(c, 200, ["ok": true])

        case ("GET", "/bridge"):
            respond(c, 200, ["browsers": Array(BrowserBridge.shared.connectedBrowsers), "tabs": BrowserBridge.shared.tabs.values.map {
                ["tabId": $0.tabId, "browser": $0.browser, "site": $0.site, "title": $0.title, "artist": $0.artist, "playing": $0.playing,
                 "queue": $0.queue.count, "queueCurrent": $0.queueCurrent, "video": $0.video != nil] as [String: Any]
            }])

        case ("POST", "/pip"):
            let j = r.json
            guard let id = (j["tabId"] as? NSNumber)?.intValue ?? BrowserBridge.shared.anyVideoTab?.tabId,
                  let tab = BrowserBridge.shared.tabs[id], tab.video != nil else { return respond(c, 404, ["error": "no video tab"]) }
            VideoPiP.shared.toggle(tab)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                self.respond(c, 200, ["active": VideoPiP.shared.active, "stalled": VideoPiP.shared.stalled, "screenRecording": Permissions.screenRecording])
            }

        case ("POST", "/bridge/command"):
            let j = r.json
            guard let id = (j["tabId"] as? NSNumber)?.intValue ?? BrowserBridge.shared.tabs.values.max(by: { $0.updated < $1.updated })?.tabId,
                  let tab = BrowserBridge.shared.tabs[id], let cmd = j["cmd"] as? [String: Any] else { return respond(c, 404, ["error": "no such tab"]) }
            BrowserBridge.shared.command(tab, cmd)
            respond(c, 200, ["ok": true])

        case ("POST", "/quit"):
            respond(c, 200, ["ok": true])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }

        case ("DELETE", let p) where p.hasPrefix("/ask/"):
            store.withdraw(String(p.dropFirst("/ask/".count)).removingPercentEncoding ?? "")
            respond(c, 200, ["ok": true])

        case ("POST", "/hud"):
            let j = r.json
            onHUD?(j["title"] as? String ?? "", j["icon"] as? String)
            respond(c, 200, ["ok": true])

        case ("POST", "/ask"):
            let j = r.json
            guard let title = j["title"] as? String else { return respond(c, 400, ["error": "title is required"]) }
            let id = (j["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
            let timeout = min(max((j["timeout"] as? NSNumber)?.doubleValue ?? 120, 5), 3600)
            var answered = false
            let ask = Ask(id: id, title: title, subtitle: j["subtitle"] as? String, detail: j["detail"] as? String,
                          icon: j["icon"] as? String, source: j["source"] as? String,
                          actions: (j["actions"] as? [String]).flatMap { $0.isEmpty ? nil : $0 } ?? ["OK"],
                          deadline: Date().addingTimeInterval(timeout)) { [weak self] choice in
                answered = true
                self?.respond(c, 200, ["choice": choice as Any? ?? NSNull(), "timedOut": choice == nil])
            }
            c.stateUpdateHandler = { state in
                switch state {
                case .cancelled, .failed: if !answered { store.withdraw(id) }
                default: break
                }
            }
            store.ask(ask, timeout: timeout)
            c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, done, error in
                if (done || error != nil) && !answered { store.withdraw(id); c.cancel() }
            }

        default:
            respond(c, 404, ["error": "unknown route \(r.method) \(r.path)"])
        }
    }
}
