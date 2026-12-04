import AppKit
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

enum AX {
    static func value(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v
    }

    static func string(_ el: AXUIElement, _ name: String) -> String? { value(el, name) as? String }
    static func bool(_ el: AXUIElement, _ name: String) -> Bool? { (value(el, name) as? NSNumber)?.boolValue }
    static func elements(_ el: AXUIElement, _ name: String) -> [AXUIElement] { (value(el, name) as? [AXUIElement]) ?? [] }

    static func point(_ el: AXUIElement, _ name: String) -> CGPoint? {
        guard let v = value(el, name), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    static func size(_ el: AXUIElement, _ name: String) -> CGSize? {
        guard let v = value(el, name), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = point(el, kAXPositionAttribute), let s = size(el, kAXSizeAttribute) else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func windowID(_ el: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(el, &id) == .success && id != 0 ? id : nil
    }

    static func windows(pid: pid_t) -> [(CGWindowID, AXUIElement)] {
        let app = AXUIElementCreateApplication(pid)
        return elements(app, kAXWindowsAttribute).compactMap { el in windowID(el).map { ($0, el) } }
    }

    static func window(id: CGWindowID, pid: pid_t) -> AXUIElement? {
        windows(pid: pid).first { $0.0 == id }?.1
    }

    static func toAX(_ p: NSPoint) -> CGPoint {
        let h = NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: p.x, y: h - p.y)
    }

    static func fromAX(_ r: CGRect) -> NSRect {
        let h = NSScreen.screens.first?.frame.maxY ?? 0
        return NSRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }
}

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }

    @discardableResult
    static func requestAccessibility() -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static func requestScreenRecording() { CGRequestScreenCaptureAccess() }

    static func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
