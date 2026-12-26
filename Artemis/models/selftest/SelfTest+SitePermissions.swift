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

extension TabManager {
    /// answers the site's question this window shows
    func answerPermission(_ decision: PermissionDecision, remember: Bool) {
        if let currentPermissionRequest { answer(currentPermissionRequest, decision, remember: remember) }
    }
}

extension SelfTest {
    /// the capture wiring, not the hardware: a real page's request reaches the app, a
    /// refusal reaches the page, and an answer is remembered. opening the camera itself
    /// would raise a TCC prompt no run can answer
    static func testSitePermissions(manager: TabManager) async {
        let store = manager.currentProfile.sitePermissions
        let origin = "https://permissions.selftest.example"
        store.forget(origin)

        // an answer given just before a quit must survive it
        store.set(.allow, for: origin, .microphone, ephemeral: false)
        store.saveNow()
        let onDisk = AppStorageLocation.loadDurable(
            [String: SitePermissionRecord].self,
            from: AppStorageLocation.file("permissions.json"))
        record(
            "permissions: saveNow lands before it returns",
            onDisk?[origin] != nil, "\(onDisk?.count ?? -1) records on disk")
        store.forget(origin)

        // remembered answers are used without asking
        store.set(.allow, for: origin, .camera, ephemeral: false)
        var decided: PermissionDecision?
        manager.requestPermission([.camera], origin: origin, tab: nil) { decided = $0 }
        record("permissions: a remembered allow answers without asking", decided == .allow)
        record("permissions: nothing queued for a known site", manager.permissionQueue.isEmpty)

        // one "no" is a no, even alongside a yes
        store.set(.deny, for: origin, .microphone, ephemeral: false)
        decided = nil
        manager.requestPermission([.camera, .microphone], origin: origin, tab: nil) { decided = $0 }
        record("permissions: a mixed answer refuses the pair", decided == .deny)

        // an unknown site is asked
        store.forget(origin)
        decided = nil
        manager.requestPermission([.camera, .microphone], origin: origin, tab: nil) { decided = $0 }
        record("permissions: an unknown site raises a prompt", manager.permissionQueue.count == 1)
        record(
            "permissions: the prompt names the site and what it wants",
            manager.currentPermissionRequest?.origin == origin
                && manager.currentPermissionRequest?.permissions.count == 2)
        manager.answerPermission(.allow, remember: true)
        record("permissions: answering reaches the page", decided == .allow)
        record("permissions: the queue empties", manager.permissionQueue.isEmpty)
        record(
            "permissions: the answer is remembered for both",
            store.decision(for: origin, .camera, ephemeral: false) == .allow
                && store.decision(for: origin, .microphone, ephemeral: false) == .allow)

        // an answer given without "remember" is not written down
        store.forget(origin)
        manager.requestPermission([.location], origin: origin, tab: nil) { _ in }
        manager.answerPermission(.allow, remember: false)
        record(
            "permissions: an unremembered answer isn't stored",
            store.decision(for: origin, .location, ephemeral: false) == nil)

        // the prompt on screen: input already on its way as it appears grants nothing
        decided = nil
        manager.requestPermission([.camera], origin: origin, tab: nil) { decided = $0 }
        if let request = manager.currentPermissionRequest {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            let hosting = NSHostingView(rootView: PermissionPrompt(request: request).environment(manager))
            window.contentView = hosting
            window.orderFrontRegardless()
            hosting.layoutSubtreeIfNeeded()
            func allow(in e: NSObject, depth: Int = 0) -> NSObject? {
                func ax(_ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
                if ax("accessibilityLabel") as? String == "Allow" { return e }
                guard depth < 20 else { return nil }
                return (ax("accessibilityChildren") as? [Any] ?? []).lazy
                    .compactMap { ($0 as? NSObject).flatMap { allow(in: $0, depth: depth + 1) } }.first
            }
            func pressReturn() {
                guard let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                    isARepeat: false, keyCode: 36)
                else { return }
                if !window.performKeyEquivalent(with: event) { window.keyDown(with: event) }
            }
            let early = allow(in: hosting)
            _ = early?.perform(Selector(("accessibilityPerformPress")))
            pressReturn()
            try? await Task.sleep(for: .milliseconds(100))
            record(
                "permissions: a press or Return landing as the prompt appears allows nothing",
                early != nil && decided == nil && manager.currentPermissionRequest === request, "\(String(describing: decided))")
            try? await Task.sleep(for: PermissionPrompt.armDelay + .milliseconds(400))
            pressReturn()
            try? await Task.sleep(for: .milliseconds(100))
            record("permissions: Return never allows", decided == nil, "\(String(describing: decided))")
            _ = allow(in: hosting)?.perform(Selector(("accessibilityPerformPress")))
            try? await Task.sleep(for: .milliseconds(100))
            record(
                "permissions: once armed, Allow allows, and remembers nothing unless asked to",
                decided == .allow && store.decision(for: origin, .camera, ephemeral: false) == nil,
                "\(String(describing: decided))")
            window.close()
        } else {
            record("permissions: the prompt hosts for the arming checks", false)
        }
        while manager.permissionQueue.contains(where: { $0.origin == origin }) { manager.answerPermission(.deny, remember: false) }
        store.forget(origin)

        // and the burner space never writes one to disk
        store.set(.allow, for: origin, .camera, ephemeral: true)
        record(
            "permissions: an incognito answer stays in memory",
            store.decision(for: origin, .camera, ephemeral: true) == .allow
                && store.decision(for: origin, .camera, ephemeral: false) == nil)
        store.forget(origin)
        store.set(.allow, for: origin, .camera, ephemeral: false)
        store.set(.deny, for: origin, .microphone, ephemeral: false)
        let inherited = [store.decision(for: origin, .camera, ephemeral: true), store.decision(for: origin, .microphone, ephemeral: true)]
        record(
            "permissions: incognito asks again where a site was allowed, and keeps what was blocked",
            inherited == [nil, .deny], "\(inherited)")
        store.forget(origin)

        // a download nobody clicked for
        let downloads = "https://downloads.selftest.example"
        store.forget(downloads)
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        await settle { tab.webView.window != nil }
        let saved = DownloadManager.shared.items.count
        let asked = { manager.permissionQueue.contains { $0.origin == downloads && $0.permissions == [.downloads] } }
        func load(_ body: String) async {
            // a press in no window: none in this one is fresh enough to spend
            await pressNatively(on: nil)
            tab.webView.loadHTMLString("<html><body>\(body)</body></html>", baseURL: URL(string: downloads + "/"))
            await settle(.seconds(6)) { !tab.webView.isLoading }
        }
        let unprompted = """
            <a id=f download=x.txt href="data:text/plain,x">x</a>
            <script>for (let i = 0; i < 3; i++) document.getElementById('f').click()</script>
            """
        await load(unprompted)
        await settle(.seconds(3)) { asked() }
        record("permissions: a download no one clicked for asks the site first", asked())
        try? await Task.sleep(for: .milliseconds(500))
        let waiting = manager.permissionQueue.filter { $0.origin == downloads }.count
        record("permissions: a page's repeated downloads wait as one question", waiting == 1, "\(waiting)")
        manager.answerPermission(.deny, remember: false)
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "permissions: refusing it saves nothing and answers them all",
            DownloadManager.shared.items.count == saved && !asked())

