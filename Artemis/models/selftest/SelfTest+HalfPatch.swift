// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a package whose patch is cut short anywhere ends up as one patched in a single pass
    static func testHalfPatch() {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("selftest-halfpatch-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let rule = { (id: Int, domains: Int) -> [String: Any] in
            ["id": id, "action": ["type": "block"],
             "condition": ["requestDomains": (0..<domains).map { "d\($0).r\(id).selftest.example" }]]
        }
        let json = { (value: Any) in (try? JSONSerialization.data(withJSONObject: value)) ?? Data() }
        let files: [String: Data] = [
            "manifest.json": json([
                "manifest_version": 3, "name": "Half", "version": "1", "default_locale": "en",
                "background": ["service_worker": "sw/worker.js"], "permissions": ["declarativeNetRequest", "userScripts"],
                "content_scripts": [["matches": ["<all_urls>"], "js": ["lib/cs.js"]]],
                "declarative_net_request": ["rule_resources": [
                    ["id": "small", "enabled": true, "path": "rules/small.json"], ["id": "big", "enabled": true, "path": "rules/big.json"],
                ]],
            ]),
            "sw/worker.js": Data("self.addEventListener(\"fetch\", () => {}); // café".utf8),
            "lib/cs.js": Data("const s = \"café\";".utf8),
            "pages/popup.html": Data("<html><head></head><body></body></html>".utf8),
            "_locales/en/messages.json": Data("// note\n{}".utf8),
            "rules/small.json": json((1...4).map { rule($0, 1) }),
            "rules/big.json": json((1...40).map { rule($0, 5000) }),
        ]
        func package(_ name: String) -> URL {
            let root = base.appendingPathComponent(name, isDirectory: true)
            for (path, data) in files {
                let file = root.appendingPathComponent(path)
                try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file)
            }
            _ = ExtensionCompat.switchRules(of: "small", off: [2], packageRoot: root)
            _ = ExtensionCompat.switchRules(of: "big", off: [3], packageRoot: root)
            return root
        }
        func contents(_ root: URL) -> [String: NSObject] {
            var found: [String: NSObject] = [:]
            for case let path as String in fm.enumerator(atPath: root.path) ?? .init() {
                guard let data = fm.contents(atPath: root.appendingPathComponent(path).path) else { continue }
                found[path] = path.hasSuffix(".json") ? (try? JSONSerialization.jsonObject(with: data)) as? NSObject : data as NSData
            }
            return found
        }
        func isMarked(_ root: URL) -> Bool {
            (contents(root)["manifest.json"] as? [String: Any])?[ExtensionCompat.markerKey] as? Int == ExtensionCompat.shimVersion
        }
        func setWritable(_ isWritable: Bool, _ folder: URL) {
            try? fm.setAttributes([.posixPermissions: isWritable ? 0o755 : 0o555], ofItemAtPath: folder.path)
        }

        let clean = package("clean")
        let patched = ExtensionCompat.patchIfNeeded(packageRoot: clean)
        let whole = contents(clean)
        let off = ["small", "big"].map { ExtensionCompat.switchRules(of: $0, packageRoot: clean) ?? [] }
        let isTrimmed = whole["__artemis/dnr/big.json"] != nil
        record(
            "half patch: a clean pass marks the package and keeps the rules switched off",
            patched && isMarked(clean) && off == [[2], [3]] && isTrimmed && whole["__artemis/rules-off.json"] == nil,
            "patched \(patched), off \(off), trimmed \(isTrimmed)")

        for folder in ["sw", "lib", "pages", "_locales/en", "rules", "__artemis/dnr", "__artemis", ""] {
            let root = package("cut-\(folder.replacingOccurrences(of: "/", with: "-"))")
            let held = folder.isEmpty ? root : root.appendingPathComponent(folder)
            setWritable(false, held)
            let first = ExtensionCompat.patchIfNeeded(packageRoot: root)
            let marked = isMarked(root)
            setWritable(true, held)
            ExtensionCompat.patchIfNeeded(packageRoot: root)
            let second = contents(root)
            let differing = Set(whole.keys).union(second.keys).filter { whole[$0] != second[$0] }.sorted()
            record(
                "half patch: a pass that can't write \(folder.isEmpty ? "the manifest" : folder) isn't marked done, and the next ends as a clean one",
                !first && !marked && differing.isEmpty, "first \(first), marked \(marked), differing \(differing)")
        }
    }
}
#endif
