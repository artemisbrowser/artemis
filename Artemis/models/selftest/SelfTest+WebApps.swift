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
    static func testWebApps(manager: TabManager) async {
        let mail = WebApp(name: "Mail", url: URL(string: "https://mail.google.com/")!, spaceID: UUID(), profileID: UUID())
        record(
            "apps: a subdomain of the app's site is on it, another site is not",
            mail.covers(URL(string: "https://accounts.google.com/x")!) && !mail.covers(URL(string: "https://example.com/")!))
        let old = Data(
            #"[{"id":"\#(UUID().uuidString)","name":"Old","url":"https://example.com/","spaceID":"\#(UUID().uuidString)","profileID":"\#(UUID().uuidString)"}]"#
                .utf8)
        let decoded = (try? JSONDecoder().decode([WebApp].self, from: old))?.first
        record(
            "apps: an app saved before its settings existed opens with their defaults",
            decoded.map { $0.icon == .favicon && $0.look == .glass && !$0.collapsed && $0.edgeInset == nil && $0.showsNavigation && $0.badges }
                == true)
        record(
            "apps: the Dock badge reads the count a title carries",
            WebApp.badge(in: "Inbox (3) - Mail") == "3" && WebApp.badge(in: "(12+) Chat") == "12+"
                && WebApp.badge(in: "Mail") == nil)
        func missingAppAlerts() -> Int {
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            return windows.filter { $0[kCGWindowOwnerName as String] as? String == "CoreServicesUIAgent" }.count
        }
        let alertsBefore = missingAppAlerts()
        let html = """
            <html><head><title>Self-Test App</title></head><body style='margin:0'>
            <a id=off style='display:block;position:fixed;inset:0'>elsewhere</a>
            <script>off.href = 'http://localhost:' + location.port + '/elsewhere'</script></body></html>
            """
        guard let served = serveLoopback(html), let main = BrowserWindows.shared.window(of: manager) else {
            return record("apps: a local page and a browser window", false)
        }
        defer { close(served.socket) }
        let home = URL(string: "http://127.0.0.1:\(served.port)/app")!
        let away = URL(string: "http://localhost:\(served.port)/elsewhere")!
        let previous = manager.selectedTabID
        let apps = WebApps.shared
        let app = apps.install(home, name: "Self-Test App", from: manager.currentSpace, icon: nil)
        let launcher = apps.launcher(of: app)
        let script = launcher.appending(path: "Contents/MacOS/launch")
        let info = NSDictionary(contentsOf: launcher.appending(path: "Contents/Info.plist"))
        record(
            "apps: installing writes an executable launcher naming the app",
            FileManager.default.isExecutableFile(atPath: script.path) && info?["ArtemisAppID"] as? String == app.id.uuidString)
        record(
            "apps: the launcher is a native app with the app's icon, so it holds a Dock tile of its own",
            info?["ArtemisShim"] != nil && info?["LSUIElement"] == nil
                && FileManager.default.fileExists(atPath: launcher.appending(path: "Contents/Resources/AppIcon.icns").path),
            "shim \(info?["ArtemisShim"] ?? "none"), agent \(info?["LSUIElement"] ?? "no")")
        let twin = apps.install(home, name: "self-test APP", from: manager.currentSpace, icon: nil)
        record(
            "apps: a name that differs only in case gets a number, so its launcher is its own",
            twin.name == "self-test APP 2" && apps.launcher(of: twin) != launcher, twin.name)
        apps.remove(twin)

        let quiet = NSWorkspace.OpenConfiguration()
        quiet.activates = false
        quiet.addsToRecentItems = false
        _ = try? await NSWorkspace.shared.openApplication(at: launcher, configuration: quiet)
        await settle(.seconds(10)) { apps.window(of: app) != nil }
        record("apps: the launcher opens the app's window", apps.window(of: app) != nil, launcher.path)
        if apps.window(of: app) == nil { apps.open(app) }
        await settle { apps.window(of: app).flatMap(BrowserWindows.shared.manager(for:))?.selectedTab != nil }
        func shim() -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: "\(Bundle.main.bundleIdentifier ?? "").app.\(app.id.uuidString)").first }
        await settle(.seconds(5)) { shim() != nil }
        record(
            "apps: while its window is open the launcher runs as an app of its own, with a Dock tile and a ⌘-Tab entry",
            shim()?.activationPolicy == .regular, "\(String(describing: shim()?.activationPolicy.rawValue))")
        guard let window = apps.window(of: app), let content = window.contentView,
            let page = BrowserWindows.shared.manager(for: window)?.selectedTab
        else {
            apps.remove(app)
            return record("apps: the app's window shows its page", false)
        }
        await settle(.seconds(5)) { page.url == home && !page.isLoading && page.title == "Self-Test App" }
        let frame = page.webView.convert(page.webView.bounds, to: nil)
        record(
            "apps: the page spans the window under a thin bar, with no sidebar",
            page.url == home && frame.width > content.bounds.width - 40 && content.bounds.height - frame.maxY < 60,
            "page \(frame), window \(content.bounds.size)")

        func landed() -> BrowserTab? { manager.allTabs.first { $0.lastAttemptedURL == away || $0.url == away } }
        let appManager = BrowserWindows.shared.manager(for: window)
        let stays = appManager?.routeLinkedNavigation(from: page, to: home.appending(path: "next")) == false
        let leaves = appManager?.routeLinkedNavigation(from: page, to: away) == true
        await settle(.seconds(5)) { landed() != nil }
        record(
            "apps: a link on the app's site stays, one to another site opens in the browser",
            stays && leaves && landed() != nil && page.url == home,
            "stays \(stays), leaves \(leaves), browser \(landed()?.url?.absoluteString ?? "nil")")
        if let tab = landed() { manager.close(tab) }

        becomeKey(window)
        if window.isKeyWindow {
            await pressNatively(on: page.webView)
            await settle(.seconds(5)) { landed() != nil }
            record(
                "apps: a clicked link to another site opens in the browser, and the app keeps its page",
                landed() != nil && page.url == home,
                "browser \(landed()?.url?.absoluteString ?? "nil"), app \(page.url?.absoluteString ?? "nil")")
            if let tab = landed() { manager.close(tab) }
        } else {
            note("apps: a clicked off-site link skipped (the app window isn't key)")
        }
        manager.selectedTabID = previous

        var edited = apps.app(app.id) ?? app
        edited.floats = true
        edited.collapsed = true
        edited.edgeInset = 0
        edited.keepsLinks = true
        edited.look = .solid
        edited.icon = .glyph("star.fill")
        let icon = launcher.appending(path: "Contents/Resources/icon.png")
        let iconBefore = try? Data(contentsOf: icon)
        apps.update(edited)
        await settle(.seconds(3)) {
            let gap = content.bounds.height - page.webView.convert(page.webView.bounds, to: nil).maxY
            return window.level == .floating && gap < 2
        }
        let framed = page.webView.convert(page.webView.bounds, to: nil)
        record(
            "apps: settings apply to the open window: it floats, its toolbar hides and the page meets the edges",
            window.level == .floating && content.bounds.height - framed.maxY < 2 && framed.width >= content.bounds.width - 1,
            "level \(window.level.rawValue), page \(framed), window \(content.bounds.size)")
        record(
            "apps: with other sites kept, a link to one stays in the app",
            appManager?.routeLinkedNavigation(from: page, to: away) == false)
        func bar() -> CGFloat { content.bounds.height - page.webView.convert(page.webView.bounds, to: nil).maxY }
        page.load(away)
        await settle(.seconds(5)) { page.url == away && bar() > 20 }
        record(
            "apps: on another origin the hidden toolbar comes back, and the app is away",
            page.url == away && bar() > 20 && edited.isAway(page) && UrlField.displayText(for: page) == "localhost:\(served.port)",
            "bar \(bar()), \(UrlField.displayText(for: page))")
        page.load(home)
        await settle(.seconds(5)) { page.url == home && bar() < 2 }
        record(
            "apps: back on its own origin the toolbar hides again",
            page.url == home && bar() < 2 && !edited.isAway(page), "bar \(bar())")
        await settle(.seconds(3)) { (try? Data(contentsOf: icon)) != iconBefore }
        record("apps: a symbol icon redraws the launcher's icon", (try? Data(contentsOf: icon)) != iconBefore)
        await settle(.seconds(2)) {
            AppStorageLocation.loadDurable([WebApp].self, from: AppStorageLocation.file("apps.json"))?.first { $0.id == app.id } == apps.app(app.id)
        }
        let saved = AppStorageLocation.loadDurable([WebApp].self, from: AppStorageLocation.file("apps.json"))?.first { $0.id == app.id }
        record(
            "apps: the settings are saved",
            saved != nil && saved == apps.app(app.id) && saved?.floats == true && saved?.icon == .glyph("star.fill"))

        edited = apps.app(app.id) ?? edited
        edited.name = "Self-Test App Renamed"
        apps.update(edited)
        let renamed = apps.launcher(of: edited)
        let oldShim = shim()?.processIdentifier
        func moved() -> Bool {
            FileManager.default.fileExists(atPath: renamed.path) && !FileManager.default.fileExists(atPath: launcher.path)
                && shim()?.bundleURL?.path == renamed.path && shim()?.processIdentifier != oldShim
        }
        await settle(.seconds(6), until: moved)
        record(
            "apps: renaming moves the launcher, and the renamed one takes the Dock tile", moved(),
            "running \(shim()?.bundleURL?.path ?? "nil")")
        edited = apps.app(app.id) ?? edited
        edited.resetLook()
        apps.update(edited)
        record(
            "apps: Reset Look puts the window back",
            apps.app(app.id).map { !$0.floats && !$0.collapsed && $0.edgeInset == nil && !$0.keepsLinks } == true
                && window.level == .normal)

        // the exit animation never finishes while the display sleeps
        window.close()
        await settle(.seconds(5)) { apps.window(of: app) == nil && shim() == nil }
        record(
            "apps: closing the window quits the launcher", apps.window(of: app) == nil && shim() == nil,
            "launcher \(shim()?.processIdentifier.description ?? "quit")")

        apps.remove(app)
        await settle { apps.window(of: app) == nil }
        record(
            "apps: removing the app closes its window and deletes its launcher",
            apps.window(of: app) == nil && !apps.apps.contains { $0.id == app.id }
                && !FileManager.default.fileExists(atPath: renamed.path))
        try? await Task.sleep(for: .seconds(2))
        record(
            "apps: no launcher is ever opened after it was moved or deleted (no \"can't be found\" alert)",
            missingAppAlerts() <= alertsBefore, "alerts \(alertsBefore) → \(missingAppAlerts())")
        becomeKey(main)
    }

    /// stands in for the app a link is clicked in: runs each numbered command file it finds,
    /// handing the focus back the one way macOS lets another app come forward
    static let standIn = #"""
        ObjC.import('AppKit');
        function run(argv) {
          const app = $.NSApplication.sharedApplication;
          const pump = (s) => {
            const until = $.NSDate.dateWithTimeIntervalSinceNow(s);
            for (;;) {
              const e = app.nextEventMatchingMaskUntilDateInModeDequeue(Number.MAX_SAFE_INTEGER, until, $.NSDefaultRunLoopMode, true);
              if (e.isNil()) return;
              app.sendEvent(e);
            }
          };
          const fm = $.NSFileManager.defaultManager;
          const them = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(argv[0]));
          const bundle = $.NSURL.fileURLWithPath(argv[1]);
          const me = $.NSProcessInfo.processInfo.processIdentifier;
          app.setActivationPolicy($.NSApplicationActivationPolicyRegular);
          app.finishLaunching;
          const w = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer($.NSMakeRect(240, 240, 360, 240), 1, 2, false);
          const front = () => {
            for (let i = 0; i < 100 && $.NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != me; i++) {
              app.activate;
              pump(0.1);
            }
            w.makeKeyAndOrderFront(null);
            pump(1);
          };
          // the calls without a completion block: JXA can't take one back
          const ws = $.NSWorkspace.sharedWorkspace;
          const open = (url) => {
            app.yieldActivationToApplication(them);
            ws.openURLsWithApplicationAtURLOptionsConfigurationError($([url]), bundle, 0, $({}), null);
          };
          for (let n = 1; ; ) {
            const path = argv[2] + '/' + n;
            if (!fm.fileExistsAtPath(path)) { pump(0.05); continue; }
            const [verb, arg] = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(path, 4, null)).split(' ');
            if (verb === 'quit') return;
            if (verb === 'front') front();
            if (verb === 'plain' || verb === 'all') {
              app.yieldActivationToApplication(them);
              them.activateWithOptions(verb === 'all' ? 1 : 0);
            }
            if (verb === 'app') {
              app.yieldActivationToApplication(them);
              ws.launchApplicationAtURLOptionsConfigurationError(bundle, 0, $({}), null);
            }
            if (verb === 'link') open($.NSURL.URLWithString(arg));
            if (verb === 'file') open($.NSURL.fileURLWithPath(arg));
            $('').writeToFileAtomicallyEncodingError(path + '.done', true, 4, null);
            n++;
          }
        }
        """#
}
#endif
