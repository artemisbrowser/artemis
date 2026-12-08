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
    /// every parser and refusal path, on fixtures alone
    static func testLiveParsers() async {
        func reply(_ status: Int, _ url: String, _ body: String, _ headers: [String: String] = [:]) -> ProfileFetch.Response {
            ProfileFetch.Response(status: status, url: URL(string: url)!, headers: headers, body: Data(body.utf8))
        }

        // rows
        record(
            "live rows: only http and https links make a row",
            LiveRow(id: "a", title: "t", link: URL(string: "https://a.example/")) != nil
                && LiveRow(id: "a", title: "t", link: URL(string: "HTTP://a.example/")) != nil
                && ["javascript:alert(1)", "data:text/html,hi", "file:///etc/hosts", "https:///nohost", "ftp://a.example/"]
                    .allSatisfy { LiveRow(id: "a", title: "t", link: URL(string: $0)) == nil })
        let cleaned = LiveRow.plain("  a\n\tb\u{202E}c\u{200B}d  ")
        record("live rows: controls and direction marks leave untrusted text", cleaned == "a bcd", cleaned)
        record("live rows: an emoji sequence keeps its joiner", LiveRow.plain("👩‍💻 ok") == "👩‍💻 ok")
        let scotland = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
        let joined = LiveRow.plain("می\u{200C}خواهم \(scotland) \u{2066}a\u{2069}\u{200E}\u{061C}b")
        record(
            "live rows: a non-joiner and a flag's tags stay; isolates and marks go",
            joined == "می\u{200C}خواهم \(scotland) ab",
            joined.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "))
        let long = LiveRow.plain(String(repeating: "x", count: 300))
        record("live rows: text stops at the cap", long.count == LiveRow.maxLength && long.hasSuffix("…"), "\(long.count)")

        // RSS 2.0
        let rss = """
            <?xml version="1.0" encoding="UTF-8"?>
            <rss version="2.0" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:atom="http://www.w3.org/2005/Atom">
            <channel>
            <title>Selftest &amp; Friends</title>
            <link>https://blog.selftest.example/</link>
            <atom:link href="https://blog.selftest.example/feed.xml" rel="self" type="application/rss+xml"/>
            <image><title>Logo</title><url>https://blog.selftest.example/logo.png</url></image>
            <item><title>Older post</title><link>https://blog.selftest.example/older</link>
              <guid isPermaLink="false">post-1</guid><pubDate>Tue, 03 Nov 2026 09:00:00 GMT</pubDate><dc:creator>Ada</dc:creator></item>
            <item><title><![CDATA[Newer &amp; better]]></title><link>/newer</link>
              <guid>https://blog.selftest.example/newer</guid><pubDate>Wed, 04 Nov 2026 10:30:00 +0000</pubDate></item>
            <item><title>Bad link</title><link>javascript:alert(1)</link><guid isPermaLink="false">bad</guid></item>
            <item><title>Spoof &#x202E;txt.exe</title><guid>https://blog.selftest.example/spoof</guid>
              <pubDate>Mon, 02 Nov 2026 08:00:00 EST</pubDate></item>
            </channel></rss>
            """
        let rssFeed = Feeds.parse(Data(rss.utf8), base: URL(string: "https://blog.selftest.example/feed.xml")!)
        let rssRows = rssFeed?.rows ?? []
        record(
            "feeds: RSS 2.0 reads newest first, drops a javascript: link, and takes the channel's title",
            rssRows.map(\.title) == ["Newer & better", "Older post", "Spoof txt.exe"]
                && rssFeed?.title == "Selftest & Friends",
            "\(rssRows.map(\.title)) \(rssFeed?.title ?? "nil")")
        record(
            "feeds: RSS links resolve against the feed, and a permalink guid stands in for a missing link",
            rssRows.map(\.link.absoluteString) == [
                "https://blog.selftest.example/newer", "https://blog.selftest.example/older",
                "https://blog.selftest.example/spoof",
            ],
            rssRows.map(\.link.absoluteString).joined(separator: " "))
        record(
            "feeds: RSS ids, authors and RFC 822 dates",
            rssRows.first?.date == Date(timeIntervalSince1970: 1_793_788_200) && rssRows.dropFirst().first?.id == "post-1"
                && rssRows.dropFirst().first?.subtitle == "Ada"
                && rssRows.last?.date == Date(timeIntervalSince1970: 1_793_624_400),
            "\(rssRows.map { $0.date?.timeIntervalSince1970 ?? 0 })")

        let many = "<rss><channel><title>Many</title>"
            + (0..<60).map { "<item><title>Item \($0)</title><link>https://many.selftest.example/\($0)</link></item>" }
            .joined() + "</channel></rss>"
        let manyRows = Feeds.parse(Data(many.utf8), base: URL(string: "https://many.selftest.example/")!)?.rows ?? []
        record(
            "feeds: at most \(Feeds.maxItems) items, undated ones in document order",
            manyRows.count == Feeds.maxItems && manyRows.first?.title == "Item 0" && manyRows.last?.title == "Item 49",
            "\(manyRows.count)")

        // RSS 1.0 (RDF)
        let rdf = """
            <?xml version="1.0"?>
            <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/"
              xmlns:dc="http://purl.org/dc/elements/1.1/">
            <channel rdf:about="https://rdf.selftest.example/"><title>RDF Site</title><link>https://rdf.selftest.example/</link>
              <items><rdf:Seq><rdf:li rdf:resource="https://rdf.selftest.example/a"/></rdf:Seq></items></channel>
            <item rdf:about="https://rdf.selftest.example/a"><title>First RDF</title><link>https://rdf.selftest.example/a</link>
              <dc:date>2026-11-01T12:00:00+01:00</dc:date><dc:creator>Bo</dc:creator></item>
            <item rdf:about="https://rdf.selftest.example/b"><title>Second RDF</title><dc:date>2026-11-02T12:00:00Z</dc:date></item>
            </rdf:RDF>
            """
        let rdfFeed = Feeds.parse(Data(rdf.utf8), base: URL(string: "https://rdf.selftest.example/index.rdf")!)
        record(
            "feeds: RSS 1.0 reads items beside the channel, with rdf:about as the fallback link",
            rdfFeed?.title == "RDF Site" && rdfFeed?.rows.map(\.title) == ["Second RDF", "First RDF"]
                && rdfFeed?.rows.first?.link.absoluteString == "https://rdf.selftest.example/b"
                && rdfFeed?.rows.last?.date == Date(timeIntervalSince1970: 1_793_530_800)
                && rdfFeed?.rows.last?.subtitle == "Bo",
            "\(rdfFeed?.rows.map { "\($0.title) \($0.link) \($0.date?.timeIntervalSince1970 ?? 0)" } ?? [])")

        // Atom 1.0
        let atom = """
            <?xml version="1.0" encoding="utf-8"?>
            <feed xmlns="http://www.w3.org/2005/Atom">
            <title type="text">Atom Site</title>
            <link rel="self" href="https://atom.selftest.example/feed.atom"/>
            <author><name>Feed Author</name></author>
            <entry>
              <title type="html">&lt;b&gt;Bold&lt;/b&gt; &amp;amp; plain</title>
              <link rel="enclosure" href="https://atom.selftest.example/a.mp3"/>
              <link rel="alternate" type="text/html" href="https://atom.selftest.example/entry-1"/>
              <id>urn:uuid:1</id><updated>2026-11-04T08:00:00Z</updated><published>2026-11-03T08:00:00.123Z</published>
              <author><name>Cy</name><email>cy@selftest.example</email></author>
            </entry>
            <entry>
              <title type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml">An <em>xhtml</em> title</div></title>
              <link href="entry-2"/><id>urn:uuid:2</id><updated>2026-11-04T09:00:00+00:00</updated>
            </entry>
            </feed>
            """
        let atomFeed = Feeds.parse(Data(atom.utf8), base: URL(string: "https://atom.selftest.example/feed.atom")!)
        let atomRows = atomFeed?.rows ?? []
        record(
            "feeds: Atom reads html and xhtml titles as text, newest first",
            atomFeed?.title == "Atom Site" && atomRows.map(\.title) == ["An xhtml title", "Bold & plain"],
            "\(atomRows.map(\.title))")
        record(
            "feeds: Atom takes the alternate link over an enclosure, resolves a bare href, and keeps its id",
            atomRows.map(\.link.absoluteString) == [
                "https://atom.selftest.example/entry-2", "https://atom.selftest.example/entry-1",
            ] && atomRows.map(\.id) == ["urn:uuid:2", "urn:uuid:1"],
            atomRows.map(\.link.absoluteString).joined(separator: " "))
        record(
            "feeds: Atom prefers published to updated, reads fractional seconds, and names the entry's author",
            atomRows.last?.date.map { abs($0.timeIntervalSince1970 - 1_793_692_800.123) < 0.001 } == true
                && atomRows.last?.subtitle == "Cy"
                && atomRows.first?.subtitle == "",
            "\(atomRows.last?.date?.timeIntervalSince1970 ?? 0) \(atomRows.map(\.subtitle))")

        // JSON Feed
        let json = """
            {"version": "https://jsonfeed.org/version/1.1", "title": "JSON Site",
             "items": [
              {"id": "1", "url": "https://json.selftest.example/1", "title": "One", "date_published": "2026-11-01T10:00:00Z",
               "authors": [{"name": "Eve"}]},
              {"id": 2, "url": "/2", "content_text": "Untitled microblog post", "date_published": "2026-11-02T10:00:00-05:00"},
              {"id": "3", "url": "data:text/html,hi", "title": "Data link"}
             ]}
            """
        let jsonFeed = Feeds.parse(Data(json.utf8), base: URL(string: "https://json.selftest.example/feed.json")!)
        record(
            "feeds: JSON Feed reads items, falls back to the text for a title, and drops a data: link",
            jsonFeed?.title == "JSON Site" && jsonFeed?.rows.map(\.id) == ["2", "1"]
                && jsonFeed?.rows.first?.title == "Untitled microblog post"
                && jsonFeed?.rows.first?.link.absoluteString == "https://json.selftest.example/2"
                && jsonFeed?.rows.last?.subtitle == "Eve",
            "\(jsonFeed?.rows.map { "\($0.id) \($0.title) \($0.link)" } ?? [])")

        let notFeeds = [
            "<html><head><title>Page</title></head><body>hi</body></html>",
            "<?xml version=\"1.0\"?><!DOCTYPE rss [<!ENTITY a \"aaaaaaaaaa\">]><rss><channel><title>&a;</title></channel></rss>",
            "{\"a\": 1}", "not even markup",
        ]
        record(
            "feeds: a page, an entity declaration, other JSON and plain text are not feeds",
            notFeeds.allSatisfy { Feeds.parse(Data($0.utf8), base: URL(string: "https://x.selftest.example/")!) == nil })
        let declaring = "<!DOCTYPE rss [<!ENTITY a \"boom\">]><rss><channel><title>&a;</title></channel></rss>"
        let utf16 = Data([0xFF, 0xFE])
            + ("<?xml version=\"1.0\" encoding=\"UTF-16\"?>" + declaring).data(using: .utf16LittleEndian)!
        let utf7 = Data(
            ("<?xml version=\"1.0\" encoding=\"UTF-7\"?>+ADw-!DOCTYPE rss +AFs-+ADw-!ENTITY a +ACI-boom+ACI-+AD4-+AF0-"
                + "+AD4-+ADw-rss+AD4-+ADw-channel+AD4-+ADw-title+AD4-+ACY-a+ADs-+ADw-/title+AD4-+ADw-/channel+AD4-"
                + "+ADw-/rss+AD4-").utf8)
        let parameter = Data(
            (#"<?xml version="1.0"?><!DOCTYPE rss [<!ENTITY % p "<!ENTITY b 'x'>"> %p;]>"#
                + "<rss><channel><title>&b;</title></channel></rss>").utf8)
        let external = Feeds.parse(
            Data(
                (#"<?xml version="1.0"?><!DOCTYPE rss [<!ENTITY h SYSTEM "file:///etc/hosts">]>"#
                    + "<rss><channel><title>&h;</title>"
                    + "<item><title>Post</title><link>https://x.selftest.example/p</link></item></channel></rss>").utf8),
            base: URL(string: "https://x.selftest.example/")!)
        record(
            "feeds: an entity declared in UTF-16, UTF-7 or as a parameter refuses the feed; an external one stays unread",
            [utf16, utf7, parameter].allSatisfy { Feeds.parse($0, base: URL(string: "https://x.selftest.example/")!) == nil }
                && external?.rows.count == 1 && external?.title.isEmpty == true,
            external.map { "external title [\($0.title)] rows \($0.rows.count)" } ?? "external refused")
        let samey = """
            <rss version="2.0"><channel><title>Comic</title>
            <item><title>Strip 3</title><link>https://comic.selftest.example/</link></item>
            <item><title>Strip 2</title><link>https://comic.selftest.example/</link></item>
            <item><title>Archive</title><link>https://comic.selftest.example/archive</link></item>
            </channel></rss>
            """
        let repeated = #"{"version":"https://jsonfeed.org/version/1.1","items":["#
            + #"{"id":"1","url":"https://j.selftest.example/a","title":"A"},"#
            + #"{"id":"1","url":"https://j.selftest.example/b","title":"B"}]}"#
        let sameyRows = Feeds.parse(Data(samey.utf8), base: URL(string: "https://comic.selftest.example/rss")!)?.rows ?? []
        let repeatedRows = Feeds.parse(Data(repeated.utf8), base: URL(string: "https://j.selftest.example/")!)?.rows ?? []
        record(
            "feeds: a repeated id keeps only its first row",
            sameyRows.map(\.title) == ["Strip 3", "Archive"] && repeatedRows.map(\.title) == ["A"],
            "\(sameyRows.map(\.title)) \(repeatedRows.map(\.title))")

        let fromRSS = await Feeds.rows(from: reply(200, "https://blog.selftest.example/feed.xml", rss))
        let fromPage = await Feeds.rows(from: reply(200, "https://blog.selftest.example/feed.xml", notFeeds[0]))
        let gone = await Feeds.rows(from: reply(404, "https://blog.selftest.example/feed.xml", ""))
        let busy = await Feeds.rows(from: reply(429, "https://blog.selftest.example/feed.xml", ""))
        record(
            "feeds: a reply is rows, unreadable when not a feed, a network failure on an error status, rate-limited on 429",
            liveRows(fromRSS)?.count == 3 && liveFailure(fromPage) == .unreadable && liveFailure(gone) == .network
                && liveFailure(busy) == .rateLimited,
            [fromRSS, fromPage, gone, busy].map(describe).joined(separator: "; "))

        // discovery
        let page = """
            <html><head>
            <link rel="stylesheet" href="/s.css">
            <link rel="alternate" type="application/rss+xml" title="Posts" href="/feed.xml">
            <link href='https://other.selftest.example/atom' type='application/atom+xml' rel='alternate'>
            <LINK REL="alternate" TYPE="application/feed+json" HREF=feed.json>
            <link rel="alternate" type="application/json" href="/wp-json/x">
            <link rel="alternate" type="application/rss+xml" href="javascript:alert(1)">
            <link rel="alternate" hreflang="fr" href="/fr/">
            <link rel="alternate" type="application/rss+xml" href="/feed.xml?a=1&amp;b=2" />
            <linkage rel="alternate" type="application/rss+xml" href="/nope.xml">
            </HEAD><body><link rel="alternate" type="application/rss+xml" href="/body.xml"></body></html>
            """
        let declared = await Feeds.links(
            inHTML: Data(page.utf8), base: URL(string: "https://site.selftest.example/blog/post")!)
        record(
            "feeds: a page's declared feeds in order, resolved, leaving out other alternates, unsafe links and the body",
            declared.map(\.absoluteString) == [
                "https://site.selftest.example/feed.xml", "https://other.selftest.example/atom",
                "https://site.selftest.example/blog/feed.json", "https://site.selftest.example/feed.xml?a=1&b=2",
            ],
            declared.map(\.absoluteString).joined(separator: " "))

        // Gmail
        let gmailFeed = """
            <?xml version="1.0" encoding="UTF-8"?>
            <feed version="0.3" xmlns="http://purl.org/atom/ns#">
            <title>Gmail - Inbox for someone@selftest.example</title>
            <tagline>New messages in your Gmail Inbox</tagline>
            <fullcount>27</fullcount>
            <link rel="alternate" href="https://mail.google.com/mail" type="text/html" />
            <modified>2026-11-04T10:00:00Z</modified>
            <entry>
            <title>Quarterly numbers</title><summary>Here they are</summary>
            <link rel="alternate" href="https://mail.google.com/mail?account_id=someone@selftest.example&amp;message_id=abc&amp;view=conv&amp;extsrc=atom" type="text/html" />
            <modified>2026-11-04T09:58:00Z</modified><issued>2026-11-04T09:58:00Z</issued>
            <id>tag:gmail.google.com,2004:1</id>
            <author><name>Dee Sender</name><email>dee@selftest.example</email></author>
            </entry>
            <entry>
            <title></title><summary>No subject body</summary>
            <link rel="alternate" href="https://mail.google.com/mail?account_id=someone@selftest.example&amp;message_id=def&amp;view=conv&amp;extsrc=atom" type="text/html" />
            <issued>2026-11-04T09:59:00Z</issued><id>tag:gmail.google.com,2004:2</id>
            <author><name></name><email>noname@selftest.example</email></author>
            </entry>
            </feed>
            """
        let inbox = "https://mail.google.com/mail/u/0/feed/atom"
        let unread = await Gmail.rows(from: reply(200, inbox, gmailFeed))
        let unreadRows = liveRows(unread) ?? []
        record(
            "gmail: the feed gives the newest unread first and the whole unread count",
            unreadRows.map(\.id) == ["tag:gmail.google.com,2004:2", "tag:gmail.google.com,2004:1"]
                && { if case .rows(_, let total) = unread { total == 27 } else { false } }(),
            describe(unread))
        record(
            "gmail: each row is sender, subject, time and the message's link",
            unreadRows.last?.subtitle == "Dee Sender" && unreadRows.last?.title == "Quarterly numbers"
                && unreadRows.first?.subtitle == "noname@selftest.example"
                && unreadRows.last?.date == Date(timeIntervalSince1970: 1_793_786_280)
                && unreadRows.last?.link.absoluteString
                    == "https://mail.google.com/mail?account_id=someone@selftest.example&message_id=abc&view=conv&extsrc=atom",
            "\(unreadRows.map { "\($0.subtitle) | \($0.title) | \($0.link)" })")
        let emptyInbox = await Gmail.rows(
            from: reply(200, inbox, #"<feed version="0.3" xmlns="http://purl.org/atom/ns#"><fullcount>0</fullcount></feed>"#))
        record(
            "gmail: an empty inbox is zero rows with a count of zero",
            { if case .rows(let rows, let total) = emptyInbox { rows.isEmpty && total == 0 } else { false } }(),
            describe(emptyInbox))
        let refusals = [
            await Gmail.rows(from: reply(401, inbox, "")), await Gmail.rows(from: reply(403, inbox, "")),
            await Gmail.rows(
                from: reply(200, "https://accounts.google.com/v3/signin/identifier?continue=x", "<html>Sign in</html>")),
        ]
        record(
            "gmail: a 401, a 403 or a redirect to sign-in is needs-sign-in, never an empty inbox",
            refusals.allSatisfy(needsSignIn), refusals.map(describe).joined(separator: "; "))
        let gmailPage = await Gmail.rows(from: reply(200, inbox, "<html><body>Gmail</body></html>"))
        let otherAtom = await Gmail.rows(from: reply(200, inbox, atom))
        let gmailDown = await Gmail.rows(from: reply(503, inbox, ""))
        record(
            "gmail: a page, or a feed without an unread count, is unreadable; a server error is a network failure",
            liveFailure(gmailPage) == .unreadable && liveFailure(otherAtom) == .unreadable
                && liveFailure(gmailDown) == .network,
            [gmailPage, otherAtom, gmailDown].map(describe).joined(separator: "; "))
        record(
            "gmail: the account index comes from the tab's /mail/u/<n>/, else 0, and none from an address there",
            Gmail.account(in: URL(string: "https://mail.google.com/mail/u/2/#inbox")!) == 2
                && Gmail.account(in: URL(string: "https://mail.google.com/mail/")!) == 0
                && Gmail.account(in: URL(string: "https://mail.google.com/mail/u/x/")!) == nil
                && Gmail.account(in: URL(string: "https://mail.google.com/mail/u/ada@selftest.example/")!) == nil
                && Gmail.feedURL(account: 3).absoluteString == "https://mail.google.com/mail/u/3/feed/atom")

        // GitHub
        record(
            "github: a repository from its pages, not from GitHub's own",
            GitHub.repository(in: URL(string: "https://github.com/acme/tool/pull/7")!).map { "\($0.owner)/\($0.name)" }
                == "acme/tool"
                && GitHub.repository(in: URL(string: "https://github.com/acme/tool.git")!)?.name == "tool"
                && GitHub.repository(in: URL(string: "https://github.com/settings/profile")!) == nil
                && GitHub.repository(in: URL(string: "https://github.com/acme")!) == nil
                && GitHub.repository(in: URL(string: "https://gist.github.com/acme/tool")!) == nil
                && GitHub.repository(in: URL(string: "https://github.com/acme/to%3Col")!) == nil)
        let terms = GitHubQuery.allCases.map(\.terms)
        record(
            "github: each query asks for open items, mine, review from me, review from my team, assigned",
            terms.allSatisfy { $0.contains("is:open") } && terms[0].contains("author:@me")
                && terms[1].contains("user-review-requested:@me")
                && terms[2].contains("review-requested:@me -user-review-requested:@me")
                && terms[3].contains("is:issue") && terms[3].contains("assignee:@me"),
            terms.joined(separator: " | "))
        let searchURL = GitHub.searchURL(GitHubQuery.created.terms, pulls: true, page: 2)
        let items = URLComponents(url: searchURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        record(
            "github: a search url carries the query, the type, update order and the page",
            searchURL.host() == "github.com" && items.first { $0.name == "q" }?.value == GitHubQuery.created.terms
                && items.contains { $0.name == "type" && $0.value == "pullrequests" }
                && items.contains { $0.name == "s" && $0.value == "updated" }
                && items.contains { $0.name == "p" && $0.value == "2" },
            searchURL.absoluteString)

        func result(_ number: Int, _ state: String, merged: Bool = false, name: String = "tool", title: String? = nil)
            -> String
        {
            #"{"author_name":"ada","id":"\#(number)","issue":{"issue":{"pull_request_id":\#(number * 11)}},"labels":[],"#
                + #""num_comments":0,"number":\#(number),"repo":{"repository":{"id":1,"name":"\#(name)","owner_id":2,"#
                + #""owner_login":"acme","updated_at":"2026-11-04T10:00:00.000Z","has_issues":true}},"state":"\#(state)","#
                + #""state_reason":null,"hl_title":"\#(title ?? "Item \(number)")","hl_text":"","#
                + #""created":"2026-11-03T21:20:00.000Z","reviewable_state":"ready","merged":\#(merged)}"#
        }
        func searchPage(_ results: [String], loggedIn: Bool = true, errors: String = "[]") -> String {
            #"<html><head><title>Search</title></head><body>"#
                + #"<script type="application/json" data-target="react-partial.embeddedData">{"props":{}}</script>"#
                + #"<script type="application/json" data-target="react-app.embeddedData">{"payload":{"blackbirdSearchRoute":"#
                + #"{"header_redesign_enabled":false,"results":[\#(results.joined(separator: ","))],"type":"pullrequests","#
                + #""page":1,"page_count":1,"result_count":6,"errors":\#(errors),"logged_in":\#(loggedIn)}},"#
                + #""title":"Search"}</script></body></html>"#
        }
        let results = [
            result(7, "open", title: #"Fix <em>auth</em> &amp; tokens \u003c/script\u003e"#), result(8, "draft"),
            result(9, "merged", merged: true), result(10, "closed"), result(11, "closed", merged: true),
            result(12, "open", name: "bad repo"),
        ]
        let searchAt = "https://github.com/search?q=x&type=pullrequests"
        let found = await GitHub.searchOutcome(
            reply(200, searchAt, searchPage(results)), pulls: true, needsSession: true, inRepo: false)
        let foundRows = liveRows(found) ?? []
        record(
            "github: search results carry open, draft, merged and closed, telling merged from closed",
            foundRows.map { $0.state?.rawValue ?? "nil" } == ["open", "draft", "merged", "closed", "merged"]
                && { if case .rows(_, let total) = found { total == 6 } else { false } }(),
            "\(foundRows.map { $0.state?.rawValue ?? "nil" }) \(describe(found))")
        record(
            "github: a search row's title is plain text, its link the item's own, its id shared with the REST rows",
            foundRows.first?.title == "Fix auth & tokens </script>"
                && foundRows.first?.link.absoluteString == "https://github.com/acme/tool/pull/7"
                && foundRows.first?.id == "github:acme/tool#7" && foundRows.first?.subtitle == "acme/tool #7"
                && foundRows.first?.date == Date(timeIntervalSince1970: 1_793_740_800),
            "\(foundRows.first.map { "\($0.title) | \($0.link) | \($0.id) | \($0.subtitle)" } ?? "none")")
        let lookup = GitHub.pullLookup(URL(string: "https://github.com/Acme/Tool/pull/42/files")!)
        let lookupItems = lookup?.pages.map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
        record(
            "github: a pull request's lookup searches its number by best match over three pages, for its row's id",
            lookup?.id == "github:acme/tool#42" && lookupItems?.count == 3
                && lookupItems?.allSatisfy { items in
                    items.first { $0.name == "q" }?.value == "repo:Acme/Tool is:pr 42"
                        && !items.contains { $0.name == "s" || $0.name == "o" }
                } == true
                && lookupItems?[2].contains { $0.name == "p" && $0.value == "3" } == true,
            "\(lookup?.id ?? "none") \(lookup?.pages.map(\.absoluteString) ?? [])")
        record(
            "github: only a pull request's own url has a lookup",
            [
                "https://github.com/acme/tool/issues/42", "https://github.com/acme/tool/pulls",
                "https://github.com/acme/tool/pull/new", "https://github.com/acme/tool/pull/0",
                "https://github.com/acme/tool", "https://github.com/search/pull/42", "https://gist.github.com/a/b/pull/1",
            ].allSatisfy { GitHub.pullLookup(URL(string: $0)!) == nil })
        let mentions = (1...9).map { result($0, "open", title: "follow-up to #42") } + [result(42, "merged", merged: true)]
        let mentioned = await GitHub.searchOutcome(
            reply(200, searchAt, searchPage(mentions)), pulls: true, needsSession: false, inRepo: false)
        let target = GitHub.pullLookup(URL(string: "https://github.com/acme/tool/pull/42")!)?.id
        record(
            "github: the looked-up row is found by id on a later row, merged",
            liveRows(mentioned)?.first { $0.id == target }?.state == .merged, describe(mentioned))
        let issuesFound = await GitHub.searchOutcome(
            reply(200, searchAt, searchPage([result(5, "open")])), pulls: false, needsSession: true, inRepo: true)
        record(
            "github: an issue links to /issues/, and a repo card's subtitle is its number and author",
            liveRows(issuesFound)?.first?.link.absoluteString == "https://github.com/acme/tool/issues/5"
                && liveRows(issuesFound)?.first?.subtitle == "#5 · ada",
            describe(issuesFound))
        let signedOut = await GitHub.searchOutcome(
            reply(200, searchAt, searchPage([], loggedIn: false)), pulls: true, needsSession: true, inRepo: false)
        let signedOutPublic = await GitHub.searchOutcome(
            reply(200, searchAt, searchPage([result(7, "open")], loggedIn: false)), pulls: true, needsSession: false,
            inRepo: true)
        let loginPage = await GitHub.searchOutcome(
            reply(200, "https://github.com/login?return_to=%2Fsearch", "<html>Sign in</html>"), pulls: true,
            needsSession: false, inRepo: false)
        let unauthorized = await GitHub.searchOutcome(
            reply(401, searchAt, ""), pulls: true, needsSession: false, inRepo: false)
        record(
            "github: a signed-out page, the sign-in page or a 401 is needs-sign-in where a session is needed",
            needsSignIn(signedOut) && needsSignIn(loginPage) && needsSignIn(unauthorized)
                && liveRows(signedOutPublic)?.count == 1,
            [signedOut, loginPage, unauthorized, signedOutPublic].map(describe).joined(separator: "; "))
        let throttled = await GitHub.searchOutcome(
            reply(429, searchAt, ""), pulls: true, needsSession: true, inRepo: false)
        let changed = await GitHub.searchOutcome(
            reply(200, searchAt, "<html><body>no embedded data</body></html>"), pulls: true, needsSession: true,
            inRepo: false)
        let invalid = await GitHub.searchOutcome(
            reply(200, searchAt, searchPage([], errors: #"[{"message":"bad query"}]"#)), pulls: true,
            needsSession: true, inRepo: false)
        let broken = await GitHub.searchOutcome(
            reply(502, searchAt, ""), pulls: true, needsSession: true, inRepo: false)
        record(
            "github: rate-limited on 429; changed markup or a refused query is unreadable; a 502 a network failure",
            liveFailure(throttled) == .rateLimited && liveFailure(changed) == .unreadable
                && liveFailure(invalid) == .unreadable && liveFailure(broken) == .network,
            [throttled, changed, invalid, broken].map(describe).joined(separator: "; "))

        let rest = """
            [{"number": 5, "title": "Issue five", "user": {"login": "bo"}, "updated_at": "2026-11-04T19:23:54Z", "state": "open"},
             {"number": 6, "title": "PR six", "user": {"login": "cy"}, "updated_at": "2026-11-04T18:00:00Z", "state": "open",
              "pull_request": {"url": "https://api.github.com/repos/acme/tool/pulls/6"}, "draft": true}]
            """
        let restAt = "https://api.github.com/repos/acme/tool/issues"
        let restRows = liveRows(await GitHub.restOutcome(reply(200, restAt, rest), owner: "acme", name: "tool")) ?? []
        record(
            "github: REST rows tell issues from drafts and pull requests, by number, author and last update",
            restRows.map(\.link.absoluteString) == [
                "https://github.com/acme/tool/issues/5", "https://github.com/acme/tool/pull/6",
            ] && restRows.map { $0.state?.rawValue ?? "nil" } == ["open", "draft"]
                && restRows.first?.subtitle == "#5 · bo" && restRows.first?.id == "github:acme/tool#5"
                && restRows.first?.date == Date(timeIntervalSince1970: 1_793_820_234),
            "\(restRows.map { "\($0.link) \($0.subtitle) \($0.date?.timeIntervalSince1970 ?? 0)" })")
        let restBad = await GitHub.restOutcome(reply(200, restAt, "{\"message\": \"x\"}"), owner: "acme", name: "tool")
        let restDown = await GitHub.restOutcome(reply(500, restAt, ""), owner: "acme", name: "tool")
        record(
            "github: REST that isn't a list is unreadable, a server error a network failure",
            liveFailure(restBad) == .unreadable && liveFailure(restDown) == .network)
        let spent = GitHub.searchInstead(
            after: reply(403, restAt, "", ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "1793820652"]))
        let retry = GitHub.searchInstead(after: reply(429, restAt, "", ["retry-after": "30"]))
        let missing = GitHub.searchInstead(after: reply(404, restAt, #"{"message":"Not Found"}"#))
        record(
            "github: a spent anonymous limit searches signed out until its reset; a 404 searches with a session",
            spent?.needsSession == false && spent?.resumes == Date(timeIntervalSince1970: 1_793_820_652)
                && retry?.needsSession == false && retry?.resumes.map { abs($0.timeIntervalSinceNow - 30) < 5 } == true
                && missing?.needsSession == true && missing?.resumes == nil,
            "\(String(describing: spent)) \(String(describing: retry)) \(String(describing: missing))")
        record(
            "github: a 403 with calls left, a server error and a list are read as the REST reply",
            [
                reply(403, restAt, "", ["x-ratelimit-remaining": "12"]), reply(500, restAt, ""), reply(200, restAt, rest),
            ].allSatisfy { GitHub.searchInstead(after: $0) == nil })

        // sources
        let sources: [LiveSource] = [
            .feed(URL(string: "https://blog.selftest.example/feed.xml")!), .gmail(account: 1),
            .github(.teamReviewRequested), .githubRepo(owner: "acme", name: "tool"), .history(host: "notion.so"),
        ]
        let decoded = (try? JSONEncoder().encode(sources)).flatMap { try? JSONDecoder().decode([LiveSource].self, from: $0) }
        record("live sources: a folder's source survives encoding", decoded == sources)
        let later = [#"{"gitlab":{"_0":"x"}}"#, #"{"github":{"_0":"mentioned"}}"#]
        record(
            "live sources: a source or query from a later build fails to decode, never reading as another",
            later.allSatisfy { (try? JSONDecoder().decode(LiveSource.self, from: Data($0.utf8))) == nil }
                && (try? JSONDecoder().decode(LiveSource.self, from: Data(#"{"github":{"_0":"created"}}"#.utf8)))
                    == .github(.created))
        let tab = UUID()
        func preview(_ address: String) -> LiveSource? { LiveSource.preview(for: URL(string: address)!, tab: tab) }
        record(
            "live sources: a preview reads Gmail, iCloud Mail, a GitHub repo or a document site's history, else nothing",
            preview("https://mail.google.com/mail/u/1/#inbox") == .gmail(account: 1)
                && preview("https://www.icloud.com/mail/") == .icloudMail(china: false)
                && preview("https://icloud.com/#mail") == .icloudMail(china: false)
                && preview("https://www.icloud.com.cn/mail/") == .icloudMail(china: true)
                && preview("https://www.icloud.com/photos/") == nil
                && preview("https://mail.google.com/") == .gmail(account: 0)
                && preview("https://mail.google.com") == .gmail(account: 0)
                && preview("https://mail.google.com/mail/u/ada@selftest.example/") == nil
                && preview("https://github.com/acme/tool/issues") == .githubRepo(owner: "acme", name: "tool")
                && preview("https://www.notion.so/Page-1") == .history(host: "www.notion.so")
                && preview("https://chat.selftest.example/") == nil && preview("about:blank") == nil)
        let work = URL(string: "https://outlook.office.com/mail")!
        let personal = URL(string: "https://outlook.live.com/mail/0")!
        let proxied = URL(string: "https://outlook.cloud.microsoft.mcas.ms/mail/ada@selftest.example")!
        let roundTrip = OutlookPage.link(conversation: "AQ+x/y=", base: personal).flatMap(OutlookPage.conversation)
        var calendar = DateComponents()
        calendar.year = 2026
        calendar.month = 4
        calendar.day = 20
        calendar.hour = 17
        calendar.minute = 16
        let monday = Calendar.current.date(from: calendar)
        record(
            "live sources: an Outlook tab on any of its hosts reads under its mailbox's root, and its links round-trip",
            preview("https://outlook.office.com/mail/") == .outlook(tab: tab, base: work)
                && preview("https://outlook.live.com/mail/0/inbox") == .outlook(tab: tab, base: personal)
                && preview("https://outlook.live.com/calendar/view/day") == nil
                && preview("https://outlook.cloud.microsoft.mcas.ms/mail/ada@selftest.example/inbox")
                    == .outlook(tab: tab, base: proxied)
                && preview("https://outlook.selftest.example/mail/") == nil && preview("http://outlook.live.com/mail/0/") == nil
                && roundTrip == "AQ+x/y=" && OutlookPage.conversation(in: work) == nil
                && OutlookPage.date("Mon 4/20/2026 5:16 PM") == monday && OutlookPage.date("Mon 20/04/2026 17:16") == monday
                && OutlookPage.date("Fri 3/4/2026 10:00").map { Calendar.current.component(.month, from: $0) } == 4
                && OutlookPage.date("lun. 20 avr.") == nil
                && preview("https://mail.yahoo.com/n/folders/1") == .webmail(.yahoo, page: URL(string: "https://mail.yahoo.com/n/folders/1")!, tab: tab)
                && preview("https://mail.zoho.com.au/zm/") == .webmail(.zoho, page: URL(string: "https://mail.zoho.com.au/zm/")!, tab: tab)
                && preview("https://app.beta.fastmail.com/mail/") != nil && preview("https://mail.yahoo.example/") == nil,
            "\(String(describing: preview("https://outlook.office.com/mail/"))) \(roundTrip ?? "nil")")
        WebNotifications.shared.recent[tab] = [.init(id: "1", title: "Ping", body: "", date: Date())]
        let documentSites = [
            "https://www.notion.so/Page-1", "https://linear.app/acme/issue/A-1", "https://www.figma.com/file/x",
            "https://acme.atlassian.net/wiki/spaces/X",
        ]
        record(
            "live sources: a tab that posted shows its notifications, except on the document sites",
            documentSites.allSatisfy { preview($0) == .history(host: URL(string: $0)!.host()!) }
                && preview("https://chat.selftest.example/") == .notifications(tab: tab)
                && preview("https://notlinear.app/") == .notifications(tab: tab),
            documentSites.map { String(describing: preview($0)) }.joined(separator: "; "))
        WebNotifications.shared.recent[tab] = nil
    }
}
#endif
