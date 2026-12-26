// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SQLite3

extension SelfTest {
    /// a clear or forget the disk refuses is answered as a failure, hidden from search and tried again, at a quit too
    static func testClearFailures(manager: TabManager) async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-owed-\(UUID().uuidString).sqlite")
        defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + end) } }
        let index = FullTextIndex(fileURL: file)
        let page = { (name: String) in URL(string: "https://\(name).owed.selftest.example/")! }
        await index.record(url: page("gone"), title: "Gone", body: "selftest marmoset ledger")
        await index.record(url: page("hour"), title: "Hour", body: "selftest pangolin ledger")
        await index.record(url: page("old"), title: "Old", body: "selftest ocelot ledger", visited: .now - 86_400)

        // another connection's write lock refuses every delete, as a full disk does
        var other: OpaquePointer?
        defer { sqlite3_close_v2(other) }
        let locked = sqlite3_open_v2(file.path, &other, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK
            && sqlite3_exec(other, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK
        let forgot = await index.forget([page("gone")])
        let cleared = await index.clear(since: .now - 3600)
        let (goneHits, hourHits) = (await index.search("marmoset").count, await index.search("pangolin").count)
        let leads = (gone: await index.lead(of: page("gone"), limit: 40), hour: await index.lead(of: page("hour"), limit: 40))
        let oldLead = await index.lead(of: page("old"), limit: 40)
        await index.record(url: page("kept"), title: "Kept", body: "selftest quoll ledger")
        sqlite3_exec(other, "ROLLBACK;", nil, nil, nil)
        await index.record(url: page("after"), title: "After", body: "selftest numbat ledger")
        FullTextIndex.settleNow()
        func rows(_ word: String) -> Int {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(other, "SELECT count(*) FROM pages WHERE body LIKE '%\(word)%';", -1, &statement, nil) == SQLITE_OK,
                sqlite3_step(statement) == SQLITE_ROW
            else { return -1 }
            return Int(sqlite3_column_int(statement, 0))
        }
        let left = ["marmoset", "pangolin", "ocelot", "numbat"].map(rows)
        record("clear failures: page text that can't be erased is reported", locked && !forgot && !cleared, "locked \(locked), forget \(forgot), clear \(cleared)")
        record(
            "clear failures: page text waiting to be erased is not found", goneHits == 0 && hourHits == 0, "\(goneHits) and \(hourHits) hits")
        record(
            "clear failures: nor read by Tidy Tabs, while an older page still is", leads == (nil, nil) && oldLead != nil,
            "forgotten \(leads.gone ?? "none"), last hour \(leads.hour ?? "none"), older \(oldLead ?? "none")")
        record("clear failures: a quit erases what is owed, and nothing older or newer", left == [0, 0, 1, 1], "rows left \(left)")

        let profile = manager.createProfile(name: "SelfTest Owed", icon: "trash")
        defer { manager.deleteProfile(profile) }
        profile.history.record(url: page("visit"), title: "Visit")
        profile.history.saveNow()
        profile.archive.add(id: UUID(), url: page("archived"), title: "Archived", spaceName: "SelfTest", name: nil, isManual: false)
        profile.archive.saveNow()
        let files = [profile.history.fileURL, profile.archive.fileURL]
        func onDisk() -> [Bool] {
            files.map { file in
                ["", ".bak"].contains { (try? String(contentsOfFile: file.path + $0, encoding: .utf8))?.contains("owed.selftest.example") == true }
            }
        }
        let before = onDisk()
        AppStorageLocation.enqueueDurableNow {
            AppStorageLocation.writeFailure = { files.contains($0) ? CocoaError(.fileWriteOutOfSpace) : nil }
        }
        let failed = await PrivacyCleaner.clear([.history, .archive], range: .all, in: profile, manager: manager)
        let during = onDisk()
        AppStorageLocation.enqueueDurableNow { AppStorageLocation.writeFailure = nil }
        AppStorageLocation.retryUnsavedNow()
        let after = onDisk()
        let again = await PrivacyCleaner.clear([.history, .archive], range: .all, in: profile, manager: manager)
        record(
            "clear failures: history and the archive still on disk are reported", before == [true, true] && failed == [.history, .archive] && again.isEmpty,
            "on disk \(before), failed \(failed.rawValue), then \(again.rawValue)")
        record("clear failures: and gone once the disk takes a write", during == [true, true] && after == [false, false], "\(during), then \(after)")

        await profile.pageIndex.record(url: page("indexed"), title: "Indexed", body: "selftest wombat ledger")
        FullTextIndex.clearFails = true
        setAssistive(true)
        defer { setAssistive(false) }
        SettingsView.open(.search)
        // disabled, so not pressable, until the pane has counted the pages
        var pressed = false
        for _ in 0..<40 where !pressed {
            pressed = await tapLabelled("Erase Index")
            if !pressed { try? await Task.sleep(for: .seconds(0.25)) }
        }
        let line = "Couldn't clear page text yet. It's still on this Mac, hidden from search. Artemis will try again next time it opens."
        func isShown() -> Bool { labelled(line, by: ["accessibilityLabel", "accessibilityValue"]) != nil }
        await settle(.seconds(10)) { isShown() }
        record("clear failures: Erase Index says when the text couldn't be erased", pressed && isShown(), "pressed \(pressed), shown \(isShown())")
        FullTextIndex.clearFails = false
        FullTextIndex.settleNow()
        NSApp.windows.first { $0.isVisible && $0.title == SettingsPane.search.rawValue }?.close()
    }
}
#endif
