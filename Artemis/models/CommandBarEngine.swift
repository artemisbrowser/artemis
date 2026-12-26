// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import SwiftUI

/// a runnable command surfaced in the bar, as opposed to somewhere to go
struct CommandAction: Identifiable {
    let id: String
    let title: String
    let symbol: String
    /// extra terms matched beyond the title, so "address" finds Copy Page Link
    let keywords: [String]
    let run: () -> Void
}

/// the bar narrowed to one kind of result
enum CommandScope: String, CaseIterable, Identifiable {
    case tabs, history, actions, spaces

    var id: String { rawValue }
    var token: String { "@" + rawValue }

    var label: String {
        switch self {
        case .tabs: "Tabs"
        case .history: "History"
        case .actions: "Actions"
        case .spaces: "Spaces"
        }
    }

    var symbol: String {
        switch self {
        case .tabs: "square.on.square"
        case .history: "clock.arrow.circlepath"
        case .actions: "command"
        case .spaces: "square.stack"
        }
    }
}

/// where a chosen result should land
enum CommandLaunch {
    case normal
    /// tiled beside whatever you're looking at
    case beside
    /// a floating Scout window
    case scout
    /// replacing the current page instead of opening a tab
    case current
}

/// the host the bar would finish the typed text into
struct CommandAutofill {
    let host: String
    /// the part after what's typed, drawn as the completion
    let completion: String
}

struct CommandItem: Identifiable {
    enum Kind {
        case tab(BrowserTab)
        case closed(ClosedTab)
        case history(HistoryEntry)
        case pageText(PageTextHit)
        /// a page found from a description of it, under "From your history"
        case recall(RecallHit)
        case space(Space)
        case action(CommandAction)
        case bang(Bang?, trigger: String, query: String)
        case suggestion(String)
        case openURL(URL)
        case search(String)
        case scope(CommandScope)
        case answer(Answer)
        /// an earlier search, offered by the empty bar
        case recent(String)
    }

    let id: String
    let kind: Kind
    let title: String
    /// secondary text beside the title: where the result lives, never what ↵ does
    let hint: String
    /// byte offsets in `title` that matched, for highlighting
    let ranges: [Range<Int>]
    let score: Int

    var url: URL? {
        switch kind {
        // a first load not yet committed still names its page
        case .tab(let tab): tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL
        case .closed(let closed): closed.url
        case .history(let entry): entry.url
        case .pageText(let hit): hit.url
        case .recall(let hit): hit.url
        case .openURL(let url): url
        default: nil
        }
    }

    var isSearch: Bool {
        if case .search = kind { return true }
        return false
    }

    var isRecall: Bool {
        if case .recall = kind { return true }
        return false
    }

    /// row heights it takes up; a card is two
    var rows: Int {
        if case .answer(let answer) = kind, answer.isCard { return 2 }
        return 1
    }

    /// rows of one section sit together; ⌘↑ and ⌘↓ step between sections
    fileprivate var section: Int {
        switch kind {
        case .tab: 0
        case .closed: 1
        case .history, .pageText: 2
        case .space: 3
        case .action: 4
        case .answer: 5
        case .bang, .suggestion, .openURL, .search, .scope, .recent: 6
        case .recall: 7
        }
    }

    /// what the bar learns this input meant, so the same keys land here again
    fileprivate var learningKey: String? {
        switch kind {
        case .action(let action): "action:" + action.id
        case .space(let space): "space:" + space.id.uuidString
        case .suggestion, .search, .scope, .bang, .answer, .recent: nil
        default: url?.absoluteString
        }
    }
}

/// builds and runs the command bar's results, every source ranked on one scale
@MainActor
struct CommandBarEngine {
    let manager: TabManager
    /// the feeds the page on screen declares, which a live folder can follow
    var pageFeeds: [URL] = []
    /// the engine picked for this bar only
    var searchEngine: SearchEngine?
    /// ⌥⌘N's bar: no window to act on, so no tabs, spaces, closed tabs or commands,
    /// and every page it opens goes to a Scout window
    var launcher = false

    /// an incognito window reaches only its own tabs: no spaces, no undo stack
    private var spaces: [Space] { manager.kind == .main && !launcher ? manager.spaces : [] }
    private var closedTabs: [ClosedTab] { manager.kind == .main && !launcher ? manager.reopenable : [] }
    /// what the bar learned, for the profile on screen; nothing in incognito
    private var habits: InputHistory? { manager.kind == .incognito ? nil : manager.currentProfile.inputHistory }
    /// what the bar learns into: nothing from a space that locks either
    private var learning: InputHistory? { manager.currentSpace.requiresUnlock ? nil : habits }

    /// base weights per source, added to match quality
    private enum Weight {
        static let tab = 250
        static let space = 170
        static let closed = 130
        static let history = 100
        static let action = 200
        static let pageText = -60
    }

    // MARK: - Results

    func items(
        input: String, scope: CommandScope?, textHits: [PageTextHit], suggestions: [String],
        autofill: CommandAutofill? = nil, answer: Answer? = nil, recall: [RecallHit] = []
    ) -> [CommandItem] {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return recents(scope: scope) }

        if scope == nil, let modes = scopePicker(trimmed) { return modes }

