// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

/// writes LevelDB log and table files the way LevelDB's format documents lay them out, for the reader's fixtures
enum LevelDBWriter {
    static func varint(_ v: Int) -> [UInt8] {
        var v = v, out: [UInt8] = []
        while v >= 0x80 {
            out.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        return out + [UInt8(v)]
    }
    static func le(_ v: UInt64, _ width: Int) -> [UInt8] { (0..<width).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
    static func masked(_ bytes: [UInt8]) -> [UInt8] {
        let c = LocalStorageLevelDB.crc(bytes[...])
        return le(UInt64((c >> 15 | c << 17) &+ 0xA282_EAD8), 4)
    }

    /// Chromium's Local Storage key and value forms
    static func key(_ origin: String, _ name: String) -> [UInt8] { Array("_\(origin)\u{0}".utf8) + [1] + Array(name.utf8) }
    static func utf16(_ s: String) -> [UInt8] { [0] + s.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] } }
    static func latin1(_ s: String) -> [UInt8] { [1] + s.unicodeScalars.map { UInt8($0.value) } }

    static func batch(_ seq: UInt64, _ ops: [([UInt8], [UInt8]?)]) -> [UInt8] {
        var out = le(seq, 8) + le(UInt64(ops.count), 4)
        for (key, value) in ops {
            out += [value == nil ? 0 : 1] + varint(key.count) + key
            if let value { out += varint(value.count) + value }
        }
        return out
    }

    /// records split into FIRST/MIDDLE/LAST where a 32 KiB block ends
    static func log(_ batches: [[UInt8]]) -> [UInt8] {
        var out: [UInt8] = []
        for data in batches {
            var rest = data[...], first = true
            repeat {
                let left = 32768 - out.count % 32768
                if left < 7 {
                    out += [UInt8](repeating: 0, count: left)
                    continue
                }
                let n = min(rest.count, left - 7), last = n == rest.count
                let type: UInt8 = first && last ? 1 : first ? 2 : last ? 4 : 3
                let fragment = Array(rest.prefix(n))
                out += masked([type] + fragment) + [UInt8(n & 0xFF), UInt8(n >> 8), type] + fragment
                rest = rest.dropFirst(n)
                first = false
            } while !rest.isEmpty
        }
        return out
    }

    static func block(_ entries: [([UInt8], [UInt8])], restartEvery: Int = 4) -> [UInt8] {
        var out: [UInt8] = [], restarts: [Int] = [], last: [UInt8] = []
        for (i, (key, value)) in entries.enumerated() {
            var shared = 0
            if i % restartEvery == 0 {
                restarts.append(out.count)
            } else {
                while shared < min(key.count, last.count) && key[shared] == last[shared] { shared += 1 }
            }
            out += varint(shared) + varint(key.count - shared) + varint(value.count) + key[shared...] + value
            last = key
        }
        if restarts.isEmpty { restarts = [0] }
        return out + restarts.flatMap { le(UInt64($0), 4) } + le(UInt64(restarts.count), 4)
    }

