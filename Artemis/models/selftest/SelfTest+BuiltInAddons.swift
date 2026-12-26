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
    /// Web apps, Intelligence and Agent ship in the app: each is taken away and added back, and nothing of it
    /// may show, run or listen while it is away
    static func testBuiltInAddons(manager: TabManager) async {
        let addons = Addons.shared
        let defaults = UserDefaults.standard
        let builtIns = Addons.ID.allCases.filter(\.isBuiltIn)
        let (catalogue, keys) = (Addons.catalogueURL, [IntelligenceKeys.askPage, AgentTask.enabledKey])
        let was = keys.map { defaults.object(forKey: $0) }
        defer {
            Addons.catalogueURL = catalogue
            for (key, value) in zip(keys, was) { defaults.set(value, forKey: key) }
        }
        for key in keys { defaults.set(true, forKey: key) }
        func menuItem(_ titles: String...) -> NSMenuItem? {
            func walk(_ menu: NSMenu?) -> [NSMenuItem] { (menu?.items ?? []).flatMap { [$0] + walk($0.submenu) } }
            NSApp.mainMenu.map(AppDelegate.refresh)
            return walk(NSApp.mainMenu).first { titles.contains($0.title) }
        }
        /// the item's action, as clicking it would; true when it offered `id` over the window
        func offers(_ id: Addons.ID, _ titles: String...) async -> Bool {
            manager.card = nil
            await settle { titles.lazy.compactMap({ menuItem($0) }).first?.isEnabled == true }
            guard let item = titles.lazy.compactMap({ menuItem($0) }).first, item.isEnabled, let action = item.action else { return false }
            NSApp.sendAction(action, to: item.target, from: item)
            await settle { manager.card != nil }
            defer { manager.card = nil }
            return manager.card == .addon(id)
        }
        guard let served = serveLoopback("<title>Absent</title>") else { return record("built-in add-ons: a local page", false) }
        defer { close(served.socket) }
        let previous = manager.selectedTabID
        let page = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true, opensBar: false)
        defer {
            manager.close(page)
            manager.selectedTabID = previous
        }
        await settle(.seconds(5)) { page.url != nil }

        // the catalogue is out of reach: a built-in add-on asks nothing of the network
        Addons.catalogueURL = URL(string: "http://127.0.0.1:9/catalogue.json")
        for id in builtIns { addons.uninstall(id) }
        let gone = builtIns.allSatisfy { !addons.installed.contains($0) && !Addons.added.contains($0) }
        let started = ContinuousClock.now
        for id in builtIns { await addons.install(id) }
        let took = ContinuousClock.now - started
        let settledWith = await Addons.settled()
        record(
            "built-in add-ons: each adds at once with nothing to download, and settles at launch only while added",
            gone && builtIns.allSatisfy { addons.installed.contains($0) && Addons.added.contains($0) && addons.failed[$0] == nil }
                && took < .seconds(1) && settledWith.isSuperset(of: builtIns)
                && !FileManager.default.fileExists(atPath: Addons.folder(.agent).path),
            "\(took)")

        // Capture
        addons.uninstall(.capture)
        let bar = CommandBarEngine(manager: manager)
        record(
            "built-in add-ons: without Capture, ⌘T and Shortcuts offer no Captures",
            bar.action("captures") == nil && !ShortcutCommand.captures.isAvailable)
        record(
            "built-in add-ons: without Capture, settings search finds none of its rows",
            !SettingID.capturesExport.isAvailable && !SettingID.capturesPreset.isAvailable)
        await addons.install(.capture)
        record(
            "built-in add-ons: with Capture, ⌘T offers Captures",
            bar.action("captures") != nil && ShortcutCommand.captures.isAvailable)

        // Intelligence
        addons.uninstall(.intelligence)
        let intelligenceRows: [SettingID] = [.onDeviceModel, .addEngine, .tidyTabNames, .askAboutPage, .iconIdeas, .askSettings, .askHistory, .rulesFromWords, .sortTabs]
        let settledWithout = await Addons.settled()
        record(
            "built-in add-ons: without Intelligence no feature runs, its settings and index entries hide, and its page is unlisted while Agent's stays",
            Addons.intelligence == nil && !Addons.canRun(IntelligenceKeys.askPage) && !settledWithout.contains(.intelligence)
                && intelligenceRows.allSatisfy { !$0.isAvailable } && !SettingsPane.addon(.intelligence).isListed && SettingsPane.addon(.agent).isListed)
        let askOffers = await offers(.intelligence, "Ask About This Page…")
        record(
            "built-in add-ons: ⌥⌘F without Intelligence offers it over the window", askOffers,
            "item \(menuItem("Ask About This Page…").map { "enabled \($0.isEnabled)" } ?? "missing")")
        await addons.install(.intelligence)
        record(
            "built-in add-ons: Intelligence added again turns its entries and features back on",
            Addons.intelligence != nil && intelligenceRows.prefix(2).allSatisfy(\.isAvailable)
                && Addons.canRun(IntelligenceKeys.askPage) == (UserDefaults.standard.string(forKey: IntelligenceKeys.engine(IntelligenceKeys.askPage)) != nil || (Addons.intelligence?.isReady ?? false)))

        // Agent
        let bridge = AgentBridge.shared
        let bridgeWas = bridge.isEnabled
        defer { bridge.isEnabled = bridgeWas }
        bridge.isEnabled = true
        manager.showAgent()
        let running = manager.isAgentPanelVisible && manager.agentTask != nil
            && FileManager.default.fileExists(atPath: AgentSocket.path)
        addons.uninstall(.agent)
        let agentRows: [SettingID] = [.builtInAgent, .agentFillsSaved, .agentsEnabled, .agentConnect, .agentSetup, .agentSpaces, .connectedAgents]
        record(
            "built-in add-ons: removing Agent ends the open task, hides its panel, closes the socket coding agents use, and hides its settings",
            running && !manager.isAgentPanelVisible && manager.agentTask == nil && !AgentTask.isEnabled
                && !FileManager.default.fileExists(atPath: AgentSocket.path) && agentRows.allSatisfy { !$0.isAvailable },
            "running before \(running)")
        let agentOffers = await offers(.agent, "Ask Agent…", "Hide Agent")
        record("built-in add-ons: ⌃⌘A without Agent offers it over the window", agentOffers && !manager.isAgentPanelVisible)
        addons.uninstall(.intelligence)
        record(
            "built-in add-ons: with Intelligence and Agent both away, Settings lists neither page, only the store",
            !SettingsPane.addon(.intelligence).isListed && !SettingsPane.addon(.agent).isListed && SettingsPane.addons.isListed)
        await addons.install(.intelligence)
        await addons.install(.agent)
        record(
            "built-in add-ons: Agent added again listens for coding agents and shows its settings",
            AgentTask.isEnabled && FileManager.default.fileExists(atPath: AgentSocket.path) && agentRows.allSatisfy(\.isAvailable))

        // Web apps: its plug-in writes and runs the launchers
        Addons.catalogueURL = catalogue
        let apps = WebApps.shared
        let app = apps.install(URL(string: "http://127.0.0.1:9/app")!, name: "Self-Test Absent App", from: manager.currentSpace, icon: nil)
        defer { apps.remove(app) }
        let bundle = apps.launcher(of: app)
        let shimID = "\(Bundle.main.bundleIdentifier ?? "").app.\(app.id.uuidString)"
        func shimRunning() -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: shimID).isEmpty }
        let launch = (try? Data(contentsOf: bundle.appending(path: "Contents/MacOS/launch"))) ?? Data()
        let info = NSDictionary(contentsOf: bundle.appending(path: "Contents/Info.plist"))
        let service: WebAppLaunchers? = AddonPlugins.shared.service(.webApps)
        record(
            "web apps add-on: the app carries no launcher helper; the plug-in writes a native launcher that names its app",
            !FileManager.default.fileExists(atPath: Bundle.main.bundleURL.appending(path: "Contents/Helpers/ArtemisAppShim").path)
                && service != nil && launch.prefix(4) == Data([0xCF, 0xFA, 0xED, 0xFE])
                && info?["ArtemisAppID"] as? String == app.id.uuidString && info?["ArtemisShim"] as? Int == 1
                && service?.isCurrent(bundle) == true && service?.icon(of: bundle) != nil,
            "service \(service != nil), launch \(launch.count) B, info \(info?.count ?? 0)")
        apps.open(app)
        await settle(.seconds(5)) { apps.window(of: app) != nil && shimRunning() }
        let opened = apps.window(of: app) != nil && shimRunning()
        addons.uninstall(.webApps)
        await settle(.seconds(5)) { apps.window(of: app) == nil && !shimRunning() }
        let stopped = apps.window(of: app) == nil && !shimRunning() && (AddonPlugins.shared.service(.webApps) as WebAppLaunchers?) == nil
        // past the window in which an open is taken for the just-started launcher reporting in
        try? await Task.sleep(for: .seconds(5))
        let launcherClaimed = apps.open(launcher: bundle)
        await settle { manager.card != nil }
        let launcherOffers = manager.card == .addon(.webApps) && apps.window(of: app) == nil
        manager.card = nil
        record(
            "web apps add-on: removing it stops the plug-in, quits launchers, closes app windows, and a launcher then offers it",
            opened && stopped && launcherClaimed && launcherOffers && apps.app(app.id) != nil && FileManager.default.fileExists(atPath: bundle.path),
            "opened \(opened), stopped \(stopped)")
        let installOffers = await offers(.webApps, "Install as App…")
        record(
            "web apps add-on: without it a page can't be installed, Install as App offers it, and the Apps settings hide",
            page.url != nil && !WebApps.canInstall(page) && installOffers && !SettingID.webApps.isAvailable)
        // as after an app update: added, plug-in not yet fetched; a launcher waits for it rather than offering it
        Addons.added.insert(.webApps)
        _ = apps.open(launcher: bundle)
        await settle(.seconds(10)) { apps.window(of: app) != nil }
        let waited = apps.window(of: app) != nil && manager.card == nil && addons.installed.contains(.webApps)
        record(
            "web apps add-on: added but not yet fetched, a launcher fetches the plug-in and opens its app instead of offering it",
            waited && (AddonPlugins.shared.service(.webApps) as WebAppLaunchers?) != nil)
        apps.window(of: app)?.performClose(nil)
        record(
            "web apps add-on: added again installs pages and keeps the apps it had",
            WebApps.canInstall(page) && SettingID.webApps.isAvailable && apps.app(app.id) != nil)

        func alerts() -> Int {
            (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? [])
                .count { $0[kCGWindowOwnerName] as? String == "CoreServicesUIAgent" }
        }
        let alertsBefore = alerts()
        func fileTabs() -> [String] {
            BrowserWindows.shared.mainManagers.flatMap { $0.currentSpace.tabs }.compactMap(\.lastAttemptedURL).filter(\.isFileURL).map(\.path)
        }
        let filesBefore = fileTabs()
        let brief = apps.install(URL(string: "http://127.0.0.1:9/brief")!, name: "Self-Test Brief App", from: manager.currentSpace, icon: nil)
        let briefBundle = apps.launcher(of: brief)
        apps.open(brief)
        apps.remove(brief)
        await settle(.seconds(8)) { !FileManager.default.fileExists(atPath: briefBundle.path) }
        try? await Task.sleep(for: .seconds(3))
        record(
            "web apps add-on: an app removed while its launcher is still starting leaves no launcher, no bundle and no system alert",
            alerts() == alertsBefore && !FileManager.default.fileExists(atPath: briefBundle.path)
                && NSRunningApplication.runningApplications(withBundleIdentifier: "\(Bundle.main.bundleIdentifier ?? "").app.\(brief.id.uuidString)").isEmpty,
            "alerts \(alertsBefore) → \(alerts())")
        record("web apps add-on: an app removed mid-launch opens no file in a tab", fileTabs() == filesBefore, "\(fileTabs())")
        func shim(_ app: WebApp) -> Bool {
            !NSRunningApplication.runningApplications(withBundleIdentifier: "\(Bundle.main.bundleIdentifier ?? "").app.\(app.id.uuidString)").isEmpty
        }
        let slow = apps.install(URL(string: "http://127.0.0.1:9/slow")!, name: "Self-Test Slow App", from: manager.currentSpace, icon: nil)
        let slowBundle = apps.launcher(of: slow)
        WebApps.launchDelay = .seconds(6)
        apps.open(slow)
        apps.remove(slow)
        WebApps.launchDelay = .zero
        try? await Task.sleep(for: .milliseconds(5500))
        let held = FileManager.default.fileExists(atPath: slowBundle.path)
        await settle(.seconds(15)) { !FileManager.default.fileExists(atPath: slowBundle.path) }
        try? await Task.sleep(for: .seconds(3))
        record(
            "web apps add-on: an app removed while its launcher takes over 5 s to start keeps the bundle until the launch lands, then leaves none and no system alert",
            held && alerts() == alertsBefore && !FileManager.default.fileExists(atPath: slowBundle.path) && !shim(slow),
            "held \(held), alerts \(alertsBefore) → \(alerts()), launcher \(shim(slow))")
        let shut = apps.install(URL(string: "http://127.0.0.1:9/shut")!, name: "Self-Test Shut App", from: manager.currentSpace, icon: nil)
        apps.open(shut)
        apps.window(of: shut)?.performClose(nil)
        try? await Task.sleep(for: .seconds(6))
        record(
            "web apps add-on: a window closed while its launcher is still starting stays closed, and the launcher quits",
            apps.window(of: shut) == nil && !shim(shut) && alerts() == alertsBefore, "window \(apps.window(of: shut) != nil), launcher \(shim(shut))")
        record("web apps add-on: a window closed mid-launch opens no file in a tab", fileTabs() == filesBefore, "\(fileTabs())")
        let lagging = apps.install(URL(string: "http://127.0.0.1:9/lagging")!, name: "Self-Test Lagging App", from: manager.currentSpace, icon: nil)
        WebApps.launchDelay = .seconds(6)
        apps.open(lagging)
        WebApps.launchDelay = .zero
        apps.window(of: lagging)?.performClose(nil)
        try? await Task.sleep(for: .seconds(6))
        var seen = false
        await settle(.seconds(15)) {
            seen = seen || shim(lagging)
            return seen && !shim(lagging)
        }
        try? await Task.sleep(for: .seconds(1))
        record(
            "web apps add-on: a window closed while its launcher takes over 5 s to start stays closed, and the launcher quits",
            apps.window(of: lagging) == nil && !shim(lagging) && alerts() == alertsBefore,
            "window \(apps.window(of: lagging) != nil), launcher \(shim(lagging)), seen \(seen)")
        apps.remove(lagging)
        let dashed = apps.install(URL(string: "http://127.0.0.1:9/dashed")!, name: "Self-Test Mail-Work", from: manager.currentSpace, icon: nil)
        var slashed = apps.install(URL(string: "http://127.0.0.1:9/slashed")!, name: "Self-Test mail/work", from: manager.currentSpace, icon: nil)
        slashed.name = "Self-Test Moved"
        apps.update(slashed)
        try? await Task.sleep(for: .seconds(2))
        let holder = NSDictionary(contentsOf: apps.launcher(of: dashed).appending(path: "Contents/Info.plist"))?["ArtemisAppID"] as? String
        record(
            "web apps add-on: an app named like another but for \"/\" and case gets its own launcher, and renaming it leaves the other's",
            holder == dashed.id.uuidString,
            "other's launcher \(holder == nil ? "gone" : holder == dashed.id.uuidString ? "kept" : "overwritten")")
        apps.remove(dashed)
        apps.remove(slashed)
        let paired = apps.install(URL(string: "http://127.0.0.1:9/paired")!, name: "Self-Test Pair-One", from: manager.currentSpace, icon: nil)
        var legacy = WebApp(
            name: "Self-Test Pair/One", url: URL(string: "http://127.0.0.1:9/legacy")!, spaceID: manager.currentSpace.id,
            profileID: manager.currentSpace.profileID)
        apps.adopt(legacy)
        legacy.floats = true
        apps.update(legacy)
        let nameKept = apps.app(legacy.id)?.name == legacy.name
        legacy.name = "Self-Test Pair Moved"
        apps.update(legacy)
        try? await Task.sleep(for: .seconds(2))
        let pairKept = FileManager.default.fileExists(atPath: apps.launcher(of: paired).path)
        record(
            "web apps add-on: an app an older build let share another's launcher keeps its name through other edits, and renaming it leaves the other's",
            nameKept && pairKept, "name kept \(nameKept), other's launcher \(pairKept)")
        apps.remove(paired)
        apps.remove(legacy)
        var named = shut
        named.name = "Self-Test Renamed App"
        apps.open(shut)
        apps.update(named)
        await settle(.seconds(10)) { FileManager.default.fileExists(atPath: apps.launcher(of: named).path) && shim(named) }
        try? await Task.sleep(for: .seconds(3))
        record(
            "web apps add-on: an app renamed while its launcher is still starting gets its new launcher, running, and no system alert",
            FileManager.default.fileExists(atPath: apps.launcher(of: named).path) && !FileManager.default.fileExists(atPath: apps.launcher(of: shut).path)
                && shim(named) && apps.window(of: named) != nil && alerts() == alertsBefore,
            "alerts \(alertsBefore) → \(alerts()), launcher \(shim(named))")
        record("web apps add-on: an app renamed mid-launch opens no file in a tab", fileTabs() == filesBefore, "\(fileTabs())")
        apps.window(of: named)?.performClose(nil)
        await settle(.seconds(8)) { !shim(named) }
        apps.open(named)
        addons.uninstall(.webApps)
        try? await Task.sleep(for: .seconds(6))
        record(
            "web apps add-on: removed while an app's launcher is still starting, the launcher quits and nothing offers the add-on back",
            !shim(named) && manager.card == nil && apps.window(of: named) == nil && alerts() == alertsBefore,
            "launcher \(shim(named)), card \(String(describing: manager.card)), alerts \(alerts())")
        record("web apps add-on: removed mid-launch, it opens no file in a tab", fileTabs() == filesBefore, "\(fileTabs())")
        manager.card = nil
        let folder = apps.launcher(of: named).deletingLastPathComponent()
        let stale = folder.appending(path: "Self-Test Stale Copy.app"), foreign = folder.appending(path: "Self-Test Foreign.app")
        let other = folder.appending(path: "Self-Test Other Build.app"), link = folder.appending(path: "Self-Test Link.app")
        try? FileManager.default.copyItem(at: apps.launcher(of: named), to: stale)
        for (copy, key, value) in [(foreign, "ArtemisAppID", UUID().uuidString), (other, "ArtemisHost", "dev.example.other")] {
            try? FileManager.default.copyItem(at: apps.launcher(of: named), to: copy)
            let plist = copy.appending(path: "Contents/Info.plist"), info = NSMutableDictionary(contentsOf: plist)
            info?[key] = value
            info?.write(to: plist, atomically: true)
        }
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: apps.launcher(of: named))
        await addons.install(.webApps)
        let healed = !FileManager.default.fileExists(atPath: stale.path), ownKept = FileManager.default.fileExists(atPath: apps.launcher(of: named).path)
        let keptOther = FileManager.default.fileExists(atPath: other.path)
        let keptLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil
        let before = named
        named.name = "Self-Test Moving App"
        apps.update(named)
        apps.dropStaleLaunchers()
        let keptPending = FileManager.default.fileExists(atPath: apps.launcher(of: before).path)
        let squatter = apps.install(URL(string: "http://127.0.0.1:9/squatter")!, name: before.name, from: manager.currentSpace, icon: nil)
        let reserved = squatter.name != before.name
        apps.remove(squatter)
        try? await Task.sleep(for: .seconds(2))
        WebApps.launchDelay = .seconds(3)
        apps.open(named)
        WebApps.launchDelay = .zero
        try? FileManager.default.copyItem(at: apps.launcher(of: named), to: stale)
        apps.dropStaleLaunchers()
        let keptStarting = FileManager.default.fileExists(atPath: stale.path)
        try? FileManager.default.removeItem(at: stale)
        await settle(.seconds(10)) { shim(named) }
        try? await Task.sleep(for: .seconds(3))
        try? FileManager.default.copyItem(at: apps.launcher(of: named), to: stale)
        apps.dropStaleLaunchers()
        let keptRunning = FileManager.default.fileExists(atPath: stale.path)
        apps.remove(named)
        try? await Task.sleep(for: .seconds(6))
        apps.dropStaleLaunchers()
        let keptRemoved = FileManager.default.fileExists(atPath: stale.path)
        let keptForeign = FileManager.default.fileExists(atPath: foreign.path)
        record(
            "web apps add-on: a launcher left behind under a known app's id goes when the add-on loads; the app's own, one waiting on a rename, "
                + "one whose app starts, runs or is gone, one not ours, one from another build and a link stay",
            healed && ownKept && keptPending && keptStarting && keptRunning && keptRemoved && keptForeign && keptOther && keptLink,
            "healed \(healed), own \(ownKept), rename pending \(keptPending), starting \(keptStarting), running \(keptRunning), "
                + "removed \(keptRemoved), not ours \(keptForeign), other build \(keptOther), link \(keptLink)")
        record("web apps add-on: a name a rename is still moving away from gets a number", reserved, squatter.name)
        for leftover in [stale, foreign, other, link] { try? FileManager.default.removeItem(at: leftover) }
        record("web apps add-on: after every launch race has settled, no file is open in a tab", fileTabs() == filesBefore, "\(fileTabs())")

        // someone who used a feature before it became an add-on keeps it; a new install starts basic
        let (added, migrated, builtInMigrated) = (Addons.added, defaults.object(forKey: Addons.migratedKey), defaults.object(forKey: Addons.builtInMigratedKey))
        let features = IntelligenceKeys.all.map { defaults.object(forKey: $0) }
        let agents = (defaults.object(forKey: AgentBridge.enabledKey), defaults.object(forKey: IntelligenceEngine.storageKey))
        defer {
            Addons.added = added
            defaults.set(migrated, forKey: Addons.migratedKey)
            defaults.set(builtInMigrated, forKey: Addons.builtInMigratedKey)
            for (key, value) in zip(IntelligenceKeys.all, features) { defaults.set(value, forKey: key) }
            defaults.set(agents.0, forKey: AgentBridge.enabledKey)
            defaults.set(agents.1, forKey: IntelligenceEngine.storageKey)
        }
        func migrate(_ set: () -> Void) -> Set<Addons.ID> {
            for key in IntelligenceKeys.all + [AgentTask.enabledKey, AgentBridge.enabledKey, IntelligenceEngine.storageKey] {
                defaults.removeObject(forKey: key)
            }
            set()
            Addons.added = []
            defaults.set(true, forKey: Addons.migratedKey)
            defaults.removeObject(forKey: Addons.builtInMigratedKey)
            Addons.migrate(existing: true)
            let first = Addons.added
            defaults.set(true, forKey: IntelligenceKeys.tidyTitles)
            Addons.migrate(existing: true)
            return Addons.added == first ? first : []
        }
        let hasApps = apps.apps.isEmpty ? Set<Addons.ID>() : [.webApps]
        let fresh = migrate {}
        let usedAsk = migrate { defaults.set(true, forKey: IntelligenceKeys.askPage) }
        let usedAgent = migrate { defaults.set(true, forKey: AgentTask.enabledKey) }
        let usedBridge = migrate { defaults.set(true, forKey: AgentBridge.enabledKey) }
        record(
            "built-in add-ons: once, a Mac that used Intelligence, the agent, coding agents or web apps keeps each; one that didn't starts without them",
            fresh == hasApps && usedAsk == hasApps.union([.intelligence]) && usedAgent == hasApps.union([.agent])
                && usedBridge == hasApps.union([.agent]),
            "fresh \(fresh), ask \(usedAsk), agent \(usedAgent), bridge \(usedBridge)")
    }
}
#endif
