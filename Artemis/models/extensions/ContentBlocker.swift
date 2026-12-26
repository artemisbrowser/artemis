// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ContentBlockerConverter
import CryptoKit
import WebKit

/// what a site can switch on or off for itself. each kind compiles into rule lists of its own,
/// identified `artemis-block-<kind>-<hash>`
nonisolated enum BlockingKind: String, CaseIterable, Identifiable, Sendable {
    case trackers, ads, cookies

    var id: String { rawValue }

    var label: String {
        switch self {
        case .trackers: "Block trackers"
        case .ads: "Block ads"
        case .cookies: "Hide cookie banners"
        }
    }

    /// heads this kind's hosts in the page's list of blocked requests
    var blockedTitle: String {
        switch self {
        case .trackers: "Trackers"
        case .ads: "Ads"
        case .cookies: "Cookie banners and clutter"
        }
    }

    var icon: String {
        switch self {
        case .trackers: "eye.slash"
        case .ads: "rectangle.slash"
        case .cookies: "checklist"
        }
    }
}

/// one subscribable filter list
struct Blocklist: Identifiable, Hashable {
    let id: String
    let name: String
    let detail: String
    let url: URL
    var kind = BlockingKind.ads
    /// a plain host list, compiled as one rule that blocks pages on those hosts
    var blocksPages = false

    fileprivate var enabledKey: String { "blocklist.\(id).enabled" }
    /// the cached copy's ETag, and the seconds its `! Expires:` line gave it
    fileprivate var tagKey: String { "blocklist.\(id).etag" }
    fileprivate var expiryKey: String { "blocklist.\(id).expires" }
}

/// native content blocking via `WKContentRuleListStore`, from EasyList-format lists converted by
/// `FilterConverter`. the list's identifier embeds a hash of its JSON, so an unchanged list is
/// looked up in WebKit's on-disk store instead of compiled again
@Observable
@MainActor
final class ContentBlocker {
    static let shared = ContentBlocker()

    /// the lists behind `isEnabled`
    private static let adLists: [Blocklist] = [
        Blocklist(
            id: "easylist", name: "EasyList", detail: "",
            url: URL(string: "https://easylist.to/easylist/easylist.txt")!),
        Blocklist(
            id: "easyprivacy", name: "EasyPrivacy", detail: "",
            url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!, kind: .trackers),
        Blocklist(
            id: "popupads", name: "HaGeZi Pop-Up Ads", detail: "",
            url: URL(string: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/popupads.txt")!,
            blocksPages: true),
    ]

    /// the lists with a switch of their own. `annoyances` holds everything `cookies` does
    static let catalog: [Blocklist] = [
        Blocklist(
            id: "cookies", name: "Hide cookie banners",
            detail: "Hides cookie banners and consent walls. Your cookie choices stay unanswered.",
            url: URL(string: "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt")!, kind: .cookies),
        Blocklist(
            id: "annoyances", name: "Hide page clutter",
            detail: "Hides newsletter pop-ups, share buttons and notification prompts. Includes cookie banners.",
            url: URL(string: "https://easylist.to/easylist/fanboy-annoyance.txt")!, kind: .cookies),
    ]

    /// never blocked: `isAdult` reads it to keep these hosts out of history. a self-test swaps in its own
    static var adultList = Blocklist(
        id: "nsfw", name: "HaGeZi NSFW", detail: "",
        url: URL(string: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/nsfw.txt")!)
    static let adultKey = "adultSitesOutOfHistory"

    static let enabledKey = "contentBlockingEnabledV1"
    private static let heldOutKey = "contentBlockingHeldOut"
    /// identifiers of the compiled lists in WebKit's store, and their rule counts, which launch
    /// installs without converting the lists again
    private static let compiledIdentifiersKey = "contentBlockingCompiledIDs"
    private static let compiledStatsKey = "contentBlockingCompiledStats"
    private static let compileLogKey = "contentBlockingCompiles"
    /// what switched the subscribed set since the last update began: a switch, a site or an incognito choice
    @ObservationIgnored private var resubscribedBy: String?
    /// fingerprint of the converter and `siteFixes` the compiled list was built with; a mismatch
    /// forces a rebuild
    private static let compiledFixesKey = "contentBlockingCompiledFixes"
    private static let fixesFingerprint: String = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return digest(
            "\(ContentBlockerConverterVersion.library)+\(converterRevision)"
                + (String(data: (try? encoder.encode(siteFixes)) ?? Data(), encoding: .utf8) ?? ""))
    }()
    /// bump when the output changes without a converter version: a vendored patch, a dependency
    /// pin or `FilterConverter` itself
    private static let converterRevision = 5
    /// how often a running app looks for lists past their expiry, in seconds
    private static let refreshPeriod: TimeInterval = 3 * 3600
    /// a copy is current at least this long, whatever its `! Expires:` line states
    private static let minimumAge: TimeInterval = 86_400
    /// how long a copy stays current when its list states no expiry
    private static let defaultAge: TimeInterval = 4 * 86_400

    var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            heldOut = []
            UserDefaults.standard.removeObject(forKey: Self.heldOutKey)
            resubscribe("switch")
        }
    }

    /// the kind whose list was switched off when each list had its own switch: off until `isEnabled` next changes
    private(set) var heldOut: Set<BlockingKind>

    var keepsAdultSitesOutOfHistory: Bool {
        didSet {
            UserDefaults.standard.set(keepsAdultSitesOutOfHistory, forKey: Self.adultKey)
            Task { await serialized { await self.loadAdultHosts() } }
        }
    }

    /// ids of the `catalog` lists switched on
    private(set) var switchedOn: Set<String>
    func isOn(_ list: Blocklist) -> Bool { switchedOn.contains(list.id) }

