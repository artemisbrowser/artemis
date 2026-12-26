// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import Compression
import CryptoKit

/// Arc's "Export All Easels" archive: a folder per easel holding `easel.json` and `images/`. Frames there are fractions
/// of a page 1,000 points wide; shape points are fractions of their frame, as ours are
nonisolated enum ArcImport {
    private static let maxEasels = 2000
    private static let maxFile = 64 << 20
    /// characters an imported text keeps
    private static let maxText = 100_000
    /// one import at a time, so a second import of the same export finds the first one's easels
    static let queue = DispatchQueue(label: "easels.arc-import", qos: .userInitiated)

    private typealias Source = (name: String, read: (String) -> Data?)

    /// `video` gets each link Arc showed as a video in an easel that came in, to be named left out when no trusted player plays it
    static func run(_ export: URL, into folder: URL, video: (URL) -> Void) -> EaselImport? {
        let zip = export.pathExtension.lowercased() == "zip" ? Zip(export) : nil
        let easels = zip.map(easels(in:)) ?? (export.pathExtension.lowercased() == "zip" ? [] : easels(in: export))
        guard !easels.isEmpty else { return nil }

        var seen = Set(
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap {
                (try? Data(contentsOf: $0.appendingPathComponent("easel.json"))).flatMap { try? JSONDecoder().decode(EaselFile.self, from: $0) }?.arc
            })
        var result = EaselImport()
        func leave(_ reason: String, _ count: Int = 1) {
            result.leftOut += count
            result.skipped[reason, default: 0] += count
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        let files = [export] + ((FileManager.default.enumerator(at: export, includingPropertiesForKeys: Array(keys))?.allObjects as? [URL]) ?? [])
        let size = files.reduce(0) { total, file in
            let values = try? file.resourceValues(forKeys: keys)
            return total + (values?.isRegularFile == true ? values?.fileSize ?? 0 : 0)
        }
        let found = zip?.names.filter { $0 == "easel.json" || $0.hasSuffix("/easel.json") }.count ?? files.filter { $0.lastPathComponent == "easel.json" }.count
        if found > easels.count { leave("easels in folders deeper than the export's own", found - easels.count) }
        /// bytes this import may still read from the export and store, together
        var budget = max(1 << 30, 4 * size)
        for (index, easel) in easels.prefix(maxEasels).enumerated() {
            func take(_ path: String) -> Data? {
                guard !result.stopped, let data = easel.read(path) else { return nil }
                guard data.count <= budget else {
                    result.stopped = true
                    return nil
                }
                budget -= data.count
                return data
            }
            guard let data = take("easel.json"),
                let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let objects = json["objects"] as? [[String: Any]]
            else {
                if result.stopped {
                    leave("easels after where it stopped", easels.count - index)
                    return result
                }
                leave("easel \(quoted(easel.name)) (can't be read)")
                continue
            }
            let key = (json["id"] as? String) ?? SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard seen.insert(key).inserted else {
                result.already += 1
                continue
            }
            let id = UUID().uuidString.lowercased(), directory = folder.appendingPathComponent(id, isDirectory: true)
            guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
                leave("easel \(quoted(easel.name)) (couldn't be saved)")
                continue
            }
            let assets = directory.appendingPathComponent("assets")
            func picture(_ value: Any?) -> String? {
                guard let stored = ((value as? [String: Any])?["src"] as? String).flatMap(take).flatMap({ EaselDocument.store($0, in: assets) }) else { return nil }
                budget -= (try? assets.appendingPathComponent(stored.asset).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return stored.asset
            }
            let title = EaselItem.plain(json["title"] as? String ?? "", 200).trimmingCharacters(in: .whitespacesAndNewlines)
            var file = EaselFile(name: title.isEmpty ? EaselItem.plain(easel.name, 200) : title)
            file.arc = key
            let before = (result.skipped, result.leftOut)
            var videos: [URL] = []
            if let palette = json["palette"] as? String, palette != "chill" {
                result.skipped["\(quoted(palette)) palettes, shown in Artemis's colours", default: 0] += 1
            }
            let sorted = objects.enumerated().sorted { ($0.element["zIndex"] as? Double ?? Double($0.offset)) < ($1.element["zIndex"] as? Double ?? Double($1.offset)) }
            for object in sorted.map(\.element) where !result.stopped {
                guard file.items.count < EaselDocument.maxItems else {
                    leave("items past the first \(EaselDocument.maxItems) of an easel")
                    continue
                }
                do throws(Skip) {
                    let made = try item(object, picture: picture, video: { videos.append($0) }) { result.skipped[$0, default: 0] += 1 }
                    file.items.append(made)
                } catch where !result.stopped {
                    leave(error.reason)
                } catch {}
            }
            guard !result.stopped, let encoded = try? JSONEncoder().encode(file),
                (try? encoded.write(to: directory.appendingPathComponent("easel.json"), options: .atomic)) != nil
            else {
                try? FileManager.default.removeItem(at: directory)
                (result.skipped, result.leftOut) = before
                if result.stopped {
                    leave("easels after where it stopped", easels.count - index)
                    return result
                }
                leave("easel \(quoted(file.name)) (couldn't be saved)")
                continue
            }
            result.imported.append(EaselInfo(id: id, name: file.name, edited: Date()))
            videos.forEach(video)
        }
        if easels.count > maxEasels { leave("easels past the first \(maxEasels)", easels.count - maxEasels) }
        return result
    }

    /// what the user picked, or one or two folders down
    private static func easels(in root: URL) -> [Source] {
        func holds(_ dir: URL) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent("easel.json").path) }
        func children(_ dir: URL) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        let top = children(root), easels = holds(root) ? [root] : top.filter(holds)
        return (easels.isEmpty ? top.flatMap(children).filter(holds) : easels).map { dir in (dir.lastPathComponent, { read($0, in: dir) }) }
    }

    /// the easels at the top of `zip`, else one or two folders down
    private static func easels(in zip: Zip) -> [Source] {
        let found = zip.names.filter { $0 == "easel.json" || $0.hasSuffix("/easel.json") }.map { String($0.dropLast("easel.json".count)) }
        guard let depth = found.map({ $0.split(separator: "/").count }).filter({ $0 <= 2 }).min() else { return [] }
        return found.filter { $0.split(separator: "/").count == depth }.sorted().map { prefix in
            (prefix.split(separator: "/").last.map(String.init) ?? "Easel", { path in paths(path).lazy.compactMap { zip.read(prefix + $0, limit: maxFile) }.first })
        }
    }

    /// `path` as written, then percent-decoded; never from the root or up through `..`
    private static func paths(_ path: String) -> [String] {
        [path, path.removingPercentEncoding].compactMap { $0 }.filter { !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }
    }

    /// a regular file at `path` below `easel`, never one a link leads out of it
    private static func read(_ path: String, in easel: URL) -> Data? {
        let base = easel.resolvingSymlinksInPath().path + "/"
        for candidate in paths(path) {
            let file = easel.appendingPathComponent(candidate).resolvingSymlinksInPath()
            guard file.path.hasPrefix(base), let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true, values.fileSize ?? .max <= maxFile
            else { continue }
            return try? Data(contentsOf: file)
        }
        return nil
    }

    /// why an Arc object stayed out, as the plural phrase an import summary lists
    private struct Skip: Error { let reason: String }

    private static func quoted(_ name: String) -> String { "“\(EaselItem.plain(name, 60))”" }

    /// `lost` names a part of the object that couldn't come with it
    private static func item(
        _ object: [String: Any], picture: (Any?) -> String?, video: (URL) -> Void, lost: (String) -> Void
    ) throws(Skip) -> EaselItem {
        guard let box = object["frame"] as? [String: Any], let content = object["content"] as? [String: Any] else {
            throw Skip(reason: "objects Artemis can't read")
        }
        func number(_ key: String) -> CGFloat { CGFloat(min(max(box[key] as? Double ?? 0, -100), 100)) * 1000 }
        let frame = CGRect(x: number("x"), y: number("y"), width: max(number("width"), 1), height: max(number("height"), 1))
        func web(_ key: String) -> URL? {
            (content[key] as? String).flatMap(URL.init(string:)).flatMap { ["http", "https", "mailto"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        }

        switch content["type"] as? String {
        case "text":
            guard let string = content["string"] as? String, !string.isEmpty else { throw Skip(reason: "empty texts") }
            let style = content["paragraphStyle"] as? String
            let size: EaselItem.TextSize = ["ultra", "h0", "h1"].contains(style) ? .title : style == "h2" ? .heading : .body
            if let font = content["fontFamily"] as? String, font != "clean" { lost("text fonts") }
            return .text(String(string.prefix(maxText)), size: size, at: frame.origin, width: max(frame.width, 40))
        case "richText":
            guard let string = content["text"] as? String, !string.isEmpty else { throw Skip(reason: "empty texts") }
            let formats = content["formats"] as? [[String: Any]] ?? []
            let headings = ["h1", "h2", "h3"]
            let lead = formats.first { $0["location"] as? Int == 0 && headings.contains($0["type"] as? String ?? "") }?["type"] as? String
            let styles = ["bold": "bold", "italic": "italic", "underline": "underlined", "strikethrough": "struck-through"]
            Set(formats.compactMap { format -> String? in
                guard let type = format["type"] as? String else { return "text formatting Artemis can't read" }
                if headings.contains(type) { return format["location"] as? Int == 0 && type == lead ? nil : "headings inside text" }
                return styles[type].map { "\($0) words" } ?? (type == "link" ? "links inside text" : type.hasSuffix("List") ? "lists" : "\(quoted(type)) text formatting")
            }).forEach(lost)
            return .text(String(string.prefix(maxText)), size: lead == "h1" ? .title : ["h2", "h3"].contains(lead) ? .heading : .body, at: frame.origin, width: max(frame.width, 40))
        case "image":
            guard let asset = picture(content) else { throw Skip(reason: "pictures missing from the export or unreadable") }
            if content["altText"] as? String ?? "" != "" { lost("picture descriptions") }
            return EaselItem(kind: EaselItem.Kind.image.rawValue, frame: frame, asset: asset)
        case "webCard":
            let url = web("url")
            if content["favicon"] != nil { lost("capture site icons") }
            if content["dateCaptured"] != nil { lost("capture dates") }
            guard let asset = picture(content["image"]) else {
                guard let url else { throw Skip(reason: "captures with neither a page nor a picture") }
                lost("capture screenshots missing from the export or unreadable")
                return .link(url, title: content["title"] as? String, at: frame.origin)
            }
            if url == nil, content["url"] != nil { lost("capture pages that aren't web addresses") }
            if (content["image"] as? [String: Any])?["altText"] as? String ?? "" != "" { lost("picture descriptions") }
            return EaselItem(
                kind: EaselItem.Kind.image.rawValue, frame: frame, asset: asset, url: url,
                title: (content["title"] as? String).map { EaselItem.plain($0, EaselItem.maxTitle) })
        case "link":
            guard let url = web("source") else { throw Skip(reason: "links that aren't web addresses") }
            var link = EaselItem.link(url, title: content["title"] as? String, at: frame.origin)
            link.asset = picture(content["image"])
            if link.asset == nil, content["image"] != nil { lost("link thumbnails missing from the export or unreadable") }
            if content["description"] as? String ?? "" != "" { lost("link descriptions") }
            if content["video"] != nil { video(url) }
            return link
        case "browser":
            guard let url = web("url") else { throw Skip(reason: "links that aren't web addresses") }
            return .link(url, title: nil, at: frame.origin)
        case "shape":
            let kinds: [String: EaselItem.Kind] = ["rectangle": .box, "circle": .oval, "arrow": .arrow, "freehand": .ink]
            guard let name = content["kind"] as? String else { throw Skip(reason: "objects Artemis can't read") }
            guard let kind = kinds[name] else { throw Skip(reason: "\(quoted(name)) shapes") }
            func point(_ value: Any?) -> CGPoint? {
                (value as? [String: Any]).map { CGPoint(x: $0["x"] as? Double ?? 0, y: $0["y"] as? Double ?? 0) }
            }
            let arrow = content["arrow"] as? [String: Any]
            let points =
                switch kind {
                case .arrow: [point(arrow?["start"]), point(arrow?["end"])].compactMap { $0 }
                case .ink: (content["points"] as? [Any] ?? []).compactMap { point($0) }
                default: [CGPoint.zero, CGPoint(x: 1, y: 1)]
                }
            guard !points.isEmpty else { throw Skip(reason: "empty strokes") }
            guard kind != .arrow || points.count == 2 else { throw Skip(reason: "arrows missing an end") }
            let colors: [String: EaselItem.Ink] = [
                "pink": .red, "red": .red, "yellow": .orange, "orange": .orange, "lightGreen": .green, "darkGreen": .green,
                "lightBlue": .blue, "darkBlue": .blue, "purple": .purple,
            ]
            let defaults: [EaselItem.Kind: EaselItem.Ink] = [.box: .green, .oval: .red, .arrow: .blue]
            let named = content["color"] as? String
            if let named, colors[named] == nil { lost("\(quoted(named)) colours, drawn in the shape's usual one") }
            let color = named.flatMap { colors[$0] } ?? defaults[kind] ?? .ink
            return EaselItem(
                kind: kind.rawValue, frame: frame, points: points, color: color.rawValue, weight: EaselItem.weights[0],
                filled: kind == .box || kind == .oval ? true : nil)
        case let type?:
            throw Skip(reason: "\(quoted(type)) objects")
        case nil:
            throw Skip(reason: "objects Artemis can't read")
        }
    }
}

/// a ZIP read in place: an entry is inflated only to the size its directory states, and never past `limit`
private nonisolated struct Zip {
    private struct Entry { let method: Int, packed: Int, size: Int, offset: Int }
    private let data: Data
    private var entries: [String: Entry] = [:]
    var names: [String] { Array(entries.keys) }

    init?(_ url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 22 else { return nil }
        self.data = data
        guard let end = stride(from: data.count - 22, through: max(0, data.count - 65_557), by: -1).first(where: { number($0, UInt32.self) == 0x0605_4b50 })
        else { return nil }
        var count = number(end + 10, UInt16.self), at = number(end + 16, UInt32.self)
        if count == 0xFFFF || at == 0xFFFF_FFFF, end >= 20, number(end - 20, UInt32.self) == 0x0706_4b50 {
            let record = number(end - 12, UInt64.self)
            guard record <= data.count - 56, number(record, UInt32.self) == 0x0606_4b50 else { return nil }
            (count, at) = (number(record + 32, UInt64.self), number(record + 48, UInt64.self))
        }
        for _ in 0..<count {
            guard at <= data.count - 46, number(at, UInt32.self) == 0x0201_4b50 else { return nil }
            let name = number(at + 28, UInt16.self), extra = number(at + 30, UInt16.self), comment = number(at + 32, UInt16.self)
            guard name + extra + comment <= data.count - 46 - at else { return nil }
            var sizes = [number(at + 24, UInt32.self), number(at + 20, UInt32.self), number(at + 42, UInt32.self)]
            var field = at + 46 + name
            let fields = field + extra
            while field + 4 <= fields {
                let length = number(field + 2, UInt16.self)
                if number(field, UInt16.self) == 1 {
                    var wide = field + 4
                    for index in sizes.indices where sizes[index] == 0xFFFF_FFFF && wide + 8 <= min(field + 4 + length, fields) {
                        sizes[index] = number(wide, UInt64.self)
                        wide += 8
                    }
                }
                field += 4 + length
            }
            entries[String(decoding: data[(at + 46)..<(at + 46 + name)], as: UTF8.self)] = Entry(
                method: number(at + 10, UInt16.self), packed: sizes[1], size: sizes[0], offset: sizes[2])
            at += 46 + name + extra + comment
        }
    }

    func read(_ name: String, limit: Int) -> Data? {
        guard let entry = entries[name], entry.size <= limit, entry.offset <= data.count - 30, number(entry.offset, UInt32.self) == 0x0403_4b50 else { return nil }
        let named = number(entry.offset + 26, UInt16.self)
        guard data[(entry.offset + 30)...].prefix(named).elementsEqual(name.utf8) else { return nil }
        let start = entry.offset + 30 + named + number(entry.offset + 28, UInt16.self)
        guard start <= data.count, entry.packed <= data.count - start else { return nil }
        let packed = data[start..<(start + entry.packed)]
        switch entry.method {
        case 0: return entry.packed == entry.size ? Data(packed) : nil
        case 8:
            guard !packed.isEmpty else { return nil }
            var out = Data(count: entry.size + 1)
            let made = out.withUnsafeMutableBytes { to in
                packed.withUnsafeBytes { from in
                    compression_decode_buffer(
                        to.bindMemory(to: UInt8.self).baseAddress!, entry.size + 1, from.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard made == entry.size else { return nil }
            out.count = made
            return out
        default: return nil
        }
    }

    /// the little-endian `T` at `at`, which the caller has checked lies inside `data`
    private func number<T: FixedWidthInteger & UnsignedInteger>(_ at: Int, _: T.Type) -> Int {
        Int(clamping: data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: T.self)) })
    }
}
