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
    /// Choosing to trust a certificate the system refuses. The exception blob is
    /// bound to the certificate that produced it, which is what stops "trust
    /// this host" from meaning "trust anything this host ever presents".
    static func testCertificateTrust() async {
        let host = "staging.selftest.example"
        let certs = BrowserCore.shared.defaultProfile.certificateTrust
        certs.forget(host)
        record("certs: nothing is trusted to start with", !certs.hasException(for: host))

        // no exception without a certificate seen for this host
        let failed = BrowserTab()
        failed.webView(
            failed.webView, didFailProvisionalNavigation: nil,
            withError: NSError(
                domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted,
                userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://\(host)/")!]))
        let offered = failed.certificateFailure == .overridable
        failed.accept(failed.refusedCertificate)
        record(
            "certs: no certificate seen means no exception",
            offered && failed.certificateFailure == .overridable && failed.loadError != nil)
        record("certs: and nothing was recorded", !certs.hasException(for: host))

        // which failures are worth a "continue anyway" and which aren't
        func urlError(_ code: Int) -> NSError { NSError(domain: NSURLErrorDomain, code: code) }
        let overridable: [Int] = [
            NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
            NSURLErrorServerCertificateHasUnknownRoot,
        ]
        let ordinary: [Int] = [
            NSURLErrorCannotFindHost, NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut,
        ]
        record(
            "certs: an untrusted or expired certificate can be overruled",
            overridable.allSatisfy { CertificateTrust.isOverridable(urlError($0)) })
        record(
            "certs: an ordinary network failure is not offered a way past",
            ordinary.allSatisfy { !CertificateTrust.isOverridable(urlError($0)) })
        record(
            "certs: a failure from another domain is not a certificate problem",
            !CertificateTrust.isOverridable(NSError(domain: "WebKitErrorDomain", code: 102)))

        func refused() -> SecTrust? { refusedTrust(for: host) }
        func applies(_ host: String, ephemeral: Bool) -> Bool {
            refused().map { certs.applyException(to: $0, host: host, ephemeral: ephemeral) } ?? false
        }
        record("certs: an unstored exception is never applied", refused() != nil && !applies(host, ephemeral: true))

        // incognito's exception lives in memory, for incognito pages, until the last window closes
        record(
            "certs: incognito's exception is accepted but never saved",
            refused().map { certs.addException(for: host, trust: $0, ephemeral: true) } == true
                && !certs.hasException(for: host))
        record(
            "certs: and applies to incognito pages only",
            applies(host, ephemeral: true) && !applies(host, ephemeral: false))
        certs.forgetEphemeral()
        record("certs: closing incognito forgets it", !applies(host, ephemeral: true))

        // an HSTS-preloaded site, never loaded: no way past its certificate failures
        let strict = "staging.selftest.dev"
        certs.forget(strict)
        record(
            "certs: an HSTS-preloaded site requires a secure connection",
            ["mail.google.com", "github.com", strict].allSatisfy { certs.requiresSecureConnection($0) })
        record("certs: an ordinary site does not", !certs.requiresSecureConnection(host))

        // a site that sent Strict-Transport-Security itself, not preloaded
        let learned = "hsts.selftest.example"
        certs.noteStrictTransport("max-age=600; includeSubDomains", host: learned, ephemeral: false)
        record(
            "certs: a site that sent HSTS requires a secure connection, and so do its subdomains",
            certs.requiresSecureConnection(learned)
                && certs.requiresSecureConnection("deep.sub.\(learned)"))
        certs.noteStrictTransport("Max-Age=\"600\"", host: learned, ephemeral: false)
        record(
            "certs: without includeSubDomains it covers the host alone",
            certs.requiresSecureConnection(learned)
                && !certs.requiresSecureConnection("sub.\(learned)"))
        certs.noteStrictTransport("includeSubDomains", host: learned, ephemeral: false)
        record("certs: a header with no max-age changes nothing", certs.requiresSecureConnection(learned))
        certs.noteStrictTransport("max-age=0", host: learned, ephemeral: false)
        record("certs: max-age=0 forgets the site", !certs.requiresSecureConnection(learned))
        certs.noteStrictTransport("max-age=600", host: learned, ephemeral: true)
        record(
            "certs: HSTS learned in incognito holds for incognito pages only",
            certs.requiresSecureConnection(learned, ephemeral: true)
                && !certs.requiresSecureConnection(learned))
        certs.forgetEphemeral()
        record(
            "certs: and goes when incognito closes",
            !certs.requiresSecureConnection(learned, ephemeral: true))
        for header in ["max-age=infinity", "max-age=1e9", "max-age=-600", "max-age="] {
            certs.noteStrictTransport(header, host: learned, ephemeral: true)
        }
        record(
            "certs: a max-age that isn't plain digits is ignored",
            !certs.requiresSecureConnection(learned, ephemeral: true))
        certs.noteStrictTransport("max-age=\(String(repeating: "9", count: 400))", host: learned, ephemeral: true)
        record(
            "certs: a huge max-age holds, capped",
            certs.requiresSecureConnection(learned, ephemeral: true))
        certs.forgetEphemeral()

        func certificateFailed(on host: String) -> (BrowserTab, URLSession.AuthChallengeDisposition?) {
            let tab = BrowserTab()
            let space = TrustSpace(
                host: host, port: 443, protocol: NSURLProtectionSpaceHTTPS, realm: nil,
                authenticationMethod: NSURLAuthenticationMethodServerTrust)
            space.trust = refused()
            var answer: URLSession.AuthChallengeDisposition?
            tab.webView(
                tab.webView,
                didReceive: URLAuthenticationChallenge(
                    protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
                    failureResponse: nil, error: nil, sender: SilentChallengeSender())
            ) { disposition, _ in answer = disposition }
            tab.webView(
                tab.webView, didFailProvisionalNavigation: nil,
                withError: NSError(
                    domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted,
                    userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://\(host)/")!]))
            return (tab, answer)
        }
        let (strictTab, _) = certificateFailed(on: strict)
        strictTab.accept(strictTab.refusedCertificate)
        record(
            "certs: an HSTS site's certificate failure is final, certificate in hand",
            strictTab.certificateFailure == .final && strictTab.serverTrusts[strict] != nil
                && !certs.hasException(for: strict, ephemeral: true),
            "\(String(describing: strictTab.certificateFailure))")
        certs.noteStrictTransport("max-age=600", host: learned, ephemeral: false)
        let (learnedTab, _) = certificateFailed(on: learned)
        learnedTab.accept(learnedTab.refusedCertificate)
        record(
            "certs: a site that sent HSTS gets no Continue Anyway",
            learnedTab.certificateFailure == .final && !certs.hasException(for: learned),
            "\(String(describing: learnedTab.certificateFailure))")
        certs.noteStrictTransport("max-age=0", host: learned, ephemeral: false)
        let (ordinaryTab, _) = certificateFailed(on: host)
        ordinaryTab.accept(ordinaryTab.refusedCertificate)
        ordinaryTab.webView.stopLoading()
        record(
            "certs: an ordinary site's certificate can still be accepted",
            ordinaryTab.certificateFailure == nil && certs.hasException(for: host))

        // exceptions saved before the site required a secure connection
        let planted = refused().map {
            certs.addException(for: strict, trust: $0, ephemeral: false)
                && certs.addException(for: strict, trust: $0, ephemeral: true)
        } == true
        record(
            "certs: a stored or incognito exception never applies to an HSTS site",
            planted && !applies(strict, ephemeral: false) && !applies(strict, ephemeral: true)
                && applies(host, ephemeral: false))
        record(
            "certs: nor does its page's challenge use one",
            certificateFailed(on: strict).1 == .performDefaultHandling
                && certificateFailed(on: host).1 == .useCredential)
        func page(on host: String) async -> BrowserTab {
            let tab = BrowserTab()
            tab.webView.loadHTMLString("<html></html>", baseURL: URL(string: "https://\(host)/"))
            await settle(.seconds(6)) { tab.url?.host() == host && !tab.webView.isLoading }
            return tab
        }
        let strictPage = await page(on: strict)
        let ordinaryPage = await page(on: host)
        record(
            "certs: so its page still reads Secure, while an ordinary host's reads Not Secure",
            strictPage.isSecure && ordinaryPage.url?.host() == host && !ordinaryPage.isSecure,
            "\(String(describing: strictPage.url)) \(String(describing: ordinaryPage.url))")
        record(
            "certs: saved logins, passkeys and cards reach no https page or frame on a host with an exception",
            strictPage.offersCredentials(to: "https://\(strict)") && !ordinaryPage.offersCredentials(to: "https://\(host)")
                && !strictPage.offersCredentials(to: "https://\(host)")
                && !ordinaryPage.offersCredentials(to: "https://\(strict)")
                && strictPage.offersCredentials(to: "http://\(host)")
                && !strictPage.offersCredentials(to: "http://\(host)", under: "https://\(host)"))
        ordinaryPage.webView.load(URLRequest(url: URL(string: "http://localhost:1/")!))
        record(
            "certs: nor while the page with the exception is loading another address",
            !ordinaryPage.offersCredentials(to: "https://\(strict)"), ordinaryPage.webView.url?.absoluteString ?? "nil")
        ordinaryPage.webView.stopLoading()
        let listed = certs.hasException(for: strict)
        certs.forget(strict)
        record(
            "certs: Stop Trusting still lists and forgets it",
            listed && !certs.hasException(for: strict, ephemeral: true))
        certs.forget(host)

        struct Saved: Codable { var blob: Data; var expires: Date }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-cert-expiry-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func trust(_ entries: some Encodable) -> (CertificateTrust, URL) {
            let file = folder.appendingPathComponent("\(UUID().uuidString).json")
            if let data = try? JSONEncoder().encode(entries) { AppStorageLocation.writeDurableNow(data, to: file, keepsBackup: false) }
            return (CertificateTrust(fileURL: file, strictURL: folder.appendingPathComponent("\(UUID().uuidString)-strict.json")), file)
        }
        let (stale, _) = trust([
            "old.selftest.example": Saved(blob: Data([1]), expires: .now.addingTimeInterval(-60)),
            "new.selftest.example": Saved(blob: Data([1]), expires: .now.addingTimeInterval(3600)),
        ])
        let (bare, _) = trust(["bare.selftest.example": Data([1])])
        let (fresh, freshFile) = trust([String: Data]())
        let added = refused().map { fresh.addException(for: host, trust: $0, ephemeral: false) } == true
        let term = AppStorageLocation.loadDurable([String: Saved].self, from: freshFile)?[host]?.expires.timeIntervalSinceNow ?? 0
        record(
            "certs: a saved exception lasts a week, then lapses; one saved without a date gets a week from now",
            !stale.hasException(for: "old.selftest.example") && stale.hasException(for: "new.selftest.example")
                && bare.hasException(for: "bare.selftest.example") && added && abs(term - 7 * 86_400) < 120,
            "term \(Int(term)) s")
        record(
            "certs: an exception saved in a regular window never applies to an incognito page",
            refused().map { fresh.applyException(to: $0, host: host, ephemeral: true) } == false && fresh.hasException(for: host))

        struct Strict: Codable { var expires: Date; var includesSubdomains: Bool }
        let seed = folder.appendingPathComponent("seed-strict.json"), learntFile = folder.appendingPathComponent("many-strict.json")
        let many = CertificateTrust(fileURL: folder.appendingPathComponent("many.json"), strictURL: learntFile)
        let hosts = Dictionary(uniqueKeysWithValues: (0..<3000).map {
            ("h\($0).sub\($0 % 97).selftest.example", Strict(expires: .now.addingTimeInterval(86_400), includesSubdomains: $0 % 3 == 0))
        })
        if let data = try? JSONEncoder().encode(hosts) { AppStorageLocation.writeDurableNow(data, to: seed, keepsBackup: false) }
        many.learnStrictHosts(from: seed)
        var learnt = 0
        let cost = measure(iterations: 20) {
            learnt += 1
            many.noteStrictTransport("max-age=600", host: "new\(learnt).selftest.example", ephemeral: false)
        }
        AppStorageLocation.enqueueDurableNow {}
        let reread = CertificateTrust(fileURL: folder.appendingPathComponent("many.json"), strictURL: learntFile)
        record(
            "certs: a page's new HSTS host among 3000 learnt costs the main thread under 1 ms, and is on disk after a flush",
            cost < 0.001 && reread.requiresSecureConnection("new\(learnt).selftest.example")
                && reread.requiresSecureConnection("h7.sub7.selftest.example"),
            ms(cost))
    }
}
#endif
