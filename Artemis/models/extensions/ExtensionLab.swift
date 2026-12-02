// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

@objc private protocol WKPreferencesPeerConnectionSPI {
    func _setPeerConnectionEnabled(_ enabled: Bool)
}

/// `ARTEMIS_DIAG=extlab`: installs each package in `queue.txt` alone, exercises its background,
/// content scripts, popup and options page, removes it and appends one JSON verdict to
/// `results.jsonl`. finished keys are skipped, so a run resumes
@MainActor
enum ExtensionLab {
    /// the lab and the perf bundle (`ARTEMIS_DIAG=perf`, tools/perflab.sh) both run fenced:
    /// no prompt, no modal, no keychain
    nonisolated static let isRequested = AppStorageLocation.isExtensionLab
    nonisolated static let isSweep = ProcessInfo.processInfo.environment["ARTEMIS_DIAG"] == "extlab"

    /// WebRTC's interface scan raises macOS's Local Network prompt; the lab must never prompt
    nonisolated static func quiet(_ preferences: WKPreferences) {
        guard isRequested, preferences.responds(to: Selector(("_setPeerConnectionEnabled:"))) else { return }
        unsafeBitCast(preferences, to: WKPreferencesPeerConnectionSPI.self)._setPeerConnectionEnabled(false)
    }

