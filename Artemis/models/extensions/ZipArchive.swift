// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// unpacks a .zip with `ditto`. the caps count the files on disk, every 50 ms and once `ditto` exits,
/// whatever the archive declares; past either, `ditto` is stopped and `destination` removed
nonisolated enum ZipArchive {
    enum Outcome { case unpacked, failed, tooBig, tooMany }

    @concurrent static func extract(
        _ zip: URL, to destination: URL, maxBytes: Int = 2 << 30, maxEntries: Int = 100_000
    ) async -> Outcome {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, destination.path]
        do { try ditto.run() } catch { return .failed }
        var held = Outcome.unpacked
        repeat {
            try? await Task.sleep(for: .milliseconds(50))
            held = holds(destination, maxBytes: maxBytes, maxEntries: maxEntries)
            if held != .unpacked { ditto.terminate() }
        } while held == .unpacked && ditto.isRunning
        while ditto.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
        if held == .unpacked { held = holds(destination, maxBytes: maxBytes, maxEntries: maxEntries) }
        guard held == .unpacked else {
            try? FileManager.default.removeItem(at: destination)
            return held
        }
        return ditto.terminationReason == .exit && ditto.terminationStatus == 0 ? .unpacked : .failed
    }

    private static func holds(_ folder: URL, maxBytes: Int, maxEntries: Int) -> Outcome {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        var bytes = 0, entries = 0
        while let url = walker?.nextObject() as? URL {
            entries += 1
            bytes += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if entries > maxEntries { return .tooMany }
            if bytes > maxBytes { return .tooBig }
        }
        return .unpacked
    }
}