    /// a table of (user key, sequence, value or deletion), `perBlock` entries to a data block
    static func table(
        _ rows: [([UInt8], UInt64, [UInt8]?)], snappy compress: Bool, perBlock: Int = 3, restartEvery: Int = 4, indexRepeats: Int = 1,
        indexKey: [UInt8]? = nil
    ) -> [UInt8] {
        var file: [UInt8] = []
        func emit(_ contents: [UInt8], _ compress: Bool) -> [UInt8] {
            let body = compress ? snappy(contents) : contents, offset = file.count
            file += body + [compress ? 1 : 0] + masked(body + [compress ? 1 : 0])
            return varint(offset) + varint(body.count)
        }
        let sorted = rows.sorted { $0.0 == $1.0 ? $0.1 > $1.1 : $0.0.lexicographicallyPrecedes($1.0) }
        var index: [([UInt8], [UInt8])] = []
        for start in stride(from: 0, to: sorted.count, by: perBlock) {
            let chunk = sorted[start..<min(start + perBlock, sorted.count)].map { row in
                (row.0 + le(row.1 << 8 | (row.2 == nil ? 0 : 1), 8), row.2 ?? [])
            }
            let handle = emit(block(chunk, restartEvery: restartEvery), compress)
            index += Array(repeating: (chunk.last!.0, handle), count: indexRepeats)
        }
        func finish(_ handles: [UInt8]) -> [UInt8] {
            file + handles + [UInt8](repeating: 0, count: 40 - handles.count) + le(0xdb47_7524_8b80_fb57, 8)
        }
        let meta = emit(block([]), false)
        guard let long = indexKey else { return finish(meta + emit(block(index, restartEvery: 1), compress)) }
        // one separator that every later index entry shares whole
        var top: [UInt8] = []
        for (i, entry) in index.enumerated() {
            let head: [UInt8] = i == 0 ? varint(0) + varint(long.count) : varint(long.count) + varint(0)
            top += head + varint(entry.1.count) + (i == 0 ? long : []) + entry.1
        }
        return finish(meta + emit(top + le(0, 4) + le(1, 4), false))
    }

    /// greedy Snappy: literals and both short and long copies, overlapping ones included
    static func snappy(_ input: [UInt8]) -> [UInt8] {
        var out = varint(input.count), literal: [UInt8] = [], i = 0
        func flush() {
            var rest = literal[...]
            while !rest.isEmpty {
                let n = min(rest.count, 65536)
                if n <= 60 { out.append(UInt8(n - 1) << 2) } else if n <= 256 { out += [60 << 2, UInt8(n - 1)] } else { out += [61 << 2] + le(UInt64(n - 1), 2) }
                out += rest.prefix(n)
                rest = rest.dropFirst(n)
            }
            literal = []
        }
        while i < input.count {
            var best = 0, offset = 0
            for back in stride(from: 1, through: min(i, 2047), by: 1) {
                var n = 0
                while i + n < input.count && n < 64 && input[i + n] == input[i - back + n] { n += 1 }
                if n > best { (best, offset) = (n, back) }
            }
            guard best >= 4 else {
                literal.append(input[i])
                i += 1
                continue
            }
            flush()
            if best <= 11 { out += [UInt8(offset >> 8) << 5 | UInt8(best - 4) << 2 | 1, UInt8(offset & 0xFF)] } else { out += [UInt8(best - 1) << 2 | 2] + le(UInt64(offset), 2) }
            i += best
        }
        flush()
        return out
    }
}

