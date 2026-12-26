// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// whether Artemis asks a site for its icon depends only on what was asked in the same profile, or the
    /// same incognito session, so the site can't recognise a visitor across them by the request it misses
    static func testFaviconPrivacy() async {
        let store = FaviconStore.shared
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let png = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
        let inline = png.flatMap { URL(string: "data:image/png;base64,\($0.base64EncodedString())") }
        func host(_ name: String) -> String { "favicon-\(name)-\(UUID().uuidString.prefix(8).lowercased()).selftest.example" }
        func asking(_ host: String) -> Bool { store.inFlight.contains { $0 == host || $0.hasSuffix("|" + host) } }
        func seed(_ host: String, isPrivate: Bool) async {
            store.update(host: host, declared: .init(icon: inline), profile: Profile.defaultID, isPrivate: isPrivate)
            await settle { store.icon(for: host) != nil && !asking(host) }
        }

        let seen = host("seen")
        await seed(seen, isPrivate: false)
        store.update(host: seen, declared: .init(icon: nil), profile: Profile.defaultID, isPrivate: true)
        record(
            "favicons: an icon the profile holds doesn't stop an incognito page asking its site",
            store.icon(for: seen) != nil && asking(seen))
        await settle { !asking(seen) }
        store.update(host: seen, declared: .init(icon: nil), profile: Profile.defaultID, isPrivate: false)
        record("favicons: a profile asks a site once a session", !asking(seen))

        let ghost = host("ghost")
        await seed(ghost, isPrivate: true)
        store.update(host: ghost, declared: .init(icon: nil), profile: Profile.defaultID, isPrivate: false)
        record(
            "favicons: an icon fetched in incognito doesn't stop the profile asking its site",
            store.icon(for: ghost) != nil && asking(ghost))
        await settle { !asking(ghost) }

        let other = host("other")
        await seed(other, isPrivate: false)
        store.update(host: other, declared: .init(icon: nil), profile: UUID(), isPrivate: false)
        record("favicons: one profile's icon doesn't stop another asking", asking(other))
        await settle { !asking(other) }

        // only raster formats are decoded in the app; a vector or document format is refused unread
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16" fill="red"/></svg>"#.utf8)
        let pdf = NSView(frame: NSRect(x: 0, y: 0, width: 16, height: 16)).dataWithPDF(inside: NSRect(x: 0, y: 0, width: 16, height: 16))
        var refused: [String] = []
        for (name, data, type) in [("svg", svg, "image/svg+xml"), ("pdf", pdf, "application/pdf")] {
            let named = host(name)
            store.update(
                host: named, declared: .init(icon: URL(string: "data:\(type);base64,\(data.base64EncodedString())")),
                profile: Profile.defaultID, isPrivate: true)
            await settle { !asking(named) }
            if store.icon(for: named) == nil { refused.append(name) }
        }
        let raster = host("raster")
        await seed(raster, isPrivate: true)
        record(
            "favicons: an svg or pdf icon is never decoded; a png is",
            refused == ["svg", "pdf"] && store.icon(for: raster) != nil, "refused \(refused)")

        let touchOnly = host("touch")
        store.update(host: touchOnly, declared: .init(touchIcon: inline), profile: Profile.defaultID, isPrivate: true)
        await settle(.seconds(10)) { store.icon(for: touchOnly) != nil && !asking(touchOnly) }
        record("favicons: a site with only an apple-touch-icon gets that icon", store.icon(for: touchOnly) != nil)

        let base = URL(string: "https://site.example/app/")
        let picked = FaviconStore.best(
            [
                .init(src: "16.png", sizes: "16x16"), .init(src: "vector.svg", sizes: "any"),
                .init(src: "mask.png", sizes: "128x128", purpose: "maskable"), .init(src: "plain.png"),
                .init(src: "192.png", sizes: "192x192", purpose: "any maskable"), .init(src: "512.png", sizes: "512x512"),
            ], relativeTo: base)
        record(
            "favicons: of a page's icons, the raster one sized nearest what's kept wins, never a vector or maskable one",
            picked?.absoluteString == "https://site.example/app/192.png"
                && FaviconStore.best([.init(src: "a.svg"), .init(src: "/b.ico")], relativeTo: base)?.absoluteString
                    == "https://site.example/b.ico",
            picked?.absoluteString ?? "none")
        let wild = ["\(Int.min)x\(Int.min)", "-1x-1", "0x0", "\(Int.max)x1", "99999999999999999999x1", "x", "any"].map { size in
            FaviconStore.best([.init(src: "wild.png", sizes: size), .init(src: "64.png", sizes: "64x64")], relativeTo: base)?.lastPathComponent ?? "none"
        }
        record("favicons: an icon with an impossible size is passed over", wild.allSatisfy { $0 == "64.png" }, wild.joined(separator: " "))
        // a manifest is fetched like any icon, so a data: one stands in for a site's
        func manifest(listing src: String) -> URL? {
            let json = Data(#"{"icons":[{"src":"\#(src)","sizes":"16x16"}]}"#.utf8)
            return URL(string: "data:application/manifest+json;base64,\(json.base64EncodedString())")
        }
        let onDisk = FileManager.default.temporaryDirectory.appendingPathComponent("favicon-selftest-\(UUID().uuidString).png")
        try? png?.write(to: onDisk)
        let listed = host("manifest"), local = host("local")
        store.update(host: listed, declared: .init(manifest: manifest(listing: inline?.absoluteString ?? "")), profile: Profile.defaultID, isPrivate: true)
        store.update(host: local, declared: .init(manifest: manifest(listing: onDisk.absoluteString)), profile: Profile.defaultID, isPrivate: true)
        await settle(.seconds(10)) { !asking(listed) && !asking(local) }
        try? FileManager.default.removeItem(at: onDisk)
        record(
            "favicons: a manifest's icon is fetched only from the web or inline, never from a local file",
            store.icon(for: listed) != nil && store.icon(for: local) == nil
                && FaviconStore.best([.init(src: "file:///etc/hosts"), .init(src: "ftp://site.example/i.png")], relativeTo: nil) == nil)

        let tile = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
            NSColor.systemOrange.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 16, dy: 16), xRadius: 20, yRadius: 20).fill()
            return true
        }
        let glyph = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 20, dy: 20)).fill()
            return true
        }
        let clear = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { _ in true }
        let cut = FaviconStore.cropped(tile)
        record(
            "favicons: an icon drawn inside a clear margin is cut to its tile, so it can fill a frame",
            cut.size == NSSize(width: 96, height: 96) && FaviconStore.cropped(clear) === clear, "\(cut.size)")
        record(
            "favicons: a cut tile reaches its edge; a cut glyph doesn't, so it keeps an inset",
            FaviconStore.isTile(cut) && !FaviconStore.isTile(FaviconStore.cropped(glyph)))

        let manifest = URL(string: "https://site.example/app.webmanifest")!
        let order = FaviconStore.sources(for: "site.example", declared: .init(manifest: manifest), isPrivate: true)
            .map(\.absoluteString)
        record(
            "favicons: a site's manifest and /apple-touch-icon.png are tried after its favicon.ico",
            order == ["https://site.example/favicon.ico", manifest.absoluteString, "https://site.example/apple-touch-icon.png"],
            order.joined(separator: " "))
    }

    /// `passwordiconshots`: the Passwords list in light and dark, its sites' icons inline or missing,
    /// written as PNGs to the bench dir
    static func stagePasswordIconShots(manager: TabManager) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "passwordiconshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        let store = PasswordStore.shared
        let scratch = Profile(name: "SelfTest Icon Shots", icon: "key.fill")
        BrowserCore.shared.profiles.append(scratch)
        defer {
            store.deleteAll(in: scratch.id)
            BrowserCore.shared.profiles.removeAll { $0.id == scratch.id }
        }
        func inline(_ draw: @escaping (NSRect) -> Void) -> URL? {
            NSImage(size: NSSize(width: 128, height: 128), flipped: false) { draw($0); return true }
                .tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
                .flatMap { URL(string: "data:image/png;base64,\($0.base64EncodedString())") }
        }
        let sites: [(host: String, icon: URL?)] = [
            ("inset-tile.example", inline { rect in
                NSColor.systemOrange.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 16, dy: 16), xRadius: 20, yRadius: 20).fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 44, dy: 44)).fill()
            }),
            ("full-bleed.example", inline { rect in
                NSColor.systemIndigo.setFill()
                rect.fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 36, dy: 36)).fill()
            }),
            ("dark-glyph.example", inline { rect in
                let path = NSBezierPath()
                path.move(to: NSPoint(x: rect.midX, y: rect.maxY - 12))
                path.line(to: NSPoint(x: rect.maxX - 12, y: rect.minY + 12))
                path.line(to: NSPoint(x: rect.minX + 12, y: rect.minY + 12))
                path.close()
                NSColor.black.setFill()
                path.fill()
            }),
            ("light-glyph.example", inline { rect in
                NSColor.white.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 20, dy: 20)).fill()
            }),
            ("wide-mark.example", inline { rect in
                NSColor.systemGreen.setFill()
                NSBezierPath(roundedRect: NSRect(x: 0, y: 44, width: rect.width, height: 40), xRadius: 8, yRadius: 8).fill()
            }),
            ("no-icon.example", nil),
        ]
        for site in sites {
            _ = store.save(origin: "https://\(site.host)", username: "fin@shots.example", password: "shots", in: scratch.id)
            if let icon = site.icon {
                FaviconStore.shared.update(host: site.host, declared: .init(icon: icon), profile: scratch.id, isPrivate: true)
            }
        }
        await settle { sites.allSatisfy { $0.icon == nil || FaviconStore.shared.icon(for: $0.host) != nil } }
        await yieldScreen(emit)
        var written: [String] = []
        for (name, look) in [("PasswordIcons-light", NSAppearance.Name.aqua), ("PasswordIcons-dark", .darkAqua)] {
            let host = NSHostingView(
                rootView: PasswordsSettings(profileID: scratch.id).environment(manager).environment(TooltipState())
                    .frame(width: 560, height: 560))
            let stand = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
            stand.appearance = NSAppearance(named: look)
            stand.contentView = host
            stand.center()
            NSApp.activate(ignoringOtherApps: true)
            stand.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1))
            let image = createImage?(.null, 1 << 3, CGWindowID(stand.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            let file = out.appending(path: name + ".png")
            if let png, (try? png.write(to: file)) != nil { written.append(file.path) }
            stand.orderOut(nil)
        }
        record(
            "password icon shots: the Passwords list, light and dark",
            written.count == 2 && sites.allSatisfy { $0.icon == nil || FaviconStore.shared.icon(for: $0.host) != nil },
            written.joined(separator: " "))
    }
}
#endif
