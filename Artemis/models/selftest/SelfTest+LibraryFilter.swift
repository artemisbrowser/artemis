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
    /// the Library button's recent-downloads peek waits out a rested pointer
    /// the Library's downloads filter, opened and its kinds, types and orders taken through it
    static func testLibraryFilter(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("library filter: the window is up", false)
        }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func labels(in e: NSObject, depth: Int = 0) -> [(String, NSObject)] {
            guard depth < 60 else { return [] }
            let children = (ax(e, "accessibilityChildren") as? [Any] ?? []).flatMap { ($0 as? NSObject).map { labels(in: $0, depth: depth + 1) } ?? [] }
            return ((ax(e, "accessibilityLabel") as? String).map { [($0, e)] } ?? []) + children
        }
        func labelled(_ label: String) -> NSObject? { labels(in: content).first { $0.0 == label }?.1 }
        // each written a byte longer than the one before, so the size order is the order here
        let kinds = ["png", "mov", "zip", "txt", "woff2", "mp3", "qqq"]
        func frame(_ e: NSObject?) -> NSRect? { e.flatMap { ax($0, "accessibilityFrame") as? NSValue }?.rectValue }
        /// the test's files in the list, top first
        func order() -> [String] {
            labels(in: content).compactMap { label in kinds.first { label.0.contains("selftest-filter.\($0)") }.map { ($0, frame(label.1)?.maxY ?? 0) } }
                .sorted { $0.1 > $1.1 }.map(\.0)
        }
        func listed() -> Set<String> { Set(order()) }
        func press(_ label: String) async -> Bool {
            await settle { labelled(label) != nil }
            return labelled(label)?.perform(Selector(("accessibilityPerformPress"))) != nil
        }
        func value() -> String? { labelled("Filter downloads").flatMap { ax($0, "accessibilityValue") as? String } }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-filter-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, kind) in kinds.enumerated() {
            try? Data(repeating: 120, count: index + 1).write(to: folder.appendingPathComponent("selftest-filter.\(kind)"))
        }
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: DownloadManager.folderKey), defaults.object(forKey: LibraryMode.storageKey))
        let sortKeys = ["libraryDownloadSort", "libraryDownloadSortAscending"], savedSort = sortKeys.map(defaults.object(forKey:))
        sortKeys.forEach(defaults.removeObject(forKey:))
        let was = (manager.isLibraryOpen, manager.isSidebarCollapsed)
        defaults.set(folder.path, forKey: DownloadManager.folderKey)
        defaults.set(LibraryMode.downloads.rawValue, forKey: LibraryMode.storageKey)
        manager.isSidebarCollapsed = false
        manager.isLibraryOpen = true
        defer {
            defaults.set(saved.0, forKey: DownloadManager.folderKey)
            defaults.set(saved.1, forKey: LibraryMode.storageKey)
            for (key, value) in zip(sortKeys, savedSort) { defaults.set(value, forKey: key) }
            (manager.isLibraryOpen, manager.isSidebarCollapsed) = was
            try? FileManager.default.removeItem(at: folder)
        }
        await settle(.seconds(6)) { listed().count == kinds.count && labelled("Filter downloads") != nil }
        // a control made while the library slides in can keep a frame from mid-slide, so nothing is pressed until it lands
        var slid: [NSRect?] = [], held = 0
        await settle(.seconds(6)) {
            let now = labels(in: content).filter { $0.0 == "Filter downloads" || $0.0.contains("selftest-filter.") }.map { frame($0.1) }
            held = now == slid ? held + 1 : 0
            slid = now
            return held == 10
        }
        record("library filter: the library has slid in and its frames hold still before the control is pressed", held == 10, "\(slid.count) frames")
        record(
            "library filter: closed, it is one control saying what is filtered for, with no options to reach",
            value() == "All" && labelled("Images") == nil && listed().count == kinds.count, "\(value() ?? "none"), \(listed().sorted())")

        var wrong: [String] = []
        for (option, expected) in [
            ("Images", ["png"]), ("Movies", ["mov"]), ("Audio", ["mp3"]), ("Documents", ["txt"]), ("Archives", ["zip"]),
            ("Fonts", ["woff2"]), ("Other", ["qqq"]), ("All", kinds),
        ] {
            let pressed = await press("Filter downloads"), chosen = await press(option)
            await settle { listed() == Set(expected) && value() == option }
            if !pressed || !chosen || listed() != Set(expected) || value() != option {
                wrong.append("\(option): opened \(pressed), chose \(chosen), lists \(listed().sorted()), says \(value() ?? "none")")
            }
        }
        record("library filter: each kind taken from the open panel leaves only its files listed, and the control says it", wrong.isEmpty, wrong.joined(separator: "; "))

        /// a key by its code, or with none a press low in the window, far from the glass
        func send(_ key: UInt16?) {
            let event = key.flatMap {
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: $0)
            } ?? NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: content.bounds.midX, y: 4), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            event.map(NSApp.sendEvent)
        }
        func open() async -> Bool {
            let pressed = await press("Filter downloads")
            await settle { labelled("Images") != nil }
            return pressed && labelled("Images") != nil
        }
        for (name, key) in [("Escape", 53 as UInt16?), ("a press elsewhere in the window", nil)] {
            let opened = await open()
            send(key)
            await settle { labelled("Images") == nil }
            record(
                "library filter: \(name) closes it and changes nothing",
                opened && labelled("Images") == nil && value() == "All" && listed().count == kinds.count,
                "opened \(opened), options left \(labelled("Images") != nil), says \(value() ?? "none")")
        }
        func fields(in e: NSObject, depth: Int = 0) -> [NSRect] {
            guard depth < 60 else { return [] }
            let own = ax(e, "accessibilityRole") as? String == NSAccessibility.Role.textField.rawValue ? frame(e).map { [$0] } ?? [] : []
            return own + (ax(e, "accessibilityChildren") as? [Any] ?? []).flatMap { ($0 as? NSObject).map { fields(in: $0, depth: depth + 1) } ?? [] }
        }
        /// the pill and the text field on its row, once two reads 200 ms apart agree
        func rested() async -> (pill: NSRect, search: NSRect)? {
            // a closing spring is given time to land: mid-flight, two reads can agree
            try? await Task.sleep(for: .seconds(1))
            var last: [NSRect] = []
            for _ in 0..<20 {
                let pill = frame(labelled("Filter downloads"))
                let now = [pill, pill.flatMap { pill in fields(in: content).first { $0.minY < pill.midY && pill.midY < $0.maxY } }].compactMap { $0 }
                if now.count == 2, now == last { return (now[0], now[1]) }
                last = now
                try? await Task.sleep(for: .milliseconds(200))
            }
            return nil
        }
        if let closed = await rested() {
            let opened = await open()
            // the spring comes to rest
            try? await Task.sleep(for: .seconds(1))
            let chip = frame(labelled("Images")), row = frame(labelled("Sort by Name"))
            let search = fields(in: content).first { $0.minY < closed.pill.midY && closed.pill.midY < $0.maxY }
            record(
                "library filter: open, the panel hangs from the control's top right corner over the search field, which keeps its frame",
                opened && search == closed.search && row.map { abs($0.maxX - closed.pill.maxX) <= 8 } == true
                    && chip.map { $0.maxY < closed.pill.maxY && $0.maxY > closed.pill.maxY - 60 && $0.minX < closed.search.maxX } == true,
                "pill \(closed.pill), first chip \(chip.map { "\($0)" } ?? "none"), sort row \(row.map { "\($0)" } ?? "none"), "
                    + "search \(closed.search) then \(search.map { "\($0)" } ?? "none")")
            let x = frame(labelled("Close filters")), shut = await press("Close filters")
            await settle { labelled("Images") == nil }
            record(
                "library filter: open, its X sits on the control's spot and closes it, changing nothing",
                x.map { abs($0.midX - closed.pill.midX) <= 1 && abs($0.midY - closed.pill.midY) <= 1 } == true && shut
                    && labelled("Images") == nil && value() == "All",
                "pill \(closed.pill), X \(x.map { "\($0)" } ?? "none"), pressed \(shut), options left \(labelled("Images") != nil)")

            /// a mouse click through the window, so the panel's press monitor sees it
            func click(_ rect: NSRect?) {
                guard let rect else { return }
                let at = window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSEvent.mouseEvent(
                        with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                        pressure: type == .leftMouseDown ? 1 : 0
                    ).map(NSApp.sendEvent)
                }
            }
            /// a click, then the spring's time to land
            func rest(after rect: NSRect?) async {
                click(rect)
                try? await Task.sleep(for: .seconds(1))
            }
            click(closed.pill)
            click(closed.pill)
            try? await Task.sleep(for: .seconds(1))
            let shutAgain = labelled("Images") == nil
            await rest(after: closed.pill)
            record(
                "library filter: two clicks with no gap open and shut it, and the next click still opens it",
                shutAgain && labelled("Images") != nil, "shut after the pair \(shutAgain), open after the third \(labelled("Images") != nil)")
            await rest(after: closed.pill)
            // ten clicks on the one spot, each read back 150 ms on, well inside Motion.menu's settle
            var states: [Bool] = []
            for _ in 0..<10 {
                click(closed.pill)
                try? await Task.sleep(for: .milliseconds(150))
                states.append(labelled("Images") != nil)
            }
            try? await Task.sleep(for: .seconds(1))
            let scene = "active \(NSApp.isActive), key \(window.isKeyWindow), X \(labelled("Close filters") != nil)"
            var spammed: [String] = ["toggled \(states == (0..<10).map { $0 % 2 == 0 })", "closed \(labelled("Images") == nil)"]
            var unapplied: [String] = []
            for kind in ["Images", "Movies", "Audio", "Documents", "Archives", "Fonts", "Other", "All"] {
                await rest(after: closed.pill)
                await rest(after: frame(labelled(kind)))
                if value() != kind || labelled("Images") != nil { unapplied.append("\(kind): \(value() ?? "none")") }
            }
            spammed.append("chips \(unapplied.isEmpty ? "all apply" : unapplied.joined(separator: " "))")
            await rest(after: closed.pill)
            await rest(after: frame(labelled("Close filters")))
            spammed.append("X shuts \(labelled("Images") == nil)")
            record(
                "library filter: ten clicks on its spot inside the spring each open or shut it, then every kind applies and its X closes it",
                spammed == ["toggled true", "closed true", "chips all apply", "X shuts true"],
                "open after each click \(states), " + spammed.joined(separator: ", ") + ", " + scene)
            if labelled("Images") != nil { _ = await press("Close filters") }
            await settle { labelled("Images") == nil }
            if value() != "All" { _ = await press("Filter downloads"); _ = await press("All") }
            await settle { value() == "All" && labelled("Images") == nil }
        } else {
            record("library filter: the control and the search field beside it come to rest", false)
        }
        var stepped: [String] = []
        for (arrow, expected) in [(125 as UInt16, "Images"), (126, "All")] {
            let opened = await open()
            send(arrow)
            send(36)
            await settle { value() == expected && labelled("Images") == nil }
            stepped.append("\(opened) \(value() ?? "none")")
        }
        record(
            "library filter: Down and Return take the next kind, Up and Return the one before",
            stepped == ["true Images", "true All"] && listed().count == kinds.count, stepped.joined(separator: ", "))

        var picked: [String] = []
        let opened = await open()
        for (chip, expected) in [(".png", ["png"]), (".zip", ["png", "zip"])] {
            let pressed = await press(chip)
            await settle { listed() == Set(expected) }
            picked.append("\(pressed) \(listed().sorted()) open \(labelled("Images") != nil)")
        }
        send(53)
        await settle { value() == ".png, .zip" }
        picked.append(value() ?? "none")
        // a kind keeps only the picked types its own files have
        let narrowed = await press("Filter downloads"), images = await press("Images")
        await settle { value() == "Images, .png" }
        picked.append("\(narrowed && images) \(value() ?? "none") \(listed().sorted())")
        _ = await open()
        _ = await press("All")
        await settle { value() == "All" && listed().count == kinds.count }
        picked.append("\(value() ?? "none") \(listed().count)")
        record(
            "library filter: types pick several with the panel left open, a kind taken after keeps only its own, and All drops them",
            opened
                && picked == [
                    #"true ["png"] open true"#, #"true ["png", "zip"] open true"#, ".png, .zip", #"true Images, .png ["png"]"#,
                    "All \(kinds.count)",
                ],
            picked.joined(separator: "; "))

        if let bare = await rested() {
            _ = await open()
            for chip in [".png", ".zip", ".mov"] { _ = await press(chip) }
            send(53)
            await settle { value() == ".mov, .png, .zip" }
            let three = await rested()
            record(
                "library filter: with three filters active the control and the search field keep the frames they have with none",
                value() == ".mov, .png, .zip" && three?.pill == bare.pill && three?.search == bare.search,
                "\(value() ?? "none"); pill \(bare.pill) then \(three.map { "\($0.pill)" } ?? "none"), "
                    + "search \(bare.search) then \(three.map { "\($0.search)" } ?? "none")")
            _ = await open()
            _ = await press("All")
            await settle { value() == "All" && listed().count == kinds.count }
        } else {
            record("library filter: the control and the search field beside it come to rest with no filter active", false)
        }

        var orders: [String] = []
        for (sort, expected) in [
            ("Name", kinds.sorted()), ("Name", kinds.sorted().reversed()), ("Size", kinds.reversed()), ("Size", kinds),
            ("Type", kinds.sorted()), ("Date Added", order()),
        ] {
            let pressed = await press("Filter downloads"), chosen = await press("Sort by \(sort)")
            await settle { order() == expected && labelled("Images") == nil }
            if !pressed || !chosen || order() != expected { orders.append("\(sort): opened \(pressed), chose \(chosen), lists \(order())") }
        }
        record(
            "library filter: each order sorts the list by it, a second press turns it round, and the panel closes",
            orders.isEmpty && value() == "All", orders.joined(separator: "; "))

        func textFields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { textFields(in: $0) }
        }
        let search = textFields(in: content).first {
            ($0.placeholderAttributedString?.string ?? $0.placeholderString ?? "").contains("Search Downloads")
        }
        var found: [String] = []
        for (typed, expected) in [("filter.zi", ["zip"]), ("font", ["woff2"]), ("audio", ["mp3"]), ("", kinds)] {
            window.makeFirstResponder(search)
            if let editor = window.firstResponder as? NSTextView {
                editor.insertText(typed, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            }
            await settle { listed() == Set(expected) }
            if listed() != Set(expected) { found.append("\(typed): \(listed().sorted())") }
        }
        window.makeFirstResponder(nil)
        record(
            "library filter: the search keeps files by name and by kind, and emptied keeps them all",
            search != nil && found.isEmpty, "field \(search != nil); \(found.joined(separator: "; "))")
    }
}
#endif
