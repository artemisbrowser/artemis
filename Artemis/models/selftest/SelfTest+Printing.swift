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
    static func testPrinting(manager: TabManager) async {
        let tab = BrowserTab()
        // an empty web view has nothing to paginate, so the operation only gets a
        // view once a document is loaded — print the loaded case, like ⌘P does
        await load(tab, html: "<html><body><p>printable</p></body></html>")
        let operation = tab.webView.printOperation(with: NSPrintInfo.shared)
        record("print: web view builds a print operation", operation.view != nil)
        record("print: operation carries page setup", operation.printInfo.paperSize.width > 0)
    }
}
#endif
