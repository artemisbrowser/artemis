// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import UserNotifications
import WebKit

/// a page re-read on a timer; a change to its watched text posts a notification
nonisolated struct PageWatch: Codable, Identifiable, Hashable, Sendable {
    enum Every: Int, Codable, CaseIterable, Sendable {
        case fiveMinutes = 300, fifteenMinutes = 900, hour = 3600, day = 86400

        var title: String {
            switch self {
            case .fiveMinutes: "Every 5 minutes"
            case .fifteenMinutes: "Every 15 minutes"
            case .hour: "Every hour"
            case .day: "Every day"
            }
        }
    }

    var id = UUID()
    var url: URL
    var title: String
    /// the space it was made in: it waits while that space is locked
    var space: UUID
    /// nil watches the page's main text
    var selector: String?
    /// what the picker called the part
    var part: String?
    var every = Every.fifteenMinutes
    var paused = false
    /// the watched text as last read, whitespace collapsed
    var text: String?
    var checked: Date?
    /// the last read found no page, or no part to watch
    var failed = false

    /// the same page, its fragment aside
    static func same(_ a: URL, _ b: URL) -> Bool {
        var a = URLComponents(url: a, resolvingAgainstBaseURL: false)
        var b = URLComponents(url: b, resolvingAgainstBaseURL: false)
        a?.fragment = nil
        b?.fragment = nil
        return a != nil && a?.url == b?.url
    }
}

/// one profile's watches, in its own file
@Observable
final class PageWatchStore {
    private(set) var watches: [PageWatch] {
        didSet { pages = Set(watches.map(\.url)) }
    }
    /// the watched addresses: a finished check writes `watches` and leaves these equal, so their readers rest
    private(set) var pages: Set<URL>
    @ObservationIgnored private let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
        let watches = AppStorageLocation.loadRows([PageWatch].self, from: fileURL) ?? []
        self.watches = watches
        pages = Set(watches.map(\.url))
    }

    func add(_ watch: PageWatch) {
        watches.append(watch)
        save()
    }

    func update(_ id: PageWatch.ID, _ change: (inout PageWatch) -> Void) {
        guard let index = watches.firstIndex(where: { $0.id == id }) else { return }
        change(&watches[index])
        save()
    }

    func remove(_ id: PageWatch.ID) {
        watches.removeAll { $0.id == id }
        save()
        PageWatcher.shared.reschedule()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(watches) else { return }
        AppStorageLocation.writeDurable(data, to: fileURL)
    }
}

/// what a watch compares and what its notification says
nonisolated enum PageWatchText {
    static let maxLength = 20_000

    static func collapsed(_ text: String) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(maxLength))
    }

    private static let churn = [
        #"\b\d{1,2}:\d{2}(:\d{2})?(\s?[ap]\.?m\.?)?"#,
        #"\b(\d+|an?|one)\s+(second|sec|minute|min|hour|hr)s?\s+ago\b"#,
        #"\bjust now\b"#,
    ].map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    /// equal for texts that differ only by clock times and "n minutes ago"; numbers otherwise count
    static func key(_ text: String) -> String {
        churn.reduce(collapsed(text)) { text, pattern in
            pattern.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
    }

    /// the words that differ, old → new, a few of each
    static func change(from old: String, to new: String) -> String {
        let old = collapsed(old).split(separator: " "), new = collapsed(new).split(separator: " ")
        var head = 0
        while head < min(old.count, new.count), old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < min(old.count, new.count) - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] {
            tail += 1
        }
        let gone = few(old[head..<(old.count - tail)]), came = few(new[head..<(new.count - tail)])
        let line = gone.isEmpty ? "Added “\(came)”" : came.isEmpty ? "Removed “\(gone)”" : "\(gone) → \(came)"
        return LiveRow.plain(line)
    }

    private static func few(_ words: ArraySlice<Substring>) -> String {
        words.prefix(8).joined(separator: " ") + (words.count > 8 ? "…" : "")
    }
}

