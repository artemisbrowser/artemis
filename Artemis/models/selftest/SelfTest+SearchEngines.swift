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
    /// a custom bang as a profile's search engine: typed, stored, searched with, suggested from, backed up, synced
    static func testSearchEngines(manager: TabManager) {
        let defaults = UserDefaults.standard
        let previous = Bangs.custom
        let bangsWere = defaults.object(forKey: Bangs.enabledKey)
        let profile = manager.currentProfile
        let chosen = profile.searchEngine
        defer {
            profile.searchEngine = chosen
            Bangs.setCustom(previous)
            defaults.set(bangsWere, forKey: Bangs.enabledKey)
        }
        defaults.set(true, forKey: Bangs.enabledKey)

        let github = Bang(trigger: "gh", name: "GitHub", template: "https://github.com/search?q={q}")
        Bangs.setCustom([Bang(trigger: "sx", name: "SearXNG", template: "https://searx.example/search?q={q}"), github])
        record(
            "search engines: an engine can't take another custom engine's bang, so saving never deletes that one",
            Bangs.clash("gh", besides: "sx") == github && Bangs.clash("gh", besides: nil) == github
                && Bangs.clash("gh", besides: "gh") == nil && Bangs.clash("ddg2", besides: "sx") == nil)
        Bangs.setCustom(previous)

        record(
            "search engines: every engine reads back from its stored name, and an unknown name is no engine",
            SearchEngine.allCases.count == 11 && SearchEngine.allCases.allSatisfy { SearchEngine(rawValue: $0.rawValue) == $0 }
                && SearchEngine(rawValue: "bang:sx") == .bang("sx") && SearchEngine.bang("sx").rawValue == "bang:sx"
                && SearchEngine(rawValue: "kagi") == .kagi && SearchEngine(rawValue: "nope") == nil)

        let lan = "http://192.168.1.20:8080"
        let searx = Bang(
            trigger: "sx", name: "SearXNG", template: lan + "/search?q={q}", suggest: lan + "/autocompleter?q={q}")
        let typed = Bangs.make(
            trigger: " !SX", name: " SearXNG ", template: lan + "/search?q=%s ", suggest: lan + "/autocompleter?q=%s")
        record(
            "search engines: %s marks the query, and a plain http address on the local network is taken",
            typed == searx, String(describing: typed))
        func made(_ trigger: String, _ template: String, _ suggest: String = "") -> Bang? {
            Bangs.make(trigger: trigger, name: "X", template: template, suggest: suggest)
        }
        record(
            "search engines: an address that isn't the web's, or leaves no place for the query, is refused",
            made("x", "javascript:alert(%s)") == nil && made("x", "file:///etc/%s") == nil
                && made("x", "https://x.example/search") == nil && made("x y", "https://x.example/?q=%s") == nil
                && made("x", "https://x.example/?q=%s", "ftp://x.example/%s") == nil
                && made("x", "https://x.example/?q=%s", "https://x.example/suggest") == nil
                && Bangs.make(trigger: "x", name: " ", template: "https://x.example/?q=%s", suggest: "") == nil)
        record(
            "search engines: the suggestions address is optional, and {q} still marks the query",
            made("x", "https://x.example/?q={q}", " ") == Bang(trigger: "x", name: "X", template: "https://x.example/?q={q}"))

        Bangs.setCustom([searx])
        let engine = SearchEngine.bang("sx")
        profile.searchEngine = engine
        let searched = engine.searchURL(for: "c++ x")?.absoluteString ?? ""
        record(
            "search engines: a custom engine searches at its own address, under its own name",
            searched == lan + "/search?q=c%2B%2B%20x" && engine.label == "SearXNG", "\(searched) as \(engine.label)")
        record(
            "search engines: its bang reaches it too",
            URLInput.resolve("!sx orbital mechanics")?.absoluteString == lan + "/search?q=orbital%20mechanics")
        let stored =
            profile.isDefault
            ? defaults.string(forKey: SearchEngine.storageKey)
            : manager.sessionSnapshot().profiles.first { $0.id == profile.id }?.searchEngine
        record(
            "search engines: a profile's choice of one is stored, and read back",
            stored == "bang:sx" && stored.flatMap(SearchEngine.init) == engine, String(describing: stored))
        record(
            "search engines: completions come from its suggestions address, and only when it has one",
            SearchSuggest.supports(engine)
                && SearchSuggest.url(for: "a b", engine: engine)?.absoluteString == lan + "/autocompleter?q=a%20b"
                && !SearchSuggest.supports(.bang("yt")))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = (try? encoder.encode(BackupArchive.make(from: manager)))
            .flatMap { try? decoder.decode(BackupArchive.self, from: $0) }
        Bangs.setCustom([Bang(trigger: "keep", name: "Keep", template: "https://keep.example/?q={q}")])
        Bangs.merge((backup?.bangs ?? []) + [Bang(trigger: "bad", name: "Bad", template: "javascript:alert({q})")])
        record(
            "search engines: a backup carries them, and restoring adds its sound ones to those already here",
            backup?.bangs == [searx] && Bangs.custom.map(\.trigger) == ["keep", "sx"] && Bangs.lookup("sx") == searx,
            "\(Bangs.custom.map(\.trigger))")

        Bangs.setCustom([])
        record(
            "search engines: an engine whose bang is gone searches DuckDuckGo, and offers no completions",
            engine.searchURL(for: "x")?.absoluteString == "https://duckduckgo.com/?q=x" && engine.label == "sx"
                && !SearchSuggest.supports(engine))
    }
}
#endif