extension SelfTest {
    /// Local Storage folders written by our LevelDB writer: tables, logs, both, deletions, fragments, caps and corruption
    static func testLocalStorageRead() async {
        let lab = LabHome()
        defer { lab.remove() }
        typealias W = LevelDBWriter
        let origin = "file://"
        func write(_ bytes: [UInt8], _ path: String) { try? Data(bytes).write(to: lab.url(path)) }
        func read(_ dir: String, _ keys: Set<String>) async -> [String: String]? {
            let folder = lab.home.appending(path: dir)
            return await Task.detached { LocalStorageLevelDB.values(in: folder, origin: origin, keys: keys) }.value
        }

        let unicode = #"[{"name":"Café ☕️ 日本 🧪"}]"#, repeated = String(repeating: "spaces-and-tabs ", count: 40)
        let tableRows: [([UInt8], UInt64, [UInt8]?)] = [
            (Array("VERSION".utf8), 1, Array("1".utf8)),
            (Array("META:\(origin)".utf8), 2, [8, 1]),
            (W.key(origin, "unicode"), 3, W.utf16(unicode)),
            (W.key(origin, "latin"), 4, W.latin1("naïve façade")),
            (W.key(origin, "repeated"), 5, W.latin1(repeated)),
            (W.key(origin, "kept"), 6, W.latin1("table")),
            (W.key(origin, "overridden"), 7, W.latin1("old")),
            (W.key(origin, "gone"), 8, W.latin1("here")),
            (W.key("https://other.example", "unicode"), 9, W.latin1("other origin")),
            (Array("_\(origin)\u{0}ascii".utf8), 10, W.latin1("unprefixed key")),
        ]
        let rawBlock = W.block(tableRows.map { ($0.0, $0.2 ?? []) })
        let packed = W.snappy(rawBlock)
        let copies = (try? LocalStorageLevelDB.snappy(packed[...])) == rawBlock && packed.count * 2 < rawBlock.count
        write(W.table(tableRows, snappy: true), "table/000005.ldb")
        let keys: Set<String> = ["unicode", "latin", "repeated", "kept", "overridden", "gone", "fresh", "big", "ascii"]
        let table = await read("table", keys)
        record(
            "localstorageread: a Snappy-packed table gives each key's UTF-16 and Latin-1 value, other origins left out",
            copies && table?["unicode"] == unicode && table?["latin"] == "naïve façade" && table?["repeated"] == repeated
                && table?["ascii"] == "unprefixed key" && table?.count == 7,
            "copies \(copies), \(table?.keys.sorted() ?? [])")

        write(W.log([W.batch(20, [(W.key(origin, "fresh"), W.utf16("from the log")), (W.key(origin, "gone"), W.latin1("x"))]),
            W.batch(22, [(W.key(origin, "gone"), nil)])]), "log/000003.log")
        let log = await read("log", keys)
        record("localstorageread: a log alone reads, and a later deletion removes its key", log == ["fresh": "from the log"], "\(log ?? [:])")

        // the newer writes sit in the lower-numbered file
        write(W.table(tableRows, snappy: false), "both/000009.ldb")
        write(W.log([W.batch(30, [(W.key(origin, "overridden"), W.latin1("new")), (W.key(origin, "gone"), nil)])]), "both/000006.log")
        let both = await read("both", keys)
        record(
            "localstorageread: the log's newer writes and deletions win over the table's",
            both?["overridden"] == "new" && both?["gone"] == nil && both?["kept"] == "table" && both?.count == 6, "\(both?.keys.sorted() ?? [])")

        let big = String(repeating: "αβγ", count: 5600)
        let fragmented = W.log([W.batch(40, [(W.key(origin, "big"), W.utf16(big))]), W.batch(42, [(W.key(origin, "kept"), W.latin1("after"))])])
        write(fragmented + Array(fragmented.prefix(20)), "torn/000003.log")
        let torn = await read("torn", keys)
        record(
            "localstorageread: a record split across blocks rejoins, and a half-written tail is skipped",
            torn?["big"] == big && torn?["kept"] == "after" && fragmented.count > 32768, "\(torn?.mapValues(\.count) ?? [:])")

        var flipped = W.log([W.batch(50, [(W.key(origin, "kept"), W.latin1("a"))]), W.batch(51, [(W.key(origin, "fresh"), W.latin1("b"))])])
        flipped[12] ^= 0xFF
        write(flipped, "flip/000003.log")
        let flip = await read("flip", keys)
        record("localstorageread: a record failing its checksum is skipped to the end of its block", flip == [:], "\(flip ?? [:])")

        write(W.table(tableRows, snappy: true), "safe/000005.ldb")
        write(W.table([(W.key(origin, "kept"), 99, W.latin1("planted"))], snappy: false), "outside/000009.ldb")
        try? FileManager.default.createSymbolicLink(at: lab.url("safe/000009.ldb"), withDestinationURL: lab.url("outside/000009.ldb"))
        write(Array("not ours".utf8), "safe/LOCK")
        write(Array("ignored".utf8), "safe/MANIFEST-000002")
        func listing() -> [String] {
            let dir = lab.home.appending(path: "safe")
            return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted().map { name in
                let a = try? FileManager.default.attributesOfItem(atPath: dir.appending(path: name).path)
                return "\(name) \(a?[.size] ?? 0) \(a?[.modificationDate] ?? 0)"
            }
        }
        let before = listing()
        let safe = await read("safe", keys)
        record(
            "localstorageread: a linked table is not followed, and the folder is left exactly as found",
            safe?["kept"] == "table" && listing() == before && before.count == 4, "\(safe?["kept"] ?? "nil")")

        _ = FileManager.default.createFile(atPath: lab.url("huge/000003.log").path, contents: nil)
        try? FileHandle(forWritingTo: lab.url("huge/000003.log")).truncate(atOffset: UInt64(LocalStorageLevelDB.maxBytes + 1))
        write(W.log([W.batch(1, (0...LocalStorageLevelDB.maxEntries).map { (W.varint($0), nil) })]), "many/000003.log")
        write(W.table([(W.key(origin, "kept"), 1, [1] + [UInt8](repeating: 65, count: 9 << 20))], snappy: false), "hugeblock/000005.ldb")
        let copies64 = LocalStorageLevelDB.maxBlock / 64 + 1
        let overlong = W.varint(1 + 64 * copies64) + [0, 97] + (0..<copies64).flatMap { _ in [UInt8(63 << 2 | 2), 1, 0] }
        let capped = (try? LocalStorageLevelDB.snappy(overlong[...])) == nil
        // keys sharing a 1 MiB prefix cost a few bytes each in the file but a full copy each once read
        let wide = [UInt8](repeating: 120, count: 1 << 20)
        write(W.table((0..<70).map { (wide + W.le(UInt64($0), 2), UInt64($0 + 1), [1]) }, snappy: false, perBlock: 70, restartEvery: 1000), "wide/000005.ldb")
        let huge = await read("huge", keys), many = await read("many", keys), hb = await read("hugeblock", keys), broad = await read("wide", keys)
        record(
            "localstorageread: over the byte, entry, block, held-bytes or Snappy-length cap the folder is unreadable",
            huge == nil && many == nil && hb == nil && broad == nil && capped,
            "\(huge == nil) \(many == nil) \(hb == nil) \(broad == nil) \(capped)")

        write(W.table(tableRows, snappy: false, perBlock: 20, indexRepeats: 2), "twice/000005.ldb")
        func rec(_ type: UInt8, _ data: [UInt8]) -> [UInt8] { W.masked([type] + data) + [UInt8(data.count & 0xFF), UInt8(data.count >> 8), type] + data }
        let partial = W.batch(60, [(W.key(origin, "fresh"), W.latin1("torn"))]), whole = W.batch(61, [(W.key(origin, "kept"), W.latin1("whole"))])
        write(rec(2, Array(partial.prefix(10))) + rec(1, whole) + rec(4, Array(partial.dropFirst(10))), "full/000003.log")
        write(W.table((0..<200_000).map { (W.le(UInt64($0), 4), UInt64($0 + 1), [1]) }, snappy: false, perBlock: 1, indexKey: [UInt8](repeating: 121, count: 2 << 20)), "longindex/000005.ldb")
        let started = ContinuousClock.now
        let longIndex = await read("longindex", keys), took = ContinuousClock.now - started
        record(
            "localstorageread: an index sharing one long key across many entries is read or refused within two seconds",
            took < .seconds(2), "\(took) \(longIndex == nil ? "unreadable" : "read")")
        let twice = await read("twice", keys), full = await read("full", keys)
        record(
            "localstorageread: an index naming one block twice is unreadable, and a whole record drops a part-read one",
            twice == nil && full == ["kept": "whole"], "\(twice == nil) \(full ?? [:])")

        // hand-built Snappy: a 61-byte literal, a 1-byte-offset copy, an overlapping 2-byte-offset copy, a 4-byte-offset copy
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8.prefix(61))
        let hand: [UInt8] = W.varint(61 + 7 + 20 + 5) + [60 << 2, 60] + alphabet + [3 << 2 | 1, 61] + [19 << 2 | 2, 1, 0] + [4 << 2 | 3, 30, 0, 0, 0]
        let handOut = try? LocalStorageLevelDB.snappy(hand[...])
        var expected = alphabet + Array(alphabet[0..<7])
        expected += [UInt8](repeating: expected.last!, count: 20)
        expected += Array(expected[(expected.count - 30)..<(expected.count - 25)])
        let illegal = [W.varint(4) + [0, 65, 1 << 2 | 1, 0], W.varint(8) + [0, 65, 3 << 2 | 2, 2, 0]].allSatisfy { (try? LocalStorageLevelDB.snappy($0[...])) == nil }
        record("localstorageread: every Snappy copy form decodes, and a zero or too-far offset is refused", handOut == expected && illegal)

