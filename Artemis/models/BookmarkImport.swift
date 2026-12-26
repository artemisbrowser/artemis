// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// another browser's bookmarks, nested as the source kept them (`tree`) and as one link list per
/// top-level folder (`folders`), deeper folders flattened into it
nonisolated enum BookmarkImport {
    struct Link: Equatable {
        var title: String
        var url: URL
    }

    /// one space-to-be
    struct Folder: Equatable {
        var name: String
        var links: [Link]
        /// an emoji the source browser showed for it
        var icon: String? = nil
    }

    struct Result: Equatable {
        var folders: [Folder]
        /// links that sat at the top level, belonging to no folder
        var loose: [Link]
        /// links the source kept above every space, which become the profile's favourites
        var favourites: [Link] = []
        /// every folder and link in the source's order, nesting kept
        var tree: [Node] = []

        var linkCount: Int { folders.reduce(loose.count + favourites.count) { $0 + $1.links.count } }
        var isEmpty: Bool { linkCount == 0 }
    }

    enum Format {
        /// the Netscape bookmark file every browser can export, Safari included
        case html
        /// Chrome and the Chromium family: the `Bookmarks` file in the profile
        case chromeJSON
        /// Safari's `Bookmarks.plist`
        case safariPlist
    }

    /// Pick a parser by looking at the file rather than trusting its name: a
    /// Chrome profile's bookmark file is called `Bookmarks` with no extension,
    /// and an exported one is `.html` whoever wrote it.
    static func format(of data: Data) -> Format? {
        if data.starts(with: Data("bplist00".utf8)) { return .safariPlist }
        // decoding repairs a character the cut splits rather than failing the whole head
        let head = String(decoding: data.prefix(2048), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("{") { return .chromeJSON }
        if head.hasPrefix("<?xml"), head.contains("<plist") { return .safariPlist }
        if head.lowercased().contains("<!doctype netscape-bookmark-file")
            || head.lowercased().contains("<dl") || head.lowercased().contains("<a href")
        {
            return .html
        }
        return nil
    }

    /// Bookmark files are full of things that aren't pages: `javascript:`
    /// bookmarklets, `place:` queries, `chrome://` internals. A pinned tab can
    /// only ever be a page, so only pages come across.
    private static func isWeb(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return (scheme == "http" || scheme == "https") && url.host()?.isEmpty == false
    }

    static func parse(_ data: Data) -> Result? {
        switch format(of: data) {
        case .html: parseHTML(data)
        case .chromeJSON: parseChrome(data) ?? parseLists(data)
        case .safariPlist: parseSafari(data)
        case nil: parseLists(data)
        }
    }

    // MARK: - Netscape HTML

    /// reads only `<H3>` (a folder), `<A HREF>` (a link) and `</DL>` (a folder's
    /// end); everything else in the file is ignored. A top-level root folder,
    /// such as the bookmarks bar, gives its contents to the top level.
    private static func parseHTML(_ data: Data) -> Result? {
        guard let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
        else { return nil }

        var top: [Node] = []
        var favourites: [Link] = []
        /// the folders we are inside, outermost first
        var open: [(name: String, isRoot: Bool, children: [Node])] = []
        func add(_ node: Node) {
            if open.isEmpty { top.append(node) } else { open[open.count - 1].children.append(node) }
        }
        func close() {
            guard let folder = open.popLast() else { return }
            if open.isEmpty, folder.isRoot {
                top += folder.children
            } else {
                add(.folder(folder.name, folder.children))
            }
        }

        /// folders nested past 64 deep give their links to the 64th: the tree is walked by recursion
        var skipped = 0
        for token in tags(in: text) {
            switch token {
            case .folder(let name, let isRoot):
                if open.count < 64 { open.append((name, isRoot, [])) } else { skipped += 1 }
            case .link(let link, let favourite):
                add(.link(link))
                if favourite { favourites.append(link) }
            case .closeFolder:
                if skipped > 0 { skipped -= 1 } else { close() }
            }
        }
        // an unclosed folder still counts
        while !open.isEmpty { close() }
        var out = result([top])
        out?.favourites = favourites
        return out
    }

    private enum Token {
        case folder(String, isRoot: Bool)
        case link(Link, favourite: Bool)
        case closeFolder
    }

    /// Safari marks none of its roots; these are its English names for them
    private static let safariRoots: Set<String> = ["Favorites", "Favourites", "Bookmarks Menu"]

    /// walk the markup once, emitting only the three things that matter
    private static func tags(in text: String) -> [Token] {
        var out: [Token] = []
        var index = text.startIndex
        while let open = text[index...].firstIndex(of: "<") {
            guard let close = text[open...].firstIndex(of: ">") else { break }
            let tag = String(text[text.index(after: open)..<close])
            let lower = tag.lowercased()
            let after = text.index(after: close)

            if lower.hasPrefix("h3") {
                let name = innerText(of: text, from: after)
                let isRoot = attribute("personal_toolbar_folder", in: tag)?.lowercased() == "true"
                    || attribute("unfiled_bookmarks_folder", in: tag)?.lowercased() == "true"
                    || safariRoots.contains(name)
                out.append(.folder(name, isRoot: isRoot))
            } else if lower.hasPrefix("a "), let href = attribute("href", in: tag),
                let url = URL(string: href), isWeb(url)
            {
                let title = innerText(of: text, from: after)
                out.append(
                    .link(
                        Link(title: title.isEmpty ? (url.host() ?? href) : title, url: url),
                        favourite: attribute("duckduckgo:favorite", in: tag) == "true"))
            } else if lower.hasPrefix("/dl") {
                out.append(.closeFolder)
            }
            index = after
        }
        return out
    }

    /// the text from `start` up to the next tag, whichever tag that is
    private static func innerText(of text: String, from start: String.Index) -> String {
        decodeEntities(String(text[start..<(text[start...].firstIndex(of: "<") ?? text.endIndex)]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let range = tag.range(of: "\(name)=\"", options: .caseInsensitive) else { return nil }
        let rest = tag[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return decodeEntities(String(rest[..<end]))
    }

    private static let entities: [(String, String)] = [
        ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
        ("&nbsp;", " "), ("&amp;", "&"),
    ]

    /// `&amp;` last, or an escaped entity would be decoded twice
    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = text
        for (entity, character) in entities {
            out = out.replacingOccurrences(of: entity, with: character, options: .caseInsensitive)
        }
        return out
    }

    // MARK: - Trees

    /// a bookmark tree as every format holds it, before the translation
    indirect enum Node: Equatable {
        case folder(String, [Node])
        case link(Link)
    }

    /// Each root's folders become spaces and its bare links go loose. Order is
    /// kept, roots first to last.
    static func result(_ roots: [[Node]]) -> Result? {
        var folders: [Folder] = []
        var loose: [Link] = []
        for node in roots.joined() {
            switch node {
            case .link(let link): loose.append(link)
            case .folder(let name, let children):
                let links = flatten(children)
                if !links.isEmpty { folders.append(Folder(name: name.isEmpty ? "Imported" : name, links: links)) }
            }
        }
        let result = Result(folders: folders, loose: loose, tree: Array(roots.joined()))
        return result.isEmpty ? nil : result
    }

    private static func flatten(_ nodes: [Node]) -> [Link] {
        nodes.flatMap { node -> [Link] in
            switch node {
            case .link(let link): [link]
            case .folder(_, let children): flatten(children)
            }
        }
    }

    /// a page worth pinning, or nil
    static func link(_ raw: String?, title: String?) -> Link? {
        guard let raw, let url = URL(string: raw), isWeb(url) else { return nil }
        let title = title ?? ""
        return Link(title: title.isEmpty ? (url.host() ?? raw) : title, url: url)
    }

    // MARK: - Chrome JSON

    /// every Chromium-family browser writes the same `Bookmarks` file: a
    /// tree of `{type: "url" | "folder"}` nodes under a handful of named roots,
    /// bookmark_bar first because it is the one people keep things in
    private static func parseChrome(_ data: Data) -> Result? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let roots = root["roots"] as? [String: Any]
        else { return nil }
        return result(["bookmark_bar", "other", "synced"].map { chromeNodes((roots[$0] as? [String: Any])?["children"]) })
    }

    private static func chromeNodes(_ children: Any?) -> [Node] {
        (children as? [[String: Any]] ?? []).compactMap { child in
            switch child["type"] as? String {
            case "folder": .folder(child["name"] as? String ?? "", chromeNodes(child["children"]))
            case "url": link(child["url"] as? String, title: child["name"] as? String).map(Node.link)
            default: nil
            }
        }
    }

    // MARK: - Safari plist

    /// The bar and the menu are roots whose contents rise to the top. Any other
    /// top-level folder is a folder, and the Reading List is one too.
    private static func parseSafari(_ data: Data) -> Result? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            root["WebBookmarkType"] as? String == "WebBookmarkTypeList"
        else { return nil }
        var roots: [[Node]] = []
        var top: [[String: Any]] = []
        for child in root["Children"] as? [[String: Any]] ?? [] {
            switch child["Title"] as? String {
            case "BookmarksBar", "BookmarksMenu": roots.append(safariNodes(child["Children"]))
            case "com.apple.ReadingList": roots.append([.folder("Reading List", safariNodes(child["Children"]))])
            default: top.append(child)
            }
        }
        return result(roots + [safariNodes(top)])
    }

    private static func safariNodes(_ children: Any?) -> [Node] {
        (children as? [[String: Any]] ?? []).compactMap { child in
            switch child["WebBookmarkType"] as? String {
            case "WebBookmarkTypeList": .folder(child["Title"] as? String ?? "", safariNodes(child["Children"]))
            case "WebBookmarkTypeLeaf":
                link(
                    child["URLString"] as? String,
                    title: (child["URIDictionary"] as? [String: Any])?["title"] as? String
                ).map(Node.link)
            default: nil
            }
        }
    }

    // MARK: - Tab lists

    /// Tab Session Manager and Session Buddy JSON, Session Buddy and Pocket CSV, and lines of links
    /// such as OneTab's `URL | Title`, where a blank line starts the next folder
    private static func parseLists(_ data: Data) -> Result? {
        let json = try? JSONSerialization.jsonObject(with: data)
        if let sessions = json as? [[String: Any]] { return result([sessions.compactMap(session)]) }
        if let collections = (json as? [String: Any])?["collections"] as? [[String: Any]] {
            return result([
                collections.map { collection in
                    Node.folder(
                        collection["title"] as? String ?? "",
                        (collection["folders"] as? [[String: Any]] ?? []).enumerated().map { index, folder in
                            Node.folder(
                                folder["title"] as? String ?? "Window \(index + 1)",
                                (folder["links"] as? [[String: Any]] ?? []).compactMap {
                                    link($0["url"] as? String, title: $0["title"] as? String).map(Node.link)
                                })
                        })
                }
            ])
        }
        guard json == nil else { return nil }
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = lines.first, first.contains(","), web(first) == nil else { return parseText(lines) }
        let rows = csv(text)
        let header = rows.first?.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? []
        guard let url = header.firstIndex(of: "url") else { return nil }
        func cell(_ row: [String], _ name: String) -> String? {
            header.firstIndex(of: name).flatMap { $0 < row.count ? row[$0] : nil }
        }
        // Session Buddy: Collection, Folder, Title, URL; Pocket: title, url, time_added, tags, status
        let keys = header.contains("collection") ? ["collection", "folder"] : header.contains("time_added") ? ["status"] : []
        guard !keys.isEmpty else { return nil }
        var groups: [(path: [String], links: [Node])] = []
        for row in rows.dropFirst() where url < row.count {
            guard let link = link(row[url], title: cell(row, "title")) else { continue }
            let path = keys.map { key in
                let value = cell(row, key) ?? ""
                return key == "status" ? (value == "archive" ? "Pocket archive" : "Pocket") : value
            }
            if let index = groups.firstIndex(where: { $0.path == path }) {
                groups[index].links.append(.link(link))
            } else {
                groups.append((path, [.link(link)]))
            }
        }
        var tree: [Node] = []
        for (path, links) in groups {
            guard path.count == 2 else {
                tree.append(.folder(path[0], links))
                continue
            }
            let folder = Node.folder(path[1].isEmpty ? "Window" : path[1], links)
            if let index = tree.firstIndex(where: { if case .folder(path[0], _) = $0 { true } else { false } }),
                case .folder(let name, let children) = tree[index]
            {
                tree[index] = .folder(name, children + [folder])
            } else {
                tree.append(.folder(path[0], [folder]))
            }
        }
        return result([tree])
    }

    /// a Tab Session Manager session as a folder, its windows as folders inside when there are several
    private static func session(_ session: [String: Any]) -> Node? {
        guard let windows = session["windows"] as? [String: [String: [String: Any]]] else { return nil }
        let date = (session["date"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        let name = session["name"] as? String ?? date?.formatted(date: .abbreviated, time: .shortened) ?? "Session"
        let tabs = windows.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }.map { _, tabs in
            tabs.values.sorted { ($0["index"] as? Int ?? 0) < ($1["index"] as? Int ?? 0) }.compactMap {
                link($0["url"] as? String, title: $0["title"] as? String).map(Node.link)
            }
        }
        return .folder(name, tabs.count == 1 ? tabs[0] : tabs.enumerated().map { Node.folder("Window \($0 + 1)", $1) })
    }

    /// A line's first web address is a link, titled by what follows a `|` or by the line above it.
    /// A first line that is neither a link nor a title names its group.
    private static func parseText(_ lines: [String]) -> Result? {
        var groups: [(name: String?, links: [Node])] = [(nil, [])]
        for (index, line) in lines.enumerated() {
            guard !line.isEmpty else {
                if !groups[groups.count - 1].links.isEmpty || groups[groups.count - 1].name != nil { groups.append((nil, [])) }
                continue
            }
            if let range = web(line) {
                let rest = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
                let above = index > 0 && !lines[index - 1].isEmpty && web(lines[index - 1]) == nil ? lines[index - 1] : nil
                let title = rest.hasPrefix("|") ? rest.dropFirst().trimmingCharacters(in: .whitespaces) : above
                if let link = link(String(line[range]), title: title) { groups[groups.count - 1].links.append(.link(link)) }
            } else if groups[groups.count - 1].links.isEmpty, groups[groups.count - 1].name == nil,
                index + 1 < lines.count, web(lines[index + 1]) == nil
            {
                groups[groups.count - 1].name = line
            }
        }
        let full = groups.filter { !$0.links.isEmpty }
        if full.count == 1, full[0].name == nil { return result([full[0].links]) }
        return result([full.enumerated().map { Node.folder($1.name ?? "Group \($0 + 1)", $1.links) }])
    }

    private static func web(_ line: String) -> Range<String.Index>? {
        line.range(of: #"https?://[^\s|]+"#, options: [.regularExpression, .caseInsensitive])
    }

    /// quoted cells may hold commas, line breaks and doubled quotes
    private static func csv(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var cell = ""
        var quoted = false
        var previous: Character?
        for character in text {
            if quoted {
                if character == "\"" { quoted = false } else { cell.append(character) }
            } else if character == "\"" {
                if previous == "\"" { cell.append("\"") }
                quoted = true
            } else if character == "," {
                row.append(cell)
                cell = ""
            } else if character == "\n" {
                rows.append(row + [cell])
                (row, cell) = ([], "")
            } else {
                cell.append(character)
            }
            previous = character
        }
        if !cell.isEmpty || !row.isEmpty { rows.append(row + [cell]) }
        return rows
    }
}
