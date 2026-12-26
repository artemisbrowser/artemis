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
        let misplaced = await Updates.misplacement(of: clean)
        record(
            "update quarantine: a quarantined copy of our own bundle is released, Sparkle's installer tool included",
            misplaced == nil && !held(clean) && !held(clean.appending(path: installer)),
            "\(String(describing: misplaced)), app \(held(clean)), installer \(held(clean.appending(path: installer)))")

        FileManager.default.createFile(atPath: tampered.appending(path: "Contents/MacOS/unsealed").path, contents: Data())
        _ = await Updates.misplacement(of: tampered)
        record(
            "update quarantine: a copy holding a file its seal doesn't cover keeps every quarantine",
            held(tampered) && held(tampered.appending(path: installer)))

        let hidden = URL(filePath: "/private/var/folders/zz/T/AppTranslocation/\(UUID().uuidString)/d/Artemis.app")
        guard let real = copy("real"), let locked = copy("locked") else { return record("update quarantine: more copies", false) }
        let apps = ["real", "tampered", "locked"].map { dir.appending(path: $0) }
        let released = await Updates.misplacement(of: hidden, in: apps) { _ in real }
        record(
            "update quarantine: a hidden copy whose real one is in Applications frees that one and offers one press",
            released == .released(real) && !held(real) && !held(real.appending(path: installer))
                && UpdateFlow.misplaced(.released(real)).offer != nil, "\(String(describing: released))")
        let altered = await Updates.misplacement(of: hidden, in: apps) { _ in tampered }
        record(
            "update quarantine: a changed copy in Applications keeps its quarantine and offers no press",
            altered == .stuck(Misplacement.altered) && held(tampered) && UpdateFlow.misplaced(.stuck("")).offer == nil,
            "\(String(describing: altered))")
        chflags(locked.path, UInt32(UF_IMMUTABLE))
        let refused = await Updates.misplacement(of: hidden, in: apps) { _ in locked }
        chflags(locked.path, 0)
        record(
            "update quarantine: a real copy that can't be changed says so", refused == .stuck(Misplacement.refused),
            "\(String(describing: refused))")
        guard let download = copy("Downloads") else { return record("update quarantine: a copy in Downloads", false) }
        let outside = await Updates.misplacement(of: hidden, in: apps) { _ in download }
        record(
            "update quarantine: a real copy outside Applications is offered a move and left as it was",
            outside == .outside(nil) && held(download), "\(String(describing: outside))")
        let unknown = await Updates.misplacement(of: hidden, in: apps) { _ in nil }
        record(
            "update quarantine: with no real copy to be found it only says what to do",
            unknown == .stuck(Misplacement.unknown) && Updates.original(of: Bundle.main.bundleURL) == nil
                && Updates.original(of: hidden) == nil, "\(String(describing: unknown))")

        let files = FileManager.default
        func folder(_ name: String) -> URL {
            let folder = dir.appending(path: name)
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        @Sendable func inode(_ app: URL) -> Int? { (try? FileManager.default.attributesOfItem(atPath: app.path))?[.systemFileNumber] as? Int }
        func names(_ folder: URL) -> [String] { (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] }
        let shut = folder("shut"), home = folder("home")
        chmod(shut.path, 0o555)
        let moved = await Updates.move(download, into: [shut, home], running: [])
        let there = home.appending(path: "Artemis.app")
        record(
            "update move: the copy lands in the first folder that takes one, free of its quarantine, and the download stays",
            moved == .open(there) && !held(there) && !held(there.appending(path: installer)) && held(download)
                && names(home) == ["Artemis.app"] && names(shut).isEmpty, "\(moved), \(names(home))")
        let first = inode(there)
        let again = await Updates.move(download, into: [shut, home], running: [])
        record("update move: an Artemis as new is opened, not replaced", again == .open(there) && inode(there) == first, "\(again)")
        let newer: @Sendable (URL) -> String = { $0 == download ? "2" : "1" }
        let busy = await Updates.move(download, into: [shut, home], running: [there.standardizedFileURL], build: newer)
        var isRefused = if case .failed = busy { true } else { false }
        record("update move: an older Artemis that is open stays", isRefused && inode(there) == first, "\(busy)")
        let bad = await Updates.move(tampered, into: [shut, home], running: []) { $0 == tampered ? "2" : "1" }
        record(
            "update move: a changed copy never takes an older one's place",
            bad == .failed(Misplacement.altered) && inode(there) == first && names(home) == ["Artemis.app"], "\(bad)")
        // the old copy passes, then the new one fails once it stands in its place
        let failing: @Sendable (URL) -> OSStatus = {
            $0 == there && inode(there) != first ? errSecCSSignatureFailed : errSecSuccess
        }
        let undone = await Updates.move(download, into: [shut, home], running: [], build: newer, check: failing)
        record(
            "update move: a new copy that fails its check in place gives the old one its place back",
            undone == .failed(Misplacement.altered) && inode(there) == first && names(home) == ["Artemis.app"], "\(undone)")
        let replaced = await Updates.move(download, into: [shut, home], running: [], build: newer)
        record(
            "update move: an older Artemis is replaced whole",
            replaced == .open(there) && inode(there) != first && !held(there) && names(home) == ["Artemis.app"], "\(replaced)")
        files.createFile(atPath: there.appending(path: "Contents/MacOS/unsealed").path, contents: Data())
        let kept = inode(there)
        let foreign = await Updates.move(download, into: [shut, home], running: [], build: newer)
        isRefused = if case .failed = foreign { true } else { false }
        record("update move: an app that isn't ours stays", isRefused && inode(there) == kept, "\(foreign)")
        let nowhere = await Updates.move(download, into: [shut], running: [])
        isRefused = if case .failed = nowhere { true } else { false }
        record("update move: with no folder that takes one it says so", isRefused && names(shut).isEmpty, "\(nowhere)")

        let updates = Updates.shared, flow = updates.flow, applications = Updates.applications
        Updates.applications = [home]
        func about() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.title == SettingsPane.about.rawValue } }
        let reason: String? = if case .failed(let why) = foreign { why } else { nil }
        let stuck = Misplacement.stuck(Misplacement.unknown)
        for (name, place, told) in [("a move that fails", .outside(nil), .outside(reason)), ("a copy with no press to offer", stuck, stuck)] {
            updates.pose(.misplaced(place))
            updates.act()
            await settle(.seconds(20)) { about() != nil }
            let opened = about()
            record(
                "update move: \(name) opens About, where the reason is", opened != nil && updates.flow == .misplaced(told),
                "opened \(opened != nil), \(updates.flow)")
            if place == stuck, let opened {
                let tapped = await tapLabelled("Plays the intro and the setup cards again.", in: opened)
                await settle { opened.childWindows?.contains(where: \.isVisible) == true }
                let order = (NSWindow.windowNumbers() ?? []).map(\.intValue)
                let bubble = opened.childWindows?.first(where: \.isVisible).flatMap { order.firstIndex(of: $0.windowNumber) }
                let settings = order.firstIndex(of: opened.windowNumber)
                record(
                    "update move: an info button's bubble opens in front of Settings",
                    bubble.flatMap { bubble in settings.map { bubble < $0 } } == true,
                    "tapped \(tapped), front to back: bubble \(bubble ?? -1), Settings \(settings ?? -1)")
            }
            opened?.close()
            await settle { about() == nil }
        }
        Updates.applications = applications
        updates.pose(flow)
        chmod(shut.path, 0o755)
    }
}
#endif
