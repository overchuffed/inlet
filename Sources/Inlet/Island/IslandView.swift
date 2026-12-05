import SwiftUI
import UniformTypeIdentifiers

struct NotchShape: Shape {
    var top: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let b = min(bottom, r.height / 2, (r.width - top * 2) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + top, y: r.minY + top), control: CGPoint(x: r.minX + top, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + top, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + top + b, y: r.maxY), control: CGPoint(x: r.minX + top, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - top - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - top, y: r.maxY - b), control: CGPoint(x: r.maxX - top, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - top, y: r.minY + top))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - top, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct IslandView: View {
    @ObservedObject var model: IslandModel
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.8)

    var body: some View {
        let size = model.size
        let shape = NotchShape(top: IslandModel.flare, bottom: model.bottomRadius)
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            content
                .padding(.horizontal, IslandModel.flare)
                .frame(width: size.width, height: size.height, alignment: .top)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .shadow(color: .black.opacity(model.layout == .expanded || model.layout == .ask ? 0.5 : 0), radius: 20, y: 10)
        .contentShape(shape)
        .onTapGesture { if model.layout != .expanded && model.layout != .ask { model.expanded = true } }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Self.spring, value: model.layout)
        .animation(Self.spring, value: size)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    @ViewBuilder private var content: some View {
        switch model.layout {
        case .idle: Color.clear
        case .ears: EarsView(model: model).transition(.opacity)
        case .hud: HUDView(model: model).transition(.opacity)
        case .expanded:
            ExpandedView(model: model)
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top)).animation(Self.spring.delay(0.06)),
                                        removal: .opacity.animation(.easeOut(duration: 0.12))))
        case .ask:
            AskView(model: model)
                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
        }
    }
}

struct EarsView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var np = NowPlaying.shared
    @ObservedObject var timer = FocusTimer.shared

    var body: some View {
        HStack(spacing: 0) {
            left.frame(width: model.earWidth, height: model.notch.height)
            Spacer(minLength: model.notch.width)
            right.frame(width: model.earWidth, height: model.notch.height)
        }
        .frame(height: model.notch.height)
    }

    @ViewBuilder private var left: some View {
        switch model.ears {
        case .activity(let a):
            Image(systemName: a.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(a.color)
                .symbolEffect(.pulse, isActive: a.isLive)
        case .timer:
            Image(systemName: "timer").font(.system(size: 14, weight: .semibold)).foregroundStyle(.orange)
        case .meeting(let m):
            Image(systemName: "calendar").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(nsColor: m.color ?? .systemBlue))
        case .music:
            Artwork(image: np.artwork, fallback: np.sourceIcon, size: model.notch.height * 0.62, radius: 5)
        case nil: EmptyView()
        }
    }

    @ViewBuilder private var right: some View {
        switch model.ears {
        case .activity(let a):
            switch a.state {
            case .running:
                if let p = a.progress { ProgressRing(value: p, color: a.color).frame(width: 16, height: 16) }
                else { Spinner(color: a.color).frame(width: 14, height: 14) }
            case .waiting: Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).foregroundStyle(a.color).symbolEffect(.pulse)
            case .success: Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.green)
            case .failure: Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.red)
            case .info: Circle().fill(a.color).frame(width: 7, height: 7)
            }
        case .timer:
            Text(timer.label).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(.orange)
        case .meeting(let m):
            TimelineView(.periodic(from: .now, by: 15)) { ctx in
                let mins = Int(ceil(m.start.timeIntervalSince(ctx.date) / 60))
                Text(mins > 0 ? "\(mins)m" : "now").font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(nsColor: m.color ?? .systemBlue))
            }
        case .music:
            Equalizer(playing: np.playing, color: Color(nsColor: np.tint))
        case nil: EmptyView()
        }
    }
}

