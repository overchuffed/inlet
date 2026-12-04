import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralPane().tabItem { Label("General", systemImage: "gearshape") }
            IslandPane().tabItem { Label("Island", systemImage: "capsule.portrait.tophalf.filled") }
            WallpaperPane().tabItem { Label("Wallpaper", systemImage: "sparkles.tv") }
            WindowsPane().tabItem { Label("Windows", systemImage: "rectangle.on.rectangle") }
            BrowserPane().tabItem { Label("Browser", systemImage: "globe") }
            FeedsPane().tabItem { Label("Feeds", systemImage: "dot.radiowaves.left.and.right") }
            IntegrationsPane().tabItem { Label("Integrations", systemImage: "point.3.connected.trianglepath.dotted") }
        }
        .frame(width: 760, height: 600)
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let request: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted { Button("Grant…", action: request) }
        }
    }
}

struct GeneralPane: View {
    @ObservedObject var s = AppSettings.shared
    @ObservedObject var utils = Utilities.shared
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    @State private var tick = 0
    private let refresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("Permissions") {
                PermissionRow(title: "Accessibility", detail: "Window switcher, Dock previews, focusing and closing windows.",
                              granted: Permissions.accessibility) {
                    Permissions.requestAccessibility()
                    Permissions.openPrivacyPane("Privacy_Accessibility")
                }
                PermissionRow(title: "Screen Recording", detail: "Window titles and live thumbnails. Nothing leaves your Mac.",
                              granted: Permissions.screenRecording) {
                    Permissions.requestScreenRecording()
                    Permissions.openPrivacyPane("Privacy_ScreenCapture")
                }
                Text("Music, Spotify, Calendar and Downloads ask the first time they’re used.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .id(tick)
            Section("Startup") {
                Button("Quit Inlet", role: .destructive) { NSApp.terminate(nil) }
                Toggle("Open Inlet at login", isOn: $loginItem)
                    .onChange(of: loginItem) { _, on in
                        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() } catch { loginItem = !on }
                    }
            }
            Section("Utilities") {
                Toggle("Keep the Mac awake", isOn: $utils.keepAwake)
                Toggle("Clipboard history in the menu bar", isOn: $s.clipboardEnabled)
                Text("Clipboard history stays in memory only and skips items password managers mark as concealed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onReceive(refresh) { _ in tick += 1 }
    }
}

struct IslandPane: View {
    @ObservedObject var s = AppSettings.shared

    var body: some View {
        Form {
            Section("Island") {
                Toggle("Show the island", isOn: $s.islandEnabled)
                Toggle("Open when the pointer hovers the notch", isOn: $s.islandHoverExpand)
                Toggle("Sounds for finished activities and requests", isOn: $s.islandSounds)
                Text("Click the notch to open it, swipe down on it to open, up to close, and left or right to skip tracks. Drag files onto the notch to hold them on the shelf.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Live activities") {
                Toggle("Now playing (any app: Firefox, Chrome, Safari, Spotify, Music…)", isOn: $s.islandNowPlaying)
                Toggle("Look up missing album art online", isOn: $s.artworkLookup)
                    .help("Sends the song's title and artist to Apple's iTunes Search when the player (e.g. YouTube Music in Firefox) doesn't provide artwork.")
                Toggle("Volume HUD", isOn: $s.islandHUDs)
                Toggle("Charger connected and disconnected", isOn: $s.islandBattery)
                Toggle("Xcode builds", isOn: $s.xcodeEnabled)
                Toggle("Codex / ChatGPT agent sessions", isOn: $s.codexEnabled)
                Toggle("Next meeting countdown (Calendar)", isOn: $s.calendarEnabled)
                Toggle("Finished downloads", isOn: $s.downloadsEnabled)
            }
            Section("Try it") {
                VStack(alignment: .leading, spacing: 8) {
                    Button("Post a test activity") {
                        ActivityStore.shared.upsert(Activity(id: "demo", title: "Deploying the website", subtitle: "production",
                                                             icon: "arrow.up.circle.fill", tint: "purple", progress: 0.35, state: .running, source: "Demo"))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                            ActivityStore.shared.upsert(Activity(id: "demo", title: "Deployed", subtitle: "production · 41s",
                                                                 icon: "arrow.up.circle.fill", tint: "green", state: .success, source: "Demo"))
                        }
                    }
                    Button("Ask a test question") {
                        ActivityStore.shared.ask(Ask(id: UUID().uuidString, title: "Claude wants to use Bash", subtitle: "MyApp",
                                                     detail: "xcodebuild -scheme MyApp -destination 'platform=iOS Simulator,name=iPhone 17' build",
                                                     icon: "asterisk", source: "Claude", actions: ["Allow", "Deny"],
                                                     deadline: Date().addingTimeInterval(60)) { _ in }, timeout: 60)
                    }
                    Button("Start a 1-minute timer") { FocusTimer.shared.start(minutes: 1) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct WallpaperPane: View {
    @ObservedObject var s = AppSettings.shared

    var body: some View {
        Form {
            Section("Live wallpaper") {
                Toggle("Show a live wallpaper", isOn: $s.wallpaperEnabled)
                Picker("Scene", selection: $s.wallpaperScene) {
                    ForEach(WallpaperController.Scene.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                if s.wallpaperScene == "video" {
                    HStack {
                        Text(s.wallpaperVideo.isEmpty ? "No video chosen" : URL(fileURLWithPath: s.wallpaperVideo).lastPathComponent)
                            .foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Choose Video…") {
                            let p = NSOpenPanel()
                            p.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
                            p.allowsMultipleSelection = false
                            NSApp.activate(ignoringOtherApps: true)
                            if p.runModal() == .OK, let url = p.url { s.wallpaperVideo = url.path }
                        }
                    }
                }
                Text("Built-in scenes run entirely in Core Animation, so they cost almost no CPU. Videos play muted and loop.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Pause playback") {
                Toggle("When a window fills the screen", isOn: $s.wallpaperPauseCovered)
                Toggle("On battery power", isOn: $s.wallpaperPauseOnBattery)
                Toggle("In Low Power Mode", isOn: $s.wallpaperPauseLowPower)
            }
            Section("Lock Screen and Mission Control") {
                Toggle("Set a matching still as the system wallpaper", isOn: $s.wallpaperSetStill)
                Text("macOS doesn’t let other apps animate the Lock Screen, so Inlet sets a still frame from the same scene. Your previous wallpaper is restored when you turn this off.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct WindowsPane: View {
    @ObservedObject var s = AppSettings.shared

    var body: some View {
        Form {
            Section("Dock previews") {
                Toggle("Show window previews when hovering Dock icons", isOn: $s.dockPreviewsEnabled)
                LabeledContent("Hover delay") {
                    Slider(value: $s.dockHoverDelay, in: 0...1, step: 0.05) { EmptyView() }
                    Text(String(format: "%.2fs", s.dockHoverDelay)).monospacedDigit().frame(width: 44)
                }
                Text("Click a preview to bring that window forward. The red and yellow buttons close or minimise it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Window switcher") {
                Toggle("Switch between windows with ⌥ Tab", isOn: $s.switcherEnabled)
                Text("Hold ⌥ and press Tab to move forward (add ⇧ to go back), then release ⌥ to switch. While the switcher is open, arrow keys move, Return switches, Esc cancels, W closes, M minimises and Q quits the app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct IntegrationsPane: View {
    @ObservedObject var s = AppSettings.shared
    @State private var cliStatus = ""
    private var exe: String { Bundle.main.executablePath ?? "/Applications/Inlet.app/Contents/MacOS/Inlet" }

    var body: some View {
        Form {
            Section("Local API") {
                Toggle("Accept activities on 127.0.0.1:\(String(ActivityServer.port))", isOn: $s.apiEnabled)
                HStack {
                    Button("Install the `inlet` command") { cliStatus = installCLI() }
                    Button("Copy API token") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ActivityServer.loadOrCreateToken(), forType: .string)
                        cliStatus = "Token copied. Send it as the X-Inlet-Token header."
                    }
                }
                if !cliStatus.isEmpty { Text(cliStatus).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            Section("Claude Code: approve from the notch") {
                Text("Add these hooks to ~/.claude/settings.json. If nobody answers on the island, Claude shows its usual prompt.")
                    .font(.caption).foregroundStyle(.secondary)
                Snippet(text: Self.claudeHooks)
            }
            Section("Codex") {
                Text("Add to ~/.codex/config.toml to get a live activity when a turn finishes.").font(.caption).foregroundStyle(.secondary)
                Snippet(text: "notify = [\"inlet\", \"hook\", \"codex\"]")
            }
            Section("Anything else") {
                Snippet(text: """
                inlet run --title "Tests" -- swift test
                inlet post --id deploy --title "Deploying" --state running --progress 0.3 --icon arrow.up.circle.fill
                inlet done --id deploy --title "Deployed" --subtitle "41s"
                inlet ask --title "Ship 2.45 to App Review?" --actions "Ship,Wait"
                curl -H "X-Inlet-Token: $(cat ~/Library/Application\\ Support/Inlet/token)" \\
                     -d '{"title":"Webhook fired","icon":"bolt.fill"}' localhost:7788/activity
                """)
            }
        }
        .formStyle(.grouped)
    }

    static let claudeHooks = """
    {
      "hooks": {
        "PermissionRequest": [{ "matcher": "*", "hooks": [{ "type": "command", "command": "inlet hook claude-permission", "timeout": 300 }] }],
        "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "inlet hook claude-start" }] }],
        "Notification": [{ "hooks": [{ "type": "command", "command": "inlet hook claude-notify" }] }],
        "Stop": [{ "hooks": [{ "type": "command", "command": "inlet hook claude-stop" }] }]
      }
    }
    """

    private func installCLI() -> String {
        let fm = FileManager.default
        let candidates = ["/opt/homebrew/bin", "/usr/local/bin", fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path]
        for dir in candidates {
            if dir.hasSuffix(".local/bin") { try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
            guard fm.isWritableFile(atPath: dir) else { continue }
            let link = "\(dir)/inlet"
            try? fm.removeItem(atPath: link)
            do {
                try fm.createSymbolicLink(atPath: link, withDestinationPath: exe)
                return "Installed \(link) → \(exe)" + (dir.hasSuffix(".local/bin") ? ". Make sure ~/.local/bin is on your PATH." : "")
            } catch { continue }
        }
        return "Couldn’t write to /opt/homebrew/bin, /usr/local/bin or ~/.local/bin."
    }
}

private struct Snippet: View {
    let text: String
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top) {
            Text(text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
            }
            .controlSize(.small)
        }
    }
}

struct BrowserPane: View {
    @ObservedObject var s = AppSettings.shared
    @ObservedObject var bridge = BrowserBridge.shared

    var body: some View {
        Form {
            Section("Inlet Bridge extension") {
                Toggle("Connect to YouTube and YouTube Music in the browser", isOn: $s.browserBridgeEnabled)
                LabeledContent("Connected") {
                    Text(bridge.connectedBrowsers.isEmpty ? "No browser yet" : bridge.connectedBrowsers.sorted().map(\.capitalized).joined(separator: ", "))
                        .foregroundStyle(bridge.connectedBrowsers.isEmpty ? .orange : .green)
                }
                Text("Adds YouTube Music’s Up Next queue (click to play), the real album art, Like, and Picture in Picture for any YouTube video to the island.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Firefox") {
                HStack {
                    Text("Open about:debugging → This Firefox → Load Temporary Add-on…, then choose manifest.json in this folder.")
                        .font(.callout)
                    Spacer()
                    Button("Show Folder") { reveal("firefox") }
                }
                Text("Release Firefox forgets temporary add-ons when it restarts. To keep it, sign it once as an unlisted add-on: `npx web-ext sign --channel=unlisted` in that folder with your addons.mozilla.org API key, then install the .xpi.")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section("Chrome") {
                HStack {
                    Text("Open chrome://extensions, turn on Developer mode, click Load unpacked and choose this folder. It stays installed.")
                        .font(.callout)
                    Spacer()
                    Button("Show Folder") { reveal("chrome") }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func reveal(_ browser: String) {
        BrowserBridge.shared.exportExtension()
        let dir = BrowserBridge.extensionDir.appendingPathComponent(browser)
        NSWorkspace.shared.activateFileViewerSelecting([dir.appendingPathComponent("manifest.json")])
    }
}
