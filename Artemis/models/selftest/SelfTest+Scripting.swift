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
    /// AppleScript through a child `osascript`, so each line is a real Apple Event round
    /// trip. an app scripting itself is never put to a TCC prompt
    static func testScripting(manager: TabManager) async {
        let defaults = UserDefaults.standard
        let allowedBefore = defaults.bool(forKey: Scripting.allowsJavaScriptKey)
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            defaults.set(allowedBefore, forKey: Scripting.allowsJavaScriptKey)
            manager.close(tab)
            manager.selectedTabID = previous
        }
        await load(tab, html: "<html><head><title>Scripted</title></head><body>hi</body></html>")
        let app = "application id \"\(Bundle.main.bundleIdentifier ?? "")\""
        let ref = "tab id \"\(tab.id.uuidString)\""
        let window = BrowserWindows.shared.window(of: manager)?.windowNumber ?? 0
        func run(_ body: String) async -> String { await osascript("tell \(app) to \(body)") }

        let title = await run("title of \(ref)")
        record("scripting: a tab's title", title == tab.displayTitle, title)
        let active = await run("id of active tab of window id \(window)")
        record("scripting: the window's active tab", active == tab.id.uuidString, active)
        let mode = await run("mode of window id \(window)")
        record("scripting: a browser window's mode is normal", mode == "normal", mode)
        let count = await run("count of tabs of window id \(window)")
        record(
            "scripting: a window lists its favorites and its space's tabs",
            Int(count) == manager.essentials.count + manager.currentSpace.tabs.count, count)
        let space = await run("name of space id \"\(manager.currentSpace.id.uuidString)\"")
        record("scripting: a space by id", space == manager.currentSpace.name, space)

        defaults.set(false, forKey: Scripting.allowsJavaScriptKey)
        let refused = await run("execute \(ref) javascript \"1 + 1\"")
        record("scripting: JavaScript is refused while the setting is off", refused.contains("turned off"), refused)
        _ = await run("set URL of \(ref) to \"javascript:document.title='x'\"")
        record(
            "scripting: nor does a javascript: URL get past it", tab.lastAttemptedURL == nil,
            tab.lastAttemptedURL?.absoluteString ?? "")
        _ = await run("set URL of \(ref) to \" javascript://%0Adocument.title='x'\"")
        record(
            "scripting: nor one behind leading whitespace", tab.lastAttemptedURL == nil && tab.title == "Scripted",
            "\(tab.lastAttemptedURL?.absoluteString ?? "") \(tab.title)")
        URL(string: "javascript://%0Adocument.title='x'").map { tab.load($0) }
        record(
            "scripting: a tab refuses to load a javascript: URL from any caller", tab.lastAttemptedURL == nil,
            tab.lastAttemptedURL?.absoluteString ?? "")

        defaults.set(true, forKey: Scripting.allowsJavaScriptKey)
        let sum = await run("execute \(ref) javascript \"document.title + (1 + 1)\"")
        record("scripting: JavaScript runs and returns its value", sum == "Scripted2", sum)
        let list = await run("execute \(ref) javascript \"[1, 'a', true]\"")
        record("scripting: a JavaScript array comes back a list", list == "1, a, true", list)
        let thrown = await run("execute \(ref) javascript \"null.x\"")
        record("scripting: a JavaScript exception is a script error", thrown.contains("TypeError"), thrown)
        let lazyPage = FileManager.default.temporaryDirectory
            .appendingPathComponent("scripting-lazy-\(UUID().uuidString).html")
        try? Data("<html><body>woken by a script</body></html>".utf8).write(to: lazyPage)
        let lazy = BrowserTab(restoring: lazyPage, pinned: false, lastAccessed: .now)
        manager.currentSpace.tabs.append(lazy)
        manager.currentSpace.normalizeTree()
        let woken = await run("execute tab id \"\(lazy.id.uuidString)\" javascript \"document.body.innerText\"")
        record("scripting: execute wakes a tab not yet loaded", woken == "woken by a script", woken)
        manager.close(lazy)
        let racing = BrowserTab(restoring: lazyPage, pinned: false, lastAccessed: .now)
        manager.currentSpace.tabs.append(racing)
        manager.currentSpace.normalizeTree()
        let execute = Task { await run("execute tab id \"\(racing.id.uuidString)\" javascript \"document.body.innerText\"") }
        for _ in 0..<500 where racing.pendingURL != nil { try? await Task.sleep(for: .milliseconds(10)) }
        manager.currentSpace.requiresUnlock = true
        let lockedMeanwhile = await execute.value
        manager.currentSpace.requiresUnlock = false
        record(
            "scripting: execute refuses a tab whose space locked while it woke",
            lockedMeanwhile.contains("locked"), lockedMeanwhile)
        manager.close(racing)
        try? FileManager.default.removeItem(at: lazyPage)

        _ = await run("set muted of \(ref) to true")
        record("scripting: muting", tab.isMuted)
        _ = await run("set URL of \(ref) to \"https://scripting.selftest.example/\"")
        record(
            "scripting: setting the URL loads it",
            tab.lastAttemptedURL?.host() == "scripting.selftest.example",
            tab.lastAttemptedURL?.absoluteString ?? "nothing")

        manager.isCommandBarVisible = false
        let made = await run(
            "id of (make new tab at window id \(window) with properties {URL:\"https://made.selftest.example/\"})")
        let madeTab = manager.currentSpace.tabs.first { $0.id.uuidString == made }
        record(
            "scripting: make new tab opens the URL in the window's space",
            madeTab?.lastAttemptedURL?.host() == "made.selftest.example", made)
        record("scripting: a tab made with a URL opens no command bar", !manager.isCommandBarVisible)
        _ = await run("close tab id \"\(made)\"")
        record("scripting: close removes the tab", !manager.currentSpace.tabs.contains { $0.id.uuidString == made })

        let empty = await run("id of (make new tab at window id \(window))")
        record(
            "scripting: a tab made without a URL opens the command bar on it",
            manager.isCommandBarVisible && manager.selectedTab?.id.uuidString == empty, empty)
        manager.isCommandBarVisible = false
        _ = await run("close tab id \"\(empty)\"")
    }
}
#endif
