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

    private var offscreenDocuments: [String: OffscreenDocument] = [:]
    private var sidePanels: [String: NSPanel] = [:]
    private var sidePanelObservers: [String: any NSObjectProtocol] = [:]
    private var pushPorts: [String: [WKWebExtension.MessagePort]] = [:]
    private var liveNotifications: [String: Set<String>] = [:]
    /// per instance: the session rule ids set since it loaded
    private var liveSessionRules: [String: Set<Int>] = [:]
    /// per instance: rule updates sent to WebKit and not yet answered
    private var rulesWriting: [String: Int] = [:]
    /// per instance: the rule writer whose turn it is, the next turn to give, and when that writer last said it
    /// holds the turn; a turn 30 s without a word passes on
    private var rulesTurns: [String: (serving: Int, next: Int, since: ContinuousClock.Instant)] = [:]
    /// per instance: batches of dynamic rule writes the background holds back, held batches landing, and when
    /// either last changed
    private var rulesHeld: [String: (count: Int, landing: Int, at: ContinuousClock.Instant)] = [:]
    /// per instance: the shim's tab id → the tab its capture plays into, once access was checked
    private var capturedTabs: [String: NSMapTable<NSNumber, BrowserTab>] = [:]
    private var panelSettings: [String: PanelSettings] =
        UserDefaults.standard.data(forKey: ExtensionAPIBridge.panelSettingsKey)
        .flatMap { try? JSONDecoder().decode([String: PanelSettings].self, from: $0) } ?? [:]

    private struct PanelSettings: Codable {
        var path: String?
        var enabled = true
        var openOnActionClick = false
    }

    private static let panelSettingsKey = "extensionSidePanelsV1"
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
        content.subtitle = context.webExtension.displayName ?? context.webExtension.displayShortName ?? ""
        content.categoryIdentifier = WebNotificationPage.category
        if message["silent"] as? Bool != true { content.sound = .default }
        return content
    }

    func handle(_ message: [String: Any], for context: WKWebExtensionContext) async -> [String: Any]? {
        guard let type = message["artemisCompat"] as? String else { return nil }
        guard Self.permits(type, message, context) else { return [:] }
        let id = Self.key(of: context)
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
            guard let document = offscreenDocuments.removeValue(forKey: id) else { return ["ok": false] }
            document.close()
            return ["ok": true]

        case "popup.close":
            guard let token = message["token"] as? String,
                let popup = context.action(for: ExtensionManager.shared.actionTab)?.popupWebView,
                (try? await popup.evaluateJavaScript("window.__artemisCloseToken")) as? String == token
            else { return ["ok": false] }
            popup.uiDelegate?.webViewDidClose?(popup)
            return ["ok": true]

        case "background.wake":
            await withCheckedContinuation { done in context.loadBackgroundContent { _ in done.resume() } }
            return ["ok": true]

        case "sessionRules.live":
            var live = liveSessionRules[id] ?? []
            live.subtract(message["remove"] as? [Int] ?? [])
            live.formUnion(message["add"] as? [Int] ?? [])
            liveSessionRules[id] = live
            return ["live": Array(live)]

        case "rules.writing":
            rulesWriting[id, default: 0] += max(-1, min(1, message["add"] as? Int ?? 0))
            return ["ok": true]

        case "rules.lock":
            guard context.isLoaded else { return [:] }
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
            if let turn = message["turn"] as? Int, rulesTurns[id]?.serving == turn { rulesTurns[id]?.since = .now }
            return ["ok": true]

        case "rules.unlock":
            if let turn = message["turn"] as? Int { passTurn(turn, in: id) }
            return ["ok": true]

        case "rules.held":
            // an unloaded background's batch never lands, so it is not counted and its writes are not told stored
            guard context.isLoaded else { return ["refused": true] }
            if message["fresh"] != nil { rulesHeld[id] = nil }
            let held = rulesHeld[id] ?? (0, 0, .now)
            rulesHeld[id] = (max(0, held.count + max(-1, min(1, message["add"] as? Int ?? 0))),
                max(0, held.landing + max(-1, min(1, message["landing"] as? Int ?? 0))), .now)
            return ["ok": true]

        // once the background's held writes land, or after 60 s
        case "rules.settled":
            for _ in 0..<600 where holds(context) { try? await Task.sleep(for: .milliseconds(100)) }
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
                    || url.scheme?.lowercased() == "http" && ["localhost", "127.0.0.1", "::1"].contains(url.host()?.lowercased())
            else { return ["error": "Authorization page could not be loaded."] }
            let host = ExtensionCompat.redirectHost(
                storedID: context.uniqueIdentifier, manifest: context.webExtension.manifest)
            let flow = AuthFlow(
                url: url, redirectHost: host.lowercased(),
                title: context.webExtension.displayName ?? "Sign In",
                dataStore: ProfileStore.dataStore(for: Self.profile(of: context)))
            if let redirect = await flow.run(interactive: interactive) {
                return ["url": redirect.absoluteString]
            }
            return ["error": interactive ? "The user did not approve access." : "User interaction required."]

        case "fetch.perform":
            return await ExtensionProxyBridge.performBridgedFetch(message, for: context, in: Self.profile(of: context))

        case "sidePanel.state":
            let settings = panelSettings[context.uniqueIdentifier] ?? PanelSettings()
            var reply: [String: Any] = [
                "enabled": settings.enabled, "openPanelOnActionClick": settings.openOnActionClick,
            ]
            reply["path"] = settings.path ?? Self.defaultPanelPath(of: context)
            return reply

        case "sidePanel.configure":
            var settings = panelSettings[context.uniqueIdentifier] ?? PanelSettings()
            if let path = message["path"] as? String { settings.path = path }
            if let enabled = message["enabled"] as? Bool { settings.enabled = enabled }
            if let open = message["openPanelOnActionClick"] as? Bool { settings.openOnActionClick = open }
            panelSettings[context.uniqueIdentifier] = settings
            if let data = try? JSONEncoder().encode(panelSettings) {
                UserDefaults.standard.set(data, forKey: Self.panelSettingsKey)
            }
            if !settings.enabled { closeSidePanel(for: id) }
            return ["ok": true]

        case "sidePanel.open":
            let path = (message["path"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return ["ok": openSidePanel(for: context, path: path)]

        case "sidePanel.close":
            closeSidePanel(for: id)
            return ["ok": true]

        case "action.userSettings":
            let ext = ExtensionManager.shared.owner(of: context)
            return ["isOnToolbar": ext?.isPinned ?? false]

        case "management.uninstallSelf":
            #if ARTEMIS_LAB
                // the lab must never put a dialog in front of anyone; it keeps the extension
                if ExtensionLab.isRequested { return ["ok": false] }
            #endif
            guard let ext = ExtensionManager.shared.owner(of: context) else { return ["ok": false] }
            let alert = NSAlert()
            alert.messageText = "“\(ext.name)” wants to remove itself."
            alert.informativeText = "Its settings and data are deleted with it."
            alert.addButton(withTitle: "Keep")
            alert.addButton(withTitle: "Remove")
            guard alert.runModal() == .alertSecondButtonReturn else { return ["ok": false] }
            Task { ExtensionManager.shared.remove(ext) }
            return ["ok": true]

        case "downloads.download":
            return await download(message, for: context)

        case "downloads.showFolder":
            NSWorkspace.shared.open(DownloadManager.defaultFolder)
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
            if manager.currentSpace.profileID == profile, message["disposition"] as? String == "CURRENT_TAB",
                let tab = SpaceLock.shared.unlocked(manager.selectedTab, in: manager.currentSpace)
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
            content.threadIdentifier = id
            liveNotifications[id, default: []].insert(note)
            let center = UNUserNotificationCenter.current()
            guard !AppStorageLocation.isTestRun else { return ["ok": true] }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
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
            "declarativeContent", "tts":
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
    /// names it in every profile, and their offscreen pages and ports must not mix
    private static func key(of context: WKWebExtensionContext) -> String {
        key(of: context, in: profile(of: context))
    }

    /// the profile an extension instance runs in: each profile has its own controller
    static func profile(of context: WKWebExtensionContext) -> UUID {
        context.webExtensionController.flatMap(WebExtensionRuntime.profile(of:)) ?? Profile.defaultID
    }

    static func key(of context: WKWebExtensionContext, in profile: UUID) -> String {
        context.uniqueIdentifier + "@" + profile.uuidString
    }

    // MARK: - Push ports

    /// a page's `connectNative` to the compat id: kept until it disconnects
    func connect(_ port: WKWebExtension.MessagePort, for context: WKWebExtensionContext) {
        let id = Self.key(of: context)
        pushPorts[id, default: []].append(port)
        port.messageHandler = { [weak self, weak port, weak context] message, _ in
            guard let port, let message = message as? [String: Any] else { return }
            switch message["event"] as? String {
            case "userScripts.listening": UserScriptWorld.listen(on: port, for: id)
            case "socket.open":
                guard let context else { return }
                self?.pushPorts[id]?.removeAll { $0 === port }
                if ExtensionSocket(message, on: port, for: context) == nil { port.disconnect() }
            default: break
            }
        }
        port.disconnectHandler = { [weak self, weak port] _ in
            self?.pushPorts[id]?.removeAll { $0 === port }
            if let port { UserScriptWorld.stopped(port, for: id) }
        }
    }

    /// a Notification Center response: true when the notification was an
    /// extension's, whose open pages then hear about it
    func notificationResponded(_ identifier: String, clicked: Bool) -> Bool {
        guard identifier.hasPrefix(Self.notificationPrefix) else { return false }
        let parts = identifier.dropFirst(Self.notificationPrefix.count)
            .split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return true }
        liveNotifications[parts[0]]?.remove(parts[1])
        let event: [String: Any] = [
            "event": clicked ? "notifications.clicked" : "notifications.closed", "id": parts[1],
        ]
        for port in pushPorts[parts[0]] ?? [] where !port.isDisconnected {
            port.sendMessage(event, completionHandler: nil)
        }
        return true
    }

    // MARK: - Lifecycle

    func writesRules(_ context: WKWebExtensionContext) -> Bool {
        let id = Self.key(of: context)
        return rulesWriting[id] ?? 0 > 0 || holds(context)
    }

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

    /// asks each of `contexts` whose background holds rule writes back to land them now; false once none holds any
    func landHeld(_ contexts: [WKWebExtensionContext]) -> Bool {
        let holding = contexts.filter(holds)
        for port in holding.flatMap({ pushPorts[Self.key(of: $0)] ?? [] }) where !port.isDisconnected {
            port.sendMessage(["event": "rules.land"], completionHandler: nil)
        }
        return !holding.isEmpty
    }

    /// a tab `context` opens, loads or reloads waits for the rule writes its background holds, asked to land them now,
    /// since the extension was told they were stored; true when it waited
    @discardableResult
    func landHeld(before context: WKWebExtensionContext) async -> Bool {
        var waited = false
        for _ in 0..<100 where landHeld([context]) {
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

    /// the extension stopped running: its offscreen page, panel and ports go too
    func tearDown(_ context: WKWebExtensionContext) {
        let id = Self.key(of: context)
        offscreenDocuments.removeValue(forKey: id)?.close()
        closeSidePanel(for: id)
        pushPorts[id] = nil
        liveSessionRules[id] = nil
        rulesWriting[id] = nil
        rulesTurns[id] = nil
        rulesHeld[id] = nil
        UserScriptWorld.stop(id)
        if let profile = context.webExtensionController.flatMap(WebExtensionRuntime.profile(of:)) {
            ExtensionProxyBridge.shared.release(owner: context.uniqueIdentifier, in: profile)
        }
    }

    // MARK: - Side panel

    /// an uninstalled extension's panel settings go with it
    func forgetPanelSettings(of id: String) {
        guard panelSettings.removeValue(forKey: id) != nil,
            let data = try? JSONEncoder().encode(panelSettings)
        else { return }
        UserDefaults.standard.set(data, forKey: Self.panelSettingsKey)
    }

    /// an action click for an extension that set `openPanelOnActionClick` and has
    /// no popup toggles its panel; false leaves the click to WebKit
    func handleActionClick(for context: WKWebExtensionContext, presentsPopup: Bool) -> Bool {
        guard !presentsPopup, panelSettings[context.uniqueIdentifier]?.openOnActionClick == true
        else { return false }
        if sidePanels[Self.key(of: context)] != nil {
            closeSidePanel(for: Self.key(of: context))
            return true
        }
        return openSidePanel(for: context, path: nil)
    }

    /// the panel is a child window along the browser window's trailing edge,
    /// so it moves with the window it belongs to
    private func openSidePanel(for context: WKWebExtensionContext, path: String?) -> Bool {
        let id = Self.key(of: context)
        let settings = panelSettings[context.uniqueIdentifier] ?? PanelSettings()
        guard settings.enabled,
            let path = path ?? settings.path ?? Self.defaultPanelPath(of: context),
            let url = URL(string: path, relativeTo: context.baseURL)?.absoluteURL,
            Self.isResource(url, of: context)
        else { return false }
        if let panel = sidePanels[id], let webView = panel.contentView as? WKWebView {
            if webView.url != url { webView.load(URLRequest(url: url)) }
            panel.makeKeyAndOrderFront(nil)
            return true
        }
        // never the key window: from a popup's button that is the popover's own
        guard let configuration = context.pageConfiguration,
            let parent = BrowserWindows.shared.browserScope.flatMap(BrowserWindows.shared.window(of:))
                ?? NSApp.mainWindow.flatMap({ Lobby.isLobby($0) ? nil : $0 })
        else { return false }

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
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let panel else { return }
                if let self, self.sidePanels[id] === panel {
                    self.sidePanels[id] = nil
                    if let observer = self.sidePanelObservers.removeValue(forKey: id) {
                        NotificationCenter.default.removeObserver(observer)
                    }
                }
                Self.closeSidePanel(panel, closeWindow: false)
            }
        }
        sidePanels[id] = panel
        webView.load(URLRequest(url: url))
        panel.makeKeyAndOrderFront(nil)
        return true
    }

    private func closeSidePanel(for id: String) {
        if let observer = sidePanelObservers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(observer)
        }
        if let panel = sidePanels.removeValue(forKey: id) {
            Self.closeSidePanel(panel)
        }
    }

    private static func closeSidePanel(_ panel: NSPanel, closeWindow: Bool = true) {
        panel.parent?.removeChildWindow(panel)
        if let webView = panel.contentView as? WKWebView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.removeFromSuperview()
            let closeSelector = Selector(("_close"))
            if webView.responds(to: closeSelector) {
                webView.perform(closeSelector)
            }
        }
        panel.contentView = nil
        if closeWindow {
            panel.close()
        }
    }

    private static func defaultPanelPath(of context: WKWebExtensionContext) -> String? {
        (context.webExtension.manifest["side_panel"] as? [String: Any])?["default_path"] as? String
    }

    private static func isResource(_ url: URL, of context: WKWebExtensionContext) -> Bool {
        url.scheme == context.baseURL.scheme && url.host() == context.baseURL.host()
    }

    // MARK: - Downloads

    /// a web URL downloads through a tab of the extension's profile, the current one first, so it
    /// shows in Downloads with that profile's cookies; page-local bytes are written straight to disk,
    /// quarantined
    private func download(_ message: [String: Any], for context: WKWebExtensionContext) async -> [String: Any] {
        let name = (message["filename"] as? String)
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
                DownloadManager.shared.register(download, filename: name)
            }
            return ["ok": true]
        }
        guard let data = Data(base64Encoded: encoded) else { return ["error": "Download failed."] }
        let destination: URL
        if message["saveAs"] as? Bool == true {
            #if ARTEMIS_LAB
                if ExtensionLab.isRequested { return ["error": "Download canceled."] }
            #endif
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = name ?? "download"
            guard panel.runModal() == .OK, let url = panel.url else {
                return ["error": "Download canceled."]
            }
            destination = url
        } else {
            destination = DownloadItem.uniqueURL(for: DownloadManager.defaultFolder.appendingPathComponent(name ?? "download"))
        }
        guard (try? data.write(to: destination)) != nil else { return ["error": "Download failed."] }
        DownloadItem.quarantine(destination, from: nil)
        return ["ok": true]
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

    private func finish(_ redirect: URL?) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: redirect)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
        let closeSelector = Selector(("_close"))
        if webView.responds(to: closeSelector) {
            webView.perform(closeSelector)
        }
        let currentWindow = window
        window = nil
        currentWindow?.delegate = nil
        currentWindow?.contentView = nil
        currentWindow?.close()
    }
}
