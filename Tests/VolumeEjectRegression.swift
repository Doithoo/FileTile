import AppKit
import SwiftUI

extension Regression {
    /// Opt-in real device test. Only the image created here can become the click target.
    static func volumeEjectTests(_ root: URL) async throws {
        let name = "FileTile-Eject-" + UUID().uuidString.prefix(8)
        let volume = URL(fileURLWithPath: "/Volumes/" + name, isDirectory: true)
        let image = root.appending(path: "eject-fixture.dmg")
        func hdi(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw FileOperationSafety.failure("Disk image fixture failed") }
        }
        try hdi(["create", "-quiet", "-size", "16m", "-fs", "HFS+", "-volname", name, image.path])
        try hdi(["attach", "-noautoopen", "-quiet", "-mountpoint", volume.path, image.path])
        defer { if fm.fileExists(atPath: volume.path) { try? hdi(["detach", volume.path]) } }
        let held = try file(volume, "held-open.txt")
        let app = AppModel(), other = AppModel()
        defer { app.stop(); other.stop() }
        let pane = app.active, otherPane = other.active
        pane.navigate(to: root); otherPane.navigate(to: volume)
        UserDefaults.standard.set("Devices,Favorites,Cloud,Shared,Searches,Tags", forKey: "sidebarOrder")
        UserDefaults.standard.set("Favorites,Cloud,Shared,Searches,Tags", forKey: "sidebarCollapsed")
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 250, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: SidebarView(app: app))
        window.contentView = host; window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        func target(_ view: NSView) -> ToolbarHelpView? {
            if let v = view as? ToolbarHelpView, v.toolTip == "Eject " + name { return v }
            return view.subviews.lazy.compactMap(target).first
        }
        func click() throws {
            guard let v = target(host), !v.bounds.isEmpty else { throw FileOperationSafety.failure("Missing fixture eject control") }
            let point = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!)
            }
        }
        try await until("fixture disk row") { target(host) != nil }
        let handle = try FileHandle(forWritingTo: held)
        defer { try? handle.close() }
        try click()
        try await until("busy volume error") { app.alert != nil }
        try check(app.alert?.contains(name) == true && fm.fileExists(atPath: held.path)
                  && otherPane.currentURL.path == volume.path && pane.currentURL.path == root.path,
                  "clicking eject on a busy device reports its error without navigating either window")
        try handle.close(); app.alert = nil
        try await until("eject enabled again") { !VolumeEjection.shared.isPending(volume) }
        try click()
        try await until("fixture unmounted and system eject completed") {
            !VolumeEjection.shared.isPending(volume) && !fm.fileExists(atPath: volume.path) && target(host) == nil
        }
        try check(app.alert == nil && otherPane.currentURL.path == fm.homeDirectoryForCurrentUser.path
                  && pane.currentURL.path == root.path,
                  "sidebar mouse click unmounts the disk, removes its row, and only redirects its open tabs")
    }
}
