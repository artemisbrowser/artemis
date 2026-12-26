// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// pages loading without the proxy an extension asked for: they load, and the sidebar names the extension and says why
    static func testProxyNotice(manager: TabManager) async {
        let bridge = ExtensionProxyBridge.shared, extensions = ExtensionManager.shared, notice = ProxyNotice.shared
        let profile = manager.currentProfile.id
        let state = AppStorageLocation.file(profile == Profile.defaultID ? "proxy-state.json" : "proxy-state-\(profile.uuidString).json")
        let backup = state.appendingPathExtension("bak")
        let root = FileManager.default.temporaryDirectory.appending(path: "proxynotice-\(UUID().uuidString)")
        let long = "Harbour VPN, the Fast and Private Way Across Every Border"
        func install(_ name: String, permissions: String = #"["proxy","storage"]"#) async -> InstalledExtension? {
            let folder = root.appending(path: name)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(#"{"manifest_version":3,"name":"\#(name)","version":"1.0","permissions":\#(permissions)}"#.utf8)
                .write(to: folder.appending(path: "manifest.json"))
            let ext = try? await extensions.installFromDisk(folder)
            ext.map { extensions.setEnabled($0, true, in: profile) }
            return ext
        }
        let wasOn = extensions.isMasterEnabled
        extensions.isMasterEnabled = true
        bridge.releaseAll()
        guard let content = BrowserWindows.shared.window(of: manager)?.contentView, let vpn = await install("Harbour VPN"),
            let server = LiveLoopback(reply: { _, _ in
                Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 21\r\nConnection: close\r\n\r\n<title>Direct</title>".utf8)
            })
        else { return record("proxy notice: a window, an extension and a server", false) }
        var extras: [InstalledExtension] = []
        let enhanced = Selector(("accessibilitySetEnhancedUserInterfaceAttribute:"))
        NSApp.perform(enhanced, with: NSNumber(value: true))
        defer {
            NSApp.perform(enhanced, with: NSNumber(value: false))
            bridge.releaseAll()
            for ext in extras + [vpn] where extensions.installed.contains(where: { $0.id == ext.id }) { extensions.remove(ext) }
            extensions.isMasterEnabled = wasOn
            server.close()
            try? FileManager.default.removeItem(at: root)
        }
        func now(incognito: Bool = false) -> (name: String?, detail: String)? { notice.notice(in: profile, incognito: incognito) }
        /// as the next launch reads it
        func relaunch() {
            bridge.forgetForTesting(in: profile)
            notice.reasons[profile] = nil
            bridge.restorePersisted()
        }
        func set(_ value: [String: Any], from ext: InstalledExtension) async {
            _ = await bridge.handle(["artemisCompat": "setting.set", "name": "proxy", "value": value], from: ext.id, in: profile)
        }
        func servers(_ scheme: String) -> [String: Any] {
            ["mode": "fixed_servers", "rules": ["singleProxy": ["scheme": scheme, "host": "vpn.selftest.example", "port": 443]]]
        }
        func spoken() -> (label: String, value: String)? {
            func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
            func find(_ e: NSObject, _ depth: Int) -> (String, String)? {
                let label = ["accessibilityLabel", "accessibilityTitle"].lazy.compactMap { ax(e, $0) as? String }.first { $0.hasSuffix(" Isn’t Working") }
                if let label, let value = ax(e, "accessibilityValue") as? String { return (label, value) }
                return depth > 60 ? nil : (ax(e, "accessibilityChildren") as? [Any] ?? []).lazy.compactMap { ($0 as? NSObject).flatMap { find($0, depth + 1) } }.first
            }
            return find(content, 0)
        }

        // no backup either, so nothing can bring the settings back
        try? FileManager.default.removeItem(at: backup)
        try? Data("not json".utf8).write(to: state)
        relaunch()
        let first = now()
        relaunch()
        let unread = "Artemis couldn’t read Harbour VPN’s settings, so pages load without it. Connect again in the extension."
        record(
            "proxy notice: settings that can't be read name the extension, at this launch and the next",
            first?.name == "Harbour VPN" && first?.detail == unread && now()?.name == "Harbour VPN" && now()?.detail == unread,
            "\(String(describing: first)) \(String(describing: now()))")

        let tab = manager.newTab(url: URL(string: "http://localhost:\(server.port)/")!, select: true)
        await settle(.seconds(20)) { tab.title == "Direct" }
        record(
            "proxy notice: pages load meanwhile, with no proxy", tab.title == "Direct" && bridge.activeProxy(in: profile) == nil, tab.title)

        manager.isSidebarCollapsed = false
        await settle(.seconds(5)) { spoken() != nil }
        let atFoot = spoken()
        manager.isSidebarCollapsed = true
        await settle(.seconds(5)) { spoken() != nil }
        let overPage = spoken()
        manager.isSidebarCollapsed = false
        if NSApp.responds(to: enhanced) {
            record(
                "proxy notice: VoiceOver reads the pill and why, with the sidebar shown or hidden",
                [atFoot, overPage].allSatisfy { $0?.label == "Harbour VPN Isn’t Working" && $0?.value == unread },
                "\(String(describing: atFoot)) \(String(describing: overPage))")
        } else {
            note("proxy notice: VoiceOver record skipped, AppKit lacks the enhanced-UI switch")
        }
        manager.close(tab)

        let incognito = (now(incognito: true) == nil, { vpn.allowsIncognito = true; return now(incognito: true)?.name }())
        vpn.allowsIncognito = false
        record(
            "proxy notice: an incognito window shows it only for an extension allowed there", incognito.0 && incognito.1 == "Harbour VPN", "\(incognito)")

        if let other = await install(long) {
            extras.append(other)
            let shared = now()
            extensions.setEnabled(other, false, in: profile)
            let alone = now()?.name
            extensions.setEnabled(vpn, false, in: profile)
            let none = now() == nil
            extensions.setEnabled(vpn, true, in: profile)
            record(
                "proxy notice: with two that could own the settings it names neither, with one on it names that, with none on it is gone",
                shared != nil && shared?.name == nil && shared?.detail.contains("an extension’s proxy settings") == true && alone == "Harbour VPN" && none,
                "\(String(describing: shared)) \(alone ?? "nil") \(none)")
        } else {
            record("proxy notice: a second extension installs", false)
        }
        extensions.isMasterEnabled = false
        let off = now() == nil
        extensions.isMasterEnabled = true
        record("proxy notice: with extensions switched off there is none", off)

        await set(["mode": "pac_script", "pacScript": ["data": "function FindProxyForURL() { return 'DIRECT' }"]], from: vpn)
        let script = now()
        await set(servers("https"), from: vpn)
        let working = now() == nil && bridge.activeProxy(in: profile)?.host == "vpn.selftest.example"
        await set(servers("quic"), from: vpn)
        let scheme = now()
        relaunch()
        let again = now()
        let unusable = "Artemis can’t use the settings Harbour VPN chose, so pages load without it. Try another server or mode in the extension."
        record(
            "proxy notice: a script or a proxy type Artemis can't use names its extension, after a relaunch too",
            [script, scheme, again].allSatisfy { $0?.name == "Harbour VPN" && $0?.detail == unusable } && bridge.activeProxy(in: profile) == nil,
            "\([script, scheme, again].map { String(describing: $0) })")
        await set(["mode": "direct"], from: vpn)
        record("proxy notice: a proxy that works, or a disconnect, ends it", working && now() == nil, "working \(working)")

        // the proxy permission allowed since the install, then taken back with Reset
        if let later = await install("Tide VPN", permissions: #"["storage"],"optional_permissions":["proxy"]"#) {
            let elsewhere = UUID(uuidString: "5E1F7E57-0000-4000-8000-00000000BEEF")!
            /// Reset in Settings: the proxy in use after it, here and in the other profile, and the notice
            func reset() -> [String] {
                later.extraPermissions = ["proxy"]
                extensions.resetExtraAccess(later)
                return [bridge.activeProxy(in: profile)?.host ?? "direct", bridge.activeProxy(in: elsewhere)?.host ?? "direct", now()?.name ?? "no notice"]
            }
            later.extraPermissions = ["proxy"]
            await set(servers("quic"), from: later)
            let blamed = now()?.name
            let unblamed = reset()
            await set(servers("https"), from: later)
            _ = await bridge.handle(
                ["artemisCompat": "setting.set", "name": "proxy", "value": servers("https")], from: vpn.id, in: elsewhere)
            let on = bridge.activeProxy(in: profile)?.host
            // a profile not opened since launch: a saved proxy, and no instance of the extension
            let unopened = UUID(uuidString: "5E1F7E57-0000-4000-8000-00000000CAFE")!
            _ = await bridge.handle(
                ["artemisCompat": "setting.set", "name": "proxy", "value": servers("https")], from: later.id, in: unopened)
            let saved = bridge.activeProxy(in: unopened)?.host
            let ended = reset(), direct = ProfileStore.dataStore(for: profile).proxyConfigurations.isEmpty
            let opened = bridge.activeProxy(in: unopened)?.host ?? "direct"
            record(
                "proxy notice: it ends in a profile not opened since launch too", saved == "vpn.selftest.example" && opened == "direct",
                "saved \(saved ?? "none"), then \(opened)")
            bridge.release(owner: later.id, in: unopened)
            relaunch()
            let relaunched = bridge.activeProxy(in: profile)?.host ?? "direct"
            record(
                "proxy notice: taking the proxy permission back ends that extension's proxy and notice, after a relaunch too",
                blamed == "Tide VPN" && unblamed[2] == "no notice" && on == "vpn.selftest.example"
                    && ended == ["direct", "vpn.selftest.example", "no notice"] && direct && relaunched == "direct",
                "blamed \(blamed ?? "nobody"), then \(unblamed); on \(on ?? "direct"), then \(ended), relaunched \(relaunched)")
            await set(servers("https"), from: vpn)
            let others = reset()
            record(
                "proxy notice: it leaves a proxy another extension set, in this profile and in another",
                others == ["vpn.selftest.example", "vpn.selftest.example", "no notice"], "\(others)")
            vpn.extraPermissions = ["proxy"]
            extensions.resetExtraAccess(vpn)
            let required = bridge.activeProxy(in: profile)?.host
            record(
                "proxy notice: Reset leaves the proxy of an extension that requires the permission", required == "vpn.selftest.example",
                required ?? "direct")
            for place in [profile, elsewhere] { bridge.release(owner: vpn.id, in: place) }
            extensions.remove(later)
        } else {
            record("proxy notice: an extension to take the permission back from installs", false)
        }

        // the second save makes the first the backup
        await set(servers("https"), from: vpn)
        await set(servers("socks5"), from: vpn)
        try? Data("not json".utf8).write(to: state)
        relaunch()
        record(
            "proxy notice: damaged settings with a good backup bring the proxy back, with no notice",
            now() == nil && bridge.activeProxy(in: profile)?.host == "vpn.selftest.example", "\(String(describing: now()))")

        bridge.releaseAll()
        try? Data("not json".utf8).write(to: state)
        relaunch()
        let before = now()?.name == "Harbour VPN"
        if let reader = await install("Reading List", permissions: #"["storage"]"#) {
            extensions.remove(reader)
            let plain = now()?.name
            for ext in extras { extensions.remove(ext) }
            let proxying = now()?.name
            relaunch()
            record(
                "proxy notice: removing a different extension, one that could set a proxy too, leaves it up",
                before && !extras.isEmpty && [plain, proxying, now()?.name].allSatisfy { $0 == "Harbour VPN" },
                "before \(before) \(plain ?? "nil") \(proxying ?? "nil") \(String(describing: now()))")
            extras = []
        } else {
            record("proxy notice: an extension without a proxy installs", false)
        }
        for ext in extras + [vpn] { extensions.remove(ext) }
        if let next = await install("Lantern Proxy") {
            extras = [next]
            let here = now() == nil
            relaunch()
            record(
                "proxy notice: once every extension that could own unreadable settings is removed, a new one isn't blamed for them",
                before && here && now() == nil, "before \(before) here \(here) \(String(describing: now()))")
        } else {
            record("proxy notice: a later extension installs", false)
        }
    }

    /// an extension's proxy ends and the one it had displaced returns: in that profile, with its login, never by way of a
    /// direct connection
    static func testProxyReturns(manager: TabManager) async {
        let bridge = ExtensionProxyBridge.shared, extensions = ExtensionManager.shared
        let profile = manager.currentProfile.id
        let elsewhere = UUID(uuidString: "5E1F7E57-0000-4000-8000-00000000BEEF")!
        let root = FileManager.default.temporaryDirectory.appending(path: "proxyreturns-\(UUID().uuidString)")
        let required = #"["proxy","storage"]"#, optional = #"["storage"],"optional_permissions":["proxy"]"#, none = #"["storage"]"#
        func package(_ name: String, version: String = "1.0", permissions: String) -> URL {
            let folder = root.appending(path: name + version)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(#"{"manifest_version":3,"name":"\#(name)","version":"\#(version)","permissions":\#(permissions)}"#.utf8)
                .write(to: folder.appending(path: "manifest.json"))
            return folder
        }
        func stage(_ permissions: String, for ext: InstalledExtension) async -> Bool {
            guard let next = try? await ExtensionInstaller.install(from: package(ext.name, version: "2.0", permissions: permissions))
            else { return false }
            return (try? ExtensionInstaller.stage(next, for: ext.id)) != nil
        }
        /// `ext` updated in place, `meanwhile` running with the old version unloaded and the new one not loaded yet
        func update(
            _ ext: InstalledExtension, to permissions: String, meanwhile: @escaping () -> Void = {}
        ) async -> InstalledExtension? {
            extensions.updateHoldForTesting = { meanwhile() }
            defer { extensions.updateHoldForTesting = nil }
            guard await stage(permissions, for: ext), await extensions.update(ext) == .updated else { return nil }
            return extensions.installed.first { $0.id == ext.id }
        }
        let wasOn = extensions.isMasterEnabled
        extensions.isMasterEnabled = true
        bridge.releaseAll()
        var extras: [InstalledExtension] = []
        defer {
            bridge.releaseAll()
            for ext in extensions.installed where extras.contains(where: { $0.id == ext.id }) { extensions.remove(ext) }
            extensions.isMasterEnabled = wasOn
            try? FileManager.default.removeItem(at: root)
        }
        for name in ["Harbour VPN", "Tide VPN", "Lantern Proxy", "Quay Proxy"] {
            guard let ext = try? await extensions.installFromDisk(package(name, permissions: name == "Tide VPN" ? optional : required))
            else { return record("proxy returns: four extensions install", false, name) }
            extensions.setEnabled(ext, true, in: profile)
            extras.append(ext)
        }
        var harbour = extras[0]
        let (tide, lantern, quay) = (extras[1], extras[2], extras[3])
        tide.extraPermissions = ["proxy"]

        func host(_ ext: InstalledExtension) -> String { "\(ext.name.prefix(4).lowercased()).selftest.example" }
        func inUse(in place: UUID? = nil, isPrivate: Bool = false) -> String {
            bridge.activeProxy(in: place ?? profile, isPrivate: isPrivate)?.host ?? "direct"
        }
        func server(of ext: InstalledExtension, scheme: String = "https") -> [String: Any] {
            ["mode": "fixed_servers", "rules": ["singleProxy": ["scheme": scheme, "host": host(ext), "port": 443]]]
        }
        func set(_ value: [String: Any], for ext: InstalledExtension, in place: UUID? = nil) async {
            _ = await bridge.handle(["artemisCompat": "setting.set", "name": "proxy", "value": value], from: ext.id, in: place ?? profile)
        }
        /// whether the login was taken
        @discardableResult func logIn(_ ext: InstalledExtension, in place: UUID? = nil) async -> Bool {
            await bridge.handle(
                ["artemisCompat": "proxy.credentials", "username": ext.name, "password": "pass"], from: ext.id, in: place ?? profile
            )["ok"] as? Bool == true
        }
        func connect(_ ext: InstalledExtension, scheme: String = "https", in place: UUID? = nil) async {
            await set(server(of: ext, scheme: scheme), for: ext, in: place)
            await logIn(ext, in: place)
        }
        /// who the login given to `ext`'s server belongs to
        func login(to ext: InstalledExtension) -> String {
            let server = URLProtectionSpace(
                proxyHost: host(ext), port: 443, type: NSURLProtectionSpaceHTTPSProxy, realm: nil,
                authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
            return bridge.proxyChallengeAnswer(server, in: profile)?.credential?.user ?? "none"
        }
        func control(_ ext: InstalledExtension) async -> String {
            await bridge.handle(["artemisCompat": "setting.get", "name": "proxy"], from: ext.id, in: profile)["levelOfControl"] as? String ?? ""
        }
        /// as the next launch reads it
        func relaunch() {
            for place in [profile, elsewhere] {
                bridge.forgetForTesting(in: place)
                ProxyNotice.shared.reasons[place] = nil
            }
            bridge.restorePersisted()
        }
        /// Harbour connects, `other` takes over, and `end` ends it: whether Harbour's proxy and login are back, at once
        /// and with no direct moment, and there after a relaunch
        func returns(from other: InstalledExtension, _ end: () async -> Void) async -> (Bool, String) {
            bridge.releaseAll()
            await connect(harbour)
            await connect(other)
            let taken = inUse()
            bridge.wentDirect = []
            await end()
            let back = inUse(), direct = bridge.wentDirect.contains(profile), user = login(to: harbour), level = await control(harbour)
            let stored = ProfileStore.dataStore(for: profile).proxyConfigurations.count
            relaunch()
            return (
                taken == host(other) && back == host(harbour) && !direct && user == harbour.name && stored == 1
                    && level == "controlled_by_this_extension" && inUse() == host(harbour),
                "taken \(taken), back \(back), direct meanwhile \(direct), login \(user), \(level), relaunched \(inUse())"
            )
        }

        let reset = await returns(from: tide) { extensions.resetExtraAccess(tide) }
        record("proxy returns: taking the proxy permission back brings the earlier extension's proxy back", reset.0, reset.1)
        let off = await returns(from: lantern) { extensions.setEnabled(lantern, false, in: profile) }
        extensions.setEnabled(lantern, true, in: profile)
        record("proxy returns: switching the extension off does too", off.0, off.1)
        let removed = await returns(from: quay) { extensions.remove(quay) }
        record("proxy returns: and so does removing it", removed.0, removed.1)
        let cleared = await returns(from: lantern) {
            _ = await bridge.handle(["artemisCompat": "setting.clear", "name": "proxy"], from: lantern.id, in: profile)
            bridge.finishPendingClearForTesting(in: profile)
        }
        record("proxy returns: and so does the extension clearing its own setting", cleared.0, cleared.1)

        // direct and system are settings of their own, in force until their extension clears them
        for mode in ["direct", "system"] {
            bridge.releaseAll()
            await connect(harbour)
            await connect(lantern)
            _ = await bridge.handle(
                ["artemisCompat": "setting.set", "name": "proxy", "value": ["mode": mode]], from: lantern.id, in: profile)
            let chosen = [inUse(), await control(lantern)]
            relaunch()
            let relaunched = [inUse(), await control(lantern)]
            _ = await bridge.handle(["artemisCompat": "setting.clear", "name": "proxy"], from: lantern.id, in: profile)
            record(
                "proxy returns: an extension that chooses \(mode) keeps it, after a relaunch too, until it clears it",
                chosen == ["direct", "controlled_by_this_extension"] && relaunched == chosen && inUse() == host(harbour),
                "\(chosen), relaunched \(relaunched), cleared \(inUse())")
        }

        // three deep: the one displaced last returns first
        bridge.releaseAll()
        tide.extraPermissions = ["proxy"]
        for ext in [harbour, tide, lantern] { await connect(ext) }
        extensions.setEnabled(lantern, false, in: profile)
        let second = inUse()
        extensions.resetExtraAccess(tide)
        record(
            "proxy returns: with two earlier ones, the later of them comes back first",
            second == host(tide) && inUse() == host(harbour), "\(second), then \(inUse())")

        // an earlier extension that may no longer hold the proxy is passed over
        var passed: [String] = []
        for end in [{ extensions.setEnabled(harbour, false, in: profile) }, { extensions.setEnabled(harbour, true, in: profile) }] {
            bridge.releaseAll()
            extensions.setEnabled(lantern, true, in: profile)
            await connect(harbour)
            await connect(lantern)
            end()
            extensions.setEnabled(lantern, false, in: profile)
            passed.append(inUse())
        }
        extensions.setEnabled(lantern, true, in: profile)
        bridge.releaseAll()
        tide.extraPermissions = ["proxy"]
        await connect(tide)
        await connect(lantern)
        extensions.resetExtraAccess(tide)
        tide.extraPermissions = ["proxy"]
        extensions.setEnabled(lantern, false, in: profile)
        passed.append(inUse())
        extensions.setEnabled(lantern, true, in: profile)
        record(
            "proxy returns: only to an extension still on there, and not once its permission was taken back",
            passed == ["direct", host(harbour), "direct"], "\(passed)")

        // an update unloads the extension and loads it again
        var updates: [String] = []
        for waits in [true, false] {
            bridge.releaseAll()
            if waits { await connect(lantern) }
            await connect(harbour)
            bridge.wentDirect = []
            var meanwhile = "not updated"
            harbour = await update(harbour, to: required) { meanwhile = inUse() } ?? harbour
            updates.append("\(meanwhile), \(inUse()), login \(login(to: harbour)), direct \(bridge.wentDirect.contains(profile))")
        }
        let stays = "\(host(harbour)), \(host(harbour)), login \(harbour.name), direct false"
        record(
            "proxy returns: an update leaves the proxy of the extension in control on throughout, whether or not another waits",
            updates == [stays, stays], "\(updates)")

        bridge.releaseAll()
        await connect(lantern)
        await connect(harbour)
        harbour = await update(harbour, to: required) { extensions.setEnabled(harbour, false, in: profile) } ?? harbour
        let switchedOff = inUse()
        extensions.setEnabled(harbour, true, in: profile)
        record(
            "proxy returns: one switched off in the middle of its update gives way at once", switchedOff == host(lantern), switchedOff)

        bridge.releaseAll()
        tide.extraPermissions = ["proxy"]
        await connect(harbour)
        await connect(tide)
        let dropped = await update(tide, to: none)
        record(
            "proxy returns: an update that drops the permission ends that extension's proxy", dropped != nil && inUse() == host(harbour),
            inUse())

        // one that disconnected by itself while another was in control, and one updated then
        bridge.releaseAll()
        await connect(harbour)
        await connect(lantern)
        harbour = await update(harbour, to: required) ?? harbour
        extensions.setEnabled(lantern, false, in: profile)
        let updated = inUse()
        extensions.setEnabled(lantern, true, in: profile)
        await connect(lantern)
        _ = await bridge.handle(["artemisCompat": "setting.clear", "name": "proxy"], from: harbour.id, in: profile)
        let kept = inUse()
        extensions.setEnabled(lantern, false, in: profile)
        record(
            "proxy returns: to one updated meanwhile, but not to one that disconnected meanwhile",
            updated == host(harbour) && kept == host(lantern) && inUse() == "direct", "updated \(updated), kept \(kept), then \(inUse())")
        extensions.setEnabled(lantern, true, in: profile)

        bridge.releaseAll()
        for place in [profile, elsewhere] {
            await connect(harbour, in: place)
            await connect(lantern, in: place)
        }
        extensions.setEnabled(lantern, false, in: profile)
        let apart = [inUse(), inUse(in: elsewhere)]
        relaunch()
        let apartAfter = [inUse(), inUse(in: elsewhere)]
        record(
            "proxy returns: only in the profile where it ended, after a relaunch too",
            apart == [host(harbour), host(lantern)] && apartAfter == apart, "\(apart), relaunched \(apartAfter)")
        extensions.setEnabled(lantern, true, in: profile)

        bridge.releaseAll()
        lantern.allowsIncognito = true
        await connect(harbour)
        await connect(lantern)
        let open = inUse(isPrivate: true)
        extensions.setEnabled(lantern, false, in: profile)
        record(
            "proxy returns: it reaches incognito pages only if its own extension is allowed there",
            open == host(lantern) && inUse() == host(harbour) && inUse(isPrivate: true) == "direct",
            "incognito \(open), then \(inUse(isPrivate: true)) with \(inUse())")
        lantern.allowsIncognito = false
        extensions.setEnabled(lantern, true, in: profile)

        bridge.releaseAll()
        func blamed() -> String { ProxyNotice.shared.notice(in: profile, incognito: false)?.name ?? "nobody" }
        await connect(harbour, scheme: "quic")
        await connect(lantern)
        let working = blamed()
        extensions.setEnabled(lantern, false, in: profile)
        let named = blamed()
        relaunch()
        record(
            "proxy returns: when the one that returns can't be used, the notice names its extension, after a relaunch too",
            working == "nobody" && [named, blamed()] == ["Harbour VPN", "Harbour VPN"], "\(working), then \(named), relaunched \(blamed())")
        extensions.setEnabled(lantern, true, in: profile)

        // its login arrives once another extension is in control
        bridge.releaseAll()
        await set(server(of: harbour), for: harbour)
        await connect(lantern)
        let late = await logIn(harbour), stranger = await logIn(quay)
        relaunch()
        extensions.setEnabled(lantern, false, in: profile)
        record(
            "proxy returns: with the login its extension gave while another was in control", late && !stranger && login(to: harbour) == harbour.name,
            "taken \(late), a stranger's \(stranger), login \(login(to: harbour))")
        extensions.setEnabled(lantern, true, in: profile)

        await testPagesFollowProxy(manager: manager, from: harbour) { on in
            extensions.setEnabled(lantern, on, in: profile)
            if on { await connect(lantern) }
        }
        extensions.setEnabled(lantern, true, in: profile)

        // the version waiting for the next launch no longer sets a proxy
        bridge.releaseAll()
        await connect(harbour)
        await connect(lantern)
        let waiting = await stage(none, for: lantern)
        await extensions.relaunchForTesting(lantern.id)
        record(
            "proxy returns: a version without the permission, put in place at launch, leaves the proxy to the one before it",
            waiting && inUse() == host(harbour), inUse())
    }

    /// open pages load again once `other`'s proxy is off, through a proxy of `ext` that needs no login and directly alike
    private static func testPagesFollowProxy(
        manager: TabManager, from ext: InstalledExtension, other: (_ on: Bool) async -> Void
    ) async {
        let page = "<!doctype html><title>open</title>"
        guard let server = LiveLoopback(reply: { _, _ in
            Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)".utf8)
        }) else { return record("proxy returns: a server", false) }
        defer { server.close() }
        let bridge = ExtensionProxyBridge.shared, profile = manager.currentProfile.id
        let open: [String: Any] = [
            "mode": "fixed_servers", "rules": ["singleProxy": ["scheme": "http", "host": "127.0.0.1", "port": Int(server.port)]],
        ]
        func asked() -> Int { server.heads.count + server.tunnelHeads.count }
        var loads: [[Int]] = []
        for (value, address) in [(open, "http://open.selftest.example/"), (["mode": "direct"], "http://127.0.0.1:\(server.port)/")] {
            bridge.releaseAll()
            _ = await bridge.handle(["artemisCompat": "setting.set", "name": "proxy", "value": value], from: ext.id, in: profile)
            let tab = manager.newTab(url: URL(string: address)!, select: false, in: manager.currentSpace, opensBar: false)
            await settle(.seconds(10)) { tab.webView.title == "open" && !tab.isLoading }
            let first = asked()
            await other(true)
            // the page's own load through the other proxy, which leads nowhere
            try? await Task.sleep(for: .seconds(1))
            await settle(.seconds(10)) { !tab.isLoading }
            let before = asked()
            await other(false)
            await settle(.seconds(10)) { asked() > before }
            loads.append([first, before, asked()])
            manager.close(tab)
        }
        record(
            "proxy returns: open pages load again, through a proxy that needs no login and directly alike",
            loads.allSatisfy { $0[0] > 0 && $0[2] > $0[1] }, "requests after the first load, the takeover and the return: \(loads)")
    }
}
#endif