        // row 0 is the host completed in the field, else the input read literally:
        // a bang, an address, else a search. nothing merely matched takes that row
        var head: [CommandItem] = []
        if scope == nil {
            if Bangs.isEnabled, let partial = Bangs.partial(trimmed) {
                // the trigger you typed leads; the others are completions under it
                let literal =
                    partial.isEmpty
                    ? searchItem(trimmed)
                    : Bangs.lookup(partial).map { bangItem($0, query: "") }
                        ?? unknownBangItem(partial, query: "")
                let listed = deduped(
                    [literal] + Bangs.matching(partial, limit: Self.rowLimit).map { bangItem($0, query: "") })
                // the search row closes the list inside rowLimit; for a bare `!` it is the literal
                return deduped(
                    listed.prefix(Self.rowLimit - (literal.isSearch ? 0 : 1)) + [searchItem(trimmed)])
            }
            if Bangs.isEnabled, let (trigger, query) = Bangs.split(trimmed) {
                head.append(
                    Bangs.lookup(trigger).map { bangItem($0, query: query) }
                        ?? unknownBangItem(trigger, query: query))
            } else if URLInput.isPathLike(trimmed) {
                // no disk access per keystroke: run checks the file exists
                head.append(openItem(URL(filePath: (trimmed as NSString).expandingTildeInPath)))
            } else if let url = URLInput.directURL(trimmed) {
                head.append(openItem(url))
            } else {
                head.append(searchItem(trimmed))
            }
            let lead = answer.flatMap { $0.trails ? nil : $0 }
            if let answer = lead ?? LocalAnswers.answer(for: trimmed) ?? CurrencyAnswer.answer(for: trimmed) {
                // above the search row when it's plainly no search; a completed host still takes row 0
                head.insert(answerItem(answer), at: answer.leads && autofill == nil && head[0].isSearch ? 0 : 1)
            }
            if let autofill, let url = URLInput.directURL(autofill.host) { head.insert(openItem(url), at: 0) }
        }

        var ranked = rank(trimmed, scope: scope, textHits: textHits)
        // a command typed by its whole name is no search either
        if head.first?.isSearch == true, let first = ranked.first, case .action(let action) = first.kind,
            action.title.lowercased().trimmingCharacters(in: ["…"]) == trimmed.lowercased() {
            head.insert(ranked.removeFirst(), at: 0)
        }
        let headURLs = head.compactMap(\.url)
        // an open tab stays listed even when its address is row 0
        ranked.removeAll { item in
            if case .tab = item.kind { return false }
            return headURLs.contains { sameTarget($0, item.url) }
        }

        guard scope == nil else { return deduped(head + ranked.prefix(24)) }

