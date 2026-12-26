// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import WebKit

@MainActor private final class AskFrames: NSObject, WKScriptMessageHandler {
    var seen: [String: WKFrameInfo] = [:]

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let name = message.body as? String { seen[name] = message.frameInfo }
    }
}

extension SelfTest {
    /// a location question belongs to the page that asked, whatever address WebKit hands over with it
    static func testAskSite(manager: TabManager) async {
        let asker = "https://asker.selftest.example"
        let loading = "https://loading.selftest.example"
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        let frames = AskFrames()
        let controller = tab.webView.configuration.userContentController
        controller.add(frames, name: "asksite")
        defer {
            controller.removeScriptMessageHandler(forName: "asksite")
            manager.close(tab)
            manager.selectedTabID = previous
        }

        func load(_ html: String, at origin: String, until name: String) async {
            tab.webView.loadHTMLString(html, baseURL: URL(string: origin + "/"))
            for _ in 0..<80 where frames.seen[name] == nil { try? await Task.sleep(for: .milliseconds(100)) }
        }
        let post = { (name: String) in "<script>webkit.messageHandlers.asksite.postMessage('\(name)')</script>" }
        await load(post("loading"), at: loading, until: "loading")
        await load(post("page") + "<iframe srcdoc=\"\(post("frame"))\"></iframe>", at: asker, until: "frame")
        guard let other = frames.seen["loading"]?.securityOrigin, let page = frames.seen["page"], let frame = frames.seen["frame"]
        else { return record("ask site: the pages report their frames", false, "\(frames.seen.keys.sorted())") }
        record(
            "ask site: the asking page is committed, with a frame inside it",
            SitePermissionStore.originString(tab.committedURL) == asker && page.isMainFrame && !frame.isMainFrame
                && SitePermissionStore.originString(other) == loading,
            "\(tab.committedURL?.absoluteString ?? "nil") \(page.isMainFrame) \(frame.isMainFrame)")

        // a load the app starts is WebKit's address for the tab at once; nothing listens on this port
        tab.webView.load(URLRequest(url: URL(string: "http://localhost:1/")!))
        let active = SitePermissionStore.originString(tab.webView.url) ?? "nil"
        let committed = SitePermissionStore.originString(tab.committedURL) ?? "nil"
        record(
            "ask site: while another address loads, the committed page is still the asking one",
            active == "http://localhost:1" && committed == asker, "\(active) \(committed)")

        // WebKit before 7625 names the address still loading: stood in for by handing it over directly.
        // a lab refuses every such question, so what it was put down to is read from the handler
        func asked(by frame: WKFrameInfo) -> String {
            BrowserTab.askedAs = nil
            tab.webView(tab.webView, requestGeolocationPermissionFor: other, initiatedByFrame: frame) { _ in }
            return BrowserTab.askedAs ?? "nothing"
        }
        let fromPage = asked(by: page)
        record("ask site: a page's location question names that page while another address loads", fromPage == asker, fromPage)
        let fromFrame = asked(by: frame)
        record("ask site: a frame's location question names the page it sits in", fromFrame == asker, fromFrame)
        tab.webView.stopLoading()
    }
}
#endif
