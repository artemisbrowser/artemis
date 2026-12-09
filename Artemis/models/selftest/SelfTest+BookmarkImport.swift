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
            "import: a top-level folder becomes one space",
            parsed.folders.count == 1 && parsed.folders.first?.name == "Work & Things",
            parsed.folders.map(\.name).joined(separator: ", "))
        record(
            "import: nesting flattens into the folder rather than being dropped",
            parsed.folders.first?.links.count == 2,
            "\(parsed.folders.first?.links.count ?? -1) links")
        record(
            "import: a bookmarklet is not a page and doesn't come across",
            parsed.folders.first?.links.allSatisfy { $0.url.scheme == "https" } == true)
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

        // and the translation into spaces: folders in, pinned tabs out, nothing loaded
        let spacesBefore = manager.spaces.count
        // a name typed on another tab of the same page stays that tab's
        let typed = BrowserTab(restoring: URL(string: "https://two.example/")!, pinned: false)
        manager.currentSpace.tabs.append(typed)
        manager.currentSpace.normalizeTree()
        manager.rename(typed, to: "Named here")
        let landed = manager.importBookmarks(parsed)
        defer {
            manager.close(typed)
            for space in manager.spaces where space.name == "Work & Things" || space.name == "Imported" {
                manager.deleteSpace(space)
            }
        }
        record("import: it lands you in the first new space", landed?.name == "Work & Things")
        record(
            "import: one space per folder, plus one for the loose links",
            manager.spaces.count == spacesBefore + 2,
            "\(manager.spaces.count) vs \(spacesBefore + 2)")
        let imported = manager.spaces.first { $0.name == "Work & Things" }
        record(
            "import: every link is pinned", imported?.tabs.allSatisfy(\.isPinned) == true)
        // everything except the page you land on stays lazy
        let unopened: [BrowserTab] = (imported?.tabs ?? []).filter { $0.id != imported?.selectedTabID }
        record(
            "import: everything but the page you land on stays lazy",
            !unopened.isEmpty && unopened.allSatisfy { $0.pendingURL != nil },
            "\(unopened.filter { $0.pendingURL != nil }.count)/\(unopened.count) still lazy")
        let firstTab: BrowserTab? = imported?.tabs.first
        let importedName: String? = firstTab?.customName
        record(
            "import: the name you filed it under is the name you see",
            importedName == "First <page>", importedName ?? "nothing")
        let second = imported?.tabs.first { $0.pinnedURL?.host() == "two.example" }
        record(
            "import: a name typed on another tab of the page neither follows it in nor changes",
            second?.displayTitle == "Second" && typed.displayTitle == "Named here",
            "\(second?.displayTitle ?? "nothing") / \(typed.displayTitle)")

        let home = URL(string: "https://favourite.import.example/")!
        let favourites = BookmarkImport.Result(
            folders: [], loose: [], favourites: [BookmarkImport.Link(title: "Favourite", url: home)])
        defer {
            for tab in manager.essentials where tab.pinnedURL?.host() == home.host() { manager.removeEssential(tab) }
        }
        manager.importBookmarks(favourites)
        let favourite = manager.essentials.first { $0.pinnedURL == home }
        if let favourite { await navigate(favourite, to: home.appending(path: "thread")) }
        manager.importBookmarks(favourites)
        let copies = manager.essentials.filter { $0.pinnedURL?.host() == home.host() }
        record(
            "import: importing again while a favourite is off its home adds no second copy",
            favourite?.isOffPinnedURL == true && copies.count == 1,
            "\(copies.count) copies, at \(favourite?.url?.absoluteString ?? "nil")")
        favourite?.pinnedURL = home.appending(path: "thread")
        if let favourite { await navigate(favourite, to: home) }
        manager.importBookmarks(favourites)
        let homedElsewhere = manager.essentials.filter { $0.pinnedURL?.host() == home.host() }
        record(
            "import: importing again while a favourite sits on the link, its home elsewhere, adds no second copy",
            favourite?.isOffPinnedURL == true && homedElsewhere.count == 1,
            "\(homedElsewhere.count) copies, home \(favourite?.pinnedURL?.absoluteString ?? "nil")")
    }
}
#endif
