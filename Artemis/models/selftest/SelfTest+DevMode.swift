// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// Developer mode: a local dev server's page starts with the console scripts and its tab carries the
    /// bar's state; a page on any other host is left untouched
    static func testDevMode(manager: TabManager) async {
        func local(_ url: String) -> Bool { DevMode.isLocal(URL(string: url)) }
        record(
            "devmode: loopback and .local hosts are local, a private address only with a port",
            [
                "http://localhost:3000/", "https://app.localhost/", "http://127.0.0.1:8080/x", "http://[::1]:5173/",
                "http://mac.local/", "http://192.168.1.4:3000/", "https://10.0.0.2:8443/", "http://172.20.1.1:4000/",
            ].allSatisfy(local)
                && ![
                    "https://example.com/", "http://192.168.1.4/", "http://172.32.0.1:3000/", "http://8.8.8.8:3000/",
                    "http://localhost.example.com/", "file:///tmp/index.html", "about:blank",
                ].contains(where: local))
        record(
            "devmode: the count reads as words",
            DevBar.summary(errors: 1, warnings: 2) == "1 error, 2 warnings"
                && DevBar.summary(errors: 0, warnings: 1) == "1 warning"
                && DevBar.summary(errors: 0, warnings: 0) == "Console: no errors or warnings")

        let page = """
            <html><body><script>console.error('boom', {a: 1}); console.warn('careful'); console.warn('careful')</script>
            <script>undefinedFunction()</script><img src="/missing.png">
            <style>@media (max-width: 599px){body{margin:0}} @media (min-width: 600px){body{margin:0}} @media print{p{margin:0}}
            @supports (display: grid){@media (width >= 56.25em){body{margin:1px} @media (min-width: 1200px){p{margin:1px}}}}
            @container (min-width: 300px){p{margin:2px}} @media (400px <= width <= 1000px){p{margin:3px}}
            @media (max-width: calc(640px - 1px)){p{margin:4px}} @media (min-width: 10px){p{margin:5px}}</style>
            </body></html>
            """
        guard let served = serveLoopback(page) else { return record("devmode: serves its page", false) }
        let selected = manager.selectedTabID
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        defer {
            close(served.socket)
            manager.selectedTabID = selected
            manager.close(tab)
            UserDefaults.standard.removeObject(forKey: DevMode.enabledKey)
            DevMode.enabledChanged()
        }
        func counts() -> String {
            DevBar.summary(
                errors: tab.devLog.reduce(0) { $0 + ($1.isError ? $1.count : 0) },
                warnings: tab.devLog.reduce(0) { $0 + ($1.isError ? 0 : $1.count) })
        }
        func log() -> String { DevMode.transcript(tab.devLog) }
        func native() async -> Bool {
            (try? await tab.webView.evaluateJavaScript("console.error.toString().includes('[native code]')")) as? Bool == true
        }
        await settle(.seconds(8)) { counts() == "3 errors, 2 warnings" }
        record(
            "devmode: a local page's console errors, uncaught errors, failed loads and warnings are counted",
            counts() == "3 errors, 2 warnings" && tab.devLog.count == 4, log())
        record(
            "devmode: an entry carries its text and where it came from",
            tab.devLog.contains { $0.text == #"boom {"a":1}"# && $0.source.hasPrefix("127.0.0.1:\(served.port):") }
                && tab.devLog.contains { $0.text.contains("undefinedFunction") }
                && tab.devLog.contains { $0.text.hasPrefix("Failed to load") && $0.source == "img" }
                && tab.devLog.contains { $0.text == "careful" && $0.count == 2 }, log())

        _ = try? await tab.webView.evaluateJavaScript("console.error('late'); 0")
        await settle { counts() == "4 errors, 2 warnings" }
        record("devmode: the count is live", counts() == "4 errors, 2 warnings", counts())
        tab.devViewport = CGSize(width: 320, height: 480)
        let logged = tab.devLog.count
        _ = try? await tab.webView.evaluateJavaScript("location.href = 'artemis-selftest-nothing:x'; 0")
        try? await Task.sleep(for: .milliseconds(600))
        let held = (tab.devViewport, tab.devLog.count, tab.isDevPage)
        tab.devViewport = nil
        record(
            "devmode: a link the tab doesn't follow leaves the page's viewport and console as they were",
            held.0 != nil && held.1 == logged && held.2, "\(held), \(logged) rows before")
        let toasted = tab.devToast
        tab.devOpen = .console
        tab.devToast = nil
        _ = try? await tab.webView.evaluateJavaScript("console.error('late'); 0")
        await settle { counts() == "5 errors, 2 warnings" }
        record(
            "devmode: a new error is spelt out beside the count, unless the console panel is open",
            toasted?.text == "late" && toasted?.isError == true && tab.devToast == nil && counts() == "5 errors, 2 warnings",
            "\(String(describing: toasted)), then \(String(describing: tab.devToast))")
        tab.devOpen = nil
        _ = try? await tab.webView.evaluateJavaScript(
            """
            fetch('http://127.0.0.1:1/api/jars', {method: 'POST'}).catch(function(){});
            var x = new XMLHttpRequest(); x.open('GET', 'http://127.0.0.1:1/api/lids'); x.send(); 0
            """)
        await settle(.seconds(8)) { counts() == "7 errors, 2 warnings" }
        record(
            "devmode: a fetch and an XMLHttpRequest that fail are counted with their method and url",
            tab.devLog.contains { $0.text == "POST http://127.0.0.1:1/api/jars failed" && $0.source == "fetch" }
                && tab.devLog.contains { $0.text == "GET http://127.0.0.1:1/api/lids failed" && $0.source == "xhr" }, log())
        let shown = { (filter: DevMode.Filter, query: String) in DevMode.rows(tab.devLog, filter, matching: query).map(\.text) }
        record(
            "devmode: the console filters by errors, warnings and failed requests, and by text in a message or its source",
            shown(.all, "").count == 7 && shown(.errors, "").count == 3 && shown(.warnings, "") == ["careful"]
                && shown(.requests, "").count == 3 && shown(.requests, "").allSatisfy { $0.contains("fail") || $0.hasPrefix("Failed") }
                && shown(.all, "LIDS").count == 1 && shown(.all, "xhr").count == 1 && shown(.errors, "lids").isEmpty,
            "all \(shown(.all, "").count), errors \(shown(.errors, "")), requests \(shown(.requests, ""))")

        do {
            let all = Devices.all, newest = all.filter(\.isNewest), range = DevMode.viewportRange
            let odd = all.filter {
                $0.name.isEmpty || $0.brand.isEmpty || !range.contains($0.size.width) || !range.contains($0.size.height)
                    || !(1...4).contains($0.ratio) || !(2007...2026).contains($0.year)
            }
            let twice = Dictionary(grouping: all, by: \.name).filter { $0.value.count > 1 }.keys.sorted()
            record(
                "devmode: every catalogue device has a name, a brand, a size a viewport can take and a pixel ratio from 1 to 4, none twice",
                all.count > 400 && odd.isEmpty && twice.isEmpty, "\(all.count) devices; odd \(odd.map(\.name).prefix(5)); twice \(twice.prefix(5))")
            record(
                "devmode: the newest devices are one per brand and kind, across the major brands",
                Set(newest.map { "\($0.brand) \($0.kind)" }).count == newest.count
                    && Set(["Apple", "Samsung", "Google"]).isSubset(of: Set(newest.map(\.brand))),
                newest.map(\.name).joined(separator: ", "))
            let pixels = Devices.matching("pixel pro", brand: "Google", kind: .phone)
            record(
                "devmode: the device list filters by words, brand, kind and year, newest first",
                !pixels.isEmpty && pixels.allSatisfy { $0.brand == "Google" && $0.kind == .phone && $0.name.lowercased().contains("pro") }
                    && pixels.map(\.year) == pixels.map(\.year).sorted(by: >) && Devices.matching("", year: 2019).allSatisfy { $0.year == 2019 }
                    && Devices.matching("no such device").isEmpty,
                "\(pixels.count) Pixel Pro phones, first \(pixels.first?.name ?? "none")")
        }
        let inspector = DevMode.inspector(of: tab.webView)
        let hadInspector = Addons.added.contains(.devTools)
        if !hadInspector { await Addons.shared.install(.devTools) }
        defer { if !hadInspector { Addons.shared.uninstall(.devTools) } }
        if let plugin = AddonPlugins.shared.commands.first(where: { $0.id == "devtools.inspector" }), let host = tab.webView.superview {
            manager.selectedTabID = tab.id
            try? await Task.sleep(for: .seconds(1))
            let page = tab.webView, before = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber)), whole = page.frame
            func dock() -> NSView? { host.subviews.first { $0.className.hasPrefix("WKInspector") } }
            plugin.command.run(page)
            var strays: Set<String> = [], docked = -1
            for tick in 0..<150 {
                try? await Task.sleep(for: .milliseconds(20))
                strays.formUnion(NSApp.windows.filter { $0.isVisible && !before.contains($0.windowNumber) }.map(\.className))
                if docked < 0, dock() != nil, page.frame.height < whole.height - 50 { docked = tick * 20 }
            }
            let under = dock()?.frame ?? .zero, above = page.frame
            record(
                "devmode: the Web Inspector opens docked under the page, with no window of its own on screen at any moment",
                strays.isEmpty && docked >= 0 && under.minY == host.bounds.minY && under.width == host.bounds.width
                    && above.minY == under.maxY && above.maxY == host.bounds.maxY && above.width == host.bounds.width,
                "docked at \(docked) ms; windows \(strays.sorted()); page \(above), inspector \(under) in \(host.bounds)")
            host.needsLayout = true
            tab.devViewport = CGSize(width: 320, height: 100)
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(400))
            let staged = page.frame, strip = dock()?.frame ?? .zero
            tab.devViewport = nil
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(400))
            record(
                "devmode: beside a docked inspector a viewport stays on what is left of the card, and Fit Window fills it",
                staged.size == CGSize(width: 320, height: 100) && staged.minY >= strip.maxY && abs(staged.midX - host.bounds.midX) <= 0.5
                    && strip == under && page.frame == above,
                "viewport \(staged) over \(strip); fit \(page.frame)")
            plugin.command.run(page)
            await settle(.seconds(5)) { page.frame == whole }
            record("devmode: closing the inspector gives the page its card back", page.frame == whole && dock()?.isHidden != false, "\(page.frame) of \(whole)")
        } else {
            record("devmode: the Web Inspector opens docked under the page, with no window of its own on screen at any moment", false, "no inspector command")
        }
        // the records below lay the page out in hosts of their own: a blank tab shown in its space keeps every browser window off it
        let aside = manager.newTab(opensBar: false)
        defer { manager.close(aside) }
        record(
            "devmode: the inspector answers the bar's console, network and element picker",
            ["isVisible", "showConsole", "showResources", "toggleElementSelection"].allSatisfy {
                inspector?.responds(to: NSSelectorFromString($0)) == true
            })

        let before = manager.selectedTabID
        manager.selectedTabID = tab.id
        // window points between the card's top edge and the window's
        func headroom() -> CGFloat {
            tab.webHost.flatMap { host in host.window?.contentView.map { $0.bounds.height - host.convert(host.bounds, to: nil).maxY } } ?? 0
        }
        await settle(.seconds(4)) { headroom() >= BrowserToolbar.height }
        record(
            "devmode: with Show Toolbar off, a developer page's card starts below the toolbar row",
            tab.isDevPage && !BrowserToolbar.isShown && headroom() >= BrowserToolbar.height, "\(headroom()) pt above the card")
        manager.selectedTabID = before

        let host = WebHostView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        host.tab = tab
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        // a host only takes a page no browser window holds
        await settle(.seconds(4)) { tab.webView.window == nil }
        tab.webView.removeFromSuperview()
        host.host(tab.webView, borrowed: false)
        func inner() async -> String {
            (try? await tab.webView.evaluateJavaScript("innerWidth + 'x' + innerHeight + '/' + document.documentElement.clientWidth + (matchMedia('(prefers-color-scheme: dark)').matches ? ' dark' : ' light')"))
                as? String ?? ""
        }
        func lay(_ viewport: CGSize?) async -> (frame: CGRect, inner: String) {
            tab.devViewport = viewport
            host.layoutSubtreeIfNeeded()
            // the host settles a resize before the last frame lands
            try? await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
            return (tab.webView.frame, await inner())
        }
        let cardSize = (await lay(nil)).frame.size, margin = WebHostView.stageMargin
        let small = await lay(CGSize(width: 320, height: 480))
        record(
            "devmode: a viewport that fits sits centred on its card at its own size",
            small.frame.size == CGSize(width: 320, height: 480) && abs(small.frame.midX - cardSize.width / 2) <= 0.5
                && abs(small.frame.midY - cardSize.height / 2) <= 0.5 && small.inner.hasPrefix("320x480/320") && tab.devScale == 1,
            "\(small) in \(cardSize)")
        let unfitted = await lay(nil)
        record(
            "devmode: Fit Window after a viewport that fitted lays the page out at the card's size again",
            unfitted.inner.hasPrefix("\(Int(cardSize.width))x\(Int(cardSize.height))"), "\(unfitted) in \(cardSize)")
        // sized off the card, which is the browser window's in a full run; the drawn frame lands on whole
        // points, so the page's height is the asked one to within a point of the frame
        let tall = CGSize(width: 390, height: (cardSize.height * 1.5).rounded())
        let phone = await lay(tall), phoneScale = tab.devScale
        record(
            "devmode: a viewport taller than its card is drawn smaller, the page still laid out at its full size",
            abs((Double(phone.inner.dropFirst(4).prefix { $0 != "/" }) ?? 0) - tall.height) <= 1 / phoneScale && phone.inner.hasPrefix("390x")
                && phone.inner.contains("/390") && phoneScale < 1 && abs(phone.frame.height - (cardSize.height - 2 * margin)) < 4
                && phone.frame.width == phone.frame.width.rounded() && phone.frame.height == phone.frame.height.rounded()
                && abs(phone.frame.midX - cardSize.width / 2) <= 0.5
                && DevMode.readout(CGSize(width: 390, height: 844), scale: 0.674) == "390 × 844 · 67%",
            "\(phone) at \(phoneScale) in \(cardSize)")
        let broad = CGSize(width: (cardSize.width * 2).rounded(), height: 400)
        let wide = await lay(broad)
        record(
            "devmode: a viewport wider than its card keeps a margin either side",
            wide.inner.hasPrefix("\(Int(broad.width))x") && wide.inner.contains("/\(Int(broad.width)) ")
                && wide.frame.width == cardSize.width - 2 * margin && wide.frame.minX == margin,
            "\(wide) at \(tab.devScale) in \(cardSize)")
        // the grips take a pointer only on the page the window shows, clear of the command bar
        manager.selectedTabID = tab.id
        manager.isCommandBarVisible = false
        let gripped = await lay(CGSize(width: 320, height: 480))
        func grips() -> [ViewportHandle] { tab.webView.superview?.subviews.compactMap { $0 as? ViewportHandle } ?? [] }
        let right = grips().first { $0.edge == .right }, corner = grips().first { $0.edge == .corner }
        let placed = grips().count == 3 && right?.frame.minX == gripped.frame.maxX && right?.frame.midY == gripped.frame.midY
            && corner?.frame.maxY == gripped.frame.minY
        // events as the window gets them from a pointer, sent to the app alone
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint) {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: tab.webView.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1
            ).map(NSApp.sendEvent)
        }
        func centre(_ grip: ViewportHandle?) -> NSPoint {
            grip.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) } ?? .zero
        }
        var point = centre(right), under: NSView?
        await settle {
            point = centre(right)
            under = tab.webView.window?.contentView?.superview?.hitTest(point)
            return under is ViewportHandle
        }
        mouse(.leftMouseDown, point)
        mouse(.leftMouseDragged, NSPoint(x: point.x + 20, y: point.y - 50))
        let widened = tab.devViewport
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: tab.webView.window?.windowNumber ?? 0, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ).map(NSApp.sendEvent)
        let escaped = tab.devViewport
        mouse(.leftMouseDragged, NSPoint(x: point.x + 40, y: point.y))
        let afterEscape = tab.devViewport
        mouse(.leftMouseUp, point)
        _ = await lay(CGSize(width: 320, height: 480))
        point = centre(corner)
        mouse(.leftMouseDown, point)
        mouse(.leftMouseDragged, NSPoint(x: point.x - 1000, y: point.y - 10))
        mouse(.leftMouseUp, point)
        mouse(.leftMouseDragged, NSPoint(x: point.x + 60, y: point.y))
        let cornered = tab.devViewport
        _ = await lay(nil)
        manager.selectedTabID = before
        let start = CGSize(width: 320, height: 480)
        record(
            "devmode: a viewport's grips sit on its page's edges, a pointer drag moves the edge, Escape puts it back, and they leave with the viewport",
            placed && widened == CGSize(width: 360, height: 480) && escaped == start && afterEscape == start
                && cornered == CGSize(width: DevMode.viewportRange.lowerBound, height: 500) && grips().isEmpty,
            "placed \(placed), \(under.map { "\(type(of: $0))" } ?? "nothing") under the pointer, \(String(describing: widened)), escaped \(String(describing: escaped)) then \(String(describing: afterEscape)), "
                + "\(String(describing: cornered)), \(grips().count) left")
        DevMode.toggleViewport(for: tab)
        let keyed = tab.devViewport
        DevMode.toggleViewport(for: tab)
        record(
            "devmode: the viewport key sets the last viewport, and again fits the window",
            keyed == cornered && tab.devViewport == nil, "\(String(describing: keyed))")
        let devServer = URL(string: "http://localhost:5173/a?b=1")
        record(
            "devmode: a loopback url for a phone names this Mac's address and keeps port, path and query; any other is itself",
            DevMode.lanURL(for: devServer, address: "192.168.1.20")?.absoluteString == "http://192.168.1.20:5173/a?b=1"
                && DevMode.lanURL(for: devServer, address: nil) == nil
                && DevMode.lanURL(for: URL(string: "http://10.0.0.5:3000/"), address: "192.168.1.20")?.host() == "10.0.0.5"
                && DevMode.code("http://192.168.1.20:5173/").map { $0.width == $0.height && $0.width > 20 } == true,
            DevMode.lanAddress ?? "no address")
        let system = String((await inner()).suffix(5))
        func scheme(awaiting want: String) async -> String {
            var seen = ""
            for _ in 0..<20 {
                seen = String((await inner()).suffix(5))
                if seen == want { break }
                try? await Task.sleep(for: .milliseconds(150))
            }
            return seen
        }
        tab.devDark = system != " dark"
        let flipped = await scheme(awaiting: system == " dark" ? "light" : " dark")
        tab.devDark = nil
        let restored = await scheme(awaiting: system)
        record(
            "devmode: the appearance override flips the page's colour scheme, and off gives the system's back",
            flipped != system && [" dark", "light"].contains(flipped) && restored == system,
            "system\(system), overridden\(flipped), restored\(restored)")
        tab.devDark = system != " dark"
        tab.devPrint = true
        tab.hibernate()
        tab.activateIfNeeded()
        await settle(.seconds(8)) { !tab.isLoading && tab.madeWebView?.url != nil }
        tab.webView.removeFromSuperview()
        host.host(tab.webView, borrowed: false)
        let wokenPrint = try? await tab.webView.evaluateJavaScript("matchMedia('print').matches") as? Bool
        // WebKit styles print media light whatever the appearance, so the scheme is read with print off
        tab.devPrint = false
        let woken = await scheme(awaiting: flipped)
        tab.devDark = nil
        record(
            "devmode: a tab that sleeps and wakes keeps its appearance and print overrides",
            woken == flipped && wokenPrint == true, "woke\(woken), print \(String(describing: wokenPrint))")
        let fit = await lay(nil)
        record(
            "devmode: back to Fit Window, the page fills its card at full scale",
            fit.frame.size == cardSize && fit.inner.hasPrefix("\(Int(cardSize.width))x\(Int(cardSize.height))") && tab.devScale == 1, "\(fit) in \(cardSize)")
        tab.devViewport = CGSize(width: 390, height: 844)

        DevMode.toggle(for: tab)
        await settle(.seconds(5)) { !tab.isLoading && tab.devLog.isEmpty }
        try? await Task.sleep(for: .milliseconds(300))
        let offNative = await native()
        record(
            "devmode: turned off for a site, its page reloads untouched and fills its card",
            !DevMode.isOn(tab.url) && tab.devLog.isEmpty && tab.devViewport == nil && offNative, log())
        DevMode.toggle(for: tab)
        await settle(.seconds(8)) { counts() == "3 errors, 2 warnings" }
        let onNative = await native()
        record("devmode: turned back on, the reload counts again", counts() == "3 errors, 2 warnings" && !onNative, log())

        let breakpoints = await DevMode.breakpoints(of: tab)
        record(
            "devmode: the page's breakpoints are read in px: nested and range queries count, 599 and 600 are one, container queries and calc are left out",
            breakpoints == [400, 600, 900, 1000, 1200], "\(breakpoints)")
        func prints() async -> Bool { (try? await tab.webView.evaluateJavaScript("matchMedia('print').matches")) as? Bool == true }
        tab.devPrint = true
        try? await Task.sleep(for: .milliseconds(300))
        let printed = await prints()
        tab.devPrint = false
        try? await Task.sleep(for: .milliseconds(300))
        let screened = await prints()
        record("devmode: Print Styles lays the page out as its print media, and off gives the screen's back", printed && !screened)

        let incognito = makeIncognito(from: manager)
        let secret = incognito.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/private")!, select: false)
        await settle(.seconds(8)) { secret.devLog.count == 4 }
        DevMode.toggle(for: secret)
        record(
            "devmode: an incognito window's local page is a developer page, and no site switch is remembered from it",
            secret.isDevPage && secret.devLog.count == 4 && DevMode.isOn(secret.url), DevMode.transcript(secret.devLog))
        incognito.close(secret)

        let scout = ScoutWindow.open(URL(string: "http://127.0.0.1:\(served.port)/scout")!)
        let scoutTab = { BrowserWindows.shared.manager(for: scout)?.privateSpace?.tabs.first }
        await settle(.seconds(8)) { scoutTab()?.devLog.count == 4 }
        func labels(_ e: NSObject, _ depth: Int = 0) -> [String] {
            guard depth < 60 else { return [] }
            func ax(_ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
            return [ax("accessibilityLabel") as? String].compactMap { $0 }
                + (ax("accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { labels($0, depth + 1) }
        }
        let scoutLabels = scout.contentView.map { labels($0) } ?? []
        record(
            "devmode: a Scout window counts a local page's errors and shows none of the row's items",
            scoutTab()?.devLog.count == 4 && !scoutLabels.contains("Viewport") && !scoutLabels.contains("Console"),
            "\(scoutTab()?.devLog.count ?? -1) rows; \(scoutLabels)")
        scout.close()

        func footprint() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return Double(info.phys_footprint) / 1_048_576
        }
        let shownBefore = manager.selectedTabID
        manager.selectedTabID = tab.id
        manager.isCommandBarVisible = false
        tab.devOpen = nil
        try? await Task.sleep(for: .seconds(1))
        let quiet = await mainTurns(5)
        var flooded = (steady: Int.max, worst: 0), samples = [footprint()]
        let (firstRow, floodStart) = (tab.devLog.last?.id ?? 0, ContinuousClock.now)
        _ = try? await tab.webView.evaluateJavaScript(Self.floodSource)
        for _ in 0..<8 {
            let second = await mainTurns(1)
            flooded = (min(flooded.steady, second.steady), max(flooded.worst, second.worst))
            samples.append(footprint())
        }
        let taken = Int(Double((tab.devLog.last?.id ?? 0) - firstRow) / ((ContinuousClock.now - floodStart) / .seconds(1)))
        tab.devOpen = .console
        let kept = tab.devLog.count
        _ = try? await tab.webView.evaluateJavaScript("clearInterval(window.flood); 0")
        // MB a second the flood holds on to: the median second, so a one-off step elsewhere in the app can't count
        let growth = zip(samples, samples.dropFirst()).map { $1 - $0 }.sorted()[samples.count / 2 - 1]
        record(
            "devmode: a page logging 10,000 lines a second keeps 500 rows, takes them four batches of 100 a second, and leaves the window its turns",
            kept == 500 && taken <= 450 && flooded.steady <= quiet.steady + 12 && flooded.worst < 500 && growth < 1,
            "longest turn, calmest second / worst second: quiet \(quiet.steady) / \(quiet.worst) ms; flooded \(flooded.steady) / \(flooded.worst) ms; "
                + "app memory each second \(samples.map { String(Int($0)) }.joined(separator: " ")) MB, "
                + "median \(String(format: "%.2f", growth)) MB/s; \(kept) rows, \(taken) taken a second")

        tab.webViewWebContentProcessDidTerminate(tab.webView)
        await settle(.seconds(8)) { !tab.isLoading && counts() == "3 errors, 2 warnings" }
        let afterCrash = (tab.isDevPage, tab.devOpen == .console, counts())
        tab.webViewWebContentProcessDidTerminate(tab.webView)
        record(
            "devmode: a crashed page reloads with its console open and a fresh count; one that keeps crashing loses the row and the popover",
            afterCrash == (true, true, "3 errors, 2 warnings") && tab.loadError != nil && !tab.isDevPage && tab.devOpen == nil,
            "\(afterCrash), then error \(tab.loadError ?? "none"), open \(String(describing: tab.devOpen))")
        tab.load(URL(string: "http://127.0.0.1:\(served.port)/")!)
        await settle(.seconds(8)) { tab.isDevPage && counts() == "3 errors, 2 warnings" }
        manager.selectedTabID = shownBefore

        (tab.devViewport, tab.devDark) = (CGSize(width: 820, height: 1180), true)
        await settle { tab.devScale < 1 }
        record("devmode: a viewport taller than its window scales down without a layout loop", tab.devScale < 1,
            "scale \(tab.devScale)")
        await load(tab, html: "<html><body><script>console.error('elsewhere')</script></body></html>")
        try? await Task.sleep(for: .milliseconds(300))
        let elsewhereNative = await native()
        record(
            "devmode: a page on another host runs no script of it, logs nothing and keeps no viewport or appearance",
            elsewhereNative && !DevMode.isOn(tab.url) && !tab.devLog.contains { $0.text == "elsewhere" }
                && tab.devViewport == nil && tab.devDark == nil, log())

        tab.load(URL(string: "http://127.0.0.1:\(served.port)/again")!)
        await settle(.seconds(8)) { tab.url?.path() == "/again" && counts() == "3 errors, 2 warnings" }
        tab.devKeepsLog = true
        tab.load(URL(string: "http://127.0.0.1:\(served.port)/kept")!)
        await settle(.seconds(8)) { tab.url?.path() == "/kept" && tab.devLog.count == 8 }
        let keptRows = tab.devLog.count
        tab.devKeepsLog = false
        tab.devPrint = true
        tab.load(URL(string: "http://127.0.0.1:\(served.port)/print")!)
        await settle(.seconds(8)) { tab.url?.path() == "/print" && !tab.isLoading && tab.devLog.count == 4 }
        record(
            "devmode: Preserve Log keeps the rows across a navigation, and without it a new page starts clean",
            keptRows == 8 && tab.devLog.count == 4, "\(keptRows) rows kept, then \(tab.devLog.count)")
        try? await Task.sleep(for: .milliseconds(300))
        let printStays = await prints() && tab.devPrint
        tab.load(URL(string: "about:blank")!)
        await settle(.seconds(8)) { tab.url?.absoluteString == "about:blank" && !tab.isLoading }
        let printLeft = tab.devPrint
        tab.load(URL(string: "http://127.0.0.1:\(served.port)/again")!)
        await settle(.seconds(8)) { tab.url?.path() == "/again" && counts() == "3 errors, 2 warnings" }
        let printBack = await prints()
        tab.devPrint = true
        tab.devViewport = CGSize(width: 820, height: 1180)
        UserDefaults.standard.set(false, forKey: DevMode.enabledKey)
        DevMode.enabledChanged()
        _ = try? await tab.webView.evaluateJavaScript("console.error('ignored'); 0")
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "devmode: switched off in Settings, no page keeps a log or a viewport",
            !DevMode.isOn(tab.url) && tab.devLog.isEmpty && tab.devViewport == nil, log())
        let printOff = await prints()
        record(
            "devmode: Print Styles stays across the site's own pages, and ends on leaving the site and on the Settings switch",
            printStays && !printLeft && !printBack && !tab.devPrint && !printOff,
            "stays \(printStays), left \(printLeft), back \(printBack), off \(tab.devPrint) \(printOff)")
    }

    static let floodSource = "window.flood = setInterval(function(){ for (var i = 0; i < 100; i++) console.error('flood ' + Math.random()); }, 10); 0"

    /// over `seconds` one-second windows of 16 ms main-thread turns: the longest wait for a turn in the
    /// calmest window, which every 250 ms log batch still lands in, and in the worst, in ms
    static func mainTurns(_ seconds: Int) async -> (steady: Int, worst: Int) {
        let clock = ContinuousClock()
        var longest: [Double] = []
        for _ in 0..<seconds {
            let start = clock.now
            var (window, last) = (0.0, start)
            while clock.now - start < .seconds(1) {
                try? await Task.sleep(for: .milliseconds(16))
                let now = clock.now
                window = max(window, Double((now - last).components.attoseconds) / 1e15)
                last = now
            }
            longest.append(window)
        }
        return (Int(longest.min() ?? 0), Int(longest.max() ?? 0))
    }
}
#endif
