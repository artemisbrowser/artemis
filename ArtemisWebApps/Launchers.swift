// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import AppKit
import UniformTypeIdentifiers

@_cdecl("artemisAddon") public func artemisAddon() -> AnyClass { Launchers.self }

/// writes each launcher around a copy of ArtemisAppShim, which this bundle carries, and speaks the shim's protocol
final class Launchers: ArtemisAddon, WebAppLaunchers {
    var quitFromDock: ((UUID) -> Void)?

    private let host = Bundle.main.bundleIdentifier ?? "dev.findles.Artemis"
    private let shim = Bundle(for: Launchers.self).bundleURL.appending(path: "Contents/Helpers/ArtemisAppShim")
    /// raised when the shim's protocol changes, so older launchers are rewritten
    private let version = 1
    private var observer: NSObjectProtocol?

    override func start(_ host: AddonHost) {
        observer = DistributedNotificationCenter.default().addObserver(forName: event("quit"), object: nil, queue: .main) {
            note in
            let id = (note.object as? String).flatMap(UUID.init)
            MainActor.assumeIsolated {
                if let id { self.quitFromDock?(id) }
            }
        }
    }

    /// no launcher outlives the add-on's removal
    override func stop() {
        observer.map(DistributedNotificationCenter.default().removeObserver)
        for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier?.hasPrefix("\(host).app.") == true {
            app.forceTerminate()
        }
    }

    func write(_ bundle: URL, id: UUID, name: String, icon: NSImage) {
        let contents = bundle.appending(path: "Contents")
        let fm = FileManager.default
        guard (try? fm.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)) != nil,
            (try? fm.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)) != nil
        else { return }
        let executable = contents.appending(path: "MacOS/launch")
        // rewritten in place: a running launcher's open of its own bundle must never find it missing
        try? fm.removeItem(at: executable)
        try? fm.copyItem(at: shim, to: executable)
        let info: [String: Any] = [
            "CFBundleExecutable": "launch",
            "CFBundleIdentifier": bundleID(id),
            "CFBundleName": name,
            "CFBundleIconFile": "AppIcon",
            "CFBundlePackageType": "APPL",
            "NSHighResolutionCapable": true,
            "ArtemisAppID": id.uuidString,
            "ArtemisHost": host,
            "ArtemisShim": version,
        ]
        (info as NSDictionary).write(to: contents.appending(path: "Info.plist"), atomically: true)
        try? Self.png(icon)?.write(to: contents.appending(path: "Resources/icon.png"))
        Self.writeICNS(icon, to: contents.appending(path: "Resources/AppIcon.icns"))
        let sign = Process()
        sign.executableURL = URL(filePath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", bundle.path]
        sign.standardError = FileHandle.nullDevice
        try? sign.run()
        sign.waitUntilExit()
        NSWorkspace.shared.noteFileSystemChanged(bundle.path)
    }

    func isCurrent(_ bundle: URL) -> Bool {
        (NSDictionary(contentsOf: bundle.appending(path: "Contents/Info.plist"))?["ArtemisShim"] as? Int ?? 0) >= version
    }

    /// its own PNG, else the Finder icon an older Artemis set
    func icon(of bundle: URL) -> NSImage? {
        if let png = NSImage(contentsOf: bundle.appending(path: "Contents/Resources/icon.png")) { return png }
        guard FileManager.default.fileExists(atPath: bundle.appending(path: "Icon\r").path) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: bundle.path)
        icon.size = NSSize(width: 1024, height: 1024)
        return icon
    }

    func launch(_ bundle: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
    }

    /// a launcher has nothing to save, and a signal needs no Apple Events consent
    func quit(_ id: UUID) {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID(id)).forEach { $0.forceTerminate() }
    }

    func isRunning(_ id: UUID) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID(id)).isEmpty }

    func badge(_ id: UUID, _ label: String?) { post("badge", id, ["badge": label ?? ""]) }

    func iconChanged(_ id: UUID) { post("icon", id) }

    private func bundleID(_ id: UUID) -> String { "\(host).app.\(id.uuidString)" }

    /// must match the names ArtemisAppShim listens for
    private func event(_ name: String) -> Notification.Name { Notification.Name("\(host).webapp.\(name)") }

    private func post(_ name: String, _ id: UUID, _ info: [String: String]? = nil) {
        DistributedNotificationCenter.default().postNotificationName(
            event(name), object: id.uuidString, userInfo: info, deliverImmediately: true)
    }

    private static func png(_ icon: NSImage) -> Data? {
        rendered(icon, pixels: 1024).map { NSBitmapImageRep(cgImage: $0) }?.representation(using: .png, properties: [:])
    }

    /// each icns slot wants a rep drawn at its own size
    private static func writeICNS(_ icon: NSImage, to url: URL) {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.icns.identifier as CFString, 4, nil)
        else { return }
        for (pixels, dpi) in [(256, 72), (512, 72), (512, 144), (1024, 144)] {
            guard let image = rendered(icon, pixels: pixels) else { continue }
            CGImageDestinationAddImage(
                destination, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        }
        CGImageDestinationFinalize(destination)
    }

    private static func rendered(_ icon: NSImage, pixels: Int) -> CGImage? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}
