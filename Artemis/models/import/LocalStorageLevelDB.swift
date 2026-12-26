// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// Chromium's Local Storage folder, a LevelDB read in place: never locked, written or repaired. Built from LevelDB's
/// doc/log_format.md, doc/table_format.md and its block and write-batch layout notes, and Snappy's format_description.txt.
nonisolated enum LocalStorageLevelDB {
    /// over any cap the folder counts as unreadable
    static let maxBytes = 64 << 20, maxBlock = 8 << 20, maxEntries = 250_000

    private struct Unreadable: Error {}

    /// the newest value of each of `keys` that `origin` stored; nil when the folder won't read within the caps
    static func values(in folder: URL, origin: String, keys: Set<String>) -> [String: String]? {
        guard let all = entries(in: folder) else { return nil }
        let prefix = Array("_\(origin)\u{0}".utf8)
        var out: [String: String] = [:]
        for (key, value) in all where key.starts(with: prefix) {
            let raw = key[prefix.count...]
            guard let name = text(raw) ?? String(bytes: raw, encoding: .ascii), keys.contains(name), let value = text(value[...])
            else { continue }
            out[name] = value
        }
        return out
    }

    /// Chromium's string form: 0 then UTF-16LE, or 1 then Latin-1
    private static func text(_ bytes: ArraySlice<UInt8>) -> String? {
        guard let format = bytes.first else { return nil }
        let rest = bytes.dropFirst()
        switch format {
        case 0:
            guard rest.count % 2 == 0 else { return nil }
            let units = stride(from: rest.startIndex, to: rest.endIndex, by: 2).map { UInt16(rest[$0]) | UInt16(rest[$0 + 1]) << 8 }
            return String(decoding: units, as: UTF16.self)
        case 1: return String(rest.map { Character(Unicode.Scalar($0)) })
        default: return nil
        }
    }

    /// every live key's newest value: the highest sequence number across tables and logs wins, a deletion included
    static func entries(in folder: URL) -> [[UInt8]: [UInt8]]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        var newest: [[UInt8]: (seq: UInt64, value: [UInt8]?)] = [:]
        // `held` caps what keys and values expand to, since shared prefixes let a small block name huge keys
        var budget = maxBytes, held = 0, count = 0
        func put(_ key: [UInt8], _ seq: UInt64, _ value: [UInt8]?) throws {
            count += 1
            held += key.count + (value?.count ?? 0)
            guard count <= maxEntries, held <= maxBytes else { throw Unreadable() }
            if let old = newest[key], old.seq >= seq { return }
            newest[key] = (seq, value)
        }
        do {
            for name in names.sorted() where name.wholeMatch(of: #/[0-9]{1,20}\.(log|ldb|sst)/#) != nil {
                let fd = open(folder.appending(path: name).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                guard fd >= 0 else { continue }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
                guard let data = try handle.read(upToCount: budget + 1) else { continue }
                guard data.count <= budget else { throw Unreadable() }
                budget -= data.count
                if name.hasSuffix(".log") { try log([UInt8](data), put) } else { try table([UInt8](data), put) }
            }
        } catch { return nil }
        return newest.compactMapValues(\.value)
    }

    /// a torn tail or a bad record skips to the next 32 KiB block, as LevelDB's own recovery does
    private static func log(_ b: [UInt8], _ put: ([UInt8], UInt64, [UInt8]?) throws -> Void) throws {
        let blockSize = 32768
        var at = 0, pending: [UInt8]?
        while at < b.count {
            let blockEnd = min((at / blockSize + 1) * blockSize, b.count)
            guard blockEnd - at >= 7 else {
                at = blockEnd
                continue
            }
            let length = Int(b[at + 4]) | Int(b[at + 5]) << 8, type = b[at + 6], start = at + 7
            guard length <= blockEnd - start, type != 0,
                unmask(le(b[at..<at + 4])) == crc(b[at + 6..<start + length])
            else {
                pending = nil
                at = blockEnd
                continue
            }
            let data = b[start..<start + length]
            at = start + length
            switch type {
            case 1:
                pending = nil
                try batch(Array(data), put)
            case 2: pending = Array(data)
            case 3, 4:
                guard pending != nil else { continue }
                pending?.append(contentsOf: data)
                guard let whole = pending, whole.count <= maxBlock else { throw Unreadable() }
                if type == 4 {
                    pending = nil
                    try batch(whole, put)
                }
            default: pending = nil
            }
        }
    }

    /// sequence, count, then Value(key, value) or Deletion(key) records; a batch that won't parse is left out whole
    private static func batch(_ b: [UInt8], _ put: ([UInt8], UInt64, [UInt8]?) throws -> Void) throws {
        var r = Cursor(b: b, at: 0, end: b.count)
        guard let seqBytes = r.take(8), let countBytes = r.take(4) else { return }
        let seq = le(seqBytes), n = le(countBytes)
        guard seq < 1 << 56, n <= UInt64(b.count) else { return }
        var rows: [([UInt8], UInt64, [UInt8]?)] = []
        for i in 0..<n {
            guard let tag = r.byte(), let key = r.string() else { return }
            switch tag {
            case 0: rows.append((Array(key), seq + i, nil))
            case 1:
                guard let value = r.string() else { return }
                rows.append((Array(key), seq + i, Array(value)))
            default: return
            }
        }
        for row in rows { try put(row.0, row.1, row.2) }
    }

    /// footer → index block → data blocks; anything out of range or failing its checksum makes the table unreadable
    private static func table(_ b: [UInt8], _ put: ([UInt8], UInt64, [UInt8]?) throws -> Void) throws {
        guard b.count >= 48, le(b[(b.count - 8)...]) == 0xdb47_7524_8b80_fb57 else { throw Unreadable() }
        var footer = Cursor(b: b, at: b.count - 48, end: b.count - 8)
        guard footer.handle() != nil, let index = footer.handle() else { throw Unreadable() }
        var next = 0
        try walk(block(b, index)) { _, value in
            var r = Cursor(b: Array(value), at: 0, end: value.count)
            // data blocks come in file order, never overlapping, so no block is read twice
            guard let data = r.handle(), data.offset >= next else { throw Unreadable() }
            next = data.offset + data.size + 5
            try walk(block(b, data)) { key, value in
                guard key.count >= 8 else { throw Unreadable() }
                let tag = le(key[(key.count - 8)...])
                switch tag & 0xFF {
                case 0: try put(Array(key[..<(key.count - 8)]), tag >> 8, nil)
                case 1: try put(Array(key[..<(key.count - 8)]), tag >> 8, Array(value))
                default: throw Unreadable()
                }
            }
        }
    }

    /// a block's contents, then a type byte (0 raw, 1 Snappy) and a masked CRC-32C over both
    private static func block(_ b: [UInt8], _ handle: (offset: Int, size: Int)) throws -> [UInt8] {
        let (offset, size) = handle
        guard size <= maxBlock, offset <= b.count, size + 5 <= b.count - offset else { throw Unreadable() }
        let type = b[offset + size]
        guard unmask(le(b[(offset + size + 1)..<(offset + size + 5)])) == crc(b[offset...(offset + size)]) else { throw Unreadable() }
        switch type {
        case 0: return Array(b[offset..<(offset + size)])
        case 1: return try snappy(b[offset..<(offset + size)])
        default: throw Unreadable()
        }
    }

    /// prefix-compressed entries, then restart offsets and their count
    private static func walk(_ b: [UInt8], _ visit: ([UInt8], ArraySlice<UInt8>) throws -> Void) throws {
        guard b.count >= 4 else { throw Unreadable() }
        let restarts = Int(le(b[(b.count - 4)...]))
        guard restarts <= (b.count - 4) / 4 else { throw Unreadable() }
        let end = b.count - 4 - restarts * 4
        var r = Cursor(b: b, at: 0, end: end), key: [UInt8] = [], walked = 0
        while r.at < end {
            guard let shared = r.varint(), let unshared = r.varint(), let length = r.varint(), shared <= key.count,
                let delta = r.take(unshared), let value = r.take(length)
            else { throw Unreadable() }
            key.replaceSubrange(shared..., with: delta)
            // each entry's whole key counts, so a long shared prefix can't multiply work past the cap
            walked += key.count
            guard walked <= maxBytes else { throw Unreadable() }
            try visit(key, value)
        }
    }

    /// the stated length, then literals and back-references into what is already written
    static func snappy(_ s: ArraySlice<UInt8>) throws -> [UInt8] {
        var r = Cursor(b: Array(s), at: 0, end: s.count)
        guard let n = r.varint(), n <= maxBlock else { throw Unreadable() }
        var out: [UInt8] = []
        out.reserveCapacity(n)
        while let tag = r.byte() {
            let length: Int, offset: Int
            switch tag & 3 {
            case 0:
                var stated = Int(tag >> 2)
                if stated >= 60 {
                    guard let wide = r.take(stated - 59) else { throw Unreadable() }
                    stated = Int(le(wide))
                }
                guard let literal = r.take(stated + 1), literal.count <= n - out.count else { throw Unreadable() }
                out += literal
                continue
            case 1:
                guard let low = r.byte() else { throw Unreadable() }
                (length, offset) = (4 + Int(tag >> 2 & 7), Int(tag >> 5) << 8 | Int(low))
            case 2:
                guard let wide = r.take(2) else { throw Unreadable() }
                (length, offset) = (Int(tag >> 2) + 1, Int(le(wide)))
            default:
                guard let wide = r.take(4) else { throw Unreadable() }
                (length, offset) = (Int(tag >> 2) + 1, Int(le(wide)))
            }
            guard offset > 0, offset <= out.count, length <= n - out.count else { throw Unreadable() }
            for _ in 0..<length { out.append(out[out.count - offset]) }
        }
        guard out.count == n else { throw Unreadable() }
        return out
    }

    private struct Cursor {
        let b: [UInt8]
        var at: Int
        let end: Int
        mutating func byte() -> UInt8? {
            guard at < end else { return nil }
            defer { at += 1 }
            return b[at]
        }
        mutating func take(_ n: Int) -> ArraySlice<UInt8>? {
            guard n >= 0, n <= end - at else { return nil }
            defer { at += n }
            return b[at..<(at + n)]
        }
        /// a varint no wider than 32 bits
        mutating func varint() -> Int? {
            var value = 0
            for shift in stride(from: 0, through: 28, by: 7) {
                guard let c = byte() else { return nil }
                value |= Int(c & 0x7F) << shift
                if c < 0x80 { return value <= Int(UInt32.max) ? value : nil }
            }
            return nil
        }
        mutating func string() -> ArraySlice<UInt8>? { varint().flatMap { take($0) } }
        /// offset and size, each a varint64 capped well inside a file we would read
        mutating func handle() -> (offset: Int, size: Int)? {
            guard let offset = wide(), let size = wide() else { return nil }
            return (offset, size)
        }
        private mutating func wide() -> Int? {
            var value = 0
            for shift in stride(from: 0, through: 35, by: 7) {
                guard let c = byte() else { return nil }
                value |= Int(c & 0x7F) << shift
                if c < 0x80 { return value <= maxBytes ? value : nil }
            }
            return nil
        }
    }

    /// little-endian, at most 8 bytes
    private static func le(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? c >> 1 ^ 0x82F6_3B78 : c >> 1 }
    }

    /// CRC-32C (Castagnoli)
    static func crc(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        var c = ~UInt32(0)
        for byte in bytes { c = crcTable[Int(UInt8(truncatingIfNeeded: c) ^ byte)] ^ c >> 8 }
        return ~c
    }

    /// LevelDB stores CRCs rotated and offset so a CRC of data holding CRCs stays well mixed
    private static func unmask(_ stored: UInt64) -> UInt32 {
        let rot = UInt32(truncatingIfNeeded: stored) &- 0xA282_EAD8
        return rot >> 17 | rot << 15
    }
}
