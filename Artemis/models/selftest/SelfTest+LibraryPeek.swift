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
    static func testLibraryPeek(manager: TabManager) async {
        func sidebarHost(in view: NSView) -> NSView? {
            view is PassthroughHostingView<AnyView>
                ? view : view.subviews.lazy.compactMap { sidebarHost(in: $0) }.first
        }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView,
            let host = sidebarHost(in: content), let primary = NSScreen.screens.first
        else { return record("library peek: the window and its sidebar are up", false) }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func element(_ matches: (String) -> Bool, in e: NSObject, depth: Int = 0) -> NSObject? {
            if let label = ax(e, "accessibilityLabel") as? String, matches(label) { return e }
            guard depth < 60 else { return nil }
            for case let child as NSObject in ax(e, "accessibilityChildren") as? [Any] ?? [] {
                if let found = element(matches, in: child, depth: depth + 1) { return found }
            }
            return nil
        }
        func peekShown() -> Bool { element({ $0.contains("selftest-peek") }, in: content) != nil }
        /// the pointer at `spot`, in screen points from the bottom-left, as the sidebar's host hears it
        func rest(at spot: CGPoint) async {
            CGWarpMouseCursorPosition(CGPoint(x: spot.x, y: primary.frame.maxY - spot.y))
            let inWindow = NSPoint(x: spot.x - window.frame.minX, y: spot.y - window.frame.minY)
            let inside = host.frame.contains(inWindow)
            // AppKit's edges name the host's tracking area; once a real exit has reached the host
            // (a window opening over the resting pointer sends one), it drops edges that name none
            let area = host.trackingAreas.first { $0.owner === host }.map { Int(bitPattern: Unmanaged.passUnretained($0).toOpaque()) }
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                type == .mouseMoved
                    ? NSEvent.mouseEvent(
                        with: type, location: inWindow, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
                    : NSEvent.enterExitEvent(
                        with: type, location: inWindow, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, trackingNumber: area ?? 0, userData: nil)
            }
            if inside {
                event(.mouseEntered).map(host.mouseEntered)
                event(.mouseMoved).map(host.mouseMoved)
            } else {
                event(.mouseMoved).map(host.mouseMoved)
                event(.mouseExited).map(host.mouseExited)
            }
            try? await Task.sleep(for: .milliseconds(80))
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-peek-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<10000 { close(open(folder.appendingPathComponent("bulk-\(index).txt").path, O_CREAT | O_WRONLY, 0o644)) }
        for name in ["selftest-peek-1.pdf", "selftest-peek-2.zip", "selftest-peek-3.txt", "selftest-peek-4.png"] {
            try? Data("peek".utf8).write(to: folder.appendingPathComponent(name))
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("selftest-peek-dir"), withIntermediateDirectories: true)
        try? Data("peek".utf8).write(to: folder.appendingPathComponent(".selftest-peek-dot"))
        var flagged = folder.appendingPathComponent("selftest-peek-flagged.txt")
        try? Data("peek".utf8).write(to: flagged)
        var hidden = URLResourceValues()
        hidden.isHidden = true
        try? flagged.setResourceValues(hidden)
        // a folder changed in the last two seconds is read afresh each time
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: folder.path)
        let defaults = UserDefaults.standard
        let savedFolder = defaults.object(forKey: DownloadManager.folderKey)
        let savedSide = defaults.object(forKey: WindowChrome.sidebarOnRightKey)
        let wasCollapsed = manager.isSidebarCollapsed
        defaults.set(folder.path, forKey: DownloadManager.folderKey)
        defaults.set(false, forKey: WindowChrome.sidebarOnRightKey)
        manager.isLibraryOpen = false
        manager.isSidebarCollapsed = false
        NSApp.activate()
        becomeKey(window)
        let page = CGPoint(x: window.frame.midX + 120, y: window.frame.midY)
        await rest(at: page)
        try? await Task.sleep(for: .milliseconds(900))
        defer {
            if let savedFolder { defaults.set(savedFolder, forKey: DownloadManager.folderKey) } else { defaults.removeObject(forKey: DownloadManager.folderKey) }
            if let savedSide { defaults.set(savedSide, forKey: WindowChrome.sidebarOnRightKey) } else { defaults.removeObject(forKey: WindowChrome.sidebarOnRightKey) }
            manager.isLibraryOpen = false
            manager.isSidebarCollapsed = wasCollapsed
            try? FileManager.default.removeItem(at: folder)
        }
        guard let library = element({ $0 == "Library" }, in: content),
            let frame = (ax(library, "accessibilityFrame") as? NSValue)?.rectValue, frame.width > 0
        else { return record("library peek: the Library button is in the sidebar", false) }
        let button = CGPoint(x: frame.midX, y: frame.midY)

        func displaced() -> Bool { hypot(NSEvent.mouseLocation.x - button.x, NSEvent.mouseLocation.y - button.y) > 3 }
        /// rests on the button until the peek shows: whether it showed by 0.7 s, how long it took, and the rests taken.
        /// A person moving the real pointer mid-wait ends the hover, so that rest alone is taken again
        func hover() async -> (early: Bool, took: Duration, rests: Int) {
            var early = false, rested = ContinuousClock.now, rests = 0
            repeat {
                if rests > 0 {
                    await rest(at: page)
                    try? await Task.sleep(for: .milliseconds(400))
                }
                rests += 1
                rested = .now
                await rest(at: button)
                try? await Task.sleep(for: .milliseconds(620))
                early = peekShown()
                await settle(.seconds(2)) { peekShown() }
            } while !peekShown() && displaced() && rests < 5
            return (early, ContinuousClock.now - rested, rests)
        }
        func state() -> String {
            let now = element({ $0 == "Library" }, in: content).flatMap { (ax($0, "accessibilityFrame") as? NSValue)?.rectValue }
            return "pointer \(NSEvent.mouseLocation) of \(button), button now \(String(describing: now)), key \(window.isKeyWindow), on top "
                + "\(NSWindow.windowNumber(at: button, belowWindowWithWindowNumber: 0) == window.windowNumber), "
                + "library \(manager.isLibraryOpen), collapsed \(manager.isSidebarCollapsed), "
                + "windows \(NSApp.windows.filter(\.isVisible).map { "\(type(of: $0)) \($0.frame)" })"
        }
        func shows(_ name: String) -> Bool { element({ $0.contains(name) }, in: content) != nil }
        let scans = DownloadFile.recentScans
        let cold = await hover()
        record("library peek: no peek after 0.7 s on the button", !cold.early)
        record(
            "library peek: it shows once the pointer has rested 1.0 s, as soon over 10000 files, having read them once",
            shows("selftest-peek-4") && cold.took < .milliseconds(1300) && DownloadFile.recentScans == scans + 1,
            "after \(cold.took), rest \(cold.rests), \(DownloadFile.recentScans - scans) scans; \(state())")
        await rest(at: page)
        await settle(.seconds(2)) { !peekShown() }
        /// a later hover. Once the mini-player group has run the button hears no pointer after its first peek,
        /// and is hovered only by the sidebar laying out under one that rests on it
        func hoverAgain() async {
            await rest(at: button)
            for collapsed in [true, false] {
                manager.isSidebarCollapsed = collapsed
                try? await Task.sleep(for: .milliseconds(800))
            }
            await settle(.seconds(3)) { peekShown() }
        }
        await hoverAgain()
        record(
            "library peek: a second hover over the untouched folder does not read it again",
            peekShown() && DownloadFile.recentScans == scans + 1, "\(DownloadFile.recentScans - scans) scans; \(state())")
        await rest(at: page)
        await settle(.seconds(2)) { !peekShown() }

        let kept = await DownloadFile.recent(4, in: folder)
        let all = await DownloadFile.loadAllOffMain(in: folder)
        record(
            "library peek: it lists the newest four, newest first, as the Library does, past a folder and hidden files",
            kept.map(\.name) == ["selftest-peek-4.png", "selftest-peek-3.txt", "selftest-peek-2.zip", "selftest-peek-1.pdf"]
                && kept.map(\.name) == all.prefix(4).map(\.name) && kept.map(\.contentType) == [.png, .plainText, .zip, .pdf]
                && all.count == 10004 && DownloadFile.recentScans == scans + 1,
            "\(kept.map(\.name)) of \(all.count), \(DownloadFile.recentScans - scans) scans")
        try? Data("peek".utf8).write(to: folder.appendingPathComponent("selftest-peek-5.txt"))
        await hoverAgain()
        record(
            "library peek: a file added since is read, and leads the next peek",
            shows("selftest-peek-5") && !shows("selftest-peek-1") && DownloadFile.recentScans > scans + 1,
            "\(DownloadFile.recentScans - scans) scans; \(state())")

        await rest(at: page)
        await settle(.seconds(2)) { !peekShown() }
        await rest(at: button)
        try? await Task.sleep(for: .milliseconds(500))
        await rest(at: page)
        try? await Task.sleep(for: .milliseconds(1200))
        record("library peek: none when the pointer left before the wait ended", !peekShown())

        await rest(at: button)
        try? await Task.sleep(for: .milliseconds(400))
        _ = library.perform(Selector(("accessibilityPerformPress")))
        let opened = manager.isLibraryOpen
        try? await Task.sleep(for: .milliseconds(1200))
        let railButton = element({ $0 == "Archive" }, in: content).flatMap { (ax($0, "accessibilityFrame") as? NSValue)?.rectValue }
        record(
            "library peek: the Library rail's buttons are at least 60pt tall and 64pt wide",
            (railButton?.height ?? 0) >= 60 && (railButton?.width ?? 0) >= 64,
            "Archive button \(railButton.map { "\($0.size)" } ?? "missing")")
        manager.isLibraryOpen = false
        try? await Task.sleep(for: .milliseconds(300))
        record("library peek: a click during the wait opens Library at once and drops the peek", opened && !peekShown(), "opened \(opened)")
        await rest(at: page)
        try? await Task.sleep(for: .milliseconds(400))
    }
}
#endif
