import Foundation
import Combine

@propertyWrapper
struct Pref<T> {
    let key: String
    let defaultValue: T

    init(_ key: String, _ defaultValue: T) {
        self.key = key
        self.defaultValue = defaultValue
    }

    static subscript<O: ObservableObject>(
        _enclosingInstance object: O,
        wrapped wrappedKeyPath: ReferenceWritableKeyPath<O, T>,
        storage storageKeyPath: ReferenceWritableKeyPath<O, Pref<T>>
    ) -> T where O.ObjectWillChangePublisher == ObservableObjectPublisher {
        get {
            let p = object[keyPath: storageKeyPath]
            return UserDefaults.standard.object(forKey: p.key) as? T ?? p.defaultValue
        }
        set {
            object.objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: object[keyPath: storageKeyPath].key)
        }
    }

    @available(*, unavailable, message: "Pref must live in an ObservableObject class")
    var wrappedValue: T {
        get { fatalError() }
        set { fatalError() }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Pref("islandEnabled", true) var islandEnabled: Bool
    @Pref("islandHoverExpand", true) var islandHoverExpand: Bool
    @Pref("islandHUDs", true) var islandHUDs: Bool
    @Pref("islandNowPlaying", true) var islandNowPlaying: Bool
    @Pref("islandBattery", true) var islandBattery: Bool
    @Pref("islandSounds", true) var islandSounds: Bool
    @Pref("calendarEnabled", false) var calendarEnabled: Bool
    @Pref("downloadsEnabled", false) var downloadsEnabled: Bool
    @Pref("xcodeEnabled", true) var xcodeEnabled: Bool
    @Pref("apiEnabled", true) var apiEnabled: Bool
    @Pref("artworkLookup", true) var artworkLookup: Bool
    @Pref("codexEnabled", true) var codexEnabled: Bool
    @Pref("browserBridgeEnabled", true) var browserBridgeEnabled: Bool

    @Pref("wallpaperEnabled", true) var wallpaperEnabled: Bool
    @Pref("wallpaperScene", "aurora") var wallpaperScene: String
    @Pref("wallpaperVideo", "") var wallpaperVideo: String
    @Pref("wallpaperPauseOnBattery", false) var wallpaperPauseOnBattery: Bool
    @Pref("wallpaperPauseLowPower", true) var wallpaperPauseLowPower: Bool
    @Pref("wallpaperPauseCovered", true) var wallpaperPauseCovered: Bool
    @Pref("wallpaperSetStill", false) var wallpaperSetStill: Bool

    @Pref("dockPreviewsEnabled", true) var dockPreviewsEnabled: Bool
    @Pref("dockHoverDelay", 0.3) var dockHoverDelay: Double
    @Pref("switcherEnabled", true) var switcherEnabled: Bool

    @Pref("clipboardEnabled", true) var clipboardEnabled: Bool

    @Pref("onboarded", false) var onboarded: Bool
}
