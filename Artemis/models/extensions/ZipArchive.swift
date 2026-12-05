// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Compression
import Foundation

/// unpacks a .zip safely in Swift: plain files and folders only, no symlinks, no path traversal,
/// bounded by entry count and uncompressed bytes
nonisolated enum ZipArchive {
    static let defaultMaxBytes = 256 << 20
    static let defaultMaxEntries = 20_000

    private struct Entry {
        let relativePath: String
        let isFolder: Bool
        let method: Int
        let start: Int
        let packed: Int
        let size: Int
    }

    @concurrent static func extract(
        _ zip: URL, to destination: URL, maxBytes: Int = defaultMaxBytes, maxEntries: Int = defaultMaxEntries
    ) async -> Bool {
        guard let archive = try? Data(contentsOf: zip), archive.count >= 22 else { return false }
        let bytes = [UInt8](archive)
        func number(_ at: Int, _ width: Int) -> Int? {
            guard at >= 0, at + width <= bytes.count else { return nil }
            return (0..<width).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        let ends = stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 0xFFFF), by: -1)
        guard let end = ends.first(where: { pos in
            number(pos, 4) == 0x0605_4b50 && number(pos + 20, 2).map { pos + 22 + $0 == bytes.count } == true
        }),
            let count = number(end + 10, 2), count != 0xFFFF, count <= maxEntries,
            let cdSize = number(end + 12, 4),
            var at = number(end + 16, 4), at != 0xFFFF_FFFF, at + cdSize <= end
        else { return false }

        var entries: [Entry] = []
        entries.reserveCapacity(count)
        var total = 0
        for _ in 0..<count {
            guard number(at, 4) == 0x0201_4b50,
                let flags = number(at + 8, 2), flags & 1 == 0,
                let method = number(at + 10, 2), method == 0 || method == 8,
                let packed = number(at + 20, 4),
                let size = number(at + 24, 4),
                let nameLength = number(at + 28, 2),
                let extra = number(at + 30, 2),
                let comment = number(at + 32, 2),
                let mode = number(at + 38, 4).map({ $0 >> 16 }),
                let local = number(at + 42, 4),
                at + 46 + nameLength + extra + comment <= end,
                let name = String(bytes: bytes[(at + 46)..<(at + 46 + nameLength)], encoding: .utf8),
                !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0"),
                number(local, 4) == 0x0403_4b50,
                let localName = number(local + 26, 2),
                let localExtra = number(local + 28, 2)
            else { return false }
            at += 46 + nameLength + extra + comment

            let isFolder = name.hasSuffix("/")
            let parts = name.split(separator: "/", omittingEmptySubsequences: false).dropLast(isFolder ? 1 : 0)
            let kind = mode & 0xF000
            guard !parts.isEmpty,
                !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                kind == (isFolder ? 0x4000 : 0x8000) || kind == 0,
                method != 0 || packed == size,
                size >= 0, size <= maxBytes - total
            else { return false }
            total += size

            let start = local + 30 + localName + localExtra
            guard start >= local + 30, start + packed <= bytes.count else { return false }
            entries.append(Entry(
                relativePath: parts.joined(separator: "/"), isFolder: isFolder,
                method: method, start: start, packed: packed, size: size))
        }

        let fm = FileManager.default
        if (try? destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return false }
        guard (try? fm.createDirectory(at: destination, withIntermediateDirectories: true)) != nil else { return false }
        let destRoot = destination.standardizedFileURL.path

        var written = 0
        for entry in entries {
            let target = destination.appendingPathComponent(entry.relativePath)
            guard target.standardizedFileURL.path.hasPrefix(destRoot + "/") else {
                try? fm.removeItem(at: destination)
                return false
            }
            if entry.isFolder {
                guard (try? fm.createDirectory(at: target, withIntermediateDirectories: true)) != nil else {
                    try? fm.removeItem(at: destination)
                    return false
                }
                continue
            }
            let stored = Data(bytes[entry.start..<(entry.start + entry.packed)])
            let data = entry.method == 0 ? stored : inflate(stored, size: entry.size)
            guard let data, data.count == entry.size, data.count <= maxBytes - written,
                (try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
                (try? data.write(to: target)) != nil
            else {
                try? fm.removeItem(at: destination)
                return false
            }
            written += data.count
        }
        return true
    }

    /// raw DEFLATE that decodes to exactly `size` bytes; stops if output exceeds `size`
    private static func inflate(_ packed: Data, size: Int) -> Data? {
        if size == 0 {
            guard !packed.isEmpty else { return Data() }
            var probe = Data(count: 1)
            let made = probe.withUnsafeMutableBytes { into in
                packed.withUnsafeBytes { src -> Int in
                    guard let dstBase = into.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        let srcBase = src.baseAddress?.assumingMemoryBound(to: UInt8.self)
                    else { return 1 }
                    return compression_decode_buffer(dstBase, 1, srcBase, packed.count, nil, COMPRESSION_ZLIB)
                }
            }
            return made == 0 ? Data() : nil
        }
        guard !packed.isEmpty else { return nil }
        var out = Data(count: size + 1)
        let made = out.withUnsafeMutableBytes { into in
            packed.withUnsafeBytes { src -> Int in
                guard let dstBase = into.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    let srcBase = src.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return 0 }
                return compression_decode_buffer(dstBase, size + 1, srcBase, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        return made == size ? out.prefix(size) : nil
    }
}