struct HUDView: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        HStack(spacing: 0) {
            icon.font(.system(size: 14, weight: .semibold)).frame(width: 80)
            Spacer(minLength: model.notch.width)
            trailing.frame(width: 80)
        }
        .frame(height: model.notch.height)
    }

    @ViewBuilder private var icon: some View {
        switch model.hud {
        case .volume(let v, let muted):
            Image(systemName: muted || v == 0 ? "speaker.slash.fill" : v < 0.33 ? "speaker.wave.1.fill" : v < 0.66 ? "speaker.wave.2.fill" : "speaker.wave.3.fill")
                .contentTransition(.symbolEffect(.replace))
        case .power(_, let ac):
            Image(systemName: ac ? "bolt.fill" : "battery.75percent").foregroundStyle(ac ? .green : .white)
        case .message(_, let sym):
            Image(systemName: sym ?? "bell.fill")
        case nil: EmptyView()
        }
    }

    @ViewBuilder private var trailing: some View {
        switch model.hud {
        case .volume(let v, let muted):
            LevelBar(value: muted ? 0 : Double(v)).frame(width: 58, height: 5)
        case .power(let pct, let ac):
            Text("\(pct)%").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(ac ? .green : .white)
        case .message(let title, _):
            Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
        case nil: EmptyView()
        }
    }
}

struct ExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store = ActivityStore.shared
    @ObservedObject var calendar = CalendarWatcher.shared
    @ObservedObject var stats = SystemStats.shared
    @ObservedObject var battery = BatteryMonitor.shared
    @State private var dropTargeted = false
    @State private var pane: RightPane = .activity
    @ObservedObject var drives = Drives.shared
    @ObservedObject var bridge = BrowserBridge.shared
    @ObservedObject var np = NowPlaying.shared

    private var queueTab: BrowserBridge.TabState? {
        guard let t = bridge.tab(forBundle: np.current?.bundle, title: np.title), t.site == "ytmusic", t.queue.count > 1 else { return nil }
        return t
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Text(Date.now, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: model.notch.width + 24)
                Label("\(Int(stats.cpu * 100))%", systemImage: "cpu")
                Label("\(Int(stats.memory * 100))%", systemImage: "memorychip")
                if battery.hasBattery {
                    Label("\(battery.percent)%", systemImage: battery.onAC ? "bolt.fill" : "battery.100percent")
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(0.65))
            .labelStyle(CompactLabel())
            .frame(height: model.notch.height)

            HStack(alignment: .top, spacing: 16) {
                NowPlayingCard().frame(width: 280)
                Rectangle().fill(.white.opacity(0.08)).frame(width: 1)
                VStack(alignment: .leading, spacing: 8) {
                    if !model.dragActive {
                        Picker("", selection: $pane) {
                            Text("Activity").tag(RightPane.activity)
                            if let tab = queueTab {
                                Text("Up Next · \(max(0, tab.queue.filter { $0.index > tab.queueCurrent }.count))").tag(RightPane.upNext)
                            }
                            Text("Drives").tag(RightPane.drives)
                        }
                        .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                    }
                    if pane == .upNext, let tab = queueTab, !model.dragActive {
                        UpNextList(tab: tab)
                    } else if pane == .drives, !model.dragActive {
                        DrivesList()
                    } else {
                    if model.dragActive || !model.shelf.isEmpty || dropTargeted {
                        ShelfView(model: model, targeted: dropTargeted)
                    }
                    if let m = calendar.next { MeetingRow(meeting: m) }
                    ForEach(store.activities.prefix(model.shelf.isEmpty && !model.dragActive ? 3 : 1)) { a in ActivityRow(activity: a) }
                    if store.activities.isEmpty && calendar.next == nil && model.shelf.isEmpty && !model.dragActive {
                        Text("All quiet. Live activities from Claude, Codex, Xcode and `inlet` show up here.")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).fixedSize(horizontal: false, vertical: true)
                    }
                    }
                    Spacer(minLength: 0)
                    QuickActions()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 18)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { if !model.shelf.contains(url) { model.shelf.append(url) } } }
                }
            }
            return true
        }
    }
}

struct CompactLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}