        // a remembered answer settles the site's other waiting questions, whichever page asked
        let remembered = "https://remember.selftest.example"
        store.forget(remembered)
        var heard: [PermissionDecision] = []
        for asker in [tab, nil] {
            manager.requestPermission([.downloads], origin: remembered, tab: asker) { heard.append($0) }
        }
        manager.answerPermission(.deny, remember: true)
        record(
            "permissions: remembering an answer settles the site's other questions",
            heard == [.deny, .deny] && !manager.permissionQueue.contains { $0.origin == remembered }, "\(heard)")
        store.forget(remembered)

        await load(
            """
            <iframe sandbox="allow-scripts allow-downloads" srcdoc="\(unprompted.replacingOccurrences(of: "\"", with: "&quot;"))"></iframe>
            """)
        try? await Task.sleep(for: .milliseconds(800))
        record(
            "permissions: another origin's frame downloads nothing and asks nothing",
            !asked() && DownloadManager.shared.items.count == saved)

        // a file the app asked for, with no press anywhere
        await pressNatively(on: nil)
        let earlier = Set(DownloadManager.shared.items.map(\.id))
        if let file = URL(string: "data:application/octet-stream;base64,aGVsbG8=") { tab.load(file) }
        await settle(.seconds(6)) { DownloadManager.shared.items.contains { !earlier.contains($0.id) } }
        let fetched = DownloadManager.shared.items.first { !earlier.contains($0.id) }
        record("permissions: a download the app started goes ahead unasked", fetched != nil && !asked())
        await settle { tab.requestedURL == nil }
        record("address: a requested load that became a download leaves nothing requested", tab.requestedURL == nil)
        if let fetched {
            await settle(.seconds(10)) { fetched.state != .downloading }
            DownloadManager.shared.remove(fetched)
            if let file = fetched.destination { try? FileManager.default.removeItem(at: file) }
        }

        store.set(.deny, for: downloads, .downloads, ephemeral: false)
        await load(unprompted)
        try? await Task.sleep(for: .milliseconds(800))
        record(
            "permissions: a site set to Block downloads nothing, unasked",
            !asked() && DownloadManager.shared.items.count == saved)
        manager.close(tab)
        manager.selectedTabID = previous
        store.forget(downloads)

        // a tab reopened at a file's address asks before saving it
        if let file = serveLoopback("hello", type: "application/octet-stream") {
            let fileSite = "http://127.0.0.1:\(file.port)"
            let reopened = manager.newTab(url: nil, select: false)
            let before = Set(DownloadManager.shared.items.map(\.id))
            reopened.park(at: URL(string: fileSite + "/file.bin")!)
            reopened.activateIfNeeded()
            let reopenAsked = { manager.permissionQueue.contains { $0.tabID == reopened.id && $0.origin == fileSite && $0.permissions == [.downloads] } }
            await settle(.seconds(6)) { reopenAsked() || DownloadManager.shared.items.contains { !before.contains($0.id) } }
            let wasAsked = reopenAsked(), saved = DownloadManager.shared.items.filter { !before.contains($0.id) }
            if let index = manager.permissionQueue.firstIndex(where: { $0.tabID == reopened.id }) { manager.permissionQueue.remove(at: index).answer(.deny) }
            record("permissions: a reopened tab whose page turns out to be a file asks before downloading it", wasAsked && saved.isEmpty,
                "asked \(wasAsked), saved \(saved.count)")
            for item in saved {
                await settle(.seconds(10)) { item.state != .downloading }
                DownloadManager.shared.remove(item)
                if let path = item.destination { try? FileManager.default.removeItem(at: path) }
            }
            manager.close(reopened)
            shutdown(file.socket, SHUT_RDWR)
            close(file.socket)
        } else {
            record("permissions: a reopened tab's file is served", false)
        }

        await testLiveCapturePermission(manager: manager)
    }
}
#endif
