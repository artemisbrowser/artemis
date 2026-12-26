// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

extension SelfTest {
    /// a damaged file set aside shows one notice over the sidebar's footer, for what was set aside since the last one
    static func testDamagedFiles(manager: TabManager) async {
        let notice = DamagedFiles.shared
        guard let window = BrowserWindows.shared.window(of: manager), let served = serveLoopback("<title>Damaged</title><input autofocus>")
        else { return record("damaged files: the window and its page are up", false) }
        setAssistive(true)
        defer {
            setAssistive(false)
            close(served.socket)
        }
        manager.isCommandBarVisible = false
        manager.isSidebarCollapsed = false
        let tab = manager.newTab(url: URL(string: "http://127.0.0.1:\(served.port)/")!, select: true)
        await settle(.seconds(15)) { tab.title == "Damaged" && !tab.isLoading }
        window.makeFirstResponder(tab.webView)
        let folder = AppStorageLocation.directory.appending(path: "selftest-damaged", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        /// damages `name` and loads it, returning where its copy goes
        func damage(_ name: String) async -> URL {
            let file = folder.appending(path: name), copy = file.appendingPathExtension("unreadable")
            try? Data("{".utf8).write(to: file)
            _ = AppStorageLocation.loadDurable([String].self, from: file)
            await settle { notice.kept.contains(copy) }
            return copy
        }
        // the hover text is the button's name
        let single = "One of Artemis's files was damaged, so something may be missing. Click to show the copy it kept."
        let several = "2 of Artemis's files were damaged, so something may be missing. Click to show the copies it kept."
        func shows(_ label: String) async -> Bool {
            await settle { labelled(label, in: window) != nil }
            return labelled(label, in: window) != nil
        }

        notice.close()
        let first = await damage("one.json"), one = await shows(single)
        let second = await damage("two.json"), two = await shows(several)
        let isPageFocused = (window.firstResponder as? NSView)?.isDescendant(of: tab.webView) == true
        record(
            "damaged files: two set aside share one notice, and the page keeps the keyboard",
            one && two && notice.kept == [first, second] && isPageFocused,
            "one \(one), two \(two), kept \(notice.kept.map(\.lastPathComponent)), page focused \(isPageFocused)")

        // the window's own close button has the same name
        func row(_ e: NSObject) -> CGFloat? { (e.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue.midY }
        let pill = labelled(several, in: window).flatMap(row)
        let cross = pill.flatMap { y in labelled("Close", in: window) { row($0).map { abs($0 - y) < 4 } == true } }
        let closed = cross?.perform(Selector(("accessibilityPerformPress"))) != nil
        await settle { labelled(several, in: window) == nil }
        let isGone = notice.kept.isEmpty && labelled(several, in: window) == nil
        let third = await damage("three.json"), back = await shows(single)
        record(
            "damaged files: after Close a file set aside later shows the notice again, for that file only",
            closed && isGone && back && notice.kept == [third], "pressed \(closed), closed \(isGone), back \(back), kept \(notice.kept.map(\.lastPathComponent))")

        let fourth = await damage("four.json")
        AppStorageLocation.discardUnreadable(of: folder.appending(path: "four.json"))
        await settle { !notice.kept.contains(fourth) }
        record("damaged files: a clear that deletes a copy takes it off the notice", notice.kept == [third], "\(notice.kept.map(\.lastPathComponent))")

        // Finder stays closed: what the workspace is asked to show is caught on the way
        let selector = #selector(NSWorkspace.activateFileViewerSelecting(_:))
        guard let method = class_getInstanceMethod(NSWorkspace.self, selector) else {
            return record("damaged files: the workspace call is there", false)
        }
        var asked: [[URL]] = []
        let caught: @convention(block) (NSWorkspace, NSArray) -> Void = { _, urls in asked.append(urls as? [URL] ?? []) }
        let real = method_setImplementation(method, imp_implementationWithBlock(caught))
        defer { method_setImplementation(method, real) }
        let fifth = await damage("five.json")
        _ = await shows(several)
        let pressed = await tapLabelled(several, in: window)
        await settle { !asked.isEmpty && notice.kept.isEmpty }
        record(
            "damaged files: a click hands Finder exactly the copies, all on disk, and closes the notice",
            pressed && asked == [[third, fifth]] && notice.kept.isEmpty && asked.joined().allSatisfy { FileManager.default.fileExists(atPath: $0.path) },
            "pressed \(pressed), asked \(asked.map { $0.map(\.lastPathComponent) }), kept \(notice.kept.count)")
        notice.close()
        manager.close(tab)
        await testBadRecordOnce(in: folder)
    }

    /// the notice comes once for a bad record, whose original stays in the copy while the good ones are saved without it
    private static func testBadRecordOnce(in folder: URL) async {
        let notice = DamagedFiles.shared
        func written() async { await withCheckedContinuation { done in AppStorageLocation.enqueueDurable { done.resume() } } }
        /// loads `rows` twice, as two launches do, with a copy that can or can't be kept
        func twice(_ name: String, _ rows: Any, isKept: Bool = true, load: (URL) -> Int) async {
            let file = folder.appending(path: name), copy = file.appendingPathExtension("unreadable")
            let data = (try? JSONSerialization.data(withJSONObject: rows)) ?? Data()
            try? data.write(to: file)
            if !isKept { try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) }
            let first = load(file)
            await written()
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            guard isKept else {
                return record("damaged files: \(name), with no copy kept the file stays as it was", first == 1 && (try? Data(contentsOf: file)) == data)
            }
            await settle { notice.kept.contains(copy) }
            let isShown = notice.kept.contains(copy)
            notice.close()
            let second = load(file)
            await written()
            try? await Task.sleep(for: .milliseconds(300))
            record(
                "damaged files: \(name), a bad record is mentioned once and its original kept",
                isShown && first == 1 && second == 1 && notice.kept.isEmpty && (try? Data(contentsOf: copy)) == data,
                "shown \(isShown), good \(first) then \(second), again \(notice.kept.map(\.lastPathComponent))")
            notice.close()
        }
        func json(_ value: some Encodable) -> Any { (try? JSONEncoder().encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [] }
        // as a newer version might write one
        let newer: [String: Any] = ["id": 7, "kind": "newer"]
        let boosts = (json([Boost(host: "once.selftest.example", css: "body { color: red }")]) as? [Any] ?? []) + [newer]
        func loadBoosts(_ file: URL) -> Int { AppStorageLocation.loadRows([Boost].self, from: file)?.count ?? 0 }
        await twice("boosts.json", boosts, load: loadBoosts)
        await twice("uncopied.json", boosts, isKept: false, load: loadBoosts)
        let exceptions: [String: Any] = [
            "once.selftest.example": ["blob": Data("blob".utf8).base64EncodedString(), "expires": Date.now.timeIntervalSinceReferenceDate + 86_400],
            "newer.selftest.example": newer,
        ]
        await twice("certificates.json", exceptions) { file in
            let trust = CertificateTrust(fileURL: file, strictURL: folder.appending(path: "strict.json"))
            return ["once", "newer"].filter { trust.hasException(for: "\($0).selftest.example") }.count
        }
    }
}
#endif