struct NowPlayingCard: View {
    @ObservedObject var np = NowPlaying.shared
    @ObservedObject var bridge = BrowserBridge.shared
    @ObservedObject var pip = VideoPiP.shared

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Artwork(image: np.artwork, fallback: np.sourceIcon, size: 72, radius: 12)
                if np.artwork != nil, let icon = np.sourceIcon {
                    Image(nsImage: icon).resizable().frame(width: 22, height: 22).offset(x: 5, y: 5)
                }
            }
            .onTapGesture { np.openPlayer() }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(np.hasTrack ? np.title : "Nothing playing").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    if np.sessions.count > 1 { PlayerSwitcher() }
                }
                Text(np.hasTrack ? [np.artist, np.sourceName].filter { !$0.isEmpty }.joined(separator: " · ") : "Play something in any app")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                if np.duration > 0 {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let e = np.elapsed(at: ctx.date)
                        HStack(spacing: 6) {
                            Text(Self.time(e)).frame(width: 30, alignment: .leading)
                            LevelBar(value: e / np.duration, color: Color(nsColor: np.tint)).frame(height: 3)
                            Text("-" + Self.time(np.duration - e)).frame(width: 34, alignment: .trailing)
                        }
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.45))
                    }
                    .padding(.top, 4)
                }
                HStack(spacing: 16) {
                    IconButton(symbol: "backward.fill", size: 14) { np.previous() }
                    IconButton(symbol: np.playing ? "pause.fill" : "play.fill", size: 20) { np.playPause() }
                    IconButton(symbol: "forward.fill", size: 14) { np.next() }
                    if let tab = BrowserBridge.shared.tab(forBundle: np.current?.bundle, title: np.title) {
                        if tab.site == "ytmusic", let liked = tab.liked {
                            IconButton(symbol: liked ? "hand.thumbsup.fill" : "hand.thumbsup", size: 12) { BrowserBridge.shared.command(tab, ["action": "like"]) }
                        }
                        if tab.video != nil {
                            IconButton(symbol: VideoPiP.shared.active ? "pip.exit" : "pip.enter", size: 13) { VideoPiP.shared.toggle(tab) }
                                .help("Picture in Picture")
                        }
                    }
                }
                .padding(.top, 2)
                .foregroundStyle(Color(nsColor: np.tint))
            }
            Spacer(minLength: 0)
        }
    }

    static func time(_ s: Double) -> String {
        let t = max(0, Int(s.rounded()))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

struct ActivityRow: View {
    let activity: Activity

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                Circle().fill(activity.color.opacity(0.18)).frame(width: 26, height: 26)
                if activity.state == .running, let p = activity.progress {
                    ProgressRing(value: p, color: activity.color).frame(width: 26, height: 26)
                }
                Image(systemName: activity.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(activity.color)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(activity.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if let s = activity.subtitle, !s.isEmpty {
                    Text(s).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let src = activity.source { Text(src).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.35)) }
            if activity.state == .running && activity.progress == nil { Spinner(color: activity.color).frame(width: 12, height: 12) }
            IconButton(symbol: "xmark", size: 9) { ActivityStore.shared.remove(id: activity.id) }.opacity(0.4)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let s = activity.url, let u = URL(string: s) {
                if u.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([u]) } else { NSWorkspace.shared.open(u) }
            }
        }
    }
}

struct MeetingRow: View {
    let meeting: CalendarWatcher.Meeting

    var body: some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: meeting.color ?? .systemBlue)).frame(width: 4, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(meeting.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(meeting.start, style: .relative).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55))
            }
            Spacer()
            if let url = meeting.joinURL {
                Button("Join") { NSWorkspace.shared.open(url) }
                    .buttonStyle(PillButton(color: Color(nsColor: meeting.color ?? .systemBlue)))
            }
        }
    }
}

struct ShelfView: View {
    @ObservedObject var model: IslandModel
    let targeted: Bool

    @State private var airdropTargeted = false

    var body: some View {
        HStack(spacing: 8) {
            shelf
            if AirDrop.available { airdropZone }
        }
    }

