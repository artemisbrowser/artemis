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
    /// the error log's promises, checked on values of its own: nothing here is
    /// recorded into the real log
    static func testIconSearch() async {
        let search = IconSearch.shared
        let home = await search.search("home", emoji: false), homeEmoji = await search.search("home", emoji: true)
        record("icon search: home finds the house first", home.first == "house.fill" && homeEmoji.prefix(3).contains("🏠"),
               "\(home.prefix(3)) \(homeEmoji.prefix(3))")
        let work = await search.search("work", emoji: false)
        record("icon search: work means a briefcase", work.first == "briefcase.fill", "\(work.prefix(3))")
        let typing = await search.search("hou", emoji: false)
        record("icon search: an unfinished word matches as a prefix", typing.first == "house.fill", "\(typing.prefix(3))")
        let cooking = await search.search("cooking", emoji: true)
        record("icon search: flags match only literally", !cooking.contains("🇨🇰"), "\(cooking.prefix(8))")
        let uni = await search.suggestions(for: "Uni")
        record("icon search: a space called Uni suggests the graduation cap", uni.first == "graduationcap.fill", "\(uni.prefix(4))")
        guard Intelligence.isReady else { return note("icon ideas skipped: the on-device model isn't ready") }
        let phrase = "I'm running late for work"
        let ideas = await Intelligence.shared.iconIdeas(for: phrase) ?? []
        let late = await search.search(phrase, emoji: true, ideas: ideas)
        record("icon search: the model reads a phrase for its meaning", !ideas.isEmpty && late.prefix(12).contains { "🏃⏰⏱️🕐💼".contains($0) },
               "\(ideas) → \(late.prefix(12).joined())")
    }
}
#endif
