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
    static func testAddons() async {
        let addons = Addons.shared
        let defaults = UserDefaults.standard
        let (manifest, base, added) = (Addons.manifest, Addons.base, defaults.object(forKey: Addons.addedKey))
        let (pending, patience) = (Addons.pending, Addons.patience)
        let folder = Addons.folder(.boosts)
        defer {
            addons.uninstall(.boosts)
            (Addons.manifest, Addons.base, Addons.pending, Addons.patience) = (manifest, base, pending, patience)
            defaults.set(added, forKey: Addons.addedKey)
        }
        addons.uninstall(.boosts)
        Addons.pending[.boosts] = nil
        var hooked = 0
        addons.onChange(.boosts) { hooked += 1 }

        func entry(_ data: Data) -> AddonDownload.Entry {
            .init(sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), size: data.count)
        }
        func served(_ data: Data) -> String { "/boosts/editor-\(entry(data).sha256.prefix(8)).js" }
        func file(_ data: Data) -> URL { Addons.file(.boosts, "editor.js", entry(data)) }
        func point(at server: (socket: Int32, port: UInt16)) { Addons.base = URL(string: "http://127.0.0.1:\(server.port)/")! }
        func left() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
        /// off, with a failure to show, nothing on disk and nothing still running
        func failedCleanly() -> Bool {
            !addons.installed.contains(.boosts) && addons.failed[.boosts] != nil && addons.installing.isEmpty && left().isEmpty
        }
        let (v1, v2, v3) = (Data("one".utf8), Data("two!".utf8), Data("three".utf8))
        var wrong = v1
        wrong[0] ^= 1
        guard let server = serveFiles([served(v1): v1, served(v2): v2]), let later = serveFiles([served(v3): v3]),
            let swapped = serveFiles([served(v1): wrong]), let cut = serveFiles([served(v1): v1], cut: 1),
            let slow = serveFiles([served(v1): v1], cut: 1, hold: 4), let gone = serveFiles([:])
        else { return record("addons: the loopback servers start", false) }
        close(gone.socket)
        defer { for socket in [server.socket, later.socket, swapped.socket, cut.socket, slow.socket] { close(socket) } }

        Addons.manifest[.boosts] = ["editor.js": entry(v1)]
        point(at: later)
        await addons.install(.boosts)
        record(
            "addons: a file the server doesn't have (404) fails cleanly, says to check the connection, and the pick isn't kept",
            failedCleanly() && !Addons.added.contains(.boosts) && addons.failed[.boosts] == .unreachable
                && addons.failure(.boosts)?.contains("connection") == true)
        point(at: swapped)
        await addons.install(.boosts)
        record(
            "addons: a file of the right size whose hash doesn't match fails cleanly and says it didn't pass its check",
            failedCleanly() && addons.failed[.boosts] == .refused && addons.failure(.boosts)?.contains("check") == true,
            addons.failure(.boosts) ?? "no failure")
        // a folder that takes no new file stands in for a disk that doesn't
        point(at: server)
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        await addons.install(.boosts)
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let why = addons.failure(.boosts) ?? "no failure"
        record(
            "addons: a file that can't be saved gives macOS's reason, not the connection, and leaves nothing",
            !addons.installed.contains(.boosts) && !Addons.added.contains(.boosts) && left().isEmpty
                && ["permission", "editor.js"].contains(where: why.contains) && !why.contains("connection"), why)
        try? files.removeItem(at: folder)
        record(
            "addons: only a full disk is called one",
            AddonDownload.Failure.unsaved(CocoaError(.fileWriteOutOfSpace)) == .unsaved("There isn't enough space to save it.")
                && AddonDownload.Failure.unsaved(POSIXError(.ENOSPC)) == .unsaved("There isn't enough space to save it.")
                && AddonDownload.Failure.unsaved(CocoaError(.fileWriteNoPermission)) != .unsaved("There isn't enough space to save it."))
        let own = Addons.manifest[.boosts]
        Addons.manifest[.boosts] = nil
        await addons.install(.boosts)
        record(
            "addons: one with nothing to download yet says to check the connection, not that a check failed",
            failedCleanly() && addons.failed[.boosts] == .unreachable, addons.failure(.boosts) ?? "no failure")
        Addons.manifest[.boosts] = own
        point(at: cut)
        await addons.install(.boosts)
        record("addons: a download cut short fails cleanly", failedCleanly())
        point(at: gone)
        await addons.install(.boosts)
        record(
            "addons: with nothing answering (offline) the install fails cleanly as a connection failure",
            failedCleanly() && addons.failed[.boosts] == .unreachable)
        point(at: slow)
        Addons.patience = .seconds(1)
        let began = Date()
        await addons.install(.boosts)
        Addons.patience = patience
        record(
            "addons: a server that stalls is given up on at the deadline, and fails cleanly",
            failedCleanly() && Date().timeIntervalSince(began) < 3, "\(Date().timeIntervalSince(began)) s")

        var refusedByLength = false
        if case .failure(.refused) = await AddonDownload.load(
            URL(string: "http://127.0.0.1:\(server.port)\(served(v2))")!, cap: 2, within: .seconds(5))
        {
            refusedByLength = true
        }
        var streamOverflow = false
        if let stream = LiveLoopback(reply: { _, _ in
            Data("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n".utf8) + Data(repeating: 0x61, count: 1024)
        }) {
            defer { stream.close() }
            if case .failure(.refused) = await AddonDownload.load(
                URL(string: "http://127.0.0.1:\(stream.port)/big")!, cap: 16, within: .seconds(5))
            {
                streamOverflow = true
            }
        }
        record("addons: a download larger than the cap is refused, declared or streamed", refusedByLength && streamOverflow)

        var unserved = false
        if let missing = LiveLoopback(reply: { _, _ in
            Data("HTTP/1.1 404 Not Found\r\nContent-Length: 1024\r\nConnection: close\r\n\r\n".utf8) + Data(repeating: 0x61, count: 1024)
        }) {
            defer { missing.close() }
            if case .failure(.unreachable) = await AddonDownload.load(
                URL(string: "http://127.0.0.1:\(missing.port)/gone")!, cap: 16, within: .seconds(5))
            {
                unserved = true
            }
        }
        record("addons: a 404 whose page is longer than the file counts as not served, never as a wrong file", unserved)

        func bounced(to host: String) async -> Data? {
            let target = "http://\(host):\(server.port)\(served(v1))"
            guard let hop = LiveLoopback(reply: { _, _ in
                Data("HTTP/1.1 302 Found\r\nLocation: \(target)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            }) else { return nil }
            defer { hop.close() }
            return await AddonDownload.get(URL(string: "http://127.0.0.1:\(hop.port)/")!, cap: 64, within: .seconds(5))
        }
        // `localhost` answers too, but only 127.0.0.1 is allowed without HTTPS
        let (kept, strayed) = (await bounced(to: "127.0.0.1"), await bounced(to: "localhost"))
        record(
            "addons: a redirect to another host is followed only where a download may start", kept == v1 && strayed == nil,
            "allowed \(kept?.count ?? -1), elsewhere \(strayed?.count ?? -1)")

        let abandoned = Date()
        let fetching = Task { await AddonDownload.load(URL(string: "http://127.0.0.1:\(slow.port)\(served(v1))")!, cap: 64, within: .seconds(30)) }
        try? await Task.sleep(for: .milliseconds(300))
        fetching.cancel()
        var cancelledCleanly = false
        if case .failure(.unreachable) = await fetching.value { cancelledCleanly = true }
        record(
            "addons: a fetch whose caller is cancelled stops at once, not at the deadline",
            cancelledCleanly && Date().timeIntervalSince(abandoned) < 2, "\(Date().timeIntervalSince(abandoned)) s")

        point(at: server)
        async let first: Void = addons.install(.boosts)
        async let second: Void = addons.install(.boosts)
        _ = await (first, second)
        record(
            "addons: after failures, two installs of one add-on at once store the pinned file once, remember the pick and tell the add-on once",
            addons.installed.contains(.boosts) && Addons.added.contains(.boosts) && Addons.data(.boosts, "editor.js") == v1
                && hooked == 1 && addons.failed.isEmpty && addons.installing.isEmpty && left().count == 1, "hooked \(hooked), \(left())")

        try? Data("onf".utf8).write(to: file(v1))
        let settledChanged = await Addons.settled()
        record(
            "addons: a file changed on disk is refused when read, and at launch its add-on is off",
            Addons.data(.boosts, "editor.js") == nil && !settledChanged.contains(.boosts))
        await addons.update()
        try? FileManager.default.createDirectory(at: folder.appending(path: "retired"), withIntermediateDirectories: true)
        record("addons: the next update puts the changed file right", addons.installed.contains(.boosts) && Addons.data(.boosts, "editor.js") == v1)

        Addons.manifest[.boosts] = ["editor.js": entry(v2)]
        await addons.update()
        record(
            "addons: after an app update pins a new file, the added add-on re-fetches it and drops what it no longer lists",
            addons.installed.contains(.boosts) && Addons.data(.boosts, "editor.js") == v2 && left().count == 1, "\(left())")

        Addons.pending[.boosts] = ["editor.js": entry(v3)]
        let before = hooked
        await addons.update()
        record(
            "addons: pending pins whose file can't be fetched leave the current one in use, with no failure shown",
            addons.installed.contains(.boosts) && Addons.data(.boosts, "editor.js") == v2 && addons.failed.isEmpty
                && Addons.pending[.boosts] != nil && left().count == 1, "\(left())")
        point(at: later)
        await addons.update()
        record(
            "addons: once it can be fetched it takes over, the add-on is told and the old file goes",
            addons.installed.contains(.boosts) && Addons.data(.boosts, "editor.js") == v3 && Addons.pending[.boosts] == nil
                && hooked > before && left().count == 1, "\(left())")

        Addons.manifest[.boosts] = ["editor.js": entry(v1)]
        point(at: gone)
        await addons.update()
        record(
            "addons: an app update whose file can't be fetched turns the add-on off but keeps the pick, to try again",
            !addons.installed.contains(.boosts) && Addons.added.contains(.boosts) && addons.failed[.boosts] != nil)

        var long = v1
        long.append(contentsOf: [0])
        guard let oversize = serveFiles([served(v1): long]) else { return record("addons: a second server starts", false) }
        defer { close(oversize.socket) }
        point(at: oversize)
        await addons.update()
        record(
            "addons: a download longer than its pinned size is refused and never stored",
            !addons.installed.contains(.boosts) && !FileManager.default.fileExists(atPath: file(v1).path))

        point(at: server)
        await addons.update()
        let told = hooked
        addons.uninstall(.boosts)
        record(
            "addons: trying again works, and remove deletes the files, forgets the pick and tells the add-on",
            told > before && !addons.installed.contains(.boosts) && !Addons.added.contains(.boosts) && addons.failed.isEmpty
                && !FileManager.default.fileExists(atPath: folder.path) && hooked == told + 1)

        try? FileManager.default.createDirectory(at: file(v1).deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("o".utf8).write(to: file(v1))
        let settledInterrupted = await Addons.settled()
        record(
            "addons: what an install interrupted by quitting left behind is cleared at launch",
            !settledInterrupted.contains(.boosts) && !FileManager.default.fileExists(atPath: folder.path))

        func within(_ seconds: Double, _ holds: () -> Bool) async -> Bool {
            let end = Date(timeIntervalSinceNow: seconds)
            while !holds(), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
            return holds()
        }
        do {
            Addons.manifest[.boosts] = ["editor.js": entry(v1)]
            guard let late = serveFiles([served(v1): v1], wait: 2), let liar = serveFiles([served(v1): Data(count: 1 << 16)], cut: 600, hold: 10)
            else { return record("addons: the delaying servers start", false) }
            defer { for socket in [late.socket, liar.socket] { close(socket) } }
            point(at: late)
            let installing = Task { await addons.install(.boosts) }
            let busy: Bool = await within(1) { addons.installing.contains(.boosts) }
            addons.uninstall(.boosts)
            await installing.value
            let kept: Bool = addons.installed.contains(.boosts) || Addons.added.contains(.boosts) || !addons.failed.isEmpty
            record(
                "addons: removing an add-on while it installs wins: nothing is kept, on disk or as a pick, and no failure shows",
                busy && !kept && addons.installing.isEmpty && !FileManager.default.fileExists(atPath: folder.path))

            let asked = Date()
            let url = URL(string: "http://127.0.0.1:\(liar.port)\(served(v1))")!
            let refused: Bool = await AddonDownload.get(url, cap: 1024, within: .seconds(4)) == nil
            let waited: Double = Date().timeIntervalSince(asked)
            record("addons: a reply that says it is longer than allowed is refused before its body is read", refused && waited < 1, "\(waited) s")
        }
        do {
            func peak() -> Int64 {
                var info = task_vm_info_data_t()
                var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
                _ = withUnsafeMutablePointer(to: &info) {
                    $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
                }
                return info.ledger_phys_footprint_peak
            }
            func le(_ value: Int, _ width: Int) -> Data { Data((0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
            func joined(_ parts: [Data]) -> Data { parts.reduce(into: Data()) { $0.append($1) } }
            // 1 GiB of zeros, deflated to about 1 MB, in an entry that says it holds 10 bytes
            var packed = Data()
            let filter = try? OutputFilter(.compress, using: .zlib) { packed.append($0 ?? Data()) }
            let zeros = Data(count: 1 << 20)
            for _ in 0..<1024 { try? filter?.write(zeros) }
            try? filter?.finalize()
            let name = Data("ArtemisDevTools.bundle/bomb".utf8)
            let local: Data = joined([le(0x0403_4b50, 4), le(20, 2), le(0, 2), le(8, 2), le(0, 8), le(packed.count, 4), le(10, 4), le(name.count, 2), le(0, 2), name, packed])
            let central: Data = joined([
                le(0x0201_4b50, 4), le(0x0314, 2), le(20, 2), le(0, 2), le(8, 2), le(0, 8), le(packed.count, 4), le(10, 4),
                le(name.count, 2), le(0, 6), le(0o100644 << 16, 4), le(0, 4), name,
            ])
            let end: Data = joined([le(0x0605_4b50, 4), le(0, 4), le(1, 2), le(1, 2), le(central.count, 4), le(local.count, 4), le(0, 2)])
            let bomb = FileManager.default.temporaryDirectory.appending(path: "addons-bomb-\(UUID().uuidString)/ArtemisDevTools.zip")
            try? FileManager.default.createDirectory(at: bomb.deletingLastPathComponent(), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: bomb.deletingLastPathComponent()) }
            try? joined([local, central, end]).write(to: bomb)
            let start = peak()
            let unpacked: Bool = await AddonDownload.unzip(bomb, root: "ArtemisDevTools.bundle") == nil
            let grew = Double(peak() - start) / 1_048_576
            record(
                "addons: a zip entry that inflates far past the size it states (a zip bomb) is refused without inflating it",
                !unpacked && grew < 256 && packed.count > 1000, "peak grew \(Int(grew)) MB, \(packed.count) bytes packed")
        }

        Addons.manifest[.boosts] = ["editor.js": entry(v3)]
        Addons.added.insert(.boosts)
        point(at: gone)
        addons.check(every: .milliseconds(300))
        let fired = await within(3) { addons.failed[.boosts] != nil }
        point(at: later)
        let again = await within(3) { addons.installed.contains(.boosts) }
        addons.check()
        record("addons: the scheduled check runs, then runs again on its own and picks up what the first one couldn't fetch", fired && again)
    }
}
#endif
