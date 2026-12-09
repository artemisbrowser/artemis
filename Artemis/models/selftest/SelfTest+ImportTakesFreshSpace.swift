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
    /// a fresh install's untouched Personal gives way to imported spaces in its profile; a touched one stays
    static func testImportTakesFreshSpace(manager: TabManager) async {
        let saved = manager.spaces, selected = manager.selectedSpaceID
        let other = manager.createProfile(name: "selftest-import", icon: "person.crop.circle")
        defer {
            manager.spaces = saved
            if let space = saved.first(where: { $0.id == selected }) { manager.selectSpace(space, animatePosition: false) }
            manager.deleteProfile(other)
        }
        func land(touch: (Space) -> Void = { _ in }, into profile: UUID = Profile.defaultID) -> [String] {
            let fresh = Space(name: "Personal", icon: "circle.fill", appearance: SpacePreset.all[0].appearance)
            touch(fresh)
            manager.spaces = [fresh]
            let haul = ImportHaul(spaces: ["Work", "Study"].map {
                SpaceData(id: UUID(), name: $0, icon: "square.stack", appearance: SpacePreset.all[1].appearance, profileID: profile)
            })
            _ = manager.importBrowser(haul)
            return manager.spaces.map(\.name)
        }
        let plain = land()
        record("import: a fresh install's untouched Personal gives way to the imported spaces", plain == ["Work", "Study"], "\(plain)")
        let renamed = land(touch: { $0.name = "Home" })
        record("import: a renamed first space stays beside them", renamed == ["Home", "Work", "Study"], "\(renamed)")
        let elsewhere = land(into: other.id)
        record(
            "import: spaces landing only in another profile leave Personal be",
            elsewhere == ["Personal", "Work", "Study"], "\(elsewhere)")
    }

    /// a second space while a test imports, so a fresh lab's lone Personal is never absorbed; returns its removal
    static func anchorSpaces(_ manager: TabManager) -> () -> Void {
        guard manager.spaces.count == 1 else { return {} }
        let anchor = Space(name: "Anchor", icon: "anchor", appearance: SpaceAppearance())
        manager.spaces.append(anchor)
        return {
            if manager.selectedSpaceID == anchor.id, let other = manager.spaces.first(where: { $0 !== anchor }) {
                manager.selectSpace(other, animatePosition: false)
            }
            manager.spaces.removeAll { $0 === anchor }
        }
    }
}
#endif
