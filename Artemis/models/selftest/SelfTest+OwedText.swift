// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SQLite3
import WebKit

extension SelfTest {
    /// page text the disk refused to erase, after the app died without a quit
    static func testOwedText(manager: TabManager) async {
        let defaults = UserDefaults.standard, home = manager.currentSpace, wasIndexing = defaults.object(forKey: FullTextIndex.enabledKey)
        defaults.set(false, forKey: FullTextIndex.enabledKey)
        let profile = manager.createProfile(name: "SelfTest Owed Text", icon: "trash")
        let space = Space(name: "SelfTest Owed Text", icon: "trash", profileID: profile.id)
        manager.spaces.append(space)
        let file = profile.file("pagetext.sqlite"), key = "pageTextOwed.\(profile.id.uuidString)/pagetext.sqlite"
        func page(_ name: String) -> URL { URL(string: "https://owedtext.selftest.example/\(name)")! }
        let words = ["gone": "owedgone", "again": "owedagain", "hour": "owedhour", "old": "owedold"]
        let died = FullTextIndex(fileURL: file)
        for (name, word) in words {
            await died.record(url: page(name), title: "Title \(name)", body: "\(word) ledger", visited: name == "hour" ? .now : .now - 172_800)
        }

        // another connection's write lock refuses every delete, as a full disk does
        var other: OpaquePointer?
        let locked = sqlite3_open_v2(file.path, &other, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK
            && sqlite3_exec(other, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK
        let forgot = await died.forget([page("gone"), page("again")]), cleared = await died.clear(since: .now - 3600)
        let left = defaults.data(forKey: key), readable = left.map { String(decoding: $0, as: UTF8.self).lowercased() } ?? ""
        await died.close()
        left.map { defaults.set($0, forKey: key) }
        record(
            "owed text: what couldn't be erased is on record for the next launch, with no address, title or word of it",
            locked && !forgot && !cleared && left != nil && !["owed", "selftest.example", "title"].contains(where: readable.contains),
            "refused \(!forgot && !cleared), \(left?.count ?? 0) bytes")

        // the profile opens its own index only now, as a launch does
        let index = profile.pageIndex
        var bar: [String] = []
        for (name, word) in words where await !index.search(word, limit: 4).isEmpty { bar.append(name) }
        record("owed text: after a crash the command bar finds none of it", bar == ["old"], "\(bar.sorted())")
        var recalled: Set<String> = []
        if let query = RecallQuery.parse("i read " + words.values.joined(separator: " ")) {
            recalled = Set(await HistoryRecall.find(query, entries: [], hiding: [], index: index).map(\.url.lastPathComponent))
        }
        record("owed text: nor do the Library and a question about history", recalled == ["old"], "\(recalled.sorted())")

        var tabs: [String: BrowserTab] = [:]
        for name in words.keys {
            let tab = manager.newTab(url: nil, select: false, in: space, opensBar: false)
            tab.webView.loadHTMLString("<title>\(name)</title>", baseURL: page(name))
            await settle { tab.url == page(name) && !tab.isLoading }
            tabs[name] = tab
        }
        await agentsFindNone(of: words, tabs: tabs, in: space)
        for tab in tabs.values { manager.close(tab, files: false) }
        var leads: [String] = []
        for name in words.keys where await index.lead(of: page(name), limit: 40) != nil { leads.append(name) }
        record("owed text: nor does Tidy Tabs read it", leads == ["old"], "\(leads.sorted())")

        sqlite3_exec(other, "ROLLBACK;", nil, nil, nil)
        await index.record(url: page("again"), title: "Again", body: "owedfresh ledger")
        await manager.purgeLockablePageText()
        func rows(_ word: String) -> Int {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(other, "SELECT count(*) FROM pages WHERE body LIKE '%\(word)%';", -1, &statement, nil) == SQLITE_OK,
                sqlite3_step(statement) == SQLITE_ROW
            else { return -1 }
            return Int(sqlite3_column_int(statement, 0))
        }
        let kept = ["owedgone", "owedagain", "owedhour", "owedold", "owedfresh"].map(rows)
        let isFound = await index.search("owedfresh").count == 1
        record(
            "owed text: the launch erases it and drops the record; a page read again since stays, and is found",
            kept == [0, 0, 0, 1, 1] && isFound && defaults.object(forKey: key) == nil,
            "rows \(kept), found \(isFound), record \(defaults.object(forKey: key) == nil ? "gone" : "left")")

        sqlite3_exec(other, "BEGIN IMMEDIATE;", nil, nil, nil)
        await index.forget((0..<3000).map { page("many\($0)") })
        let many = defaults.data(forKey: key)?.count
        sqlite3_exec(other, "ROLLBACK;", nil, nil, nil)
        await index.forget([])
        record("owed text: a long list of pages is kept as a range", many.map { $0 < 1000 } == true, "\(many ?? 0) bytes")
        await index.close()
        defaults.set(Data("torn".utf8), forKey: key)
        let torn = FullTextIndex(fileURL: file)
        let hits = await torn.search("ledger").count, erased = await torn.forget([]), count = await torn.count()
        record(
            "owed text: a record that can't be read owes the whole index", hits == 0 && erased && count == 0 && defaults.object(forKey: key) == nil,
            "\(hits) hits, \(count) pages left")
        await torn.close()
        for (failures, name) in [(0, "a clear that opens the file first keeps what an earlier run owed, and erases both"),
            (2, "nor is it lost, or a crash, when the file only opens at the last try")]
        {
            let first = FullTextIndex(fileURL: file)
            for (name, age) in [("owedyoung", 60.0), ("owedelder", 172_800)] {
                await first.record(url: page(name), title: "Title", body: "\(name) ledger", visited: .now - age)
            }
            sqlite3_exec(other, "BEGIN IMMEDIATE;", nil, nil, nil)
            await first.clear(since: .now - 259_200)
            let kept = defaults.data(forKey: key)
            await first.close()
            sqlite3_exec(other, "ROLLBACK;", nil, nil, nil)
            kept.map { defaults.set($0, forKey: key) }
            let next = FullTextIndex(fileURL: file)
            FullTextIndex.openFailures = failures
            await next.clear(since: .now - 3600)
            FullTextIndex.openFailures = 0
            let settled = await next.forget([]), left = ["owedyoung", "owedelder"].map(rows)
            record(
                "owed text: \(name)", kept != nil && settled && left == [0, 0] && defaults.object(forKey: key) == nil,
                "owed \(kept != nil), settled \(settled), rows \(left)")
            await next.close()
        }
        sqlite3_close_v2(other)
        await damagedFile()

        manager.selectSpace(home, animatePosition: false)
        manager.spaces.removeAll { $0 === space }
        manager.deleteProfile(profile)
        defaults.set(wasIndexing, forKey: FullTextIndex.enabledKey)
    }

    /// `search_page_text`, the one agent and MCP tool that reads the index
    private static func agentsFindNone(of words: [String: String], tabs: [String: BrowserTab], in space: Space) async {
        let bridge = AgentBridge.shared
        let (enabled, approved, allowed, powers) = (bridge.isEnabled, bridge.approved, bridge.allowedSpaceIDs, bridge.powers)
        bridge.approved.append("Self-test — /selftest")
        bridge.allowedSpaceIDs.insert(space.id)
        bridge.isEnabled = true
        bridge.powers = [space.profileID: AgentPower.stops[4]]
        let fd = agentConnect(task: nil)
        var found: [String] = []
        for (name, word) in words {
            guard let fd, let tab = tabs[name] else { continue }
            if await agentCall(fd, "search_page_text", ["query": word]).text.contains(tab.id.uuidString) { found.append(name) }
        }
        fd.map { _ = close($0) }
        (bridge.isEnabled, bridge.approved, bridge.allowedSpaceIDs, bridge.powers) = (enabled, approved, allowed, powers)
        record("owed text: nor do agents and MCP clients", found == ["old"], "\(found.sorted())")
    }

    /// a clear of part of an index SQLite calls damaged takes the file, and later pages are indexed again
    private static func damagedFile() async {
        for (kind, start) in [("no database", 0), ("corrupt", 4096)] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-damaged-\(UUID().uuidString).sqlite")
            func page(_ name: String) -> URL { URL(string: "https://\(name).damagedtext.selftest.example/")! }
            func files() -> [Data] { ["", "-wal", "-shm"].compactMap { FileManager.default.contents(atPath: file.path + $0) } }
            let first = FullTextIndex(fileURL: file)
            for number in 0..<40 { await first.record(url: page("page\(number)"), title: "Page", body: "damagedword " + String(repeating: "ledger\(number) ", count: 200)) }
            await first.close()
            var bytes = (try? Data(contentsOf: file)) ?? Data()
            // the last page keeps its text, so an erase that did nothing shows
            let end = bytes.count - 4096
            let isLarge = end > start
            if isLarge { bytes.replaceSubrange(start..<end, with: Data(repeating: 0xA5, count: end - start)) }
            bytes.append(Data("damagedword".utf8))
            try? bytes.write(to: file)
            let index = FullTextIndex(fileURL: file)
            let erased = await index.forget([page("page1")])
            let isGone = !files().contains { $0.range(of: Data("damagedword".utf8)) != nil }
            await index.record(url: page("later"), title: "Later", body: "damagedlater ledger")
            let later = await index.search("damagedlater").count
            record(
                "owed text: a clear of one page from a file that is \(kind) erases the file, and later pages are indexed again",
                isLarge && erased && isGone && later == 1, "\(bytes.count) bytes, erased \(erased), gone \(isGone), later \(later)")
            await index.close()
            for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + end) }
        }
    }
}
#endif
