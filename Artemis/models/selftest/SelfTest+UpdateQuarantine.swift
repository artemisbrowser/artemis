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
    /// copies of this bundle quarantined the way a disk image leaves a drag-installed app, in a temp folder
    static func testUpdateQuarantine() async {
        let dir = FileManager.default.temporaryDirectory.appending(path: "selftest-quarantine-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let quarantine = "com.apple.quarantine", stamp = "0081;6750a000;Safari;"
        let installer = "Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
        func held(_ file: URL) -> Bool { getxattr(file.path, quarantine, nil, 0, 0, XATTR_NOFOLLOW) >= 0 }
        func copy(_ name: String) -> URL? {
            let app = dir.appending(path: "\(name)/Artemis.app")
            guard (try? FileManager.default.createDirectory(
                    at: app.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
                (try? FileManager.default.copyItem(at: Bundle.main.bundleURL, to: app)) != nil
            else { return nil }
            for file in [app, app.appending(path: installer)] {
                setxattr(file.path, quarantine, stamp, stamp.utf8.count, 0, XATTR_NOFOLLOW)
            }
            return app
        }
        guard let clean = copy("clean"), let tampered = copy("tampered"),
            held(clean.appending(path: installer)), held(tampered)
        else { return record("update quarantine: quarantined copies of the bundle", false) }
        let ready = await Updates.ready(clean)
        record(
            "update quarantine: a quarantined copy of our own bundle is released, Sparkle's installer tool included",
            ready && !held(clean) && !held(clean.appending(path: installer)),
            "ready \(ready), app \(held(clean)), installer \(held(clean.appending(path: installer)))")

        FileManager.default.createFile(atPath: tampered.appending(path: "Contents/MacOS/unsealed").path, contents: Data())
        _ = await Updates.ready(tampered)
        record(
            "update quarantine: a copy holding a file its seal doesn't cover keeps every quarantine",
            held(tampered) && held(tampered.appending(path: installer)))

        let translocated = URL(filePath: "/private/var/folders/zz/T/AppTranslocation/\(UUID().uuidString)/d/Artemis.app")
        let movable = await Updates.ready(translocated)
        let flow = UpdateFlow.misplaced
        record(
            "update quarantine: a translocated copy is told to move to Applications, in the sidebar pill too",
            !movable && flow.showsPill && flow.offer == nil && flow.title == "Move to Applications to update",
            "ready \(movable), \(flow.title ?? "nil")")
    }
}
#endif
