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
        testOwedBlocks(manager: manager)
    }

    /// the one-time copy of the app-wide blocks, each call standing in for a launch
    /// Settings names the profile whose permissions it lists only while there is another to mistake it for
    static func testSitePermissionCard(manager: TabManager) async {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: PrivacySettings().environment(manager).environment(ExtensionManager.shared).environment(TooltipState()))
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        setAssistive(true)
        defer {
            setAssistive(false)
            window.close()
        }
        func card(_ title: String) -> Bool {
            labelled(title, in: window, by: ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]) != nil
        }
        let before = manager.profiles.count
        let other = manager.createProfile(name: "SelfTest Card", icon: "person")
        let named = "Site Permissions in “\(manager.currentProfile.name)”"
        await settle(.seconds(5)) { card(named) }
        let two = card(named)
        manager.deleteProfile(other)
        let alone = before == 1 ? "Site Permissions" : named
        await settle(.seconds(5)) { card(alone) }
        record(
            "permission profiles: Settings names the profile on the Site Permissions card only while there is more than one",
            two && card(alone), "two profiles \(two), back to \(before): \(card(alone))")
    }

    private static func testOwedBlocks(manager: TabManager) {
        let defaults = UserDefaults.standard, files = FileManager.default, home = manager.core.defaultProfile
        let keys = [SitePermissionStore.blocksSeededKey, SitePermissionStore.blocksOwedKey], before = keys.map { defaults.object(forKey: $0) }
        let damage = SessionStore.fileURL.appendingPathExtension("unreadable"), wasDamaged = files.fileExists(atPath: damage.path)
        func site(_ name: String) -> String { "https://\(name).owed.selftest.example" }
        func answer(_ profile: Profile, _ name: String) -> PermissionDecision? { profile.sitePermissions.decision(for: site(name), .camera, ephemeral: false) }
        func set(_ decision: PermissionDecision, _ name: String, in profile: Profile) {
            profile.sitePermissions.set(decision, for: site(name), .camera, ephemeral: false)
            profile.sitePermissions.saveNow()
        }
        /// a fresh object for `profile`'s id, as a launch makes
        func reopened(_ profile: Profile) -> Profile {
            profile.sitePermissions.saveNow()
            return Profile(id: profile.id, name: profile.name, icon: "person")
        }
        func folder(_ name: String) -> URL { Profile.directory(for: UUID()).deletingLastPathComponent().appendingPathComponent(name) }
        var work = Profile(name: "SelfTest Owed", icon: "person"), lost = Profile(name: "SelfTest Lost", icon: "person")
        let deleted = UUID(), junk = "selftest-not-a-profile", later = Profile(name: "SelfTest Later", icon: "person")
        defer {
            for name in ["first", "own", "granted", "newer"] { home.sitePermissions.forget(site(name)) }
            for id in [work.id, lost.id, later.id, deleted] { try? files.removeItem(at: Profile.directory(for: id)) }
            try? files.removeItem(at: folder(junk))
            if !wasDamaged { try? files.removeItem(at: damage) }
            for (key, value) in zip(keys, before) { defaults.set(value, forKey: key) }
        }

        keys.forEach { defaults.removeObject(forKey: $0) }
        if !wasDamaged { try? Data("{}".utf8).write(to: damage) }
        for name in ["first", "own"] { set(.deny, name, in: home) }
        set(.allow, "granted", in: home)
        set(.allow, "own", in: work)
        _ = lost.file("permissions.json")
        for url in [Profile.directory(for: deleted), folder(junk)] { try? files.createDirectory(at: url, withIntermediateDirectories: true) }

        SitePermissionStore.copyOwedBlocks(into: [home, work])
        record(
            "owed blocks: a profile gets the app-wide refusals, no grant, and keeps its own answer",
            answer(work, "first") == .deny && answer(work, "own") == .allow && answer(work, "granted") == nil)
        let owed = defaults.stringArray(forKey: SitePermissionStore.blocksOwedKey) ?? []
        record(
            "owed blocks: after a damaged session the profiles it left out stay owed; a stray folder isn't one",
            owed.contains(lost.id.uuidString) && !owed.contains(work.id.uuidString) && !owed.contains(junk), "\(owed.count) owed")

        work.sitePermissions.forget(site("first"))
        set(.deny, "newer", in: home)
        work = reopened(work)
        SitePermissionStore.copyOwedBlocks(into: [home, work, later])
        record("owed blocks: a removed one stays removed at the next launch, while a lost session is awaited", answer(work, "first") == nil)
        record("owed blocks: a newer block isn't copied", answer(work, "newer") == nil)
        record("owed blocks: a profile made since gets none", answer(later, "first") == nil)

        let lostFile = lost.file("permissions.json")
        AppStorageLocation.enqueueDurableNow {
            AppStorageLocation.writeFailure = { $0 == lostFile ? CocoaError(.fileWriteOutOfSpace) : nil }
        }
        SitePermissionStore.copyOwedBlocks(into: [home, work, lost])
        let refused = answer(lost, "first"), isOwed = defaults.stringArray(forKey: SitePermissionStore.blocksOwedKey)?.contains(lost.id.uuidString) == true
        AppStorageLocation.enqueueDurableNow {
            AppStorageLocation.writeFailure = nil
            AppStorageLocation.forgetUnsaved([lostFile])
        }
        record("owed blocks: a copy the disk refuses leaves the site asking and the profile owed", refused == nil && isOwed, "\(refused?.rawValue ?? "asks"), owed \(isOwed)")
        lost = reopened(lost)
        SitePermissionStore.copyOwedBlocks(into: [home, work, lost])
        record("owed blocks: and it lands at the next launch, on disk", answer(lost, "first") == .deny && answer(reopened(lost), "first") == .deny)

        let left = (try? files.contentsOfDirectory(atPath: Profile.directory(for: deleted).path)) ?? ["gone"]
        record("owed blocks: a deleted profile's leftover folder is never written to", left.isEmpty, "\(left)")
        if !wasDamaged {
            try? files.removeItem(at: damage)
            SitePermissionStore.copyOwedBlocks(into: [home, work, lost])
            record(
                "owed blocks: with the session whole nothing stays owed",
                defaults.bool(forKey: SitePermissionStore.blocksSeededKey) && defaults.object(forKey: SitePermissionStore.blocksOwedKey) == nil)
        } else {
            note("owed blocks: this lab's session was already damaged, so the end of the copy wasn't checked")
        }
    }
}
#endif
