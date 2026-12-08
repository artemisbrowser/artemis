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
    /// force each settings pane through a real layout pass: a pane that crashes on
    /// construction would otherwise show up only when Settings is opened
    static func testSettingsPanesRender(manager: TabManager) {
        let panes: [(String, AnyView)] = [
            ("General", AnyView(GeneralSettings())),
            ("About", AnyView(AboutSettings())),
            ("Appearance", AnyView(AppearanceSettings())),
            ("Profiles", AnyView(ProfilesSettings())),
            ("Passwords", AnyView(PasswordsSettings(profileID: manager.currentProfile.id))),
            ("Autofill", AnyView(AutofillSettings(profileID: manager.currentProfile.id))),
            ("Clear Browsing Data", AnyView(ClearBrowsingDataSettings(profile: manager.currentProfile))),
            ("Privacy & Security", AnyView(PrivacySettings())),
            ("Sidebar", AnyView(SidebarSettings())),
            ("Tabs", AnyView(TabsSettings(section: .tabs))),
            ("Split View", AnyView(TabsSettings(section: .split))),
            ("Links", AnyView(LinksSettings())),
            ("Search", AnyView(SearchSettings())),
            ("Media", AnyView(MediaSettings())),
            ("Extensions", AnyView(ExtensionsSettings())),
            ("Add-ons", AnyView(AddonsSettings())),
            ("Intelligence", AnyView(IntelligenceSettings())),
        ]
        for (name, pane) in panes {
            let hosting = NSHostingView(
                rootView: pane
                    .environment(manager)
                    .environment(ExtensionManager.shared)
                    .environment(TooltipState()))
            hosting.frame = NSRect(x: 0, y: 0, width: 700, height: 720)
            hosting.layoutSubtreeIfNeeded()
            record(
                "settings: \(name) pane lays out",
                hosting.fittingSize.width > 0 || hosting.subviews.count > 0)
        }
    }
}
#endif