    /// outside every folder macOS asks consent for
    private static let root = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".cache/artemis/extlab", directoryHint: .isDirectory)

    /// `ARTEMIS_EXTLAB_RUN=name` keeps a run's verdicts and shots in runs/name,
    /// so two builds can sweep the same queue side by side
    private static let output: URL = {
        guard let run = ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_RUN"] else { return root }
        let dir = root.appendingPathComponent("runs/\(run)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// shim reports for the extension under test, keyed by context id
    private static var reports: [String: [(level: String, text: String)]] = [:]

    static func record(_ message: [String: Any], from context: WKWebExtensionContext) {
        guard isSweep, message["artemisCompat"] as? String == "log" else { return }
        reports[context.uniqueIdentifier, default: []].append(
            (message["level"] as? String ?? "log", message["text"] as? String ?? ""))
    }

    static func run(manager: TabManager) async {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "extension lab")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        // a launch onto an empty space opens the ⌘T bar; the lab's pages keep the keyboard
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .seconds(3))

        let em = ExtensionManager.shared
        if let key = ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_MIGRATION"] {
            await migration(key: key, manager: manager)
            return NSApp.terminate(nil)
        }
        if let key = ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_SETTINGSSHOT"] {
            await settingsShot(key: key, manager: manager)
            return NSApp.terminate(nil)
        }
        if let key = ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_PROXYISO"] {
            await proxyIsolation(key: key, manager: manager)
            return NSApp.terminate(nil)
        }
        if let key = ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_ISOLATION"] {
            await isolation(key: key, manager: manager)
            return NSApp.terminate(nil)
        }
        if let key = ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_PAGES"] {
            await pages(key: key, manager: manager)
            return NSApp.terminate(nil)
        }
        if let key = ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_PERSIST"] {
            await persist(key: key)
            return NSApp.terminate(nil)
        }
        if ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_DRIVE"] != nil {
            await drive(manager: manager)
            return NSApp.terminate(nil)
        }
        for ext in em.installed { em.remove(ext) }
        // a proxy left by a package that crashed the last run would stall every page after it
        ExtensionProxyBridge.shared.releaseAll()
        // a crashed run leaves its tabs in the session, and their pages would
        // host the next run's content scripts
        for tab in manager.allTabs where !tab.isEssential { discard(tab, from: manager) }

        let results = output.appendingPathComponent("results.jsonl")
        let done = Set(
            ((try? String(contentsOf: results, encoding: .utf8)) ?? "").split(separator: "\n")
                .compactMap { line in
                    (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["key"]
                        as? String
                })
        let queueFile = ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_QUEUE"] ?? "queue.txt"
        let queue = ((try? String(contentsOf: root.appendingPathComponent(queueFile), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init).filter { !$0.isEmpty && !done.contains($0) }

        // `ARTEMIS_EXTLAB_BATCH=n` relaunches every n packages: a long session drifts, its
        // content scripts sending from pages no tab owns
        let batch = Int(ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_BATCH"] ?? "") ?? .max
        for (index, key) in queue.enumerated() {
            if index == batch {
                try? Data().write(to: output.appendingPathComponent("batch-exit"))
                return NSApp.terminate(nil)
            }
            let verdict = await test(key: key, manager: manager)
            append(verdict, to: results)
        }
        append(["key": "__done__", "at": Date().timeIntervalSince1970], to: results)
        // `ARTEMIS_EXTLAB_HOLD=1` stays up for heap inspection
        guard ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_HOLD"] == nil else { return }
        NSApp.terminate(nil)
    }

    /// `ARTEMIS_EXTLAB_PERSIST=key`: keep one package installed across launches
    /// and record what it reports on each boot, to prove its state survives
    private static func persist(key: String) async {
        let em = ExtensionManager.shared
        for other in em.installed where !key.contains(other.id) && other.name != "Lab Persist Probe" {
            em.remove(other)
        }
        var ext = em.installed.first
        if ext == nil, let fresh = try? await em.installFromDisk(root.appendingPathComponent(key)) {
            em.setEnabled(fresh, true)
            ext = fresh
        }
        guard let ext else { return }
        try? await Task.sleep(for: .seconds(6))
        // `ARTEMIS_EXTLAB_RELOAD=1` loads it again past WebKit's five-second launch window
        if ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_RELOAD"] != nil {
            em.setEnabled(ext, false)
            em.setEnabled(ext, true)
            try? await Task.sleep(for: .seconds(6))
        }
        append([
            "key": key, "at": Date().timeIntervalSince1970,
            "id": ext.context.uniqueIdentifier, "baseURL": ext.context.baseURL.absoluteString,
            "console": (reports.removeValue(forKey: ext.context.uniqueIdentifier) ?? []).map(\.text),
        ], to: output.appendingPathComponent("results.jsonl"))
    }

    /// `ARTEMIS_EXTLAB_ISOLATION=key`: one package in two profiles. each instance
    /// reports what it can reach; then it is switched off in the second profile
    /// and a page there must not run its content script
    private static func isolation(key: String, manager: TabManager) async {
        let em = ExtensionManager.shared
        for ext in em.installed { em.remove(ext) }
        let other = manager.profiles.first { $0.name == "Lab B" }
            ?? manager.createProfile(name: "Lab B", icon: "flask")
        let home = manager.spaces.first { $0.profileID == Profile.defaultID }!
        let away = manager.spaces.first { $0.profileID == other.id }
            ?? manager.createSpace(name: "Lab B", icon: "flask", appearance: home.appearance, profileID: other.id)
        guard let ext = try? await em.installFromDisk(root.appendingPathComponent(key)) else { return }
        em.setEnabled(ext, true)

        manager.selectSpace(home)
        _ = manager.newTab(url: URL(string: "https://example.com/?profile=A")!)
        try? await Task.sleep(for: .seconds(5))
        manager.selectSpace(away)
        _ = manager.newTab(url: URL(string: "https://example.org/?profile=B")!)
        try? await Task.sleep(for: .seconds(8))

        em.setEnabled(ext, false, in: other.id)
        _ = manager.newTab(url: URL(string: "https://example.net/?profile=B-after-off")!)
        try? await Task.sleep(for: .seconds(6))

        append([
            "key": key, "at": Date().timeIntervalSince1970, "profiles": ext.profiles.map(\.uuidString),
            "console": (reports.removeValue(forKey: ext.id) ?? []).map(\.text),
        ], to: output.appendingPathComponent("results.jsonl"))
        em.remove(ext)
    }

    /// `ARTEMIS_EXTLAB_SETTINGSSHOT=key`: Settings › Extensions with the package
    /// installed and a second profile, drawn off screen into settings-extensions.png
    private static func settingsShot(key: String, manager: TabManager) async {
        let em = ExtensionManager.shared
        for ext in em.installed { em.remove(ext) }
        if !manager.profiles.contains(where: { $0.name == "Lab B" }) {
            _ = manager.createProfile(name: "Lab B", icon: "flask")
        }
        guard let ext = try? await em.installFromDisk(root.appendingPathComponent(key)) else { return }
        em.setEnabled(ext, true, in: Profile.defaultID)
        UserDefaults.standard.set(SettingsPane.extensions.rawValue, forKey: "settingsPane")
        // the opener, without SettingsView.open's activate: nothing may come to the front
        SettingsView.openSettingsAction?()
        try? await Task.sleep(for: .milliseconds(300))
        let window = NSApp.windows.first { $0.isVisible && $0.title == SettingsPane.extensions.rawValue }
        window?.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        window?.orderBack(nil)
        try? await Task.sleep(for: .seconds(3))
        if let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: output.appendingPathComponent("settings-extensions.png"))
        }
        window?.close()
        em.remove(ext)
    }

    /// `ARTEMIS_EXTLAB_PROXYISO=key`: a proxy extension enabled in profile B only
    /// must route B's pages and leave A's direct; records what each tab loaded
    private static func proxyIsolation(key: String, manager: TabManager) async {
        let em = ExtensionManager.shared
        for ext in em.installed { em.remove(ext) }
        ExtensionProxyBridge.shared.releaseAll()
        let other = manager.profiles.first { $0.name == "Lab B" }
            ?? manager.createProfile(name: "Lab B", icon: "flask")
        let home = manager.spaces.first { $0.profileID == Profile.defaultID }!
        let away = manager.spaces.first { $0.profileID == other.id }
            ?? manager.createSpace(name: "Lab B", icon: "flask", appearance: home.appearance, profileID: other.id)
        guard let ext = try? await em.installFromDisk(root.appendingPathComponent(key)) else { return }
        manager.selectSpace(away)
        em.setEnabled(ext, true, in: other.id)
        try? await Task.sleep(for: .seconds(5))
        let url = URL(string: "https://example.com/?lab=\(Int(Date().timeIntervalSince1970))")!
        let inB = manager.newTab(url: url)
        await settle(inB, timeout: 10)
        manager.selectSpace(home)
        let inA = manager.newTab(url: url)
        await settle(inA, timeout: 10)
        let title = { (tab: BrowserTab) in
            await bounded(3) { try? await tab.webView.evaluateJavaScript("document.title") as? String } ?? nil
        }
        append([
            "key": key, "at": Date().timeIntervalSince1970,
            "profileA": ["title": await title(inA) ?? "", "proxied": ExtensionProxyBridge.shared.activeProxy(in: Profile.defaultID) != nil],
            "profileB": ["title": await title(inB) ?? "", "proxied": ExtensionProxyBridge.shared.activeProxy(in: other.id) != nil],
        ], to: output.appendingPathComponent("results.jsonl"))
        for tab in [inA, inB] { discard(tab, from: manager) }
        em.remove(ext)
    }

    /// `ARTEMIS_EXTLAB_MIGRATION=key`: a pre-profiles install reaching a second
    /// profile starts from the default profile's storage and hears no "install";
    /// a new per-profile enable starts fresh and does
    private static func migration(key: String, manager: TabManager) async {
        let em = ExtensionManager.shared
        for ext in em.installed { em.remove(ext) }
        let home = manager.spaces.first { $0.profileID == Profile.defaultID }!
        let profiles = ["Lab B", "Lab C"].map { name in
            manager.profiles.first { $0.name == name } ?? manager.createProfile(name: name, icon: "flask")
        }
        for profile in profiles where !manager.spaces.contains(where: { $0.profileID == profile.id }) {
            _ = manager.createSpace(name: profile.name, icon: "flask", appearance: home.appearance, profileID: profile.id)
        }
        manager.selectSpace(home)
        _ = manager.newTab(url: URL(string: "https://example.com/")!)
        guard let ext = try? await em.installFromDisk(root.appendingPathComponent(key)) else { return }
        em.setEnabled(ext, true, in: Profile.defaultID)
        try? await Task.sleep(for: .seconds(4))
        ext.seedsFromDefault = true
        try? await Task.sleep(for: .seconds(6))
        // a profile's controller exists once it has a tab
        let visit = { (profile: Profile) in
            if let space = manager.spaces.first(where: { $0.profileID == profile.id }) {
                manager.selectSpace(space)
                _ = manager.newTab(url: URL(string: "https://example.com/")!)
            }
        }
        visit(profiles[0])
        em.setEnabled(ext, true, in: profiles[0].id)
        try? await Task.sleep(for: .seconds(4))
        ext.seedsFromDefault = false
        visit(profiles[1])
        em.setEnabled(ext, true, in: profiles[1].id)
        try? await Task.sleep(for: .seconds(8))
        let names = [Profile.defaultID: "A", profiles[0].id: "B", profiles[1].id: "C"]
        append([
            "key": key, "at": Date().timeIntervalSince1970,
            "console": (reports.removeValue(forKey: ext.id) ?? []).map(\.text),
            "contexts": ext.contexts.map { profile, context in
                "\(names[profile] ?? "?") loaded=\(context.isLoaded) errors=\(context.errors.map(describe))"
            },
        ], to: output.appendingPathComponent("results.jsonl"))
        em.remove(ext)
    }

    /// `ARTEMIS_EXTLAB_PAGES=key` (empty: no package) with `ARTEMIS_EXTLAB_URLS=a,b,…`: each page's
    /// title, text, `ARTEMIS_EXTLAB_PROBE` (a JS expression) and snapshot with the package in place;
    /// a tab the package opened beside the page is read in its stead.
    /// `ARTEMIS_EXTLAB_NATIVE=off` runs without Artemis's own blocker
    private static func pages(key: String, manager: TabManager) async {
        let env = ProcessInfo.processInfo.environment
        let em = ExtensionManager.shared
        for ext in em.installed { em.remove(ext) }
        ContentBlocker.shared.isEnabled = env["ARTEMIS_EXTLAB_NATIVE"] != "off"
        var ext: InstalledExtension?
        if !key.isEmpty, let installed = try? await em.installFromDisk(root.appendingPathComponent(key)) {
            em.setEnabled(installed, true)
            ext = installed
        }
        // rulesets compile and scriptlets register in the background after install
        try? await Task.sleep(for: .seconds(15))
        let probe = env["ARTEMIS_EXTLAB_PROBE"] ?? "''"
        let read = "(() => { let probe; try { probe = String(\(probe)); } catch (e) { probe = 'probe threw ' + e; }"
            + " return JSON.stringify({ title: document.title, probe,"
            + " text: document.body ? document.body.innerText.slice(0, 2500) : '' }); })()"
        for (index, raw) in (env["ARTEMIS_EXTLAB_URLS"] ?? "").split(separator: ",").enumerated() {
            guard let url = URL(string: String(raw)) else { continue }
            let before = Set(manager.allTabs.map(\.id))
            let tab = manager.newTab(url: url)
            await settle(tab, timeout: 20)
            try? await Task.sleep(for: .seconds(8))
            // `ARTEMIS_EXTLAB_SETUP`: a page expression run first (start a video), then read 12s later
            if let setup = env["ARTEMIS_EXTLAB_SETUP"] {
                _ = await bounded(5) { try? await tab.webView.evaluateJavaScript(setup, contentWorld: .page) }
                try? await Task.sleep(for: .seconds(12))
            }
            let shown = manager.allTabs.first { !before.contains($0.id) && $0 !== tab } ?? tab
            let state = await bounded(8) {
                try? await shown.webView.evaluateJavaScript(read, contentWorld: .page) as? String
            } ?? nil
            append([
                "key": key, "url": url.absoluteString, "at": Date().timeIntervalSince1970,
                "native": ContentBlocker.shared.isEnabled,
                "state": state.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } ?? "evaluate failed",
                "shot": await snapshot(shown.webView, name: "page\(index)", part: key.isEmpty ? "none" : "ext") ?? "",
                "console": ext.map { (reports.removeValue(forKey: $0.context.uniqueIdentifier) ?? []).map(\.text) } ?? [],
            ], to: output.appendingPathComponent("results.jsonl"))
            discard(tab, from: manager)
            if shown !== tab { discard(shown, from: manager) }
        }
        if let ext { em.remove(ext) }
    }

    // MARK: - Driven by hand

    /// `ARTEMIS_EXTLAB_DRIVE=1`: one command per drive/in/*.json (under the run's folder), taken in name
    /// order, answered in drive/out/ under the same name; `=name` uses drive-name/. a tab is named by its id;
    /// `popup` is the open action popup. `ARTEMIS_EXTLAB_KEEP=1` keeps what the last drive installed
    private static func drive(manager: TabManager) async {
        let fm = FileManager.default
        let value = ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_DRIVE"] ?? "1"
        let folder = output.appending(path: value == "1" ? "drive" : "drive-" + value)
        let inbox = folder.appending(path: "in"), outbox = folder.appending(path: "out")
        for dir in [inbox, outbox] { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        if ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_KEEP"] == nil {
            for ext in ExtensionManager.shared.installed { ExtensionManager.shared.remove(ext) }
        }
        for tab in manager.allTabs where !tab.isEssential { discard(tab, from: manager) }
        while true {
            let names = ((try? fm.contentsOfDirectory(atPath: inbox.path())) ?? []).filter { $0.hasSuffix(".json") }.sorted()
            if names.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            for name in names {
                let file = inbox.appending(path: name)
                let command = (try? Data(contentsOf: file))
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                try? fm.removeItem(at: file)
                if command["op"] as? String == "quit" { popup?.close(); return }
                let reply = await bounded(Double(command["timeout"] as? Int ?? 60)) {
                    await perform(command, manager: manager)
                } ?? ["error": "timed out"]
                append(reply, to: outbox.appending(path: name))
            }
        }
    }

    private static var popup: (webView: WKWebView, close: () -> Void)?

    /// the profile context the extension runs in, which the lab's background window may not be showing
    private static func live(_ ext: InstalledExtension) -> WKWebExtensionContext {
        ext.contexts.values.first(where: \.isLoaded) ?? ext.context
    }

    private static func perform(_ command: [String: Any], manager: TabManager) async -> [String: Any] {
        let em = ExtensionManager.shared
        let tab = (command["tab"] as? String).flatMap { id in manager.allTabs.first { $0.id.uuidString == id } }
        let webView = command["tab"] as? String == "popup" ? popup?.webView : tab?.webView
        let ext = em.installed.first { $0.id == command["ext"] as? String } ?? em.installed.last
        let url = (command["url"] as? String).flatMap(URL.init(string:))
        switch command["op"] as? String {
        case "install":
            guard let path = command["path"] as? String else { break }
            do {
                let installed = try await em.installFromDisk(root.appending(path: path))
                em.setEnabled(installed, true)
                return ["ext": installed.id, "base": installed.context.baseURL.absoluteString]
            } catch { return ["error": describe(error)] }
        case "open":
            guard let url else { break }
            let opened = manager.newTab(
                url: url, configuration: command["extension"] as? Bool == true ? ext?.context.pageConfiguration : nil)
            await settle(opened, timeout: 20)
            return ["tab": opened.id.uuidString, "url": opened.url?.absoluteString ?? ""]
        case "tabs":
            return ["tabs": manager.allTabs.map {
                ["tab": $0.id.uuidString, "url": $0.url?.absoluteString ?? "", "title": $0.title,
                 "selected": $0 === manager.selectedTab]
            }]
        case "select":
            guard let tab else { break }
            manager.selectedTabID = tab.id
            return ["ok": true]
        case "load":
            guard let tab, let url else { break }
            tab.webView.load(URLRequest(url: url))
            await settle(tab, timeout: 20)
            return ["url": tab.url?.absoluteString ?? ""]
        case "reload":
            guard let tab else { break }
            tab.webView.reload()
            await settle(tab, timeout: 20)
            return ["url": tab.url?.absoluteString ?? ""]
        case "close":
            guard let tab else { break }
            discard(tab, from: manager)
            return ["ok": true]
        case "eval":
            // `js` is a function body: `return await …` works. world: page, client, or user (the extension's user-script world)
            guard let webView, let js = command["js"] as? String else { break }
            let world: WKContentWorld = switch command["world"] as? String {
            case "client": .defaultClient
            case "user": .world(name: "Artemis.UserScripts." + (ext?.context.uniqueIdentifier ?? ""))
            default: .page
            }
            do {
                let value = try await webView.callAsyncJavaScript(js, contentWorld: world)
                return ["value": value.flatMap { JSONSerialization.isValidJSONObject([$0]) ? $0 : "\($0)" } ?? NSNull()]
            } catch { return ["error": describe(error)] }
        case "menu", "menuclick":
            guard let tab else { break }
            let items = em.enabledExtensions(in: manager).filter { $0.context.isLoaded }.flatMap { $0.context.menuItems(for: tab) }
            func titles(_ items: [NSMenuItem]) -> [Any] {
                items.map { item in item.submenu.map { [item.title: titles($0.items)] as Any } ?? item.title }
            }
            guard command["op"] as? String == "menuclick", let path = command["path"] as? [String] else {
                return ["items": titles(items)]
            }
            var level = items, found: NSMenuItem?
            for title in path {
                found = level.first { $0.title == title }
                level = found?.submenu?.items ?? []
            }
            guard let found, let action = found.action else { return ["error": "no item \(path)"] }
            NSApp.sendAction(action, to: found.target, from: found)
            return ["ok": true]
        case "popup":
            guard let ext, let action = em.action(for: ext), action.presentsPopup else { return ["error": "no popup"] }
            popup?.close()
            em.performAction(for: ext)
            var shown: WKWebView?
            for _ in 0..<20 where shown == nil {
                shown = action.loadedPopupWebView
                if shown == nil { try? await Task.sleep(for: .milliseconds(150)) }
            }
            guard let shown else { return ["error": "popupWebView nil"] }
            for _ in 0..<40 where shown.window == nil { try? await Task.sleep(for: .milliseconds(150)) }
            let host = shown.window == nil ? backgroundWindow(hosting: shown, size: CGSize(width: 400, height: 600)) : nil
            popup = (shown, { action.closePopup(); em.pendingPopup = nil; host?.orderOut(nil) })
            try? await Task.sleep(for: .seconds(2))
            return ["url": shown.url?.absoluteString ?? ""]
        case "popupclose":
            popup?.close()
            popup = nil
            return ["ok": true]
        case "click":
            // x, y: a point in the web view from its top left. events go straight to the view, not the screen
            guard let webView, let window = webView.window, let x = command["x"] as? Double, let y = command["y"] as? Double
            else { break }
            let point = webView.convert(CGPoint(x: x, y: webView.isFlipped ? y : webView.bounds.height - y), to: nil)
            for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0)
                else { continue }
                switch type {
                case .mouseMoved: webView.mouseMoved(with: event)
                case .leftMouseDown: webView.mouseDown(with: event)
                default: webView.mouseUp(with: event)
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
            return ["ok": true]
        case "shot":
            guard let webView else { break }
            return ["shot": await snapshot(webView, name: "drive", part: command["name"] as? String ?? "shot") ?? ""]
        case "installed":
            return ["installed": em.installed.map {
                ["ext": $0.id, "name": $0.name, "loaded": live($0).isLoaded, "errors": live($0).errors.map(describe)]
            }]
        case "injects":
            guard let ext, let url else { break }
            return ["injects": live(ext).hasInjectedContent(for: url)]
        case "action":
            guard let ext, let action = em.action(for: ext) else { return ["error": "no action"] }
            return ["badge": action.badgeText, "label": action.label, "enabled": action.isEnabled,
                    "popup": action.presentsPopup]
        case "commands", "command":
            guard let ext else { break }
            let context = live(ext)
            let commands = context.commands
            guard command["op"] as? String == "command" else {
                return ["commands": commands.map { ["id": $0.id, "title": $0.title, "key": $0.activationKey ?? "",
                                                    "mods": $0.modifierFlags.rawValue] }]
            }
            guard let wanted = commands.first(where: { $0.id == command["id"] as? String }) else {
                return ["error": "no command"]
            }
            // the key path, as the app's monitor sees it, when the command has a shortcut
            if let key = wanted.activationKey, let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: wanted.modifierFlags, timestamp: 0,
                windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: 0)
            {
                return ["byKey": context.performCommand(for: event)]
            }
            context.performCommand(wanted)
            return ["byKey": false]
        case "remove":
            guard let ext else { break }
            em.remove(ext)
            return ["ok": true]
        case "log":
            guard let ext else { break }
            return ["log": (reports.removeValue(forKey: ext.context.uniqueIdentifier) ?? []).map { "[\($0.level)] \($0.text)" },
                    "errors": live(ext).errors.map(describe)]
        default:
            break
        }
        return ["error": "bad command \(command)"]
    }

    private static func append(_ object: [String: Any], to url: URL) {
        guard var line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return }
        line.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: url)
        }
    }

    // MARK: - One package

    private static func test(key: String, manager: TabManager) async -> [String: Any] {
        let em = ExtensionManager.shared
        var verdict: [String: Any] = ["key": key, "at": Date().timeIntervalSince1970]
        let started = Date()
        // a Chrome window always has an active tab; backgrounds query it as they boot
        let resting = manager.newTab(url: URL(string: "about:blank")!, select: true)
        let tabsBefore = Set(manager.allTabs.map(\.id))

        let ext: InstalledExtension
        do {
            ext = try await em.installFromDisk(root.appendingPathComponent(key))
        } catch {
            verdict["install"] = "\(error.localizedDescription)"
            return verdict
        }
        verdict["name"] = ext.name
        verdict["version"] = ext.version ?? ""
        verdict["mv"] = Int(ext.webExtension.manifestVersion)
        verdict["parseErrors"] = ext.webExtension.errors.map(describe)
        verdict["unsupported"] = ExtensionManager.permissionCoverage(of: ext.webExtension.manifest).missing

        em.setEnabled(ext, true)
        verdict["loaded"] = ext.context.isLoaded
        verdict["installMs"] = Int(Date().timeIntervalSince(started) * 1000)
        try? await Task.sleep(for: .seconds(4))

        let probe = probeURL(for: ext.webExtension.manifest)
        var tab: BrowserTab! = manager.newTab(url: probe, select: true)
        await settle(tab, timeout: 12)
        verdict["page"] = probe.absoluteString
        verdict["pageShot"] = await snapshot(tab.webView, name: key, part: "page")

        if let popup = await popupState(for: ext, key: key) { verdict["popup"] = popup }
        if let options = await optionsState(for: ext, key: key, manager: manager) {
            verdict["options"] = options
        }

        verdict["contextErrors"] = ext.context.errors.map(describe)
        verdict["injects"] = ext.context.hasInjectedContent(for: probe)
        verdict["console"] = (reports.removeValue(forKey: ext.context.uniqueIdentifier) ?? [])
            .prefix(200).map { "[\($0.level)] \($0.text)" }

        weak var closedProbe = tab
        // scoped so `opened` lets go of its tabs before the leak check
        do {
            let opened = manager.allTabs.filter { !tabsBefore.contains($0.id) && $0.id != tab.id }
            verdict["openedTabs"] = opened.compactMap { $0.url?.absoluteString }
            for extra in opened + [tab!, resting] { discard(extra, from: manager) }
        }
        tab = nil
        em.remove(ext)
        try? await Task.sleep(for: .seconds(1))
        verdict["probeTabFreed"] = closedProbe == nil
        verdict["totalMs"] = Int(Date().timeIntervalSince(started) * 1000)
        return verdict
    }

    /// a real page the content scripts target: the first concrete host in
    /// their match patterns, else a text-heavy article
    private static func probeURL(for manifest: [String: Any]) -> URL {
        let patterns = ((manifest["content_scripts"] as? [[String: Any]]) ?? [])
            .flatMap { ($0["matches"] as? [String]) ?? [] }
        for pattern in patterns {
            guard let hostStart = pattern.range(of: "://") else { continue }
            var host = pattern[hostStart.upperBound...].prefix { $0 != "/" }
            if host.hasPrefix("*.") { host = "www." + host.dropFirst(2) }
            guard !host.isEmpty, !host.contains("*"), host.contains("."),
                let url = URL(string: "https://\(host)/")
            else { continue }
            return url
        }
        return URL(string: "https://en.wikipedia.org/wiki/Web_browser")!
    }

    private static func settle(_ tab: BrowserTab, timeout: Double) async {
        let deadline = Date().addingTimeInterval(timeout)
        try? await Task.sleep(for: .milliseconds(500))
        while tab.isLoading, Date() < deadline { try? await Task.sleep(for: .milliseconds(250)) }
        try? await Task.sleep(for: .seconds(2))
    }

    // MARK: - UI surfaces

    private static let pageState = """
        (() => {
          const text = (document.body && document.body.innerText || "").trim();
          const box = document.body && document.body.getBoundingClientRect();
          return JSON.stringify({
            url: location.href, ready: document.readyState, title: document.title,
            chars: text.length, text: text.slice(0, 300),
            width: box ? Math.round(box.width) : 0, height: box ? Math.round(box.height) : 0,
            elements: document.getElementsByTagName("*").length,
            spinners: document.querySelectorAll('[class*=spinner],[class*=loader],[class*=loading]').length,
          });
        })()
        """

    private static func popupState(for ext: InstalledExtension, key: String) async -> [String: Any]? {
        let em = ExtensionManager.shared
        guard let action = em.action(for: ext), action.presentsPopup else { return nil }
        // the real click path: it grants activeTab, which popups rely on to see the page
        em.performAction(for: ext)
        var webView: WKWebView?
        for _ in 0..<20 where webView == nil {
            webView = action.loadedPopupWebView
            if webView == nil { try? await Task.sleep(for: .milliseconds(150)) }
        }
        guard let webView else { return ["error": "popupWebView nil"] }
        for _ in 0..<10 where webView.window == nil {
            try? await Task.sleep(for: .milliseconds(150))
        }
        let host = webView.window == nil
            ? backgroundWindow(hosting: webView, size: CGSize(width: 400, height: 600)) : nil
        defer {
            action.closePopup()
            em.pendingPopup = nil
            host?.orderOut(nil)
        }
        try? await Task.sleep(for: .seconds(3))
        var state = await evaluateState(in: webView)
        state["shot"] = await snapshot(webView, name: key, part: "popup")
        let wanted = webView.intrinsicContentSize
        state["wants"] = [Int(wanted.width), Int(wanted.height)]
        // `ARTEMIS_EXTLAB_PROBE`: an expression (a promise is awaited) read in the popup's own world
        if let probe = ProcessInfo.processInfo.environment["ARTEMIS_EXTLAB_PROBE"] {
            let reply = await bounded(8) {
                try? await webView.callAsyncJavaScript(
                    "try { return String(await (\(probe))); } catch (e) { return 'probe threw ' + e; }",
                    contentWorld: .page)
            }
            state["probe"] = (reply ?? nil) as? String ?? "no reply"
        }
        return state
    }

    /// a closed page lives on until WebKit drains its navigation callbacks, and the
    /// next extension's content scripts would run in it, sending as a tab nobody has
    private static func discard(_ tab: BrowserTab, from manager: TabManager) {
        manager.close(tab)
        tab.webView.loadHTMLString("", baseURL: nil)
    }

    private static func optionsState(
        for ext: InstalledExtension, key: String, manager: TabManager
    ) async -> [String: Any]? {
        guard let url = ext.context.optionsPageURL else { return nil }
        let tab = manager.newTab(url: url, configuration: ext.context.pageConfiguration)
        defer { discard(tab, from: manager) }
        await settle(tab, timeout: 8)
        var state = await evaluateState(in: tab.webView)
        state["shot"] = await snapshot(tab.webView, name: key, part: "options")
        return state
    }

    private static func evaluateState(in webView: WKWebView) async -> [String: Any] {
        // its own world: a page that locks down or patches its built-ins can't skew the reading
        let reply = await bounded(5) {
            try? await webView.evaluateJavaScript(pageState, contentWorld: .defaultClient) as? String
        }
        guard let json = reply ?? nil,
            let state = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        else {
            return ["error": "evaluate failed", "url": webView.url?.absoluteString ?? "nil",
                    "loading": webView.isLoading]
        }
        return state
    }

    /// popups paint only inside an on-screen window; this one sits behind every
    /// other window, with occlusion throttling off so it still renders
    private static func backgroundWindow(hosting webView: WKWebView, size: CGSize) -> NSWindow {
        let origin = NSScreen.main?.visibleFrame.origin ?? .zero
        let window = NSWindow(
            contentRect: CGRect(origin: origin, size: size),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        webView.frame = CGRect(origin: .zero, size: size)
        window.contentView = webView
        disableOcclusionThrottling(webView)
        window.orderBack(nil)
        return window
    }

    private static func disableOcclusionThrottling(_ webView: WKWebView) {
        let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard webView.responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(webView.method(for: selector), to: Setter.self)(webView, selector, false)
    }

    private static func snapshot(_ webView: WKWebView, name: String, part: String) async -> String? {
        disableOcclusionThrottling(webView)
        let shot = await bounded(5) { try? await webView.takeSnapshot(configuration: nil) }
        guard let image = shot ?? nil,
            let tiff = image.tiffRepresentation,
            let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return nil }
        let shots = output.appendingPathComponent("shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        let file = name.replacingOccurrences(of: "/", with: "_") + "-\(part).png"
        guard (try? png.write(to: shots.appendingPathComponent(file))) != nil else { return nil }
        return "shots/" + file
    }

    /// whichever of `work` and the timer ends first; a hung page never answers
    /// evaluateJavaScript or takeSnapshot
    private static func bounded<T>(_ seconds: Double, _ work: @escaping () async -> T) async -> T? {
        let once = Flag()
        return await withCheckedContinuation { (finish: CheckedContinuation<T?, Never>) in
            Task {
                let value = await work()
                if !once.done { once.done = true; finish.resume(returning: value) }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if !once.done { once.done = true; finish.resume(returning: nil) }
            }
        }
    }

    private final class Flag { var done = false }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        return "[\(ns.domain) \(ns.code)] \(ns.localizedDescription)"
    }
}
#endif
