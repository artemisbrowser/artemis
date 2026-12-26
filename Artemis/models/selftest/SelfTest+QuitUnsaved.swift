// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import Sparkle
import WebKit

extension SelfTest {
    /// a quit while changes can't be saved, with the disk's failures posed through `writeFailure`
    static func testQuitUnsaved(manager: TabManager) async {
        guard let delegate = AppDelegate.shared,
            let served = serveLoopback("<html><title>Quit page</title><body>A page to come back to</body></html>")
        else { return record("quit unsaved: the app delegate and the page are there", false) }
        defer { close(served.socket) }
        // the question for one would hold the run
        guard StorageNotice.shared.shown == nil else { return record("quit unsaved: no save is failing before the first quit", false) }
        func page(_ name: String) -> URL { URL(string: "http://127.0.0.1:\(served.port)/\(name)")! }
        func fail(_ error: CocoaError.Code?) {
            AppStorageLocation.enqueueDurableNow {
                AppStorageLocation.writeFailure = error.map { code in { _ in CocoaError(code) } }
            }
        }
        /// runs `send` from the run loop, so this test goes on behind the question
        func fromRunLoop(_ send: @escaping @MainActor () -> Void) {
            RunLoop.main.add(Timer(timeInterval: 0, repeats: false) { _ in MainActor.assumeIsolated(send) }, forMode: .common)
        }
        func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
            view.map { ($0 as? V).map { [$0] } ?? $0.subviews.flatMap { views(type, in: $0) } } ?? []
        }
        func question() async -> NSWindow? {
            await settle(.seconds(10)) { NSApp.modalWindow != nil }
            return NSApp.modalWindow
        }
        func words(_ window: NSWindow?) -> Set<String> {
            Set(views(NSTextField.self, in: window?.contentView).map(\.stringValue).filter { !$0.isEmpty })
        }
        func press(_ title: String, in window: NSWindow?) async {
            views(NSButton.self, in: window?.contentView).first { $0.title == title }?.performClick(nil)
            await settle(.seconds(10)) { NSApp.modalWindow == nil }
        }
        /// what AppKit is told when it asks whether the app may close
        var reply: NSApplication.TerminateReply?
        func ask() {
            reply = nil
            fromRunLoop { reply = delegate.applicationShouldTerminate(NSApp) }
        }
        let title = "Some changes couldn't be saved"
        let full = "Your disk is full. If you quit now, changes made since it filled up will be lost."
        let other = "Artemis couldn't write to disk. If you quit now, recent changes will be lost."

        let driven = manager.newTab(url: page("driven"), select: false)
        driven.agentName = "Agent"
        driven.lastAccessed = .distantPast
        let start = ContinuousClock.now
        let silent = delegate.applicationShouldTerminate(NSApp)
        let kept = SessionStore.load()?.spaces.flatMap(\.tabs).first { $0.id == driven.id }?.lastAccessed
        driven.agentName = nil
        record(
            "quit unsaved: a tab the agent holds is saved as just used, so it isn't archived early",
            kept.map { $0.timeIntervalSinceNow > -60 } == true, "\(kept.map { "\($0)" } ?? "not saved")")
        record(
            "quit unsaved: with everything saved the app closes and asks nothing",
            silent == .terminateNow && NSApp.modalWindow == nil, "\(silent.rawValue) in \(ContinuousClock.now - start)")

        // a retry an earlier group left queued holds back this one's
        await settle(.seconds(35)) {
            var queued = false
            AppStorageLocation.enqueueDurableNow { queued = AppStorageLocation.isRetryQueued }
            return !queued
        }
        AppStorageLocation.enqueueDurableNow { AppStorageLocation.retryBase = 0.5 }
        defer { AppStorageLocation.enqueueDurableNow { AppStorageLocation.retryBase = 30 } }
        manager.newTab(url: page("changed-while-full"), select: true)
        fail(.fileWriteOutOfSpace)
        ask()
        await settle(.seconds(10)) { reply != nil || NSApp.modalWindow != nil }
        guard let first = NSApp.modalWindow else {
            fail(nil)
            return record("quit unsaved: a full disk asks before closing", false, "reply \(reply?.rawValue ?? 99)")
        }
        let buttons = views(NSButton.self, in: first.contentView).filter { !$0.title.isEmpty }
        record(
            "quit unsaved: a full disk asks before closing, in its own words, and Return means Cancel",
            words(first).isSuperset(of: [title, full]) && Set(buttons.map(\.title)) == ["Cancel", "Quit Anyway"]
                && first.defaultButtonCell?.title == "Cancel",
            "\(words(first)), \(buttons.map(\.title))")
        _ = NSRunningApplication.current.terminate()
        try? await Task.sleep(for: .seconds(1))
        let shown = NSApp.windows.filter { $0.isVisible && !words($0).isDisjoint(with: [title]) }
        record("quit unsaved: a second quit adds no second question", NSApp.modalWindow === first && shown.count == 1, "\(shown.count)")
        await press("Cancel", in: first)
        let after = manager.newTab(url: page("opened-after-cancel"), select: true)
        await after.settle()
        record(
            "quit unsaved: Cancel keeps the browser whole and in use",
            reply == .terminateCancel && !BrowserWindows.shared.quitting && after.title == "Quit page"
                && manager.selectedTab === after,
            "reply \(reply?.rawValue ?? 99), quitting \(BrowserWindows.shared.quitting), page \(after.title)")

        ask()
        await press("Quit Anyway", in: await question())
        record(
            "quit unsaved: Quit Anyway closes at once",
            reply == .terminateNow && NSApp.modalWindow == nil, "reply \(reply?.rawValue ?? 99)")