/// re-reads due watches one at a time in a hidden page, and posts what changed
@MainActor
final class PageWatcher {
    static let shared = PageWatcher()
    /// the picker and the reader run here, out of the page's sight
    static let world = WKContentWorld.world(name: "Artemis.Watch")

    private var timer: Timer?
    private var isAsleep = false
    /// the one check under way; no more than one hidden page exists
    private(set) var checking: PageWatch.ID?
    /// what a test run would have posted, oldest first; a test run posts nothing
    private(set) var recorded: [(title: String, body: String)] = []

    private init() {
        let center = NSWorkspace.shared.notificationCenter
        for (name, asleep) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    PageWatcher.shared.isAsleep = asleep
                    PageWatcher.shared.reschedule()
                }
            }
        }
    }

    /// ticks each minute while the Mac is awake and any profile has a running watch
    func reschedule() {
        let wanted = !isAsleep && BrowserCore.shared.profiles.contains { $0.pageWatches.watches.contains { !$0.paused } }
        if wanted, timer == nil {
            let timer = Timer(timeInterval: 60, repeats: true) { _ in
                MainActor.assumeIsolated { PageWatcher.shared.tick() }
            }
            timer.tolerance = 10
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !wanted {
            timer?.invalidate()
            timer = nil
        }
    }

    /// checks the watch longest due; one whose space can't be read now waits without holding up the rest
    func tick() {
        reschedule()
        let now = Date()
        let due = BrowserCore.shared.profiles.flatMap { profile in
            profile.pageWatches.watches.filter { watch in
                !watch.paused && now.timeIntervalSince(watch.checked ?? .distantPast) >= Double(watch.every.rawValue)
                    && Self.space(for: watch, in: profile) != nil
            }.map { (profile, $0) }
        }
        guard checking == nil, let next = due.min(by: { ($0.1.checked ?? .distantPast) < ($1.1.checked ?? .distantPast) })
        else { return }
        Task { await check(next.1.id, in: next.0) }
    }

    /// the space a watch reads for: its own, else another of its profile's; nil while locked
    static func space(for watch: PageWatch, in profile: Profile) -> Space? {
        let spaces = BrowserCore.shared.spaces
        let space = spaces.first { $0.id == watch.space } ?? spaces.first { $0.profileID == profile.id }
        return space.flatMap { LiveSource.admittedProfile(of: $0) == profile.id ? $0 : nil }
    }

    /// reads the page once; a change from the last read posts. the first read only sets the baseline
    func check(_ id: PageWatch.ID, in profile: Profile) async {
        guard checking == nil, let watch = profile.pageWatches.watches.first(where: { $0.id == id }),
            Self.space(for: watch, in: profile) != nil
        else { return }
        checking = id
        defer { checking = nil }
        let read = await HiddenPage.text(at: watch.url, selector: watch.selector, store: profile.dataStore)
        // the watch may have gone, or its space locked, while the page loaded
        guard let current = profile.pageWatches.watches.first(where: { $0.id == id }),
            Self.space(for: current, in: profile) != nil
        else { return }
        let text = read.map(PageWatchText.collapsed)
        profile.pageWatches.update(id) { watch in
            watch.checked = Date()
            watch.failed = text == nil
            if let text { watch.text = text }
        }
        guard let text, let old = current.text, PageWatchText.key(old) != PageWatchText.key(text) else { return }
        post(current, change: PageWatchText.change(from: old, to: text))
    }

    private func post(_ watch: PageWatch, change: String) {
        let title = LiveRow.plain(watch.title.isEmpty ? watch.url.host() ?? "A page" : watch.title)
        guard !AppStorageLocation.isTestRun else { return recorded.append((title, change)) }
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = watch.url.host() ?? ""
        content.body = change
        content.threadIdentifier = "watch/" + watch.id.uuidString
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "watch/\(watch.id.uuidString)/\(UUID().uuidString)", content: content, trigger: nil)
        Task { try? await UNUserNotificationCenter.current().add(request) }
    }

    /// asked once, as a watch is made
    static func askToNotify() {
        guard !AppStorageLocation.isTestRun else { return }
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    /// true for a watch's notification; a click opens its page, in an open tab where there is one
    func respond(to identifier: String, clicked: Bool) -> Bool {
        let parts = identifier.split(separator: "/")
        guard parts.count == 3, parts[0] == "watch" else { return false }
        guard clicked, let id = UUID(uuidString: String(parts[1])),
            let profile = BrowserCore.shared.profiles.first(where: { $0.pageWatches.watches.contains { $0.id == id } }),
            let watch = profile.pageWatches.watches.first(where: { $0.id == id }),
            let space = Self.space(for: watch, in: profile),
            let manager = BrowserWindows.shared.mainManagers.first
        else { return true }
        let open = (space.tabs + BrowserCore.shared.profile(of: space).essentials)
            .first { ($0.url ?? $0.pendingURL).map { PageWatch.same($0, watch.url) } == true }
        manager.revealTab(open ?? manager.newTab(url: watch.url, in: space, opensBar: false))
        return true
    }

    /// a tab showing a page one of its profile's watches reads
    static func isWatched(_ tab: BrowserTab) -> Bool {
        guard !tab.isPrivate, let url = tab.url ?? tab.pendingURL, let profile = BrowserCore.shared.profile(tab.profileID)
        else { return false }
        return profile.pageWatches.pages.contains { PageWatch.same($0, url) }
    }
}

