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
    /// The main window's accessibility tree, read in-process the way VoiceOver
    /// reads it. The full dump goes to ~/Library/Logs/Artemis/artemis-ax-dump.txt (a lab copy's has its ID).
    static func testAccessibility(manager: TabManager) async {
        manager.isSidebarCollapsed = false
        // a run cut short leaves its rows in the lab's session, so this run's names are its own
        let run = UUID().uuidString.prefix(4)
        func open(_ title: String, select: Bool) async -> BrowserTab {
            let tab = manager.newTab(url: nil, select: select)
            tab.webView.loadHTMLString(
                "<html><title>\(title)</title><body>x</body></html>",
                baseURL: URL(string: "https://a11y.selftest.example/"))
            await settle { tab.title == title }
            return tab
        }
        let favourite = await open("(3) AX Favourite \(run)", select: false)
        manager.toggleEssential(favourite)
        let title = "AX Throwaway Tab \(run)"
        let tab = await open(title, select: true)
        let filed = await open("AX Filed Tab \(run)", select: false)
        let badged = await open("(5) AX Today Tab \(run)", select: false)
        let folder = manager.newFolder(with: [filed])
        if let folder { manager.rename(folder, to: "AX Folder \(run)") }
        // a blank new tab raises the command bar, and SwiftUI leaves the pill it hides out of the tree
        manager.isCommandBarVisible = false
        defer {
            if manager.essentials.contains(where: { $0.id == favourite.id }) { manager.removeEssential(favourite) }
            if let folder { manager.closeFolder(folder) }
            if manager.currentSpace.tabs.contains(where: { $0.id == tab.id }) { manager.close(tab) }
        }
        try? await Task.sleep(for: .milliseconds(800))
        guard let window = mainWindow() else { return record("a11y: the browser window is up", false) }

        // SwiftUI builds its tree only once an assistive client sets this, as VoiceOver does
        let enhanced = Selector(("accessibilitySetEnhancedUserInterfaceAttribute:"))
        guard NSApp.responds(to: enhanced) else { return note("a11y: skipped, AppKit lacks the enhanced-UI switch") }
        NSApp.perform(enhanced, with: NSNumber(value: true))
        defer { NSApp.perform(enhanced, with: NSNumber(value: false)) }
        try? await Task.sleep(for: .milliseconds(800))

        // SwiftUI's nodes answer the accessibility selectors without conforming to the protocol
        func ax(_ element: NSObject, _ key: String) -> Any? {
            element.responds(to: Selector(key)) ? element.value(forKey: key) : nil
        }
        struct Node {
            let element: NSObject
            let role: String
            let name: String
            let value: String
            let subrole: String
            let actions: [NSAccessibilityCustomAction]
        }
        func walk() -> (nodes: [Node], dump: String) {
            var nodes: [Node] = []
            var dump = ""
            var seen = Set<ObjectIdentifier>()
            func visit(_ element: NSObject, _ depth: Int) {
                guard depth < 80, seen.insert(ObjectIdentifier(element)).inserted else { return }
                if (ax(element, "isAccessibilityElement") as? Bool) == true {
                    let subrole = ax(element, "accessibilitySubrole") as? String ?? ""
                    // the window buttons are named by their role description, as VoiceOver reads them
                    let keys = ["accessibilityLabel", "accessibilityTitle"]
                        + (subrole.isEmpty ? [] : ["accessibilityRoleDescription"])
                    let name = keys.compactMap { ax(element, $0) as? String }.first { !$0.isEmpty } ?? ""
                    let node = Node(
                        element: element, role: ax(element, "accessibilityRole") as? String ?? "", name: name,
                        value: ax(element, "accessibilityValue").map { "\($0)" } ?? "",
                        subrole: subrole,
                        actions: ax(element, "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? [])
                    nodes.append(node)
                    dump += String(repeating: "  ", count: depth) + "\(node.role)/\(node.subrole) \"\(name)\""
                        + (node.value.isEmpty ? "" : " = \(node.value)")
                        + (node.actions.isEmpty ? "" : " actions=\(node.actions.map(\.name))") + "\n"
                }
                guard !(element is WKWebView) else { return }
                for case let child as NSObject in ax(element, "accessibilityChildren") as? [Any] ?? [] {
                    visit(child, depth + 1)
                }
            }
            visit(window, 0)
            return (nodes, dump)
        }
        func perform(_ name: String, on node: Node) -> Bool {
            guard let action = node.actions.first(where: { $0.name == name }) else { return false }
            if let handler = action.handler { return handler() }
            return action.target?.perform(action.selector) != nil
        }

        let (nodes, dump) = walk()
        try? dump.write(to: AppStorageLocation.devFile("artemis-ax-dump", "txt"), atomically: true, encoding: .utf8)
        let interactive: Set<String> = [
            "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXDisclosureTriangle",
        ]
        let controls = nodes.filter { interactive.contains($0.role) }
        let bad = controls.filter { $0.name.isEmpty || NSImage(systemSymbolName: $0.name, accessibilityDescription: nil) != nil }
        note("a11y: \(nodes.count) elements, \(controls.count) controls, \(controls.count - bad.count) labelled")
        record("a11y: the window exposes a tree", controls.count > 10, "\(controls.count) controls")
        record(
            "a11y: every control has a real name", bad.isEmpty,
            bad.map { "\($0.role) \"\($0.name)\"" }.joined(separator: ", "))

        let names = Set(nodes.map(\.name))
        for expected in [
            "Back", "Reload", "Library", "New Tab", "Address", "Site settings", manager.currentSpace.name,
        ] {
            record("a11y: \"\(expected)\" is labelled", names.contains(expected))
        }
        record(
            "a11y: the window buttons stay reachable from the sidebar",
            Set(nodes.map(\.subrole)).isSuperset(of: ["AXCloseButton", "AXMinimizeButton", "AXFullScreenButton"]))
        record("a11y: the space header is a heading", nodes.contains { $0.role == "AXHeading" })

        if let folder, let header = nodes.first(where: { $0.name == folder.name }) {
            record(
                "a11y: a folder says whether it is open",
                header.value.contains("expanded"), header.value)
            record(
                "a11y: a filed tab names its folder",
                nodes.first { $0.name == filed.displayTitle }?.value.contains("in folder \(folder.name)") == true)
            let collapsed = perform("Collapse", on: header)
            await settle { !folder.isExpanded }
            record("a11y: Collapse through accessibility folds the folder", collapsed && !folder.isExpanded)
        } else {
            record("a11y: the folder header is an element", false)
        }

        let today = nodes.first { $0.name.hasSuffix("AX Today Tab \(run)") }
        record(
            "a11y: a badged today tab drops the (n) from its name and says the count",
            today.map { !$0.name.contains("(5)") && $0.value.contains("5 unread") } == true,
            today.map { "\($0.name) = \($0.value)" } ?? "no row")
        manager.close(badged)

        if let tile = nodes.first(where: { $0.name.hasSuffix("AX Favourite \(run)") }) {
            record("a11y: a favourite says it is one", tile.value.contains("favourite"), tile.value)
            record(
                "a11y: a badged favourite drops the (n) from its name and says the count",
                !tile.name.contains("(3)") && tile.value.contains("3 unread"), "\(tile.name) = \(tile.value)")
            _ = perform("Delete Favourite", on: tile)
            record(
                "a11y: a favourite's menu works through accessibility",
                !manager.essentials.contains { $0.id == favourite.id }, "\(tile.actions.map(\.name))")
        } else {
            record("a11y: the favourite tile is an element", false)
        }

        guard let row = nodes.first(where: { $0.name == title }) else {
            return record("a11y: the tab row is one element named after its page", false)
        }
        record("a11y: the tab row is one element named after its page", true)
        let actionNames = row.actions.map(\.name)
        record(
            "a11y: the tab row offers its menu as actions",
            ["Close Tab", "Pin Tab", "Duplicate Tab", "Copy Link", "Mute Tab"].allSatisfy(actionNames.contains),
            "\(actionNames)")
        record("a11y: the selected row says so", row.value.contains("selected"), row.value)
        _ = perform("Close Tab", on: row)
        await settle { !manager.currentSpace.tabs.contains { $0.id == tab.id } }
        record(
            "a11y: Close through accessibility closes the tab",
            !manager.currentSpace.tabs.contains { $0.id == tab.id })

        // last: a split takes the focus, which the selected-row check above reads
        let left = await open("AX Left \(run)", select: false)
        let right = await open("AX Right \(run)", select: false)
        defer { [left, right].forEach { manager.close($0) } }
        guard let group = manager.createSplit([left, right], anchor: left) else {
            return record("a11y: a throwaway split forms", false)
        }
        try? await Task.sleep(for: .milliseconds(800))
        let expected = MenuEntryActions.actions(Sidebar.splitRowMenuEntries(group, in: manager)).map(\.title)
        let splitRow = walk().nodes.first { $0.name == "\(left.displayTitle), \(right.displayTitle)" }
        record(
            "a11y: a split row offers exactly its menu as actions",
            splitRow.map { $0.actions.map(\.name).sorted() == expected.sorted() } == true,
            "\(splitRow?.actions.map(\.name) ?? []) vs \(expected)")
        manager.dissolveSplit(group)
    }

    /// how much ink the dust is drawing, and where its centre of mass sits.
    /// rendered white on black so "lit" is unambiguous
    static func dustStats(progress: Double) -> (lit: Int, meanX: CGFloat) {
        let renderer = ImageRenderer(
            content: DustCloud(
                text: "A tab name in dust", progress: progress, fontSize: 13, ink: .white)
                .frame(width: 320, height: 40, alignment: .leading)
                .background(Color.black))
        renderer.scale = 1
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
            let rep = NSBitmapImageRep(data: tiff)
        else { return (0, 0) }
        var lit = 0
        var sumX = 0.0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let colour = rep.colorAt(x: x, y: y), colour.brightnessComponent > 0.35
                else { continue }
                lit += 1
                sumX += Double(x)
            }
        }
        return (lit, lit == 0 ? 0 : CGFloat(sumX / Double(lit)))
    }
}
#endif
