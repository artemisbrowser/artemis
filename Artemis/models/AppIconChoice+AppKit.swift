// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit

/// any choice but the bundled one is written onto the app bundle as a Finder custom icon
extension AppIconChoice {
    /// what the bundle's custom icon was last written as: "<choice>-<dark>", "" for none
    private static let writtenKey = "appIconWritten"

    /// the 256 px preview the app ships, whose full render is `AppIconAddons.data`; the full render if it `shipsWhole`
    func image(dark: Bool) -> NSImage? {
        NSImage(named: "icon-\(rawValue)-\(dark ? "dark" : "light")")
    }

    /// the icon style in System Settings › Appearance, which can differ from the system's
    static var iconsAreDark: Bool {
        let theme = UserDefaults.standard.string(forKey: "AppleIconAppearanceTheme") ?? ""
        if theme.hasSuffix("Dark") { return true }
        if theme.hasSuffix("Light") { return false }
        return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// shows the choice in the running Dock tile, and on disk for Finder and a quit Dock; a choice
    /// whose render isn't downloaded shows the bundled icon until it is
    static func apply() {
        let choice = current, dark = iconsAreDark
        let downloads = choice != bundled && !choice.shipsWhole
        let data = downloads ? AppIconAddons.data(choice, dark: dark) : nil
        if downloads, data == nil {
            Task { if await AppIconAddons.shared.fetch(choice), current == choice { apply() } }
        }
        let image = choice.shipsWhole ? choice.image(dark: dark) : data.flatMap(NSImage.init(data:))
        NSApp.applicationIconImage = image

        let bundle = Bundle.main.bundlePath
        let stamp = image == nil ? "" : "\(choice.rawValue)-\(dark)"
        // an update replaces the bundle and drops the custom icon with it
        let onDisk = FileManager.default.fileExists(atPath: bundle + "/Icon\r")
            ? UserDefaults.standard.string(forKey: writtenKey) ?? "?" : ""
        guard onDisk != stamp else { return }
        // each icns slot (16–512 pt, @1x and @2x) needs a rep drawn at its own size: the asset's
        // lone 1024 px rep handed to every slot makes IconServices log a fault
        let icon = image.map { image in
            NSImage(size: NSSize(width: 512, height: 512), flipped: false) { image.draw(in: $0); return true }
        }
        guard NSWorkspace.shared.setIcon(icon, forFile: bundle, options: []) else { return }
        UserDefaults.standard.set(stamp, forKey: writtenKey)
        NSWorkspace.shared.noteFileSystemChanged(bundle)
        DistributedNotificationCenter.default().postNotificationName(
            changedNotification, object: bundle, deliverImmediately: true)
    }
}
