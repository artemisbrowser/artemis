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
    static func testZoomStore() {
        // the terminate flush must be on disk the moment it returns, ahead of the 400ms debounce
        let scratch = AppStorageLocation.file("zoom-selftest.json")
        try? FileManager.default.removeItem(at: scratch)
        let flushed = ZoomStore(fileURL: scratch)
        flushed.setZoom(1.75, for: URL(string: "https://flush.selftest.example/")!)
        flushed.saveNow()
        record(
            "zoom: saveNow lands before it returns",
            ZoomStore(fileURL: scratch).levels["flush.selftest.example"] == 1.75)
        try? FileManager.default.removeItem(at: scratch)

        let store = ZoomStore.shared
        let probe = URL(string: "https://selftest.example.com/page")!
        store.setZoom(1.5, for: probe)
        record("zoom: stores per host", abs(store.zoom(for: probe) - 1.5) < 0.001)
        record(
            "zoom: host match ignores www",
            abs(store.zoom(for: URL(string: "https://www.selftest.example.com/other")!) - 1.5) < 0.001)
        record("zoom: unrelated host unaffected",
            abs(store.zoom(for: URL(string: "https://other.example.org")!) - 1.0) < 0.001)
        record("zoom: step up from 1.0 is 1.15", abs(ZoomStore.step(from: 1.0, by: 1) - 1.15) < 0.001)
        record("zoom: step down clamps at floor", abs(ZoomStore.step(from: 0.5, by: -1) - 0.5) < 0.001)
        // the Text size slider leaves zooms between steps
        let between = (ZoomStore.step(from: 1.05, by: -1), ZoomStore.step(from: 0.95, by: 1), ZoomStore.step(from: 1.05, by: 1))
        record(
            "zoom: from between two steps, ⌘- and ⌘+ go to the nearest step that way",
            abs(between.0 - 1) < 0.001 && abs(between.1 - 1) < 0.001 && abs(between.2 - 1.15) < 0.001, "\(between)")
        store.setZoom(1.0, for: probe)
        record("zoom: resetting to 100% forgets the site", store.levels["selftest.example.com"] == nil)
    }

    // MARK: - Live tab behaviour
}
#endif