        // suggestions arrive late, so they only fill rows below what's shown:
        // the list grows, it never reshuffles under the cursor
        let taken = head.reduce(0) { $0 + $1.rows }
        let matched = ranked.prefix(min(5, Self.rowLimit - taken))
        var tail: [CommandItem] = []
        // an address in row 0 is never also offered as a search
        if !head.contains(where: { $0.isSearch || $0.url != nil }) { tail.append(searchItem(trimmed)) }
        // late too, so only into rows below what's shown; a page already listed isn't again
        let shown = (head + matched).compactMap(\.url)
        let recalled = recall.lazy
            .filter { hit in !ContentBlocker.shared.isAdult(hit.url) && !shown.contains { sameTarget($0, hit.url) } }
            .prefix(max(0, min(Self.recallRows, Self.rowLimit - taken - matched.count - tail.count)))
            .map(recallItem)
        let room = Self.rowLimit - taken - matched.count - tail.count - recalled.count
        tail += suggestions.prefix(max(0, min(4, room))).map(suggestionItem)
        // only into rows nothing else wanted, so it never pushes a row out
        if let answer, answer.trails, room - min(4, suggestions.count) >= 2 { tail.append(answerItem(answer)) }
        return deduped(head + matched + recalled + tail)
    }

    /// what ↵ runs: a modifier means a page to open, which for an answer that only copies is the search under it
    func picked(_ item: CommandItem, of items: [CommandItem], modifiers: EventModifiers) -> CommandItem {
        guard !modifiers.intersection([.shift, .command, .option]).isEmpty, case .answer(let answer) = item.kind,
            case .copy = answer.action
        else { return item }
        return items.first(where: \.isSearch) ?? item
    }

    /// rows the unscoped bar shows; it never scrolls
    static let rowLimit = 8
    /// rows "From your history" takes at most
    static let recallRows = 3

    /// where an answer's value is copied; the self-test gives its own
    static var pasteboard = NSPasteboard.general

    static func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// the first row of the next or previous section, wrapping; `index` is -1 with nothing selected
    static func sectionStart(from index: Int, by delta: Int, in items: [CommandItem]) -> Int {
        let starts = items.indices.filter { $0 == 0 || items[$0].section != items[$0 - 1].section }
        return (delta > 0 ? starts.first { $0 > index } ?? starts.first : starts.last { $0 < index } ?? starts.last) ?? index
    }

    /// the list is keyed by id, so ids must be unique
    private func deduped(_ items: [CommandItem]) -> [CommandItem] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0.id).inserted }
    }

    /// the same page, allowing for the trailing slash a host-only url grows
    private func sameTarget(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs else { return false }
        func key(_ url: URL) -> String {
            var text = url.absoluteString
            if var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                components.scheme = components.scheme?.lowercased()
                components.host = components.host?.lowercased()
                text = components.string ?? text
            }
            return text.hasSuffix("/") ? String(text.dropLast()) : text
        }
        return key(lhs) == key(rhs)
    }

    /// the bar with nothing typed lists the last searches until a scope is picked, then
    /// that scope's most recent
    private func recents(scope: CommandScope?) -> [CommandItem] {
        switch scope {
        case nil:
            (habits?.searches ?? []).map {
                CommandItem(id: "recent-\($0)", kind: .recent($0), title: $0, hint: "", ranges: [], score: 0)
            }
        case .actions: actions.map { actionItem($0, score: 0, ranges: []) }
        case .spaces: spaces.map { spaceItem($0, score: 0, ranges: []) }
        case .history:
            manager.history.entries.lazy
                .filter { [locked = SpaceLock.shared.lockedIDs] in
                    !$0.isHidden(by: locked) && !ContentBlocker.shared.isAdult($0.url)
                }
                .prefix(20)
                .map { historyItem($0, score: 0, ranges: []) }
        case .tabs:
            manager.switchableTabs
                .sorted { $0.lastAccessed > $1.lastAccessed }
                .prefix(24)
                .map { tabItem($0, score: 0, ranges: []) }
        }
    }

    /// "@" and its prefixes offer the modes themselves
    private func scopePicker(_ input: String) -> [CommandItem]? {
        guard !launcher, input.hasPrefix("@"), !input.contains(" ") else { return nil }
        let key = String(input.dropFirst()).lowercased()
        let modes = CommandScope.allCases.filter { key.isEmpty || $0.rawValue.hasPrefix(key) }
        guard !modes.isEmpty else { return nil }
        return modes.map {
            CommandItem(
                id: "scope-\($0.rawValue)", kind: .scope($0), title: "Search \($0.label)",
                hint: $0.token, ranges: [], score: 0)
        }
    }

    private func rank(
        _ query: String, scope: CommandScope?, textHits: [PageTextHit]
    ) -> [CommandItem] {
        let needle = CommandMatcher.needle(query)
        let mask = CommandMatcher.mask(needle)
        let boosts = habits?.boosts(for: query) ?? [:]
        let now = Date()
        let locked = SpaceLock.shared.lockedIDs
        var out: [CommandItem] = []

        var openURLs: Set<String> = []
        if !launcher, scope == nil || scope == .tabs {
            var scored: [CommandItem] = []
            for tab in manager.switchableTabs {
                let address = ((tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL)?.absoluteString ?? "").lowercased()
                let title = CommandMatcher.match(needle, tab.displayTitle.lowercased())
                let best = max(title?.score ?? -1, CommandMatcher.match(needle, address)?.score ?? -1)
                guard best >= 0 else { continue }
                let boost = (tab.url ?? tab.lastAttemptedURL).map { boosts[$0.absoluteString] ?? 0 } ?? 0
                scored.append(
                    tabItem(
                        tab, score: best + Weight.tab + boost,
                        ranges: (title?.score ?? -1) >= best ? (title?.ranges ?? []) : []))
            }
            scored.sort { $0.score > $1.score }
            // every matching tab, not just the listed ones, so a cut tab never
            // returns as a history row
            openURLs = Set(scored.compactMap { $0.url?.absoluteString })
            out += scored.prefix(8)
        }

        if scope == nil || scope == .spaces {
            for space in spaces {
                guard let match = CommandMatcher.match(needle, space.name.lowercased()) else {
                    continue
                }
                let boost = boosts["space:" + space.id.uuidString] ?? 0
                out.append(
                    spaceItem(
                        space, score: match.score + Weight.space + boost, ranges: match.ranges))
            }
        }

        var closedURLs: Set<String> = []
        if scope == nil {
            var scored: [CommandItem] = []
            for closed in closedTabs
            where !openURLs.contains(closed.url.absoluteString) {
                let title = CommandMatcher.match(needle, closed.title.lowercased())
                let address = CommandMatcher.match(needle, closed.url.absoluteString.lowercased())
                let best = max(title?.score ?? -1, address?.score ?? -1)
                guard best >= 0 else { continue }
                let boost = boosts[closed.url.absoluteString] ?? 0
                scored.append(
                    closedItem(
                        closed, score: best + Weight.closed + boost,
                        ranges: (title?.score ?? -1) >= best ? (title?.ranges ?? []) : []))
            }
            scored.sort { $0.score > $1.score }
            closedURLs = Set(scored.compactMap { $0.url?.absoluteString })
            out += scored.prefix(3)
        }

        if scope == nil || scope == .history {
            let covered = openURLs.union(closedURLs)
            let depth = scope == .history ? 30 : 12
            // pages that differ only by query or fragment read as the same row
            var seen: Set<String> = []
            for match in manager.history.rankedMatches(needle, mask: mask, limit: depth, now: now, hiding: locked)
            where !covered.contains(match.entry.url.absoluteString)
                && !ContentBlocker.shared.isAdult(match.entry.url)
                && seen.insert(match.entry.title + Self.address(match.entry.url)).inserted {
                let boost = boosts[match.entry.url.absoluteString] ?? 0
                out.append(
                    historyItem(
                        match.entry, score: match.score + Weight.history + boost,
                        ranges: match.titleRanges))
            }
        }

        if !launcher, scope == nil || scope == .actions {
            for action in actions {
                let title = CommandMatcher.match(needle, action.title.lowercased())
                let keyword = action.keywords
                    .compactMap { CommandMatcher.match(needle, $0.lowercased())?.score }.max()
                let best = max(title?.score ?? -1, keyword ?? -1)
                // outside the actions scope a command needs a contiguous match
                guard best >= (scope == .actions ? 0 : CommandMatcher.Tier.substring)
                else { continue }
                let boost = boosts["action:" + action.id] ?? 0
                out.append(
                    actionItem(
                        action, score: best + Weight.action + boost,
                        ranges: (title?.score ?? -1) >= best ? (title?.ranges ?? []) : []))
            }
        }

        if scope == nil {
            let covered = Set(out.compactMap { $0.url?.absoluteString })
            // the index carries no space, so a page's text follows its history entry while one exists
            let hidden = locked.isEmpty || textHits.isEmpty ? [] : Set(
                manager.history.entries.lazy
                    .filter { entry in entry.isHidden(by: locked) && textHits.contains { $0.url == entry.url } }.map(\.url))
            for hit in textHits where !covered.contains(hit.url.absoluteString) && !hidden.contains(hit.url) {
                out.append(
                    CommandItem(
                        id: "text-" + hit.id, kind: .pageText(hit), title: hit.title,
                        hint: hit.snippet, ranges: [],
                        score: CommandMatcher.Tier.substring + Weight.pageText))
            }
        }

        out.sort { $0.score > $1.score }
        return out
    }

    // MARK: - Autofill

    /// the host the bar would finish the input into; only a well-worn host
    /// clearly ahead of any other with the same prefix
    func autofill(for input: String) -> CommandAutofill? {
        let typed = input.lowercased()
        guard typed.count >= 2, !typed.contains(" "), !typed.contains("://"), !typed.hasPrefix("!"),
            typed.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" })
        else { return nil }

        let now = Date()
        var best: (host: String, port: Int?, frecency: Double)?
        var runnerUp: Double = 0
        // a known site spelled out in full is where the user is going, never a longer host it begins
        var known = false

        // hosts compete bare; the winner is offered with the port of its strongest entry
        func offer(_ host: String, port: Int?, _ frecency: Double) {
            guard host.count > typed.count else {
                if host == typed { known = true }
                return
            }
            guard let current = best else {
                best = (host, port, frecency)
                return
            }
            if host == current.host {
                if frecency > current.frecency { best = (host, port, frecency) }
            } else if frecency > current.frecency {
                runnerUp = max(runnerUp, current.frecency)
                best = (host, port, frecency)
            } else {
                runnerUp = max(runnerUp, frecency)
            }
        }

        for (entry, frecency) in manager.history.autofillCandidates(typed, now: now, hiding: SpaceLock.shared.lockedIDs).prefix(24)
        where !ContentBlocker.shared.isAdult(entry.url) {
            offer(entry.autofillHost, port: entry.url.port, frecency)
        }
        for tab in manager.switchableTabs {
            guard var host = tab.faviconHost?.lowercased() else { continue }
            if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
            guard host.hasPrefix(typed) else { continue }
            offer(host, port: (tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL)?.port, 6)
        }

        guard !known, let winner = best, winner.frecency >= 2, winner.frecency >= 1.5 * runnerUp
        else { return nil }
        let host = winner.port.map { winner.host + ":\($0)" } ?? winner.host
        return CommandAutofill(host: host, completion: String(host.dropFirst(typed.count)))
    }

    // MARK: - Running

    /// where the held modifiers send a result; ⇧ never reaches Scout from incognito,
    /// whose pages must stay on the window's own jar
    func launch(for modifiers: EventModifiers, address: Bool) -> CommandLaunch {
        if launcher { return .normal }
        if modifiers.contains(.shift), manager.kind != .incognito { return .scout }
        if modifiers.contains(.command) { return .beside }
        if modifiers.contains(.option) || address { return .current }
        return .normal
    }

    func run(_ item: CommandItem, input: String, launch: CommandLaunch) {
        // a pick from another profile's space is never learned into this one
        let profile: Profile.ID? =
            switch item.kind {
            case .tab(let tab): tab.profileID
            case .closed(let closed): spaces.first { $0.id == closed.spaceID }?.profileID
            default: manager.currentProfile.id
            }
        if let key = item.learningKey, profile == manager.currentProfile.id {
            learning?.record(input: input, key: key)
        }
        switch item.kind {
        case .tab(let tab):
            if launch == .beside { manager.openBeside(tab) } else { manager.focus(tab) }
        case .space(let space):
            manager.selectSpace(space)
        case .action(let action):
            action.run()
        case .closed(let closed):
            // the row was built earlier: its space may have locked since
            guard manager.reopenable.contains(where: { $0.id == closed.id }) else { break }
            if launch == .normal { manager.reopen(closed) } else { open(closed.url, launch) }
        case .history(let entry):
            if manager.kind != .incognito { manager.history.markTyped(entry.url) }
            open(entry.url, launch)
        case .pageText(let hit):
            open(hit.url, launch)
        case .recall(let hit):
            open(hit.url, launch)
        case .openURL(var url):
            // a missing file is a search
            if url.isFileURL, let resolved = URLInput.resolve(input, engine: searchEngine ?? manager.currentProfile.searchEngine) {
                url = resolved
            }
            // an app link the owner entered is the owner's own ask
            if ExternalSchemes.canOffer(url) {
                if ExternalSchemes.handlerName(for: url) != nil {
                    if launcher { QuickLaunch.previousApp = nil }
                    ExternalSchemes.open(url)
                }
                break
            }
            if manager.kind != .incognito { manager.history.markTyped(url) }
            open(url, launch)
        case .bang(let bang, let trigger, let query):
            let url = bang?.url(for: query) ?? Bangs.fallbackURL(trigger: trigger, query: query)
            if let url { open(url, launch) }
        case .suggestion(let text), .search(let text), .recent(let text):
            learning?.recordSearch(text)
            if let url = (searchEngine ?? manager.currentProfile.searchEngine).searchURL(for: text) { open(url, launch) }
        case .answer(let answer):
            switch answer.action {
            case .copy(let text): Self.copy(text)
            case .open(let url):
                if url.scheme == "https" {
                    open(url, launch)
                } else {
                    if launcher { QuickLaunch.previousApp = nil }
                    NSWorkspace.shared.open(url)
                }
            }
        case .scope:
            break
        }
    }

    private func open(_ url: URL, _ launch: CommandLaunch) {
        if launcher {
            ScoutWindow.open(url, returningTo: QuickLaunch.previousApp)
            return
        }
        // a locked space's own page is never the one loaded into
        let shown = SpaceLock.shared.unlocked(manager.selectedTab, in: manager.currentSpace)
        switch launch {
        case .normal:
            // a blank tab takes the page rather than gaining an empty sibling
            if let tab = shown, tab.isBlank, !tab.isPinned, !tab.isEssential {
                tab.load(url)
            } else if !manager.adoptTopHit(url) {
                manager.newTab(url: url)
            }
        case .current:
            if let tab = shown { tab.load(url) } else { manager.newTab(url: url) }
        case .scout:
            if let delegate = AppDelegate.shared {
                delegate.openScoutWindow(url)
            } else {
                manager.newTab(url: url)
            }
        case .beside:
            manager.openBeside(manager.newTab(url: url, select: false))
        }
    }

    // MARK: - Item builders

    private func tabItem(_ tab: BrowserTab, score: Int, ranges: [Range<Int>]) -> CommandItem {
        CommandItem(
            id: "tab-\(tab.id)", kind: .tab(tab), title: tab.displayTitle,
            hint: (tab.url ?? tab.lastAttemptedURL ?? tab.pendingURL).map(Self.address) ?? "", ranges: ranges, score: score)
    }

    private func spaceItem(_ space: Space, score: Int, ranges: [Range<Int>]) -> CommandItem {
        CommandItem(
            id: "space-\(space.id)", kind: .space(space), title: space.name,
            hint: "", ranges: ranges, score: score)
    }

    private func closedItem(_ closed: ClosedTab, score: Int, ranges: [Range<Int>]) -> CommandItem {
        CommandItem(
            id: "closed-\(closed.id)", kind: .closed(closed), title: closed.title,
            hint: Self.address(closed.url), ranges: ranges, score: score)
    }

    private func recallItem(_ hit: RecallHit) -> CommandItem {
        CommandItem(
            id: "recall-" + hit.id, kind: .recall(hit), title: hit.title,
            hint: hit.why.isEmpty ? Self.address(hit.url) : hit.why, ranges: [], score: 0)
    }

    private func historyItem(
        _ entry: HistoryEntry, score: Int, ranges: [Range<Int>]
    ) -> CommandItem {
        let address = Self.address(entry.url)
        // a page titled with its own host says nothing its address doesn't
        let titled = !entry.title.isEmpty && !address.hasPrefix(entry.title.lowercased())
        return CommandItem(
            id: "history-\(entry.url.absoluteString)", kind: .history(entry),
            title: titled ? entry.title : address, hint: titled ? address : "",
            ranges: titled ? ranges : [], score: score)
    }

    private func actionItem(
        _ action: CommandAction, score: Int, ranges: [Range<Int>]
    ) -> CommandItem {
        CommandItem(
            id: "action-\(action.id)", kind: .action(action), title: action.title,
            hint: "", ranges: ranges, score: score)
    }

    private func bangItem(_ bang: Bang, query: String) -> CommandItem {
        CommandItem(
            id: "bang-\(bang.trigger)", kind: .bang(bang, trigger: bang.trigger, query: query),
            title: query.isEmpty ? bang.name : "\(bang.name): \(query)",
            hint: "!\(bang.trigger)", ranges: [], score: 0)
    }

    private func unknownBangItem(_ trigger: String, query: String) -> CommandItem {
        CommandItem(
            id: "bang-unknown-\(trigger)", kind: .bang(nil, trigger: trigger, query: query),
            title: query.isEmpty ? "!\(trigger)" : "!\(trigger): \(query)",
            hint: "DuckDuckGo bang", ranges: [], score: 0)
    }

    /// head and tail rows sit where they're put; only `rank` reads a score
    private func openItem(_ url: URL) -> CommandItem {
        CommandItem(
            id: "url-\(url.absoluteString)", kind: .openURL(url),
            title: url.absoluteString, hint: "", ranges: [], score: 0)
    }

    private func answerItem(_ answer: Answer) -> CommandItem {
        CommandItem(
            id: "answer-" + answer.id, kind: .answer(answer), title: answer.title, hint: answer.caption, ranges: [],
            score: 0)
    }

    private func searchItem(_ query: String) -> CommandItem {
        CommandItem(
            id: "search-\(query)", kind: .search(query), title: query,
            hint: "", ranges: [], score: 0)
    }

    private func suggestionItem(_ text: String) -> CommandItem {
        CommandItem(
            id: "suggest-\(text)", kind: .suggestion(text), title: text,
            hint: "", ranges: [], score: 0)
    }

    /// host and path, the way a person reads an address: no scheme, www,
    /// query or trailing slash
    private static func address(_ url: URL) -> String {
        guard var host = url.host() else { return url.absoluteString }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = url.path()
        return path == "/" ? host : host + (path.hasSuffix("/") ? String(path.dropLast()) : path)
    }

    // MARK: - Actions catalog

    /// the action a shortcut names, when the bar would offer it now
    func action(_ id: String) -> CommandAction? { actions.first { $0.id == id } }

    /// every command the bar can run. tab-scoped ones drop out when there's no
    /// tab, so the list never offers something that would do nothing
    private var actions: [CommandAction] {
        var out: [CommandAction] = [
            CommandAction(
                id: "new-space", title: "New Space…", symbol: "plus.square.on.square",
                keywords: ["create", "workspace"],
                run: { manager.isSpaceCreatorVisible = true }),
            CommandAction(
                id: "new-live-folder", title: "New Live Folder…", symbol: "antenna.radiowaves.left.and.right",
                keywords: ["github", "pull requests", "reviews", "issues", "rss", "atom", "feed", "subscribe"],
                run: { manager.liveFolderDraft = LiveFolderDraft(page: manager.unlockedContentTab?.url) }),
            CommandAction(
                id: "incognito", title: "New Incognito Window", symbol: "eyeglasses",
                keywords: ["private", "burner", "ephemeral", "secret"],
                run: { IncognitoWindow.open() }),
            CommandAction(
                id: "toggle-sidebar", title: "Toggle Sidebar", symbol: "sidebar.left",
                keywords: ["hide", "collapse", "show"], run: { manager.toggleSidebar() }),
            CommandAction(
                id: "library", title: "Library", symbol: "books.vertical",
                keywords: ["archive", "downloads", "history"],
                run: { manager.isLibraryOpen = true }),
            CommandAction(
                id: "history", title: "History", symbol: "clock.arrow.circlepath",
                keywords: ["visited", "trail"], run: { manager.openLibrary(.archive, showing: .history) }),
            CommandAction(
                id: "archive", title: "Archive", symbol: "archivebox",
                keywords: ["old tabs", "stale"], run: { manager.openLibrary(.archive, showing: .tabs) }),
            CommandAction(
                id: "downloads", title: "Downloads", symbol: "arrow.down.circle",
                keywords: ["files", "saved"], run: { manager.openLibrary(.downloads) }),
            CommandAction(
                id: "clear-today", title: "Clear Unpinned Tabs", symbol: "sparkles",
                keywords: ["close all", "tidy", "clean", "today"], run: { manager.clearTodayTabs() }),
            CommandAction(
                id: "feedback", title: "Send Feedback…", symbol: "exclamationmark.bubble",
                keywords: ["bug", "report", "problem", "issue", "crash", "suggestion", "idea"],
                run: {
                    // once the bar has faded, so the screenshot doesn't catch it
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        FeedbackDraft.open(in: manager)
                    }
                }),
            CommandAction(
                id: "gift", title: "\(Gift.title)…", symbol: "gift",
                keywords: ["share", "recommend", "invite", "tell", "ticket"], run: { Gift.open(in: manager) }),
            CommandAction(
                id: "import", title: "Import from Browser…", symbol: "square.and.arrow.down",
                keywords: [
                    "bookmarks", "history", "passwords", "cookies", "spaces", "move", "migrate", "switch", "arc", "dia",
                    "chrome", "safari", "firefox", "zen", "brave", "edge", "opera", "vivaldi", "orion",
                ],
                run: { ImportModel.open(in: manager) }),
            CommandAction(
                id: "settings", title: "Settings", symbol: "gearshape",
                keywords: ["preferences", "config", "options"], run: { SettingsView.open() }),
            CommandAction(
                id: "passwords", title: "Passwords", symbol: "key",
                keywords: ["logins", "passkeys", "keychain", "credentials", "accounts"],
                run: { ProfilesNavigator.show(.passwords, for: manager.currentProfile.id) }),
            CommandAction(
                id: "card-vault", title: "Payment Card Vault", symbol: "creditcard",
                keywords: ["cards", "credit card", "debit card", "checkout", "pay", "autofill", "cvc", "cvv"],
                run: { manager.toggleCardVault() }),
        ]
        if Addons.ID.offered.contains(.easels), Addons.shared.installed.contains(.easels) {
            out.append(CommandAction(
                id: "new-easel", title: "New Easel", symbol: "rectangle.3.group",
                keywords: ["board", "canvas", "whiteboard", "moodboard", "collage", "notes"], run: { manager.newEasel() }))
            if Addons.shared.arcEaselImport {
                out.append(CommandAction(
                    id: "import-arc-easels", title: "Import Arc Easels…", symbol: "square.and.arrow.down",
                    keywords: ["arc", "export all easels", "board"], run: { manager.chooseArcEasels() }))
            }
        }
        if Addons.shared.installed.contains(.capture) {
            out.append(CommandAction(
                id: "captures", title: "Captures", symbol: "camera.viewfinder",
                keywords: ["screenshots", "images"], run: { manager.openLibrary(.captures) }))
        }
        if BoostInjection.isAvailable {
            out.append(CommandAction(
                id: "boosts", title: "Manage Boosts", symbol: "wand.and.stars",
                keywords: ["boost", "styles", "css", "scripts", "import", "export"],
                run: { SettingsSpotlight.shared.reveal(.boosts) }))
        }
        if BoostInjection.isAvailable, manager.kind != .scout, !SpaceLock.shared.isLocked(manager.currentSpace),
            let site = BoostStore.site(of: manager.selectedTab?.url)
        {
            out.append(CommandAction(
                id: "boost-site", title: "Boost This Site", symbol: "wand.and.stars",
                keywords: ["style", "css", "theme", "font", "colour", "color", "dark", "customise", "customize"],
                run: { manager.isBoostPanelVisible = true }))
            out.append(CommandAction(
                id: "boost-zap", title: "Hide Elements on This Page", symbol: "eye.slash",
                keywords: ["zap", "remove", "block element", "boost"], run: { manager.zap() }))
            if let boost = BoostStore.shared.covering(site) {
                out.append(CommandAction(
                    id: "boost-toggle", title: "Turn \(boost.isEnabled ? "Off" : "On") Boost for This Site",
                    symbol: "power", keywords: ["disable", "enable", "style"],
                    run: { BoostStore.shared.boosts.first { $0.id == boost.id }.map { BoostStore.shared.setEnabled($0, !$0.isEnabled) } }))
            }
        }
        // with tabs on top the toolbar is the bar itself
        if !manager.tabsOnTop {
            out.append(CommandAction(
                id: "toolbar", title: BrowserToolbar.isShown ? "Hide Toolbar" : "Show Toolbar",
                symbol: "menubar.rectangle", keywords: ["address bar", "url", "top bar"],
                run: { UserDefaults.standard.set(!BrowserToolbar.isShown, forKey: BrowserToolbar.shownKey) }))
        }
        // an incognito window has no spaces to add to and no way back out of the Library
        if manager.kind != .main {
            out.removeAll {
                [
                    "new-space", "new-live-folder", "new-easel", "import-arc-easels", "import", "library", "history", "archive", "downloads",
                    "captures",
                ].contains($0.id)
            }
        }
        if manager.kind == .main, SortTabs.loose(in: manager.currentSpace).count > 1 {
            out.append(CommandAction(
                id: "sort-tabs", title: "Tidy Tabs", symbol: Broom.name,
                keywords: ["sort", "organise", "organize", "group", "folders", "clean up"],
                run: { manager.tidyTabs() }))
        }
        if manager.kind == .main, !manager.duplicateTabs.isEmpty {
            out.append(CommandAction(
                id: "close-duplicates", title: "Close Duplicate Tabs", symbol: "square.on.square",
                keywords: ["dedupe", "same", "repeated", "tidy", "clean up"],
                run: { manager.closeDuplicateTabs() }))
        }

        if Updates.shared.isEnabled {
            out.append(
                CommandAction(
                    id: "check-updates", title: "Check for Updates…", symbol: "arrow.down.circle",
                    keywords: ["update", "upgrade", "new version", "release", "beta", "nightly"],
                    run: { Updates.shared.checkNow() }))
        }

        if spaces.count > 1 {
            out.append(
                CommandAction(
                    id: "next-space", title: "Next Space", symbol: "arrow.right",
                    keywords: ["switch"], run: { manager.cycleSpace(by: 1) }))
            out.append(
                CommandAction(
                    id: "previous-space", title: "Previous Space", symbol: "arrow.left",
                    keywords: ["switch"], run: { manager.cycleSpace(by: -1) }))
        }

        if let last = closedTabs.first {
            out.append(
                CommandAction(
                    id: "reopen-closed", title: "Reopen “\(last.title)”",
                    symbol: "arrow.uturn.backward",
                    keywords: ["reopen", "closed", "undo", "restore", "tab"],
                    run: {
                        guard manager.reopenable.contains(where: { $0.act === last.act }) else { return }
                        manager.reopen(act: last.act)
                    }))
        }

        guard let tab = manager.unlockedContentTab else { return out }

        if manager.kind == .main, let feed = pageFeeds.first {
            out.append(
                CommandAction(
                    id: "live-folder-feed", title: "Live Folder from This Page’s Feed",
                    symbol: "antenna.radiowaves.left.and.right", keywords: ["rss", "atom", "subscribe", "follow"],
                    run: { manager.newLiveFolder(fromFeed: feed, page: tab) }))
        }

        if manager.watchableSpace(for: tab) != nil {
            out.append(
                CommandAction(
                    id: "watch-page", title: "Watch for Changes…", symbol: "eye",
                    keywords: ["monitor", "notify", "alert", "price", "restock", "tickets", "track"],
                    run: { manager.watchForChanges() }))
        }
        if manager.canCaptureToEasel(tab), Addons.shared.installed.contains(.easels) {
            out.append(
                CommandAction(
                    id: "capture-to-easel", title: "Capture to Easel…", symbol: "rectangle.3.group",
                    keywords: ["easel", "board", "live", "snapshot"], run: { manager.captureToEasel() }))
        }
        if tab.isReaderAvailable || tab.isReaderMode {
            out.append(
                CommandAction(
                    id: "reader", title: tab.isReaderMode ? "Hide Reader" : "Show Reader",
                    symbol: "doc.plaintext", keywords: ["article", "reading", "clean"],
                    run: { Task { await tab.toggleReader() } }))
        }
        if let target = PasswordAutofill.shared.target(in: tab), let login = PasswordAutofill.shared.logins(in: tab).first {
            out.append(
                CommandAction(
                    id: "fill-password", title: "Fill Password", symbol: "key.fill",
                    keywords: ["login", "sign in", "autofill", login.username],
                    run: { Task { await PasswordAutofill.shared.fill(login, into: target, in: tab) } }))
        }
        if tab.url != nil {
            out.append(
                CommandAction(
                    id: "translate-page",
                    title: tab.pageTranslation.isActive ? "Show Original" : "Translate Page",
                    symbol: "translate", keywords: ["language", "on device", "foreign", "original"],
                    run: { Task { await tab.toggleTranslation() } }))
        }
        if !tab.isPrivate, let languages = tab.pageTranslation.languages, let rules = tab.translationRules {
            let language = PageTranslation.name(of: languages.from)
            let always = rules.alwaysTranslates(languages.from)
            out.append(
                CommandAction(
                    id: "translate-always",
                    title: always ? "Stop Always Translating \(language)" : "Always Translate \(language)",
                    symbol: "translate", keywords: ["language", "automatic", "rule"],
                    run: { tab.setAlwaysTranslates(languages.from, !always) }))
            let never = rules.neverTranslates(tab.url)
            out.append(
                CommandAction(
                    id: "translate-never",
                    title: never ? "Allow Translating This Site" : "Never Translate This Site",
                    symbol: "translate", keywords: ["language", "automatic", "rule"],
                    run: { tab.setNeverTranslatesSite(!never) }))
        }
        out.append(
            CommandAction(
                id: "split", title: manager.displayedSplitGroup == nil ? "Split View" : "Unsplit",
                symbol: "rectangle.split.2x1", keywords: ["pane", "side by side", "tile"],
                run: { manager.toggleSplit() }))
        if let group = manager.displayedSplitGroup {
            out.append(
                CommandAction(
                    id: "split-link", title: group.isLinked ? "Unlink Panes" : "Open Links in Other Pane",
                    symbol: "link", keywords: ["pane", "next", "follow", "split", "leader"],
                    run: { manager.toggleSplitLinked(group) }))
        }
        out.append(
            CommandAction(
                id: "pip", title: "Mini-Player", symbol: "pip",
                keywords: ["video", "float", "mini player", "picture in picture", "pip"],
                run: { manager.togglePictureInPicture() }))
        if tab.isOffPinnedURL {
            out.append(
                CommandAction(
                    id: "back-home", title: tab.isEssential ? "Back to Favourite's Page" : "Back to Pinned Page",
                    symbol: "arrow.uturn.backward", keywords: ["pinned url", "reset", "home", "original page", "favorite"],
                    run: { manager.returnToPinnedURL(tab) }))
        }
        out.append(
            CommandAction(
                id: "pin", title: tab.isPinned ? "Unpin Tab" : "Pin Tab", symbol: "pin",
                keywords: ["favorite", "keep"], run: { manager.togglePin(tab) }))
        out.append(
            CommandAction(
                id: "duplicate", title: "Duplicate Tab", symbol: "plus.square.on.square",
                keywords: ["copy", "clone"], run: { manager.duplicateTab(tab) }))
        out.append(
            CommandAction(
                id: "mute", title: tab.isMuted ? "Unmute Tab" : "Mute Tab",
                symbol: tab.isMuted ? "speaker.slash" : "speaker.wave.2",
                keywords: ["sound", "audio", "silence"], run: { tab.toggleMuted() }))
        out.append(
            CommandAction(
                id: "copy-url", title: "Copy Page Link", symbol: "link",
                keywords: ["address", "clipboard", "url", "share"], run: { manager.frontPage?.copyLink(shift: true) }))
        out.append(
            CommandAction(
                id: "copy-markdown", title: "Copy Page Link as Markdown", symbol: "text.badge.plus",
                keywords: ["clipboard", "md"], run: { manager.frontPage?.copyMarkdownLink() }))
        out.append(
            CommandAction(
                id: "find", title: "Find on Page…", symbol: "magnifyingglass",
                keywords: ["search page", "locate"],
                run: {
                    manager.opensFindBarAsking = false
                    manager.isFindBarVisible = true
                }))
        out.append(
            CommandAction(
                id: "zoom-in", title: "Zoom In", symbol: "plus.magnifyingglass",
                keywords: ["bigger", "larger", "text size"], run: { tab.zoomIn() }))
        out.append(
            CommandAction(
                id: "zoom-out", title: "Zoom Out", symbol: "minus.magnifyingglass",
                keywords: ["smaller", "text size"], run: { tab.zoomOut() }))
        out.append(
            CommandAction(
                id: "zoom-reset", title: "Actual Size", symbol: "1.magnifyingglass",
                keywords: ["reset zoom", "100%"], run: { tab.resetZoom() }))
        out.append(
            CommandAction(
                id: "print", title: "Print…", symbol: "printer",
                keywords: ["pdf", "paper"], run: { tab.printPage() }))
        out.append(
            CommandAction(
                id: "export-pdf", title: "Export Page as PDF", symbol: "doc.richtext",
                keywords: ["save", "download"], run: { Task { await tab.export(.pdf) } }))
        out.append(
            CommandAction(
                id: "export-archive", title: "Save Page as Web Archive", symbol: "archivebox",
                keywords: ["save", "offline", "download"], run: { Task { await tab.export(.webArchive) } }))
        if Addons.shared.installed.contains(.capture) {
            out.append(
                CommandAction(
                    id: "capture", title: "Capture…", symbol: "camera.viewfinder",
                    keywords: ["screenshot", "element", "area", "region", "snip", "image"],
                    run: { Addons.capture?.pick(on: tab.webView) }))
            out.append(
                CommandAction(
                    id: "capture-visible", title: "Capture Visible Area", symbol: "macwindow",
                    keywords: ["screenshot", "image", "png"], run: { Task { await Addons.capture?.take(.visible, of: tab.webView) } }))
            out.append(
                CommandAction(
                    id: "export-image", title: "Capture Full Page", symbol: "arrow.up.and.down.text.horizontal",
                    keywords: ["screenshot", "image", "png", "save"],
                    run: { Task { await Addons.capture?.take(.fullPage, of: tab.webView) } }))
        }
        if tab.isCapturing {
            out.append(
                CommandAction(
                    id: "stop-capture", title: "Stop Camera and Microphone", symbol: "video.slash",
                    keywords: ["webcam", "mic", "privacy"], run: { tab.stopCapture() }))
        }
        out.append(
            CommandAction(
                id: "keep-loaded", title: tab.keepsLoaded ? "Stop Keeping Tab Loaded" : "Keep Tab Loaded",
                symbol: "lock", keywords: ["sleep", "hibernate", "memory"],
                run: { manager.toggleKeepsLoaded(tab) }))
        if DevMode.isEnabled, !tab.isPrivate, let scheme = tab.url?.scheme, scheme == "http" || scheme == "https" {
            out.append(
                CommandAction(
                    id: "developer-mode", title: "Turn \(DevMode.isOn(tab.url) ? "Off" : "On") Developer Mode for This Site",
                    symbol: "terminal", keywords: ["dev", "localhost", "console", "debug", "developer mode"],
                    run: { DevMode.toggle(for: tab) }))
        }
        for plugin in AddonPlugins.shared.commands {
            out.append(
                CommandAction(
                    id: plugin.id, title: plugin.command.title(tab.madeWebView), symbol: plugin.command.symbol,
                    keywords: plugin.command.keywords, run: { plugin.command.run(tab.webView) }))
        }
        if !Addons.shared.installed.contains(.devTools) {
            out.append(
                CommandAction(
                    id: "add-devtools", title: "Add Developer Tools", symbol: "curlybraces",
                    keywords: ["web inspector", "devtools", "debug", "console"], run: { manager.card = .addon(.devTools) }))
        }
        out.append(
            CommandAction(
                id: "close", title: "Close Tab", symbol: "xmark",
                keywords: ["quit", "dismiss"], run: { manager.closeSelectedTab() }))
        return out
    }
}
