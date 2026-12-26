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
    /// a certificate exception is the accepting profile's; incognito's sits in memory under its parent profile
    static func testCertificateProfiles(manager: TabManager) async {
        let host = "staging.selftest.example"
        let home = manager.core.defaultProfile
        let work = manager.createProfile(name: "SelfTest Certificates", icon: "person")
        home.certificateTrust.forget(host)
        func page(in profile: Profile) -> BrowserTab {
            manager.newTab(url: nil, configuration: BrowserTab.defaultConfiguration(dataStore: profile.dataStore), select: false)
        }
        func challenge(_ tab: BrowserTab) -> URLSession.AuthChallengeDisposition? {
            let space = TrustSpace(
                host: host, port: 443, protocol: NSURLProtectionSpaceHTTPS, realm: nil,
                authenticationMethod: NSURLAuthenticationMethodServerTrust)
            space.trust = refusedTrust(for: host)
            var answer: URLSession.AuthChallengeDisposition?
            tab.webView(
                tab.webView,
                didReceive: URLAuthenticationChallenge(
                    protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
                    failureResponse: nil, error: nil, sender: SilentChallengeSender())
            ) { disposition, _ in answer = disposition }
            return answer
        }
        func accept(in tab: BrowserTab) {
            _ = challenge(tab)
            tab.webView(
                tab.webView, didFailProvisionalNavigation: nil,
                withError: NSError(
                    domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted,
                    userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://\(host)/")!]))
            tab.accept(tab.refusedCertificate)
            tab.webView.stopLoading()
        }
        struct Saved: Decodable { var blob: Data }
        func onDisk(_ url: URL) -> Bool {
            AppStorageLocation.loadDurable([String: Saved].self, from: url)?[host] != nil
        }
        let homeTab = page(in: home), workTab = page(in: work)

        accept(in: homeTab)
        record(
            "cert profiles: an exception accepted in one profile is refused in another",
            challenge(homeTab) == .useCredential && challenge(workTab) == .performDefaultHandling)
        let reopened = Profile(id: Profile.defaultID, name: "SelfTest Reopened", icon: "person")
        record(
            "cert profiles: an app-wide exception from before profiles stays the default profile's alone",
            reopened.certificateTrust.hasException(for: host) && !work.certificateTrust.hasException(for: host))

        let workIncognito = TabManager(core: manager.core, kind: .incognito)
        workIncognito.openIncognitoSpace(parent: work)
        let homeIncognito = TabManager(core: manager.core, kind: .incognito)
        homeIncognito.openIncognitoSpace(parent: home)
        let workGhost = workIncognito.newTab(url: nil, select: false), homeGhost = homeIncognito.newTab(url: nil, select: false)
        record(
            "cert profiles: incognito applies no exception saved in a regular window",
            challenge(homeTab) == .useCredential && challenge(homeGhost) == .performDefaultHandling
                && challenge(workGhost) == .performDefaultHandling)
        accept(in: workGhost)
        record(
            "cert profiles: an incognito exception holds only in that profile's incognito windows, never on disk",
            challenge(workGhost) == .useCredential && challenge(workTab) == .performDefaultHandling
                && !onDisk(work.file("certificate-exceptions.json")))
        workIncognito.windowWillClose()
        homeIncognito.windowWillClose()
        record(
            "cert profiles: closing the last incognito window forgets its exceptions",
            !work.certificateTrust.hasException(for: host, ephemeral: true)
                && home.certificateTrust.hasException(for: host))

        accept(in: workTab)
        record(
            "cert profiles: the default profile writes the app-wide file, another profile its own",
            onDisk(AppStorageLocation.file("certificate-exceptions.json")) && onDisk(work.file("certificate-exceptions.json")))
        await PrivacyCleaner.clear([.permissions], range: .all, in: work, manager: manager)
        record(
            "cert profiles: clearing one profile's site permissions keeps another's exceptions",
            challenge(workTab) == .performDefaultHandling && challenge(homeTab) == .useCredential)

        // the app-wide learned list, seeded once into every profile then existing
        let learned = "hsts-seed.selftest.example"
        home.certificateTrust.noteStrictTransport("max-age=600", host: learned, ephemeral: false)
        AppStorageLocation.enqueueDurableNow {}
        UserDefaults.standard.removeObject(forKey: CertificateTrust.strictSeededKey)
        CertificateTrust.seedStrictHosts(into: [home], complete: false)
        let unspent = !UserDefaults.standard.bool(forKey: CertificateTrust.strictSeededKey)
        CertificateTrust.seedStrictHosts(into: [home, work], complete: false)
        CertificateTrust.seedStrictHosts(into: [home, work], complete: true)
        let fresh = manager.createProfile(name: "SelfTest Certificates Later", icon: "person")
        CertificateTrust.seedStrictHosts(into: [home, work, fresh], complete: true)
        record(
            "cert profiles: an unread profile list leaves the seed unspent, and the launch that reads it seeds once",
            unspent && work.certificateTrust.requiresSecureConnection(learned)
                && UserDefaults.standard.bool(forKey: CertificateTrust.strictSeededKey)
                && !fresh.certificateTrust.requiresSecureConnection(learned))
        let seededTab = page(in: work)
        seededTab.webView(
            seededTab.webView, didFailProvisionalNavigation: nil,
            withError: NSError(
                domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted,
                userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://\(learned)/")!]))
        record(
            "cert profiles: a profile existing at migration refuses Continue Anyway for a site the app-wide list learned",
            seededTab.certificateFailure == .final && !fresh.certificateTrust.requiresSecureConnection(learned),
            "\(String(describing: seededTab.certificateFailure))")
        home.certificateTrust.noteStrictTransport("max-age=0", host: learned, ephemeral: false)

        manager.close(seededTab)
        manager.close(homeTab)
        manager.close(workTab)
        manager.deleteProfile(fresh)
        manager.deleteProfile(work)
        home.certificateTrust.forget(host)
    }

    /// a self-signed certificate for staging.selftest.example, which the system refuses
    static func refusedTrust(for host: String, renewed: Bool = false) -> SecTrust? {
        let first = """
            MIIBnjCCAUOgAwIBAgIUU9jXMrlUo+MvX37lv3S3ZlGwFaQwCgYIKoZIzj0EAwIwIzEhMB8GA1UEAwwY
            c3RhZ2luZy5zZWxmdGVzdC5leGFtcGxlMCAXDTI2MTEwNDA2MTkzNFoYDzIxMjYxMDExMDYxOTM0WjAj
            MSEwHwYDVQQDDBhzdGFnaW5nLnNlbGZ0ZXN0LmV4YW1wbGUwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNC
            AARvwC38NPUY4ukENTpoauoulz3AazFFAqcL1EvIRm3gYtnjNVXxNoSD68tyvF6kOvnOrnAtg8b43+XA
            1a+m4jsYo1MwUTAdBgNVHQ4EFgQU5PMzG5lMtfWPJCBsI+BNN5sA4kgwHwYDVR0jBBgwFoAU5PMzG5lM
            tfWPJCBsI+BNN5sA4kgwDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAgNJADBGAiEAsTX5ItpbU4kC
            Jp6Yq/ZjfYqGZQzkna8h8HPZ/xsnAOICIQDyDzyTMVZyxzLT/D/sUGjPVeV7NKAmB/qznLKucauLTw==
            """
        let second = """
            MIIBfDCCASKgAwIBAgIUet4LTcc+qCKm/xPoFVhgercpHjswCgYIKoZIzj0EAwIwIzEhMB8GA1UEAwwY
            c3RhZ2luZy5zZWxmdGVzdC5leGFtcGxlMCAXDTI2MTIyMjE0MjIzMVoYDzIxMjYxMTI4MTQyMjMxWjAj
            MSEwHwYDVQQDDBhzdGFnaW5nLnNlbGZ0ZXN0LmV4YW1wbGUwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNC
            AAQ4eHwBcZDQmR9NkUkiloutJ5FRCkEhH1vNeQ6Mm/Mm31E0PWedhSuDUwcH8kZ6QMkVHG7pEmYsF0Gv
            uVKEOH0rozIwMDAdBgNVHQ4EFgQUFQ9uaxAjqdcp3aOV3ONR0BU4KhUwDwYDVR0TAQH/BAUwAwEB/zAK
            BggqhkjOPQQDAgNIADBFAiAmURR9Le3KYJ3CrRfs9J9ib76fomB6mFd/VEOTe2gD0wIhAKGyi6oPo7+i
            XZr2TQKVD9z44DBzpqMxtnhcaaMVfJPj
            """
        let der = Data(base64Encoded: renewed ? second : first, options: .ignoreUnknownCharacters) ?? Data()
        var trust: SecTrust?
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
        SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, host as CFString), &trust)
        return trust
    }
}
#endif
