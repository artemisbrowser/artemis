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
    /// The Notification web API: Artemis' own page shim and its permission path.
    /// Nothing here allows a site, so macOS is never asked for authorization.
    static func testSitePermissionProfiles(manager: TabManager) {
        let origin = "https://perprofile.selftest.example", legacy = "https://legacy.perprofile.selftest.example"
        let home = manager.core.defaultProfile
        let work = manager.createProfile(name: "SelfTest Permissions", icon: "person")
        func page(in profile: Profile) -> BrowserTab {
            manager.newTab(url: nil, configuration: BrowserTab.defaultConfiguration(dataStore: profile.dataStore), select: false)
        }
        func onDisk(_ url: URL, _ permission: SitePermission) -> PermissionDecision? {
            AppStorageLocation.loadDurable([String: SitePermissionRecord].self, from: url)?[origin]?.decisions[permission]
        }
        let homeTab = page(in: home), workTab = page(in: work)
        for site in [origin, legacy] { home.sitePermissions.forget(site) }
        var decided: PermissionDecision?
        let shown = manager.selectedTabID
        manager.selectedTabID = homeTab.id
        manager.requestPermission([.camera], origin: origin, tab: homeTab) { decided = $0 }
        manager.answerPermission(.allow, remember: true)
        decided = nil
        manager.selectedTabID = workTab.id
        manager.requestPermission([.camera], origin: origin, tab: workTab) { decided = $0 }
        record(
            "permission profiles: a grant in one profile leaves the site asking in another",
            decided == nil && manager.currentPermissionRequest?.tabID == workTab.id, "\(String(describing: decided))")
        manager.answerPermission(.deny, remember: true)
        decided = nil
        manager.selectedTabID = homeTab.id
        manager.requestPermission([.camera], origin: origin, tab: homeTab) { decided = $0 }
        manager.selectedTabID = shown
        record(
            "permission profiles: a refusal in another profile leaves this one's grant",
            decided == .allow, "\(String(describing: decided))")

        home.sitePermissions.saveNow()
        work.sitePermissions.saveNow()
        let appWide = onDisk(AppStorageLocation.file("permissions.json"), .camera), own = onDisk(work.file("permissions.json"), .camera)
        record(
            "permission profiles: the default profile writes the app-wide file, another profile its own",
            appWide == .allow && own == .deny, "\(String(describing: appWide)) \(String(describing: own))")

        // the file builds before profiles wrote, read afresh as at launch
        home.sitePermissions.set(.allow, for: legacy, .location, ephemeral: false)
        home.sitePermissions.saveNow()
        let reopened = Profile(id: Profile.defaultID, name: "SelfTest Reopened", icon: "person")
        record(
            "permission profiles: an app-wide grant from before profiles stays the default profile's alone",
            reopened.sitePermissions.decision(for: legacy, .location, ephemeral: false) == .allow
                && work.sitePermissions.decision(for: legacy, .location, ephemeral: false) == nil)

        let workIncognito = TabManager(core: manager.core, kind: .incognito)
        workIncognito.openIncognitoSpace(parent: work)
        let homeIncognito = TabManager(core: manager.core, kind: .incognito)
        homeIncognito.openIncognitoSpace(parent: home)
        let workGhost = workIncognito.newTab(url: nil, select: false), homeGhost = homeIncognito.newTab(url: nil, select: false)
        work.sitePermissions.set(.allow, for: origin, .microphone, ephemeral: true)
        var answers: [BrowserTab.ID: PermissionDecision] = [:]
        for tab in [workGhost, homeGhost, workTab] {
            tab.manager?.requestPermission([.microphone], origin: origin, tab: tab) { answers[tab.id] = $0 }
        }
        record(
            "permission profiles: an incognito answer holds only in that profile's incognito windows",
            answers[workGhost.id] == .allow && answers[homeGhost.id] == nil && answers[workTab.id] == nil,
            "\(answers.count) answered")
        for request in manager.permissionQueue where request.origin == origin { request.abandon() }
        manager.permissionQueue.removeAll { $0.origin == origin }
        work.sitePermissions.saveNow()
        record(
            "permission profiles: an incognito answer never reaches disk",
            onDisk(work.file("permissions.json"), .microphone) == nil
                && onDisk(AppStorageLocation.file("permissions.json"), .microphone) == nil)
        workIncognito.windowWillClose()
        homeIncognito.windowWillClose()
        record(
            "permission profiles: closing the last incognito window forgets its answers",
            work.sitePermissions.decision(for: origin, .microphone, ephemeral: true) == nil)

        let opener = "perprofile.selftest.example"
        for profile in [home, work] { ExternalSchemes.allow(site: opener, scheme: "mailto", in: profile.id) }
        work.forgetSites()
        record(
            "permission profiles: Forget All Sites clears only that profile's answers and app grants",
            work.sitePermissions.decision(for: origin, .camera, ephemeral: false) == nil
                && home.sitePermissions.decision(for: origin, .camera, ephemeral: false) == .allow
                && !ExternalSchemes.isAllowed(site: opener, scheme: "mailto", in: work.id)
                && ExternalSchemes.isAllowed(site: opener, scheme: "mailto", in: home.id))
        ExternalSchemes.forget(site: opener, in: home.id)

        manager.close(homeTab)
        manager.close(workTab)
        manager.deleteProfile(work)
        for site in [origin, legacy] { home.sitePermissions.forget(site) }
    }
}
#endif
