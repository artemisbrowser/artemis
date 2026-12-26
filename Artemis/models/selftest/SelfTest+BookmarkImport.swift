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
    /// Reading another browser's bookmarks. Parsed offline from bytes the test
    /// writes itself — the formats are the thing under test, not the disk.
    static func testBookmarkImport(manager: TabManager) async {
        let html = """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <TITLE>Bookmarks</TITLE>
            <DL><p>
                <DT><A HREF="https://loose.example/">A loose one</A>
                <DT><H3>Work &amp; Things</H3>
                <DL><p>
                    <DT><A HREF="https://one.example/a?b=1&amp;c=2">First &lt;page&gt;</A>
                    <DT><H3>Nested</H3>
                    <DL><p>
                        <DT><A HREF="https://two.example/">Second</A>
                    </DL><p>
                    <DT><A HREF="javascript:alert(1)">A bookmarklet</A>
                </DL><p>
                <DT><H3>Empty</H3>
                <DL><p>
                </DL><p>
            </DL><p>
            """
        guard let parsed = BookmarkImport.parse(Data(html.utf8)) else {
            record("import: an exported bookmarks file parses", false, "parser returned nothing")
            return
        }
        record("import: an exported bookmarks file parses", true)
        record(
            "import: each top-level folder keeps its own list of links",
            parsed.folders.count == 1 && parsed.folders.first?.name == "Work & Things",
            parsed.folders.map(\.name).joined(separator: ", "))
        record(
            "import: that list takes in nested links rather than dropping them",
            parsed.folders.first?.links.count == 2,
            "\(parsed.folders.first?.links.count ?? -1) links")
        record(
            "import: a bookmarklet is not a page and doesn't come across",
            parsed.folders.first?.links.allSatisfy { $0.url.scheme == "https" } == true)
        let chain = "<DL>" + String(repeating: "<DT><H3>f</H3><DL>", count: 200) + "<DT><A HREF=\"https://deep.example/\">d</A>"
        var level = BookmarkImport.parse(Data(chain.utf8))?.tree ?? [], depth = 0, deep: [String] = []
        while let node = level.first {
            switch node {
            case .folder(_, let children): (level, depth) = (children, depth + 1)
            case .link(let link): (level, deep) = ([], [link.url.host() ?? ""])
            }
        }
        record("import: folders nested past 64 deep give their links to the 64th", depth == 64 && deep == ["deep.example"], "\(depth) \(deep)")
        let unclosed = "<DL><DT><A HREF=\"https://a.example/\">One<DT><H3>Kept<DL><DT><A HREF=\"https://b.example/\">Two</A></DL>"
        let cut = BookmarkImport.parse(Data(unclosed.utf8))
        record(
            "import: a title ends at the next tag, also where its own closing tag is missing",
            cut?.loose.map(\.title) == ["One"] && cut?.folders.map(\.name) == ["Kept"] && cut?.folders.first?.links.map(\.title) == ["Two"],
            "\(cut?.loose.map(\.title) ?? []) \(cut?.folders.map(\.name) ?? []) \(cut?.folders.first?.links.map(\.title) ?? [])")
        // a Safari export's bookmarks file keeps its nesting as the file had it
        let file = FileManager.default.temporaryDirectory.appending(path: "bookmarks-\(UUID().uuidString).html")
        try? Data(html.utf8).write(to: file)
        let safari = await SafariImport.readExport(file)?.profiles.first?.bookmarks ?? []
        try? FileManager.default.removeItem(at: file)
        func shape(_ items: [ImportedItem]) -> [String] {
            items.map { item in
                switch item {
                case .tab(let tab): URL(string: tab.url)?.host() ?? "?"
                case .folder(let name, _, let children): "\(name)[\(shape(children).joined(separator: ","))]"
                case .split: "split"
                }
            }
        }
        record(
            "import: a Safari export's folders come in nested, empty ones too",
            shape(safari) == ["Bookmarks[loose.example]", "Work & Things[one.example,Nested[two.example]]", "Empty[]"],
            "\(shape(safari))")
        let firstLink: BookmarkImport.Link? = parsed.folders.first?.links.first
        let expected = BookmarkImport.Link(
            title: "First <page>", url: URL(string: "https://one.example/a?b=1&c=2")!)
        record(
            "import: entities in titles and urls are decoded", firstLink == expected,
            firstLink.map { "\($0.title) → \($0.url)" } ?? "nothing")
        record(
            "import: a link outside every folder is kept", parsed.loose.count == 1)
        record(
            "import: an empty folder makes no space",
            !parsed.folders.contains { $0.name == "Empty" })

        // Chrome's export wraps the bar in a folder it marks as the toolbar
        let barred = BookmarkImport.parse(
            Data(
                """
                <!DOCTYPE NETSCAPE-Bookmark-file-1>
                <DL><p>
                    <DT><H3 ADD_DATE="1" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
                    <DL><p>
                        <DT><A HREF="https://bar.example/">On the bar</A>
                        <DT><H3>Work</H3>
                        <DL><p><DT><A HREF="https://work.example/">Work</A></DL><p>
                        <DT><H3>Travel</H3>
                        <DL><p><DT><A HREF="https://travel.example/">Travel</A></DL><p>
                    </DL><p>
                    <DT><A HREF="https://other.example/">Other</A>
                </DL><p>
                """.utf8))
        record(
            "import: an exported bookmarks bar is a root, so its folders become spaces",
            barred?.folders.map(\.name) == ["Work", "Travel"]
                && barred?.loose.compactMap { $0.url.host() } == ["bar.example", "other.example"],
            barred.map { $0.folders.map(\.name).joined(separator: ", ") } ?? "nothing")

        // Chrome's own profile file, the same shape from every Chromium-family browser
        let chrome = """
            {"roots":{"bookmark_bar":{"type":"folder","name":"Bookmarks bar","children":[
              {"type":"url","name":"Bare","url":"https://bare.example/"},
              {"type":"folder","name":"Reading","children":[
                {"type":"url","name":"Deep","url":"https://deep.example/"},
                {"type":"folder","name":"Deeper","children":[
                  {"type":"url","name":"Deepest","url":"https://deepest.example/"}]}]}]},
              "other":{"type":"folder","name":"Other","children":[
                {"type":"url","name":"Elsewhere","url":"https://elsewhere.example/"}]}}}
            """
        guard let fromChrome = BookmarkImport.parse(Data(chrome.utf8)) else {
            record("import: a Chrome profile's Bookmarks file parses", false, "parser returned nothing")
            return
        }
        record("import: a Chrome profile's Bookmarks file parses", true)
        record(
            "import: its folders become spaces and nesting flattens",
            fromChrome.folders.count == 1 && fromChrome.folders.first?.links.count == 2,
            "\(fromChrome.folders.count) folders")
        record(
            "import: links loose on the bar and in Other are kept",
            fromChrome.loose.count == 2,
            fromChrome.loose.map(\.title).joined(separator: ", "))

        record(
            "import: something that is neither format is refused",
            BookmarkImport.parse(Data("just some text".utf8)) == nil)
        // the format is sniffed from the first 2048 bytes; here byte 2047 starts a 3-byte character
        let opening = #"{"roots":{"bookmark_bar":{"type":"folder","name":"Bar","children":[{"type":"url","name":""#
        let split = opening + String(repeating: "a", count: 2047 - opening.utf8.count)
            + #"日本語","url":"https://split.example/"}]}}}"#
        record(
            "import: a file whose first 2 KB end mid-character still parses",
            BookmarkImport.parse(Data(split.utf8))?.loose.first?.url.host() == "split.example")

        func shape(_ text: String) -> String {
            func walk(_ nodes: [BookmarkImport.Node]) -> String {
                nodes.map {
                    switch $0 {
                    case .folder(let name, let children): "\(name)[\(walk(children))]"
                    case .link(let link): "\(link.title)"
                    }
                }.joined(separator: " ")
            }
            return BookmarkImport.parse(Data(text.utf8)).map { walk($0.tree) } ?? "nil"
        }
        let onetab = "https://a.example/ | A\r\nhttps://b.example/x,y | B\r\n\r\nhttps://c.example/ | C\r\n"
        let buddy = "Work\nGitHub\nhttps://github.com/\nhttps://docs.example/\n\nhttps://d.example/"
        let tsm = #"[{"name":"Morning","windows":{"2":{"9":{"url":"https://z.example/","title":"Z","index":1},"#
            + #""8":{"url":"https://y.example/","title":"Y","index":0}},"1":{"7":{"url":"https://x.example/","title":"X"}}}}]"#
        let buddyJSON = #"{"collections":[{"title":"Trip","folders":[{"links":[{"url":"https://t.example/","title":"T"}]}]}]}"#
        let buddyCSV = "Collection,Folder,Title,URL\nTrip,Hotels,\"Inn, the\",https://inn.example/\nTrip,Hotels,,https://b.example/\n"
        let pocket = "title,url,time_added,tags,status\nRead,https://r.example/,1,,archive\nLater,https://l.example/,2,,unread\n"
        let shapes = [onetab, buddy, tsm, buddyJSON, buddyCSV, pocket, "url,username,password\nhttps://a.example,me,pw\n"].map(shape)
        record(
            "import: tab lists from OneTab, Session Buddy, Tab Session Manager and Pocket keep their groups as folders",
            BookmarkImport.parse(Data(onetab.utf8))?.folders.count == 2
                && shapes == [
                    "Group 1[A B] Group 2[C]", "Work[GitHub docs.example] Group 2[d.example]",
                    "Morning[Window 1[X] Window 2[Y Z]]", "Trip[Window 1[T]]", "Trip[Hotels[Inn, the b.example]]",
                    "Pocket archive[Read] Pocket[Later]", "nil",
                ],
            shapes.joined(separator: " · "))

        // and the landing: one collapsed folder pinned in the profile's first space, nesting kept, nothing loaded
        let previous = manager.currentSpace.id
        // a name typed on another tab of the same page stays that tab's
        let typed = BrowserTab(restoring: URL(string: "https://two.example/")!, pinned: false)
        manager.currentSpace.tabs.append(typed)
        manager.currentSpace.normalizeTree()
        manager.rename(typed, to: "Named here")
        let profile = manager.createProfile(name: "Bookmarks Self-Test", icon: "person")
        let shelf = manager.createSpace(
            name: "Shelf", icon: "tray", appearance: SpacePreset.all[1].appearance, profileID: profile.id)
        let spacesBefore = manager.spaces.count
        let landed = manager.importBookmarks(parsed, from: "bookmarks.html", into: profile.id)
        defer {
            manager.close(typed)
            for space in manager.spaces where space.profileID == profile.id { manager.deleteSpace(space) }
            manager.deleteProfile(profile)
            if let space = manager.spaces.first(where: { $0.id == previous }) { manager.selectSpace(space) }
        }
        func folder(named name: String, in entries: [SidebarEntry]) -> TabFolder? {
            entries.lazy.compactMap { entry -> TabFolder? in
                guard case .folder(let id) = entry, let folder = shelf.folder(id), folder.name == name else { return nil }
                return folder
            }.first
        }
        func shape(_ entries: [SidebarEntry]) -> [String] {
            entries.map { entry in
                switch entry {
                case .tab(let id): shelf.tabs.first { $0.id == id }?.pinnedURL?.host() ?? "?"
                case .folder(let id): shelf.folder(id).map { "\($0.name)[\(shape($0.children).joined(separator: ","))]" } ?? "?"
                }
            }
        }
        let mark = folder(named: "Imported bookmarks from bookmarks.html", in: shelf.pinnedEntries)
        record(
            "import: a bookmarks file lands as one collapsed folder in the profile's first space, nesting and empty folders kept",
            landed === shelf && manager.spaces.count == spacesBefore && mark?.isExpanded == false
                && shape(mark?.children ?? []) == ["loose.example", "Work & Things[one.example,Nested[two.example]]", "Empty[]"],
            "\(landed?.name ?? "nil"), \(manager.spaces.count - spacesBefore) new spaces, \(shape(mark?.children ?? []))")
        func tabs(in entries: [SidebarEntry]) -> [BrowserTab] {
            entries.flatMap { entry -> [BrowserTab] in
                switch entry {
                case .tab(let id): shelf.tabs.filter { $0.id == id }
                case .folder(let id): tabs(in: shelf.folder(id)?.children ?? [])
                }
            }
        }
        let imported = tabs(in: mark?.children ?? [])
        record("import: every link is pinned", imported.count == 3 && imported.allSatisfy(\.isPinned))
        record(
            "import: nothing loads",
            imported.allSatisfy { $0.pendingURL != nil },
            "\(imported.filter { $0.pendingURL != nil }.count)/\(imported.count) still lazy")
        let firstTab = imported.first { $0.pinnedURL?.host() == "one.example" }
        record(
            "import: the name you filed it under is the name you see",
            firstTab?.displayTitle == "First <page>", firstTab?.displayTitle ?? "nothing")
        let second = imported.first { $0.pinnedURL?.host() == "two.example" }
        record(
            "import: a name typed on another tab of the page neither follows it in nor changes",
            second?.displayTitle == "Second" && typed.displayTitle == "Named here",
            "\(second?.displayTitle ?? "nothing") / \(typed.displayTitle)")
        let again = manager.importBookmarks(parsed, from: "bookmarks.html", into: profile.id)
        record(
            "import: the same file twice adds nothing",
            again === shelf && shelf.pinnedEntries.count == 1,
            "\(shelf.pinnedEntries.count) pinned entries")
        let another = manager.createProfile(name: "Bookmarks Self-Test 2", icon: "person")
        let other = manager.createSpace(
            name: "Other", icon: "tray", appearance: SpacePreset.all[2].appearance, profileID: another.id)
        let elsewhere = manager.importBookmarks(parsed, from: "bookmarks.html", into: another.id)
        record(
            "import: the same file into another profile lands there too",
            elsewhere === other && other.pinnedEntries.count == 1, elsewhere?.name ?? "nothing")
        manager.deleteSpace(other)
        manager.deleteProfile(another)

        let home = URL(string: "https://favourite.import.example/")!
        let favourites = BookmarkImport.Result(
            folders: [], loose: [], favourites: [BookmarkImport.Link(title: "Favourite", url: home)])
        defer {
            for tab in manager.essentials where tab.pinnedURL?.host() == home.host() { manager.removeEssential(tab) }
        }
        manager.importBookmarks(favourites, from: "favourites.plist")
        let favourite = manager.essentials.first { $0.pinnedURL == home }
        if let favourite { await navigate(favourite, to: home.appending(path: "thread")) }
        manager.importBookmarks(favourites, from: "favourites.plist")
        let copies = manager.essentials.filter { $0.pinnedURL?.host() == home.host() }
        record(
            "import: importing again while a favourite is off its home adds no second copy",
            favourite?.isOffPinnedURL == true && copies.count == 1,
            "\(copies.count) copies, at \(favourite?.url?.absoluteString ?? "nil")")
        favourite?.pinnedURL = home.appending(path: "thread")
        if let favourite { await navigate(favourite, to: home) }
        manager.importBookmarks(favourites, from: "favourites.plist")
        let homedElsewhere = manager.essentials.filter { $0.pinnedURL?.host() == home.host() }
        record(
            "import: importing again while a favourite sits on the link, its home elsewhere, adds no second copy",
            favourite?.isOffPinnedURL == true && homedElsewhere.count == 1,
            "\(homedElsewhere.count) copies, home \(favourite?.pinnedURL?.absoluteString ?? "nil")")
    }
}
#endif