    private var airdropZone: some View {
        VStack(spacing: 3) {
            Image(systemName: "airplayaudio").font(.system(size: 18, weight: .semibold))
                .symbolEffect(.pulse, isActive: airdropTargeted)
            Text(model.shelf.isEmpty || model.dragActive ? "AirDrop" : "AirDrop all").font(.system(size: 9.5, weight: .semibold))
        }
        .foregroundStyle(airdropTargeted ? .white : .blue)
        .frame(width: 74, height: 48)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.blue.opacity(airdropTargeted ? 0.6 : 0.18)))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture { if !model.shelf.isEmpty { AirDrop.share(model.shelf) } }
        .onDrop(of: AirDrop.dropTypes, isTargeted: $airdropTargeted) { providers in
            AirDrop.share(providers: providers)
            return true
        }
        .help("Drop files, links or text to AirDrop them")
    }

    private var shelf: some View {
        HStack(spacing: 8) {
            if model.shelf.isEmpty {
                Label("Drop files to hold them here", systemImage: "tray.and.arrow.down.fill")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.6))
            }
            ForEach(model.shelf, id: \.self) { url in
                VStack(spacing: 2) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 30, height: 30)
                    Text(url.lastPathComponent).font(.system(size: 8.5)).lineLimit(1).frame(width: 52)
                }
                .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                .contextMenu {
                    Button("AirDrop") { AirDrop.share([url]) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    Button("Remove") { model.shelf.removeAll { $0 == url } }
                }
            }
            Spacer(minLength: 0)
            if !model.shelf.isEmpty { IconButton(symbol: "xmark.circle.fill", size: 12) { model.shelf.removeAll() }.opacity(0.5) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 48)
        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
            .foregroundStyle(.white.opacity(targeted ? 0.7 : 0.25)))
    }
}

struct QuickActions: View {
    @ObservedObject var timer = FocusTimer.shared
    @ObservedObject var utils = Utilities.shared
    @ObservedObject var wp = WallpaperController.shared
    @ObservedObject var cleaner = Cleaner.shared

    var body: some View {
        HStack(spacing: 6) {
            if timer.running {
                Button { timer.stop() } label: { Label(timer.label, systemImage: "stop.fill") }
                    .buttonStyle(PillButton(color: .orange))
            } else {
                Menu {
                    ForEach([5, 15, 25, 50], id: \.self) { m in Button("\(m) minutes") { timer.start(minutes: Double(m)) } }
                } label: { Label("Timer", systemImage: "timer") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .buttonStyle(PillButton(color: .orange))
            }
            Button { utils.keepAwake.toggle() } label: { Label("Awake", systemImage: utils.keepAwake ? "cup.and.saucer.fill" : "cup.and.saucer").labelStyle(.iconOnly) }
                .buttonStyle(PillButton(color: utils.keepAwake ? .yellow : .gray, filled: utils.keepAwake))
                .help(utils.keepAwake ? "Keeping the Mac awake" : "Keep the Mac awake")
            Button { wp.manualPause.toggle() } label: {
                Label("Wallpaper", systemImage: wp.manualPause ? "play.rectangle.fill" : "pause.rectangle.fill").labelStyle(.iconOnly)
            }
            .buttonStyle(PillButton(color: .purple))
            .help(wp.manualPause ? "Resume the live wallpaper" : "Pause the live wallpaper")
            Button { AirDrop.shareClipboard() } label: { Label("AirDrop clipboard", systemImage: "airplayaudio").labelStyle(.iconOnly) }
                .buttonStyle(PillButton(color: .blue))
                .help("AirDrop what’s on the clipboard")
            Button { Cleaner.shared.show() } label: { Label(Cleaner.short(cleaner.freeBytes), systemImage: "sparkles") }
                .buttonStyle(PillButton(color: cleaner.freeBytes < 20_000_000_000 ? .red : .mint))
                .help("Clean up developer caches")
            Spacer(minLength: 0)
            IconButton(symbol: "gearshape.fill", size: 12) { AppDelegate.shared?.openSettings() }.opacity(0.6)
            IconButton(symbol: "power", size: 12) { NSApp.terminate(nil) }.opacity(0.6).help("Quit Inlet")
        }
        .font(.system(size: 11, weight: .semibold))
    }
}

struct AskView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store = ActivityStore.shared

