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
    static func testDiagnostics() {
        let raw = "load of https://example.com/a?q=1 failed for someone@example.org at \(NSHomeDirectory())/x"
        let clean = Diagnostics.redact(raw)
        record(
            "diagnostics: urls, emails and the home folder are redacted",
            clean.contains("<url>") && clean.contains("<email>") && clean.contains("~/")
                && !clean.contains("example") && !clean.contains("/Users/"), clean)

        let hidden = Diagnostics.event(
            area: "webcontent", message: "https://secret.example/ crashed", inPrivate: true)
        record(
            "diagnostics: a private window leaves only the bare fact",
            hidden.area == "webcontent" && !hidden.message.contains("secret"), hidden.message)

        let store = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-hosts-\(UUID().uuidString).json")
        try? Data(#"{"mybank.selftest.example": "x"}"#.utf8).write(to: store)
        let decoded = AppStorageLocation.loadDurable([String: Double].self, from: store)
        for file in [store, store.appendingPathExtension("unreadable")] { try? FileManager.default.removeItem(at: file) }
        let logged = Diagnostics.recent.last { $0.message.hasPrefix(store.lastPathComponent) }?.message ?? ""
        record(
            "diagnostics: a store that fails to decode is logged without its keys",
            decoded == nil && logged.hasSuffix("failed to decode: typeMismatch") && !logged.contains("mybank"),
            logged)

        var ring: [Diagnostics.Event] = []
        let overflow = Diagnostics.capacity + 25
        for index in 0..<overflow {
            Diagnostics.append(Diagnostics.event(area: "selftest", message: "event \(index)"), to: &ring)
        }
        record(
            "diagnostics: the ring keeps the newest \(Diagnostics.capacity)",
            ring.count == Diagnostics.capacity && ring.first?.message == "event 25"
                && ring.last?.message == "event \(overflow - 1)",
            "\(ring.count), \(ring.first?.message ?? "-") … \(ring.last?.message ?? "-")")

        // the constant is FNV-1a of "storage:session.json failed  times", so a
        // signature from another launch, or the server, matches this one
        let sig = Diagnostics.signature(area: "storage", message: "session.json failed 3 times")
        record(
            "diagnostics: signatures are stable and ignore digits",
            sig == "63ba1ee46bb58669"
                && sig == Diagnostics.signature(area: "storage", message: "session.json failed 41 times")
                && sig != Diagnostics.signature(area: "blocker", message: "session.json failed 3 times"),
            sig)
    }
}
#endif