/// a page loaded in a web view no window shows, read, then let go
final class HiddenPage: NSObject, WKNavigationDelegate {
    private static weak var reading: HiddenPage?
    private let webView: WKWebView
    private var loaded: CheckedContinuation<Bool, Never>?

    private init(store: WKWebsiteDataStore) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.applicationNameForUserAgent = "Version/\(BrowserTab.currentSafariVersion) Safari/605.1.15"
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // WebRTC sockets skip the profile's proxy and this page has no relay: no peer connections at all
        configuration.preferences.setSPIValue(false, forKey: "peerConnectionEnabled")
        ContentBlocker.shared.addRules(to: configuration.userContentController)
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 900), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = MediaRefusal.shared
    }

    #if ARTEMIS_LAB
    fileprivate static func labView() -> WKWebView { HiddenPage(store: .nonPersistent()).webView }
    #endif

    /// the watched part's text, waiting up to 8 s for a scripted page to settle; nil for no page or no part
    static func text(at url: URL, selector: String?, store: WKWebsiteDataStore) async -> String? {
        let page = HiddenPage(store: store)
        reading = page
        defer {
            page.webView.stopLoading()
            page.webView.navigationDelegate = nil
        }
        guard await page.load(url) else { return nil }
        var last: String?
        for _ in 0..<16 where ProfileStore.isLive(store) {
            let now =
                try? await page.webView.callAsyncJavaScript(
                    script, arguments: ["selector": selector ?? ""], in: nil, contentWorld: PageWatcher.world) as? String
            if let now, !now.isEmpty, now == last { return now }
            last = now
            try? await Task.sleep(for: .milliseconds(500))
        }
        return last?.isEmpty == false ? last : nil
    }

    /// ends the read under way in a deleted profile
    static func stop(in profile: UUID) {
        guard let reading, ProfileStore.profileID(of: reading.webView.configuration.websiteDataStore) == profile else { return }
        reading.webView.stopLoading()
        reading.finish(false)
    }

    private static let script = """
        let root = null;
        try { root = selector ? document.querySelector(selector) : document.querySelector('main, [role="main"]') || document.body } catch {}
        return root ? (root.innerText || '').slice(0, \(PageWatchText.maxLength)) : null;
        """

    private func load(_ url: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            loaded = continuation
            webView.load(URLRequest(url: url, timeoutInterval: 20))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(25))
                self?.finish(false)
            }
        }
    }

    private func finish(_ ok: Bool) {
        loaded?.resume(returning: ok)
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }

    /// no dialog from a page no one sees: the active VPN proxy gets its extension's answer, any other login is refused
    func webView(
        _ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            return completionHandler(.performDefaultHandling, nil)
        }
        let answer = space.isProxy() || space.authenticationMethod == "NSURLAuthenticationMethodHTTPProxy"
            ? ExtensionProxyBridge.shared.proxyChallengeAnswer(
                space, in: ProfileStore.proxyProfile(of: webView.configuration.websiteDataStore))
            : nil
        completionHandler(answer?.disposition ?? .cancelAuthenticationChallenge, answer?.credential)
    }

    // a load cut short by the page's own redirect isn't a failure; `load`'s time limit still ends the wait
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { finish(false) }
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        if (error as NSError).code != NSURLErrorCancelled { finish(false) }
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if action.targetFrame?.isMainFrame == true {
            ContentBlocker.shared.gate(preferences, for: action.request.url, ephemeral: false)
        }
        return (.allow, preferences)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType && (response.response as? HTTPURLResponse).map { $0.statusCode < 400 } != false
            ? .allow : .cancel
    }
}

