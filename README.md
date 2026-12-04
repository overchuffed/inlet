# Inlet

Inlet is a macOS menu bar app that turns the notch into a small control centre. It also adds live wallpapers, Dock window previews, a window switcher and a set of developer utilities.

It's a personal side project and isn't signed or notarized. Some features use private macOS APIs, so they may break with a future macOS update.

## What it does

### Notch island
- Hover over or click the notch and the island opens into a panel. Swipe down on the notch to open it, up to close it, and left or right to skip tracks.
- **Now Playing** works with any app that shows up in Control Center: Music, Spotify, Safari, Chrome, Firefox, YouTube Music and others.
  - Album art comes from the player. When the player doesn't send any, Inlet looks the cover up on iTunes Search.
  - When several players are active, they appear as switchable chips.
  - The panel has play/pause, skip, a progress bar and the source app's icon.
- **HUDs** appear for volume changes and for plugging the charger in or out.
- **Live activities** show in the notch's "ears" and in the expanded panel:
  - **Claude Code**: working, finished, and permission requests you can Allow or Deny from the notch. A request disappears on its own if you answer it in Claude instead.
  - **Codex / ChatGPT agent sessions**: read from Codex's local session logs.
  - **Xcode builds**: started, succeeded or failed, with error and warning counts. No setup needed.
  - **GitHub Actions** runs, through the `gh` CLI.
  - **Vercel** deployments, through the `vercel` CLI.
  - **iOS Simulator** boot and shutdown.
  - **Next meeting** countdown with a Join button (Calendar).
  - **Finished downloads**.
  - **Focus timer**.
- **Shelf**: drag files onto the notch to hold them there, then drag them out later.
- **AirDrop**:
  - Drop files, links, images or text on the AirDrop target.
  - AirDrop everything on the shelf in one go.
  - AirDrop whatever is on the clipboard.
- **Drives** pane:
  - Every mounted volume with a usage bar and its free space.
  - Eject one drive, or eject all.
  - Pin a drive to keep it in the list when it's unplugged.
  - Alerts when a drive connects, ejects or runs low.
- **Clean Up**:
  - Shows the size of Xcode DerivedData, unavailable simulators, simulator caches, old device support files, SwiftUI previews, SwiftPM and Homebrew caches, the npm cache, and old archives.
  - Nothing is deleted until you choose what to remove and press Clean.
- Keep-awake, clipboard history and CPU/memory readouts.

### Browser extension (YouTube and YouTube Music)
A small Chrome/Firefox extension that connects the browser to Inlet:
- **Up Next**: YouTube Music's queue, with album art. Click a track in the island to play it.
- Like the current track from the island.
- **Picture in Picture** for any YouTube video. Inlet captures just the video area of the browser window into a floating, resizable panel with playback controls.

### Live wallpapers
- Three built-in animated scenes (Aurora, Tide, Ember), or your own looping video.
- The scenes run entirely in Core Animation, so they use almost no CPU.
- Playback pauses when a window covers the screen, on battery, in Low Power Mode, or by hand.
- Optionally, Inlet sets a matching still image as the system wallpaper, so the Lock Screen and Mission Control match.

### Windows
- **Dock previews**: hover over a Dock icon to see that app's windows. Click a preview to bring the window forward; close or minimise it from the preview.
- **⌥Tab window switcher**: switches between windows rather than apps. Hold ⌥ and press Tab to step forward, add ⇧ to go back, then release ⌥ to switch.
  - While it's open: arrow keys move, Return switches, Esc cancels.
  - W closes the window, M minimises it and Q quits its app.

### Automation
A local API on `127.0.0.1:7788` and an `inlet` command. Every request needs a per-machine token.

```bash
inlet run --title "Tests" -- swift test         # shows the command running, then pass/fail
inlet post --id deploy --title "Deploying" --state running --progress 0.3
inlet done --id deploy --title "Deployed"
inlet ask --title "Ship it?" --actions "Ship,Wait"   # prints the button you pressed
inlet quit
```

To approve Claude Code requests from the notch, add these hooks to `~/.claude/settings.json`:

```json
{ "hooks": {
  "PermissionRequest": [{ "matcher": "*", "hooks": [{ "type": "command", "command": "inlet hook claude-permission", "timeout": 60 }] }],
  "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "inlet hook claude-start" }] }],
  "Notification":     [{ "hooks": [{ "type": "command", "command": "inlet hook claude-notify" }] }],
  "Stop":             [{ "hooks": [{ "type": "command", "command": "inlet hook claude-stop" }] }]
} }
```

## Inspired by

Inlet is an original app, and it contains no code or assets from these apps. Each of them is a polished, supported product.

| App | What Inlet borrows the idea of |
|---|---|
| [Alcove](https://tryalcove.com) | The notch "Dynamic Island": HUDs, now playing, live activities, swipe gestures |
| [Backdrop](https://cindori.com/backdrop) | Live wallpapers that pause when covered, on battery, or in Low Power Mode |
| [DockDoor](https://dockdoor.net) | Dock window previews and the ⌥Tab window switcher |
| [Vorssaint](https://github.com/vorssaint/vorssaint-utils) | Bundling small utilities (keep-awake, clipboard history, system stats, cleanup) behind one app |
| [Menu Drop](https://sindresorhus.com/menu-drop) | AirDrop by dropping onto the menu bar, and AirDropping the clipboard |
| [DiskView](https://apps.apple.com/app/diskview/id6627346631) | Mounted drives with free space, eject and pinning |

## Build and run

Requirements: an Apple silicon Mac, macOS 14 or later, and the Xcode command-line tools.

```bash
./build.sh
```

This builds the app, signs it with your Apple Development certificate if you have one (otherwise ad hoc), installs it to `~/Applications/Inlet.app` and launches it.

Permissions, all granted in System Settings → Privacy & Security:
- **Accessibility**: the window switcher, Dock previews, and focusing or closing windows.
- **Screen Recording**: window thumbnails, and Picture in Picture.
- **Calendar, Downloads, and Automation for Music/Spotify**: macOS asks the first time each feature is used.

To install the browser extension, open Settings → Browser and click Show Folder:
- **Chrome**: go to chrome://extensions, turn on Developer mode, click Load unpacked and choose the folder.
- **Firefox**: go to about:debugging, choose Load Temporary Add-on and pick `manifest.json`.

## How it works
- **Notch island:** a transparent non-activating panel above the menu bar, drawn in SwiftUI.
- **Now Playing:** read from the private MediaRemote framework. macOS only lets Apple-signed processes use MediaRemote, so a small dylib is loaded into `/usr/bin/perl` and talks to the app over pipes.
- **Windows:** window lists come from ScreenCaptureKit and Accessibility, and thumbnails from `SCScreenshotManager`.
- **⌥Tab switcher:** a `CGEventTap` intercepts the shortcut.
- **Browser extension:** connects to Inlet over a local WebSocket on `127.0.0.1:7789`.

Nothing leaves your Mac except iTunes Search lookups for missing album art, which you can turn off in Settings.

## License

MIT. See [LICENSE](LICENSE).
