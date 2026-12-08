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
    /// the reader has to work on a real loaded page, not just a string fixture
    static func testReaderOnLivePage() async {
        let tab = BrowserTab()
        let body = (1...12).map {
            "<p>Paragraph \($0). \(String(repeating: "Sentences of ordinary article prose, with commas, that read like a real page. ", count: 4))</p>"
        }.joined()
        await load(
            tab,
            html: "<html><head><title>Live Article</title></head><body><nav>nav junk</nav>"
                + "<article><h1>Live Article</h1>\(body)</article>"
                + "<footer>footer junk</footer></body></html>")
        try? await Task.sleep(for: .milliseconds(300))
        tab.probeReaderAvailability()
        try? await Task.sleep(for: .milliseconds(300))
        record("reader: offers itself on an article page", tab.isReaderAvailable)

        await tab.toggleReader()
        try? await Task.sleep(for: .milliseconds(500))
        record("reader: toggles on", tab.isReaderMode)
        let readerText = (try? await tab.webView.evaluateJavaScript("document.body.innerText"))
            as? String ?? ""
        record("reader: renders the article body", readerText.contains("ordinary article prose"))
        record("reader: drops page chrome", !readerText.contains("footer junk"))

        await tab.toggleReader()
        try? await Task.sleep(for: .milliseconds(500))
        record("reader: toggles back off", !tab.isReaderMode)
    }

    // MARK: - Backup / spaces
}
#endif