// MARK: - Making a watch

/// Watch for Changes…: the page, the part picked (nil for the whole page) and how often
@Observable
final class PageWatchDraft {
    let tab: BrowserTab
    let space: Space
    var pick: ZapPick?
    var every = PageWatch.Every.fifteenMinutes
    var isPicking = false

    init(tab: BrowserTab, space: Space) {
        self.tab = tab
        self.space = space
    }
}

extension TabManager {
    /// the space a watch of `tab` would belong to; nil for a page that can't be watched, as in incognito
    /// or a locked space
    func watchableSpace(for tab: BrowserTab?) -> Space? {
        guard kind == .main, let tab, !tab.isPrivate, ["http", "https"].contains(tab.url?.scheme?.lowercased()) else {
            return nil
        }
        let space = self.space(of: tab) ?? currentSpace
        return LiveSource.admittedProfile(of: space) == tab.profileID ? space : nil
    }

    func watchForChanges() {
        guard easelCaptureDraft == nil, let tab = unlockedContentTab, let space = watchableSpace(for: tab) else { return }
        watchDraft = PageWatchDraft(tab: tab, space: space)
    }

    /// the Zap picker, once, in the draft's page; Esc keeps what was picked before
    func pickWatchedPart() {
        guard let draft = watchDraft, !draft.isPicking else { return }
        if let pick = draft.pick { BoostZap.peek(pick.selector, on: false, in: draft.tab) }
        draft.isPicking = true
        draft.tab.webHost?.focusHostedWebView()
        Task {
            let picked =
                try? await draft.tab.webView.callAsyncJavaScript(
                    BoostZap.source, arguments: ["keep": true], in: nil, contentWorld: PageWatcher.world)
                as? [String: Any]
            guard watchDraft === draft else { return }
            if let selector = picked?["selector"] as? String {
                draft.pick = ZapPick(selector: selector, name: picked?["name"] as? String ?? Boost.zapName(selector))
            }
            draft.isPicking = false
            if let pick = draft.pick { BoostZap.peek(pick.selector, on: true, in: draft.tab) }
        }
    }

    func endWatchDraft() {
        guard let draft = watchDraft else { return }
        watchDraft = nil
        if draft.isPicking {
            draft.tab.webView.evaluateJavaScript("window.zapStop?.()", in: nil, in: PageWatcher.world)
        }
        if let pick = draft.pick { BoostZap.peek(pick.selector, on: false, in: draft.tab) }
    }

    func saveWatch() {
        guard let draft = watchDraft, let url = draft.tab.url, let profile = BrowserCore.shared.profile(draft.tab.profileID),
            watchableSpace(for: draft.tab) === draft.space
        else { return endWatchDraft() }
        let watch = PageWatch(
            url: url, title: LiveRow.plain(draft.tab.displayTitle), space: draft.space.id, selector: draft.pick?.selector,
            part: draft.pick?.name, every: draft.every)
        profile.pageWatches.add(watch)
        endWatchDraft()
        PageWatcher.askToNotify()
        PageWatcher.shared.reschedule()
        Task { await PageWatcher.shared.check(watch.id, in: profile) }
    }
}

#if ARTEMIS_LAB
extension PageWatcher {
    static func labHiddenView() -> WKWebView { HiddenPage.labView() }
}
#endif
