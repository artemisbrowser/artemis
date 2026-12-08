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
    /// a server asking who you are, driven through the real delegate with a hand-built
    /// challenge: which disposition each authentication method gets
    static func testHTTPAuth(manager: TabManager) async {
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }

        tab.webView.loadHTMLString("<html></html>", baseURL: URL(string: "https://router.selftest.example/"))
        await settle { tab.url?.host() == "router.selftest.example" && !tab.isLoading }

        func challenge(_ method: String, host: String, port: Int) -> URLAuthenticationChallenge {
            URLAuthenticationChallenge(
                protectionSpace: URLProtectionSpace(
                    host: host, port: port, protocol: "https",
                    realm: "Admin Area", authenticationMethod: method),
                proposedCredential: nil, previousFailureCount: 0, failureResponse: nil,
                error: nil, sender: SilentChallengeSender())
        }
        func ask(
            _ method: String, host: String = "router.selftest.example", port: Int = 443
        ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            await withCheckedContinuation { continuation in
                var resumed = false
                tab.webView(tab.webView, didReceive: challenge(method, host: host, port: port)) { disposition, credential in
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: (disposition, credential))
                }
            }
        }

        // server trust is not ours to answer here — it stays with the system
        let trust = await ask(NSURLAuthenticationMethodServerTrust)
        record("auth: a server-trust challenge is left to the system", trust.0 == .performDefaultHandling)

        // basic auth raises the login, and answering it hands the credentials back
        async let basic = ask(NSURLAuthenticationMethodHTTPBasic)
        var raised: PageDialogRequest?
        for _ in 0..<40 {
            if let dialog = tab.pendingDialog { raised = dialog; break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if case .httpAuth = raised?.kind {
            record("auth: basic auth raises a login", true)
            record("auth: and names the host", raised?.host == "router.selftest.example")
            record("auth: the page that asked stays in view behind its login", raised?.hidesPage == false)
        } else {
            record("auth: basic auth raises a login", false, "nothing was asked")
            record("auth: and names the host", false, "no login")
        }
        tab.answerDialog(true, text: "fin", secondary: "hunter2")
        let signedIn = await basic
        let disposition: URLSession.AuthChallengeDisposition = signedIn.0
        let credential: URLCredential? = signedIn.1
        let usedCredential: Bool = disposition == .useCredential
        let rightUser: Bool = credential?.user == "fin"
        let rightPassword: Bool = credential?.password == "hunter2"
        record(
            "auth: signing in hands the credentials to the server",
            usedCredential && rightUser && rightPassword,
            "\(disposition), user=\(credential?.user ?? "nil")")
        record(
            "auth: the credentials are not written to disk",
            credential?.persistence == URLCredential.Persistence.forSession)

        // cancelling must cancel: default handling would answer the server with nothing
        async let digest = ask(NSURLAuthenticationMethodHTTPDigest)
        for _ in 0..<40 {
            if tab.pendingDialog != nil { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        record("auth: digest raises a login too", tab.pendingDialog != nil)
        tab.answerDialog(false)
        let cancelled = await digest
        record(
            "auth: cancelling cancels the challenge",
            cancelled.0 == .cancelAuthenticationChallenge, "\(cancelled.0)")
        record("auth: nothing is left on screen", tab.pendingDialog == nil)

        let crossOrigin = await ask(NSURLAuthenticationMethodHTTPBasic, host: "cdn.selftest.example")
        record(
            "auth: another origin's subresource never raises a login",
            crossOrigin.0 == .cancelAuthenticationChallenge && tab.pendingDialog == nil, "\(crossOrigin.0)")

        // a link's load the server challenges: the pill names who asks, not the page still shown
        _ = try? await tab.webView.evaluateJavaScript("location = 'https://192.0.2.1:81/'")
        await settle { tab.webView.url?.host() == "192.0.2.1" }
        guard tab.webView.url?.host() == "192.0.2.1" else {
            tab.stopLoading()
            return note("auth: skipped the pending-load sign-in; the load ended at once")
        }
        async let pending = ask(NSURLAuthenticationMethodHTTPBasic, host: "192.0.2.1", port: 81)
        await settle { tab.pendingDialog != nil }
        record(
            "auth: a load's sign-in shows its host in the pill",
            UrlField.displayText(for: tab) == "192.0.2.1:81" && tab.url?.host() == "router.selftest.example",
            UrlField.displayText(for: tab))
        record(
            "auth: and its prompt names the port when it isn't the scheme's",
            tab.pendingDialog?.host == "192.0.2.1:81", tab.pendingDialog?.host ?? "no login")
        record("auth: and covers the page it has yet to replace", tab.pendingDialog?.hidesPage == true)
        tab.answerDialog(false)
        _ = await pending
        tab.stopLoading()
        record("auth: cancelling puts the pill back", UrlField.displayText(for: tab) == "router.selftest.example")
    }
}
#endif
