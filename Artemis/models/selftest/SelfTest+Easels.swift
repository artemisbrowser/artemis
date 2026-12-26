// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import ArtemisKit
import os
import Compression
import ImageIO
import WebKit

extension SelfTest {
    /// ⌘Z, or ⇧⌘Z with `redo`, as a typed one arrives: AppKit matches ⇧⌘Z to a menu item only on an event
    /// built from a CGEvent, and the key monitor refreshes the menus first
    static func typeUndoKey(redo: Bool = false) {
        guard let typed = CGEvent(keyboardEventSource: nil, virtualKey: 6, keyDown: true) else { return }
        typed.flags = redo ? [.maskCommand, .maskShift] : .maskCommand
        guard let event = NSEvent(cgEvent: typed) else { return }
        NSApp.mainMenu.map { _ = AppDelegate.refresh($0, for: event) }
        NSApp.sendEvent(event)
    }

    /// this process's footprint in megabytes
    nonisolated private static func easelFootprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1_048_576
    }

    static func testEaselPlugin(_ group: String, manager: TabManager) async {
        await Addons.shared.install(.easels)
        guard let tests: EaselSelfTests = AddonPlugins.shared.service(.easels) else {
            return record("\(group): the Easels add-on is loaded, with its tests", false)
        }
        await tests.selfTest(group, in: CaptureLabHost(manager))
    }

    /// the demo easel's pictures, as PNG: the site's top, then the top of its release notes
    static func easelDemoPictures(_ manager: TabManager, page: BrowserTab, notes: BrowserTab) async -> [Data] {
        var shots: [Data] = []
        for (tab, share) in [(page, 1.0), (notes, 0.6)] {
            manager.selectedTabID = tab.id
            try? await Task.sleep(for: .seconds(1))
            let bounds = tab.webView.bounds
            let image = await tab.capture(.rect(CGRect(x: 0, y: 0, width: bounds.width, height: (bounds.height * share).rounded())))
            if let png = image.flatMap({ NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }) { shots.append(png) }
        }
        return shots
    }

    /// `easelsshots`: a filled easel in the window, Light then Dark
    static func stageEaselsShots(manager: TabManager) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? "/private/tmp/artemis-perf").appending(path: "easelsshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        await Addons.shared.install(.easels)
        let folder = EaselPages.folder(of: manager.currentProfile)
        let site = await openDemoSite(manager)
        defer { site.forEach { manager.close($0) } }
        let pictures = await easelDemoPictures(manager, page: site[0], notes: site[1])
        guard pictures.count == 2, let window = BrowserWindows.shared.window(of: manager),
            let tests: EaselSelfTests = AddonPlugins.shared.service(.easels), let id = tests.stageDemo(in: folder, pictures: pictures)
        else { return record("easel shots: a window and a demo easel", false) }
        let (frame, collapsed) = (window.frame, manager.isSidebarCollapsed)
        manager.newEasel()
        let spare = manager.currentSpace.tabs.last { $0.isPinned && EaselPages.id(of: $0.pinnedURL) != nil }
        let tab = manager.newTab(url: EaselPages.url(id), opensBar: false)
        manager.togglePin(tab)
        defer {
            for made in [tab, spare].compactMap({ $0 }) {
                manager.togglePin(made)
                manager.close(made)
            }
            for easel in Addons.easels?.easels(in: folder) ?? [] { dropEasel(easel.id, in: folder) }
            try? FileManager.default.removeItem(at: folder)
            manager.isSidebarCollapsed = collapsed
            window.setFrame(frame, display: true)
            NSApp.appearance = nil
        }
        manager.isSidebarCollapsed = false
        manager.isCommandBarVisible = false
        let area = (window.screen ?? NSScreen.screens[0]).visibleFrame
        window.setFrame(NSRect(x: (area.midX - 650).rounded(), y: (area.midY - 400).rounded(), width: 1300, height: 800), display: true)
        await settle(.seconds(10)) { EaselPages.canvas(over: tab) != nil }
        var missed: [String] = []
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            await yieldScreen(emit)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            manager.selectedTabID = tab.id
            try? await Task.sleep(for: .seconds(1.5))
            let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            let name = "easel-\(dark ? "dark" : "light")"
            if (try? png?.write(to: out.appending(path: "\(name).png"))) == nil { missed.append(name) }
            guard let canvas = EaselPages.canvas(over: tab) else { continue }
            tests.holdPen(true, on: canvas)
            try? await Task.sleep(for: .seconds(0.8))
            let pen = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let drawn = pen.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            if (try? drawn?.write(to: out.appending(path: "easel-pen-\(dark ? "dark" : "light").png"))) == nil { missed.append("pen") }
            tests.holdPen(false, on: canvas)
        }
        record("easel shots: all four pictures were written", missed.isEmpty, missed.joined(separator: ", "))
        func cpu() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        }
        let before = cpu()
        try? await Task.sleep(for: .seconds(10))
        let share = (cpu() - before) * 10
        record("easel shots: an open easel left alone uses under 2 % of a core", share < 2, String(format: "%.2f %%", share))
    }

    static func testEasels(manager: TabManager) async {
        // a runaway allocation on main never reaches a record: 2 GB past where the group began, the lab quits,
        // which fails the run
        let base = easelFootprint(), peak = OSAllocatedUnfairLock(initialState: base)
        let guardTimer = DispatchSource.makeTimerSource(queue: .global())
        guardTimer.schedule(deadline: .now(), repeating: 0.25)
        guardTimer.setEventHandler {
            let now = easelFootprint()
            peak.withLock { $0 = max($0, now) }
            if now - base > 2048 { exit(1) }
        }
        guardTimer.resume()
        defer {
            guardTimer.cancel()
            let top = peak.withLock { $0 }
            record(
                "easels: the app grows by under 2 GB", top - base < 2048,
                "\(Int(base)) MB at the start, \(Int(top)) MB at most, \(Int(easelFootprint())) MB at the end")
        }
        let folder = EaselPages.folder(of: manager.currentProfile)
        func easelTabs() -> [BrowserTab] { manager.currentSpace.tabs.filter { EaselPages.id(of: $0.pinnedURL ?? $0.url) != nil } }
        var made: [BrowserTab] = []
        defer {
            for tab in made { manager.close(tab) }
            for easel in Addons.easels?.easels(in: folder) ?? [] { dropEasel(easel.id, in: folder) }
            try? FileManager.default.removeItem(at: folder)
        }

        Addons.shared.uninstall(.easels)
        manager.card = nil
        manager.newEasel()
        record(
            "easels: New Easel without the add-on offers it and opens nothing", manager.card == .addon(.easels) && easelTabs().isEmpty,
            "card \(String(describing: manager.card)), \(easelTabs().count) tabs, installed \(Addons.shared.installed.contains(.easels)), "
                + "installing \(Addons.shared.installing.contains(.easels)), offered \(Addons.ID.offered.contains(.easels))")
        manager.card = nil
        func rows() -> [String] {
            ["new-easel", "import-arc-easels", "capture-to-easel"].filter { CommandBarEngine(manager: manager).action($0) != nil }
        }
        let without = rows()
        await Addons.shared.install(.easels)
        record(
            "easels: the command bar lists easel rows only once the add-on is added, as with Capture",
            without.isEmpty && rows().contains("new-easel"), "without \(without), with \(rows())")
        guard let service = Addons.easels else { return record("easels: the add-on is loaded", false) }
        let pageTall = CGContext(
            data: nil, width: 1000, height: 20_000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        var pageSent: NSBitmapImageRep?
        if let pageTall { pageSent = await BrowserTab.png(pageTall, side: EaselPages.maxSide, pixels: EaselPages.maxPixels).flatMap(NSBitmapImageRep.init(data:)) }
        record(
            "easels: a page-tall capture reaches the easel at its full side, \(EaselPages.maxSide) px",
            pageSent?.pixelsWide == 819 && pageSent?.pixelsHigh == EaselPages.maxSide, "\(pageSent?.pixelsWide ?? 0)×\(pageSent?.pixelsHigh ?? 0)")

        let window = BrowserWindows.shared.window(of: manager)
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            becomeKey(window)
            await settle { NSApp.isActive && window.isKeyWindow }
        }
        manager.newEasel()
        guard let tab = easelTabs().first, let id = EaselPages.id(of: tab.pinnedURL) else {
            return record("easels: New Easel opens a pinned tab", false, "\(easelTabs().count) tabs")
        }
        made.append(tab)
        await settle { EaselPages.canvas(over: tab) != nil && tab.title == "Untitled Easel" }
        record(
            "easels: New Easel opens a pinned tab under the canvas, named for the easel",
            tab.isPinned && EaselPages.canvas(over: tab) != nil && tab.title == "Untitled Easel", "pinned \(tab.isPinned) title \(tab.title)")
        record("easels: the Library's list has it", service.easels(in: folder).map(\.id) == [id])
        await settle { window?.firstResponder === EaselPages.canvas(over: tab) }
        let openedKeys = window?.firstResponder === EaselPages.canvas(over: tab)
        manager.newEasel()
        made += easelTabs().filter { $0 !== tab }
        record("easels: a second easel takes the next name", service.easels(in: folder).map(\.name).sorted() == ["Untitled Easel", "Untitled Easel 2"])
        let second = easelTabs().first { $0 !== tab }
        await settle { second.flatMap(EaselPages.canvas(over:)).map { window?.firstResponder === $0 } == true }
        let secondKeys = second.flatMap(EaselPages.canvas(over:)).map { window?.firstResponder === $0 } == true
        manager.selectedTabID = tab.id
        await settle { window?.firstResponder === EaselPages.canvas(over: tab) }
        let backKeys = window?.firstResponder === EaselPages.canvas(over: tab)
        let typing = NSTextView()
        EaselPages.canvas(over: tab)?.addSubview(typing)
        window?.makeFirstResponder(typing)
        tab.webHost?.focusHostedWebView()
        let typingKeeps = window?.firstResponder === typing
        typing.removeFromSuperview()
        record(
            "easels: an easel just opened or switched back to has the keyboard on its canvas, and a text box being typed in keeps it",
            openedKeys && secondKeys && backKeys && typingKeeps,
            "key \(window?.isKeyWindow == true), opened \(openedKeys), second \(secondKeys), back \(backKeys), typing \(typingKeeps)")
        // straight back while the easel it left still fades out, so its host was never hidden
        var raced = 0, held = 0
        for _ in 0..<3 where raced == 0 {
            try? await Task.sleep(for: .milliseconds(500))
            manager.selectedTabID = second?.id
            let quick = ContinuousClock.now + .seconds(1)
            while ContinuousClock.now < quick, window?.firstResponder !== second.flatMap(EaselPages.canvas(over:)) { try? await Task.sleep(for: .milliseconds(5)) }
            // only a host left unhidden from before the switch until after it tests the race
            let host = tab.webHost, unhidden = host?.isHidden == false
            var hid = false
            let watch = host?.observe(\.isHidden) { view, _ in if view.isHidden { hid = true } }
            manager.selectedTabID = tab.id
            await settle { window?.firstResponder === EaselPages.canvas(over: tab) }
            watch?.invalidate()
            let fading = unhidden && !hid && tab.webHost === host
            if fading { raced += 1 }
            if fading, window?.firstResponder === EaselPages.canvas(over: tab) { held += 1 }
        }
        record(
            "easels: an easel switched back to while it still fades out has the keyboard on its canvas",
            window?.isKeyWindow == true && raced > 0 && held == raced, "\(raced) raced, \(held) held")
        if let window, let second, let secondID = EaselPages.id(of: second.pinnedURL), let secondCanvas = EaselPages.canvas(over: second),
            let tests: EaselSelfTests = AddonPlugins.shared.service(.easels)
        {
            let board = NSPasteboard.withUniqueName()
            board.clearContents()
            board.setString("https://artemisbrowser.app/warm-card", forType: .string)
            let carded = tests.drop(board, on: secondCanvas, from: nil)
            window.makeFirstResponder(EaselPages.canvas(over: tab))
            let before = window.firstResponder, shown = second.webHost, key = window.isKeyWindow
            // a hidden mount of a tab that isn't selected, as a neighbour space's page stack makes
            let warm = WebHostView(frame: window.contentView?.bounds ?? .zero)
            warm.tab = second
            warm.isHidden = true
            window.contentView?.addSubview(warm)
            let mounted = second.webView.superview === warm
            let stays = window.firstResponder === before
            if let delete = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)
            {
                window.sendEvent(delete)
            }
            warm.removeFromSuperview()
            shown?.host(second.webView, borrowed: false)
            Addons.easels?.flushAll()
            let secondJSON = folder.appendingPathComponent(secondID).appendingPathComponent("easel.json")
            let kept = (try? String(contentsOf: secondJSON, encoding: .utf8))?.replacingOccurrences(of: "\\/", with: "/").contains("artemisbrowser.app/warm-card") == true
            record(
                "easels: a hidden mount of an easel that isn't selected leaves the keyboard where it was, and a key press doesn't change that easel",
                key && carded && mounted && stays && kept, "key \(key), carded \(carded), mounted \(mounted), keyboard stays \(stays), card kept \(kept)")
        } else {
            record("easels: a hidden mount of an easel that isn't selected leaves the keyboard where it was, and a key press doesn't change that easel", false, "no second easel")
        }

        // ⌘Z and ⇧⌘Z on an easel take the newer of its own steps and the window's acts, and the menu names the same
        if let window {
            /// whether the key went to `easel`'s canvas
            @discardableResult
            func command(_ key: String, on easel: BrowserTab) -> Bool {
                guard let canvas = EaselPages.canvas(over: easel), window.makeFirstResponder(canvas), window.isKeyWindow else { return false }
                typeUndoKey(redo: key == "Z")
                return true
            }
            func menu(_ title: String, redo: Bool = false) async -> String {
                UndoRoute.shared.refresh()
                await settle { (redo ? UndoRoute.shared.redoTitle : UndoRoute.shared.undoTitle) == title }
                return redo ? UndoRoute.shared.redoTitle : UndoRoute.shared.undoTitle
            }
            func holds(_ mark: String) -> Bool {
                service.flushAll()
                let json = folder.appendingPathComponent(id).appendingPathComponent("easel.json")
                return (try? String(contentsOf: json, encoding: .utf8))?.replacingOccurrences(of: "\\/", with: "/").contains(mark) == true
            }
            func link(_ mark: String) { _ = service.addLink(URL(string: "https://artemisbrowser.app/\(mark)")!, to: id, in: folder) }
            /// a page tab beside `easel`, closed, with `easel` shown after and the keyboard on its canvas
            func closeBeside(_ easel: BrowserTab) async -> BrowserTab {
                let page = manager.newTab(url: nil, opensBar: false)
                await load(page, html: "<title>Beside</title>", at: "https://easels.selftest.example/beside")
                manager.close(page)
                manager.selectedTabID = easel.id
                await settle { window.firstResponder === EaselPages.canvas(over: easel) }
                return page
            }
            func open(_ page: BrowserTab) -> Bool { manager.currentSpace.tabs.contains { $0.id == page.id } }

            link("undo-kept")
            let closedA = await closeBeside(tab)
            let named = await menu("Undo Close Tab")
            let sent = command("z", on: tab)
            await settle { open(closedA) }
            record(
                "easels: ⌘Z on an easel after a tab closes reopens the tab and leaves the easel's earlier edit, the menu naming the close",
                sent && named == "Undo Close Tab" && open(closedA) && holds("undo-kept"),
                "on canvas \(sent), menu \(named), reopened \(open(closedA)), edit kept \(holds("undo-kept"))")

            let closedB = await closeBeside(tab)
            link("undo-gone")
            let edit = await menu("Undo")
            var sends = command("z", on: tab)
            let reverted = !holds("undo-gone") && holds("undo-kept") && !open(closedB)
            let close = await menu("Undo Close Tab")
            sends = command("z", on: tab) && sends
            await settle { open(closedB) }
            record(
                "easels: an easel edit made after a tab closes undoes first, then ⌘Z reopens the tab, the menu naming each",
                sends && edit == "Undo" && reverted && close == "Undo Close Tab" && open(closedB) && holds("undo-kept"),
                "on canvas \(sends), menu \(edit), reverted \(reverted), then menu \(close), reopened \(open(closedB))")

            manager.selectedTabID = tab.id
            await settle { window.firstResponder === EaselPages.canvas(over: tab) }
            let redoClose = await menu("Redo Close Tab", redo: true)
            sends = command("Z", on: tab)
            await settle { !open(closedB) }
            let closedAgain = !open(closedB) && !holds("undo-gone")
            let redoEdit = await menu("Redo", redo: true)
            sends = command("Z", on: tab) && sends
            record(
                "easels: ⇧⌘Z on an easel redoes the newest undo first, the menu naming each",
                sends && redoClose == "Redo Close Tab" && closedAgain && redoEdit == "Redo" && holds("undo-gone"),
                "on canvas \(sends), menu \(redoClose), closed again \(closedAgain), then menu \(redoEdit), edit back \(holds("undo-gone"))")

            // ⇧⌘T takes the close's own step off the window's stack
            let early = await closeBeside(tab)
            link("undo-late")
            let late = await closeBeside(tab)
            manager.reopenLastClosedTab()
            manager.selectedTabID = tab.id
            await settle { window.firstResponder === EaselPages.canvas(over: tab) }
            sends = command("z", on: tab)
            await settle { !open(late) }
            let lateEdit = await menu("Undo")
            sends = command("z", on: tab) && sends
            record(
                "easels: after ⇧⌘T, ⌘Z on an easel still takes the newest act, the menu naming it",
                sends && !open(late) && lateEdit == "Undo" && !holds("undo-late") && !open(early),
                "on canvas \(sends), reopen undone \(!open(late)), then menu \(lateEdit), edit reverted \(!holds("undo-late")), early close kept \(!open(early))")

            manager.newEasel()
            let empty = easelTabs().first { easel in easel !== tab && !made.contains { $0 === easel } }
            if let empty { made.append(empty) }
            await settle { empty.flatMap(EaselPages.canvas(over:)) != nil }
            if let empty {
                let closedC = await closeBeside(empty)
                let blank = await menu("Undo Close Tab")
                let sent = command("z", on: empty)
                await settle { open(closedC) }
                record(
                    "easels: ⌘Z on an easel with no steps reopens a tab just closed", sent && blank == "Undo Close Tab" && open(closedC),
                    "on canvas \(sent), menu \(blank), reopened \(open(closedC))")
                manager.currentSpace.tabs.first { $0.id == closedC.id }.map { manager.close($0) }
            } else {
                record("easels: ⌘Z on an easel with no steps reopens a tab just closed", false, "no new easel")
            }
            // an undone close brings the tab back as a new object under the same id
            manager.currentSpace.tabs.first { $0.id == closedA.id }.map { manager.close($0) }
        } else {
            record("easels: ⌘Z on an easel after a tab closes reopens the tab and leaves the easel's earlier edit, the menu naming the close", false, "no window")
        }

        let fakes = (0..<40).map { _ in folder.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true) }
        let bulky = Data(#"{"version":1,"name":"\#(String(repeating: "n", count: 1_000_000))","items":[]}"#.utf8)
        for fake in fakes {
            try? FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
            try? bulky.write(to: fake.appendingPathComponent("easel.json"))
        }
        let probes = (0..<20).map { _ in EaselProbe(EaselPages.url(id)) }, asked = Date()
        for probe in probes { EaselPages.shared.webView(tab.webView, start: probe) }
        let spent = Date().timeIntervalSince(asked)
        for fake in fakes { try? FileManager.default.removeItem(at: fake) }
        record(
            "easels: a page asking for easel addresses gets a 404 without the easels being read",
            probes.allSatisfy { $0.status == 404 } && spent < 0.25, String(format: "%.3f s", spent))

        let session = (try? JSONEncoder().encode(manager.sessionSnapshot())).map { String(decoding: $0, as: UTF8.self) } ?? ""
        record("easels: the saved session keeps the easel's tab", session.contains(id))
        let again = manager.newTab(url: EaselPages.url(id), select: false)
        made.append(again)
        await settle { EaselPages.canvas(over: again) != nil }
        record("easels: its address in a fresh tab brings the canvas back", EaselPages.canvas(over: again) != nil)

        let page = manager.newTab(url: nil, select: false)
        made.append(page)
        await load(page, html: "<title>Asker</title><a id=a href='\(EaselPages.url(id))'>easel</a><iframe src='\(EaselPages.url(id))'></iframe>", at: "https://easels.selftest.example/")
        _ = try? await page.webView.evaluateJavaScript("document.getElementById('a').click()")
        try? await Task.sleep(for: .milliseconds(400))
        record(
            "easels: a web page can't send its tab to an easel", page.url?.host() == "easels.selftest.example" && EaselPages.canvas(over: page) == nil,
            page.url?.absoluteString ?? "nil")

        record(
            "easels: the address pill shows the easel's name, and its row its own symbol",
            UrlField.displayText(for: tab) == tab.displayTitle && tab.displayTitle.hasPrefix("Untitled Easel") && tab.favicon == nil
                && tab.glyph == "rectangle.3.group" && page.glyph == "globe", "\(UrlField.displayText(for: tab)), \(tab.glyph)")
        let dropped = URL(string: "https://artemisbrowser.app/dropped-on-row")!, json = folder.appendingPathComponent(id).appendingPathComponent("easel.json")
        let took = manager.dropLink(dropped, onRowOf: tab), passed = !manager.dropLink(dropped, onRowOf: page) && !manager.dropLink(dropped, onRowOf: nil)
        Addons.easels?.flushAll()
        let saved = (try? String(contentsOf: json, encoding: .utf8))?.replacingOccurrences(of: "\\/", with: "/") ?? ""
        record("easels: a link dropped on an easel's row becomes a card in that easel", took && saved.contains("artemisbrowser.app/dropped-on-row"))
        record("easels: a link dropped on a normal row or the gap is left to make a tab", passed)
        record("easels: an easel's tab is known as one, so its pill drops the link and site buttons", tab.easelID == id && page.easelID == nil)
        if let tests: EaselSelfTests = AddonPlugins.shared.service(.easels), let canvas = EaselPages.canvas(over: tab) {
            let board = NSPasteboard.withUniqueName()
            board.clearContents()
            board.setString("https://artemisbrowser.app/", forType: .string)
            let incognito = TabManager(core: manager.core, kind: .incognito)
            incognito.openIncognitoSpace(parent: manager.currentProfile)
            let secret = incognito.newTab(url: nil, select: false)
            let refused = !tests.drop(board, on: canvas, from: secret.webView)
            let landed = tests.drop(board, on: canvas, from: page.webView)
            record("easels: a drag from an incognito page doesn't land", refused && landed, "refused \(refused), a normal page's landed \(landed)")
            // the call WebKit makes on its page as a drag begins, with no drag
            let begins = NSSelectorFromString("_web_draggingSession:willBeginAtPoint:")
            func begin(on view: WKWebView) {
                guard let method = class_getMethodImplementation(WKWebView.self, begins), view.responds(to: begins) else { return }
                typealias Begin = @convention(c) (WKWebView, Selector, NSDraggingSession?, NSPoint) -> Void
                unsafeBitCast(method, to: Begin.self)(view, begins, nil, .zero)
            }
            let mark = EaselPages.incognitoDrag
            begin(on: page.webView)
            let quiet = EaselPages.incognitoDrag == mark
            begin(on: secret.webView)
            let kept = manager.dropLink(dropped, onRowOf: tab), marked = EaselPages.dropsFromIncognito
            // another drag has been on the pasteboard since
            EaselPages.incognitoDrag = EaselPages.incognitoDrag.map { $0 - 1 }
            let later = manager.dropLink(dropped, onRowOf: tab)
            record(
                "easels: a link dragged from an incognito page isn't taken by an easel's row, and one dragged later is",
                quiet && marked && !kept && later, "normal page unmarked \(quiet), marked \(marked), taken \(kept), later \(later)")
            EaselPages.incognitoDrag = mark
            incognito.close(secret)
        } else {
            record("easels: a drag from an incognito page doesn't land", false, "no canvas")
        }

        Addons.shared.uninstall(.easels)
        await settle { EaselPages.canvas(over: tab) == nil }
        let kept = FileManager.default.fileExists(atPath: folder.appendingPathComponent(id).appendingPathComponent("easel.json").path)
        record("easels: removing the add-on takes the canvas off and keeps the easel on disk", EaselPages.canvas(over: tab) == nil && kept)
        await Addons.shared.install(.easels)
        await settle { EaselPages.canvas(over: tab) != nil }
        record("easels: adding it again brings the canvas back", EaselPages.canvas(over: tab) != nil)
        await testLockedEasel(manager: manager, folder: folder)
        await testEaselPopupRequest(manager: manager, tab: tab)
        await testArcEaselImport(into: folder)
        await testArcEaselLimits(into: folder)
        await testArcEaselGate(manager: manager)
        testTrustedPlayers()
        await testEaselsNotOffered(manager: manager)
    }

    /// Arc easel import waits for a real export: a channel build offers it nowhere, Fin's own build in each place
    private static func testArcEaselGate(manager: TabManager) async {
        func menuItems(_ menu: NSMenu?) -> [NSMenuItem] {
            guard let menu else { return [] }
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            return menu.items.flatMap { [$0] + menuItems($0.submenu) }
        }
        func offers() -> [String] {
            [
                ("menu", menuItems(NSApp.mainMenu).contains { $0.title == "Import Arc Easels…" }),
                ("command bar", CommandBarEngine(manager: manager).action("import-arc-easels") != nil),
                ("add-on page", Addons.ID.easels.points.contains { $0.contains("Arc") }),
            ].filter(\.1).map(\.0)
        }
        let everywhere = ["menu", "command bar", "add-on page"]
        let byDefault = Addons.shared.arcEaselImport == Addons.offersArcEaselImport(Updates.buildChannel) && Addons.offersArcEaselImport(nil)
            && ["release", "beta", "nightly"].allSatisfy { !Addons.offersArcEaselImport($0) }
        let fin = offers()
        Addons.shared.arcEaselImport = false
        await settle { offers().isEmpty }
        let folder = EaselPages.folder(of: manager.currentProfile), export = FileManager.default.temporaryDirectory.appendingPathComponent("GateEasel")
        try? FileManager.default.createDirectory(at: export, withIntermediateDirectories: true)
        try? Data(#"{"id":"arc-gate","objects":[]}"#.utf8).write(to: export.appendingPathComponent("easel.json"))
        func held() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0 }
        let before = held()
        await manager.importArcEasels(export)
        let leaked = held() != before
        try? FileManager.default.removeItem(at: export)
        let channel = offers()
        Addons.shared.arcEaselImport = true
        await settle { offers() == everywhere }
        record(
            "easels: a channel build offers Arc easel import nowhere (menu, command bar, add-on page) and won't run one, Fin's own build does",
            byDefault && !leaked && fin == everywhere && channel.isEmpty && offers() == everywhere,
            "Fin's build \(fin), channel \(channel), imports while off \(leaked)")
    }

    /// an easel pinned in a locked space, seen from another space
    private static func testLockedEasel(manager: TabManager, folder: URL) async {
        guard let id = Addons.easels?.create(in: folder)?.id else { return record("easels: a locked space's easel is made", false) }
        let url = EaselPages.url(id)
        let vault = Space(name: "SelfTest Locked Easel", icon: "lock.fill", profileID: manager.currentProfile.id)
        manager.spaces.append(vault)
        let secret = manager.newTab(url: url, select: false, in: vault)
        manager.togglePin(secret)
        vault.requiresUnlock = true
        let listed = Addons.easels?.easels(in: folder).contains { $0.id == id } == true && !EaselPages.locked().contains(id)
        let before = Set(manager.currentSpace.tabs.map(\.id))
        manager.openEasel(id)
        let opened = manager.currentSpace.tabs.contains { !before.contains($0.id) }
        EaselPages.shared.delete(id, in: folder)
        let deleted = Addons.easels?.easels(in: folder).contains { $0.id == id } != true
        for tab in manager.currentSpace.tabs where !before.contains(tab.id) { manager.close(tab) }
        manager.close(secret)
        let archivedHidden = EaselPages.locked().contains(id)
        record(
            "easels: an easel in, or archived from, a locked space isn't listed, opened or deleted from another space",
            !listed && !opened && !deleted && archivedHidden,
            "listed \(listed), opened \(opened), deleted \(deleted), archived one hidden \(archivedHidden)")

        vault.name = "SelfTest Renamed Easel Vault"
        let renamedHidden = EaselPages.locked().contains(id)
        let tabs = Set(manager.currentSpace.tabs.map(\.id))
        manager.openEasel(id)
        let renamedOpened = manager.currentSpace.tabs.contains { !tabs.contains($0.id) }
        EaselPages.shared.delete(id, in: folder)
        let renamedDeleted = Addons.easels?.easels(in: folder).contains { $0.id == id } != true
        for tab in manager.currentSpace.tabs where !tabs.contains(tab.id) { manager.close(tab) }
        let twin = Space(name: vault.name, icon: "folder", profileID: manager.currentProfile.id)
        manager.spaces.append(twin)
        let shared = Addons.easels?.create(in: folder)?.id ?? ""
        let twinTab = manager.newTab(url: EaselPages.url(shared), select: false, in: twin)
        manager.togglePin(twinTab)
        manager.close(twinTab)
        let twinShown = !shared.isEmpty && !EaselPages.locked().contains(shared)
        record(
            "easels: a locked space's archived easel stays hidden after the space is renamed, and an open space of its name keeps its own",
            renamedHidden && !renamedOpened && !renamedDeleted && twinShown,
            "hidden \(renamedHidden), opened \(renamedOpened), deleted \(renamedDeleted), namesake's shown \(twinShown)")

        let legacy = Addons.easels?.create(in: folder)?.id ?? ""
        manager.archive.add(id: UUID(), url: EaselPages.url(legacy), title: "", spaceName: vault.name, name: nil)
        let legacyHidden = EaselPages.locked().contains(legacy), legacyListed = manager.archive.search("", hiding: [vault]).contains { $0.url == EaselPages.url(legacy) }
        record(
            "easels: an easel archived before spaces were recorded hides by its locked space's name",
            !legacy.isEmpty && legacyHidden && !legacyListed, "hidden \(legacyHidden), listed \(legacyListed)")

        let home = manager.currentSpace, asks = OwnerUnlock.check
        var asked = 0
        OwnerUnlock.check = { _ in
            asked += 1
            return false
        }
        manager.selectSpace(vault, animatePosition: false)
        let present = Set(vault.tabs.map(\.id)), known = Set((Addons.easels?.easels(in: folder) ?? []).map(\.id))
        manager.newEasel()
        manager.openEasel(shared)
        try? await Task.sleep(for: .milliseconds(300))
        let added = vault.tabs.filter { !present.contains($0.id) }
        let fresh = (Addons.easels?.easels(in: folder) ?? []).map(\.id).filter { !known.contains($0) }
        OwnerUnlock.check = asks
        for tab in added { manager.close(tab) }
        manager.selectSpace(home, animatePosition: false)
        record(
            "easels: New Easel and opening an easel in a locked space ask to unlock and add nothing",
            added.isEmpty && fresh.isEmpty && asked == 2, "tabs added \(added.count), easels made \(fresh.count), asked \(asked)")

        let made = ([id, shared, legacy] + fresh).filter { !$0.isEmpty }, gone = Set(made.map(EaselPages.url))
        for entry in manager.archive.entries where gone.contains(entry.url) { manager.archive.remove(entry) }
        for easel in made { Addons.easels?.delete(easel, in: folder) }
        vault.requiresUnlock = false
        manager.spaces.removeAll { $0 === vault || $0 === twin }
    }

    /// ⌘E, action.openPopup() and a password manager's popover all reach the pill through `pendingPopup`
    private static func testEaselPopupRequest(manager: TabManager, tab: BrowserTab) async {
        let defaults = UserDefaults.standard
        let toolbar = defaults.object(forKey: BrowserToolbar.shownKey)
        defaults.set(false, forKey: BrowserToolbar.shownKey)
        manager.selectedTabID = tab.id
        try? await Task.sleep(for: .seconds(1))
        let current = manager === BrowserWindows.shared.current
        let extensions = ExtensionManager.shared
        extensions.pendingPopup = .init(extensionID: "selftest.no-such-extension")
        await settle(.seconds(3)) { extensions.pendingPopup == nil }
        let taken = extensions.pendingPopup == nil
        extensions.pendingPopup = nil
        defaults.set(toolbar, forKey: BrowserToolbar.shownKey)
        record(
            "easels: on an easel tab the sidebar pill still takes an extension's popup request",
            current && tab.easelID != nil && taken, "window current \(current), easel \(tab.easelID != nil), taken \(taken)")
    }

    /// a withdrawn catalogue entry stands in for a channel build: both take Easels out of `offered`
    private static func testEaselsNotOffered(manager: TabManager) async {
        let (pinned, wasAdded) = (Addons.manifest[.easels], Addons.added.contains(.easels))
        Addons.manifest[.easels] = [:]
        let (held, listed) = (Addons.shared.installed.contains(.easels), CommandBarEngine(manager: manager).action("new-easel") != nil)
        Addons.shared.uninstall(.easels)
        manager.card = nil
        manager.newEasel()
        let carded = manager.card != nil
        manager.card = nil
        manager.chooseArcEasels()
        let importCarded = manager.card != nil
        await Addons.shared.install(.easels)
        let installed = Addons.shared.installed.contains(.easels) || Addons.added.contains(.easels)
        Addons.manifest[.easels] = pinned
        manager.card = nil
        if wasAdded { await Addons.shared.install(.easels) }
        record(
            "easels: a build that doesn't offer Easels has no New Easel, no Arc import and no install",
            held && !carded && !importCarded && !listed && !installed,
            "added before \(held), offer card \(carded), import card \(importCarded), command \(listed), installed \(installed)")
    }

    private static func testTrustedPlayers() {
        let youtube = "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?autoplay=1&rel=0", vimeo = "https://player.vimeo.com/video/76979871?autoplay=1&dnt=1"
        let table: [(String, String?)] = [
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42&list=PLx", youtube),
            ("https://m.youtube.com/watch?v=dQw4w9WgXcQ", youtube),
            ("https://youtube.com/shorts/dQw4w9WgXcQ", youtube),
            ("https://youtu.be/dQw4w9WgXcQ?t=10", youtube),
            ("https://www.youtube.com/embed/dQw4w9WgXcQ?list=PLx", youtube),
            ("https://www.youtube.com/live/dQw4w9WgXcQ", youtube),
            ("http://www.youtube-nocookie.com/embed/dQw4w9WgXcQ", youtube),
            ("https://vimeo.com/76979871", vimeo),
            ("https://player.vimeo.com/video/76979871?h=abc", vimeo),
            ("https://www.youtube.com/watch?v=dQw4w9WgXc", nil),
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ%22", nil),
            ("https://youtube.com.evil.example/watch?v=dQw4w9WgXcQ", nil),
            ("javascript:alert(1)//youtube.com/watch?v=dQw4w9WgXcQ", nil),
            ("ftp://youtu.be/dQw4w9WgXcQ", nil),
            ("http://vimeo.com/abc", nil),
            ("ftp://vimeo.com/76979871", nil),
            ("https://vimeo.com/1234567890123", nil),
            ("https://example.com/watch?v=dQw4w9WgXcQ", nil),
        ]
        let wrong = table.filter { URL(string: $0.0).flatMap(EaselPlayer.embed)?.absoluteString != $0.1 }.map(\.0)
        record(
            "easels: trusted players: watch, short, youtu.be, embed and Vimeo addresses map to their embed pages; others don't",
            wrong.isEmpty, wrong.joined(separator: " "))
    }

    /// fixtures in the shape of Arc's "Export All Easels" archive, never real Arc data
    private static func testArcEaselImport(into folder: URL) async {
        guard let service = Addons.easels else { return record("easels: Arc import has the add-on", false) }
        let export = FileManager.default.temporaryDirectory.appendingPathComponent("arc-export-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: export) }
        let picture = NSImage(size: NSSize(width: 40, height: 20), flipped: false) { NSColor.systemTeal.setFill(); $0.fill(); return true }
        let png = picture.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) ?? Data()
        let trip = #"""
            {"formatVersion":1,"id":"arc-trip","title":"Trip","palette":"chill","objects":[
            {"frame":{"x":0.05,"y":0.02,"width":0.5,"height":0.06},"zIndex":0,"content":{"type":"text","string":"Lisbon","fontFamily":"clean","paragraphStyle":"h0"}},
            {"frame":{"x":0.05,"y":0.1,"width":0.4,"height":0.2},"zIndex":1,"content":{"type":"image","src":"images/photo.png","altText":"tram"}},
            {"frame":{"x":0.5,"y":0.1,"width":0.3,"height":0.1},"zIndex":2,"content":{"type":"link","source":"https://example.com/tram","title":"Tram 28","image":{"src":"images/photo.png"}}},
            {"frame":{"x":0.5,"y":0.3,"width":0.3,"height":0.2},"zIndex":3,"content":{"type":"webCard","url":"https://example.com/map","title":"Map","image":{"src":"images/gone.png"}}},
            {"frame":{"x":0.1,"y":0.4,"width":0.2,"height":0.1},"zIndex":4,"content":{"type":"shape","kind":"arrow","color":"darkBlue","arrow":{"start":{"x":0,"y":0},"end":{"x":1,"y":1}}}},
            {"frame":{"x":0.1,"y":0.6,"width":0.2,"height":0.2},"zIndex":5,"content":{"type":"poll","question":"Where next?"}},
            {"frame":{"x":0.1,"y":0.9,"width":0.2,"height":0.1},"zIndex":6,"content":{"type":"link","source":"javascript:alert(1)","title":"Run"}},
            {"frame":{"x":0.1,"y":1.0,"width":0.2,"height":0.2},"zIndex":7,"content":{"type":"image","src":"../escape.png"}}]}
            """#
        let notes = #"{"title":"Notes","palette":"vibrant","objects":[{"frame":{"x":0,"y":0,"width":0.3,"height":0.05},"zIndex":0,"content":{"type":"richText","text":"Ideas","formats":[{"type":"bold","location":0,"length":5},{"type":"h2","location":0,"length":5},{"type":"link","location":0,"length":5,"url":"https://example.com"}]}},{"frame":{"x":0.4,"y":0,"width":0.2,"height":0.1},"zIndex":1,"content":{"type":"shape","kind":"rectangle","color":"lightGreen"}},"#
            + #"{"frame":{"x":0.4,"y":0.2,"width":0.3,"height":0.2},"zIndex":2,"content":{"type":"link","source":"https://www.youtube.com/watch?v=dQw4w9WgXcQ","title":"Clip","video":{"url":"https://www.youtube.com/embed/dQw4w9WgXcQ"}}},"#
            + #"{"frame":{"x":0.4,"y":0.2,"width":0.3,"height":0.2},"zIndex":3,"content":{"type":"link","source":"https://www.loom.com/share/0123456789abcdef","title":"Walkthrough","video":{"url":"https://www.loom.com/embed/0123456789abcdef"}}},"#
            + #"{"frame":{"x":0,"y":0.2,"width":0.3,"height":0.05},"zIndex":4,"content":{"type":"text","string":"Code","fontFamily":"mono"}},"#
            + #"{"frame":{"x":0.4,"y":0.2,"width":0.2,"height":0.1},"zIndex":5,"content":{"type":"shape","kind":"circle","color":"mauve"}},"#
            + #"{"frame":{"x":0.4,"y":0.4,"width":0.2,"height":0.1},"zIndex":6,"content":{"type":"shape","kind":"arrow","arrow":{"start":{"x":0,"y":0}}}},"#
            + #"{"frame":{"x":0,"y":0.5,"width":0.3,"height":0.2},"zIndex":7,"content":{"type":"webCard","url":"file:///etc/hosts","title":"Hosts","#
            + #""favicon":{"src":"images/photo.png"},"dateCaptured":"2024-05-01T10:00:00Z","image":{"src":"images/photo.png","altText":"hosts"}}},"#
            + #"{"frame":{"x":0,"y":0.8,"width":0.3,"height":0.1},"zIndex":8,"content":{"type":"link","source":"https://example.com/read","title":"Read","description":"Long"}},"#
            + #"{"frame":{"x":0,"y":0.9,"width":0.3,"height":0.05},"zIndex":9,"content":{"type":"richText","text":"Odd","formats":[{"location":0,"length":3}]}}]}"#
        let images = export.appendingPathComponent("Trip/images", isDirectory: true)
        try? FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        for inner in ["Notes/images", "Bad\u{202E}gnp.exe", "Deep/Inner"] {
            try? FileManager.default.createDirectory(at: export.appendingPathComponent(inner), withIntermediateDirectories: true)
        }
        try? png.write(to: export.appendingPathComponent("Notes/images/photo.png"))
        try? Data("not json".utf8).write(to: export.appendingPathComponent("Bad\u{202E}gnp.exe/easel.json"))
        try? Data(#"{"id":"arc-deep","objects":[]}"#.utf8).write(to: export.appendingPathComponent("Deep/Inner/easel.json"))
        try? png.write(to: images.appendingPathComponent("photo.png"))
        try? png.write(to: export.appendingPathComponent("escape.png"))
        try? Data(trip.utf8).write(to: export.appendingPathComponent("Trip/easel.json"))
        try? Data(notes.utf8).write(to: export.appendingPathComponent("Notes/easel.json"))
        func zipped(_ source: URL) -> URL {
            let archive = FileManager.default.temporaryDirectory.appendingPathComponent("\(source.lastPathComponent).zip")
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-c", "-k", "--sequesterRsrc", source.path, archive.path]
            try? ditto.run()
            ditto.waitUntilExit()
            return archive
        }
        let archive = zipped(export)
        defer { try? FileManager.default.removeItem(at: archive) }
        let swell = FileManager.default.temporaryDirectory.appendingPathComponent("arc-swell-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: swell.appendingPathComponent("Swell/images"), withIntermediateDirectories: true)
        try? (png + Data(count: 8 << 20)).write(to: swell.appendingPathComponent("Swell/images/big.png"))
        try? Data(
            #"{"id":"arc-swell","title":"Swell","objects":[{"frame":{"x":0,"y":0,"width":0.3,"height":0.05},"zIndex":0,"content":{"type":"text","string":"Big"}},{"frame":{"x":0,"y":0.1,"width":0.3,"height":0.3},"zIndex":1,"content":{"type":"image","src":"images/big.png"}}]}"#
                .utf8
        ).write(to: swell.appendingPathComponent("Swell/easel.json"))
        let swollen = zipped(swell)
        defer { try? FileManager.default.removeItem(at: swell); try? FileManager.default.removeItem(at: swollen) }
        if var bytes = try? Data(contentsOf: swollen), let name = bytes.range(of: Data("Swell/images/big.png".utf8), options: .backwards), name.lowerBound >= 46 {
            withUnsafeBytes(of: UInt32(png.count).littleEndian) { bytes.replaceSubrange((name.lowerBound - 22)..<(name.lowerBound - 18), with: $0) }
            try? bytes.write(to: swollen)
        }

        let before = Set(service.easels(in: folder).map(\.id))
        let first = await service.importArc(archive, into: folder)
        func items(_ name: String) -> [[String: Any]] {
            let id = first?.imported.first { $0.name == name }?.id ?? ""
            return (try? Data(contentsOf: folder.appendingPathComponent("\(id)/easel.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["items"] as? [[String: Any]] ?? []
        }
        let tripID = first?.imported.first { $0.name == "Trip" }?.id ?? "", saved = items("Trip")
        let kinds = saved.compactMap { $0["kind"] as? String }
        let assets = saved.compactMap { $0["asset"] as? String }
        let filed = assets.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(tripID)/assets/\($0)").path) }
        record(
            "easels: an Arc export's ZIP brings its easels in with their words, pictures and links",
            first?.imported.map(\.name).sorted() == ["Notes", "Trip"] && kinds == ["text", "image", "link", "link", "arrow"]
                && saved.first?["text"] as? String == "Lisbon" && assets.count == 2 && filed,
            "\(first?.imported.map(\.name) ?? []) \(kinds) \(assets.count) pictures, filed \(filed)")
        let box = items("Notes").first { $0["kind"] as? String == "box" }
        record(
            "easels: Arc's rectangles and circles come in filled",
            box?["filled"] as? Bool == true && saved.contains { $0["kind"] as? String == "arrow" } && !saved.contains { $0["filled"] != nil },
            "box \(box?["filled"] ?? "missing")")
        record(
            "easels: what Arc has that Artemis can't show is left out without a fuss", first?.leftOut == 6, "left out \(first?.leftOut ?? -1)")
        let named = [
            "“poll” objects": 1, "links that aren't web addresses": 1, "pictures missing from the export or unreadable": 1,
            "capture screenshots missing from the export or unreadable": 1, "bold words": 1, "links inside text": 1, "picture descriptions": 2,
            "text fonts": 1, "“mauve” colours, drawn in the shape's usual one": 1, "arrows missing an end": 1, "capture site icons": 1,
            "capture dates": 1, "capture pages that aren't web addresses": 1, "link descriptions": 1, "text formatting Artemis can't read": 1,
            "“vibrant” palettes, shown in Artemis's colours": 1, "easel “Badgnp.exe” (can't be read)": 1, "easels in folders deeper than the export's own": 1,
            "videos from players Artemis doesn't play, which came in as links": 1,
        ]
        let summary = first.map(EaselPages.summary(of:)) ?? "", heading = items("Notes").contains { $0["text"] as? String == "Ideas" && $0["size"] as? String == "heading" }
        record(
            "easels: an Arc import's summary names every kind of thing it left out, and how many",
            first?.skipped == named && named.allSatisfy { summary.contains("• \($0.key): \($0.value)") } && heading
                && summary.split(separator: "\n").first { $0.hasPrefix("•") }?.hasPrefix("• easel") == true && !summary.unicodeScalars.contains("\u{202E}"),
            "\(first?.skipped.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" } ?? [])")
        let clip = items("Notes").first { $0["kind"] as? String == "link" }, clipURL = (clip?["url"] as? String).flatMap(URL.init(string:))
        record(
            "easels: an Arc video link comes in playable",
            clipURL?.absoluteString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ" && clipURL.map(EaselPages.shared.isVideo) == true,
            clipURL?.absoluteString ?? "no link")
        let again = await service.importArc(archive, into: folder), folderOnly = await service.importArc(export.appendingPathComponent("Notes"), into: folder)
        record(
            "easels: importing the same export twice makes no duplicates",
            again?.imported.isEmpty == true && again?.already == 2 && folderOnly?.already == 1 && service.easels(in: folder).count == before.count + 2,
            "again \(again?.imported.count ?? -1)/\(again?.already ?? -1), folder \(folderOnly?.already ?? -1)")
        let stray = await service.importArc(export.appendingPathComponent("escape.png"), into: folder)
        record("easels: a file that isn't an Arc export brings nothing in", stray == nil)
        let racing = [Task { await service.importArc(swollen, into: folder) }, Task { await service.importArc(swollen, into: folder) }]
        var both: [EaselImport] = []
        for task in racing { if let done = await task.value { both.append(done) } }
        record(
            "easels: two imports of one export at once bring it in once",
            both.map(\.imported.count).reduce(0, +) == 1 && both.map(\.already).reduce(0, +) == 1, "\(both.map { ($0.imported.count, $0.already) })")
        let swelled = both.first { !$0.imported.isEmpty }, swellID = swelled?.imported.first?.id ?? ""
        let swellKinds = ((try? Data(contentsOf: folder.appendingPathComponent("\(swellID)/easel.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["items"] as? [[String: Any]] ?? []).compactMap { $0["kind"] as? String }
        record(
            "easels: a picture that unpacks past the size its ZIP states is left out, never unpacked",
            swellKinds == ["text"] && swelled?.leftOut == 1, "\(swellKinds), left out \(swelled?.leftOut ?? -1)")
        for easel in service.easels(in: folder) where !before.contains(easel.id) {
            dropEasel(easel.id, in: folder)
        }

        // a real export, when one is placed here; only counts and kinds reach the log
        let real = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/artemis/easels/real-export.zip")
        guard FileManager.default.fileExists(atPath: real.path) else { return }
        let temp = FileManager.default.temporaryDirectory
        for left in (try? FileManager.default.contentsOfDirectory(atPath: temp.path)) ?? [] where left.hasPrefix("arc-real-") {
            try? FileManager.default.removeItem(at: temp.appendingPathComponent(left))
        }
        let scratch = temp.appendingPathComponent("arc-real-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let started = Date(), result = await service.importArc(real, into: scratch), took = Date().timeIntervalSince(started)
        var tally: [String: Int] = [:], pictures = 0, present = 0
        for easel in result?.imported ?? [] {
            let items = (try? Data(contentsOf: scratch.appendingPathComponent("\(easel.id)/easel.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["items"] as? [[String: Any]] ?? []
            for item in items {
                tally[item["kind"] as? String ?? "?", default: 0] += 1
                guard let asset = item["asset"] as? String else { continue }
                pictures += 1
                if FileManager.default.fileExists(atPath: scratch.appendingPathComponent("\(easel.id)/assets/\(asset)").path) { present += 1 }
            }
        }
        record(
            "easels: the real Arc export comes in",
            result?.imported.isEmpty == false && present == pictures,
            "\(result?.imported.count ?? -1) easels, left out \(result?.leftOut ?? -1), \(tally.sorted { $0.key < $1.key }), pictures \(present)/\(pictures), \(String(format: "%.1f", took)) s")
    }

    /// `files` as a ZIP, each raw-deflated when that fits a quarter of it, else stored; `central` lists the
    /// directory's names by file index, one each by default. CRCs are 0: the reader never checks them
    nonisolated private static func easelZip(_ files: [(name: String, data: Data)], central: [(name: String, file: Int)]? = nil) -> Data {
        func put<T: FixedWidthInteger>(_ value: T, _ out: inout Data) { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        var out = Data(), entries: [(method: UInt16, packed: Int, size: Int, offset: Int)] = []
        for (name, data) in files {
            var packed = Data(count: data.count / 4 + 64)
            let made = packed.withUnsafeMutableBytes { to in
                data.withUnsafeBytes { from in
                    compression_encode_buffer(
                        to.bindMemory(to: UInt8.self).baseAddress!, to.count, from.bindMemory(to: UInt8.self).baseAddress!, from.count, nil, COMPRESSION_ZLIB)
                }
            }
            packed = made > 0 ? packed.prefix(made) : data
            let method: UInt16 = made > 0 ? 8 : 0
            entries.append((method, packed.count, data.count, out.count))
            put(UInt32(0x0403_4b50), &out)
            put(UInt16(20), &out)
            put(UInt16(0), &out)
            put(method, &out)
            put(UInt64(0), &out)  // time, date, CRC
            put(UInt32(packed.count), &out)
            put(UInt32(data.count), &out)
            put(UInt16(name.utf8.count), &out)
            put(UInt16(0), &out)
            out.append(contentsOf: name.utf8)
            out.append(packed)
        }
        let start = out.count, names = central ?? files.indices.map { (name: files[$0].name, file: $0) }
        for (name, file) in names {
            let entry = entries[file]
            put(UInt32(0x0201_4b50), &out)
            put(UInt32(20 | 20 << 16), &out)
            put(UInt16(0), &out)
            put(entry.method, &out)
            put(UInt64(0), &out)  // time, date, CRC
            put(UInt32(entry.packed), &out)
            put(UInt32(entry.size), &out)
            put(UInt16(name.utf8.count), &out)
            put(UInt64(0), &out)  // extra, comment, disk, internal attributes
            put(UInt32(0), &out)
            put(UInt32(entry.offset), &out)
            out.append(contentsOf: name.utf8)
        }
        let size = out.count - start
        put(UInt32(0x0605_4b50), &out)
        put(UInt32(0), &out)
        put(UInt16(names.count), &out)
        put(UInt16(names.count), &out)
        put(UInt32(size), &out)
        put(UInt32(start), &out)
        put(UInt16(0), &out)
        return out
    }

    /// Arc exports built to fill the disk; each record fails on an import with no limits
    private static func testArcEaselLimits(into folder: URL) async {
        guard let service = Addons.easels else { return record("easels: Arc import limits have the add-on", false) }
        func listed() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }
        /// the import's result and the bytes it left under `folder`, which is then as it was
        func importing(_ zip: Data) async -> (result: EaselImport?, written: Int) {
            let archive = FileManager.default.temporaryDirectory.appendingPathComponent("arc-limits-\(UUID().uuidString).zip")
            defer { try? FileManager.default.removeItem(at: archive) }
            try? zip.write(to: archive)
            let before = listed(), result = await service.importArc(archive, into: folder)
            let made = listed().subtracting(before).map { folder.appendingPathComponent($0, isDirectory: true) }
            defer { made.forEach { try? FileManager.default.removeItem(at: $0) } }
            let written = made.flatMap { (FileManager.default.enumerator(at: $0, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL]) ?? [] }
                .reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            return (result, written)
        }
        func counts(_ result: EaselImport?) -> String {
            "imported \(result?.imported.count ?? -1), already \(result?.already ?? -1), left out \(result?.leftOut ?? -1)"
        }
        func easel(_ name: String, picture: String?) -> Data {
            let content = picture.map { #"{"type":"image","src":"\#($0)"}"# } ?? #"{"type":"text","string":"One"}"#
            return Data(#"{"id":"\#(name)","title":"\#(name)","objects":[{"frame":{"x":0,"y":0,"width":0.5,"height":0.5},"zIndex":0,"content":\#(content)}]}"#.utf8)
        }

        let alias = await importing(easelZip([("a/easel.json", easel("arc-alias", picture: nil))], central: [("a/easel.json", 0), ("b/easel.json", 0)]))
        record(
            "easels: an Arc ZIP whose two names point at one entry brings in one easel",
            alias.result?.imported.count == 1 && alias.result?.already == 0, counts(alias.result))

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        let padded = (rep?.representation(using: .png, properties: [:]) ?? Data()) + Data(count: 20 << 20)
        let decodes = CGImageSourceCreateWithData(padded as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.width == 64
        let pad = await importing(easelZip([("Pad/easel.json", easel("arc-pad", picture: "images/pad.png")), ("Pad/images/pad.png", padded)]))
        record(
            "easels: an Arc picture padded past its pixels is stored re-encoded",
            decodes && pad.result?.imported.count == 1 && pad.result?.leftOut == 0 && pad.written < 1 << 20,
            decodes ? "\(counts(pad.result)), \(pad.written) bytes stored" : "the padded PNG doesn't decode with ImageIO, so the fixture proves nothing")

        let swamp = await Task.detached { () -> Data in
            let table = (0..<256).map { n in (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }
            func put(_ value: UInt32, _ out: inout Data) { withUnsafeBytes(of: value.bigEndian) { out.append(contentsOf: $0) } }
            func chunk(_ type: String, _ body: Data, _ out: inout Data) {
                let typed = Data(type.utf8) + body
                put(UInt32(body.count), &out)
                out.append(typed)
                put(~typed.withUnsafeBytes { $0.reduce(~UInt32(0)) { c, byte in table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) } }, &out)
            }
            // the PNG stays just under ArcImport's 64 MB a file
            let side = 4092, raw = side * (1 + side * 4)
            var header = Data()
            put(UInt32(side), &header)
            put(UInt32(side), &header)
            header.append(contentsOf: [8, 6, 0, 0, 0])
            var idat = Data([0x78, 0x01])
            idat.reserveCapacity(raw + 8192)
            for at in stride(from: 0, to: raw, by: 65535) {
                let length = UInt16(min(65535, raw - at))
                idat.append(at + Int(length) == raw ? 1 : 0)
                withUnsafeBytes(of: length.littleEndian) { idat.append(contentsOf: $0) }
                withUnsafeBytes(of: (~length).littleEndian) { idat.append(contentsOf: $0) }
                idat.append(Data(count: Int(length)))
            }
            put(UInt32(raw % 65521) << 16 | 1, &idat)  // Adler-32 of `raw` zero bytes
            var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            chunk("IHDR", header, &png)
            chunk("IDAT", idat, &png)
            chunk("IEND", Data(), &png)
            let image = #"{"type":"webCard","url":"https://example.com/big","favicon":{"src":"f.png"},"image":{"src":"images/big.png"}}"#
            return SelfTest.easelZip(
                (0..<17).flatMap {
                    [
                        (name: "Big\($0)/easel.json", data: Data(#"{"id":"arc-big-\#($0)","objects":[{"frame":{"x":0,"y":0,"width":0.5,"height":0.5},"zIndex":0,"content":\#(image)}]}"#.utf8)),
                        (name: "Big\($0)/images/big.png", data: png),
                    ]
                })
        }.value
        let big = await importing(swamp)
        record(
            "easels: an Arc export that unpacks past 1 GB stops partway",
            (big.result?.imported.count ?? 17) < 17 && big.written <= (1 << 30) + (64 << 20), "\(counts(big.result)), \(big.written >> 20) MB written from a \(swamp.count >> 10) KB ZIP")
        record("easels: a stopped import says so", big.result?.stopped == true)
        record(
            "easels: a stopped import names only what it left out of the easels that came in",
            big.result.map { $0.skipped["capture site icons"] ?? 0 == $0.imported.count && $0.skipped["easels after where it stopped"] == $0.leftOut } == true,
            "\(big.result?.skipped ?? [:]), left out \(big.result?.leftOut ?? -1)")
    }
}
/// a page's request for an easel address, as a subresource
private final class EaselProbe: NSObject, WKURLSchemeTask {
    let request: URLRequest
    var status = 0

    init(_ url: URL) {
        var request = URLRequest(url: url)
        request.mainDocumentURL = URL(string: "https://easels.selftest.example/")
        self.request = request
    }

    func didReceive(_ response: URLResponse) { status = (response as? HTTPURLResponse)?.statusCode ?? 0 }
    func didReceive(_ data: Data) {}
    func didFinish() {}
    func didFailWithError(_ error: any Error) {}
}
#endif
