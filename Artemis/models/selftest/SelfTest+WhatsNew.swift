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
    /// the card over a window of its own: the headline is its first line of text
    static func testWhatsNewCard(manager: TabManager) async {
        let headline = "Headline \(UUID().uuidString.prefix(4))"
        let note = WhatsNew.Note(headline: headline, highlights: [("star", "A highlight", ["One line about it."])])
        var finished = 0
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WhatsNewView(note: note) { finished += 1 }.environment(manager))
        window.center()
        window.orderFront(nil)
        defer { window.close() }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func texts(_ e: NSObject, _ depth: Int = 0) -> [(text: String, frame: NSRect)] {
            guard depth < 30 else { return [] }
            let own = ax(e, "accessibilityRole") as? String == NSAccessibility.Role.staticText.rawValue
            let text = (ax(e, "accessibilityValue") as? String) ?? (ax(e, "accessibilityLabel") as? String) ?? ""
            let frame = (ax(e, "accessibilityFrame") as? NSValue)?.rectValue ?? .zero
            return (own && !frame.isEmpty ? [(text, frame)] : [])
                + ((ax(e, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }.flatMap { texts($0, depth + 1) }
        }
        var found: [(text: String, frame: NSRect)] = []
        await settle(.seconds(20)) {
            found = window.contentView.map { texts($0) } ?? []
            return found.contains { $0.text == headline }
        }
        // screen points, y up
        let top = found.first { $0.text == headline }?.frame
        let above = top.map { top in found.filter { $0.frame.minY >= top.maxY }.map(\.text) }
        record(
            "what's new: the headline is the card's first line, with no label above it", above?.isEmpty == true,
            "above the headline: \(above.map { "\($0)" } ?? "headline not found"), all \(found.map(\.text))")

        func button(_ e: NSObject, _ depth: Int = 0) -> NSObject? {
            guard depth < 30 else { return nil }
            if ax(e, "accessibilityRole") as? String == NSAccessibility.Role.button.rawValue,
                [ax(e, "accessibilityLabel"), ax(e, "accessibilityTitle")].contains(where: { $0 as? String == "Continue" })
            { return e }
            return ((ax(e, "accessibilityChildren") as? [Any]) ?? []).lazy.compactMap { ($0 as? NSObject).flatMap { button($0, depth + 1) } }.first
        }
        let go = window.contentView.flatMap { button($0) }
        for _ in 0..<2 { _ = go?.perform(Selector(("accessibilityPerformPress"))) }
        await settle(.seconds(3)) { finished > 0 }
        try? await Task.sleep(for: .milliseconds(600))
        record("what's new: Continue pressed twice while the card fades finishes once", finished == 1, "button \(go != nil), finished \(finished)")
    }

    /// the moment after an update stays off the suite's windows, plays once per build that has a note, and reads an update's notes
    static func testWhatsNew(manager: TabManager) {
        record("what's new: never due under the self-test", !WhatsNew.isDue && !WhatsNew.claims(manager))
        func due(seenBuild: String? = "0", isFresh: Bool = false, isOn: Bool = true, hasNote: Bool = true) -> Bool {
            WhatsNew.due(seenBuild: seenBuild, isFresh: isFresh, isOn: isOn, hasNote: hasNote)
        }
        record("what's new: due on a build this Mac has not run, or one from before it kept count", due() && due(seenBuild: nil))
        record(
            "what's new: never twice for a build, on a fresh install, switched off, or without a note",
            !due(seenBuild: WhatsNew.build) && !due(isFresh: true) && !due(isOn: false) && !due(hasNote: false))
        record(
            "what's new: every written note has a headline and one to three highlights",
            WhatsNew.notes.values.allSatisfy { !$0.headline.isEmpty && (1...3).contains($0.highlights.count) })

        let html =
            "<style>p{margin:0}</style><p>New since <a href=\"https://example.com/a\">Artemis 1.1.0</a>.</p>"
            + "<h2>New</h2><ul><li>Tabs &amp; <b>spaces</b> &lt;faster&gt;</li></ul><h2>Fixed</h2><ul>"
            + "<li>One (<a href=\"https://discord.com/channels/1/2\">report</a>)</li><li>Two</li><li>Three</li><li>Four</li></ul>"
        let arrived = WhatsNew.parse(html, headline: "arrived")
        record(
            "what's new: an update's notes become a highlight a section, three lines each, without markup or report links",
            arrived?.highlights.map { $0.title } == ["New", "Fixed"] && arrived?.highlights.first?.lines == ["Tabs & spaces <faster>"]
                && arrived?.highlights.last?.lines == ["One", "Two", "Three"] && arrived?.more == 1
                && WhatsNew.parse("<p>Nothing listed.</p>") == nil,
            "\(arrived?.highlights.map { $0.lines } ?? []) more \(arrived?.more ?? -1)")
        let written = WhatsNew.Note(headline: "written", highlights: [])
        func pick(isNewVersion: Bool, isNightly: Bool) -> String? {
            WhatsNew.pick(written: written, arrived: arrived, isNewVersion: isNewVersion, isNightly: isNightly)?.headline
        }
        record(
            "what's new: the written note plays once a version and never on a nightly; other builds play their update's notes",
            pick(isNewVersion: true, isNightly: false) == "written" && pick(isNewVersion: false, isNightly: false) == "arrived"
                && pick(isNewVersion: true, isNightly: true) == "arrived"
                && WhatsNew.pick(written: written, arrived: nil, isNewVersion: false, isNightly: false) == nil)
        let tonight = WhatsNew.accent(for: "1010002.26111323")
        record(
            "what's new: an update's colour is fixed by its build, and the next nightly's is another",
            tonight == WhatsNew.accent(for: "1010002.26111323") && tonight != WhatsNew.accent(for: "1010002.26111423"),
            tonight.rawValue)
    }
}
#endif
