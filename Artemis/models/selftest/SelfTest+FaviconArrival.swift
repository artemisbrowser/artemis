// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// a declared icon shows while the page's images still load; one replaced meanwhile is never drawn
    static func testFaviconArrival(manager: TabManager) async {
        let store = FaviconStore.shared
        func png(_ colour: NSColor) -> Data {
            let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
                colour.setFill()
                rect.fill()
                return true
            }
            return image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) ?? Data()
        }
        let red = png(.red), blue = png(.blue)
        guard let server = LiveLoopback(reply: { path, _ in
            var (type, body) = ("text/html", Data())
            switch path {
            case "/declares": body = Data("<!doctype html><title>declares</title><link rel=icon href=/red.png><p>text<img src=/slow.png>".utf8)
            case "/adds":
                body = Data("<!doctype html><title>adds</title><p>text<img src=/slow.png onload=\"document.head.insertAdjacentHTML('beforeend','<link rel=icon href=/blue.png>')\">".utf8)
            case "/red.png": (type, body) = ("image/png", red)
            case "/late-red.png":
                Thread.sleep(forTimeInterval: 1)
                (type, body) = ("image/png", red)
            case "/slow.png":
                Thread.sleep(forTimeInterval: 3)
                (type, body) = ("image/png", red)
            default: (type, body) = ("image/png", blue)
            }
            return Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
        })
        else { return record("favicon arrival: a server", false) }
        defer { server.close() }
        func isRed(_ host: String) -> Bool? {
            guard let data = store.icon(for: host)?.tiffRepresentation, let colour = NSBitmapImageRep(data: data)?.colorAt(x: 8, y: 8) else { return nil }
            return colour.redComponent > colour.blueComponent
        }
        func open(_ host: String, _ path: String) -> BrowserTab { manager.newTab(url: URL(string: "http://\(host):\(server.port)\(path)")!, select: false) }
        func name() -> String { "icon-\(UUID().uuidString.prefix(8).lowercased()).localhost" }

        let early = name(), tab = open(early, "/declares")
        tab.activateIfNeeded()
        await settle(.seconds(10)) { store.icon(for: early) != nil }
        record("favicon arrival: a declared icon shows while the page still loads", isRed(early) == true && tab.isLoading, "red \(String(describing: isRed(early))) loading \(tab.isLoading)")
        manager.close(tab)

        let scripted = name(), adds = open(scripted, "/adds")
        adds.activateIfNeeded()
        await settle(.seconds(10)) { !adds.isLoading && store.icon(for: scripted) != nil }
        record("favicon arrival: a page naming no icon isn't asked for one before its scripts have run", isRed(scripted) == false && !server.heads.contains { $0.hasPrefix("GET /favicon.ico") })
        manager.close(adds)

        let swapped = name(), root = "http://127.0.0.1:\(server.port)"
        store.update(host: swapped, declared: .init(icon: URL(string: root + "/late-red.png")), profile: Profile.defaultID, isPrivate: true)
        store.update(host: swapped, declared: .init(icon: URL(string: root + "/blue.png")), profile: Profile.defaultID, isPrivate: true)
        var drawn: [Bool] = []
        for _ in 0..<150 where drawn.last != false {
            if let red = isRed(swapped), drawn.last != red { drawn.append(red) }
            try? await Task.sleep(for: .milliseconds(20))
        }
        record("favicon arrival: an icon replaced while it loads is never drawn", drawn == [false], "\(drawn)")
    }
}
#endif