    private static let siteChoicesKey = "siteBlockingV1"
    /// per site (registrable domain), the kinds it turned on or off against the global switches
    private(set) var siteChoices: [String: [BlockingKind: Bool]]
    /// incognito choices, which never reach disk and are read before `siteChoices`
    private var ephemeralChoices: [String: [BlockingKind: Bool]] = [:]

    private static let sitesOffKey = "siteBlockingOffV1"
    /// sites with every kind off, kept apart from the choices they go back to
    private(set) var sitesOff: Set<String>
    /// incognito's answers, never on disk: true is off, false is on where `sitesOff` has the site
    private var ephemeralOff: [String: Bool] = [:]

    var isActive: Bool { !enabledLists.isEmpty }

    /// live status for Settings: rule count, when a host last answered for a list in use, and
    /// how many filters the converter couldn't express or left out at WebKit's ceiling
    private(set) var ruleCount = 0
    private(set) var droppedCount = 0
    private(set) var overCeilingCount = 0
    private(set) var lastUpdated: Date?
    private(set) var isUpdating = false
    private(set) var lastError: String?

    @ObservationIgnored private var installed: [WKContentRuleList] = []
    /// serializes every install: an overlapping `apply()` and `updateLists` could each prune
    /// the lists the other recorded as compiled
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var refresher: Task<Void, Never>?
    @ObservationIgnored private let cacheDirectory = AppStorageLocation.directory
        .appendingPathComponent("blocklists", isDirectory: true)

    private init() {
        let defaults = UserDefaults.standard
        var on = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        // `Addons.migrate` sets this mark only after this init
        if on, !defaults.bool(forKey: Addons.migratedKey) {
            let off = Set(Self.adLists.filter { defaults.object(forKey: $0.enabledKey) as? Bool == false }.map(\.kind))
            if off == [.ads, .trackers] {
                on = false
                defaults.set(false, forKey: Self.enabledKey)
            } else if !off.isEmpty {
                defaults.set(off.map(\.rawValue), forKey: Self.heldOutKey)
            }
        }
        isEnabled = on
        heldOut = Set((defaults.stringArray(forKey: Self.heldOutKey) ?? []).compactMap(BlockingKind.init))
        keepsAdultSitesOutOfHistory = defaults.bool(forKey: Self.adultKey)
        // the social list had a switch of its own; `annoyances` holds all of it
        if defaults.bool(forKey: "blocklist.social.enabled") {
            defaults.set(true, forKey: "blocklist.annoyances.enabled")
            defaults.removeObject(forKey: "blocklist.social.enabled")
        }
        switchedOn = Set(Self.catalog.filter { defaults.bool(forKey: $0.enabledKey) }.map(\.id))
        sitesOff = Set(defaults.stringArray(forKey: Self.sitesOffKey) ?? [])
        siteChoices = (defaults.dictionary(forKey: Self.siteChoicesKey) as? [String: [String: Bool]] ?? [:])
            .mapValues { Dictionary(uniqueKeysWithValues: $0.compactMap { k, v in BlockingKind(rawValue: k).map { ($0, v) } }) }
        try? FileManager.default.createDirectory(
            at: cacheDirectory, withIntermediateDirectories: true)
        lastUpdated = enabledLists.compactMap(checked).max()
        // a profile's controller made after the lists went in gets the live ones
        SharedWebContent.everywhere { [weak self] ucc in
            guard let self, self.isActive else { return }
            for list in self.installed { ucc.add(list) }
        }
    }

    /// one-line summary under the Settings toggle
    var statusLine: String {
        guard isEnabled || !switchedOn.isEmpty else { return "Blocking is off. Pages load with their ads and trackers." }
        if let lastError { return "Couldn't update: \(lastError)" }
        guard ruleCount > 0 else { return "Preparing blocklists…" }
        let updated = lastUpdated.map {
            $0.formatted(date: .abbreviated, time: .shortened)
        } ?? "never"
        let dropped = droppedCount > 0 ? ", \(droppedCount.formatted()) unsupported filters skipped" : ""
        let over = overCeilingCount > 0 ? ", \(overCeilingCount.formatted()) rules over WebKit's limit left out" : ""
        let held = heldOut.first.map { " \($0 == .ads ? "Ads" : "Trackers") still load, as you chose before: turn blocking off and on to block them." } ?? ""
        return "\(ruleCount.formatted()) rules active, updated \(updated)\(dropped)\(over).\(held)"
    }

    /// the global switches' lists, plus the lists of any kind a site turned on for itself
    private var enabledLists: [Blocklist] {
        let extras = Self.catalog.filter(isOn)
        let banners = extras.count > 1 ? extras.filter { $0.id == "annoyances" } : extras
        return Self.adLists.filter { blocksGlobally($0.kind) || anySiteTurnsOn($0.kind) }
            + (banners.isEmpty && anySiteTurnsOn(.cookies) ? [Self.catalog[0]] : banners)
    }

    private func anySiteTurnsOn(_ kind: BlockingKind) -> Bool {
        [siteChoices, ephemeralChoices].contains { $0.values.contains { $0[kind] == true } }
    }

    // MARK: - Per-site choices

    func blocksGlobally(_ kind: BlockingKind) -> Bool {
        kind == .cookies ? !switchedOn.isEmpty : isEnabled && !heldOut.contains(kind)
    }

    /// the registrable domain, or the one blog on a host that gives each its own subdomain, which the
    /// system's public suffix list doesn't split
    nonisolated static func site(of host: String) -> String {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard let site = PasswordStore.registrableDomain(host) else { return host }
        guard site.hasPrefix("blogspot.") || ["substack.com", "tumblr.com", "wordpress.com"].contains(site),
            let blog = host.dropLast(site.count + 1).split(separator: ".").last, blog != "www"
        else { return site }
        return "\(blog).\(site)"
    }

    /// switched off whole, whatever its own choices say
    func isOff(on host: String, ephemeral: Bool) -> Bool {
        let site = Self.site(of: host)
        return (ephemeral ? ephemeralOff[site] : nil) ?? sitesOff.contains(site)
    }

