// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import UserNotifications
import WebKit

/// native half of the namespaces WebKit leaves undefined that need more than JavaScript. the
/// `ExtensionCompat` shim calls in over `sendNativeMessage` and hears events on its `connectNative`
/// ports; state is keyed by `key(of:)`, as one extension runs once per profile
@MainActor
final class ExtensionAPIBridge {
    static let shared = ExtensionAPIBridge()

    private(set) var offscreenDocuments: [String: OffscreenDocument] = [:]
    private var sidePanels: [String: NSPanel] = [:]
    private var sidePanelObservers: [String: any NSObjectProtocol] = [:]
    private var pushPorts: [String: [WKWebExtension.MessagePort]] = [:]
    /// per instance: the port its background announced, and the notification responses waiting for one;
    /// a background that hasn't announced 30 s after a response woke it isn't listening for them
    private var backgroundPorts: [String: WKWebExtension.MessagePort] = [:]
    private var waitingNotes: [String: [(event: [String: Any], at: ContinuousClock.Instant)]] = [:]
    private var noteSeq = 0
    private var liveNotifications: [String: Set<String>] = [:]
    /// per instance: its unloads so far; a message is its instance's while the count it arrived at holds
    private var unloads: [String: Int] = [:]
    /// per instance: the session rule ids set since it loaded
    private var liveSessionRules: [String: Set<Int>] = [:]
    /// per instance, per page: rule updates sent to WebKit and not yet answered, and when that page last spoke
    /// for them; a page 30 s without a word is gone mid-write
    private var rulesWriting: [String: [String: (count: Int, at: ContinuousClock.Instant)]] = [:]
    /// per instance: the rule writer whose turn it is, the next turn to give, and when that writer last said it
    /// holds the turn; a turn 30 s without a word passes on
    private var rulesTurns: [String: (serving: Int, next: Int, since: ContinuousClock.Instant)] = [:]
    /// per instance: batches of dynamic rule writes the background holds back, held batches landing, and when
    /// either last changed
    private var rulesHeld: [String: (count: Int, landing: Int, at: ContinuousClock.Instant)] = [:]
    /// per instance while loaded: the shim's journal of rule writes WebKit may not have kept, by key, as JSON, with
    /// the turn whose write sent it (for the target, the turn that read it) and whether a page asked it
    private var rulesJournal: [String: [String: JournalEntry]] = [:]
    private typealias JournalEntry = (entry: Data, sent: Int?, page: Bool)
    /// per instance: the journal an unload or quit cut short, its file, and the rule ids pages wrote since, until the
    /// next background replays it
    private var rulesJournalCut: [String: (entries: [String: Data], file: URL, package: String?, later: Set<Int>)] = [:]
    /// per instance: the shim's tab id → the tab its capture plays into, once access was checked
    private var capturedTabs: [String: NSMapTable<NSNumber, BrowserTab>] = [:]
    /// per instance: its sign-ins under way
    private var authFlows: [String: [AuthFlow]] = [:]
    /// per instance: its one `chrome.power` keep-awake
    private var keepAwake: [String: any NSObjectProtocol] = [:]
    private var panelSettings: [String: PanelSettings] =
        UserDefaults.standard.data(forKey: ExtensionAPIBridge.panelSettingsKey)
        .flatMap { try? JSONDecoder().decode([String: PanelSettings].self, from: $0) } ?? [:]

    private struct PanelSettings: Codable {
        var path: String?
        var enabled = true
        var openOnActionClick = false
    }

    private static let panelSettingsKey = "extensionSidePanelsV1"
    /// one instance serves regular and incognito windows, so a call made while an incognito window is in front is private
    static var inPrivateWindow: () -> Bool = { BrowserWindows.shared.current?.kind == .incognito }
    /// asks whether an extension may remove itself; the self-test swaps it, so no alert opens
    static var confirmsRemoval: (String) -> Bool = { name in
        #if ARTEMIS_LAB
            // the lab must never put a dialog in front of anyone; it keeps the extension
            if ExtensionLab.isRequested { return false }
        #endif
        let alert = NSAlert()
        alert.messageText = "“\(name)” wants to remove itself."
        alert.informativeText = "Its settings and data are deleted with it."
        alert.addButton(withTitle: "Keep")
        alert.addButton(withTitle: "Remove")
        return alert.runModal() == .alertSecondButtonReturn
    }
    /// extensions the user kept when they asked to remove themselves: they don't ask again this run
    private var keptOnUninstall: Set<String> = []
    /// by instance key: the last action click, keyboard command or menu item the user chose
    private var gestures: [String: Date] = [:]
    /// Notification Center identifiers are `extension/<context id>/<notification id>`
    private static let notificationPrefix = "extension/"

