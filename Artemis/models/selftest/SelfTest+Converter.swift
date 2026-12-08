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
    static func testConverter() async {
        let fixture = """
            ||ads.selftest.example^$third-party
            ||tracker.selftest.example^
            selftest.example##.ad-banner
            @@||allowed.selftest.example^
            ||broken.example^$csp=script-src none
            selftest.example##div:has-text(nope)
            ||cancelled.selftest.example^
            ||cancelled.selftest.example^$badfilter
            ##.adsbox
            bait.selftest.example#@#.adsbox
            @@||nohide.selftest.example^$generichide
            selftest.example,~sub.selftest.example##.both
            """
        let result = FilterConverter.convert([fixture], extraExceptions: ContentBlocker.siteFixes)
        record("converter: dropped the csp and :has-text filters", result.droppedCount == 2, "\(result.droppedCount) dropped")
        guard let rules = try? JSONSerialization.jsonObject(with: Data(result.json.utf8)) as? [[String: Any]] else {
            return record("converter: emits valid JSON", false, String(result.json.prefix(200)))
        }
        record("converter: counts what it emits", rules.count == result.ruleCount, "\(rules.count) vs \(result.ruleCount)")
        let pages = "||pages.selftest.example^"
        let apart = await Task.detached {
            ContentBlocker.builtByHelper([fixture], pages: pages, kind: .ads, qos: .userInitiated)
        }.value
        let expected = [result.json, FilterConverter.pageBlock(pages)].compactMap(\.self).map { ContentBlocker.identifier(of: $0, .ads) }
        record(
            "converter: the helper process compiles the JSON this one converts, byte for byte",
            apart?.identifiers == expected && expected.count == 2 && apart?.counts.ruleCount == result.ruleCount
                && apart?.counts.droppedCount == result.droppedCount,
            apart.map { "\($0.identifiers) vs \(expected)" } ?? "helper failed")
        func action(_ rule: [String: Any]) -> [String: Any] { rule["action"] as? [String: Any] ?? [:] }
        func trigger(_ rule: [String: Any]) -> [String: Any] { rule["trigger"] as? [String: Any] ?? [:] }
        record(
            "converter: the site fixes come last",
            rules.suffix(ContentBlocker.siteFixes.count).allSatisfy { action($0)["type"] as? String == "ignore-previous-rules" }
                && (trigger(rules.last ?? [:])["url-filter"] as? String)?.contains("qoe") == true)
        record("converter: hide rule present", rules.contains { action($0)["selector"] as? String == ".ad-banner" })
        let adsbox = rules.firstIndex { action($0)["selector"] as? String == ".adsbox" }
        record(
            "converter: #@# un-hides the generic rule on that site",
            adsbox.map { trigger(rules[$0])["unless-domain"] as? [String] == ["*bait.selftest.example"] } == true)
        let generichide = rules.firstIndex {
            action($0)["type"] as? String == "ignore-previous-rules"
                && trigger($0)["if-domain"] as? [String] == ["*nohide.selftest.example"]
        }
        record(
            "converter: $generichide cancels generic hiding there",
            adsbox != nil && generichide != nil && adsbox! < generichide!)
        let filters = rules.compactMap { trigger($0)["url-filter"] as? String }
        record("converter: no option text leaked into a pattern", !filters.contains { $0.contains("csp") })
        record("converter: $badfilter removes its filter", !filters.contains { $0.contains("cancelled") })
        let capped = FilterConverter.convert([fixture], extraExceptions: ContentBlocker.siteFixes, ceiling: 5)
        let cappedRules = (try? JSONSerialization.jsonObject(with: Data(capped.json.utf8)) as? [[String: Any]]) ?? []
        record("converter: at the ceiling the site fixes still fit and still come last",
            cappedRules.count == 5 && capped.ruleCount == 5
                && (trigger(cappedRules.last ?? [:])["url-filter"] as? String)?.contains("qoe") == true,
            "\(cappedRules.count) rules")
        let trimmed = FilterConverter.convert(
            ["||a.example^\n||b.example^\n||c.example^\n@@||a.example^$domain=friend.example"], ceiling: 3)
        let trimmedRules = (try? JSONSerialization.jsonObject(with: Data(trimmed.json.utf8)) as? [[String: Any]]) ?? []
        let types = trimmedRules.compactMap { ($0["action"] as? [String: Any])?["type"] as? String }
        record("converter: at the ceiling a block goes, never a list's own exception",
            types == ["block", "block", "ignore-previous-rules"] && trimmed.overCeilingCount == 1
                && trimmed.droppedCount == 0,
            "\(types), \(trimmed.overCeilingCount) over")

        // the real proof: WebKit itself must accept them
        let identifier = "artemis-selftest-fixture"
        do {
            let list = try await WKContentRuleListStore.default()?.compileContentRuleList(
                forIdentifier: identifier, encodedContentRuleList: result.json)
            record("converter: WebKit compiles the list", list != nil)
            try? await WKContentRuleListStore.default()?.removeContentRuleList(forIdentifier: identifier)
        } catch {
            record("converter: WebKit compiles the list", false, error.localizedDescription)
        }
    }
}
#endif