    func blocksAnything(on host: String, ephemeral: Bool) -> Bool {
        BlockingKind.allCases.contains { blocks($0, on: host, ephemeral: ephemeral) }
    }

    /// off leaves the site's own choices as they were. on, where nothing would block, turns on trackers and ads
    func setBlocksAnything(_ on: Bool, on host: String, ephemeral: Bool) {
        let site = Self.site(of: host)
        if ephemeral {
            ephemeralOff[site] = on == sitesOff.contains(site) ? !on : nil
        } else {
            if on { sitesOff.remove(site) } else { sitesOff.insert(site) }
            saveSitesOff()
        }
        guard on, !blocksAnything(on: host, ephemeral: ephemeral) else { return }
        for kind in [BlockingKind.trackers, .ads] { setBlocks(kind, true, on: host, ephemeral: ephemeral) }
    }

    private func saveSitesOff() {
        UserDefaults.standard.set(sitesOff.sorted(), forKey: Self.sitesOffKey)
    }

    func blocks(_ kind: BlockingKind, on host: String, ephemeral: Bool) -> Bool {
        let site = Self.site(of: host)
        guard !isOff(on: host, ephemeral: ephemeral) else { return false }
        return (ephemeral ? ephemeralChoices[site]?[kind] : nil) ?? siteChoices[site]?[kind] ?? blocksGlobally(kind)
    }

    /// a choice that matches what the site would get anyway is stored as no choice
    func setBlocks(_ kind: BlockingKind, _ on: Bool, on host: String, ephemeral: Bool) {
        let site = Self.site(of: host), before = enabledLists
        let saved = siteChoices[site]?[kind]
        if ephemeral {
            ephemeralChoices[site, default: [:]][kind] = on == (saved ?? blocksGlobally(kind)) ? nil : on
            if ephemeralChoices[site]?.isEmpty == true { ephemeralChoices[site] = nil }
        } else {
            siteChoices[site, default: [:]][kind] = on == blocksGlobally(kind) ? nil : on
            if siteChoices[site]?.isEmpty == true { siteChoices[site] = nil }
            saveSiteChoices()
        }
        if enabledLists != before { resubscribe(ephemeral ? "incognito" : "site") }
    }

    func forgetSite(_ site: String) {
        let before = enabledLists
        siteChoices[site] = nil
        ephemeralChoices[site] = nil
        ephemeralOff[site] = nil
        saveSiteChoices()
        if sitesOff.remove(site) != nil { saveSitesOff() }
        if enabledLists != before { resubscribe("site") }
    }

    /// the last incognito window closed: its choices go with it
    func forgetEphemeral() {
        let before = enabledLists
        ephemeralChoices = [:]
        ephemeralOff = [:]
        if enabledLists != before { resubscribe("incognito") }
    }

