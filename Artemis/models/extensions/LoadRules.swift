// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CryptoKit
import Foundation
import WebKit

/// a rule list whose `modify-headers` and `redirect` rules act only on the page loads `gate` names it for
final class LoadRules {
    private let prefix: String
    private let json: String
    private let id: String
    private let attached = NSHashTable<WKUserContentController>.weakObjects()

    init(_ name: String, _ rules: [[String: Any]]) {
        prefix = "artemis.\(name)."
        json = String(decoding: (try? JSONSerialization.data(withJSONObject: rules, options: .sortedKeys)) ?? Data(), as: UTF8.self)
        id = prefix + SHA256.hash(data: Data(json.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private(set) lazy var list = Task<WKContentRuleList?, Never> { @MainActor in
        guard let store = WKContentRuleListStore.default() else { return nil }
        for old in (try? await store.availableIdentifiers()) ?? [] where old.hasPrefix(prefix) && old != id {
            try? await store.removeContentRuleList(forIdentifier: old)
        }
        if let list = try? await store.contentRuleList(forIdentifier: id) { return list }
        do {
            return try await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json)
        } catch {
            Diagnostics.record(area: "load rules", message: "\(prefix) failed to compile: \(error)")
            return nil
        }
    }

    /// a gated load awaits this before it starts, so the rules reach its first request
    func attach(to controller: WKUserContentController) async {
        guard !attached.contains(controller), let list = await list.value, !attached.contains(controller) else { return }
        controller.add(list)
        attached.add(controller)
    }

    /// lets the rules act on this navigation and every request its page makes
    func gate(_ preferences: WKWebpagePreferences, on: Bool) {
        let getter = NSSelectorFromString("_activeContentRuleListActionPatterns")
        let setter = NSSelectorFromString("_setActiveContentRuleListActionPatterns:")
        guard preferences.responds(to: getter), preferences.responds(to: setter) else { return }
        let current = preferences.perform(getter)?.takeUnretainedValue() as? [String: Set<String>] ?? [:]
        guard (current[id] != nil) != on else { return }
        var patterns = current
        patterns[id] = on ? ["*://*/*"] : nil
        _ = preferences.perform(setter, with: patterns as NSDictionary)
    }
}
