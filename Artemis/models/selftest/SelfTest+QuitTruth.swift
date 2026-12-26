// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// asks the app to close, answers the question if one comes with Cancel; its words, "" when nothing was asked
    private static func askToQuit() async -> (words: String, reply: NSApplication.TerminateReply?, took: Duration) {
        var reply: NSApplication.TerminateReply?, took = Duration.zero
        RunLoop.main.add(Timer(timeInterval: 0, repeats: false) { _ in
            MainActor.assumeIsolated {
                let start = ContinuousClock.now
                reply = AppDelegate.shared?.applicationShouldTerminate(NSApp)
                took = ContinuousClock.now - start
            }
        }, forMode: .common)
        await settle(.seconds(15)) { reply != nil || NSApp.modalWindow != nil }
        guard let window = NSApp.modalWindow else { return ("", reply, took) }
        func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
            view.map { ($0 as? V).map { [$0] } ?? $0.subviews.flatMap { views(type, in: $0) } } ?? []
        }
        let words = views(NSTextField.self, in: window.contentView).map(\.stringValue).filter { !$0.isEmpty }.joined(separator: " | ")
        views(NSButton.self, in: window.contentView).first { $0.title == "Cancel" }?.performClick(nil)
        await settle(.seconds(10)) { reply != nil }
        return (words, reply, took)
    }

    private static func refuse(_ files: Set<URL>) {
        let failure: @Sendable (URL) -> (any Error)? = { files.contains($0) ? CocoaError(.fileWriteOutOfSpace) : nil }
        AppStorageLocation.enqueueDurableNow { AppStorageLocation.writeFailure = files.isEmpty ? nil : failure }
        if files.isEmpty { _ = AppStorageLocation.retryUnsavedNow() }
    }

    private static func allow(_ writes: Bool, in folder: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: writes ? 0o755 : 0o555], ofItemAtPath: folder.path)
    }

    /// the quit question asks about everything a quit would lose or leave behind, in words that are true
    static func testQuitTruth(manager: TabManager) async {
        var replies: [NSApplication.TerminateReply?] = [], took = Duration.zero
        for _ in 0..<20 {
            let answer = await askToQuit()
            replies.append(answer.reply)
            took += answer.took
        }
        record("quit truth: with nothing owed the app closes and asks nothing", replies.allSatisfy { $0 == .terminateNow }, "in \(took / 20)")
        await quitWithEasel(manager: manager)
        await quitAfterClear(manager: manager)
        let after = await askToQuit()
        record("quit truth: the group leaves nothing owed", after.reply == .terminateNow, after.words)
    }

    private static func quitWithEasel(manager: TabManager) async {
        let folder = EaselPages.folder(of: manager.currentProfile)
        guard let service = Addons.easels, let id = service.create(in: folder)?.id else { return record("quit truth: an easel to edit", false) }
        let easel = folder.appendingPathComponent(id)
        func link(_ name: String) -> URL { URL(string: "https://\(name).quittruth.example/")! }
        func holds(_ name: String) -> Bool {
            (try? String(contentsOf: easel.appendingPathComponent("easel.json"), encoding: .utf8))?.contains("\(name).quittruth") == true
        }
        var asked = Duration.zero, flushed = Duration.zero, landed = 0
        for round in 0..<20 {
            _ = service.addLink(link("round\(round)"), to: id, in: folder)
            let answer = await askToQuit()
            if holds("round\(round)") { landed += 1 }
            let start = ContinuousClock.now
            Addons.capture?.flushAll()
            service.flushAll()
            asked += answer.took
            flushed += ContinuousClock.now - start
        }
        record(
            "quit truth: an easel's last edits are on disk before the app answers", landed == 20,
            "\(landed) of 20; a quit's saves took \(asked / 20) in the question and \(flushed / 20) after it")

        allow(false, in: easel)
        _ = service.addLink(link("refused"), to: id, in: folder)
        let refused = await askToQuit()
        allow(true, in: easel)
        record(
            "quit truth: an easel that can't be saved holds the quit back, as any lost change does",
            refused.reply == .terminateCancel && refused.words.contains("Some changes couldn't be saved")
                && refused.words.contains("Artemis couldn't write to disk. If you quit now, recent changes will be lost."),
            refused.words.isEmpty ? "asked nothing" : refused.words)
        let again = await askToQuit()
        record(
            "quit truth: once the easel can be saved the next quit saves it and asks nothing", again.reply == .terminateNow && holds("refused"),
            again.words)
        service.delete(id, in: folder)
        try? FileManager.default.removeItem(at: easel)
    }

    private static func quitAfterClear(manager: TabManager) async {
        let profile = manager.createProfile(name: "SelfTest Quit Truth", icon: "trash")
        defer { manager.deleteProfile(profile) }
        profile.history.record(url: URL(string: "https://cleared.quittruth.example/")!, title: "Cleared")
        profile.history.saveNow()
        refuse([profile.history.fileURL])
        await PrivacyCleaner.clear([.history], range: .all, in: profile, manager: manager)
        let cleared = await askToQuit()
        record(
            "quit truth: a history clear the disk refused is said to come back, not as a lost change",
            cleared.words.contains("Some things you cleared couldn't be erased")
                && cleared.words.contains("Your disk is full. If you quit now, what you cleared will be back next time, and changes since then may be lost."),
            cleared.words)
        profile.archive.add(id: UUID(), url: URL(string: "https://changed.quittruth.example/")!, title: "Changed", spaceName: "", name: nil, isManual: false)
        refuse([profile.history.fileURL, profile.archive.fileURL])
        profile.archive.saveNow()
        let both = await askToQuit()
        record(
            "quit truth: with changes lost too, both are said",
            both.words.contains("Some changes couldn't be saved")
                && both.words.contains("changes made since it filled up will be lost. What you cleared will be back too."),
            both.words)
        refuse([])
    }

    /// "Cleared" is said once every file a clear touches is done
    static func testClearedTruth(manager: TabManager) async {
        let profile = manager.createProfile(name: "SelfTest Cleared Truth", icon: "trash")
        let page = URL(string: "https://closed.clearedtruth.example/")!
        func add(isManual: Bool) {
            profile.archive.add(id: UUID(), url: page, title: "Closed", spaceName: "", name: nil, isManual: isManual)
            profile.archive.saveNow()
        }
        func outcome(_ targets: ClearTargets, _ range: ClearRange) async -> ClearTargets {
            await PrivacyCleaner.clear(targets, range: range, in: profile, manager: manager)
        }
        add(isManual: true)
        refuse([profile.archive.fileURL])
        let closed = await outcome([.history], .hour)
        refuse([])
        TabNameStore.shared.setGenerated("Generated", for: page)
        TabNameStore.shared.saveNow()
        refuse([AppStorageLocation.file("tabnames.json")])
        let names = await outcome([.history], .all)
        refuse([])
        record(
            "cleared truth: history isn't cleared while tabs closed by hand, or names made from pages, are still on disk",
            closed == [.history] && names == [.history], "closed tabs \(closed.names), names \(names.names)")

        profile.certificateTrust.noteStrictTransport("max-age=31536000", host: "clearedtruth.example", ephemeral: false)
        ExternalSchemes.allow(site: "clearedtruth.example", scheme: "zoommtg", in: profile.id)
        var consents: [Bool] = []
        for file in [profile.file("strict-transport.json"), AppStorageLocation.file("external-schemes.json")] {
            refuse([file])
            consents.append(await outcome([.permissions], .all) == [.permissions])
            refuse([])
        }
        record(
            "cleared truth: nor site permissions while the sites that need https, or the apps allowed, are", consents == [true, true], "\(consents)")

        let chat = AgentChat(id: UUID(), name: "Chat", space: UUID(), updated: Date(), entries: [])
        AgentChats.shared.save(chat, in: profile)
        let chats = AgentChats.folder(profile), file = chats.appending(path: "\(chat.id.uuidString).json")
        AppStorageLocation.enqueueDurableNow {}
        allow(false, in: chats)
        let kept = await outcome([.agentChats], .hour)
        let isThere = FileManager.default.fileExists(atPath: file.path)
        allow(true, in: chats)
        AppStorageLocation.retryUnsavedNow()
        let isGone = !FileManager.default.fileExists(atPath: file.path)
        record(
            "cleared truth: an agent chat that can't be deleted is said, and deleted by the next try",
            isThere && kept == [.agentChats] && isGone, "there \(isThere), said \(kept.names), gone \(isGone)")

        let space = Space(name: "SelfTest Cleared Truth", icon: "trash", profileID: profile.id)
        manager.spaces.append(space)
        let tab = manager.newTab(url: nil, select: false, in: space, opensBar: false)
        let states = AppStorageLocation.directory.appending(path: "tabstate"), state = states.appending(path: "\(tab.id.uuidString).state")
        TabStateStore.save(Data("state".utf8), for: tab.id, immediately: true)
        allow(false, in: states)
        let back = await outcome([.history], .all)
        allow(true, in: states)
        AppStorageLocation.retryUnsavedNow()
        let isStateGone = !FileManager.default.fileExists(atPath: state.path)
        record(
            "cleared truth: nor history while a tab's back and forward list is", back == [.history] && isStateGone,
            "said \(back.names), then gone \(isStateGone)")
        manager.close(tab, files: false)
        manager.spaces.removeAll { $0 === space }

        // each saved twice, so the first save is the backup of the second
        func backup(_ file: URL) -> String { (try? String(contentsOf: file.appendingPathExtension("bak"), encoding: .utf8)) ?? "" }
        for _ in 0..<2 {
            profile.history.record(url: page, title: "Closed")
            profile.inputHistory.recordSearch("clearedtruth search")
            profile.history.saveNow()
            profile.inputHistory.saveNow()
        }
        let held = backup(profile.history.fileURL).contains("clearedtruth") && backup(profile.inputHistory.fileURL).contains("clearedtruth")
        profile.history.forget { $0.url == page }
        await settle(.seconds(5)) { (try? String(contentsOf: profile.history.fileURL, encoding: .utf8))?.contains("clearedtruth") == false }
        await outcome([.history], .hour)
        await settle(.seconds(5)) {
            (try? String(contentsOf: profile.inputHistory.fileURL, encoding: .utf8))?.contains("clearedtruth") == false
        }
        let left = [profile.history.fileURL, profile.inputHistory.fileURL].filter { backup($0).contains("clearedtruth") }.map(\.lastPathComponent)
        record("cleared truth: a forgotten visit and a cleared search leave no backup holding them", held && left.isEmpty, "backed up \(held), left in \(left)")
        await savesInTurn()

        try? Data("{ torn".utf8).write(to: profile.archive.fileURL)
        try? FileManager.default.removeItem(at: profile.archive.fileURL.appendingPathExtension("bak"))
        _ = AppStorageLocation.loadRows([ArchiveEntry].self, from: profile.archive.fileURL)
        let folder = Profile.directory(for: profile.id).path + "/"
        func isNamed() -> Bool { DamagedFiles.shared.kept.contains { $0.path.hasPrefix(folder) } }
        await settle { isNamed() }
        let was = isNamed()
        manager.deleteProfile(profile)
        record("cleared truth: a deleted profile's damaged files are no longer offered", was && !isNamed(), "offered \(was), then \(isNamed())")
        DamagedFiles.shared.close()
    }

    /// a save made while the one after a forget is still being encoded
    private static func savesInTurn() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "savesinturn-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = HistoryStore(fileURL: folder.appending(path: "history.json"), entries: [])
        let input = InputHistory(fileURL: folder.appending(path: "input.json"))
        for number in 0..<4000 {
            history.record(url: URL(string: "https://kept.selftest.example/\(number)")!, title: "Kept \(number)")
            input.record(input: "kept \(number)", key: "https://kept.selftest.example/\(number)")
        }
        let page = URL(string: "https://savesinturn.selftest.example/")!
        var held: [Bool] = [], left: [Bool] = []
        func round(_ file: URL, wait: Duration, save: () -> Void, forget: () -> Void) async {
            func has(_ file: URL) -> Bool { (try? String(contentsOf: file, encoding: .utf8))?.contains("savesinturn") == true }
            save()
            held.append(has(file))
            forget()
            try? await Task.sleep(for: wait)
            save()
            left.append(has(file) || has(file.appendingPathExtension("bak")))
        }
        for late in [5, 15, 30, 60] {
            history.record(url: page, title: "Gone")
            await round(history.fileURL, wait: .milliseconds(1000 + late)) { history.saveNow() } forget: { history.forget { $0.url == page } }
            input.recordSearch("savesinturn")
            await round(folder.appending(path: "input.json"), wait: .milliseconds(2000 + late)) { input.saveNow() } forget: { input.forgetSearch("savesinturn") }
        }
        record(
            "cleared truth: a save right behind a forget's keeps no backup of what was forgotten",
            held.allSatisfy { $0 } && !left.contains(true), "backed up \(held), left \(left)")
    }
}
#endif
