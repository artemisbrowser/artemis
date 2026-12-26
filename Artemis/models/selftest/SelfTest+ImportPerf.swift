// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// only when named: a Chrome profile the size of a heavy user's, imported whole into a scratch profile,
    /// emitting the look for browsers, the import's time and the longest main-thread stall by the steps it spans
    static func testImportPerf(manager: TabManager) async {
        let files = FileManager.default, clock = ContinuousClock()
        let home = files.temporaryDirectory.appending(path: "importperf-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let chrome = home.appending(path: "Library/Application Support/Google/Chrome")
        try? files.createDirectory(at: chrome.appending(path: "Default"), withIntermediateDirectories: true)
        try? Data(#"{"profile":{"info_cache":{"Default":{"name":"Heavy"}}}}"#.utf8).write(to: chrome.appending(path: "Local State"))
        let rows = 100_000
        sqlite(
            chrome.appending(path: "Default/History"),
            """
            CREATE TABLE urls(id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, typed_count INTEGER,
              last_visit_time INTEGER, hidden INTEGER);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(rows))
            INSERT INTO urls SELECT i, 'https://site' || (i % 3000) || '.example/page/' || i, 'Page ' || i,
              1 + i % 7, i % 3, 13400000000000000 + i * 1000000, 0 FROM n;
            """)
        // 10 x 10 x 10 nested folders (1,110), two bookmarks in each innermost one, every name and page tagged
        func writeMarks(_ tag: String) {
            func level(_ path: String, _ depth: Int) -> [[String: Any]] {
                (0..<10).map { i in
                    let name = path + "\(i)"
                    let children: [[String: Any]] = depth == 2
                        ? (0..<2).map {
                            ["type": "url", "name": "Mark \(tag)\(name)-\($0)", "url": "https://\(tag)m\(name).example/\($0)"]
                        }
                        : level(name + ".", depth + 1)
                    return ["type": "folder", "name": "Folder \(tag)\(name)", "children": children]
                }
            }
            let roots: [String: Any] = ["roots": ["bookmark_bar": ["type": "folder", "children": level("", 0)]]]
            try? JSONSerialization.data(withJSONObject: roots).write(to: chrome.appending(path: "Default/Bookmarks"))
        }

        let (profile, drop) = scratch(manager, "Import Perf")
        defer { drop() }
        let ms = { (d: Duration) in Int(d / .milliseconds(1)) }
        // the second pass finds every page already held, so its bookmarks merge into the first pass's folder;
        // the third renames every folder and page, so all of them come new into that folder
        for (pass, tag, expected) in [
            ("import", "", ["2,000 bookmarks in a folder", "4,000 pages of history"]),
            ("re-import", "", ["Its bookmarks were already here", "History was already here"]),
            ("changed re-import", "v2-", ["2,000 bookmarks in a folder", "History was already here"]),
        ] {
            writeMarks(tag)
            let looked = clock.now
            let found = await Task.detached { Importers.detect(home: home) }.value
            let look = clock.now - looked
            guard let source = found.first(where: { $0.name == "Chrome" }) else {
                return record("import perf: the heavy Chrome fixture is found", false, home.path)
            }
            let model = ImportModel(browsers: [source])
            model.choose(source)
            model.selection = Set(model.available).intersection([.history, .bookmarks])
            for each in source.profiles { model.destinations[each.id] = profile.id }

            // a 5 ms main-actor tick: a gap past it is a stall, named by the steps shown as it began and ended;
            // steps set and left within one main-thread stretch never show
            func step() -> String { if case .working(let name) = model.phase { name } else { "\(model.phase)".prefix(12).description } }
            let beat = Task { @MainActor () -> [String: Duration] in
                var worst: [String: Duration] = [:]
                var last = clock.now
                while !Task.isCancelled {
                    let began = step()
                    try? await Task.sleep(for: .milliseconds(5))
                    let now = clock.now, ended = step()
                    let key = began == ended ? began : "\(began) to \(ended)"
                    worst[key] = max(worst[key] ?? .zero, now - last - .milliseconds(5))
                    last = now
                }
                return worst
            }
            let started = clock.now
            model.run(into: manager)
            await settle(.seconds(180)) {
                if case .working = model.phase { return false }
                return true
            }
            let took = clock.now - started
            // a stalled import must not land in the default profile once the scratch one is dropped
            if case .working = model.phase {
                model.stop()
                await settle(.seconds(60)) { if case .working = model.phase { false } else { true } }
            }
            beat.cancel()
            let stalls = await beat.value
            let lines = if case .done(let lines) = model.phase { lines } else { [ImportModel.Line]() }
            let steps = stalls.sorted { $0.value > $1.value }.map { "\($0.key) \(ms($0.value)) ms" }.joined(separator: ", ")
            emit(
                "import perf: look \(ms(look)) ms, \(pass) \(ms(took)) ms for a \(rows)-row History (the newest \(Importers.historyLimit) read)"
                    + " and 2000 bookmarks in 1110 folders; longest stall by step: \(steps)")
            record(
                "import perf: a heavy Chrome profile's \(pass) finishes",
                expected.allSatisfy { lines.contains(.ok($0)) },
                "\(lines)")
            // what a launch rebuilds: the imported space from its saved record
            if pass == "import", let saved = manager.sessionSnapshot().spaces.filter({ $0.profileID == profile.id }).max(by: { $0.tabs.count < $1.tabs.count }) {
                let built = clock.now
                let space = TabManager.makeSpace(from: saved)
                let build = clock.now - built
                let tidied = clock.now
                space.normalizeTree()
                let tidy = clock.now - tidied
                space.selectedTabID = space.tabs.last?.id
                let listed = clock.now
                let pinned = space.rows(in: .pinned).count
                emit(
                    "import perf: a restore builds the \(saved.tabs.count)-tab, \(space.folders.count)-folder space in \(ms(build)) ms;"
                        + " it normalizes in \(ms(tidy)) ms and lists its \(pinned) pinned rows in \(ms(clock.now - listed)) ms")
            }
        }
    }
}
#endif
