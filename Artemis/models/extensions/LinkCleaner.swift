// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import WebKit

/// takes the ids that say who you are or which click sent you out of the links you follow. Click counters
/// are never skipped: they are where a site shows its warning about a bad link
enum LinkCleaner {
    static let enabledKey = "cleansLinks"
    static let enabledByDefault = false
    private static var isOn: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? enabledByDefault }

    static let rules = LoadRules(
        "clean-links",
        URLInput.clickIDs.map {
            [
                "trigger": ["url-filter": "[?&]\($0)=", "resource-type": ["top-document"]] as [String: Any],
                "action": [
                    "type": "redirect", "priority": 1,
                    "redirect": ["transform": ["query-transform": ["remove-parameters": URLInput.clickIDs]]],
                ] as [String: Any],
            ]
        } + URLInput.leftAlone.map {
            [
                "trigger": ["url-filter": $0, "resource-type": ["top-document"]] as [String: Any],
                "action": ["type": "ignore-previous-rules"],
            ]
        })

    /// whether a page load is one to clean: a visit from another site or from outside a page
    static func cleans(_ url: URL?, from source: String?, type: WKNavigationType, ephemeral: Bool) -> Bool {
        guard isOn, let host = url?.host(), url?.scheme == "https" || url?.scheme == "http" else { return false }
        guard type != .reload, type != .backForward, type != .formResubmitted else { return false }
        if let source, !source.isEmpty, ContentBlocker.site(of: source) == ContentBlocker.site(of: host) { return false }
        return !ContentBlocker.shared.isOff(on: host, ephemeral: ephemeral)
    }
}
