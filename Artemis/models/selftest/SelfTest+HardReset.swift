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
    /// the reset names only Artemis' own folders, and its sweep removes those and nothing beside them
    static func testHardReset() async {
        let fm = FileManager.default
        let library = fm.temporaryDirectory.appendingPathComponent("selftest-reset-\(UUID().uuidString)")
        let backups = ["Application Support/Lab.pre-container-1700000000", "HTTPStorages/lab.id.binarycookies.pre-container-1"]
        let lookalikes = [
            "Application Support/Lab.pre-container-", "Application Support/Lab.pre-container-1x",
            "Application Support/Lab2.pre-container-1", "WebKit/other.id.pre-container-1",
        ]
        for path in backups + lookalikes {
            try? fm.createDirectory(at: library.appending(path: path), withIntermediateDirectories: true)
        }
        let paths = HardReset.paths(library: library, folder: "Lab", bundleID: "lab.id")
        record(
            "hard reset: every path sits two levels inside the Library, and a missing name gives none",
            !paths.isEmpty
                && paths.allSatisfy { $0.deletingLastPathComponent().deletingLastPathComponent().path == library.path }
                && HardReset.paths(library: library, folder: "", bundleID: "lab.id").isEmpty
                && HardReset.paths(library: library, folder: "Lab", bundleID: "").isEmpty)
        let named = Set(paths.map { $0.path.dropFirst(library.path.count + 1) })
        record(
            "hard reset: it names the container migration's backups, and nothing only like them",
            backups.allSatisfy { named.contains(Substring($0)) } && lookalikes.allSatisfy { !named.contains(Substring($0)) },
            named.sorted().joined(separator: ", "))
        for path in lookalikes { try? fm.removeItem(at: library.appending(path: path)) }

        // a test run's Keychain is in memory: nothing here reaches the login keychain
        Keychain.put(Keychain.cards, "selftest-card", Data("4111111111111111".utf8))
        Keychain.put(Keychain.passwords, "selftest-reset", Data("kept".utf8))
        HardReset.eraseKeychain(passwords: false)
        record(
            "hard reset: card numbers leave the Keychain, and saved passwords stay unless asked",
            Keychain.accounts(Keychain.cards).isEmpty && Keychain.secret(Keychain.passwords, "selftest-reset") != nil)
        Keychain.delete(Keychain.passwords, "selftest-reset")

        let marker = HardReset.marker(library: library, folder: "Lab")
        let bystander = library.appending(path: "WebKit/other.app/data")
        var swept = true
        // no process has this pid, so each sweep starts at once; no app is reopened
        for domain in ["selftest.hardreset.none", ""] {
            for file in paths.map({ $0.appending(path: "data") }) + [bystander] {
                try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data("x".utf8).write(to: file)
            }
            let shell = HardReset.sweep(after: 99_999, paths: paths, marker: marker, domain: domain, reopening: nil)
            await settle { !shell.isRunning }
            swept =
                swept && !shell.isRunning && shell.terminationStatus == 0
                && paths.filter { $0.path != marker.deletingLastPathComponent().path }.allSatisfy { !fm.fileExists(atPath: $0.path) }
                && fm.fileExists(atPath: bystander.path)
                && (try? fm.contentsOfDirectory(atPath: marker.deletingLastPathComponent().path)) == [marker.lastPathComponent]
        }
        record(
            "hard reset: the sweep removes every path and leaves its neighbour, with a defaults domain or none, and marks the container migrated",
            swept)
        try? fm.removeItem(at: library)
    }
}
#endif
