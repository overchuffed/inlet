import AppKit
import SwiftUI
import Combine

enum IslandLayout: Equatable { case idle, ears, hud, expanded, ask }

enum HUD: Equatable {
    case volume(Float, Bool)
    case power(Int, Bool)
    case message(String, String?)
}

enum EarContent: Equatable {
    case activity(Activity)
    case timer
    case meeting(CalendarWatcher.Meeting)
    case music
}

final class IslandModel: ObservableObject {
    @Published var expanded = false
    @Published var hovering = false
    @Published var dragActive = false
    @Published private(set) var hud: HUD?
    @Published private(set) var layout: IslandLayout = .idle
    @Published private(set) var ears: EarContent?
    @Published private(set) var notch = CGSize(width: 190, height: 32)
    @Published private(set) var hasNotch = false
    @Published var shelf: [URL] = []

    static let flare: CGFloat = 8
    private var hudWork: DispatchWorkItem?
    private var bag = Set<AnyCancellable>()

    init(screen: NSScreen) {
        updateScreen(screen)
        let changes: [AnyPublisher<Void, Never>] = [
            NowPlaying.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            ActivityStore.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            FocusTimer.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            CalendarWatcher.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            AppSettings.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            $expanded.map { _ in () }.eraseToAnyPublisher(),
            $dragActive.map { _ in () }.eraseToAnyPublisher(),
            $hud.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &bag)
    }

    func updateScreen(_ s: NSScreen) {
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            notch = CGSize(width: s.frame.width - l.width - r.width, height: s.safeAreaInsets.top)
            hasNotch = true
        } else {
            let menuBar = s.frame.maxY - s.visibleFrame.maxY
            notch = CGSize(width: 180, height: menuBar > 0 ? menuBar : 24)
            hasNotch = false
        }
        refresh()
    }

    func show(_ h: HUD, for seconds: Double = 1.8) {
        hud = h
        hudWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.hud = nil }
        hudWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    func refresh() {
        let s = AppSettings.shared
        let store = ActivityStore.shared
        var e: EarContent?
        if let a = store.earActivity { e = .activity(a) }
        else if FocusTimer.shared.running { e = .timer }
        else if let m = CalendarWatcher.shared.soon { e = .meeting(m) }
        else if s.islandNowPlaying, NowPlaying.shared.anyPlaying { e = .music }
        if e != ears { ears = e }

        let l: IslandLayout
        if !store.asks.isEmpty { l = .ask }
        else if expanded || dragActive { l = .expanded }
        else if hud != nil { l = .hud }
        else if ears != nil { l = .ears }
        else { l = .idle }
        if l != layout { layout = l }
    }

    var earWidth: CGFloat { max(notch.height * 1.45, 46) }

    var size: CGSize {
        let f = Self.flare * 2
        switch layout {
        case .idle: return hasNotch ? CGSize(width: notch.width + f, height: notch.height) : CGSize(width: notch.width, height: 0)
        case .ears: return CGSize(width: notch.width + earWidth * 2 + f, height: notch.height)
        case .hud: return CGSize(width: notch.width + 160 + f, height: notch.height)
        case .expanded: return CGSize(width: max(notch.width + 520, 740), height: notch.height + 200)
        case .ask: return CGSize(width: max(notch.width + 330, 580), height: notch.height + 140)
        }
    }

    var bottomRadius: CGFloat {
        switch layout {
        case .expanded, .ask: return 30
        default: return min(14, notch.height * 0.38)
        }
    }
}

extension Color {
    init(tint: String?, fallback: Color = .white) {
        guard let t = tint?.lowercased(), !t.isEmpty else { self = fallback; return }
        if t.hasPrefix("#"), t.count == 7, let v = Int(t.dropFirst(), radix: 16) {
            self = Color(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
            return
        }
        let named: [String: Color] = ["orange": .orange, "green": .green, "red": .red, "blue": .blue, "purple": .purple,
                                      "pink": .pink, "teal": .teal, "yellow": .yellow, "gray": .gray, "mint": .mint, "indigo": .indigo]
        self = named[t] ?? fallback
    }
}

extension Activity {
    var color: Color {
        let fallback: Color
        switch state {
        case .success: fallback = .green
        case .failure: fallback = .red
        case .waiting: fallback = .yellow
        case .running: fallback = .blue
        case .info: fallback = .white
        }
        return Color(tint: tint, fallback: fallback)
    }
}
