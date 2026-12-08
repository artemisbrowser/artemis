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
    /// a store item page's own install button reads "Add to Artemis", works, and is ours alone. the
    /// Chrome Web Store changes the URL before it shows the item, keeps the pages it left, hidden,
    /// and disables other buttons outside the item, like search's "Clear all"
    static func testStoreButton() async {
        let tab = BrowserTab()
        tab.webView.loadHTMLString(
            "<button role=tab><span jsname=\"V67aGc\">Discover</span></button>"
                + "<section><form><button disabled><span jsname=\"V67aGc\">Clear all</span></button></form></section>"
                + "<main></main>",
            baseURL: URL(string: "https://chromewebstore.google.com/detail/probe/abcdefghijklmnopabcdefghijklmnop"))
        await settle { tab.webView.url != nil && !tab.webView.isLoading }
        // the cleaner's first pass sees an item URL with no item on the page
        try? await Task.sleep(for: .milliseconds(300))
        // tab label | filter label | install button shown | its label, or "disabled" | banner display
        let ready = "Discover|Clear all|shown|Add to Artemis|none"
        func show(_ name: String) async -> String {
            _ = try? await tab.webView.evaluateJavaScript(
                """
                document.querySelector('main').insertAdjacentHTML('beforeend', `<section>
                  <div class=nag><p>Switch to Chrome to install extensions and themes</p><a>Install Chrome</a></div>
                  <section><h1>\(name)</h1><button disabled><span jsname="V67aGc">Add to Chrome</span></button></section>
                </section>`); 0
                """)
            var seen = ""
            await settle(.seconds(4)) {
                seen = (try? await tab.webView.evaluateJavaScript(
                    """
                    (() => { const page = document.querySelector('main').lastElementChild, button = page.querySelector('button');
                      return [document.querySelector('[role=tab]').textContent, document.querySelector('form button').textContent,
                        button.getClientRects().length ? 'shown' : 'hidden',
                        button.disabled ? 'disabled' : button.textContent, getComputedStyle(page.querySelector('.nag')).display].join('|') })()
                    """) as? String) ?? ""
                return seen == ready
            }
            return seen
        }
        let first = await show("Probe Extension")
        record("store: the item's own button reads Add to Artemis, not a tab, and only the banner hides", first == ready, first)
        _ = try? await tab.webView.evaluateJavaScript(
            "document.querySelector('main > section').style.display = 'none';"
                + "history.pushState(null, '', '/detail/second/bcdefghijklmnopabcdefghijklmnopa'); 0")
        let second = await show("Second Probe")
        record("store: moving to another item relabels its button, not the hidden one left behind", second == ready, second)
        let visible = (try? await tab.webView.evaluateJavaScript("typeof __artemisStore")) as? String
        record("store: the store's scripts can't reach the installer", visible == "undefined", visible ?? "nil")

        let lookalikes = [
            "https://chrome.google.com.evil.example/detail/abcdefghijklmnopabcdefghijklmnop",
            "https://chromeevil-google.com/detail/abcdefghijklmnopabcdefghijklmnop",
            "https://addons.mozilla.org.evil.example/addon/foo",
            "https://eviladdons.mozilla.org/addon/foo",
            "http://addons.mozilla.org/addon/foo",
            "http://chromewebstore.google.com/detail/abcdefghijklmnopabcdefghijklmnop",
        ].filter { ExtensionStores.itemPageSource(for: URL(string: $0)!) != nil }
        let official = [
            ExtensionStores.itemPageSource(for: URL(string: "https://chromewebstore.google.com/detail/probe/abcdefghijklmnopabcdefghijklmnop")!),
            ExtensionStores.itemPageSource(for: URL(string: "https://chrome.google.com/webstore/detail/abcdefghijklmnopabcdefghijklmnop")!),
            ExtensionStores.itemPageSource(for: URL(string: "https://addons.mozilla.org/en-US/firefox/addon/darkreader/")!),
        ]
        record("store: only the stores' own https hosts are store pages", lookalikes.isEmpty && official == [.chrome, .chrome, .firefox],
            "\(lookalikes) \(official)")
    }
}
#endif