    private func saveSiteChoices() {
        UserDefaults.standard.set(
            siteChoices.mapValues { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) },
            forKey: Self.siteChoicesKey)
    }

    /// for a short-lived web view outside `SharedWebContent`; its navigations still go through `gate`
    func addRules(to controller: WKUserContentController) {
        for list in installed { controller.add(list) }
    }

    /// switches off, for this main-frame navigation, the installed lists of every kind its site turned off.
    /// every request and hide the page makes follows the navigation's choice
    func gate(_ preferences: WKWebpagePreferences, for url: URL?, ephemeral: Bool) {
        let selector = NSSelectorFromString("_setContentRuleListsEnabled:exceptions:")
        guard preferences.responds(to: selector) else { return }
        let host = url?.host() ?? ""
        let off = BlockingKind.allCases.filter { !blocks($0, on: host, ephemeral: ephemeral) }
        let identifiers = installed.map(\.identifier).filter { id in off.contains { id.hasPrefix(Self.prefix($0)) } }
        typealias Setter = @convention(c) (NSObject, Selector, Bool, NSSet) -> Void
        unsafeBitCast(preferences.method(for: selector), to: Setter.self)(preferences, selector, true, Set(identifiers) as NSSet)
    }

    func setList(_ list: Blocklist, enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: list.enabledKey)
        if enabled { switchedOn.insert(list.id) } else { switchedOn.remove(list.id) }
        resubscribe("switch")
    }

    /// a switch changed: the compiled set no longer matches, so neither launch nor an
    /// unchanged download may reuse it
    private func resubscribe(_ cause: String) {
        resubscribedBy = cause
        UserDefaults.standard.removeObject(forKey: Self.compiledIdentifiersKey)
        if !isActive { uninstall() }
        Task { await updateLists(force: false) }
    }

    // MARK: - Applying

    /// returns once nothing is compiling or installing, including the launch rebuild, which
    /// `isUpdating` doesn't cover
    func waitForIdle() async {
        await work?.value
    }

    /// run `body` after any install already in flight has finished
    private func serialized(_ body: @escaping @MainActor () async -> Void) async {
        let previous = work
        let task = Task { @MainActor in
            await previous?.value
            await body()
        }
        work = task
        await task.value
    }

    /// hosts the privacy list blocks, so a blocked request can be reported as a
    /// tracker; anything else blocked counts as an ad
    @ObservationIgnored private var trackerHosts: Set<String> = []
    private var trackerHostsCache: URL {
        cacheDirectory.appendingPathComponent("trackerhosts.txt")
    }

    /// does the privacy list recognise this request's host, or a parent of it?
    /// `requestDomains` semantics: a rule for example.com also covers a.example.com
    func isTracker(_ url: URL) -> Bool { Self.lists(url, in: trackerHosts) }

    /// is this page on the adult list, while the switch that keeps those out of history is on?
    func isAdult(_ url: URL) -> Bool { keepsAdultSitesOutOfHistory && Self.lists(url, in: adultHosts) }

    /// the switch is on and no copy of its list has loaded, so visits wait in memory
    var awaitsAdultList: Bool { keepsAdultSitesOutOfHistory && !hasAdultList }
    private var hasAdultList = false

    @ObservationIgnored private var adultHosts: Set<String> = [] {
        didSet {
            hasAdultList = !adultHosts.isEmpty
            guard hasAdultList else { return }
            let held = heldVisits
            heldVisits = []
            for visit in held where !Self.lists(visit.url, in: adultHosts) { visit.record() }
        }
    }

    /// made while `awaitsAdultList`; dropped if the switch goes off first, and at quit
    @ObservationIgnored private var heldVisits: [(url: URL, record: () -> Void)] = []
    @ObservationIgnored private var adultAskedAgain = Date.distantPast

    /// runs `record` unless `url` is listed. while the list is awaited it waits, asking the host
    /// again at most every 30 s
    func unlessAdult(_ url: URL, record: @escaping () -> Void) {
        guard awaitsAdultList else {
            if !isAdult(url) { record() }
            return
        }
        heldVisits.append((url, record))
        guard Date().timeIntervalSince(adultAskedAgain) > 30 else { return }
        adultAskedAgain = Date()
        Task { await serialized { await self.loadAdultHosts() } }
    }

    private static func lists(_ url: URL, in hosts: Set<String>) -> Bool {
        guard !hosts.isEmpty, var host = url.host()?.lowercased() else { return false }
        while host.contains(".") {
            if hosts.contains(host) { return true }
            guard let dot = host.firstIndex(of: ".") else { return false }
            host = String(host[host.index(after: dot)...])
        }
        return false
    }

    /// empty while the switch is off; otherwise any cached copy at once, however old, then the
    /// network's once that is stale
    private func loadAdultHosts() async {
        guard keepsAdultSitesOutOfHistory else {
            heldVisits = []
            return adultHosts = []
        }
        if adultHosts.isEmpty, let copy = try? String(contentsOf: cacheURL(Self.adultList), encoding: .utf8) {
            adultHosts = await Task.detached { FilterConverter.blockedHosts(in: copy) }.value
        }
        guard adultHosts.isEmpty || !isFresh(Self.adultList) else { return }
        guard let (text, isNew) = await fetch(Self.adultList, force: false), isNew || adultHosts.isEmpty else { return }
        adultHosts = await Task.detached { FilterConverter.blockedHosts(in: text) }.value
    }

    private func rememberTrackerHosts(from source: String) async {
        trackerHosts = await Self.parseTrackerHosts(source, savingTo: trackerHostsCache)
    }

    @concurrent nonisolated private static func parseTrackerHosts(
        _ source: String, savingTo file: URL
    ) async -> Set<String> {
        let hosts = FilterConverter.blockedHosts(in: source)
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? hosts.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        return hosts
    }

    @concurrent nonisolated private static func readTrackerHosts(_ file: URL) async -> Set<String> {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return Set(text.split(separator: "\n").map(String.init))
    }

    /// a rule list reaches a document only when the document loads after it is
    /// installed, so a page that is already open has to run again
    private static func reloadLoadedTabs() {
        guard let manager = ExtensionManager.shared.tabManager else { return }
        for tab in manager.allTabs where !tab.isHibernated && tab.url != nil {
            tab.reloadWhenShown()
        }
    }

    /// false until launch has a rule list in, or knows it wants none
    @ObservationIgnored private var rulesSettled = false

    /// main-frame navigations wait here, so no page loads before the first rule list
    func untilRulesSettled() async {
        guard !rulesSettled else { return }
        let start = ContinuousClock.now
        while !rulesSettled, ContinuousClock.now - start < .seconds(2) {
            try? await Task.sleep(for: .milliseconds(1))
        }
        debugLog("blocklists: waited \((ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds]))) to settle")
    }

    /// install (or remove) the compiled lists on the shared user-content
    /// controller every tab already uses
    func apply() async {
        await serialized { await self.applyLocked() }
    }

    /// at once, ahead of any download or compile in flight, which then records its lists
    /// without adding them
    private func uninstall() {
        guard !installed.isEmpty else { return }
        for ucc in SharedWebContent.all { for list in installed { ucc.remove(list) } }
        installed = []
        Self.reloadLoadedTabs()
    }

    private func applyLocked() async {
        if refresher == nil, !AppStorageLocation.isTestRun {
            refresher = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Self.refreshPeriod))
                    await serialized {
                        await self.loadAdultHosts()
                        if self.isActive { await self.refreshIfStaleLocked(reloadTabs: false) }
                    }
                }
            }
        }
        let hadCache = enabledLists.contains {
            (try? cacheURL($0).checkResourceIsReachable()) == true
        }
        if !isActive {
            uninstall()
        } else if installed.isEmpty {
            await rebuild()
        } else {
            for ucc in SharedWebContent.all { for list in installed { ucc.add(list) } }
        }
        earlyLookup = nil
        rulesSettled = true
        #if ARTEMIS_LAB
            Bench.markOnce("rules settled")
        #endif
        await loadAdultHosts()
        // a self-test or lab launch asks no host: a record that needs the lists fetches them
        guard isActive, !AppStorageLocation.isTestRun else { return }
        // with cached rules already in, a newer download reaches pages as they
        // next load; with only the starter list in, open pages run again
        await refreshIfStaleLocked(reloadTabs: !hadCache)
    }

    /// ask the hosts about the lists past their expiry, inside the serialized section
    private func refreshIfStaleLocked(reloadTabs: Bool) async {
        guard enabledLists.contains(where: { !isFresh($0) }) else { return }
        await updateListsLocked(force: false, reloadTabs: reloadTabs)
    }

    func cacheURL(_ list: Blocklist) -> URL {
        cacheDirectory.appendingPathComponent("\(list.id).txt")
    }

    /// when its host last answered for `list`: the cached copy's modification date
    private func checked(_ list: Blocklist) -> Date? {
        try? cacheURL(list).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func isFresh(_ list: Blocklist) -> Bool {
        let stated = UserDefaults.standard.double(forKey: list.expiryKey)
        return checked(list).map { Date().timeIntervalSince($0) < (stated > 0 ? max(stated, Self.minimumAge) : Self.defaultAge) } ?? false
    }

    /// a list's `! Expires:` line in seconds
    static func expiry(in text: String) -> TimeInterval? {
        guard let stated = text.prefix(4096).firstMatch(of: #/(?m)^! Expires: (\d+) (day|hour)/#),
            let count = TimeInterval(stated.1)
        else { return nil }
        return count * (stated.2 == "day" ? 86_400 : 3600)
    }

    /// bring every enabled list up to date, then convert, compile and install what changed.
    /// `force` asks the hosts even while the copies are current (the Settings button)
    func updateLists(force: Bool) async {
        await serialized { await self.updateListsLocked(force: force, reloadTabs: true) }
    }

    private func updateListsLocked(force: Bool, reloadTabs: Bool) async {
        guard !isUpdating else { return }
        isUpdating = true
        lastError = nil
        defer { isUpdating = false }
        let switched = resubscribedBy
        resubscribedBy = nil
        guard !enabledLists.isEmpty else { return await removeLists(reloadTabs: reloadTabs) }

        var sources: [BlockingKind: Sources] = [:]
        var changed = false
        for list in enabledLists {
            if let (text, isNew) = await fetch(list, force: force) {
                await gather(list, text, into: &sources)
                changed = changed || isNew
            }
        }
        guard sources.values.contains(where: { !$0.lists.isEmpty }) else {
            lastError = lastError ?? "no lists available offline"
            await install(
                [.ads: Sources(lists: [Self.starterList], pages: sources[.ads]?.pages)], reloadTabs: reloadTabs, cause: "offline")
            return
        }
        lastUpdated = enabledLists.compactMap(checked).max()
        let resubscribed = UserDefaults.standard.object(forKey: Self.compiledIdentifiersKey) == nil
        guard changed || installed.isEmpty || resubscribed else { return }
        await install(sources, reloadTabs: reloadTabs, cause: resubscribed ? switched ?? "switch" : changed ? "update" : "nothing installed")
    }

    /// one kind's filter lists, and the host list whose pages it blocks whole
    private nonisolated struct Sources: Sendable {
        var lists: [String] = []
        var pages: String?
    }

    private func gather(_ list: Blocklist, _ text: String, into sources: inout [BlockingKind: Sources]) async {
        if list.blocksPages { sources[list.kind, default: Sources()].pages = text } else {
            sources[list.kind, default: Sources()].lists.append(text)
        }
        if list.id == "easyprivacy" { await rememberTrackerHosts(from: text) }
    }

    /// one list from its host, or from the cached copy while that is current or the host fails. the host is
    /// asked with the copy's ETag; a 304 keeps the copy and restarts its clock. `isNew` when the text changed
    func fetch(_ list: Blocklist, force: Bool) async -> (text: String, isNew: Bool)? {
        let cached = cacheURL(list)
        let previous = (try? String(contentsOf: cached, encoding: .utf8)).flatMap { $0.isEmpty ? nil : $0 }
        if !force, isFresh(list), let previous { return (previous, false) }
        do {
            var request = URLRequest(url: list.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            if previous != nil {
                request.setValue(UserDefaults.standard.string(forKey: list.tagKey), forHTTPHeaderField: "If-None-Match")
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            if http?.statusCode == 304, let previous {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.path)
                return (previous, false)
            }
            guard http?.statusCode == 200, let text = String(data: data, encoding: .utf8), !text.isEmpty
            else { throw URLError(.badServerResponse) }
            // the tag must describe the copy on disk, or a later 304 would keep the wrong text
            let isSaved = (try? text.write(to: cached, atomically: true, encoding: .utf8)) != nil
            UserDefaults.standard.set(isSaved ? http?.value(forHTTPHeaderField: "ETag") : nil, forKey: list.tagKey)
            UserDefaults.standard.set(Self.expiry(in: text), forKey: list.expiryKey)
            return (text, text != previous)
        } catch {
            debugLog("blocklist \(list.id) fetch failed: \(error.localizedDescription)")
            lastError = error.localizedDescription
            return previous.map { ($0, false) }
        }
    }

    /// convert, compile and install each kind on its own, converting off the main actor. a kind's
    /// `pages` host list is blocked whole, in a rule list of its own
    private func install(_ sources: [BlockingKind: Sources], reloadTabs: Bool, cause: String) async {
        let fixes = Self.siteFixes
        let qos: QualityOfService = reloadTabs ? .userInitiated : .utility
        let priority: TaskPriority = reloadTabs ? .userInitiated : .utility
        var compiled: [WKContentRuleList] = []
        var converted = FilterConverter.Result()
        let stored = Set((try? await WKContentRuleListStore.default()?.availableIdentifiers()) ?? [])
        for kind in BlockingKind.allCases {
            guard let part = sources[kind] else { continue }
            let before = compiled.count
            let built = await Task.detached(priority: priority) {
                Self.builtByHelper(part.lists, pages: part.pages, kind: kind, qos: qos)
            }.value
            let result: FilterConverter.Result
            let helped: Bool
            if let built, let lists = await Self.storedLists(built.identifiers) {
                result = built.counts
                compiled += lists
                helped = true
            } else {
                helped = false
                let (fresh, pageRule) = await Task.detached(priority: priority) {
                    (FilterConverter.convert(part.lists, extraExceptions: fixes), part.pages.flatMap(FilterConverter.pageBlock))
                }.value
                result = fresh
                for json in [result.json, pageRule].compactMap(\.self) {
                    if let list = await compile(json, kind) { compiled.append(list) }
                }
            }
            if compiled[before...].contains(where: { !stored.contains($0.identifier) }) {
                Self.noteCompile(kind, cause: cause, inHelper: helped)
            }
            converted.ruleCount += result.ruleCount
            converted.droppedCount += result.droppedCount
            converted.overCeilingCount += result.overCeilingCount
        }
        if converted.overCeilingCount > 0 {
            Diagnostics.record(
                area: "blocker", message: "over WebKit's rule ceiling: \(converted.overCeilingCount) rules dropped")
        }
        guard !compiled.isEmpty else {
            if installed.isEmpty, sources[.ads]?.lists != [Self.starterList] {
                await install([.ads: Sources(lists: [Self.starterList])], reloadTabs: reloadTabs, cause: "offline")
            }
            return
        }

        // the same list already in: nothing to swap, and no open page has to run again
        if compiled.map(\.identifier) != installed.map(\.identifier) {
            replaceInstalled(with: compiled)
            if reloadTabs, isActive { Self.reloadLoadedTabs() }
        }
        ruleCount = converted.ruleCount
        droppedCount = converted.droppedCount
        overCeilingCount = converted.overCeilingCount
        // a set switched while this one compiled stays unrecorded, so the update waiting behind it installs
        if resubscribedBy == nil { UserDefaults.standard.set(compiled.map(\.identifier), forKey: Self.compiledIdentifiersKey) }
        UserDefaults.standard.set(Self.fixesFingerprint, forKey: Self.compiledFixesKey)
        UserDefaults.standard.set(
            [converted.ruleCount, converted.droppedCount, converted.overCeilingCount], forKey: Self.compiledStatsKey)
        await pruneStaleCompiledLists(keeping: Set(compiled.map(\.identifier)), of: Set(sources.keys))
        debugLog("blocklists installed: \(converted.ruleCount) rules in \(compiled.count) lists")
    }

    private func compile(_ json: String, _ kind: BlockingKind) async -> WKContentRuleList? {
        do {
            return try await Self.compiled(json, kind)
        } catch {
            // WebKit puts the parser's own message in the help anchor; the
            // localized description is only "compile failed"
            let detail = (error as NSError).userInfo[NSHelpAnchorErrorKey] as? String
            let failure = "rules failed to compile: \(detail ?? error.localizedDescription)"
            debugLog("blocklist \(failure)")
            lastError = failure
            Diagnostics.record(area: "blocker", message: failure)
            return nil
        }
    }

    /// build from the cached lists without the network, reusing the last build's bytecode
    /// while it is still current
    private func rebuild() async {
        guard !enabledLists.isEmpty else { return await removeLists(reloadTabs: false) }
        let defaults = UserDefaults.standard
        let cause =
            defaults.array(forKey: Self.compiledIdentifiersKey) == nil ? "launch, no record"
            : defaults.string(forKey: Self.compiledFixesKey) != Self.fixesFingerprint ? "launch, new rules version"
            : "launch, list missing from store"
        if await installPreviouslyCompiled() { return }
        await installStarter()

        var sources: [BlockingKind: Sources] = [:]
        for list in enabledLists {
            if let text = try? String(contentsOf: cacheURL(list), encoding: .utf8), !text.isEmpty {
                await gather(list, text, into: &sources)
            }
        }
        guard sources.values.contains(where: { !$0.lists.isEmpty }) else { return }
        await install(sources, reloadTabs: true, cause: cause)
    }

    /// the built-in list, converted in-process: small enough for held pages to wait on
    private func installStarter() async {
        let starter = FilterConverter.convert([Self.starterList], extraExceptions: Self.siteFixes)
        guard let list = await compile(starter.json, .ads) else { return }
        replaceInstalled(with: [list])
        rulesSettled = true
        #if ARTEMIS_LAB
            Bench.markOnce("rules settled")
        #endif
        ruleCount = starter.ruleCount
    }

    /// look the last build's lists up by identifier and install them as-is.
    /// false if any is missing, in which case the caller rebuilds from source
    @discardableResult
    func installPreviouslyCompiled() async -> Bool {
        guard let (identifiers, store) = Self.previouslyCompiled() else { return false }
        let defaults = UserDefaults.standard

        let together = PerfFlags.startsLaunchPageEarly, cache = trackerHostsCache, readsEarly = together && trackerHosts.isEmpty
        async let early: Set<String> = readsEarly ? Self.readTrackerHosts(cache) : []
        var lists: [WKContentRuleList] = []
        if together {
            let prefetched = earlyLookup?.identifiers == identifiers ? earlyLookup?.task : nil
            earlyLookup = nil
            let found = if let prefetched { await prefetched.value } else { await Self.lookUp(identifiers, in: store) }
            guard let found else { return false }
            lists = found
        } else {
            for identifier in identifiers {
                guard let list = try? await store.contentRuleList(forIdentifier: identifier)
                else { return false }
                lists.append(list)
            }
        }

        replaceInstalled(with: lists)
        rulesSettled = true
        #if ARTEMIS_LAB
            Bench.markOnce("rules settled")
        #endif
        if let stats = defaults.array(forKey: Self.compiledStatsKey) as? [Int], stats.count == 3 {
            ruleCount = stats[0]
            droppedCount = stats[1]
            overCeilingCount = stats[2]
        }
        if trackerHosts.isEmpty { trackerHosts = together ? await early : await Self.readTrackerHosts(cache) }
        debugLog("blocklists: reused \(lists.count) already-compiled lists")
        return true
    }

    private static func previouslyCompiled() -> ([String], WKContentRuleListStore)? {
        let defaults = UserDefaults.standard
        guard let identifiers = defaults.array(forKey: compiledIdentifiersKey) as? [String],
            !identifiers.isEmpty, let store = WKContentRuleListStore.default(),
            defaults.string(forKey: compiledFixesKey) == fixesFingerprint
        else { return nil }
        return (identifiers, store)
    }

    @ObservationIgnored private var earlyLookup: (identifiers: [String], task: Task<[WKContentRuleList]?, Never>)?

    /// asks the store for the last build's lists at once, so they are found while launch still holds the main thread
    func lookUpEarly() {
        guard earlyLookup == nil, installed.isEmpty, isActive, PerfFlags.startsLaunchPageEarly, PerfFlags.looksUpRulesEarly,
            let (identifiers, store) = Self.previouslyCompiled()
        else { return }
        earlyLookup = (identifiers, Task.immediate { await Self.lookUp(identifiers, in: store) })
    }

    /// every list, asked for all at once and returned in order; nil if any is missing
    private static func lookUp(_ identifiers: [String], in store: WKContentRuleListStore) async -> [WKContentRuleList]? {
        #if ARTEMIS_LAB
            lookUps += 1
        #endif
        return await withCheckedContinuation { done in
            var found = [WKContentRuleList?](repeating: nil, count: identifiers.count), left = identifiers.count
            for (i, identifier) in identifiers.enumerated() {
                store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                    found[i] = list
                    left -= 1
                    if left == 0 { done.resume(returning: found.contains { $0 == nil } ? nil : found.compactMap { $0 }) }
                }
            }
        }
    }

    #if ARTEMIS_LAB
        private static var lookUps = 0

        /// as a later launch: nothing installed, the early lookup asked, then the install; the store lookups it took
        func reinstallsLikeLaunchForTesting() async -> (reused: Bool, prefetched: Bool, lookUps: Int) {
            replaceInstalled(with: [])
            let before = Self.lookUps
            lookUpEarly()
            let prefetched = earlyLookup != nil
            let reused = await installPreviouslyCompiled()
            return (reused, prefetched, Self.lookUps - before)
        }
    #endif

    /// no list subscribed: nothing blocks, not even the starter list
    private func removeLists(reloadTabs: Bool) async {
        let hadLists = !installed.isEmpty
        replaceInstalled(with: [])
        if hadLists, reloadTabs { Self.reloadLoadedTabs() }
        ruleCount = 0
        droppedCount = 0
        overCeilingCount = 0
        UserDefaults.standard.removeObject(forKey: Self.compiledIdentifiersKey)
        UserDefaults.standard.removeObject(forKey: Self.compiledStatsKey)
        await pruneStaleCompiledLists(keeping: [], of: Set(BlockingKind.allCases))
    }

    private func replaceInstalled(with lists: [WKContentRuleList]) {
        for ucc in SharedWebContent.all {
            for list in installed { ucc.remove(list) }
            if isActive { for list in lists { ucc.add(list) } }
        }
        installed = lists
    }

    /// every compile stores a new blob under its content hash, so the superseded ones of `kinds` are
    /// removed; a kind left out keeps its newest, so a site switching it back on compiles nothing
    private func pruneStaleCompiledLists(keeping identifiers: Set<String>, of kinds: Set<BlockingKind>) async {
        guard let store = WKContentRuleListStore.default() else { return }
        let existing = (try? await store.availableIdentifiers()) ?? []
        for identifier in existing
        where kinds.contains(where: { identifier.hasPrefix(Self.prefix($0)) }) && !identifiers.contains(identifier) {
            try? await store.removeContentRuleList(forIdentifier: identifier)
        }
        Self.sweepUnfinishedCompiles()
    }

    /// the default store's folder; WebKit names a list's file "ContentRuleList-<identifier>"
    static var storeDirectory: URL? {
        Bundle.main.bundleIdentifier.flatMap { id in
            FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
                .appendingPathComponent("WebKit/\(id)/ContentRuleLists", isDirectory: true)
        }
    }

    /// removes the mkstemp "ContentRuleListXXXXXX" files an interrupted compile leaves behind. an hour
    /// old at least, so the conversion helper's compile in flight is never touched
    private static func sweepUnfinishedCompiles() {
        guard let folder = storeDirectory,
            let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return }
        for name in names where name.wholeMatch(of: /ContentRuleList[A-Za-z0-9]{6}/) != nil {
            let file = folder.appendingPathComponent(name)
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, Date().timeIntervalSince(modified) > 3600 { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// each fresh compile as "time|kind|helper or app|cause"; the last week, never a host or a URL
    private static func noteCompile(_ kind: BlockingKind, cause: String, inHelper: Bool) {
        let now = Date().timeIntervalSince1970
        let log = (UserDefaults.standard.stringArray(forKey: compileLogKey) ?? [])
            .filter { ($0.split(separator: "|").first.flatMap { Double($0) } ?? 0) > now - 7 * 86_400 }
        let entry = "\(Int(now))|\(kind.rawValue)|\(inHelper ? "helper" : "app")|\(cause)"
        UserDefaults.standard.set(Array((log + [entry]).suffix(200)), forKey: compileLogKey)
    }

    /// the day's compiles counted by "kind, where, cause", for a report's diagnostics
    static var compilesToday: [String: Int] {
        let since = Date().timeIntervalSince1970 - 86_400
        return (UserDefaults.standard.stringArray(forKey: compileLogKey) ?? []).reduce(into: [:]) { counts, entry in
            let parts = entry.split(separator: "|", maxSplits: 3).map(String.init)
            guard parts.count == 4, (Double(parts[0]) ?? 0) > since else { return }
            counts[parts[1...].joined(separator: ", "), default: 0] += 1
        }
    }

    private static func prefix(_ kind: BlockingKind) -> String { "artemis-block-\(kind.rawValue)-" }

    /// nil for a list that isn't ours, as an extension's
    static func kind(ofList identifier: String) -> BlockingKind? {
        BlockingKind.allCases.first { identifier.hasPrefix(prefix($0)) }
    }

    static func identifier(of json: String, _ kind: BlockingKind) -> String { prefix(kind) + digest(json) }

    private static func compiled(_ json: String, _ kind: BlockingKind) async throws -> WKContentRuleList? {
        let store = WKContentRuleListStore.default(), id = identifier(of: json, kind)
        if let existing = try? await store?.contentRuleList(forIdentifier: id) { return existing }
        return try await store?.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json)
    }

    private static func storedLists(_ identifiers: [String]) async -> [WKContentRuleList]? {
        var lists: [WKContentRuleList] = []
        for id in identifiers {
            guard let list = try? await WKContentRuleListStore.default()?.contentRuleList(forIdentifier: id)
            else { return nil }
            lists.append(list)
        }
        return lists
    }

    // MARK: - the conversion helper

    nonisolated static let helperArgument = "convert-blocklists"

    /// `Artemis convert-blocklists <kind>`: lists on stdin, then a NUL and the page-block hosts, compiled into
    /// the shared store; stdout is "identifier rules dropped overCeiling [pageIdentifier]".
    /// The converter's and compiler's heap dies with it
    static func runHelper() -> Never {
        let kind = CommandLine.arguments.dropFirst(2).first.flatMap(BlockingKind.init(rawValue:)) ?? .ads
        // the converter's Debug logging prints, so only this descriptor reaches the parent
        let out = FileHandle(fileDescriptor: dup(STDOUT_FILENO), closeOnDealloc: true)
        dup2(open("/dev/null", O_WRONLY), STDOUT_FILENO)
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let parts = input.split(separator: 0, maxSplits: 1, omittingEmptySubsequences: false)
        let result = FilterConverter.convert([String(decoding: parts[0], as: UTF8.self)], extraExceptions: siteFixes)
        let pageRule = parts.count > 1 ? FilterConverter.pageBlock(String(decoding: parts[1], as: UTF8.self)) : nil
        Task {
            var reply = "\(identifier(of: result.json, kind)) \(result.ruleCount) \(result.droppedCount) \(result.overCeilingCount)"
            for json in [result.json, pageRule].compactMap(\.self) {
                guard (try? await compiled(json, kind)) != nil else { exit(1) }
            }
            if let pageRule { reply += " \(identifier(of: pageRule, kind))" }
            out.write(Data((reply + "\n").utf8))
            exit(0)
        }
        RunLoop.main.run()
        exit(1)
    }

    /// the helper's compiled lists (page block last) and counts, nil when it fails. It reads stdin
    /// to its end before writing, so writing everything first can't deadlock
    nonisolated static func builtByHelper(
        _ sources: [String], pages: String?, kind: BlockingKind, qos: QualityOfService
    ) -> (identifiers: [String], counts: FilterConverter.Result)? {
        guard let binary = Bundle.main.executableURL else { return nil }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = binary
        process.arguments = [helperArgument, kind.rawValue]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = qos
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard (try? process.run()) != nil else { return nil }
        for source in sources { try? writer.write(contentsOf: Data((source + "\n").utf8)) }
        if let pages { try? writer.write(contentsOf: Data([0]) + Data(pages.utf8)) }
        try? writer.close()
        let reply = (try? output.fileHandleForReading.readToEnd()).flatMap { $0 } ?? Data()
        process.waitUntilExit()
        let fields = String(decoding: reply, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard process.terminationStatus == 0, fields.count >= 4 else { return nil }
        let counts = fields[1...3].compactMap { Int($0) }
        guard counts.count == 3 else { return nil }
        return (
            [String(fields[0])] + fields.dropFirst(4).map(String.init),
            FilterConverter.Result(ruleCount: counts[0], droppedCount: counts[1], overCeilingCount: counts[2])
        )
    }

    private static func digest(_ text: String) -> String {
        let hash = SHA256.hash(data: Data(text.utf8))
        return String(hash.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    // MARK: - Artemis' own site fixes

    /// exceptions appended after every converted list. Prime Video's player aborts ("Video
    /// Unavailable") while `amazon-adsystem.com` is blocked on Amazon pages, and YouTube's tears
    /// its stream down while `/api/stats/qoe` is blocked
    static let siteFixes: [ContentRule] = {
        let amazonHosts = [
            "*amazon.co.uk", "*amazon.com", "*amazon.de", "*amazon.fr", "*amazon.es",
            "*amazon.it", "*amazon.ca", "*amazon.co.jp", "*primevideo.com",
        ]
        return [
            ContentRule(
                trigger: .init(
                    urlFilter: "^https?://([^/]+\\.)?amazon-adsystem\\.com",
                    ifDomain: amazonHosts),
                action: .init(type: "ignore-previous-rules")),
            ContentRule(
                trigger: .init(
                    urlFilter: "^https?://([^/]+\\.)?youtube\\.com/api/stats/qoe",
                    ifDomain: ["*youtube.com"]),
                action: .init(type: "ignore-previous-rules")),
        ]
    }()

    /// the most prolific ad and tracker domains, installed until a list first downloads
    private static let starterList: String = {
        let domains = [
            "doubleclick.net", "googlesyndication.com", "google-analytics.com",
            "googleadservices.com", "googletagservices.com", "googletagmanager.com",
            "2mdn.net", "adnxs.com", "advertising.com", "adsystem.com",
            "amazon-adsystem.com", "scorecardresearch.com", "moatads.com",
            "rubiconproject.com", "pubmatic.com", "criteo.com", "criteo.net",
            "taboola.com", "outbrain.com", "quantserve.com", "openx.net",
            "casalemedia.com", "adform.net", "bidswitch.net", "hotjar.com",
            "mixpanel.com", "segment.com", "branch.io", "appsflyer.com",
            "doubleverify.com", "yieldmo.com", "sharethrough.com", "smartadserver.com",
            "teads.tv", "zedo.com", "adroll.com", "bluekai.com", "demdex.net", "krxd.net",
        ]
        return domains.map { "||\($0)^$third-party" }.joined(separator: "\n")
    }()
}
