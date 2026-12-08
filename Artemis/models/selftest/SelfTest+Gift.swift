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
    static func testGift(manager: TabManager) async {
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func button(in e: NSObject, label: String = Gift.title, depth: Int = 0) -> NSObject? {
            if ax(e, "accessibilityLabel") as? String == label { return e }
            guard depth < 60 else { return nil }
            return (ax(e, "accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { button(in: $0, label: label, depth: depth + 1) } }.first
        }
        guard let content = BrowserWindows.shared.window(of: manager)?.contentView else {
            return record("gift: the window is up", false)
        }
        let wasOpen = manager.isLibraryOpen
        let wasCollapsed = manager.isSidebarCollapsed
        defer {
            manager.isLibraryOpen = wasOpen
            manager.isSidebarCollapsed = wasCollapsed
        }
        manager.isSidebarCollapsed = false
        manager.isLibraryOpen = false
        try? await Task.sleep(for: .milliseconds(600))
        record("gift: no button beside the spaces", button(in: content) == nil)
        manager.isLibraryOpen = true
        try? await Task.sleep(for: .milliseconds(900))
        let frame = (button(in: content).flatMap { ax($0, "accessibilityFrame") } as? NSValue)?.rectValue
        record("gift: the Library's bottom row holds the button", (frame?.width ?? 0) > 0, "\(frame ?? .zero)")
        record(
            "gift: it shares one short line and the site's link",
            Gift.items.count == 2 && (Gift.items[0] as? String).map { $0.count < 80 && !$0.contains("http") } == true
                && Gift.items[1] as? URL == URL(string: "https://artemisbrowser.app/invite"))
        record(
            "gift: the command bar offers it",
            CommandBarEngine(manager: manager).items(input: "gift", scope: .actions, textHits: [], suggestions: [])
                .contains { if case .action(let action) = $0.kind { action.id == "gift" } else { false } })

        let read = Gift.code.flatMap { code in
            CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)?
                .features(in: CIImage(cgImage: code).samplingNearest().transformed(by: CGAffineTransform(scaleX: 8, y: 8)))
                .compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
        }
        record("gift: the ticket's code reads as the site's link", read == Gift.link.absoluteString, read ?? "no code read")
        Gift.open(in: manager)
        await settle { button(in: content, label: "Copy Link") != nil }
        record("gift: opening it puts the card over the window", manager.card == .gift && button(in: content, label: "Copy Link") != nil)
        manager.card = nil
        await settle { button(in: content, label: "Copy Link") == nil }
        record("gift: closed, the card leaves", button(in: content, label: "Copy Link") == nil)
    }
}
#endif
