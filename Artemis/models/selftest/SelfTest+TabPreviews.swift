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
    /// hover cards: each site's card from fixtures, which tabs get one, and the dwell, loading, stale
    /// and privacy rules, driven through the real panel with the fetch swapped for fixtures
    static func testTabPreviews(manager: TabManager) async {
        func reply(_ status: Int, _ url: String, _ body: String) -> ProfileFetch.Response {
            ProfileFetch.Response(status: status, url: URL(string: url)!, headers: [:], body: Data(body.utf8))
        }

        // Gmail
        let inbox = "https://mail.google.com/mail/u/0/feed/atom"
        let entries = (1...7).map { i in
            #"<entry><title>Subject \#(i)</title><summary>s</summary><link rel="alternate" "#
                + #"href="https://mail.google.com/mail?account_id=a@selftest.example&amp;message_id=m\#(i)&amp;view=conv" "#
                + #"type="text/html" /><issued>2026-11-04T09:0\#(i):00Z</issued><id>tag:gmail.google.com,2004:\#(i)</id>"#
                + #"<author><name>Sender \#(i)</name><email>s\#(i)@selftest.example</email></author></entry>"#
        }
        let feed =
            #"<?xml version="1.0" encoding="UTF-8"?><feed version="0.3" xmlns="http://purl.org/atom/ns#">"#
            + "<title>Gmail - Inbox</title><fullcount>9</fullcount>" + entries.joined() + "</feed>"
        let gmail = LiveSource.gmail(account: 0)
        let unread = TabPreviewCard(gmail, await Gmail.rows(from: reply(200, inbox, feed)))
        record(
            "previews: a Gmail card is the six newest unread as sender, subject and time, with the count and compose",
            unread?.lines.map(\.title) == (2...7).reversed().map { "Sender \($0)" }
                && unread?.lines.first?.detail == "Subject 7" && unread?.lines.allSatisfy { $0.date != nil } == true
                && unread?.lines.allSatisfy { $0.link.host() == "mail.google.com" } == true
                && unread?.count == "9 unread" && unread?.message == nil && unread?.heading == "Gmail"
                && unread?.compose?.absoluteString == "https://mail.google.com/mail/u/0/#inbox?compose=new",
            "\(unread?.lines.map(\.title) ?? []) \(unread?.count ?? "no count")")
        let empty = TabPreviewCard(
            gmail,
            await Gmail.rows(
                from: reply(200, inbox, #"<feed version="0.3" xmlns="http://purl.org/atom/ns#"><fullcount>0</fullcount></feed>"#)))
        record(
            "previews: an empty inbox says so on two centred lines, with no count",
            empty?.message == "No unread emails!\nYou can rest 😌" && empty?.isAllClear == true
                && empty?.lines.isEmpty == true && empty?.count == nil,
            empty?.message ?? "no card")
        let signedOut = TabPreviewCard(
            gmail, await Gmail.rows(from: reply(200, "https://accounts.google.com/v3/signin/identifier", "<html>Sign in</html>")))
        let down = TabPreviewCard(gmail, .unavailable(.network))
        let loading = TabPreviewCard(gmail, nil)
        record(
            "previews: signed out is its own line, never zero unread; unreachable and loading are plain lines",
            signedOut?.message == "Sign in to Gmail in this profile to see unread email." && signedOut?.count == nil
                && signedOut?.lines.isEmpty == true && down?.message == "Couldn't reach Gmail just now."
                && loading?.message == "Loading…" && loading?.compose != nil,
            [signedOut, down, loading].map { $0?.message ?? "no card" }.joined(separator: " | "))

        // iCloud Mail
        let validated = await ICloudMail.account(
            from: reply(
                200, "https://setup.icloud.com/setup/ws/1/validate",
                #"{"dsInfo":{"dsid":"8123"},"hsaChallengeRequired":false,"webservices":{"mccgateway":{"url":"https://p68-mccgateway.icloud.com:443"}}}"#))
        let elsewhere = await ICloudMail.account(
            from: reply(
                200, "https://setup.icloud.com/setup/ws/1/validate",
                #"{"dsInfo":{"dsid":"8123"},"webservices":{"mccgateway":{"url":"https://mail.selftest.example"}}}"#))
        let noToken = ICloudMail.refusal(
            reply(421, "https://setup.icloud.com/setup/ws/1/validate", #"{"success":false,"error":"Missing X-APPLE-WEBAUTH-TOKEN cookie"}"#))
        let noOrigin = ICloudMail.refusal(
            reply(421, "https://setup.icloud.com/setup/ws/1/validate", #"{"error":"Invalid or missing Origin header"}"#))
        let challenged = ICloudMail.refusal(
            reply(200, "https://setup.icloud.com/setup/ws/1/validate", #"{"hsaChallengeRequired":true}"#))
        var outcomes = ""
        for outcome in [noToken, noOrigin, challenged] {
            switch outcome {
            case .needsSignIn: outcomes += "signIn "
            case .unavailable(let failure): outcomes += "\(failure) "
            case .rows: outcomes += "rows "
            }
        }
        record(
            "previews: iCloud's validate names the account's own mail host; a missing token is signed out, "
                + "a missing Origin is our fault",
            validated?.dsid == "8123" && validated?.gateway.host() == "p68-mccgateway.icloud.com" && elsewhere == nil
                && outcomes == "signIn unreadable signIn ",
            "\(validated.map { "\($0.dsid) \($0.gateway)" } ?? "nil") \(outcomes)")
        let threads = """
            {"threadList":[
             {"threadId":"T-1_a","timestamp":1793000000000,"senders":["\\"Ada Lovelace\\" <ada@selftest.example>"],"subject":"Engines","flags":[]},
             {"threadId":"T2","timestamp":1792990000000,"senders":["bo@selftest.example"],"subject":"Seen one","flags":["\\\\Seen"]},
             {"threadId":"T+3","timestamp":1792980000000,"senders":["<cy@selftest.example>"],"flags":["\\\\Flagged"]}],
             "folderStatus":{"unseenUndeletedMessages":4}}
            """
        let icloud = LiveSource.icloudMail(china: false)
        let found = "https://p68-mccgateway.icloud.com/mailws2/v1/thread/search"
        let icloudCard = TabPreviewCard(icloud, await ICloudMail.rows(from: reply(200, found, threads), domain: "icloud.com"))
        record(
            "previews: an iCloud Mail card is the unread threads as sender, subject and time, with the count and no compose",
            icloudCard?.heading == "iCloud Mail" && icloudCard?.lines.map(\.title) == ["Ada Lovelace", "cy@selftest.example"]
                && icloudCard?.lines.map(\.detail) == ["Engines", "No subject"]
                && icloudCard?.lines.map(\.link.absoluteString)
                    == ["https://www.icloud.com/mail/open?id=T-1_a", "https://www.icloud.com/mail/"]
                && icloudCard?.lines.first?.date == Date(timeIntervalSince1970: 1_793_000_000)
                && icloudCard?.count == "4 unread" && icloudCard?.compose == nil,
            "\(icloudCard?.lines.map { "\($0.title) / \($0.detail) / \($0.link)" } ?? []) \(icloudCard?.count ?? "no count")")
        let icloudEmpty = TabPreviewCard(
            icloud,
            await ICloudMail.rows(
                from: reply(200, found, #"{"threadList":[],"folderStatus":{"unseenUndeletedMessages":0}}"#), domain: "icloud.com"))
        let icloudOut = TabPreviewCard(icloud, await ICloudMail.rows(from: reply(403, found, ""), domain: "icloud.com"))
        record(
            "previews: an empty iCloud inbox is all clear, and a refused search asks for sign-in",
            icloudEmpty?.isAllClear == true && icloudEmpty?.count == nil
                && icloudOut?.message == "Sign in to iCloud Mail in this profile to see unread email.",
            [icloudEmpty, icloudOut].map { $0?.message ?? "no card" }.joined(separator: " | "))

        // Outlook, read off a page shaped like Outlook's own
        let outlookPage = manager.newTab(url: nil, select: false)
        let mailbox = URL(string: "https://outlook.live.com/mail/0")!
        let folders =
            #"<div role="tree"><div role="treeitem" id="favoritesRoot" aria-level="1" data-folder-name="favorites">Favorites</div>"#
            + #"<div role="treeitem" aria-level="2" data-folder-name="inbox" title="Inbox - 50 items (9 unread)"><span>Inbox</span><span>9</span><span class="screenReaderOnly">unread</span></div>"#
            + #"<div role="treeitem" id="primaryMailboxRoot_ada" aria-level="1" data-folder-name="ada@selftest.example">ada</div>"#
            + #"<div role="treeitem" aria-level="2" data-folder-name="inbox" title="Inbox - 42 items (3 unread)"><span>Inbox</span><span>3</span><span class="screenReaderOnly">unread</span></div>"#
            + #"<div role="treeitem" aria-level="2" data-folder-name="sentitems" title="Sent Items - 7 items"><span>Sent Items</span></div>"#
            + #"<div role="treeitem" id="primaryMailboxRoot_bo" aria-level="1" data-folder-name="bo@selftest.example">bo</div>"#
            + #"<div role="treeitem" aria-level="2" data-folder-name="inbox" title="Inbox - 8 items (7 unread)"><span>Inbox</span><span>7</span><span class="screenReaderOnly">unread</span></div></div>"#
        func message(_ id: String, _ label: String, _ sender: String, _ subject: String, _ when: String?, bold: Bool = false, button: Bool = false)
            -> String
        {
            #"<div role="option" data-convid="\#(id)" aria-label="\#(label)">"#
                + (button ? #"<button title="Mark as read">o</button>"# : "")
                + #"<div><span title="\#(sender.lowercased())@selftest.example""# + (bold ? #" style="font-weight:600""# : "")
                + ">\(sender)</span></div><div><span>\(subject)</span>"
                + (when.map { #"<span title="\#($0)">time</span>"# } ?? "") + "</div><div><span>preview</span></div></div>"
        }
        let outlookHTML =
            "<html><body>" + folders + #"<div role="listbox" aria-label="Message list">"#
            + message("AQ+one/=", "Unread Ada Engines", "Ada", "Engines", "Mon 4/20/2026 5:16 PM")
            + message("two", "Bo Seen", "Bo", "Seen", "Mon 4/20/2026 4:00 PM")
            + message("three", "Cy Hello", "Cy", "Hello", "Mon 20/04/2026 15:00", bold: true)
            + message("four", "Di Later", "Di", "Later", nil, button: true)
            + #"<div role="option" data-convid="five" aria-label="Unread Ed Solo"><div><span title="ed@selftest.example">Ed</span> "#
            + #"<span>Solo</span> <span title="Mon 4/20/2026 3:00 PM">3:00 PM</span></div></div>"#
            + "</div><script>document.querySelectorAll('[role=option]').forEach(r => r.addEventListener('click', "
            + "() => document.body.dataset.opened = r.dataset.convid));</script></body></html>"
        outlookPage.webView.loadHTMLString(outlookHTML, baseURL: URL(string: "https://outlook.live.com/mail/0/inbox")!)
        await settle { !outlookPage.webView.isLoading && outlookPage.webView.url != nil }
        let outlook = LiveSource.outlook(tab: outlookPage.id, base: mailbox)
        let outlookCard = TabPreviewCard(outlook, await OutlookPage.unread(in: outlookPage, base: mailbox))
        record(
            "previews: an Outlook card reads the page's unread rows by label, button or weight, and the account's own Inbox count",
            outlookCard?.heading == "Outlook" && outlookCard?.lines.map(\.title) == ["Ada", "Cy", "Di", "Ed"]
                && outlookCard?.lines.map(\.detail) == ["Engines", "Hello", "Later", "Solo"]
                && outlookCard?.lines.first?.link.absoluteString == "https://outlook.live.com/mail/0/inbox/id/AQ%2Bone%2F%3D"
                && outlookCard?.lines.map { $0.date != nil } == [true, true, false, true]
                && outlookCard?.count == "3 unread"
                && outlookCard?.compose?.absoluteString == "https://outlook.live.com/mail/0/deeplink/compose",
            "\(outlookCard?.lines.map { "\($0.title) / \($0.detail)" } ?? []) \(outlookCard?.count ?? "no count") "
                + (outlookCard?.message ?? ""))
        let clicked = await OutlookPage.select("AQ+one/=", in: outlookPage)
        let opened = try? await outlookPage.webView.evaluateJavaScript("document.body.dataset.opened || ''") as? String
        let missing = await OutlookPage.select("gone", in: outlookPage)
        record(
            "previews: an Outlook line opens by clicking its row in the page, and a row not drawn isn't clicked",
            clicked && opened == "AQ+one/=" && !missing, "\(clicked) \(opened ?? "nil") \(missing)")
        func outlookRead(_ html: String, at address: String) async -> LiveOutcome {
            outlookPage.webView.loadHTMLString(html, baseURL: URL(string: address)!)
            await settle { !outlookPage.webView.isLoading && outlookPage.webView.url?.absoluteString == address }
            return await OutlookPage.unread(in: outlookPage, base: OutlookPage.base(of: URL(string: address)!)!)
        }
        let second = TabPreviewCard(outlook, await outlookRead(outlookHTML, at: "https://outlook.office.com/mail/bo@selftest.example/inbox"))
        let elsewhereCard = TabPreviewCard(outlook, await outlookRead(outlookHTML, at: "https://outlook.live.com/mail/0/sentitems"))
        let scrolled = ["AQ+one/=", "two", "three", "four", "five"].enumerated().reduce(outlookHTML) { html, row in
            html.replacingOccurrences(
                of: #"data-convid="\#(row.element)""#, with: #"data-convid="\#(row.element)" aria-posinset="\#(row.offset + 5)""#)
        }
        let scrolledCard = TabPreviewCard(outlook, await outlookRead(scrolled, at: "https://outlook.live.com/mail/0/inbox"))
        let treeless = TabPreviewCard(
            outlook,
            await outlookRead(
                "<html><body><div role=\"listbox\">" + message("two", "Bo Seen", "Bo", "Seen", nil) + "</div></body></html>",
                at: "https://outlook.live.com/mail/0/"))
        record(
            "previews: an Outlook card counts the route's own account, reads a list only from its top, and never "
                + "calls an inbox it can't count all clear",
            second?.count == "7 unread" && elsewhereCard?.count == nil
                && elsewhereCard?.message == "Open the Inbox in this tab to see unread email."
                && scrolledCard?.lines.isEmpty == true && scrolledCard?.count == "3 unread"
                && scrolledCard?.message == "Open this tab to see them."
                && treeless?.isAllClear == false && treeless?.message == "Open the Inbox in this tab to see unread email.",
            [second?.count, elsewhereCard?.message, scrolledCard?.message, treeless?.message].map { $0 ?? "nil" }
                .joined(separator: " | "))

        // shown while its card reads it: the page keeps WebKit's occlusion throttling afterwards
        let lateList = (try? JSONSerialization.data(withJSONObject: [outlookHTML])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        outlookPage.webView.loadHTMLString(
            "<html><body><script>setTimeout(() => { document.body.innerHTML = \(lateList)[0] }, 1200)</script></body></html>",
            baseURL: URL(string: "https://outlook.live.com/mail/0/inbox")!)
        await settle { !outlookPage.webView.isLoading && outlookPage.webView.url != nil }
        let shownBefore = manager.selectedTabID
        let reading = Task { await OutlookPage.unread(in: outlookPage, base: mailbox) }
        await settle { outlookPage.webView.window != nil }
        manager.selectedTabID = outlookPage.id
        let browser = BrowserWindows.shared.window(of: manager)
        await settle { outlookPage.webView.window === browser }
        _ = await reading.value
        let occludes = outlookPage.webView.spiValue(forKey: "_windowOcclusionDetectionEnabled") as? Bool ?? true
        manager.selectedTabID = shownBefore
        record(
            "previews: an Outlook tab shown while its card reads keeps occlusion throttling",
            outlookPage.webView.window === browser && occludes,
            "in the window \(outlookPage.webView.window === browser), throttled \(occludes)")
        manager.close(outlookPage)

        // the other webmail, from each service's own reply shapes
        let yahooBody = """
            {"result":{"responses":[
             {"id":"GetFolders","response":{"result":{"folders":[
              {"id":"1","types":["INBOX"],"unread":3,"acctId":"1"},{"id":"9","types":["INBOX"],"unread":5,"acctId":"2"},
              {"id":"2","types":["SENT"],"unread":0,"acctId":"1"}]}}},
             {"id":"GetMessages","response":{"result":{"messages":[
              {"id":"m1","conversationId":"c1","flags":{"read":false},"folder":{"id":"1","types":["INBOX"]},
               "headers":{"subject":"Hello","from":[{"name":"Ada","email":"ada@selftest.example"}],"date":1793000000}},
              {"id":"m2","conversationId":"c1","flags":{"read":false},"folder":{"id":"1","types":["INBOX"]},
               "headers":{"subject":"Again","from":[{"name":"Ada"}],"date":1792990000}},
              {"id":"m3","conversationId":"c3","flags":{"read":true},"folder":{"id":"1","types":["INBOX"]},
               "headers":{"subject":"Read","from":[{"name":"Bo"}],"date":1}},
              {"id":"m4","conversationId":"c4","flags":{"read":false},"folder":{"id":"5","types":["ARCHIVE"]},
               "headers":{"subject":"Archived","from":[{"name":"Cy"}],"date":1}}]}}}]}}
            """
        let batch = "https://mail.yahoo.com/ws/v3/batch"
        let yahooPage = URL(string: "https://mail.yahoo.com/n/folders/1")!
        let yahoo = LiveSource.webmail(.yahoo, page: yahooPage, tab: UUID())
        let yahooCard = TabPreviewCard(
            yahoo,
            Webmail.ymailOutcome(from: reply(200, batch, yahooBody)) {
                URL(string: "https://mail.yahoo.com/n/folders/1/messages/\($0["conversationId"] as? String ?? "")")
            })
        let hugeBody = #"{"result":{"responses":[{"id":"GetFolders","response":{"result":{"folders":["#
            + #"{"id":"1","types":["INBOX"],"unread":9223372036854775807},{"id":"3","types":["INBOX"],"unread":9223372036854775807}]}}}]}}"#
        var hugeTotal: Int?
        if case .rows(_, let total) = Webmail.ymailOutcome(from: reply(200, batch, hugeBody), link: { _ in nil }) { hugeTotal = total }
        record("previews: a Yahoo reply with absurd unread counts adds up without overflowing", hugeTotal == 2_000_000,
            "\(String(describing: hugeTotal))")
        let yahooOut = TabPreviewCard(
            yahoo, Webmail.ymailOutcome(from: reply(200, batch, #"{"result":{"responses":[{"httpCode":401}]}}"#)) { _ in nil })
        record(
            "previews: a Yahoo card is the unread Inbox conversations once each, counting only the account's own Inbox",
            yahooCard?.heading == "Yahoo Mail" && yahooCard?.lines.map(\.title) == ["Ada"]
                && yahooCard?.lines.first?.detail == "Hello" && yahooCard?.count == "3 unread"
                && yahooCard?.lines.first?.link.absoluteString == "https://mail.yahoo.com/n/folders/1/messages/c1"
                && yahooCard?.compose != nil
                && yahooOut?.message == "Sign in to Yahoo Mail in this profile to see unread email.",
            "\(yahooCard?.lines.map { "\($0.title)/\($0.detail)" } ?? []) \(yahooCard?.count ?? "no count") \(yahooOut?.message ?? "")")

        let protonPage = URL(string: "https://mail.proton.me/u/1/inbox")!
        let protonCard = TabPreviewCard(
            .webmail(.proton, page: protonPage, tab: UUID()),
            Webmail.protonOutcome(
                count: reply(200, "https://mail.proton.me/api/mail/v4/messages/count",
                    #"{"Counts":[{"LabelID":"0","Unread":4},{"LabelID":"5","Unread":9}]}"#),
                list: reply(200, "https://mail.proton.me/api/mail/v4/messages",
                    #"{"Messages":[{"ID":"p1","ConversationID":"conv1","Subject":"Hi","Sender":{"Name":"","Address":"eve@selftest.example"},"Time":1793000000}]}"#),
                page: protonPage))
        record(
            "previews: a Proton card links into the tab's own account, falling back to the sender's address",
            protonCard?.heading == "Proton Mail" && protonCard?.lines.map(\.title) == ["eve@selftest.example"]
                && protonCard?.lines.first?.link.absoluteString == "https://mail.proton.me/u/1/inbox/conv1"
                && protonCard?.count == "4 unread"
                && protonCard?.compose?.absoluteString == "https://mail.proton.me/u/1/inbox#mailto=mailto:",
            "\(protonCard?.lines.map { "\($0.title) \($0.link)" } ?? []) \(protonCard?.count ?? "no count")")

        func cookie(_ name: String, _ domain: String, _ path: String = "/api/") -> HTTPCookie? {
            HTTPCookie(properties: [.name: name, .value: "v", .domain: domain, .path: path])
        }
        let protonJar = [
            cookie("AUTH-mine", "mail.proton.me"), cookie("AUTH-account", "account.proton.me"),
            cookie("AUTH-planted", "xproton.me"), cookie("AUTH-elsewhere", "mail.proton.me", "/assets/"),
            cookie("REFRESH-mine", "mail.proton.me"),
        ].compactMap { $0 }
        record(
            "previews: a Proton card signs with mail.proton.me's own API sessions, never a lookalike domain's",
            Webmail.protonSessions(in: protonJar) == ["mine"], "\(Webmail.protonSessions(in: protonJar))")

        let heyBody = """
            {"box":{"postings":[
             {"id":11,"name":"Lunch?","seen":false,"creator":{"name":"Fay"},"app_url":"https://app.hey.com/topics/11","active_at":"2026-11-05T10:00:00Z"},
             {"id":12,"name":"Old","seen":true,"app_url":"https://app.hey.com/topics/12"},
             {"id":13,"name":"Bubbled","bubbled_up":true,"app_url":"https://app.hey.com/topics/13"}]}}
            """
        let hey = LiveSource.webmail(.hey, page: URL(string: "https://app.hey.com/imbox")!, tab: UUID())
        let heyCard = TabPreviewCard(hey, Webmail.heyOutcome(from: reply(200, "https://app.hey.com/imbox.json", heyBody)))
        let heyOut = TabPreviewCard(hey, Webmail.heyOutcome(from: reply(200, "https://app.hey.com/sign_in", "<html></html>")))
        record(
            "previews: a HEY card is what's new for you, never the seen or bubbled up, and a sign-in page is signed out",
            heyCard?.lines.map(\.title) == ["Fay"] && heyCard?.lines.first?.detail == "Lunch?"
                && heyCard?.lines.first?.date != nil && heyCard?.count == "1 unread"
                && heyOut?.message == "Sign in to HEY in this profile to see unread email.",
            "\(heyCard?.lines.map(\.title) ?? []) \(heyCard?.count ?? "no count") \(heyOut?.message ?? "")")

        let fastPage = URL(string: "https://app.fastmail.com/mail/Inbox/?u=abc123")!
        let fastCard = TabPreviewCard(
            .webmail(.fastmail, page: fastPage, tab: UUID()),
            Webmail.fastmailOutcome(
                counts: reply(200, "https://api.fastmail.com/jmap/api/",
                    #"{"methodResponses":[["Mailbox/query",{"ids":["mb1"]},"q"],["Mailbox/get",{"list":[{"id":"mb1","unreadEmails":2}]},"m"]]}"#),
                list: reply(200, "https://api.fastmail.com/jmap/api/",
                    #"{"methodResponses":[["Email/query",{"ids":["e1"]},"q"],["Email/get",{"list":[{"id":"e1","threadId":"t1","subject":"Plans","from":[{"name":"Gus","email":"gus@selftest.example"}],"receivedAt":"2026-11-05T09:00:00Z"}]},"g"]]}"#),
                page: fastPage))
        record(
            "previews: a Fastmail card opens a message in the tab's own account and composes there",
            fastCard?.lines.map(\.title) == ["Gus"] && fastCard?.count == "2 unread"
                && fastCard?.lines.first?.link.absoluteString == "https://app.fastmail.com/mail/Inbox/t1.e1?u=abc123"
                && fastCard?.compose?.absoluteString == "https://app.fastmail.com/mail/compose?u=abc123",
            "\(fastCard?.lines.map { "\($0.title) \($0.link)" } ?? []) \(fastCard?.count ?? "no count")")

        let zoho = LiveSource.webmail(.zoho, page: URL(string: "https://mail.zoho.eu/zm/")!, tab: UUID())
        let zohoCard = TabPreviewCard(zoho, .rows([], total: Webmail.zohoCount(title: "(6,736) - Inbox - Zoho Mail (a@selftest.example)")))
        record(
            "previews: Zoho's count comes off its title on the Inbox alone, and a card asks to open the tab for the mail itself",
            Webmail.zohoCount(title: "Inbox - Zoho Mail (a@selftest.example)") == 0 && Webmail.zohoCount(title: "Gmail") == nil
                && Webmail.zohoCount(title: "Sent - Zoho Mail (a@selftest.example)") == nil
                && Webmail.zohoCount(title: "(12) - Newsletters - Zoho Mail (a@selftest.example)") == nil
                && zohoCard?.count == "6736 unread" && zohoCard?.message == "Open this tab to see them.",
            "\(zohoCard?.count ?? "no count") \(zohoCard?.message ?? "")")

        // GitHub
        let rest = """
            [{"number": 5, "title": "Issue five", "user": {"login": "bo"}, "updated_at": "2026-11-04T19:23:54Z", "state": "open"},
             {"number": 6, "title": "PR six", "user": {"login": "cy"}, "updated_at": "2026-11-04T18:00:00Z", "state": "open",
              "pull_request": {"url": "https://api.github.com/repos/acme/tool/pulls/6"}, "draft": true}]
            """
        let repo = LiveSource.githubRepo(owner: "acme", name: "tool")
        let repoCard = TabPreviewCard(
            repo,
            await GitHub.restOutcome(
                reply(200, "https://api.github.com/repos/acme/tool/issues", rest), owner: "acme", name: "tool"))
        record(
            "previews: a repo card lists open issues and pull requests by number, title, author and update",
            repoCard?.heading == "acme/tool" && repoCard?.lines.map(\.title) == ["Issue five", "PR six"]
                && repoCard?.lines.map(\.detail) == ["#5 · bo", "#6 · cy · draft"]
                && repoCard?.lines.map { $0.symbol ?? "" } == ["smallcircle.filled.circle", "arrow.triangle.pull"]
                && repoCard?.lines.allSatisfy { $0.date != nil } == true && repoCard?.compose == nil,
            "\(repoCard?.lines.map { "\($0.title) \($0.detail)" } ?? [])")
        let quiet = TabPreviewCard(repo, .rows([], total: nil))
        let repoSignIn = TabPreviewCard(repo, .needsSignIn)
        let throttled = TabPreviewCard(repo, .unavailable(.rateLimited))
        record(
            "previews: nothing open, a signed-out private repo and a spent limit are plain lines",
            quiet?.message == "No open issues or pull requests."
                && repoSignIn?.message == "Sign in to GitHub in this profile to see this repository."
                && throttled?.message == "GitHub is busy. Try again in a minute.",
            [quiet, repoSignIn, throttled].map { $0?.message ?? "no card" }.joined(separator: " | "))

        // recent pages and notifications
        let now = Date()
        let notion = LiveSource.history(host: "www.notion.so")
        let pages = [LiveRow(id: "p", title: "Roadmap", link: URL(string: "https://www.notion.so/Roadmap-1"), date: now)]
            .compactMap { $0 }
        let pagesCard = TabPreviewCard(notion, .rows(pages, total: nil))
        record(
            "previews: a document site's card is its recent pages under the site's name; with none there is no card",
            pagesCard?.heading == "notion.so" && pagesCard?.lines.map(\.title) == ["Roadmap"]
                && TabPreviewCard(notion, .rows([], total: nil)) == nil)
        let pings = LiveSource.notifications(tab: UUID())
        let pinged = [
            LiveRow(id: "n", title: "New message", subtitle: "from Ada", link: URL(string: "https://chat.selftest.example/"), date: now)
        ].compactMap { $0 }
        let pingCard = TabPreviewCard(pings, .rows(pinged, total: nil))
        record(
            "previews: a notifications card is each one's title and body; with none there is no card",
            pingCard?.lines.first?.title == "New message" && pingCard?.lines.first?.detail == "from Ada"
                && TabPreviewCard(pings, .rows([], total: nil)) == nil)
        record(
            "previews: a refused space makes no card, and nor does a folder's feed or query",
            [gmail, repo, notion, pings].allSatisfy { TabPreviewCard($0, .unavailable(.refused)) == nil }
                && TabPreviewCard(.feed(URL(string: "https://blog.selftest.example/feed.xml")!), .rows(pinged, total: nil)) == nil
                && TabPreviewCard(.github(.created), .rows(pinged, total: nil)) == nil)
        let month = now - 30 * 86400
        record(
            "previews: times read now, minutes, hours and days, then the date",
            [now, now - 12 * 60, now - 3 * 3600, now - 2 * 86400].map { TabPreviewCard.age(of: $0, now: now) }
                == ["now", "12m", "3h", "2d"]
                && TabPreviewCard.age(of: month, now: now) == month.formatted(.dateTime.day().month(.abbreviated)))

        // which tabs get a card
        let space = Space(name: "Previews", icon: "star")
        let chat = BrowserTab(restoring: URL(string: "https://chat.selftest.example/")!, pinned: true)
        let docs = BrowserTab(restoring: URL(string: "https://www.notion.so/Roadmap-1")!, pinned: true)
        let mail = BrowserTab(restoring: URL(string: "https://mail.google.com/mail/u/1/#inbox")!, pinned: true)
        let code = BrowserTab(restoring: URL(string: "https://github.com/acme/tool")!, pinned: true)
        let plain = BrowserTab(restoring: URL(string: "https://plain.selftest.example/")!, pinned: true)
        let loose = BrowserTab(restoring: URL(string: "https://chat.selftest.example/loose")!, pinned: false)
        space.tabs = [chat, docs, mail, code, plain, loose]
        space.normalizeTree()
        manager.spaces.append(space)
        let favourite = BrowserTab(restoring: URL(string: "https://favourite.selftest.example/")!, pinned: false)
        favourite.isEssential = true
        manager.essentials.append(favourite)
        WebNotifications.shared.recent[chat.id] = [.init(id: "1", title: "New message", body: "from Ada", date: now)]
        WebNotifications.shared.recent[loose.id] = [.init(id: "2", title: "Loose", body: "", date: now)]
        WebNotifications.shared.recent[favourite.id] = [.init(id: "4", title: "Favourite", body: "", date: now)]
        let defaults = UserDefaults.standard
        let switches = [TabPreviewCard.enabledKey] + TabPreviewCard.Kind.allCases.map(\.storageKey)
        let saved = switches.map { defaults.object(forKey: $0) }
        for key in switches { defaults.removeObject(forKey: key) }
        func source(_ tab: BrowserTab, in window: TabManager? = nil) -> LiveSource? {
            TabPreviews.source(for: tab, in: window ?? manager)?.source
        }
        record(
            "previews: pinned tabs and favourites get a card; a loose tab, or a site with nothing to show, gets none",
            source(chat) == .notifications(tab: chat.id) && source(docs) == .history(host: "www.notion.so")
                && source(mail) == .gmail(account: 1) && source(code) == .githubRepo(owner: "acme", name: "tool")
                && source(favourite) == .notifications(tab: favourite.id) && source(plain) == nil && source(loose) == nil,
            [chat, docs, mail, code, favourite, plain, loose].map { String(describing: source($0)) }
                .joined(separator: "; "))
        let folder = TabFolder(name: "Live")
        folder.live = LiveFolder(sources: [.github(.created)])
        folder.live?.items[code.id] = LiveItemData(
            tab: code.id, id: "1", link: URL(string: "https://github.com/acme/tool")!, title: "Tool", unread: false,
            opened: false)
        space.folders.append(folder)
        let asItem = source(code)
        space.folders.removeAll { $0 === folder }
        record(
            "previews: an item in a live folder gets no card, so no card line loads into the folder's tab",
            asItem == nil && source(code) == .githubRepo(owner: "acme", name: "tool"), String(describing: asItem))
        defaults.set(false, forKey: TabPreviewCard.Kind.notifications.storageKey)
        let oneOff = source(chat) == nil && source(docs) != nil && source(mail) != nil
        defaults.set(false, forKey: TabPreviewCard.enabledKey)
        let allOff = [chat, docs, mail, code, favourite].allSatisfy { source($0) == nil }
        defaults.removeObject(forKey: TabPreviewCard.Kind.notifications.storageKey)
        defaults.removeObject(forKey: TabPreviewCard.enabledKey)
        record(
            "previews: a site's switch and the master switch turn cards off, and both start on",
            oneOff && allOff && source(chat) != nil && TabPreviewCard.isEnabled
                && TabPreviewCard.Kind.allCases.allSatisfy(\.isOn))

        let incognito = makeIncognito(from: manager)
        let hidden = BrowserTab(
            restoring: URL(string: "https://chat.selftest.example/")!, pinned: true,
            dataStore: incognito.dataStore(for: incognito.currentSpace))
        incognito.currentSpace.tabs.append(hidden)
        WebNotifications.shared.recent[hidden.id] = [.init(id: "3", title: "Private", body: "", date: now)]
        let scout = TabManager(core: manager.core, kind: .scout)
        scout.openScoutSpace(like: space)
        let glimpse = BrowserTab(restoring: URL(string: "https://www.notion.so/Glimpse")!, pinned: true)
        scout.currentSpace.tabs.append(glimpse)
        space.requiresUnlock = true
        let lockedNone = SpaceLock.shared.isLocked(space) && [chat, docs, mail].allSatisfy { source($0) == nil }
        space.requiresUnlock = false
        record(
            "previews: incognito, Scout and locked tabs get no card",
            lockedNone && hidden.isPrivate && source(hidden, in: incognito) == nil && source(hidden) == nil
                && source(glimpse, in: scout) == nil && source(chat) != nil)

        // the dwell, the panel, and what a fetch may still show
        let previews = TabPreviews.shared
        let fetch = previews.load
        final class Calls { var ages: [TimeInterval] = [] }
        let calls = Calls()
        let mailRows = [
            LiveRow(id: "m", title: "Hello", subtitle: "Ada", link: URL(string: "https://mail.google.com/mail?message_id=m"), date: now)
        ].compactMap { $0 }
        previews.load = { source, space, age in
            calls.ages.append(age)
            guard case .gmail = source else { return await fetch(source, space, age) }
            // like the real fetch, a dwell cancelled mid-load doesn't stop it
            await Task { try? await Task.sleep(for: .milliseconds(900)) }.value
            return .rows(mailRows, total: 3)
        }
        let screen = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let mouse = NSEvent.mouseLocation
        let row = CGRect(
            x: mouse.x < screen.midX ? screen.maxX - 540 : screen.minX + 20,
            y: mouse.y < screen.midY ? screen.maxY - 60 : screen.minY + 320, width: 200, height: 32)
        let place = TabPreviews.Place(row: row, edge: row.maxX + 12)
        func panelUp() -> Bool {
            NSApp.windows.contains { $0.isVisible && $0.contentView is NSHostingView<TabPreviewCardView> }
        }
        let tip = TooltipState.Active(
            id: UUID(), text: "tip", keys: [], anchor: .zero, cursor: .zero, style: .cursor,
            windowNumber: BrowserWindows.shared.window(of: manager)?.windowNumber ?? 0)

        previews.enter(chat, in: manager) { place }
        try? await Task.sleep(for: .milliseconds(350))
        let early = previews.shown == nil && calls.ages.isEmpty && !panelUp()
        await settle(.seconds(2)) { previews.shown != nil }
        manager.tooltipState.show(tip)
        record(
            "previews: a card waits out the dwell, then shows the tab's card in its own panel in place of the tooltip",
            early && previews.shown?.tab == chat.id && previews.shown?.card.lines.first?.title == "New message"
                && panelUp() && manager.tooltipState.isSuppressed && manager.tooltipState.active == nil,
            "early \(early) shown \(previews.shown?.card.heading ?? "none") panel \(panelUp())")
        record(
            "previews: a card asks for its source's result at most a minute old",
            calls.ages == [TabPreviews.maxAge] && TabPreviews.maxAge == 60, "\(calls.ages)")
        previews.leave(chat.id)
        try? await Task.sleep(for: .milliseconds(120))
        let held = previews.shown != nil
        await settle(.seconds(2)) { previews.shown == nil }
        record(
            "previews: leaving keeps the card a moment, then takes it down and gives the tooltip back",
            held && previews.shown == nil && !panelUp() && !manager.tooltipState.isSuppressed)

        previews.enter(chat, in: manager) { place }
        await settle(.seconds(2)) { previews.shown != nil }
        let wasUp = previews.shown?.tab == chat.id
        NSApp.windows.first { $0.contentView is NSHostingView<TabPreviewCardView> }?.orderOut(nil)
        await settle(.seconds(1)) { previews.shown == nil }
        record(
            "previews: a card hidden with the app or its window goes, though the pointer never left its row",
            wasUp && previews.shown == nil && !manager.tooltipState.isSuppressed,
            "up \(wasUp) shown \(previews.shown?.card.heading ?? "none")")
        previews.leave(chat.id)

        if let window = BrowserWindows.shared.window(of: manager) {
            let middle = CGRect(x: row.minX, y: window.frame.midY - 16, width: 200, height: 32)
            previews.enter(chat, in: manager) { TabPreviews.Place(row: middle, edge: middle.maxX + 12) }
            await settle(.seconds(2)) { previews.shown != nil }
            let card = NSApp.windows.first { $0.isVisible && $0.contentView is NSHostingView<TabPreviewCardView> }?.frame
            record(
                "previews: a card sits centred on its row, as a folder's peek does",
                card.map { abs($0.midY - middle.midY) < 1 } == true, "card \(card ?? .zero) row \(middle)")
            previews.leave(chat.id)
            previews.dismiss()
        }

        calls.ages = []
        previews.enter(docs, in: manager) { place }
        try? await Task.sleep(for: .milliseconds(300))
        previews.leave(docs.id)
        try? await Task.sleep(for: .milliseconds(600))
        record(
            "previews: leaving before the dwell ends fetches nothing and shows nothing",
            previews.shown == nil && calls.ages.isEmpty)

        previews.enter(mail, in: manager) { place }
        await settle(.seconds(2)) { previews.shown?.card.message == "Loading…" }
        let wasLoading = previews.shown?.card.message == "Loading…" && panelUp()
        await settle(.seconds(2)) { previews.shown?.card.lines.isEmpty == false }
        record(
            "previews: a slow fetch shows a loading line, then its rows",
            wasLoading && previews.shown?.card.count == "3 unread" && previews.shown?.card.lines.first?.title == "Ada")
        previews.leave(mail.id)
        previews.dismiss()

        previews.enter(mail, in: manager) { place }
        try? await Task.sleep(for: .milliseconds(750))
        previews.leave(mail.id)
        previews.enter(chat, in: manager) { place }
        await settle(.seconds(2)) { previews.shown?.tab == chat.id }
        try? await Task.sleep(for: .milliseconds(1000))
        record(
            "previews: a result that lands after the pointer moved on is dropped",
            previews.shown?.tab == chat.id && previews.shown?.card.kind == .notifications,
            previews.shown?.card.heading ?? "none")
        previews.leave(chat.id)
        previews.dismiss()

        calls.ages = []
        space.requiresUnlock = true
        previews.enter(mail, in: manager) { place }
        try? await Task.sleep(for: .milliseconds(1000))
        space.requiresUnlock = false
        record(
            "previews: a locked tab shows no card and fetches nothing",
            previews.shown == nil && calls.ages.isEmpty && !panelUp(), "\(calls.ages)")
        previews.leave(mail.id)
        previews.enter(hidden, in: incognito) { place }
        try? await Task.sleep(for: .milliseconds(1000))
        record(
            "previews: an incognito tab shows no card and fetches nothing",
            previews.shown == nil && calls.ages.isEmpty && !panelUp(), "\(calls.ages)")
        previews.leave(hidden.id)

        previews.enter(mail, in: manager) { place }
        try? await Task.sleep(for: .milliseconds(300))
        defaults.set(false, forKey: TabPreviewCard.Kind.gmail.storageKey)
        try? await Task.sleep(for: .milliseconds(700))
        let offInDwell = previews.shown == nil && calls.ages.isEmpty
        defaults.removeObject(forKey: TabPreviewCard.Kind.gmail.storageKey)
        previews.leave(mail.id)
        previews.enter(mail, in: manager) { place }
        await settle(.seconds(2)) { previews.shown?.card.message == "Loading…" }
        let loadingUp = previews.shown?.tab == mail.id
        defaults.set(false, forKey: TabPreviewCard.enabledKey)
        await settle(.seconds(2)) { previews.shown == nil }
        defaults.removeObject(forKey: TabPreviewCard.enabledKey)
        record(
            "previews: a card switched off during the dwell fetches nothing, and one switched off while loading goes",
            offInDwell && loadingUp && previews.shown == nil && !panelUp(),
            "dwell \(offInDwell) loading \(loadingUp) shown \(previews.shown?.card.heading ?? "none")")
        previews.leave(mail.id)

        let home = manager.currentSpace, wasSelected = manager.selectedTabID
        manager.isCommandBarVisible = false
        manager.selectSpace(space, animatePosition: false)
        manager.selectedTabID = loose.id
        await testPreviewWatch(manager: manager, space: space, home: home, rest: loose)
        let bodies = await Bench.bodies {
            for round in 0..<6 {
                manager.selectedTabID = round.isMultiple(of: 2) ? plain.id : loose.id
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        record(
            "previews: switching tabs re-runs no row's card hover while no card is up",
            bodies["TabRow", default: 0] > 0 && bodies["TabPreviewHover", default: 0] == 0, "\(bodies)")
        manager.selectSpace(home, animatePosition: false)
        manager.selectedTabID = wasSelected

        previews.load = fetch
        previews.dismiss()
        for (key, value) in zip(switches, saved) { defaults.set(value, forKey: key) }
        for tab in [chat, loose, hidden, favourite] { WebNotifications.shared.recent[tab.id] = nil }
        manager.removeEssential(favourite)
        manager.deleteSpace(space)
        incognito.windowWillClose()
        scout.windowWillClose()
    }

    /// the real pointer on a row of its own over the page: what takes its card, pending and up, while it stays there
    private static func testPreviewWatch(manager: TabManager, space: Space, home: Space, rest: BrowserTab) async {
        guard let window = BrowserWindows.shared.window(of: manager), let root = window.contentView,
            let top = NSScreen.screens.first?.frame.maxY
        else { return record("previews: the window is up", false) }
        let previews = TabPreviews.shared, drag = SidebarDragState()
        becomeKey(window)
        func pointer(_ point: NSPoint) {
            let screen = window.convertPoint(toScreen: point)
            CGWarpMouseCursorPosition(CGPoint(x: screen.x, y: top - screen.y))
            NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
            ).map(window.sendEvent)
        }
        let changes: [(name: String, make: (BrowserTab) -> Void, undo: () -> Void)] = [
            ("nothing", { _ in }, {}),
            ("drag", { drag.tab = $0 }, { drag.tab = nil }),
            ("space", { _ in manager.selectSpace(home, animatePosition: false) }, { manager.selectSpace(space, animatePosition: false) }),
            ("selection", { manager.selectedTabID = $0.id }, {}),
        ]
        var wrong: [String] = []
        for change in changes {
            for isUp in [false, true] {
                let tab = BrowserTab(restoring: URL(string: "https://watch.selftest.example/")!, pinned: true)
                space.tabs.append(tab)
                space.normalizeTree()
                WebNotifications.shared.recent[tab.id] = [.init(id: "w", title: "Watched", body: "", date: .now)]
                let row = NSHostingView(
                    rootView: Color.gray.frame(width: 200, height: 40).modifier(TabPreviewHover(tab: tab))
                        .environment(manager).environment(drag))
                row.frame = CGRect(x: root.bounds.midX - 100, y: root.bounds.midY - 20, width: 200, height: 40)
                root.addSubview(row)
                let middle = row.convert(CGPoint(x: 100, y: 20), to: nil)
                pointer(CGPoint(x: middle.x, y: middle.y + 120))
                try? await Task.sleep(for: .milliseconds(200))
                for x in [-60, -40, -20, 0] as [CGFloat] {
                    pointer(CGPoint(x: middle.x + x, y: middle.y))
                    try? await Task.sleep(for: .milliseconds(30))
                }
                if isUp {
                    await settle(.seconds(3)) { previews.shown?.tab == tab.id }
                    if previews.shown?.tab != tab.id { wrong.append("no card before \(change.name)") }
                }
                change.make(tab)
                if isUp { try? await Task.sleep(for: .milliseconds(300)) } else { try? await Task.sleep(for: .milliseconds(1200)) }
                if (previews.shown != nil) != (change.name == "nothing") {
                    wrong.append("\(change.name) \(isUp ? "with the card up" : "in the dwell")")
                }
                change.undo()
                manager.selectedTabID = rest.id
                row.removeFromSuperview()
                previews.leave(tab.id)
                previews.dismiss()
                space.tabs.removeAll { $0 === tab }
                space.normalizeTree()
                WebNotifications.shared.recent[tab.id] = nil
            }
        }
        record(
            "previews: under a still pointer, selecting the tab, a space switch or a drag takes its card, pending or up",
            wrong.isEmpty, wrong.joined(separator: ", "))
    }

    // MARK: - Helpers

    static func load(_ tab: BrowserTab, html: String, at base: String = "https://selftest.example/") async {
        tab.webView.loadHTMLString(html, baseURL: URL(string: base))
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            if !tab.webView.isLoading { break }
        }
        // `isLoading` going false is not the title arriving: the tab mirrors it from KVO a
        // beat later
        guard html.contains("<title>") else { return }
        for _ in 0..<20 where tab.title == "New Tab" {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    @discardableResult
    static func loadRemote(_ tab: BrowserTab, _ urlString: String) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        tab.load(url)
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(100))
            if !tab.webView.isLoading {
                return tab.webView.url != nil && tab.loadError == nil
            }
        }
        return false
    }
}
#endif
