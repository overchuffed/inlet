import AppKit
import SwiftUI

@MainActor
enum PreviewRenderer {
    static func run(_ dir: String) -> Int32 {
        _ = NSApplication.shared
        AppSettings.shared.islandSounds = false
        defer { UserDefaults.standard.removeObject(forKey: "islandSounds") }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let screen = IslandController.preferredScreen()
        let store = ActivityStore.shared
        _ = NowPlaying.shared
        RunLoop.main.run(until: Date().addingTimeInterval(4))

        func shot(_ name: String, _ model: IslandModel) {
            model.refresh()
            let view = ZStack(alignment: .top) {
                LinearGradient(colors: [Color(white: 0.55), Color(white: 0.35)], startPoint: .top, endPoint: .bottom)
                IslandView(model: model)
            }
            .frame(width: 1040, height: 300)
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: out.appendingPathComponent("\(name).png"))
            }
        }

        let m = IslandModel(screen: screen)
        shot("1-idle", m)
        store.upsert(Activity(id: "x", title: "Building MyApp", subtitle: "Xcode", icon: "hammer.fill", tint: "blue", state: .running, source: "Xcode"))
        shot("2-ears-running", m)
        m.show(.volume(0.62, false))
        shot("3-hud-volume", m)
        m.show(.power(84, true))
        shot("4-hud-power", m)
        store.upsert(Activity(id: "y", title: "Claude finished", subtitle: "MyApp", icon: "asterisk", tint: "orange", state: .success, source: "Claude"))
        m.expanded = true
        shot("5-expanded", m)
        m.expanded = false
        store.ask(Ask(id: "a", title: "Claude wants to use Bash", subtitle: "MyApp",
                      detail: "xcodebuild -scheme MyApp -destination 'platform=iOS Simulator,name=iPhone 17' build",
                      icon: "asterisk", source: "Claude", actions: ["Allow", "Deny"], deadline: Date().addingTimeInterval(90)) { _ in }, timeout: 90)
        shot("6-ask", m)
        Drives.shared.refresh()
        do {
            let v = VStack(alignment: .leading, spacing: 10) { DrivesList(); ShelfView(model: m, targeted: false) }
                .padding(16).frame(width: 420).background(Color.black).environment(\.colorScheme, .dark).foregroundStyle(.white)
            let r = ImageRenderer(content: v); r.scale = 2
            if let img = r.nsImage, let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: out.appendingPathComponent("7-drives.png"))
            }
        }

        for scene in [WallpaperController.Scene.aurora, .tide, .ember] {
            let b = CGRect(x: 0, y: 0, width: 1512, height: 982)
            let layer = Scenes.make(scene, bounds: b, scale: 1)
            guard let ctx = CGContext(data: nil, width: Int(b.width), height: Int(b.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            layer.render(in: ctx)
            if let cg = ctx.makeImage(), let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                try? png.write(to: out.appendingPathComponent("wallpaper-\(scene.rawValue).png"))
            }
        }
        print("Wrote previews to \(out.path)")
        return 0
    }
}
