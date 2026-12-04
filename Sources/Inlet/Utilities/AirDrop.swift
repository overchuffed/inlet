import AppKit
import UniformTypeIdentifiers

enum AirDrop {
    static var available: Bool { NSSharingService(named: .sendViaAirDrop) != nil }

    static func share(_ items: [Any]) {
        guard !items.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        let items = items.map { item -> Any in
            guard let text = (item as? NSAttributedString)?.string ?? (item as? String) else { return item }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("InletAirDrop", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = text.prefix(32).components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined()
                .trimmingCharacters(in: .whitespaces)
            let url = dir.appendingPathComponent((name.isEmpty ? "Text" : name) + ".txt")
            try? text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        guard service.canPerform(withItems: items) else {
            ActivityStore.shared.upsert(Activity(id: "airdrop", title: "AirDrop can’t send that", subtitle: "Try a file, link or text",
                                                 icon: "airplayaudio", tint: "red", state: .failure, source: "AirDrop", ttl: 6))
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: items)
    }

    static func shareClipboard() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return share(urls)
        }
        if let img = NSImage(pasteboard: pb), pb.types?.contains(where: { [.png, .tiff].contains($0) }) == true {
            return share([img])
        }
        if let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            if let u = URL(string: s), let scheme = u.scheme, ["http", "https"].contains(scheme) { return share([u]) }
            return share([s])
        }
        ActivityStore.shared.upsert(Activity(id: "airdrop", title: "The clipboard is empty", icon: "doc.on.clipboard",
                                             state: .info, source: "AirDrop", ttl: 4))
    }

    static func share(providers: [NSItemProvider]) {
        let group = DispatchGroup()
        var items: [Any] = []
        let lock = NSLock()
        func add(_ x: Any) { lock.lock(); items.append(x); lock.unlock() }
        for p in providers {
            group.enter()
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { add(u) }; group.leave() }
            } else if p.canLoadObject(ofClass: URL.self) {
                _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { add(u) }; group.leave() }
            } else if p.canLoadObject(ofClass: NSImage.self) {
                _ = p.loadObject(ofClass: NSImage.self) { i, _ in if let i { add(i) }; group.leave() }
            } else if p.canLoadObject(ofClass: String.self) {
                _ = p.loadObject(ofClass: String.self) { s, _ in if let s { add(s) }; group.leave() }
            } else {
                group.leave()
            }
        }
        group.notify(queue: .main) { share(items) }
    }

    static let dropTypes: [UTType] = [.fileURL, .url, .image, .plainText, .text]
}