    var body: some View {
        if let ask = store.asks.first {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(ask.source ?? "Request").font(.system(size: 11, weight: .bold)).foregroundStyle(.orange)
                    Spacer(minLength: model.notch.width + 20)
                    if store.asks.count > 1 { Text("+\(store.asks.count - 1) more").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5)) }
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text("\(max(0, Int(ask.deadline.timeIntervalSince(ctx.date))))s").monospacedDigit()
                            .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.4))
                    }
                }
                .frame(height: model.notch.height)

                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(Color.orange.opacity(0.2)).frame(width: 32, height: 32)
                        Image(systemName: ask.icon ?? "questionmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.orange)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ask.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                        if let s = ask.subtitle { Text(s).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }
                if let d = ask.detail {
                    Text(d).font(.system(size: 11, design: .monospaced)).lineLimit(2).truncationMode(.tail)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7).fill(.white.opacity(0.08)))
                }
                HStack(spacing: 8) {
                    Spacer()
                    ForEach(Array(ask.actions.enumerated()).reversed(), id: \.offset) { i, action in
                        Button(action) { store.answer(ask.id, choice: action) }
                            .buttonStyle(PillButton(color: i == 0 ? .blue : .gray, filled: i == 0, large: true))
                            .keyboardShortcut(i == 0 ? .defaultAction : .cancelAction)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
        }
    }
}

struct Artwork: View {
    let image: NSImage?
    var fallback: NSImage? = nil
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
            else if let fallback {
                ZStack { Color.white.opacity(0.08); Image(nsImage: fallback).resizable().aspectRatio(contentMode: .fit).padding(size * 0.12) }
            } else {
                ZStack {
                    LinearGradient(colors: [.pink.opacity(0.8), .purple.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: size * 0.42, weight: .semibold))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct Equalizer: View {
    let playing: Bool
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<4, id: \.self) { i in
                    let h = playing ? 4 + 9 * abs(sin(t * (2.6 + Double(i) * 0.7) + Double(i) * 1.3)) : 3
                    Capsule().fill(color).frame(width: 3, height: h)
                }
            }
            .animation(.easeInOut(duration: 0.1), value: t)
        }
        .frame(height: 14)
    }
}

struct LevelBar: View {
    let value: Double
    var color: Color = .white
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(color).frame(width: g.size.width * min(max(value, 0), 1))
            }
        }
        .animation(.easeOut(duration: 0.12), value: value)
    }
}

struct ProgressRing: View {
    let value: Double
    let color: Color
    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.25), lineWidth: 2.5)
            Circle().trim(from: 0, to: min(max(value, 0), 1)).stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }
        .animation(.easeOut, value: value)
    }
}

struct IconButton: View {
    let symbol: String
    var size: CGFloat = 13
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold))
                .frame(width: size + 12, height: size + 12)
                .background(Circle().fill(.white.opacity(hover ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct PillButton: ButtonStyle {
    var color: Color
    var filled = false
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 12.5 : 11, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, large ? 16 : 10)
            .padding(.vertical, large ? 6 : 5)
            .background(Capsule().fill(filled ? color : color.opacity(0.22)))
            .foregroundStyle(filled ? .white : color == .gray ? .white : color)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

struct Spinner: View {
    let color: Color
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
            Circle().trim(from: 0, to: 0.7)
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
        }
    }
}

struct PlayerSwitcher: View {
    @ObservedObject var np = NowPlaying.shared

    var body: some View {
        HStack(spacing: 4) {
            ForEach(np.sessions) { s in
                let selected = s.bundle == np.current?.bundle
                Button { np.select(s.bundle) } label: {
                    ZStack(alignment: .bottomTrailing) {
                        Image(nsImage: s.icon ?? NSImage()).resizable().frame(width: 18, height: 18)
                            .opacity(selected ? 1 : 0.5)
                        if s.playing { Circle().fill(Color.green).frame(width: 6, height: 6).offset(x: 1, y: 1) }
                    }
                    .padding(3)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(selected ? 0.16 : 0)))
                }
                .buttonStyle(.plain)
                .help("\(s.name): \(s.title)")
            }
        }
    }
}

