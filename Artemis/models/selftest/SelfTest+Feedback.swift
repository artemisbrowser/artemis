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
    /// everything ticked: a private window still sends neither its page nor a
    /// screenshot, and an ordinary one sends both
    static func testFeedback(manager: TabManager) {
        func report(private isPrivate: Bool) -> [String: Any]? {
            let draft = FeedbackDraft(page: URL(string: "https://example.com/secret"), isPrivate: isPrivate)
            draft.message = "it broke"
            draft.includesPage = true
            draft.includesScreenshot = true
            draft.screenshot = Data([0xFF, 0xD8, 0xFF])
            return draft.body(email: "", diagnostics: nil, events: [])
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        let hidden = report(private: true)
        let hiddenFeedback = hidden?["feedback"] as? [String: Any]
        record(
            "feedback: a private window sends no page or screenshot",
            hiddenFeedback?["message"] as? String == "it broke" && hiddenFeedback?["page"] == nil
                && hidden?["attachments"] == nil)
        let shown = report(private: false)
        record(
            "feedback: an ordinary window sends what was ticked",
            (shown?["feedback"] as? [String: Any])?["page"] as? String == "https://example.com/secret"
                && (shown?["attachments"] as? [[String: Any]])?.first?["type"] as? String == "image/jpeg")

        let long = FeedbackDraft(
            page: URL(string: "https://example.com/" + String(repeating: "a", count: 3000)), isPrivate: false)
        long.message = "x" + String(repeating: "😀", count: 5000)
        long.includesPage = true
        let capped = long.body(email: "", diagnostics: nil, events: [])
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["feedback"] as? [String: Any]
        record(
            "feedback: message and address stay within the server's limits",
            (capped?["message"] as? String)?.utf16.count == 7999 && (capped?["page"] as? String)?.count == 2048)

        let refused = FeedbackDraft(page: nil, isPrivate: false)
        refused.phase = .refused
        let hosting = NSHostingView(rootView: FeedbackSheet(draft: refused).environment(manager))
        hosting.frame = NSRect(x: 0, y: 0, width: 400, height: 520)
        hosting.layoutSubtreeIfNeeded()
        record(
            "feedback: the sheet builds and lays out",
            hosting.fittingSize.width > 0 && hosting.fittingSize.height > 0,
            "\(Int(hosting.fittingSize.height)) pt")
    }
}
#endif