        // log out, restart and shut down each send the quit event with their reason
        for (name, reason) in [("log out", kAELogOut), ("restart", kAEShowRestartDialog), ("shut down", kAEShowShutdownDialog)] {
            var status: Int32?
            fromRunLoop {
                let event = NSAppleEventDescriptor(
                    eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
                    targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
                    transactionID: AETransactionID(kAnyTransactionID))
                event.setAttribute(NSAppleEventDescriptor(enumCode: OSType(reason)), forKeyword: AEKeyword(kAEQuitReason))
                let answer = try? event.sendEvent(options: .waitForReply, timeout: 20)
                status = answer?.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0
            }
            let up = await question()
            let asked = words(up).contains(title)
            await press("Cancel", in: up)
            await settle { status != nil }
            record(
                "quit unsaved: a \(name) asks too, and Cancel tells macOS the user cancelled",
                asked && status == Int32(userCanceledErr), "asked \(asked), status \(status.map(String.init) ?? "none")")
        }

        // the update's relaunch: Sparkle quits the app, and each later press asks it to again
        let updates = Updates.shared
        var retries = 0
        updates.offer("9.9.9", channel: nil, downloaded: true) { _ in }
        updates.showInstallingUpdate(withApplicationTerminated: false) {
            retries += 1
            fromRunLoop { _ = NSRunningApplication.current.terminate() }
        }
        fromRunLoop { _ = NSRunningApplication.current.terminate() }
        let relaunch = await question()
        let relaunchAsked = words(relaunch).contains(title)
        await press("Cancel", in: relaunch)
        let waits = updates.flow == .ready("9.9.9")
        updates.updateAndRestart()
        let again = await question()
        let askedAgain = words(again).contains(title)
        await press("Cancel", in: again)
        updates.dismissUpdateInstallation()
        record(
            "quit unsaved: an update's relaunch asks too, and after Cancel its button relaunches again",
            relaunchAsked && waits && retries == 1 && askedAgain,
            "asked \(relaunchAsked), ready \(waits), retries \(retries), asked again \(askedAgain)")

        // nothing is at the path, so a quit that went through would open nothing
        let idle = updates.flow, freed = UpdateFlow.misplaced(.released(FileManager.default.temporaryDirectory.appending(path: "selftest-no-such.app")))
        updates.pose(freed)
        fromRunLoop { updates.act() }
        let into = await question()
        let intoAsked = words(into).contains(title)
        await press("Cancel", in: into)
        await settle { updates.flow == freed }
        record(
            "quit unsaved: a relaunch into the real copy asks too, and after Cancel is still offered, not an update",
            intoAsked && updates.flow == freed, "asked \(intoAsked), \(updates.flow)")
        updates.pose(idle)

        // `.diskFull` holds until every write has landed
        fail(nil)
        await settle(.seconds(15)) { StorageNotice.shared.failure == nil }
        let landed = StorageNotice.shared.failure == nil
        ask()
        await settle { reply != nil }
        let session = (try? String(contentsOf: SessionStore.fileURL, encoding: .utf8)) ?? ""
        record(
            "quit unsaved: after Cancel the saves are retried by themselves, and once they land a quit asks nothing",
            landed && reply == .terminateNow && session.contains("opened-after-cancel"),
            "landed \(landed), reply \(reply?.rawValue ?? 99), saved \(session.contains("opened-after-cancel"))")

        let incognito = await Scripting.openWindow(incognito: true)
        await incognito?.newTab(url: page("private-page"), select: true).settle()
        manager.newTab(url: page("shown-page"), select: true)
        fail(.fileWriteNoPermission)
        ask()
        let refused = await question()
        record(
            "quit unsaved: a write refused for another reason says so",
            words(refused).isSuperset(of: [title, other]), "\(words(refused))")
        await press("Cancel", in: refused)
        fail(nil)
        await settle(.seconds(15)) { StorageNotice.shared.failure == nil }
        let files = FileManager.default.enumerator(at: SessionStore.fileURL.deletingLastPathComponent(), includingPropertiesForKeys: nil)?
            .allObjects as? [URL] ?? []
        func holding(_ name: String) -> [String] {
            files.filter { (try? Data(contentsOf: $0))?.range(of: Data(name.utf8)) != nil }.map(\.lastPathComponent)
        }
        record(
            "quit unsaved: what waited to be saved holds nothing of an incognito window",
            incognito != nil && !holding("shown-page").isEmpty && holding("private-page").isEmpty,
            "normal page in \(holding("shown-page")), private in \(holding("private-page"))")
        incognito.flatMap { BrowserWindows.shared.window(of: $0) }?.close()

        let index = manager.currentProfile.pageIndex
        await index.record(url: page("cleared"), title: "Cleared", body: "selftest axolotl ledger")
        FullTextIndex.clearFails = true
        await index.forget([page("cleared")])
        ask()
        await settle(.seconds(10)) { reply != nil || NSApp.modalWindow != nil }
        let asked = words(NSApp.modalWindow)
        if NSApp.modalWindow != nil { await press("Cancel", in: NSApp.modalWindow) }
        record(
            "quit unsaved: cleared page text still on disk, which the next launch erases, asks nothing",
            asked.isEmpty && reply == .terminateNow, "\(asked), reply \(reply?.rawValue ?? 99)")
        FullTextIndex.clearFails = false
        FullTextIndex.settleNow()
        for tab in manager.currentSpace.tabs where tab.url?.port == Int(served.port) { manager.close(tab) }
    }
}
#endif
