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
    static func testChromeDisguise(manager: TabManager) async {
        record("chrome disguise: Google sign-in hosts are never eligible",
            !ChromeDisguise.isEligible("accounts.google.com")
                && !ChromeDisguise.isEligible("Accounts.Google.com")
                && !ChromeDisguise.isEligible("x.accounts.youtube.com")
                && ChromeDisguise.isEligible("meet.google.com"))
        ChromeDisguise.set(true, for: "accounts.google.com", ephemeral: false)
        record("chrome disguise: opting a sign-in host in does nothing",
            !ChromeDisguise.isOn(for: "accounts.google.com", ephemeral: false))
        ChromeDisguise.set(false, for: "accounts.google.com", ephemeral: false)

        let major = ChromeDisguise.userAgent.firstMatch(of: /Chrome\/(\d+)\.0\.0\.0/)
            .flatMap { Int($0.1) } ?? 0
        record("chrome disguise: the UA names a current Chrome milestone", major >= 156,
            ChromeDisguise.userAgent)
        record("chrome disguise: the userAgentData script is installed",
            SharedWebContent.userContentController(for: Profile.defaultID).userScripts.contains {
                $0.source.contains("NavigatorUAData")
            })

        ChromeDisguise.set(true, for: "incognito-only.example", ephemeral: true)
        record("chrome disguise: an incognito opt-in stays in memory and in incognito",
            ChromeDisguise.isOn(for: "incognito-only.example", ephemeral: true)
                && !ChromeDisguise.isOn(for: "incognito-only.example", ephemeral: false)
                && !(UserDefaults.standard.stringArray(forKey: "chromeDisguiseHostsV1") ?? [])
                    .contains("incognito-only.example"))
        ChromeDisguise.set(false, for: "incognito-only.example", ephemeral: true)

        // the self-test pages load as https://selftest.example/
        let tab = manager.newTab(url: nil, select: false)
        defer {
            ChromeDisguise.set(false, for: "selftest.example", ephemeral: false)
            manager.close(tab)
        }
        let read = """
            const data = navigator.userAgentData;
            const high = data ? await data.getHighEntropyValues(["platformVersion", "fullVersionList"]) : null;
            return [navigator.userAgent, navigator.vendor,
                data ? data.brands.map((b) => b.brand).join(",") : "none",
                high ? high.platform + " " + high.fullVersionList.length : "none"].join("|");
            """
        ChromeDisguise.set(true, for: "selftest.example", ephemeral: false)
        await load(tab, html: "<html><body>disguised</body></html>")
        let on = (try? await tab.webView.callAsyncJavaScript(read, contentWorld: .page)) as? String ?? ""
        record("chrome disguise: an opted-in host sees Chrome's UA, vendor and brands",
            on.contains("Chrome/\(major).0.0.0") && on.contains("|Google Inc.|")
                && on.contains("Google Chrome") && on.contains("Chromium") && on.hasSuffix("macOS 3"),
            on)
        ChromeDisguise.set(false, for: "selftest.example", ephemeral: false)
        await load(tab, html: "<html><body>plain</body></html>")
        let off = (try? await tab.webView.callAsyncJavaScript(read, contentWorld: .page)) as? String ?? ""
        record("chrome disguise: turning it off restores Safari with no userAgentData",
            !off.contains("Chrome/") && off.contains("Safari/") && off.contains("|none|"), off)
    }
}
#endif
