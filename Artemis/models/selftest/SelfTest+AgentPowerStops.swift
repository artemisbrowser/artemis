// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// the slider of stops and the switch per part behind it
    static func testAgentPowers(manager: TabManager) async {
        let bridge = AgentBridge.shared, defaults = UserDefaults.standard
        let enabled = bridge.isEnabled, approved = bridge.approved, allowed = bridge.allowedSpaceIDs, kept = bridge.powers
        let previous = manager.selectedTabID
        guard let served = serveLoopback("<html><body><button>Go</button></body></html>") else { return record("agent powers: the page is served", false) }
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(manager.currentSpace.id)
        bridge.isEnabled = true
        bridge.powers = [:]
        let fd = agentConnect(task: nil)
        defer {
            fd.map { _ = close($0) }
            shutdown(served.socket, SHUT_RDWR)
            close(served.socket)
            manager.close(tab)
            manager.selectedTabID = previous
            bridge.isEnabled = enabled
            bridge.approved = approved
            bridge.allowedSpaceIDs = allowed
            bridge.powers = kept
        }
        await tab.settle()
        guard let fd, let profile = tab.profileID else { return record("agent powers: an outside client attaches", false) }
        let id = tab.id.uuidString
        /// tool names, and the power-gated arguments shown beyond what the leftmost stop shows
        var base: [String: Set<String>] = [:]
        func listed() async -> (tools: Set<String>, arguments: Set<String>) {
            let tools = ((await shim("tools/list"))?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
            let schemas = Dictionary(tools.map { tool in
                (tool["name"] as? String ?? "", Set(((tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any] ?? [:]).keys))
            }) { a, _ in a }
            if base.isEmpty { base = schemas }
            let gated = schemas.flatMap { $0.value.subtracting(base[$0.key] ?? []) }.filter { AgentPower.arguments[$0] != nil }
            return (Set(schemas.keys), Set(gated))
        }
        let leftmost = await listed()

        var wrong: [String] = []
        for (stop, powers) in AgentPower.stops.enumerated() {
            bridge.powers = [profile: powers]
            let shown = await listed()
            let tools = Set(AgentPower.tools.filter { powers.contains($0.value) }.keys)
            let arguments = Set(AgentPower.arguments.filter { powers.contains($0.value) }.keys)
            if shown.tools != leftmost.tools.union(tools) || shown.arguments != arguments {
                wrong.append("\(stop): \(shown.tools.symmetricDifference(leftmost.tools.union(tools)).sorted()) \(shown.arguments.symmetricDifference(arguments).sorted())")
            }
        }
        record(
            "agent powers: each slider stop lists exactly its tools and arguments, the leftmost none beyond stable's",
            !leftmost.tools.isEmpty && leftmost.tools.isDisjoint(with: AgentBridge.advancedTools) && leftmost.arguments.isEmpty && wrong.isEmpty
                && AgentPower.stops[0].isEmpty && zip(AgentPower.stops, AgentPower.stops.dropFirst()).allSatisfy { $0.isStrictSubset(of: $1) },
            "\(wrong)")

        var leaks: [String] = []
        let calls: [AgentPower: [(String, [String: Any])]] = [
            .frames: [("take_snapshot", ["frames": true])], .logs: [("console_messages", [:]), ("network_requests", [:])],
            .markup: [("page_content", [:]), ("locate", ["selector": "button"]), ("wait_for", ["selector": "button"])],
            .captures: [("pdf", [:]), ("annotated_screenshot", [:])], .viewport: [("set_viewport", ["width": 400, "height": 700])],
            .native: [("click", ["uid": "e1", "mode": "native"])], .dialogs: [("handle_dialog", ["accept": true])],
            .downloads: [("list_downloads", [:]), ("screenshot", ["save": "x.png"])], .repl: [("repl", ["code": "1"])], .files: [("upload_files", ["uid": "e1", "files": ["x"]])],
            .cookies: [("list_cookies", [:]), ("get_cookies", [:])], .anySite: [("get_cookies", ["site": "example.com"])],
        ]
        for power in AgentPower.allCases {
            let without = Set(AgentPower.allCases).subtracting([power])
            bridge.powers = [profile: without.filter { $0.needs.map(without.contains) ?? true }]
            let shown = await listed()
            let tools = AgentPower.tools.filter { $0.value == power }.keys, arguments = AgentPower.arguments.filter { $0.value == power }.keys
            if !shown.tools.isDisjoint(with: tools) || !shown.arguments.isDisjoint(with: arguments) { leaks.append("\(power) listed") }
            for (name, extra) in calls[power] ?? []
            where !(await agentCall(fd, name, ["tab": id].merging(extra) { a, _ in a })).text.contains("Advanced agent tools are off") {
                leaks.append("\(power) \(name)")
            }
        }
        bridge.powers = [profile: [.frames, .logs]]
        let narrow = await agentCall(fd, "page_content", ["tab": id]), logs = await agentCall(fd, "console_messages", ["tab": id])
        record(
            "agent powers: with any one switch off its tools and arguments are absent and refused, and the others still work",
            leaks.isEmpty && narrow.text.contains("Page HTML and search") && !logs.failed, "\(leaks) | \(narrow.text.prefix(160)) | \(logs.text.prefix(120))")

        let other = UUID()
        let stored = defaults.object(forKey: AgentPower.storageKey), legacy = defaults.object(forKey: AgentBridge.advancedKey)
        defaults.removeObject(forKey: AgentPower.storageKey)
        defaults.set([other.uuidString], forKey: AgentBridge.advancedKey)
        let migrated = AgentPower.stored()
        let before: Set = [
            "handle_dialog", "list_cookies", "upload_files", "download", "list_downloads", "console_messages", "network_requests", "set_viewport",
            "search_page_text", "annotated_screenshot", "pdf", "download_url", "wait_for_download", "get_cookies", "set_cookies", "delete_cookies",
            "page_content", "locate", "repl",
        ]
        let granted = Set(AgentPower.tools.filter { migrated[other]?.contains($0.value) == true }.keys)
        defaults.set(stored, forKey: AgentPower.storageKey)
        defaults.set(legacy, forKey: AgentBridge.advancedKey)
        record(
            "agent powers: a profile with the old Advanced switch on lands on the top stop, which grants exactly the tools it had",
            migrated.count == 1 && migrated[other] == AgentPower.stops[4] && granted == before
                && migrated[other]?.isDisjoint(with: [.anySite, .httpOnly]) == true,
            "\(migrated) \(granted.symmetricDifference(before))")

        let (scripts, fills) = (bridge.allowsScripts, defaults.bool(forKey: AgentBridge.fillsSavedKey))
        defer {
            bridge.allowsScripts = scripts
            defaults.set(fills, forKey: AgentBridge.fillsSavedKey)
        }
        bridge.allowsScripts = false
        defaults.set(false, forKey: AgentBridge.fillsSavedKey)
        let custom: Set<AgentPower> = [.frames, .repl]
        let shots = URL.homeDirectory.appending(path: ".cache/artemis/prs/shots")
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        var labels: [String] = []
        for (name, powers) in [("stop1", AgentPower.stops[0]), ("stop3", AgentPower.stops[2]), ("custom", custom)] {
            bridge.powers = [profile: powers]
            // asking for one power's row opens the switch list, as a settings search does
            SettingsSpotlight.shared.pending = name == "custom" ? .agentPowerRepl : nil
            let size = NSSize(width: 560, height: name == "custom" ? 760 : 160)
            let profileObject = BrowserCore.shared.profile(profile)
            let host = NSHostingView(rootView: Form { if let profileObject { PowersEditor(profile: profileObject) } }
                .formStyle(.grouped).frame(width: size.width, height: size.height).environment(TooltipState()))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(300))
            SettingsSpotlight.shared.pending = nil
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: shots.appending(path: "pr11-powers-\(name).png"))
            }
            labels.append(PowersEditor.sentence(AgentReach(powers: powers)).name)
        }
        record(
            "agent powers: switches that match no stop show Custom, and the slider keeps them as they are",
            labels == ["Basic tools", "Act more", "Custom"] && bridge.powers[profile] == custom, "\(labels)")

        // switching a power on and cancelling its question: the switch shows what the profile has, off
        bridge.powers = [profile: custom]
        SettingsSpotlight.shared.pending = .agentPowerRepl
        let profileObject = BrowserCore.shared.profile(profile)
        let host = NSHostingView(rootView: Form { if let profileObject { PowersEditor(profile: profileObject) } }
            .formStyle(.grouped).frame(width: 560, height: 760).environment(TooltipState()))
        host.frame = NSRect(x: 0, y: 0, width: 560, height: 760)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(500))
        SettingsSpotlight.shared.pending = nil
        func switches(_ view: NSView) -> [NSSwitch] { [view as? NSSwitch].compactMap { $0 } + view.subviews.flatMap(switches) }
        // top first, in the editor's order: one per power
        func toggle(_ power: AgentPower) -> NSSwitch? {
            let all = switches(host).sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
            return all.count == AgentPower.allCases.count + 2 ? all[AgentPower.allCases.firstIndex(of: power)!] : nil
        }
        let power = AgentPower.allCases.first { !custom.contains($0) && $0.needs == nil }!
        final class Asked: @unchecked Sendable { var shown = false }
        let asked = Asked()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            asked.shown = NSApp.modalWindow != nil
            if asked.shown { NSApp.abortModal() }
        }
        let control = toggle(power)
        control?.performClick(nil)
        try? await Task.sleep(for: .seconds(2))
        let shown = control?.state
        record(
            "agent powers: a power switched on then cancelled shows off, as the profile has it",
            asked.shown && bridge.powers[profile] == custom && shown == .off,
            "\(power.rawValue) asked \(asked.shown) shown \(String(describing: shown?.rawValue)) of \(switches(host).count) has \(bridge.powers[profile]?.contains(power) == true)")

        // the slider over every part: the top stop allowed, then the leftmost
        bridge.powers = [profile: []]
        try? await Task.sleep(for: .milliseconds(300))
        func sliders(_ view: NSView) -> [NSSlider] { [view as? NSSlider].compactMap { $0 } + view.subviews.flatMap(sliders) }
        let slider = sliders(host).first
        /// whether it asked
        func move(to stop: Int, allow: Bool) async -> Bool {
            let asked = Asked()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                asked.shown = NSApp.modalWindow != nil
                guard asked.shown else { return }
                guard allow else { return NSApp.abortModal() }
                NSApp.stopModal(withCode: .alertFirstButtonReturn)
                // the modal loop sees the stop only on its next event
                NSApp.postEvent(
                    NSEvent.otherEvent(
                        with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0,
                        data2: 0)!, atStart: true)
            }
            slider?.integerValue = stop
            // as a drag does: outside any main-queue block, so the dismissal above can run inside the alert's loop
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    if let slider { _ = slider.sendAction(slider.action, to: slider.target) }
                }
            }
            try? await Task.sleep(for: .seconds(1))
            return asked.shown
        }
        func parts() -> (powers: Set<AgentPower>, scripts: Bool, fills: Bool) {
            (bridge.powers[profile] ?? [], bridge.allowsScripts, defaults.bool(forKey: AgentBridge.fillsSavedKey))
        }
        let ticks = slider?.numberOfTickMarks ?? 0
        let askedUp = await move(to: ticks - 1, allow: true), top = parts()
        let askedDown = await move(to: 0, allow: true), bottom = parts()
        record(
            "agent powers: the slider's top stop, asked for and allowed, also runs scripts in pages and fills saved ones, and its leftmost turns every part off unasked",
            ticks == 7 && askedUp && top.powers == AgentPower.stops[4] && top.scripts && top.fills
                && !askedDown && bottom.powers.isEmpty && !bottom.scripts && !bottom.fills,
            "\(ticks) ticks; up asked \(askedUp): \(top.powers.count) powers, scripts \(top.scripts), fill \(top.fills); "
                + "down asked \(askedDown): \(bottom.powers.count) powers, scripts \(bottom.scripts), fill \(bottom.fills)")

        func words(_ e: NSObject, _ depth: Int = 0) -> [String] {
            guard depth < 40 else { return [] }
            func ax(_ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
            return [ax("accessibilityLabel") as? String, ax("accessibilityValue") as? String].compactMap { $0 }
                + (ax("accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { words($0, depth + 1) }
        }
        var wrongStops: [String] = []
        for (index, stop) in PowersEditor.stops.enumerated() {
            _ = await move(to: index, allow: true)
            let now = parts(), said = PowersEditor.sentence(stop.reach), shown = words(host)
            if now.powers != stop.reach.powers || now.scripts != stop.reach.scripts || now.fills != stop.reach.fills || said.name != stop.name
                || !shown.contains(stop.name) || !shown.contains(said.text) {
                wrongStops.append("\(index) \(stop.name): \(now.powers.count) \(now.scripts) \(now.fills) \(said.name) shown \(shown.contains(stop.name))")
            }
        }
        record(
            "agent powers: each stop sets exactly its parts, and under the slider names it and says in words all it allows",
            wrongStops.isEmpty && PowersEditor.stops.map(\.name) == ["Basic tools", "See more", "Act more", "Saved fill", "Files and code", "Act as you", "Scripts in pages"],
            "\(wrongStops) \(PowersEditor.stops.map(\.name))")

        // a profile from before the ladder: basic powers with scripts in pages on
        _ = await move(to: 0, allow: true)
        bridge.allowsScripts = true
        try? await Task.sleep(for: .milliseconds(500))
        let preLadder = parts(), legacySaid = PowersEditor.sentence(AgentReach(powers: preLadder.powers, scripts: preLadder.scripts))
        try? await Task.sleep(for: .seconds(1))
        let untouched = parts() == preLadder && preLadder.scripts && preLadder.powers.isEmpty
        let askedCancelled = await move(to: 1, allow: false)
        let afterCancel = parts()
        record(
            "agent powers: switches from before the ladder read Custom, the stop they hold plus what's beyond it, and nothing changes until a stop is chosen and allowed",
            legacySaid.name == "Custom" && legacySaid.text.contains("Also: run scripts in pages") && words(host).contains(legacySaid.text) && slider?.integerValue == 0
                && untouched && askedCancelled && afterCancel == preLadder,
            "\(legacySaid) at \(slider?.integerValue ?? -1); untouched \(untouched); cancel asked \(askedCancelled) kept \(afterCancel == preLadder)")
    }

    /// the real Settings window at Powers, light and dark, on a stop and off the ladder; shotd takes the screen
    static func stageAgentPowersShots(manager: TabManager) async {
        let bridge = AgentBridge.shared, addons = Addons.shared, defaults = UserDefaults.standard
        func settingsWindow() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
        let had = addons.installed, paneBefore = defaults.string(forKey: SettingsView.paneKey)
        let (enabled, kept, scripts, fills) = (bridge.isEnabled, bridge.powers, bridge.allowsScripts, defaults.bool(forKey: AgentBridge.fillsSavedKey))
        defer {
            NSApp.appearance = nil
            settingsWindow()?.level = .normal
            settingsWindow()?.close()
            defaults.set(paneBefore, forKey: SettingsView.paneKey)
            bridge.isEnabled = enabled
            bridge.powers = kept
            bridge.allowsScripts = scripts
            defaults.set(fills, forKey: AgentBridge.fillsSavedKey)
            if !had.contains(.agent) { addons.uninstall(.agent) }
        }
        await addons.install(.agent)
        guard let profile = BrowserCore.shared.profiles.first?.id else { return record("agent powers shots: a profile", false) }
        bridge.isEnabled = true
        let requests = URL.homeDirectory.appending(path: ".cache/artemis/orch/shotreq")
        let out = URL.homeDirectory.appending(path: ".cache/artemis/discord-shots/agentslider")
        var missed: [String] = []
        for (name, powers, scripts) in [("act-more", AgentPower.stops[2], false), ("custom", AgentPower.stops[1], true)] {
            bridge.powers = [profile: powers]
            bridge.allowsScripts = scripts
            defaults.set(false, forKey: AgentBridge.fillsSavedKey)
            for dark in [false, true] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                SettingsSpotlight.shared.reveal(.agentAdvanced)
                await settle(.seconds(10)) { settingsWindow()?.title == SettingsPane.addon(.agent).rawValue }
                guard let window = settingsWindow() else { missed.append(name); continue }
                window.level = .floating
                window.orderFrontRegardless()
                // past the reveal's glow
                try? await Task.sleep(for: .seconds(3.5))
                let rect = window.frame, top = NSScreen.screens[0].frame.maxY - rect.maxY
                let shot = out.appending(path: "\(name)-\(dark ? "dark" : "light").png"), request = requests.appending(path: "agentslider-\(name)-\(dark)")
                try? "\(Int(rect.minX)),\(Int(top)),\(Int(rect.width)),\(Int(rect.height)) \(shot.path)".write(to: request, atomically: true, encoding: .utf8)
                let done = URL(fileURLWithPath: request.path + ".done"), failed = URL(fileURLWithPath: request.path + ".err")
                await settle(.seconds(20)) { FileManager.default.fileExists(atPath: done.path) || FileManager.default.fileExists(atPath: failed.path) }
                if !FileManager.default.fileExists(atPath: done.path) { missed.append("\(name) \(dark) \((try? String(contentsOf: failed, encoding: .utf8)) ?? "no answer")") }
                try? FileManager.default.removeItem(at: done)
                try? FileManager.default.removeItem(at: failed)
            }
        }
        record("agent powers shots: Settings at Powers, on a stop and off the ladder, light and dark", missed.isEmpty, "\(missed)")
    }
}
#endif
