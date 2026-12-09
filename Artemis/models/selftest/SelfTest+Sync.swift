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
    // MARK: - Profiles, incognito windows & space creation

    /// an incognito window's manager, without the window: the same model the
    /// window root builds, with a blank page where its bar would open the first
    static func makeIncognito(from manager: TabManager) -> TabManager {
        let incognito = TabManager(core: manager.core, kind: .incognito)
        incognito.openIncognitoSpace(parent: manager.currentProfile)
        incognito.newTab()
        return incognito
    }
}
#endif
