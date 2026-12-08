// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// unpacks a .zip with `ditto`. the caps count the files on disk, every 50 ms and once `ditto` exits,
/// whatever the archive declares; past either, `ditto` is stopped and `destination` removed
nonisolated enum ZipArchive {
    @concurrent static func extract(
        _ zip: URL, to destination: URL, maxBytes: Int = 2 << 30, maxEntries: Int = 100_000
    ) async -> Bool {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, destination.path]
        do { try ditto.run() } catch { return false }
        var fits = true
        repeat {
            try? await Task.sleep(for: .milliseconds(50))
            fits = holds(destination, maxBytes: maxBytes, maxEntries: maxEntries)
            if !fits { ditto.terminate() }
        } while fits && ditto.isRunning
        while ditto.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
        if fits { fits = holds(destination, maxBytes: maxBytes, maxEntries: maxEntries) }
        if !fits { try? FileManager.default.removeItem(at: destination) }
        return fits && ditto.terminationReason == .exit && ditto.terminationStatus == 0
    }

    private static func holds(_ folder: URL, maxBytes: Int, maxEntries: Int) -> Bool {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        var bytes = 0, entries = 0
        while let url = walker?.nextObject() as? URL {
            entries += 1
            bytes += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if entries > maxEntries || bytes > maxBytes { return false }
        }
        return true
    }
}
