import AppKit
import Combine

struct Activity: Identifiable, Equatable {
    enum State: String, Codable { case running, waiting, success, failure, info }

    var id: String
    var title: String
    var subtitle: String?
    var icon: String?
    var tint: String?
    var progress: Double?
    var state: State = .info
    var source: String?
    var url: String?
    var ttl: Double?
    var updated = Date()

    init(id: String, title: String, subtitle: String? = nil, icon: String? = nil, tint: String? = nil,
         progress: Double? = nil, state: State = .info, source: String? = nil, url: String? = nil, ttl: Double? = nil) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.icon = icon; self.tint = tint
        self.progress = progress; self.state = state; self.source = source; self.url = url; self.ttl = ttl
    }

    init?(json: [String: Any]) {
        guard let title = json["title"] as? String else { return nil }
        self.id = (json["id"] as? String) ?? UUID().uuidString
        self.title = title
        subtitle = json["subtitle"] as? String
        icon = json["icon"] as? String
        tint = json["tint"] as? String
        progress = (json["progress"] as? NSNumber)?.doubleValue
        state = (json["state"] as? String).flatMap(State.init(rawValue:)) ?? (progress != nil ? .running : .info)
        source = json["source"] as? String
        url = json["url"] as? String
        ttl = (json["ttl"] as? NSNumber)?.doubleValue
    }

    var isLive: Bool { state == .running || state == .waiting }

    var symbol: String {
        if let icon, !icon.isEmpty { return icon }
        switch state {
        case .running: return "circle.dotted"
        case .waiting: return "hourglass"
        case .success: return "checkmark.circle.fill"
        case .failure: return "xmark.octagon.fill"
        case .info: return "bell.fill"
        }
    }
}

struct Ask: Identifiable {
    let id: String
    var title: String
    var subtitle: String?
    var detail: String?
    var icon: String?
    var source: String?
    var actions: [String]
    var deadline: Date
    var reply: (String?) -> Void
}

final class ActivityStore: ObservableObject {
    static let shared = ActivityStore()

    @Published private(set) var activities: [Activity] = []
    @Published private(set) var asks: [Ask] = []
    @Published private(set) var flash: Activity?

    private var expiry: [String: DispatchWorkItem] = [:]
    private var askTimers: [String: DispatchWorkItem] = [:]
    private var flashWork: DispatchWorkItem?

    func upsert(_ a: Activity) {
        precondition(Thread.isMainThread)
        var a = a
        a.updated = Date()
        if let i = activities.firstIndex(where: { $0.id == a.id }) {
            activities[i] = a
        } else {
            activities.insert(a, at: 0)
            if activities.count > 20 { activities.removeLast(activities.count - 20) }
        }
        expiry[a.id]?.cancel()
        let ttl = a.ttl ?? (a.isLive ? 3600 : 12)
        let work = DispatchWorkItem { [weak self] in self?.remove(id: a.id) }
        expiry[a.id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + ttl, execute: work)

        flash = a
        flashWork?.cancel()
        let fw = DispatchWorkItem { [weak self] in
            if self?.flash?.id == a.id, self?.flash?.isLive == false { self?.flash = nil }
        }
        flashWork = fw
        DispatchQueue.main.asyncAfter(deadline: .now() + min(ttl, 5), execute: fw)

        if !a.isLive, AppSettings.shared.islandSounds {
            NSSound(named: a.state == .failure ? "Basso" : "Pop")?.play()
        }
    }

    func remove(id: String) {
        activities.removeAll { $0.id == id }
        expiry[id]?.cancel(); expiry[id] = nil
        if flash?.id == id { flash = nil }
    }

    func clearFinished() {
        for a in activities where !a.isLive { remove(id: a.id) }
    }

    var earActivity: Activity? {
        if let flash { return activities.first { $0.id == flash.id } ?? flash }
        return activities.first { $0.isLive }
    }

    func ask(_ ask: Ask, timeout: TimeInterval) {
        asks.append(ask)
        let work = DispatchWorkItem { [weak self] in self?.answer(ask.id, choice: nil) }
        askTimers[ask.id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
        if AppSettings.shared.islandSounds { NSSound(named: "Tink")?.play() }
    }

    func answer(_ id: String, choice: String?) {
        guard let i = asks.firstIndex(where: { $0.id == id }) else { return }
        let ask = asks.remove(at: i)
        askTimers[id]?.cancel(); askTimers[id] = nil
        ask.reply(choice)
    }

    func withdraw(_ id: String) {
        asks.removeAll { $0.id == id }
        askTimers[id]?.cancel(); askTimers[id] = nil
    }
}
