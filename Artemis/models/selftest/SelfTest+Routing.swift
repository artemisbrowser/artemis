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
    static func testRouting(manager: TabManager) {
        func url(_ string: String) -> URL { URL(string: string)! }

        // the glob, on its own: both ends anchored, and a `*` in the host can
        // never reach across the slash into somebody else's path
        let sub = RoutingRule(pattern: "*.github.com", spaceID: UUID())
        record("routing: a leading * matches a subdomain", sub.matches(url("https://docs.github.com/x")))
        record("routing: and covers the bare domain too", sub.matches(url("https://github.com/x")))
        record(
            "routing: but not a domain that merely ends the same way",
            !sub.matches(url("https://notgithub.com/x")))
        record(
            "routing: a host glob cannot swallow a path",
            !sub.matches(url("https://evil.example.com/a.github.com")))

        let exact = RoutingRule(pattern: "github.com", spaceID: UUID())
        record("routing: a plain pattern is exact", exact.matches(url("https://github.com/a")))
        record("routing: and is anchored at the front", !exact.matches(url("https://notgithub.com/a")))

        let path = RoutingRule(pattern: "mail.google.com/u/1/*", spaceID: UUID())
        record("routing: a path pattern matches under it", path.matches(url("https://mail.google.com/u/1/inbox")))
        record("routing: and not a sibling path", !path.matches(url("https://mail.google.com/u/0/inbox")))
        record(
            "routing: a host-only pattern takes any path",
            RoutingRule(pattern: "example.com", spaceID: UUID()).matches(url("https://example.com/deep/page")))

        // reading a sentence without the model, the path taken when Apple Intelligence is
        // unavailable
        let names = ["Personal", "Work"]
        let plain = RoutingRule.suggest(from: "All youtube links in my personal space", spaces: names)
        record("routing: a sentence names its space", plain?.spaceName == "Personal")
        record("routing: and its site", plain?.pattern == "*.youtube.com")
        record(
            "routing: a domain in the sentence is taken as written",
            RoutingRule.suggest(from: "send mail.google.com to Work", spaces: names)?.pattern
                == "*.mail.google.com")
        record(
            "routing: a sentence with no space of yours is refused",
            RoutingRule.suggest(from: "put reddit somewhere", spaces: names)?.problem != nil)
        record(
            "routing: and the suggestion catches what it claims",
            plain.map { proposal in
                let rule = RoutingRule(pattern: proposal.pattern, spaceID: UUID())
                return proposal.examples.allSatisfy { rule.matches(URL(string: $0)!) }
            } ?? false)

        // the store, against a scratch file
        let file = AppStorageLocation.file("selftest-routing.json")
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: file.appendingPathExtension("bak"))
        }
        try? FileManager.default.removeItem(at: file)
        let store = RoutingStore(fileURL: file)
        let first = manager.spaces[0].id
        store.add(pattern: "*.example.com", spaceID: first)
        store.add(pattern: "example.com", spaceID: first)
        record("routing: rules are kept in the order they are tried", store.rules.count == 2)
        record(
            "routing: the first match wins",
            store.rule(for: url("https://a.example.com"))?.pattern == "*.example.com")
        store.saveNow()
        record(
            "routing: rules survive a round trip",
            RoutingStore(fileURL: file).rules.count == 2)
        store.add(pattern: " https://github.com/work/* ", spaceID: first)
        record(
            "routing: a pasted address is kept from its host on, so it can match",
            store.rules.last?.pattern == "github.com/work/*"
                && store.rule(for: url("https://github.com/work/repo"))?.pattern == "github.com/work/*")
        let last = store.rules[2].id
        record(
            "routing: a rule dropped on another takes its slot",
            store.move(last, to: 0) && store.rules.map(\.pattern) == ["github.com/work/*", "*.example.com", "example.com"])
        record(
            "routing: a rule moved down lands after the one it passed",
            store.move(last, to: 1) && store.rules.map(\.pattern) == ["*.example.com", "github.com/work/*", "example.com"])
        record(
            "routing: a move past either end changes nothing",
            !store.move(store.rules[0].id, to: -1) && !store.move(store.rules[2].id, to: 3) && !store.move(last, to: 1))
        store.saveNow()
        record(
            "routing: a reorder survives a round trip",
            RoutingStore(fileURL: file).rules.map(\.pattern) == ["*.example.com", "github.com/work/*", "example.com"])
        store.forget(spaceID: first)
        record("routing: a deleted space takes its rules with it", store.rules.isEmpty)
        record(
            "routing: and the deletion is written through",
            RoutingStore(fileURL: file).rules.isEmpty)

        // against the live manager: a rule beats the what-is-already-open guess
        let target = manager.spaces.count > 1 ? manager.spaces[1] : manager.spaces[0]
        RoutingStore.shared.add(pattern: "routing.selftest.example", spaceID: target.id)
        defer {
            for rule in RoutingStore.shared.rules where rule.pattern == "routing.selftest.example" {
                RoutingStore.shared.remove(rule)
            }
        }
        record(
            "routing: a rule decides the space a link would land in",
            manager.routedSpace(for: url("https://routing.selftest.example/x"))?.id == target.id)
        record(
            "routing: and it is what Scout offers by default",
            manager.preferredSpace(for: url("https://routing.selftest.example/x")).id == target.id)
        let elsewhere = Space(name: "Elsewhere", icon: "circle.fill", profileID: UUID())
        manager.spaces.append(elsewhere)
        record(
            "routing: a Scout passes over a rule into another profile for a space in its own",
            manager.preferredSpace(for: url("https://routing.selftest.example/x"), in: elsewhere.profileID)
                === elsewhere)
        manager.deleteSpace(elsewhere)
        record(
            "routing: an unmatched url is left to the heuristic",
            manager.routedSpace(for: url("https://unrouted.selftest.example/x")) == nil)

        // an incognito window's space is never a destination, however the rule got there
        let incognito = makeIncognito(from: manager)
        RoutingStore.shared.add(pattern: "burner.selftest.example", spaceID: incognito.currentSpace.id)
        record(
            "routing: a rule can never send a link into an incognito window",
            manager.routedSpace(for: url("https://burner.selftest.example")) == nil)
        for rule in RoutingStore.shared.rules where rule.pattern == "burner.selftest.example" {
            RoutingStore.shared.remove(rule)
        }
        incognito.windowWillClose()
    }
}
#endif