    /// one shim message → its reply; nil for the types `ExtensionProxyBridge` owns. a caller
    /// without what Chrome would require of it is answered empty, which the shim reads as refused
    /// an extension's notification: the words are its own, the subtitle always names it
    static func notification(_ message: [String: Any], from context: WKWebExtensionContext) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = message["title"] as? String ?? ""
        content.body = [message["context"], message["body"]].compactMap { $0 as? String }.filter { !$0.isEmpty }
            .joined(separator: "\n")
        content.subtitle = sender(of: context)
        content.categoryIdentifier = WebNotificationPage.category
        if message["silent"] as? Bool != true { content.sound = .default }
        return content
    }

    /// "<name> · Extension": the suffix is always Artemis's own, after at most 40 characters of the
    /// name with its control, format and separator characters removed
    static func sender(of context: WKWebExtensionContext) -> String {
        let name = ExtensionManager.shared.owner(of: context)?.name ?? context.webExtension.displayName ?? ""
        let shown = name.unicodeScalars.filter { scalar in
            ![.control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned]
                .contains(scalar.properties.generalCategory)
        }
        let trimmed = String(String.UnicodeScalarView(shown)).trimmingCharacters(in: .whitespaces)
        return String(trimmed.prefix(40)).trimmingCharacters(in: .whitespaces) + " · Extension"
    }

    func handle(_ message: [String: Any], for context: WKWebExtensionContext, arrived: Int? = nil) async -> [String: Any]? {
        guard let type = message["artemisCompat"] as? String else { return nil }
        guard Self.permits(type, message, context) else { return [:] }
        let id = Self.key(of: context)
        let current = context.isLoaded && (arrived ?? unloads[id, default: 0]) == unloads[id, default: 0]
        switch type {
        case "offscreen.create":
            guard offscreenDocuments[id] == nil else {
                return ["error": "Only a single offscreen document may be created."]
            }
            guard let url = (message["url"] as? String).flatMap(URL.init(string:)),
                Self.isResource(url, of: context), let configuration = context.pageConfiguration
            else { return ["error": "The offscreen document must be a page of this extension."] }
            configuration.mediaTypesRequiringUserActionForPlayback = []
            let document = OffscreenDocument(url: url, configuration: configuration)
            offscreenDocuments[id] = document
            guard await document.loaded() else {
                if offscreenDocuments[id] === document { offscreenDocuments[id] = nil }
                document.close()
                return ["error": "The offscreen document failed to load."]
            }
            return ["ok": true]

        case "offscreen.close":
            let document = offscreenDocuments.removeValue(forKey: id)
            document?.close()
            return ["ok": document != nil]

        // the permissions only Artemis implements; WebKit answers for the rest
        case "permissions.request", "permissions.contains", "permissions.remove":
            let names = (message["names"] as? [String]) ?? []
            guard let ext = ExtensionManager.shared.owner(of: context),
                names.allSatisfy({ name in
                    InstalledExtension.bridgedPermissions.contains(name)
                        && ["permissions", "optional_permissions"].contains { ExtensionData.lists($0, name, context) }
                })
            else {
                return type == "permissions.contains"
                    ? ["ok": false] : ["error": "Only permissions specified in the manifest may be requested."]
            }
            if type == "permissions.remove" {
                guard !names.contains(where: { ExtensionData.lists("permissions", $0, context) }) else {
                    return ["error": "You cannot remove required permissions."]
                }
                ExtensionManager.shared.takeBack(ext.extraPermissions.intersection(names), sites: [], from: ext)
                return ["ok": true]
            }
            if type == "permissions.request", !names.allSatisfy({ ExtensionData.declares($0, context) }) {
                guard hasGesture(context) else { return ["error": "This function must be called during a user gesture"] }
                let missing = names.filter { !ExtensionData.declares($0, context) }
                await ExtensionManager.shared.escalate(ext, from: context, items: missing, kind: .capabilities)
            }
            return ["ok": names.allSatisfy { ExtensionData.declares($0, context) }]

        case "power.requestKeepAwake", "power.releaseKeepAwake":
            guard current else { return [:] }
            endKeepAwake(id)
            if type == "power.requestKeepAwake" {
                keepAwake[id] = ProcessInfo.processInfo.beginActivity(
                    options: message["level"] as? String == "display" ? .idleDisplaySleepDisabled : .idleSystemSleepDisabled,
                    reason: "\(context.webExtension.displayName ?? "An extension") keeps the Mac awake")
            }
            return ["ok": true]

        case "popup.close":
            guard let token = message["token"] as? String,
                let popup = context.action(for: ExtensionManager.shared.actionTab(for: context))?.popupWebView,
                (try? await popup.evaluateJavaScript("window.__artemisCloseToken")) as? String == token
            else { return ["ok": false] }
            popup.uiDelegate?.webViewDidClose?(popup)
            return ["ok": true]

        case "background.wake":
            _ = await wake(context)
            return ["ok": true]

        // the rule state is keyed by extension id, so a gone instance's late message would land on the next one's
        case "sessionRules.live":
            guard current else { return [:] }
            var live = liveSessionRules[id] ?? []
            live.subtract(message["remove"] as? [Int] ?? [])
            live.formUnion(message["add"] as? [Int] ?? [])
            liveSessionRules[id] = live
            return ["live": Array(live)]

        case "rules.writing":
            guard current else { return [:] }
            let writer = message["writer"] as? String ?? ""
            var pages = (rulesWriting[id] ?? [:]).filter { .now - $0.value.at < .seconds(30) }
            let count = max(0, (pages[writer]?.count ?? 0) + max(-1, min(1, message["add"] as? Int ?? 0)))
            pages[writer] = count > 0 ? (count, ContinuousClock.now) : nil
            rulesWriting[id] = pages
            return ["ok": true]

        case "rules.lock":
            guard current else { return [:] }
            let turn = rulesTurns[id]?.next ?? 0
            rulesTurns[id, default: (0, 0, .now)].next += 1
            while let turns = rulesTurns[id], turns.serving < turn {
                if .now - turns.since > .seconds(30) {
                    passTurn(turns.serving, in: id)
                } else {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            rulesTurns[id]?.since = .now
            return ["turn": turn]

        case "rules.keep":
            guard current else { return [:] }
            if let turn = message["turn"] as? Int, rulesTurns[id]?.serving == turn { rulesTurns[id]?.since = .now }
            return ["ok": true]

        case "rules.unlock":
            guard current else { return [:] }
            if let turn = message["turn"] as? Int { passTurn(turn, in: id) }
            return ["ok": true]

        case "rules.held":
            // an unloaded background's batch never lands, so it is not counted and its writes are not told stored
            guard current else { return ["refused": true] }
            if message["fresh"] != nil { rulesHeld[id] = nil }
            let held = rulesHeld[id] ?? (0, 0, .now)
            rulesHeld[id] = (max(0, held.count + max(-1, min(1, message["add"] as? Int ?? 0))),
                max(0, held.landing + max(-1, min(1, message["landing"] as? Int ?? 0))), .now)
            return ["ok": true]

        // kept only for an extension with a background, which replays it, and taken only from a loaded context
        case "rules.journal":
            guard current, context.webExtension.hasBackgroundContent else { return [:] }
            var journal = rulesJournal[id] ?? [:]
            if message["start"] != nil {
                guard let cut = rulesJournalCut[id] else {
                    rulesJournal[id] = unanswered(journal, cut: false)
                    return ["entries": [:]]
                }
                // an update resets the enabled static rulesets to the new manifest's, as in Chrome
                let updated = cut.package != nil && cut.package != context.webExtension.version
                return ["entries": cut.entries.compactMapValues { try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) }
                    .filter { !updated || ($0.value as? [String: Any])?["rulesets"] as? Bool != true }, "later": Array(cut.later)]
            }
            if message["replayed"] != nil {
                if let cut = rulesJournalCut.removeValue(forKey: id) { try? FileManager.default.removeItem(at: cut.file) }
                return ["ok": true]
            }
            #if ARTEMIS_LAB
                if SelfTest.dropsJournalAnswers, message["remove"] != nil { return ["ok": true] }
            #endif
            for key in message["remove"] as? [String] ?? [] { journal[key] = nil }
            for key in message["sent"] as? [String] ?? [] { journal[key]?.sent = rulesTurns[id]?.serving }
            for (key, entry) in message["put"] as? [String: Any] ?? [:] {
                guard let data = try? JSONSerialization.data(withJSONObject: entry, options: .fragmentsAllowed) else { continue }
                journal[key] = (data, key == "target" ? rulesTurns[id]?.serving : nil, message["page"] != nil)
                if message["page"] != nil, let options = (entry as? [String: Any])?["options"] as? [String: Any] {
                    rulesJournalCut[id]?.later.formUnion(
                        (options["removeRuleIds"] as? [Int] ?? []) + (options["addRules"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? Int })
                }
            }
            guard journal.reduce(0, { $0 + $1.key.utf8.count + $1.value.entry.count }) <= Self.rulesJournalBytes else {
                rulesJournal[id] = nil
                return ["full": true]
            }
            rulesJournal[id] = journal.isEmpty ? nil : journal
            return ["ok": true, "target": journal["target"] != nil]

        // once the background's held writes land and any journal a cut left is replayed, waking it, or after 60 s;
        // a cut whose background fails to load is dropped, and one WebKit never answers for is kept but not waited on
        case "rules.settled":
            var cutWaits = rulesJournalCut[id] != nil
            if cutWaits {
                let loaded = await wake(context)
                if loaded == false, let cut = rulesJournalCut.removeValue(forKey: id) {
                    try? FileManager.default.removeItem(at: cut.file)
                    Diagnostics.record(area: "extensions", message: "\(context.uniqueIdentifier)'s cut rule journal was dropped: its background did not load")
                }
                cutWaits = loaded == true
            }
            for _ in 0..<600 where holds(context) || cutWaits && rulesJournalCut[id] != nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            return ["ok": true]

        case "rules.static":
            let ids = { (key: String) in (message[key] as? [Any] ?? []).compactMap { $0 as? Int } }
            let (off, on) = (ids("disableRuleIds"), ids("enableRuleIds"))
            guard let ruleset = message["rulesetId"] as? String,
                let root = ExtensionInstaller.resourceURL(forStoredID: context.uniqueIdentifier),
                let now = await Task.detached(operation: {
                    ExtensionCompat.switchRules(of: ruleset, off: off, on: on, packageRoot: root)
                }).value
            else { return ["error": "No static ruleset has that id, or over 5000 of its rules would be off."] }
            return ["disabled": now]

        case "runtime.installedNow":
            return ["fresh": !PerfFlags.on("install-filter")
                || ExtensionManager.shared.installedThisSession.contains(id)]

        case "contexts.list":
            var found: [String: Any] = [:]
            found["offscreen"] = offscreenDocuments[id]?.url.absoluteString
            found["sidePanel"] = (sidePanels[id]?.contentView as? WKWebView)?.url?.absoluteString
            return found

        case "identity.launch":
            let interactive = message["interactive"] as? Bool ?? false
            // cleartext only to this Mac
            guard let url = (message["url"] as? String).flatMap(URL.init(string:)),
                url.scheme?.lowercased() == "https"
                    || url.scheme?.lowercased() == "http" && ["localhost", "127.0.0.1", "::1"].contains(url.host()?.lowercased()),
                let profile = Self.profile(of: context)
            else { return ["error": "Authorization page could not be loaded."] }
            let host = ExtensionCompat.redirectHost(
                storedID: context.uniqueIdentifier, manifest: context.webExtension.manifest)
            let flow = AuthFlow(
                url: url, redirectHost: host.lowercased(),
                title: context.webExtension.displayName ?? "Sign In",
                dataStore: ProfileStore.dataStore(for: profile))
            authFlows[id, default: []].append(flow)
            let redirect = await flow.run(interactive: interactive)
            authFlows[id]?.removeAll { $0 === flow }
            if let redirect { return ["url": redirect.absoluteString] }
            return ["error": interactive ? "The user did not approve access." : "User interaction required."]

        case "fetch.perform":
            guard let profile = Self.profile(of: context) else { return [:] }
            return await ExtensionProxyBridge.performBridgedFetch(message, for: context, in: profile)

        case "sidePanel.state":
            let settings = panel(of: context)
            var reply: [String: Any] = [
                "enabled": settings.enabled, "openPanelOnActionClick": settings.openOnActionClick,
            ]
            reply["path"] = settings.path ?? Self.defaultPanelPath(of: context)
            return reply

        case "sidePanel.configure":
            var settings = panel(of: context)
            if let path = message["path"] as? String { settings.path = path }
            if let enabled = message["enabled"] as? Bool { settings.enabled = enabled }
            if let open = message["openPanelOnActionClick"] as? Bool { settings.openOnActionClick = open }
            panelSettings[id] = settings
            if let data = try? JSONEncoder().encode(panelSettings) {
                UserDefaults.standard.set(data, forKey: Self.panelSettingsKey)
            }
            if !settings.enabled { sidePanels[id]?.close() }
            return ["ok": true]

        case "sidePanel.open":
            guard hasGesture(context) else {
                return ["ok": false, "error": "`sidePanel.open()` may only be called in response to a user gesture."]
            }
            let path = (message["path"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return ["ok": openSidePanel(for: context, path: path)]

        case "sidePanel.close":
            sidePanels[id]?.close()
            return ["ok": true]

        case "action.userSettings":
            let ext = ExtensionManager.shared.owner(of: context)
            return ["isOnToolbar": ext?.isPinned ?? false]

        case "management.uninstallSelf":
            guard let ext = ExtensionManager.shared.owner(of: context), !keptOnUninstall.contains(ext.id)
            else { return ["ok": false] }
            guard Self.confirmsRemoval(ext.name) else {
                keptOnUninstall.insert(ext.id)
                return ["ok": false]
            }
            Task { ExtensionManager.shared.remove(ext) }
            return ["ok": true]

        case "downloads.download":
            return await download(message, for: context)

        case "downloads.showFolder":
            NSWorkspace.shared.open(DownloadManager.folder)
            return ["ok": true]

        case "tts.speak":
            return ["event": await ExtensionSpeech.shared.speak(message)]

        case "tts.stop":
            ExtensionSpeech.shared.stop()
            return ["ok": true]

        case "tts.pause":
            ExtensionSpeech.shared.pause()
            return ["ok": true]

        case "tts.resume":
            ExtensionSpeech.shared.resume()
            return ["ok": true]

        case "tts.isSpeaking":
            return ["speaking": ExtensionSpeech.shared.isSpeaking]

        case "tts.voices":
            return ["voices": ExtensionSpeech.voices]

        case "search.engines":
            let current = SearchEngine.current
            return ["engines": SearchEngine.allCases.map { ["name": $0.label, "isDefault": $0 == current] }]

        case "search.query":
            guard let text = message["text"] as? String, !text.isEmpty,
                let url = URLInput.searchURL(for: text)
            else { return ["ok": false] }
            // a focused incognito window only for an extension allowed there, and only an unlocked
            // space of the extension's own profile
            let profile = Self.profile(of: context)
            let windows = BrowserWindows.shared
            let incognito = windows.current.flatMap {
                $0.kind == .incognito && context.hasAccessToPrivateData && $0.currentSpace.profileID == profile
                    ? $0 : nil
            }
            guard let manager = incognito ?? windows.browserOrSeed ?? ExtensionManager.shared.tabManager
            else { return ["ok": false] }
            let open = { (space: Space) in space.profileID == profile && !SpaceLock.shared.isLocked(space) }
            if message["disposition"] as? String == "CURRENT_TAB",
                let tab = SpaceLock.shared.unlocked(manager.selectedTab, in: manager.currentSpace),
                ProfileStore.proxyProfile(of: tab.dataStore) == profile
            {
                tab.load(url)
            } else if open(manager.currentSpace) {
                manager.newTab(url: url)
            } else if manager.kind == .main, let space = manager.spaces.first(where: open) {
                manager.selectSpace(space)
                manager.newTab(url: url, in: space)
            } else {
                return ["ok": false]
            }
            return ["ok": true]

        case "notifications.show":
            guard let note = message["id"] as? String else { return ["ok": false] }
            let content = Self.notification(message, from: context)
            if let buttons = message["buttons"] as? [String], !buttons.isEmpty {
                content.categoryIdentifier = WebNotifications.shared.category(showing: buttons, for: id)
            }
            content.threadIdentifier = id
            liveNotifications[id, default: []].insert(note)
            let center = UNUserNotificationCenter.current()
            guard !AppStorageLocation.isTestRun else { return ["ok": true] }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            // a category set just now must reach Notification Center before the notification naming it
            _ = await center.notificationCategories()
            let request = UNNotificationRequest(
                identifier: Self.notificationPrefix + id + "/" + note, content: content, trigger: nil)
            return ["ok": (try? await center.add(request)) != nil]

        case "notifications.clear":
            guard let note = message["id"] as? String else { return ["wasCleared": false] }
            UNUserNotificationCenter.current().removeDeliveredNotifications(
                withIdentifiers: [Self.notificationPrefix + id + "/" + note])
            return ["wasCleared": liveNotifications[id]?.remove(note) != nil]

        case "notifications.list":
            return ["ids": Array(liveNotifications[id] ?? [])]

        case "clipboard.write":
            guard context.hasPermission(.clipboardWrite), let text = message["text"] as? String
            else { return ["ok": false] }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            return ["ok": true]

        case "tabCapture.apply":
            guard let tabID = (message["tabId"] as? Int).map(NSNumber.init(value:)) else { return [:] }
            let chain = message["chain"] as? [[String: Any]] ?? []
            let captured = capturedTabs[id] ?? .strongToWeakObjects()
            capturedTabs[id] = captured
            var tab = captured.object(forKey: tabID)
            if tab == nil {
                let candidates = context.openTabs.compactMap { $0 as? BrowserTab }
                    .filter { $0.url(for: context)?.absoluteString == message["url"] as? String }
                tab = candidates.first {
                    $0.indexInWindow(for: context) == message["index"] as? Int && $0.title == message["title"] as? String
                } ?? candidates.first
            }
            // checked on every call: the tab may have moved to a site the extension can't reach
            guard let found = tab, let url = found.url(for: context), context.hasAccess(to: url, in: found)
            else { return ["error": "Cannot capture this tab."] }
            if chain.isEmpty { captured.removeObject(forKey: tabID) } else { captured.setObject(tab, forKey: tabID) }
            guard let webView = tab?.madeWebView else { return ["ok": false] }
            do {
                _ = try await webView.callAsyncJavaScript(
                    Self.tabAudio, arguments: ["chain": chain], contentWorld: Self.tabAudioWorld)
                return ["ok": true]
            } catch {
                return ["error": error.localizedDescription]
            }

        case "tabs.detectLanguage":
            let tab = context.openTabs.compactMap { $0 as? BrowserTab }.first { tab in
                tab.url(for: context).map { $0.absoluteString == message["url"] as? String && context.hasAccess(to: $0, in: tab) } == true
            }
            let read = "return [document.documentElement.lang || '', (document.body?.innerText || '').slice(0, 3000)]"
            guard let found = tab,
                let webView = found.madeWebView,
                let page = try? await webView.callAsyncJavaScript(read, contentWorld: .defaultClient) as? [String],
                page.count == 2, let language = PageTranslation.language(of: [page[1]], declared: page[0]),
                let code = language.languageCode?.identifier
            else { return ["language": "und"] }
            return ["language": code == "zh" ? (language.script == .hanTraditional ? "zh-TW" : "zh-CN") : code]

        case "system.info":
            var stats = vm_statistics64()
            var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
            let host = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, host) }
            let read = withUnsafeMutablePointer(to: &stats) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    host_statistics64(host, HOST_VM_INFO64, $0, &count)
                }
            }
            var model = [CChar](repeating: 0, count: 128)
            var size = model.count
            sysctlbyname("machdep.cpu.brand_string", &model, &size, nil, 0)
            let memory = ProcessInfo.processInfo.physicalMemory
            let available = read == KERN_SUCCESS
                ? UInt64(stats.free_count + stats.inactive_count) * UInt64(vm_kernel_page_size) : memory
            return [
                "cores": ProcessInfo.processInfo.activeProcessorCount, "model": String(cString: model),
                "memory": Double(memory), "available": Double(available),
            ]

        case "declarativeContent.rules":
            let key = "extensionPageRules." + id
            if let rules = message["set"] as? String { UserDefaults.standard.set(rules, forKey: key) }
            return ["rules": UserDefaults.standard.string(forKey: key) ?? "[]"]

        default:
            return await handleBrowserData(type, message, for: context)
        }
    }

    private static let tabAudioWorld = WKContentWorld.world(name: "Artemis.TabCapture")

    /// a tab capture's gain and filter chain, replayed on the page's media elements. an element
    /// is routed through Web Audio only while that can't silence it (same-origin or CORS media,
    /// no EME keys, a running context); any other gets the chain's gain, capped at 1, as volume
    private static let tabAudio = """
        const s = (window.__tabAudio ??= { routed: new WeakSet(), base: new WeakMap(), nodes: [] });
        s.chain = chain;
        const neutral = (n) => n.kind === "gain" ? n.gain === 1
          : ["peaking", "lowshelf", "highshelf"].includes(n.type) ? n.gain === 0
          : n.type === "highpass" ? n.frequency <= 0 : n.type === "allpass";
        s.boosted = !chain.every(neutral);
        s.level = chain.reduce((level, n) => n.kind === "gain" ? level * n.gain : level, 1);
        if (s.boosted && !s.context) {
          s.context = new AudioContext();
          s.input = s.context.createGain();
          s.context.onstatechange = () => document.querySelectorAll("audio, video").forEach(s.apply);
        }
        if (s.context) {
          // a hidden tab's context stays suspended until shown, its resume pending till then
          await Promise.race([s.context.resume().catch(() => {}), new Promise((r) => setTimeout(r, 250))]);
          if (s.nodes.length !== chain.length
            || s.nodes.some((node, i) => (node instanceof GainNode) !== (chain[i].kind === "gain"))) {
            s.input.disconnect();
            s.nodes = chain.map((n) => n.kind === "gain" ? s.context.createGain() : s.context.createBiquadFilter());
            [s.input, ...s.nodes].reduce((from, to) => (from.connect(to), to)).connect(s.context.destination);
          }
          s.nodes.forEach((node, i) => {
            const n = chain[i];
            if (n.kind === "gain") return void (node.gain.value = n.gain);
            node.type = n.type;
            node.frequency.value = n.frequency;
            node.Q.value = n.Q;
            node.gain.value = n.gain;
          });
        }
        const routable = (el) => {
          if (s.context?.state !== "running" || el.mediaKeys || el.webkitKeys) return false;
          const src = el.currentSrc || el.src;
          if (!src || /^(blob|data|mediastream):/i.test(src) || el.crossOrigin != null) return true;
          try { return new URL(src, location.href).origin === location.origin; } catch (e) { return false; }
        };
        s.apply = (el) => {
          if (s.routed.has(el)) return;
          if (s.boosted && routable(el)) {
            try {
              s.context.createMediaElementSource(el).connect(s.input);
              s.routed.add(el);
              if (s.base.has(el)) el.volume = s.base.get(el);
              return;
            } catch (e) {}
          }
          if (!s.base.has(el)) {
            if (s.level === 1) return;
            s.base.set(el, el.volume);
          }
          el.volume = Math.min(1, s.level) * s.base.get(el);
        };
        if (!s.listening) {
          s.listening = true;
          document.addEventListener("playing", (e) => e.target instanceof HTMLMediaElement && s.apply(e.target), true);
        }
        document.querySelectorAll("audio, video").forEach(s.apply);
        """

    /// the manifest permission or host access each bridged type needs, as Chrome asks it of the
    /// caller; the browser-data types gate themselves, and a type not named is open to all
    private static func permits(
        _ type: String, _ message: [String: Any], _ context: WKWebExtensionContext
    ) -> Bool {
        let namespace = String(type.prefix { $0 != "." })
        switch namespace {
        case "downloads", "notifications", "search", "identity", "offscreen", "sidePanel", "idle", "tabCapture",
            "declarativeContent", "tts", "power":
            return ExtensionData.declares(namespace, context)
        case "system" where type == "system.info":
            return ExtensionData.declares("system.cpu", context) || ExtensionData.declares("system.memory", context)
        case "setting":
            return ExtensionData.declares(message["name"] as? String == "proxy" ? "proxy" : "privacy", context)
        case "proxy":
            return ExtensionData.declares("proxy", context)
        case "fetch":
            return (message["url"] as? String).flatMap(URL.init(string:)).map { context.hasAccess(to: $0) } ?? false
        case "dnr":
            let tab = ExtensionManager.shared.currentTab
            return context.hasPermission(.declarativeNetRequestFeedback)
                || tab?.url.map { context.hasAccess(to: $0, in: tab) } == true
        #if ARTEMIS_LAB
            case "probe":
                return SelfTest.isRequested
        #endif
        default:
            return true
        }
    }

    /// one extension instance: its id in the profile it runs in. the id alone
    /// names it in every profile, and their offscreen pages and ports must not mix. an unloaded one shares no key
    private static func key(of context: WKWebExtensionContext) -> String {
        profile(of: context).map { key(of: context, in: $0) } ?? context.uniqueIdentifier + "@"
    }

    /// the profile an extension instance runs in, as each has its own controller; nil once unloaded
    static func profile(of context: WKWebExtensionContext) -> UUID? {
        context.webExtensionController.flatMap(WebExtensionRuntime.profile(of:))
    }

    static func key(of context: WKWebExtensionContext, in profile: UUID) -> String {
        context.uniqueIdentifier + "@" + profile.uuidString
    }

    // MARK: - Push ports

    /// a page's `connectNative` to the compat id: kept until it disconnects
    func connect(_ port: WKWebExtension.MessagePort, for context: WKWebExtensionContext) {
        guard let profile = Self.profile(of: context) else { return port.disconnect() }
        let id = Self.key(of: context, in: profile)
        pushPorts[id, default: []].append(port)
        port.messageHandler = { [weak self, weak port, weak context] message, _ in
            guard let port, let message = message as? [String: Any] else { return }
            switch message["event"] as? String {
            case "userScripts.listening": UserScriptWorld.listen(on: port, for: id)
            case "push.background":
                self?.backgroundPorts[id] = port
                for note in self?.waitingNotes.removeValue(forKey: id) ?? [] where note.at.duration(to: .now) < .seconds(30) {
                    port.sendMessage(note.event, completionHandler: nil)
                }
            case "socket.open":
                guard let context else { return }
                self?.pushPorts[id]?.removeAll { $0 === port }
                if ExtensionSocket(message, on: port, for: context) == nil { port.disconnect() }
            default: break
            }
        }
        port.disconnectHandler = { [weak self, weak port] _ in
            self?.pushPorts[id]?.removeAll { $0 === port }
            if self?.backgroundPorts[id] === port { self?.backgroundPorts[id] = nil }
            if let port { UserScriptWorld.stopped(port, for: id) }
        }
    }

    /// a Notification Center response: the event an extension's open pages then hear, nil when the notification
    /// was not an extension's; a background not listening is started, if the extension is still on, and hears it then
    func notificationResponded(_ identifier: String, clicked: Bool, button: Int? = nil) -> [String: Any]? {
        guard identifier.hasPrefix(Self.notificationPrefix) else { return nil }
        let parts = identifier.dropFirst(Self.notificationPrefix.count)
            .split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return [:] }
        liveNotifications[parts[0]]?.remove(parts[1])
        noteSeq += 1
        let event: [String: Any] =
            if let button { ["event": "notifications.buttonClicked", "id": parts[1], "buttonIndex": button, "seq": noteSeq] }
            else { ["event": clicked ? "notifications.clicked" : "notifications.closed", "id": parts[1], "seq": noteSeq] }
        for port in pushPorts[parts[0]] ?? [] where !port.isDisconnected {
            port.sendMessage(event, completionHandler: nil)
        }
        if backgroundPorts[parts[0]]?.isDisconnected != false, let context = Self.running(parts[0]) {
            waitingNotes[parts[0]] = (waitingNotes[parts[0]] ?? []).filter { $0.at.duration(to: .now) < .seconds(30) } + [(event, .now)]
            context.loadBackgroundContent { _ in }
        }
        return event
    }

    /// the instance a key names, while it is installed and on in its profile
    private static func running(_ key: String) -> WKWebExtensionContext? {
        guard ExtensionManager.shared.isMasterEnabled, let at = key.lastIndex(of: "@"),
            let profile = UUID(uuidString: String(key[key.index(after: at)...]))
        else { return nil }
        return ExtensionManager.shared.installed.lazy.filter { $0.profiles.contains(profile) }
            .compactMap { $0.contexts[profile] }.first { $0.isLoaded && Self.key(of: $0, in: profile) == key }
    }

    // MARK: - Lifecycle

    func writesRules(_ context: WKWebExtensionContext) -> Bool {
        let id = Self.key(of: context)
        return rulesWriting[id]?.values.contains { .now - $0.at < .seconds(30) } ?? false || holds(context)
    }

    #if ARTEMIS_LAB
        /// whether a batch of the background's held writes is on its way to WebKit
        func lands(_ context: WKWebExtensionContext) -> Bool { (rulesHeld[Self.key(of: context)]?.landing ?? 0) > 0 }
    #endif

    /// a background whose page and process are alive, landing or with a port open, lands what it holds once its
    /// script runs again, however long that takes
    func holds(_ context: WKWebExtensionContext) -> Bool {
        let id = Self.key(of: context)
        guard let held = rulesHeld[id], held.landing > 0 || held.count > 0 else { return false }
        let page = context.spiValue(forKey: "_backgroundWebView") as? WKWebView
        let live = (page?.spiValue(forKey: "_webProcessIdentifier") as? Int32 ?? 0) > 0
            && (held.landing > 0 || pushPorts[id]?.contains { !$0.isDisconnected } == true)
        return .now - held.at < .seconds(live ? 60 : 10)
    }

    private static let rulesJournalBytes = 8 << 20

    /// `journal` less a call whose write went before the target was read, and one not yet sent by a page at a cut or,
    /// at a background's start, by the background before it
    private func unanswered(_ journal: [String: JournalEntry], cut: Bool) -> [String: JournalEntry]? {
        let read = journal["target"]?.sent ?? .min
        let kept = journal.filter { $0.key == "target" || $0.value.sent.map { $0 >= read } ?? ($0.value.page != cut) }
        return kept.isEmpty ? nil : kept
    }

    /// an unload or quit that cuts a rule write short, or comes before a cut journal is replayed, adds the journal to
    /// the cut one: kept here for the next background, and in `file` for the next launch
    func keepRulesJournal(_ context: WKWebExtensionContext, writing: Bool, in file: URL) {
        let id = Self.key(of: context)
        guard writing || rulesJournalCut[id] != nil else { return }
        var entries = rulesJournalCut[id]?.entries ?? [:]
        for (key, entry) in unanswered(rulesJournal.removeValue(forKey: id) ?? [:], cut: true) ?? [:] where entries[key] == nil {
            entries[key] = entry.entry
        }
        guard !entries.isEmpty else { return }
        let package = rulesJournalCut[id].map(\.package) ?? context.webExtension.version, later = rulesJournalCut[id]?.later ?? []
        var saved: [String: Any] = ["version": 1, "extension": context.uniqueIdentifier, "later": Array(later),
            "entries": entries.compactMapValues { try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) }]
        saved["package"] = package
        guard let data = try? JSONSerialization.data(withJSONObject: saved), data.count <= Self.rulesJournalBytes else {
            Diagnostics.record(area: "extensions", message: "\(context.uniqueIdentifier)'s cut rule journal was past its cap and not kept")
            return
        }
        rulesJournalCut[id] = (entries, file, package, later)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// true when a cut journal waits for the next background: the one in memory, else one a cut left in `file` before
    /// this launch. a file not whole, not this extension's or past the cap is deleted and reported
    func restoreRulesJournal(_ context: WKWebExtensionContext, in profile: UUID, from file: URL) -> Bool {
        let id = Self.key(of: context, in: profile)
        guard rulesJournalCut[id] == nil else { return true }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        let data = try? handle.read(upToCount: Self.rulesJournalBytes + 1)
        try? handle.close()
        guard let data, data.count <= Self.rulesJournalBytes,
            let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            saved["version"] as? Int == 1, saved["extension"] as? String == context.uniqueIdentifier,
            let entries = saved["entries"] as? [String: Any], let later = saved["later"].map({ $0 as? [Int] }) ?? [],
            entries.allSatisfy({ key, entry in
                let rule = { (row: Any) in
                    (row as? [String: Any]).map { $0["id"] is Int && $0["action"] is [String: Any] && $0["condition"] is [String: Any] } == true
                }
                if key == "target" { return (entry as? [Any])?.allSatisfy(rule) == true }
                guard let entry = entry as? [String: Any], let rulesets = entry["rulesets"] as? Bool,
                    let options = entry["options"].map({ $0 as? [String: Any] }) ?? [:]
                else { return false }
                return rulesets
                    ? [options["enableRulesetIds"], options["disableRulesetIds"]].allSatisfy { $0 == nil || $0 is [String] }
                    : options["removeRuleIds"].map { $0 is [Int] } ?? true && options["addRules"].map { ($0 as? [Any])?.allSatisfy(rule) == true } ?? true
            })
        else {
            try? FileManager.default.removeItem(at: file)
            Diagnostics.record(area: "extensions", message: "\(context.uniqueIdentifier)'s rule journal was unreadable and dropped")
            return false
        }
        rulesJournalCut[id] = (
            entries.compactMapValues { try? JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) }, file, saved["package"] as? String,
            Set(later)
        )
        return true
    }

    func forgetRulesJournal(of id: String) {
        rulesJournal = rulesJournal.filter { !$0.key.hasPrefix(id + "@") }
        rulesJournalCut = rulesJournalCut.filter { !$0.key.hasPrefix(id + "@") }
    }

    /// asks each of `contexts` whose background holds rule writes back to land them now; false once none holds any
    func landHeld(_ contexts: [WKWebExtensionContext]) -> Bool {
        let holding = contexts.filter(holds)
        for port in holding.flatMap({ pushPorts[Self.key(of: $0)] ?? [] }) where !port.isDisconnected {
            port.sendMessage(["event": "rules.land"], completionHandler: nil)
        }
        return !holding.isEmpty
    }

    /// a tab `context` opens, loads or reloads waits for the rule writes its background holds, asked to land them now,
    /// since the extension was told they were stored, for as long as `holds` says it can still land them; true when it waited
    @discardableResult
    func landHeld(before context: WKWebExtensionContext) async -> Bool {
        var waited = false
        while !Task.isCancelled, landHeld([context]) {
            waited = true
            try? await Task.sleep(for: .milliseconds(50))
        }
        return waited
    }

    private func passTurn(_ turn: Int, in id: String) {
        guard rulesTurns[id]?.serving == turn else { return }
        rulesTurns[id]?.serving += 1
        rulesTurns[id]?.since = .now
    }

    /// once WebKit has answered the rule updates every one of `contexts` sent, held ones asked to land now, or after 60 s
    func rulesWritten(_ contexts: [WKWebExtensionContext]) async {
        #if ARTEMIS_LAB
            if SelfTest.cutsRuleWait { return }
        #endif
        for _ in 0..<600 where contexts.contains(where: writesRules) {
            _ = landHeld(contexts)
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func arrival(of context: WKWebExtensionContext) -> Int { unloads[Self.key(of: context), default: 0] }

    /// starts the background: true once it loads, false if it fails, nil if WebKit has not answered within 10 s
    private func wake(_ context: WKWebExtensionContext) async -> Bool? {
        let (answers, answer) = AsyncStream<Bool?>.makeStream()
        context.loadBackgroundContent { answer.yield($0 == nil) }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(10))
            answer.yield(nil)
        }
        defer { timeout.cancel(); answer.finish() }
        for await loaded in answers { return loaded }
        return nil
    }

    /// the extension stopped running: its offscreen page, panel and ports go too
    func tearDown(_ context: WKWebExtensionContext) {
        let id = Self.key(of: context)
        unloads[id, default: 0] += 1
        offscreenDocuments.removeValue(forKey: id)?.close()
        sidePanels[id]?.close()
        authFlows.removeValue(forKey: id)?.forEach { $0.finish(nil) }
        pushPorts[id] = nil
        backgroundPorts[id] = nil
        waitingNotes[id] = nil
        liveSessionRules[id] = nil
        rulesWriting[id] = nil
        rulesTurns[id] = nil
        rulesHeld[id] = nil
        rulesJournal[id] = nil
        endKeepAwake(id)
        UserScriptWorld.stop(id)
        if let profile = Self.profile(of: context) {
            ExtensionProxyBridge.shared.stopped(context.uniqueIdentifier, in: profile)
        }
    }

    func endKeepAwake(_ key: String) { keepAwake.removeValue(forKey: key).map(ProcessInfo.processInfo.endActivity) }

    // MARK: - Side panel

    /// an uninstalled extension's panel settings go with it
    func forgetPanelSettings(of id: String) {
        let kept = panelSettings.filter { $0.key != id && !$0.key.hasPrefix(id + "@") }
        guard kept.count != panelSettings.count, let data = try? JSONEncoder().encode(kept) else { return }
        panelSettings = kept
        UserDefaults.standard.set(data, forKey: Self.panelSettingsKey)
    }

    /// per instance; settings saved under the bare id hold in every profile until that profile sets its own
    private func panel(of context: WKWebExtensionContext) -> PanelSettings {
        panelSettings[Self.key(of: context)] ?? panelSettings[context.uniqueIdentifier] ?? PanelSettings()
    }

    /// the user acted on this extension: its button, keyboard command or menu item
    func gestured(_ context: WKWebExtensionContext) {
        gestures[Self.key(of: context)] = Date()
    }

    /// Chrome's user-gesture rule: within 5 s of the user acting on this extension, pressing in one of its
    /// pages, or pressing in the current tab while it can reach that page (its content script's gesture)
    func hasGesture(_ context: WKWebExtensionContext) -> Bool {
        let window: TimeInterval = 5
        if let at = gestures[Self.key(of: context)], Date().timeIntervalSince(at) < window { return true }
        let tab = ExtensionManager.shared.actionTab(for: context)
        let ownPages = BrowserWindows.shared.allManagers.flatMap(\.allTabs)
            .filter { $0.url(for: context).map { Self.isResource($0, of: context) } == true }
            .compactMap(\.madeWebView)
        let reached = tab.flatMap { tab in
            tab.url(for: context).flatMap { context.hasAccess(to: $0, in: tab) ? tab.madeWebView : nil }
        }
        let views: [NSView] = [context.action(for: tab)?.popupWebView, sidePanels[Self.key(of: context)]?.contentView, reached]
            .compactMap { $0 } + ownPages
        return views.contains { UserGesture.recent(in: $0, within: window) != nil }
    }

    /// an action click for an extension that set `openPanelOnActionClick` and has
    /// no popup toggles its panel; false leaves the click to WebKit
    func handleActionClick(for context: WKWebExtensionContext, presentsPopup: Bool) -> Bool {
        guard !presentsPopup, panel(of: context).openOnActionClick
        else { return false }
        if let panel = sidePanels[Self.key(of: context)], panel.isVisible {
            panel.close()
            return true
        }
        if openSidePanel(for: context, path: nil) { return true }
        guard let window = BrowserWindows.shared.current, window.kind == .incognito,
            !SpaceLock.shared.isLocked(window.currentSpace), let page = panelPage(of: context, path: nil)
        else { return false }
        // the refused page says why no panel opened
        if ExtensionManager.shared.actionTab?.lastAttemptedURL != page { window.newTab(url: page) }
        return true
    }

    /// the page an enabled panel shows, `path` before the extension's own choice
    private func panelPage(of context: WKWebExtensionContext, path: String?) -> URL? {
        let settings = panel(of: context)
        guard settings.enabled,
            let path = path ?? settings.path ?? Self.defaultPanelPath(of: context),
            let url = URL(string: path, relativeTo: context.baseURL)?.absoluteURL,
            Self.isResource(url, of: context)
        else { return nil }
        return url
    }

    /// the window a side panel opens over: a browser window on screen, the last one used first, else the
    /// Scout window in front. never one on a private store: an add-on's page loads only on its profile's
    private var panelWindow: NSWindow? {
        let windows = BrowserWindows.shared
        return ([windows.browserScope].compactMap { $0 } + windows.mainManagers).compactMap(windows.window(of:))
            .first { $0.isVisible }
            ?? NSApp.mainWindow.flatMap { window in
                windows.manager(for: window).flatMap { $0.dataStore(for: $0.currentSpace).isPersistent ? window : nil }
            }
    }

    /// the panel is a child window along that window's trailing edge, so it moves and closes with it
    private func openSidePanel(for context: WKWebExtensionContext, path: String?) -> Bool {
        let id = Self.key(of: context)
        guard let url = panelPage(of: context, path: path) else { return false }
        if let panel = sidePanels[id], panel.parent?.isVisible == true, let webView = panel.contentView as? WKWebView {
            if webView.url != url { webView.load(URLRequest(url: url)) }
            panel.makeKeyAndOrderFront(nil)
            return true
        }
        guard let configuration = context.pageConfiguration, let parent = panelWindow else { return false }
        // one left on a window no longer on screen
        sidePanels[id]?.close()

        let webView = WKWebView(frame: .zero, configuration: configuration)
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered, defer: false)
        panel.title = context.webExtension.displayName ?? "Side Panel"
        panel.contentView = webView
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        let width = min(400, parent.frame.width / 2)
        panel.setFrame(
            NSRect(
                x: parent.frame.maxX - width, y: parent.frame.minY,
                width: width, height: parent.frame.height),
            display: false)
        parent.addChildWindow(panel, ordered: .above)
        sidePanelObservers[id] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self, weak panel, weak parent] note in
            MainActor.assumeIsolated {
                let closing = note.object as? NSWindow
                if closing === parent { panel?.close() }
                guard closing === panel else { return }
                if let observer = self?.sidePanelObservers.removeValue(forKey: id) {
                    NotificationCenter.default.removeObserver(observer)
                }
                guard let panel else { return }
                panel.parent?.removeChildWindow(panel)
                (panel.contentView as? WKWebView)?.closePage()
                if self?.sidePanels[id] === panel { self?.sidePanels[id] = nil }
            }
        }
        sidePanels[id] = panel
        webView.load(URLRequest(url: url))
        panel.makeKeyAndOrderFront(nil)
        return true
    }

    private static func defaultPanelPath(of context: WKWebExtensionContext) -> String? {
        (context.webExtension.manifest["side_panel"] as? [String: Any])?["default_path"] as? String
    }

    private static func isResource(_ url: URL, of context: WKWebExtensionContext) -> Bool {
        url.scheme == context.baseURL.scheme && url.host() == context.baseURL.host()
    }

    // MARK: - Downloads

    /// a web URL downloads through a tab of the extension's profile, the current one first, so it
    /// shows in Downloads with that profile's cookies; page-local bytes are saved as a user's download
    private func download(_ message: [String: Any], for context: WKWebExtensionContext) async -> [String: Any] {
        // the shim sends "" for a download that names no file, and an empty path's last component is the working directory's
        let name = (message["filename"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            .map { DownloadItem.plainName(URL(fileURLWithPath: $0).lastPathComponent.replacingOccurrences(of: "/", with: "")) }
        guard let encoded = message["bytesBase64"] as? String else {
            guard let url = (message["url"] as? String).flatMap(URL.init(string:)),
                url.scheme == "https" || url.scheme == "http"
            else { return ["error": "Invalid URL."] }
            let profile = Self.profile(of: context)
            let tabs = [ExtensionManager.shared.currentTab].compactMap { $0 }
                + BrowserWindows.shared.allManagers.flatMap(\.allTabs)
            guard let tab = tabs.first(where: { !$0.isPrivate && $0.profileID == profile }) else {
                return ["error": "Download failed."]
            }
            // the delegate must be set inside the handler: by the time the async form
            // resumes, WebKit may have found no delegate and cancelled the download
            tab.webView.startDownload(using: URLRequest(url: url)) { download in
                DownloadManager.shared.register(download, filename: name, isPrivate: tab.isPrivate)
            }
            return ["ok": true]
        }
        guard let data = Data(base64Encoded: encoded) else { return ["error": "Download failed."] }
        // as a user's download: the chosen folder or the ask, on the shelf, quarantined as from the extension
        let window = BrowserWindows.shared.browserScope.flatMap(BrowserWindows.shared.window(of:))
        guard let saved = await DownloadManager.shared.save(
            data, as: name ?? "download", from: context.baseURL, isPrivate: Self.inPrivateWindow(), in: window?.contentView,
            asking: message["saveAs"] as? Bool == true)
        else { return ["error": "Download canceled."] }
        return saved ? ["ok": true] : ["error": "Download failed."]
    }
}

/// `identity.launchWebAuthFlow`: the provider's page in the calling extension's profile, stopped
/// at the first navigation to the redirect host, which ends the flow only from the main frame and
/// over https. the window appears only once a load finishes without reaching it
final class AuthFlow: NSObject, WKNavigationDelegate, NSWindowDelegate {
    private let url: URL
    private let redirectHost: String
    private let title: String
    let webView: WKWebView
    private var window: NSWindow?
    private var interactive = false
    private var continuation: CheckedContinuation<URL?, Never>?

    init(url: URL, redirectHost: String, title: String, dataStore: WKWebsiteDataStore) {
        self.url = url
        self.redirectHost = redirectHost
        self.title = title
        webView = WKWebView(
            frame: .zero, configuration: BrowserTab.defaultConfiguration(dataStore: dataStore))
        super.init()
        webView.navigationDelegate = self
    }

    /// the redirect URL, or nil when the user closed the window, the page
    /// failed, or a non-interactive flow needed the user
    func run(interactive: Bool) async -> URL? {
        self.interactive = interactive
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            webView.load(URLRequest(url: url))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                if self?.window == nil { self?.finish(nil) }
            }
        }
    }

    /// its controller holds every site's rule lists, so each page gets only its own site's, as in a tab
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        let target = navigationAction.request.url
        if let target, target.host()?.lowercased() == redirectHost {
            if navigationAction.targetFrame?.isMainFrame == true { finish(target.scheme?.lowercased() == "https" ? target : nil) }
            return (.cancel, preferences)
        }
        if navigationAction.targetFrame?.isMainFrame == true {
            ContentBlocker.shared.gate(preferences, for: target, ephemeral: !webView.configuration.websiteDataStore.isPersistent)
        }
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        window?.subtitle = webView.url?.host() ?? ""
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if interactive { show() } else { finish(nil) }
    }

    /// 102 is WebKit's "interrupted by policy change": the redirect cancel itself
    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        let error = error as NSError
        let failing = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        if failing?.host()?.lowercased() == redirectHost {
            finish(failing?.scheme?.lowercased() == "https" ? failing : nil)
        } else if window == nil, ![NSURLErrorCancelled, 102].contains(error.code) {
            finish(nil)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if window == nil, ![NSURLErrorCancelled, 102].contains((error as NSError).code) { finish(nil) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(nil) }

    func windowWillClose(_ notification: Notification) { finish(nil) }

    private func show() {
        guard window == nil else { return }
        let size = NSSize(width: 520, height: 680)
        let anchor = Lobby.keyWindow?.frame ?? NSScreen.main?.visibleFrame ?? NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(
                x: anchor.midX - size.width / 2, y: anchor.midY - size.height / 2,
                width: size.width, height: size.height),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.subtitle = webView.url?.host() ?? ""
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    func finish(_ redirect: URL?) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: redirect)
        webView.closePage()
        window?.delegate = nil
        window?.close()
    }
}
