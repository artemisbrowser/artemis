// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// `keyboardreach`: under keyboard navigation Tab walks the sidebar's rows and Space or Return does what a
    /// click does; with it off Tab passes them by. The setting is switched for this process only
    static func testKeyboardReach(manager: TabManager) async {
        manager.isSidebarCollapsed = false
        // the address pill these records read sits in the sidebar only while the toolbar is off
        let toolbar = UserDefaults.standard.object(forKey: BrowserToolbar.shownKey)
        UserDefaults.standard.set(false, forKey: BrowserToolbar.shownKey)
        defer { UserDefaults.standard.set(toolbar, forKey: BrowserToolbar.shownKey) }
        let run = UUID().uuidString.prefix(4), realWrites = LabClipboard.realWrites()
        func open(_ title: String) async -> BrowserTab {
            let tab = manager.newTab(url: nil, select: false)
            tab.webView.loadHTMLString(
                "<html><title>\(title)</title><body>x</body></html>", baseURL: URL(string: "https://kb.selftest.example/"))
            await settle { tab.title == title }
            return tab
        }
        let favourite = await open("KB Favourite \(run)")
        manager.toggleEssential(favourite)
        let row = await open("KB Row \(run)")
        let filed = await open("KB Filed \(run)")
        let pinned = await open("KB Pinned \(run)")
        // the url bar's buttons are live only for a page with an address
        let shown = await open("KB Shown \(run)")
        manager.selectedTabID = shown.id
        manager.togglePin(pinned)
        pinned.pinnedURL = URL(string: "data:text/html,%3Ctitle%3EKB%20Home%20\(run)%3C/title%3E")
        let folder = manager.newFolder(with: [filed])
        if let folder { manager.rename(folder, to: "KB Folder \(run)") }
        manager.isCommandBarVisible = false
        defer {
            if manager.essentials.contains(where: { $0.id == favourite.id }) { manager.removeEssential(favourite) }
            if let folder { manager.closeFolder(folder) }
            if pinned.isPinned { manager.togglePin(pinned) }
            for tab in [row, favourite, pinned, shown] where manager.currentSpace.tabs.contains(where: { $0.id == tab.id }) {
                manager.close(tab)
            }
        }
        guard let window = mainWindow() else { return record("keyboard reach: the browser window is up", false) }
        let skipped = "keyboard reach: could not switch keyboard navigation on in the lab, records skipped"
        let was = NSApp.isFullKeyboardAccessEnabled
        guard let flags = keyboardNavigationFlags(), (flags[0] & 2 != 0) == was else { return note(skipped) }
        let saved = (flags[0], flags[1])
        defer { (flags[0], flags[1]) = saved }
        func navigation(_ on: Bool) {
            flags[0] = on ? flags[0] | 2 : flags[0] & ~2
            flags[1] = 1
        }
        navigation(!was)
        guard NSApp.isFullKeyboardAccessEnabled != was else { return note(skipped) }
        let enhanced = Selector(("accessibilitySetEnhancedUserInterfaceAttribute:"))
        NSApp.perform(enhanced, with: NSNumber(value: true))
        defer { NSApp.perform(enhanced, with: NSNumber(value: false)) }

        func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) async {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
                ).map { NSApp.postEvent($0, atStart: false) }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        func ax(_ element: NSObject, _ key: String) -> Any? {
            element.responds(to: Selector(key)) ? element.value(forKey: key) : nil
        }
        func focused() -> String {
            guard let element = ax(NSApp, "accessibilityFocusedUIElement") as? NSObject else { return "-" }
            return ax(element, "accessibilityLabel") as? String ?? "\(type(of: element))"
        }
        /// the focused element's name after each of 40 Tabs from the window itself
        func walk() async -> [String] {
            // SwiftUI names its focused element only once its AX tree has been read
            func touch(_ element: NSObject, _ depth: Int) {
                guard depth < 40, !(element is WKWebView) else { return }
                for case let child as NSObject in ax(element, "accessibilityChildren") as? [Any] ?? [] { touch(child, depth + 1) }
            }
            touch(window, 0)
            becomeKey(window)
            window.makeFirstResponder(nil)
            try? await Task.sleep(for: .milliseconds(300))
            var trail: [String] = []
            for _ in 0..<40 {
                await key("\t", 48)
                trail.append(focused())
            }
            return trail
        }
        func tab(to name: String) async -> Bool {
            for _ in 0..<40 where focused() != name { await key("\t", 48) }
            return focused() == name
        }
        let names = [row.badgedTitle, favourite.badgedTitle, folder?.name ?? "-", pinned.badgedTitle]

        navigation(true)
        record(
            "keyboard reach: keyboard navigation switches on for this process", NSApp.isFullKeyboardAccessEnabled)
        let on = await walk()
        let trail = "\(on.prefix(on.firstIndex(of: "NSAccessibilityRemoteUIElement").map { $0 + 1 } ?? 14))"
        record("keyboard reach: Tab reaches a tab row", on.contains(row.badgedTitle), trail)
        record("keyboard reach: Tab reaches a pinned row", on.contains(pinned.badgedTitle), trail)
        record("keyboard reach: Tab reaches a favourite tile", on.contains(favourite.badgedTitle), trail)
        record("keyboard reach: Tab reaches a folder row", on.contains(folder?.name ?? "-"), trail)
        record(
            "keyboard reach: Tab reaches the url bar's Copy URL and Site settings",
            on.contains("Copy URL") && on.contains("Site settings"), trail)
        func frames(_ label: String, in node: NSObject, _ depth: Int = 0) -> [NSRect] {
            guard depth < 40, !(node is WKWebView) else { return [] }
            if ax(node, "accessibilityLabel") as? String == label {
                return [(ax(node, "accessibilityFrame") as? NSValue)?.rectValue ?? .zero]
            }
            return (ax(node, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
                .flatMap { frames(label, in: $0, depth + 1) }
        }
        /// labels of what accessibility finds at a frame's centre, then of its parents
        func found(at frame: NSRect) -> [String] {
            var hit = window.accessibilityHitTest(NSPoint(x: frame.midX, y: frame.midY)) as? NSObject
            var labels: [String] = []
            while let element = hit, labels.count < 3 {
                labels.append(ax(element, "accessibilityLabel") as? String ?? "")
                hit = ax(element, "accessibilityParent") as? NSObject
            }
            return labels
        }
        func own(_ frames: [NSRect]) -> Bool {
            !frames.isEmpty && frames.allSatisfy { $0.width > 0 && $0.width <= 40 && found(at: $0).contains("Site settings") }
        }
        let site = frames("Site settings", in: window)
        record(
            "keyboard reach: Site settings' element is its own button, not the whole address pill",
            own(site), "\(site) finds \(site.map(found))")
        let board = NSPasteboard.general
        let count = board.changeCount
        let atCopy = await tab(to: "Copy URL")
        await key(" ", 49)
        await settle(.seconds(2)) { board.changeCount != count }
        let copied = board.string(forType: .string) == shown.url?.absoluteString
        record(
            "keyboard reach: Space on a focused Copy URL copies the page's address", atCopy && copied,
            "landed \(atCopy), copied \(copied)")
        // the pill hides while the address bar grown from it is up
        manager.editAddress()
        await settle(.seconds(2)) { manager.addressBarOrigin != nil }
        try? await Task.sleep(for: .milliseconds(900))
        manager.isCommandBarVisible = false
        await settle(.seconds(3)) { manager.addressBarOrigin == nil }
        try? await Task.sleep(for: .milliseconds(600))
        let named = await tab(to: "Site settings")
        let width = (ax(NSApp, "accessibilityFocusedUIElement") as? NSObject)
            .flatMap { ax($0, "accessibilityFrame") as? NSValue }?.rectValue.width ?? 0
        record(
            "keyboard reach: once the address bar closes, Tab still names Site settings", named,
            "named \(named), \(width) pt wide")

        let landed = await tab(to: row.badgedTitle)
        await key(" ", 49)
        await settle(.seconds(2)) { manager.selectedTabID == row.id }
        record(
            "keyboard reach: Space on a focused tab row selects its tab", landed && manager.selectedTabID == row.id,
            "landed \(landed)")
        let above = on.firstIndex(of: row.badgedTitle).flatMap { $0 > 0 ? on[$0 - 1] : nil }
        let back = await tab(to: row.badgedTitle)
        await key("\u{19}", 48, .shift)
        record(
            "keyboard reach: Shift-Tab steps back to the control above", back && above != nil && focused() == above,
            "at \(focused()), expected \(above ?? "-")")
        if let folder {
            let expanded = folder.isExpanded
            let landed = await tab(to: folder.name)
            await key("\r", 36)
            await settle(.seconds(2)) { folder.isExpanded != expanded }
            record(
                "keyboard reach: Return on a focused folder row folds or unfolds it",
                landed && folder.isExpanded != expanded)
        }
        let atAddress = await tab(to: "Address")
        await key("\r", 36)
        await settle(.seconds(2)) { manager.isCommandBarVisible }
        record(
            "keyboard reach: Tab reaches the address, and Return opens it for editing",
            atAddress && manager.isCommandBarVisible, "landed \(atAddress)")
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .milliseconds(400))
        let offRow = await tab(to: pinned.badgedTitle)
        await key("\t", 48)
        await key(" ", 49)
        await settle(.seconds(3)) { !pinned.isOffPinnedURL }
        record(
            "keyboard reach: Tab goes on from an off-pinned row to its favicon, and Space takes it home",
            offRow && !pinned.isOffPinnedURL, "landed \(offRow), at \(pinned.url?.absoluteString ?? "nil")")

        // a Library row takes Tab and Return as a sidebar row does
        let archivedID = UUID(), archived = "KBArchived\(run)", defaults = UserDefaults.standard
        let address = URL(string: "https://kb.selftest.example/archived")!
        let lists = [LibraryMode.storageKey, ArchiveKind.storageKey], savedLists = lists.map(defaults.object(forKey:))
        let before = (manager.selectedTabID, Set(manager.currentSpace.tabs.map(\.id)))
        manager.archive.add(
            id: archivedID, url: address, title: archived,
            spaceName: manager.currentSpace.name, space: manager.currentSpace.id, name: nil)
        manager.openLibrary(.archive, showing: .tabs)
        try? await Task.sleep(for: .milliseconds(1500))
        for _ in 0..<40 where !focused().contains(archived) { await key("\t", 48) }
        let atArchived = focused().contains(archived)
        await key("\r", 36)
        await settle(.seconds(3)) { !manager.archive.entries.contains { $0.id == archivedID } }
        record(
            "keyboard reach: Tab reaches a Library row, and Return opens it",
            atArchived && !manager.archive.entries.contains { $0.id == archivedID }, "landed \(atArchived), at \(focused())")
        for tab in manager.currentSpace.tabs where !before.1.contains(tab.id) { manager.close(tab) }
        manager.archive.forget { $0.url == address }
        manager.isLibraryOpen = false
        for (key, value) in zip(lists, savedLists) { defaults.set(value, forKey: key) }
        manager.selectedTabID = before.0
        try? await Task.sleep(for: .milliseconds(600))

        navigation(false)
        let off = await walk()
        record(
            "keyboard reach: with keyboard navigation off, Tab lands on no row",
            !NSApp.isFullKeyboardAccessEnabled && !names.contains(where: off.contains), "\(Array(off.prefix(10)))")

        // the toolbar's buttons, first built while a locked space shows no page
        manager.currentSpace.requiresUnlock = true
        try? await Task.sleep(for: .milliseconds(300))
        UserDefaults.standard.set(true, forKey: BrowserToolbar.shownKey)
        try? await Task.sleep(for: .milliseconds(800))
        let locked = frames("Site settings", in: window), lockedFound = locked.map(found)
        let lockedOwn = manager.unlockedContentTab == nil && own(locked)
        manager.currentSpace.requiresUnlock = false
        try? await Task.sleep(for: .milliseconds(800))
        // buttons join and leave the capsule, so a frame kept from an earlier set of them would show
        var steps: [String] = []
        func apart(_ labels: [String]) async -> Bool {
            try? await Task.sleep(for: .milliseconds(600))
            let placed = labels.map { frames($0, in: window) }
            let ok = placed.allSatisfy { $0.count == 1 && $0[0].width <= 40 }
                && zip(labels, placed).allSatisfy { label, frames in found(at: frames[0]).first == label }
                && Set(placed.map { "\($0)" }).count == labels.count
            steps.append("\(ok ? "" : "BAD ")\(zip(labels, placed).map { "\($0) \($1)" })")
            return ok
        }
        manager.toggleCardVault()
        var apartAll = await apart(["Payment Card Vault", "Site settings"])
        manager.unlockedContentTab?.loginOffer = LoginOffer(origin: "https://example.test", username: "lab", password: "lab", replacing: nil, shown: true)
        apartAll = await apart(["Save password", "Payment Card Vault", "Site settings"]) && apartAll
        manager.unlockedContentTab?.loginOffer = nil
        apartAll = await apart(["Payment Card Vault", "Site settings"]) && apartAll
        manager.isCardVaultOpen = false
        apartAll = await apart(["Site settings"]) && apartAll
        await testCapsulePanels(manager: manager, window: window)
        UserDefaults.standard.set(false, forKey: BrowserToolbar.shownKey)
        try? await Task.sleep(for: .milliseconds(500))
        record(
            "keyboard reach: in the toolbar too, each button in the capsule is its own element as others join and leave",
            lockedOwn && apartAll, "\(steps.joined(separator: "; ")), \(locked) while locked finds \(lockedFound)")
        record(
            "keyboard reach: the Mac's clipboard was never written", LabClipboard.realWrites() == realWrites,
            "\(LabClipboard.realWrites() - realWrites) writes")
    }

    /// with the toolbar up and Site settings alone in its capsule: what is open in the capsule stays open
    /// as buttons join and leave it
    private static func testCapsulePanels(manager: TabManager, window: NSWindow) async {
        guard let tab = manager.unlockedContentTab else { return record("keyboard reach: capsule panels need a page", false) }
        func ax(_ element: NSObject, _ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
        func press(_ label: String, in node: NSObject, _ depth: Int = 0) -> Bool {
            guard depth < 40, !(node is WKWebView) else { return false }
            if ax(node, "accessibilityLabel") as? String == label, node.responds(to: Selector(("accessibilityPerformPress"))) {
                _ = node.perform(Selector(("accessibilityPerformPress")))
                return true
            }
            return (ax(node, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
                .contains { press(label, in: $0, depth + 1) }
        }
        func popover() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.className.contains("Popover") } }
        func login(_ shown: Bool) -> LoginOffer {
            LoginOffer(origin: "https://example.test", username: "lab", password: "lab", replacing: nil, shown: shown)
        }
        /// the popover up after `change`: closed, the one up before, or another
        func step(_ label: String, _ change: () -> Void) async -> String {
            let before = popover()
            change()
            try? await Task.sleep(for: .milliseconds(700))
            let after = popover()
            return "\(label) \(after == nil ? "closed" : after === before ? "same" : "reopened")"
        }
        func closeAll() async {
            tab.loginOffer = nil
            tab.autofillOffer = nil
            await settle(.seconds(2)) { popover() == nil }
            popover()?.close()
            try? await Task.sleep(for: .milliseconds(300))
        }

        // Site settings' panel, through 1→2→3→2→1 buttons
        let pressed = press("Site settings", in: window)
        await settle(.seconds(2)) { popover() != nil }
        var site = [await step("1→2") { tab.loginOffer = login(true) }]
        site.append(await step("2→3") { tab.autofillOffer = AutofillOffer(shown: true) })
        site.append(await step("3→2") { tab.autofillOffer = nil })
        site.append(await step("2→1") { tab.loginOffer = nil })
        _ = press("Site settings", in: window)
        await closeAll()
        record(
            "keyboard reach: a Site settings panel stays open, the same popover, as buttons join and leave the toolbar's capsule",
            pressed && site.allSatisfy { $0.hasSuffix("same") },
            "pressed \(pressed): \(site.joined(separator: ", "))")

        // a Save password prompt shown on its own, then another button joins
        tab.loginOffer = login(false)
        await settle(.seconds(2)) { popover() != nil }
        let prompted = popover() != nil
        let joined = await step("another joins") { tab.autofillOffer = AutofillOffer(shown: true) }
        await closeAll()
        record(
            "keyboard reach: an auto-shown Save password prompt is still up once another button joins the capsule",
            prompted && joined.hasSuffix("same"), "prompted \(prompted), \(joined)")

        // an extension's own popup, presented from Site settings, as the first page button joins
        let probe = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-capsuleprobe-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: probe, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: probe) }
        try? JSONSerialization.data(withJSONObject: [
            "manifest_version": 3, "name": "Artemis Capsule Probe", "version": "1.0", "action": ["default_popup": "popup.html"],
        ]).write(to: probe.appendingPathComponent("manifest.json"))
        try? "<html><body>capsule</body></html>".write(to: probe.appendingPathComponent("popup.html"), atomically: true, encoding: .utf8)
        let extensions = ExtensionManager.shared
        for stale in extensions.installed where stale.name == "Artemis Capsule Probe" { extensions.remove(stale) }
        if let ext = try? await extensions.installFromDisk(probe) {
            let wasOn = extensions.isMasterEnabled
            extensions.isMasterEnabled = true
            extensions.setEnabled(ext, true)
            await settle { ext.context(in: manager.currentProfile.id).isLoaded }
            func popupShown() -> Bool { extensions.action(for: ext)?.loadedPopupWebView?.window?.isVisible == true }
            extensions.pendingPopup = .init(extensionID: ext.id)
            await settle(.seconds(5)) { popupShown() }
            let presented = popupShown()
            let popupStep = await step("1→2") { tab.loginOffer = login(true) }
            await settle(.seconds(3)) { popupShown() }
            let kept = popupShown()
            extensions.action(for: ext)?.closePopup()
            await closeAll()
            extensions.remove(ext)
            extensions.isMasterEnabled = wasOn
            record(
                "keyboard reach: an extension's popup presented from Site settings is still up once a page button joins",
                presented && kept, "presented \(presented), \(popupStep), shown after \(kept)")
        } else {
            record("keyboard reach: the capsule probe extension installs", false)
        }
    }

    /// HIToolbox's cached keyboard-navigation setting, which every key-view loop reads: bit 1 is the setting, the next
    /// byte marks it loaded. Found through `NSApp.isFullKeyboardAccessEnabled`'s code; writing it changes this process only.
    /// nil unless every step of the lookup reads mapped memory and ends in HIToolbox's writable data
    static func keyboardNavigationFlags() -> UnsafeMutablePointer<UInt8>? {
        func mapped(_ address: UInt, _ bytes: UInt, _ access: vm_prot_t = VM_PROT_READ) -> Bool {
            var start = vm_address_t(address), size = vm_size_t(0), object = mach_port_t(0)
            var info = vm_region_basic_info_data_64_t()
            var count = mach_msg_type_number_t(MemoryLayout<vm_region_basic_info_data_64_t>.size / MemoryLayout<integer_t>.size)
            let found = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    vm_region_64(mach_task_self_, &start, &size, VM_REGION_BASIC_INFO_64, $0, &count, &object)
                }
            }
            return found == KERN_SUCCESS && start <= address && address + bytes <= start + size && info.protection & access == access
        }
        func words(_ address: UInt, _ count: UInt) -> UnsafePointer<UInt32>? {
            address % 4 == 0 && mapped(address, count * 4) ? UnsafePointer(bitPattern: address) : nil
        }
        func strip(_ pointer: UInt) -> UInt { pointer & (1 << 47 - 1) }
        func page(_ adrp: UInt32, at pc: UInt) -> UInt? {
            guard adrp & 0x9F00_0000 == 0x9000_0000 else { return nil }
            let pages = ((Int(adrp >> 5 & 0x7FFFF) << 2 | Int(adrp >> 29 & 3)) << 43) >> 43
            return UInt(bitPattern: Int(bitPattern: pc & ~0xFFF) + pages << 12)
        }
        let getter = #selector(getter: NSApplication.isFullKeyboardAccessEnabled)
        guard let method = class_getInstanceMethod(NSApplication.self, getter) else { return nil }
        // the getter's one call goes through a stub: adrp, add, ldr of the callee
        let imp = strip(UInt(bitPattern: unsafeBitCast(method_getImplementation(method), to: Int.self)))
        guard let entry = words(imp, 8), let call = (0..<8).first(where: { entry[$0] & 0xFC00_0000 == 0x9400_0000 }) else { return nil }
        let stub = UInt(bitPattern: Int(bitPattern: imp) + call * 4 + (Int(entry[call] & 0x3FF_FFFF) << 38) >> 36)
        guard let jump = words(stub, 2), let got = page(jump[0], at: stub) else { return nil }
        let slot = got + UInt(jump[1] >> 10 & 0xFFF)
        guard slot % 8 == 0, mapped(slot, 8), let callee = UnsafePointer<UInt>(bitPattern: slot) else { return nil }
        let body = strip(callee.pointee)
        // the callee returns through `adrp x8; ldrb w8, [x8, #flag]; ubfx w0, w8, #1, #1`
        guard let code = words(body, 128),
            let read = (2..<128).first(where: { code[$0] == 0x5301_0500 && code[$0 - 1] & 0xFFC0_03FF == 0x3940_0108 }),
            let flagPage = page(code[read - 2], at: body + UInt(read - 2) * 4)
        else { return nil }
        let flags = flagPage + UInt(code[read - 1] >> 10 & 0xFFF)
        var image = Dl_info()
        guard mapped(flags, 2, VM_PROT_READ | VM_PROT_WRITE), dladdr(UnsafeRawPointer(bitPattern: flags), &image) != 0,
            let path = image.dli_fname, String(cString: path).hasSuffix("/HIToolbox")
        else { return nil }
        return UnsafeMutablePointer(bitPattern: flags)
    }
}
#endif