        let fixtures: [(String, [UInt8], String)] = [
            ("log", W.log([W.batch(20, [(W.key(origin, "fresh"), W.utf16("from the log"))]), W.batch(22, [(W.key(origin, "gone"), nil)])]), "000003.log"),
            ("table", W.table(tableRows, snappy: true), "000005.ldb"),
            ("plain", W.table(tableRows, snappy: false), "000005.ldb"),
            ("torn", fragmented, "000003.log"),
        ]
        var runs = 0, nils = 0
        for (name, bytes, file) in fixtures {
            let dir = lab.home.appending(path: "sweep-\(name)"), target = lab.url("sweep-\(name)/\(file)")
            let (r, n) = await Task.detached { () -> (Int, Int) in
                var runs = 0, nils = 0
                func trial(_ b: [UInt8]) {
                    try? Data(b).write(to: target)
                    if LocalStorageLevelDB.entries(in: dir) == nil { nils += 1 }
                    runs += 1
                }
                for n in 0..<bytes.count { trial(Array(bytes.prefix(n))) }
                for i in stride(from: 0, to: bytes.count, by: max(1, bytes.count / 300)) {
                    for bit: UInt8 in [0x01, 0x80, 0xFF] {
                        var b = bytes
                        b[i] ^= bit
                        trial(b)
                    }
                }
                return (runs, nils)
            }.value
            runs += r
            nils += n
        }
        record("localstorageread: truncations and byte flips of every fixture return nil or part, never a crash", runs > 2000, "\(runs) runs, \(nils) unreadable")
    }

    /// only when named: LevelDB folders published as Apache-2.0 test data, kept out of the repo under ~/.cache
    static func testLocalStorageSamples() async {
        let base = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cache/artemis/rivals/importflow/leveldb-samples/leveldb")
        let full = await Task.detached { LocalStorageLevelDB.entries(in: base.appending(path: "100k keys")) }.value
        let deleted = await Task.detached { LocalStorageLevelDB.entries(in: base.appending(path: "100k keys delete")) }.value
        let large = await Task.detached { LocalStorageLevelDB.entries(in: base.appending(path: "large logfilerecord")) }.value
        func matches(_ e: [[UInt8]: [UInt8]]?, _ gone: Set<Int>) -> Bool {
            guard let e, e.count == 100_000 - gone.count else { return false }
            return (0..<100_000).allSatisfy { i in
                let k = LevelDBWriter.le(UInt64(i), 4)
                return gone.contains(i) ? e[k] == nil : e[k] == Array("test value".utf8) + k
            }
        }
        let written: [[UInt8]: (UInt8, Int)] = [[65]: (48, 1000), [66]: (49, 97270), [67]: (50, 8000)]
        let largeOK = large?.count == 3 && large!.allSatisfy { k, v in written[k].map { v.count == $0.1 && v.allSatisfy { $0 == written[k]!.0 } } == true }
        record(
            "localstoragesamples: Google LevelDB's own table and log files read to the keys they were written with",
            matches(full, []) && matches(deleted, Set(stride(from: 0, to: 10_000, by: 1000))) && largeOK,
            "\(full?.count ?? -1) \(deleted?.count ?? -1) \(large?.count ?? -1)")
    }
}
#endif