struct UpNextList: View {
    let tab: BrowserBridge.TabState

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(tab.queue) { item in
                        UpNextRow(item: item, isCurrent: item.selected || item.index == tab.queueCurrent) {
                            BrowserBridge.shared.playQueueItem(tab, item)
                        }
                        .id(item.index)
                    }
                }
            }
            .frame(maxHeight: 132)
            .onAppear { proxy.scrollTo(tab.queueCurrent, anchor: .top) }
        }
    }
}

struct UpNextRow: View {
    let item: BrowserBridge.QueueItem
    let isCurrent: Bool
    let play: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: play) {
            HStack(spacing: 8) {
                ZStack {
                    AsyncImage(url: item.thumb) { img in img.resizable().aspectRatio(contentMode: .fill) } placeholder: { Color.white.opacity(0.08) }
                        .frame(width: 26, height: 26).clipShape(RoundedRectangle(cornerRadius: 4))
                    if hover || isCurrent {
                        RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.45)).frame(width: 26, height: 26)
                        Image(systemName: isCurrent ? "waveform" : "play.fill").font(.system(size: 10, weight: .bold))
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.title).font(.system(size: 11.5, weight: isCurrent ? .bold : .medium)).lineLimit(1)
                    Text(item.artist).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(item.duration).font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(hover ? 0.08 : isCurrent ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .opacity(isCurrent || !itemPlayed ? 1 : 0.5)
    }

    private var itemPlayed: Bool { false }
}

enum RightPane: Hashable { case activity, upNext, drives }

struct DrivesList: View {
    @ObservedObject var drives = Drives.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 2) {
                    ForEach(drives.volumes) { v in DriveRow(volume: v) }
                }
            }
            .frame(maxHeight: 112)
            if drives.ejectableCount > 1 {
                Button { drives.ejectAll() } label: { Label("Eject all", systemImage: "eject.fill") }
                    .buttonStyle(PillButton(color: .gray))
            }
        }
    }
}

struct DriveRow: View {
    let volume: Drives.Volume
    @ObservedObject var drives = Drives.shared
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let icon = volume.icon { Image(nsImage: icon).resizable() }
                else { Image(systemName: "externaldrive").resizable().aspectRatio(contentMode: .fit).foregroundStyle(.white.opacity(0.4)) }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(volume.name).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                    if drives.pinned.contains(volume.name) { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(.white.opacity(0.4)) }
                    Spacer(minLength: 4)
                    Text(volume.mounted ? "\(Cleaner.format(volume.free)) free" : "Not connected")
                        .font(.system(size: 10).monospacedDigit()).foregroundStyle(volume.low ? .red : .white.opacity(0.5))
                }
                if volume.mounted {
                    LevelBar(value: volume.used, color: volume.low ? .red : volume.used > 0.8 ? .orange : .mint).frame(height: 4)
                }
            }
            .opacity(volume.mounted ? 1 : 0.5)
            if volume.ejectable && volume.mounted {
                if drives.ejecting.contains(volume.name) { Spinner(color: .white).frame(width: 12, height: 12).frame(width: 21) }
                else { IconButton(symbol: "eject.fill", size: 10) { drives.eject(volume) }.opacity(hover ? 1 : 0.35).help("Eject \(volume.name)") }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(hover ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { if let u = volume.url { NSWorkspace.shared.open(u) } }
        .contextMenu {
            if let u = volume.url { Button("Open in Finder") { NSWorkspace.shared.open(u) } }
            Button(drives.pinned.contains(volume.name) ? "Unpin" : "Keep in list when disconnected") { drives.togglePin(volume) }
            if volume.ejectable && volume.mounted { Button("Eject") { drives.eject(volume) } }
        }
    }
}
