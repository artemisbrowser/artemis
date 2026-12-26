// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// where ⌘ held alone spreads the bar's scopes: on a ring round the magnifier, or hugging the bar's leading end
enum ScopeLayout: String, CaseIterable {
    case ring, hug
    static let key = "commandBarScopeLayout"

    var label: String { self == .ring ? "Ring" : "Snug" }
}

/// how long ⌘ is held alone before the bar's scopes come out
enum ScopeHold: String {
    case off, now, short, long
    /// ⌘ still down from the ⌘T that opened the bar
    static let openedKey = "commandBarHoldAfterOpening"
    /// ⌘ pressed with the bar already open
    static let pressedKey = "commandBarHoldWhileOpen"

    var delay: Double? {
        switch self {
        case .off: nil
        case .now: 0
        case .short: 0.3
        case .long: 1
        }
    }
}

/// the command bar (⌘T): one input for switching tabs, opening urls, searching
/// the web, jumping between spaces and running commands
struct CommandBar: View {
    /// editing the page's address (⌘L, the url pill): starts on its url and
    /// opens in this tab
    var address = false
    /// inside the AddressBar growing out of the pill, which draws the glass
    var grown = false
    /// ⌥⌘N's bar, in `QuickLaunch`'s panel over any app; see `CommandBarEngine.launcher`
    var launcher = false
    /// false while it closes: it takes no seed and no focus
    var live: () -> Bool = { true }
    /// counts worked out again since launch; none come once the bar closes
    private(set) static var ticks = 0
    #if ARTEMIS_LAB
        /// ranks since launch, and those whose rows came out exactly as they were
        private(set) static var ranks = 0
        private(set) static var idleRanks = 0
        /// the titles and addresses last listed
        private(set) static var listed: [String] = []
    #endif
    @Environment(TabManager.self) private var tabManager
    @Environment(\.colorScheme) private var colorScheme
    /// the field's text: what was typed, then any host completion, selected
    @State private var query = ""
    /// what was typed, without the completion
    @State private var typed = ""
    /// the text `autofill` last wrote, so its own write isn't read as typing
    @State private var written: String?
    @State private var selection: TextSelection?
    /// -1 while the empty bar lists recent searches, so ↵ and ⌫ touch none until one is picked
    @State private var selectedIndex = -1
    /// which of the selected answer's boxes ↵ and ⌘C take: 0 is the title's
    @State private var part = 0
    @State private var items: [CommandItem] = []
    /// the host completion standing selected in the field
    @State private var fill: CommandAutofill?
    /// the bang ⇥ would arm, set in `refresh()`
    @State private var tabBang: Bang?
    /// full-text hits and engine suggestions arrive late; both are held so the
    /// item list can stay a synchronous function of what's typed
    @State private var textHits: [PageTextHit] = []
    @State private var suggestions: [String] = []
    /// pages found for a question about the past, under "From your history"
    @State private var recall: [RecallHit] = []
    /// true once the arrows have picked a row for this input, which a late section then leaves alone
    @State private var hasChosen = false
    /// an answer worked out after the keystroke, keyed by what it's for; nil once nothing was found
    @State private var late: (request: LateAnswer, answer: Answer?)?
    /// the engine the magnifier's menu picked for this bar only
    @State private var searchEngine: SearchEngine?
    /// the page's declared feeds, read once the bar is up
    @State private var pageFeeds: [URL] = []
    /// hover only takes the selection once the pointer has actually moved, so a
    /// list scrolling under a resting cursor can't steal the arrow keys' place
    @State private var pointerMoved = false
    /// in screen space: a list moving under a still pointer reports hover too
    @State private var lastPointer: CGPoint?
    @State private var heldModifiers: EventModifiers = []
    @State private var flagsMonitor: Any?
    /// the scopes fanned out of the magnifier while ⌘ is held alone
    @State private var scopesOut = false
    @State private var flight: Flight?
    /// when the ⌘ now held went down alone; nil once a key, another modifier or its release cancels it
    @State private var holdStart: CFTimeInterval?
    /// the bar's top leading corner in the host, for the room the scopes have around it
    @State private var barOrigin = CGPoint.zero
    @AppStorage(ScopeLayout.key) private var layout = ScopeLayout.ring
    @AppStorage(ScopeHold.openedKey) private var holdAfterOpening = ScopeHold.short
    @AppStorage(ScopeHold.pressedKey) private var holdWhileOpen = ScopeHold.now
    /// the modifiers down at this moment; a self-test stands in for the keyboard
    static var liveFlags: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    @FocusState private var isFocused: Bool
    /// where the scopes are drawn, in the host's space, so their clicks reach the bar
    var reach: (CGRect) -> Void = { _ in }
    #if ARTEMIS_LAB
        private(set) static var popOuts = 0
        private(set) static var poppedOut = false
        private(set) static var scopeFrames = [CGRect](repeating: .zero, count: CommandScope.allCases.count)
        private(set) static var magnifierFrame = CGRect.zero
        private(set) static var fieldFrame = CGRect.zero
        private(set) static var symbolFrames = [CGRect](repeating: .zero, count: CommandScope.allCases.count)
        private(set) static var iconSymbol = ""
        /// when the last flight handed its symbol to the field's icon
        private(set) static var landed: CFTimeInterval = 0
        /// each scope's glass as drawn this frame; `scopeFrames` has only where it is going
        private(set) static var drawnFrames = [CGRect](repeating: .zero, count: CommandScope.allCases.count)

        /// notes a scope's glass, `side` across at `offset` from the magnifier, as its animation has it each frame
        private struct Drawn: ViewModifier, Animatable {
            let index: Int
            var offset: CGSize
            var side: CGFloat

            var animatableData: AnimatablePair<CGSize.AnimatableData, CGFloat> {
                get { AnimatablePair(offset.animatableData, side) }
                set { (offset.animatableData, side) = (newValue.first, newValue.second) }
            }

            func body(content: Content) -> some View {
                drawnFrames[index] = CGRect(
                    x: magnifierFrame.midX + offset.width - side / 2, y: magnifierFrame.midY + offset.height - side / 2,
                    width: side, height: side)
                // a body that is only `content` is never called
                return content.opacity(1)
            }
        }
    #endif

    /// a pick with the fan out: the scope flying into the field, the one flying back out of it, and what the
    /// field's icon shows meanwhile
    private struct Flight {
        var landing: CommandScope?
        var leaving: CommandScope?
        var icon: CommandScope?
        var iconHidden = true
        let start: CFTimeInterval
    }

    /// held by the window so the menu's ⌘1–4 can switch it mid-query
    private var scope: CommandScope? {
        get { launcher ? nil : tabManager.commandBarScope }
        nonmutating set { if !launcher { tabManager.commandBarScope = newValue } }
    }

    private enum Metrics {
        static let width: CGFloat = 780
        static let fieldHeight: CGFloat = 56
        static let padding: CGFloat = 18
        static let icon: CGFloat = 22
        static let iconGap: CGFloat = 12
        static let radius: CGFloat = Radius.panel
        static let inset: CGFloat = 8
        static let rowHeight: CGFloat = 40
        static let headerHeight: CGFloat = 26
        /// a scoped list scrolls past this many rows
        static let scopedRows = 9
        static let button: CGFloat = 50
        /// the magnifier's centre from the field's leading edge
        static let magnifier = padding + icon / 2
        /// the ring round the magnifier the scopes sit on
        static let fanRadius: CGFloat = 73.75
        /// `count` scope centres on the ring, trailing-wards and up from the magnifier's, from the top-trailing end; from
        /// where the ring crosses the field's top to where it crosses the bar's leading edge, every gap along it is the
        /// same, bar to scope and scope to scope
        static func fanSpots(_ count: Int) -> [CGSize] {
            let top = asin(fieldHeight / 2 / fanRadius)
            let leading = .pi + acos(magnifier / fanRadius)
            // half a scope along the ring, to where its edge crosses it
            let half = 2 * asin(button / 4 / fanRadius)
            let gap = (leading - top - 2 * half * CGFloat(count)) / CGFloat(count + 1)
            return (0..<count).map { index in
                let angle = top + gap + half + CGFloat(index) * (2 * half + gap)
                return CGSize(width: fanRadius * cos(angle), height: fanRadius * sin(angle))
            }
        }
        /// hugging the bar: each scope's size, and its gap off the bar's outline and off its neighbours
        static let hugButton: CGFloat = 40
        static let hugGap: CGFloat = 8
        static func pill(_ layout: ScopeLayout) -> CGFloat { layout == .ring ? button : hugButton }
        static func spots(_ layout: ScopeLayout, _ count: Int, rows: Bool) -> [CGSize] {
            layout == .ring ? fanSpots(count) : hugged[rows ? 1 : 0][count - 1]
        }
        /// the open fan's size, centred on the magnifier
        static func fan(_ layout: ScopeLayout) -> CGSize { layout == .ring ? ringFan : hugFan }
        private static let ringFan = extent(fanSpots(4), button)
        private static let hugFan = extent(hugged.joined().joined(), hugButton)
        private static func extent(_ spots: some Collection<CGSize>, _ side: CGFloat) -> CGSize {
            CGSize(width: 2 * spots.map { abs($0.width) }.max()! + side, height: 2 * spots.map { abs($0.height) }.max()! + side)
        }
        /// by rows shown, then by count
        private static let hugged = [false, true].map(hugSpots)
        /// for each count up to every scope, centres as `fanSpots` has them, `hugGap` off the bar's outline and off each
        /// other, the run centred by length on the top-leading corner's diagonal; with rows the outline runs far down
        private static func hugSpots(rows: Bool) -> [[CGSize]] {
            let height = rows ? width : fieldHeight
            var outline: [CGPoint] = []
            RoundedRectangle(cornerRadius: rows ? radius : fieldHeight / 2, style: .continuous)
                .path(in: CGRect(x: -magnifier, y: fieldHeight / 2 - height, width: width, height: height))
                .cgPath.flattened(threshold: 0.05)
                .applyWithBlock { if $0.pointee.type != .closeSubpath { outline.append($0.pointee.points[0]) } }
            // the outline pushed out along each normal, every quarter degree from 45° round the leading end to 315°
            let reach = hugGap + hugButton / 2
            let curve = stride(from: 45.0, through: 315, by: 0.25).map { degrees in
                let normal = CGPoint(x: cos(degrees * .pi / 180), y: sin(degrees * .pi / 180))
                let far = outline.max { $0.x * normal.x + $0.y * normal.y < $1.x * normal.x + $1.y * normal.y }!
                return CGPoint(x: far.x + reach * normal.x, y: far.y + reach * normal.y)
            }
            let lengths = zip(curve, curve.dropFirst()).reduce(into: [CGFloat.zero]) { $0.append($0.last! + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y)) }
            /// places on `curve` are fractional indices
            func point(_ at: CGFloat) -> (CGPoint, length: CGFloat) {
                let i = min(Int(at), curve.count - 2), t = at - CGFloat(i)
                let (a, b) = (curve[i], curve[i + 1])
                return (CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), lengths[i] + (lengths[i + 1] - lengths[i]) * t)
            }
            /// where the curve first leaves the circle a scope and a gap round `at`
            func next(_ at: CGFloat) -> CGFloat {
                let (from, _) = point(at), chord = hugButton + hugGap
                var j = Int(at) + 1
                while j < curve.count - 1, hypot(curve[j].x - from.x, curve[j].y - from.y) < chord { j += 1 }
                let (a, b) = (curve[j - 1], curve[j])
                let (dx, dy, fx, fy) = (b.x - a.x, b.y - a.y, a.x - from.x, a.y - from.y)
                let (p, q) = ((fx * dx + fy * dy) / (dx * dx + dy * dy), (fx * fx + fy * fy - chord * chord) / (dx * dx + dy * dy))
                return CGFloat(j - 1) - p + (p * p - q).squareRoot()
            }
            let diagonal = point((135 - 45) * 4).length
            return (1...CommandScope.allCases.count).map { count in
                func run(_ at: CGFloat) -> [CGFloat] { (1..<count).reduce(into: [at]) { run, _ in run.append(next(run.last!)) } }
                var (low, high) = (CGFloat.zero, CGFloat((135 - 45) * 4))
                for _ in 0..<30 {
                    let middle = (low + high) / 2, ends = run(middle)
                    if point(ends.first!).length + point(ends.last!).length < 2 * diagonal { low = middle } else { high = middle }
                }
                return run(low).map { CGSize(width: point($0).0.x, height: point($0).0.y) }
            }
        }
        static let scopeSymbol: CGFloat = 18
        static let iconSymbol: CGFloat = 17
        /// a picked scope's flight into the field, settled before its symbol hands over to the field's icon
        static let flight = 0.45
    }

    static let addressFieldHeight: CGFloat = 44
    static let addressFontSize: CGFloat = 16
    /// where the typed text starts, from the bar's leading edge
    static let textLeading = Metrics.padding + Metrics.icon + Metrics.iconGap

    private var fieldHeight: CGFloat { grown ? Self.addressFieldHeight : Metrics.fieldHeight }

    /// the spaces no row may come from, an incognito window's own included
    private var locked: Set<UUID> {
        let space = tabManager.currentSpace
        return SpaceLock.shared.lockedIDs.union(SpaceLock.shared.isLocked(space) ? [space.id] : [])
    }

    private var engine: CommandBarEngine {
        CommandBarEngine(manager: tabManager, pageFeeds: pageFeeds, searchEngine: searchEngine, launcher: launcher)
    }

    private var restingIndex: Int { typed.isEmpty && scope == nil ? -1 : 0 }

    var body: some View {
        // a capsule while it's only the field, a card once results hang from it
        let shape = RoundedRectangle(
            cornerRadius: items.isEmpty ? fieldHeight / 2 : Metrics.radius,
            style: .continuous)
        Group {
            if grown || launcher {
                field(shape)
            } else {
                // one glass with the field's, so a scope buds off its edge; spacing under the end scopes' 7.4 pt off
                // the bar parts them at rest
                GlassEffectContainer(spacing: 6) {
                    field(shape)
                        #if ARTEMIS_LAB
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("commandBarHost")) } action: { Self.fieldFrame = $0 }
                        #endif
                        .background(alignment: .topLeading) { scopeFan(shape) }
                        // a narrow or short window makes room for the open fan by moving the field
                        .padding(.leading, scopesOut ? max(0, Metrics.fan(layout).width / 2 - Metrics.magnifier - barOrigin.x - 16) : 0)
                        .padding(.top, scopesOut ? max(0, (Metrics.fan(layout).height - Metrics.fieldHeight) / 2 + 8 - barOrigin.y) : 0)
                }
            }
        }
        .frame(maxWidth: Metrics.width)
        .padding(.horizontal, grown ? 0 : 24)
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named("commandBarHost")).origin } action: { barOrigin = $0 }
        .animation(Motion.pop, value: items.isEmpty)
        .onAppear {
            ChanceAnswer.forget()
            if address { startOnAddress() }
            syncModifiers()
            if !address, Self.isCommandAlone(Self.liveFlags()) { armScopes(holdAfterOpening) }
            flagsMonitor.map(NSEvent.removeMonitor)
            // a pointer move carries the keys held now, so it unsticks a missed release
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .mouseMoved, .keyDown]) { event in
                guard event.type == .keyDown else {
                    holdScopes(event)
                    syncModifiers(event.modifierFlags)
                    return event
                }
                // ⌘1–4 with the fan out picks there and keeps it out
                if scopesOut, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
                    let digit = Int(event.charactersIgnoringModifiers ?? ""), CommandScope.allCases.indices.contains(digit - 1)
                {
                    let mode = CommandScope.allCases[digit - 1]
                    if !event.isARepeat { pick(scope == mode ? nil : mode) }
                    return nil
                }
                // still the key that opened the bar: another key folds or disarms the scopes before it repeats
                if event.isARepeat, scopesOut || holdStart != nil { return nil }
                foldScopes()
                // text selected in the field is what ⌘C copies; with none, a selected answer's value
                guard live(), event.charactersIgnoringModifiers == "c",
                    event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                    (event.window?.firstResponder as? NSTextView)?.selectedRange().length == 0,
                    case .answer(let answer) = selected?.kind, !answer.isPending
                else { return event }
                CommandBarEngine.copy(chosen(answer))
                return nil
            }
            refresh()
            DispatchQueue.main.async { isFocused = true }
        }
        .onChange(of: tabManager.commandBarSeed, initial: true) {
            guard live(), !address, !launcher, let seed = tabManager.commandBarSeed else { return }
            tabManager.commandBarSeed = nil
            scope = nil
            query = seed
        }
        .onChange(of: tabManager.commandBarFocusRequest) {
            guard live(), !launcher else { return }
            if address && !grown { startOnAddress() }
            syncModifiers()
            // focus AppKit moved away can leave isFocused reading true, where writing true does nothing
            if BrowserWindows.shared.window(of: tabManager)?.firstResponder is NSTextView {
                isFocused = true
            } else {
                isFocused = false
                DispatchQueue.main.async { if live() { isFocused = true } }
            }
        }
        .onChange(of: tabManager.isCommandBarVisible) { _, shown in
            if !shown, !launcher { tabManager.dropTopHit() }
        }
        .onDisappear {
            if !launcher { tabManager.dropTopHit() }
            scope = nil
            flagsMonitor.map(NSEvent.removeMonitor)
            flagsMonitor = nil
            #if ARTEMIS_LAB
                Self.poppedOut = false
            #endif
        }
        // the release of a ⌘ that took the app away never reaches the monitor
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            foldScopes()
            syncModifiers([])
        }
        #if ARTEMIS_LAB
            .onChange(of: scopesOut) { _, out in
                Self.poppedOut = out
                if out { Self.popOuts += 1 }
            }
        #endif
        .task {
            guard !launcher, tabManager.kind == .main, let tab = tabManager.selectedTab,
                !SpaceLock.shared.isLocked(tabManager.currentSpace)
            else { return }
            let feeds = await tab.declaredFeeds()
            guard !feeds.isEmpty, tabManager.selectedTab === tab else { return }
            pageFeeds = feeds
            refresh()
        }
        // the owner's own words stay as a space locks; what it listed or completed goes
        .onChange(of: locked) {
            if let fill, engine.autofill(for: typed)?.completion != fill.completion {
                self.fill = nil
                written = typed
                query = typed
                selection = TextSelection(insertionPoint: query.endIndex)
            }
            recall = []
            refresh()
        }
        .onChange(of: typed) { part = 0 }
        .onChange(of: query) { _, new in
            guard new != written else { return written = nil }
            written = nil
            enterScopeIfTyped()
            autofill(new)
            holdTopHit()
            // a suggestion for what you typed a moment ago is still right while
            // you're extending it, and wrong the moment you aren't
            let trimmed = typed.trimmingCharacters(in: .whitespaces)
            let prefix = trimmed.lowercased()
            suggestions.removeAll { !$0.lowercased().hasPrefix(prefix) }
            let request =
                scope == nil
                ? LateAnswer(
                    trimmed, web: WebAnswers.isEnabled && WebAnswers.mayAsk(trimmed, incognito: tabManager.kind == .incognito),
                    unasked: tabManager.currentProfile.suggestsSearches && fill == nil) : nil
            if request != late?.request { late = request.map { ($0, $0.held(in: tabManager.currentProfile.id)) } }
            selectedIndex = restingIndex
            pointerMoved = false
            hasChosen = false
            refresh()
        }
        .onChange(of: scope) {
            fill = nil
            holdTopHit()
            late = nil
            selectedIndex = restingIndex
            refresh()
        }
        // a live count works itself out again each time its value turns over, until the bar closes
        .task(id: counting.map { [$0.from.timeIntervalSinceReferenceDate, $0.every] }) {
            guard let tick = counting else { return }
            while true {
                let phase = Date().timeIntervalSince(tick.from).truncatingRemainder(dividingBy: tick.every)
                try? await Task.sleep(for: .seconds((phase >= 0 ? tick.every - phase : -phase) + 0.01))
                guard !Task.isCancelled, live() else { return }
                Self.ticks += 1
                refresh()
            }
        }
        .task(id: late?.request) {
            guard let request = late?.request else { return }
            // an unasked article is skipped when a row already opens a tab or history page
            if case .wikipedia(_, asked: false) = request, items.contains(where: { $0.url != nil && !$0.isSearch }) {
                return
            }
            let found = await request.answer(profile: tabManager.currentProfile.id)
            guard !Task.isCancelled, late?.request == request, found != nil || late?.answer != nil else { return }
            late = (request, found)
            refresh()
        }
        // searching the page-text index is async and off the main thread; the
        // short-query guard keeps a two-letter query from matching half the web
        .task(id: typed) {
            let trimmed = typed.trimmingCharacters(in: .whitespaces)
            guard scope == nil, trimmed.count >= 3,
                UserDefaults.standard.bool(forKey: FullTextIndex.enabledKey)
            else {
                if !textHits.isEmpty {
                    textHits = []
                    refresh()
                }
                return
            }
            let hits = await tabManager.currentProfile.pageIndex.search(trimmed, limit: 4)
            guard !Task.isCancelled else { return }
            textHits = hits
            refresh()
        }
        // a question about the past: what's local lands at once, the model's order and reasons after
        .task(id: [typed, locked] as [AnyHashable]) {
            let found = scope == nil ? await HistoryRecall.find(typed, for: tabManager) : nil
            guard !Task.isCancelled else { return }
            guard let found else {
                if !recall.isEmpty { show([]) }
                return
            }
            show(found.hits)
            guard !found.hits.isEmpty, HistoryRecall.reranker != nil || Addons.canRun(IntelligenceKeys.askHistory) else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let picked = await HistoryRecall.rerank(found.query.question, found.hits), !Task.isCancelled
            else { return }
            show(picked)
        }
        // engine completions: opt-in, never from incognito, and debounced
        // so a fast typist doesn't fire a request per character
        .task(id: typed) {
            let trimmed = typed.trimmingCharacters(in: .whitespaces)
            guard scope == nil, tabManager.currentProfile.suggestsSearches, WebAnswers.mayAsk(trimmed, incognito: tabManager.kind == .incognito) else {
                if !suggestions.isEmpty {
                    suggestions = []
                    refresh()
                }
                return
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let profile = tabManager.currentProfile
            let fetched = await SearchSuggest.suggestions(for: trimmed, profile: profile.id, engine: profile.searchEngine)
            guard !Task.isCancelled, fetched != suggestions else { return }
            suggestions = fetched
            refresh()
        }
        .onKeyPress(keys: [.downArrow, .upArrow], phases: [.down, .repeat]) { press in
            let delta = press.key == .downArrow ? 1 : -1
            guard press.modifiers.contains(.command), !items.isEmpty else { return move(delta) }
            return select(CommandBarEngine.sectionStart(from: selectedIndex, by: delta, in: items))
        }
        .onKeyPress(.tab, phases: .down) { press in
            press.modifiers.contains(.shift) ? move(-1) : acceptCompletionOrMove(1)
        }
        // the field moves the caret past the completion itself
        .onKeyPress(keys: [.rightArrow, .end], phases: .down) { press in
            guard fill == nil, press.key == .rightArrow, press.modifiers.isDisjoint(with: [.shift, .command, .option, .control]), case .answer(let answer) = selected?.kind,
                part < answer.parts.count, let field = NSApp.keyWindow?.firstResponder as? NSTextView,
                field.selectedRange() == NSRange(location: field.string.utf16.count, length: 0)
            else {
                acceptFill()
                return .ignored
            }
            return choose(part + 1, of: answer)
        }
        // back along the boxes; from the title's the caret moves as ever
        .onKeyPress(.leftArrow, phases: .down) { press in
            guard part > 0, press.modifiers.isDisjoint(with: [.shift, .command, .option, .control]), case .answer(let answer) = selected?.kind else { return .ignored }
            return choose(part - 1, of: answer)
        }
        // taken before the field sees it, so the field never ends editing on the way out
        .onKeyPress(.return, phases: .down) { press in
            let held = press.modifiers.intersection([.shift, .command, .option])
            guard !held.isEmpty || PerfFlags.takesReturnBeforeField else { return .ignored }
            submit(press.modifiers)
            return .handled
        }
        .onKeyPress(.escape) {
            if fill != nil {
                query = typed
            } else if address {
                close()
            } else if !query.isEmpty {
                query = ""
            } else if scope != nil {
                scope = nil
            } else {
                close()
            }
            return .handled
        }
        .onKeyPress(.delete) {
            guard query.isEmpty else { return .ignored }
            if case .recent(let text) = selected?.kind {
                tabManager.currentProfile.inputHistory.forgetSearch(text)
                refresh()
                return .handled
            }
            guard scope != nil else { return .ignored }
            scope = nil
            return .handled
        }
    }

    private func startOnAddress() {
        scope = nil
        // the address the pill shows: a tab waking or mid-load has no committed url yet
        let tab = tabManager.unlockedContentTab
        let url = tab?.requestedURL ?? tab?.url ?? tab?.lastAttemptedURL ?? tab?.pendingURL
        // an extension's new tab page reads as the empty address of a blank tab
        query = url == ExtensionManager.shared.newTabPage(for: tabManager)?.url ? "" : url?.absoluteString ?? ""
        // centred, the whole address is selected so typing replaces it
        if !grown { selection = TextSelection(range: query.startIndex..<query.endIndex) }
    }

    // MARK: - Results

    /// late results keep whatever row you'd moved to; only typing sends you back
    /// to the top, where what you typed always sits
    private func refresh() {
        let held = selectedIndex == 0 ? nil : selected?.id
        tabBang = scope == nil ? Bangs.tabTarget(typed) : nil
        #if ARTEMIS_LAB
            let rows = { items.map { $0.id + "|" + $0.title + "|" + $0.hint } }
            let before = rows()
        #endif
        items = engine.items(
            input: typed, scope: scope, textHits: textHits, suggestions: suggestions, autofill: fill,
            answer: late?.answer, recall: recall)
        #if ARTEMIS_LAB
            Self.ranks += 1
            if rows() == before { Self.idleRanks += 1 }
            Self.listed = items.map { $0.title + " " + ($0.url?.absoluteString ?? "") }
        #endif
        selectedIndex =
            held.flatMap { id in items.firstIndex { $0.id == id } }
            ?? min(selectedIndex, items.count - 1)
    }

    /// the section's top row takes ↵ from a web search of the question, until the arrows pick a row
    private func show(_ hits: [RecallHit]) {
        recall = hits
        refresh()
        guard !hasChosen, selected?.isSearch == true, let top = items.firstIndex(where: { $0.isRecall }) else { return }
        selectedIndex = top
    }

    /// what ⌘C, ↵ and Tab take from an answer: the chosen box's value
    private func chosen(_ answer: Answer) -> String {
        answer.parts.indices.contains(part - 1) ? answer.parts[part - 1].value : answer.value
    }

    private func choose(_ index: Int, of answer: Answer) -> KeyPress.Result {
        part = index
        let spoken = index == 0 ? answer.title : [answer.parts[index - 1].label, answer.parts[index - 1].value].joined(separator: " ")
        AccessibilityNotification.Announcement(spoken).post()
        return .handled
    }

    private var counting: (from: Date, every: TimeInterval)? {
        items.lazy.compactMap { if case .answer(let answer) = $0.kind { answer.tick } else { nil } }.first
    }

    private var selected: CommandItem? {
        items.indices.contains(selectedIndex) ? items[selectedIndex] : nil
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        guard !items.isEmpty else { return .handled }
        return select(selectedIndex < 0 && delta < 0 ? items.count - 1 : (selectedIndex + delta + items.count) % items.count)
    }

    private func select(_ index: Int) -> KeyPress.Result {
        pointerMoved = false
        hasChosen = true
        selectedIndex = index
        part = 0
        // focus stays in the field, so VoiceOver says nothing of the row on its own
        if let selected { AccessibilityNotification.Announcement("\(selected.title), \(kindName(selected))").post() }
        return .handled
    }

    /// a host is completed only on a single typed character at the end: never on
    /// a deletion, a paste or text still being composed
    private func autofill(_ text: String) {
        let before = typed
        typed = text
        fill = nil
        // the field runs ahead of `text` when keys come faster than SwiftUI updates
        let window: NSWindow? = launcher ? QuickLaunch.panel : BrowserWindows.shared.window(of: tabManager)
        guard let editor = window?.firstResponder as? NSTextView,
            editor.string == text, !editor.hasMarkedText(), scope == nil,
            text.count == before.count + 1, text.hasPrefix(before), let found = engine.autofill(for: text)
        else { return }
        // a vibrant field's selection only blends with the glass once the bar's morph settles
        if let field = editor.delegate as? NSTextField,
            let plain = field.superview?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) {
            field.appearance = NSAppearance(named: plain)
        }
        fill = found
        query = text + found.completion
        written = query
        let completion = query.index(query.startIndex, offsetBy: text.count)..<query.endIndex
        selection = TextSelection(range: completion)
        // in the editor this turn: SwiftUI's own write lands later, over any key typed meanwhile
        editor.string = query
        editor.setSelectedRange(NSRange(completion, in: query))
    }

    /// the top hit loads unseen while it stands, and still while the whole host is typed out
    private func holdTopHit() {
        guard !launcher else { return }
        guard !address, scope == nil else { return tabManager.holdTopHit(nil) }
        let typedHost = typed.lowercased()
        tabManager.holdTopHit(fill?.host ?? (tabManager.heldTopHit?.host == typedHost ? typedHost : nil))
    }

    /// the completion becomes typed text
    private func acceptFill() {
        guard fill != nil else { return }
        fill = nil
        typed = query
    }

    /// ⇥ arms the site search a lone word names, else accepts the host completion,
    /// else walks the list
    private func acceptCompletionOrMove(_ delta: Int) -> KeyPress.Result {
        if let tabBang {
            query = "!\(tabBang.trigger) "
            return .handled
        }
        if fill != nil {
            acceptFill()
            selection = TextSelection(insertionPoint: query.endIndex)
            return .handled
        }
        if case .answer(let answer) = selected?.kind, answer.fills {
            query = chosen(answer)
            selection = TextSelection(insertionPoint: query.endIndex)
            return .handled
        }
        return move(delta)
    }

    /// typing a whole mode token drops you into that mode, chip and all
    private func enterScopeIfTyped() {
        guard !launcher, scope == nil, query.hasPrefix("@"), query.hasSuffix(" ") else { return }
        let token = query.dropFirst().trimmingCharacters(in: .whitespaces).lowercased()
        guard let mode = CommandScope(rawValue: token) else { return }
        enter(mode)
    }

    private func enter(_ mode: CommandScope) {
        scope = mode
        query = ""
    }

    private func submit(_ modifiers: EventModifiers) {
        // pasted or expanded text can arrive with its ↵ before onChange(of: query) reads it;
        // otherwise the rows already match, and a state write here re-renders the closing bar
        // inside the new tab's insert
        if query != typed + (fill?.completion ?? "") {
            typed = query
            fill = nil
            refresh()
        }
        guard let selected else { return }
        execute(engine.picked(selected, of: items, modifiers: modifiers), launch: engine.launch(for: modifiers, address: address))
    }

    private func executeSelected(launch: CommandLaunch) {
        guard let item = selected else { return }
        execute(item, launch: launch)
    }

    private func execute(_ item: CommandItem, launch: CommandLaunch) {
        switch item.kind {
        case .scope(let mode):
            enter(mode)
            return
        // a bang picked while still typing its trigger arms it instead of firing
        // it: "!yt" then a query is the whole point of a bang
        case .bang(let bang, let trigger, let remainder)
        where remainder.isEmpty && bang != nil && !query.hasSuffix(" "):
            query = "!\(trigger) "
            return
        case .answer(let answer) where part > 0 && item.id == selected?.id && !answer.parts.isEmpty:
            CommandBarEngine.copy(chosen(answer))
            close()
        default:
            BrowserTab.afterAsk(of: { engine.run(item, input: typed, launch: launch) }, then: { close() })
        }
    }

    private func close() {
        if launcher { QuickLaunch.close() } else { tabManager.isCommandBarVisible = false }
        // the address bar shrinks back into the pill still showing what it held, and
        // a closing ⌘T bar fades as it was: its next open is a fresh mount
        guard !grown, !PerfFlags.leavesClosingBarAlone else { return }
        query = ""
        textHits = []
        suggestions = []
        recall = []
        late = nil
        searchEngine = nil
    }

    // MARK: - Input

    private func field(_ shape: RoundedRectangle) -> some View {
        VStack(spacing: 0) {
            inputRow

            if !items.isEmpty {
                Rectangle()
                    .fill(.primary.opacity(0.08))
                    .frame(height: 1)
                resultsList
            }
        }
        .frame(maxWidth: .infinity)
        .glassEffect(grown ? .identity : .regular, in: shape)
        // the HIG's dimming layer: text-heavy glass over a busy page stays legible
        .background(shape.fill(grown ? .clear : colorScheme == .dark ? .black.opacity(0.62) : .white.opacity(0.7)))
    }

    private var inputRow: some View {
        HStack(spacing: Metrics.iconGap) {
            fieldIcon
                .frame(width: Metrics.icon, height: Metrics.icon)
                .accessibilityHidden(true)
                #if ARTEMIS_LAB
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("commandBarHost")) } action: { Self.magnifierFrame = $0 }
                #endif

            TextField("URL", text: $query, selection: $selection, prompt: Text(prompt).foregroundStyle(.tertiary))
                .textFieldStyle(.plain)
                .font(grown ? .system(size: Self.addressFontSize) : .title)
                .focused($isFocused)
                .onSubmit { submit([]) }
                .accessibilityActions {
                    if !grown, !launcher {
                        ForEach(CommandScope.allCases) { mode in
                            Button("Search \(mode.label)") { scope = mode }
                        }
                    }
                }

            if let tabBang {
                HStack(spacing: 6) {
                    Text("Search \(tabBang.name)")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    keycap("⇥")
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, Metrics.padding)
        .frame(height: fieldHeight)
    }

    /// the scope you're in, else the icon of whatever ↵ would do, so the field
    /// says it before you press it
    @ViewBuilder
    private var fieldIcon: some View {
        if scope != nil || query.isEmpty || selected?.isSearch != false {
            // one image, so picking a scope swaps the magnifier's symbol rather than the view
            let shown = flight.map(\.icon) ?? scope
            let hidden = flight?.iconHidden ?? false
            Button {
                guard scope == nil else { return pick(nil) }
                NativeMenu.popUp(
                    SearchEngine.allCases.map { engine in
                        (engine.label, { searchEngine = engine == tabManager.currentProfile.searchEngine ? nil : engine })
                    })
            } label: {
                // a scope drawn as its button draws it, so the symbol passes between them unchanged
                Image(systemName: shown?.symbol ?? "magnifyingglass")
                    .font(shown == nil ? .title3 : .system(size: Metrics.scopeSymbol, weight: .medium))
                    .scaleEffect(shown == nil ? 1 : Metrics.iconSymbol / Metrics.scopeSymbol)
                    .foregroundStyle(shown == nil && searchEngine == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(scopeTint))
                    .contentTransition(flight == nil ? .symbolEffect(.replace) : .identity)
                    // a scope's symbol passes to or from its flying button within a frame; only the magnifier fades
                    .animation(shown == nil ? .easeOut(duration: hidden ? 0.3 : 0.2) : nil) { $0.opacity(hidden ? 0 : 1) }
                    .frame(width: Metrics.icon, height: Metrics.icon)
                    .contentShape(Rectangle())
                    #if ARTEMIS_LAB
                        .onChange(of: shown, initial: true) { Self.iconSymbol = shown?.symbol ?? "magnifyingglass" }
                    #endif
            }
            .buttonStyle(.plain)
            .tooltip(scope?.label ?? "Search with…")
            .accessibilityLabel("Search with")
            .animation(Motion.pop, value: scope)
        } else if let selected {
            rowIcon(selected, size: 20)
        }
    }

    private var prompt: String {
        switch scope {
        case .tabs: "Search open tabs"
        case .history: "Search history"
        case .actions: "Run a command"
        case .spaces: "Jump to a space"
        case nil: searchEngine.map { "Search \($0.label)" } ?? "Search or enter URL"
        }
    }

    /// the scopes, each its own glass button under the magnifier until ⌘ sends it to its place on the arc, the bottom
    /// one first; folding, the top one goes back first. The scope in use is the field's icon, the rest spread over the
    /// whole arc. VoiceOver has them as the field's actions
    private func scopeFan(_ shape: RoundedRectangle) -> some View {
        let arc = CommandScope.allCases.filter { $0 != scope }
        let spots = Dictionary(uniqueKeysWithValues: zip(arc, Metrics.spots(layout, arc.count, rows: !items.isEmpty)))
        let pill = Metrics.pill(layout), fan = Metrics.fan(layout)
        // the magnifier at the origin; past the trailing end and, under rows, the bottom, no scope ever reaches
        let outline = shape.path(
            in: CGRect(
                x: -Metrics.magnifier, y: -Metrics.fieldHeight / 2, width: Metrics.width,
                height: items.isEmpty ? Metrics.fieldHeight : Metrics.width))
        return ZStack {
            ForEach(Array(CommandScope.allCases.enumerated()), id: \.element) { index, mode in
                let home = scope == mode
                let flying = flight?.landing == mode || flight?.leaving == mode
                let spot = scopesOut ? spots[mode] ?? .zero : .zero
                let offset = CGSize(width: spot.width, height: -spot.height)
                let glass: CGFloat = scopesOut && !home ? 1 : 0.4
                let symbol = scopesOut && !home ? 1 : home ? Metrics.iconSymbol / Metrics.scopeSymbol : 0.4
                let stagger = flight != nil ? 0 : Double(scopesOut ? CommandScope.allCases.count - 1 - index : index) * 0.03
                let motion = flying ? Motion.sprite : Motion.pop.delay(stagger)
                Button {
                    pick(home ? nil : mode)
                    isFocused = true
                } label: {
                    Image(systemName: mode.symbol)
                        .font(.system(size: Metrics.scopeSymbol, weight: .medium))
                        // turning over the flight, done before the handover; outside a flight the ink is plain or hidden,
                        // so it takes no tint
                        .animation(.easeInOut(duration: 0.4)) { $0.modifier(Ink(tinted: home ? 1 : 0, tint: flight == nil ? .primary : scopeTint)) }
                        .frame(width: pill, height: pill)
                        #if ARTEMIS_LAB
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("commandBarHost")) } action: { Self.symbolFrames[index] = $0 }
                        #endif
                        .scaleEffect(symbol)
                        // inside the glass: the container draws a glass view's content past an outer scale, mask or opacity
                        .mask { FieldCut(offset: offset, field: flying ? Path() : outline) }
                        .animation(nil) { $0.opacity(home && !flying ? 0 : 1) }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle().scale(glass))
                .tooltip(mode.label, keys: ["⌘", "\(index + 1)"])
                #if ARTEMIS_LAB
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("commandBarHost")) } action: { Self.scopeFrames[index] = $0 }
                    .modifier(Drawn(index: index, offset: offset, side: pill * glass))
                #endif
                .offset(offset)
                .allowsHitTesting(!home)
                .animation(motion, value: scopesOut)
                .animation(motion, value: scope)
            }
        }
        // centred on the magnifier; folded, it is one button there, so the page keeps its clicks
        .frame(width: scopesOut ? fan.width : pill, height: scopesOut ? fan.height : pill)
        .allowsHitTesting(scopesOut)
        .accessibilityHidden(true)
        .alignmentGuide(.leading) { $0.width / 2 - Metrics.magnifier }
        .alignmentGuide(.top) { $0.height / 2 - Metrics.fieldHeight / 2 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("commandBarHost")) } action: { reach($0) }
    }

    /// a fresh ⌘ alone arms the fan; anything else held, or its release, folds it
    private func holdScopes(_ event: NSEvent) {
        guard Self.isCommandAlone(event.modifierFlags) else { return foldScopes() }
        guard event.type == .flagsChanged, !heldModifiers.contains(.command) else { return }
        armScopes(holdWhileOpen)
    }

    private static func isCommandAlone(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .shift, .option, .control]) == .command
    }

    private func armScopes(_ hold: ScopeHold) {
        guard let delay = hold.delay, live(), !grown, !launcher else { return }
        guard delay > 0 else { return withAnimation(Motion.pop) { scopesOut = true } }
        let start = CACurrentMediaTime()
        holdStart = start
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard holdStart == start, live() else { return }
            holdStart = nil
            // on a busy main thread this runs ahead of a release already waiting to be heard
            guard Self.isCommandAlone(Self.liveFlags()) else { return }
            withAnimation(Motion.pop) { scopesOut = true }
        }
    }

    /// a key pressed with ⌘ is a chord, never a hold
    private func foldScopes() {
        if holdStart != nil { holdStart = nil }
        guard scopesOut else { return }
        withAnimation(Motion.pop) {
            scopesOut = false
            // still flying out, it goes back cut by the field like the rest
            flight?.leaving = nil
        }
    }

    /// with the fan out, the picked scope flies into the field as its icon and the one there flies back to the arc;
    /// folded, the icon swaps in place
    private func pick(_ new: CommandScope?) {
        guard scopesOut, new != scope else { return withAnimation(Motion.pop) { scope = new } }
        let start = CACurrentMediaTime()
        withAnimation(Motion.pop) {
            flight = Flight(landing: new, leaving: scope, icon: scope, start: start)
            scope = new
        }
        // back to all: the magnifier fades in once the scope's symbol has left with its button
        if new == nil {
            DispatchQueue.main.async {
                guard flight?.start == start else { return }
                flight?.icon = nil
                flight?.iconHidden = false
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Metrics.flight) {
            guard flight?.start == start else { return }
            // the field's icon takes the symbol in the frame its button drops it, before the flight ends
            flight?.landing = nil
            flight?.icon = new
            flight?.iconHidden = false
            #if ARTEMIS_LAB
                Self.landed = CACurrentMediaTime()
            #endif
            DispatchQueue.main.async { if flight?.start == start { flight = nil } }
        }
    }

    /// a glass space has no colour of its own, so it borrows the system's
    private var scopeTint: Color {
        let appearance = tabManager.currentSpace.appearance
        return appearance.fill == .glass ? .accentColor : appearance.accent
    }

    // MARK: - List

    private var resultsList: some View {
        let limit = scope == nil ? CommandBarEngine.rowLimit : Metrics.scopedRows
        let rows = items.reduce(0) { $0 + $1.rows }
        let visible = CGFloat(min(rows, limit))
        let recallStart = items.firstIndex { $0.isRecall }
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index == recallStart {
                            Text("From your history")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .frame(maxWidth: .infinity, minHeight: Metrics.headerHeight, alignment: .bottomLeading)
                                .padding(.bottom, 2)
                                .accessibilityAddTraits(.isHeader)
                        }
                        row(item, isSelected: index == selectedIndex)
                            .id(item.id)
                            .onTapGesture {
                                syncModifiers()
                                execute(item, launch: engine.launch(for: heldModifiers, address: address))
                            }
                            .accessibilityAction { execute(item, launch: engine.launch(for: [], address: address)) }
                            .onHover { hovering in
                                if hovering, pointerMoved { selectedIndex = index }
                            }
                    }
                }
                .padding(Metrics.inset)
                .onContinuousHover { phase in
                    guard case .active = phase else { return }
                    let now = NSEvent.mouseLocation
                    if let lastPointer, lastPointer != now { pointerMoved = true }
                    lastPointer = now
                }
            }
            .scrollDisabled(rows <= limit)
            .scrollIndicators(.never)
            .frame(height: visible * Metrics.rowHeight + Metrics.inset * 2 + (recallStart == nil ? 0 : Metrics.headerHeight + 2))
            .onChange(of: selectedIndex) {
                guard let id = selected?.id else { return }
                proxy.scrollTo(id)
            }
            // a new set of results starts at the top, however far the last set
            // had been scrolled
            .onChange(of: items.map(\.id)) {
                proxy.scrollTo(items.first?.id, anchor: .top)
            }
        }
    }

    private func row(_ item: CommandItem, isSelected: Bool) -> some View {
        Group {
            if case .answer(let answer) = item.kind, answer.plane != nil {
                ViewThatFits(in: .horizontal) {
                    // measured with its hints whether or not they show, so the photo stays as the selection moves
                    ZStack {
                        rowContent(item, isSelected: true).hidden()
                        rowContent(item, isSelected: isSelected)
                    }
                    rowContent(item, isSelected: isSelected, showsPicture: false)
                }
            } else {
                rowContent(item, isSelected: isSelected)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, item.rows > 1 ? 11 : 0)
        .frame(height: Metrics.rowHeight * CGFloat(item.rows), alignment: item.rows > 1 ? .top : .center)
        .background(
            RoundedRectangle(cornerRadius: Metrics.radius - Metrics.inset, style: .continuous)
                .fill(isSelected ? selectionFill : .clear)
        )
        .contentShape(Rectangle())
        // a result is one thing you can pick, named by what it is and what it
        // would do — not an icon, a title and a hint read out separately
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title)
        .accessibilityValue(
            [kindName(item), item.hint, answerBody(item), spokenKeys(item)].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func rowContent(_ item: CommandItem, isSelected: Bool, showsPicture: Bool = true) -> some View {
        HStack(alignment: item.rows > 1 ? .top : .center, spacing: 12) {
            rowIcon(item, size: 18)
                .frame(width: 20, height: 20)

            if case .answer(let answer) = item.kind {
                answerText(answer, chosen: isSelected ? part : nil)
            } else {
                HStack(spacing: 8) {
                    titleText(item)
                        .font(.system(size: 14))
                        .lineLimit(1)
                        .layoutPriority(1)
                    if !item.hint.isEmpty {
                        Text(item.hint)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }

            Spacer(minLength: 12)

            if showsPicture, case .answer(let answer) = item.kind, let thumbnail = answer.thumbnail {
                let picture = Image(decorative: thumbnail, scale: 2)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: answer.plane == nil ? 58 : 103, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.glyph, style: .continuous))
                if let credit = answer.credit { picture.tooltip(credit) } else { picture }
            }

            if case .tab(let tab) = item.kind, let space = elsewhere(tab) {
                HStack(spacing: 4) {
                    SpaceGlyph(icon: space.icon, size: 10)
                        .foregroundStyle(space.appearance.accent)
                    Text(space.name)
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            if !isSelected, case .recall(let hit) = item.kind {
                Text(hit.visited, format: .relative(presentation: .named))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }

            if !isSelected, case .action(let action) = item.kind,
                let combo = ShortcutCommand(rawValue: action.id).flatMap(Shortcuts.shared.combo)
            {
                KeyCaps(combo: combo)
            }

            if isSelected {
                HStack(spacing: 6) {
                    ForEach(hints(for: item), id: \.cap) { hint in
                        Text(hint.verb)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        keycap(hint.cap)
                    }
                }
                .fixedSize()
            }
        }
    }

    /// the result large, what it's of beside it, and a card's text beneath
    private func answerText(_ answer: Answer, chosen: Int?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(answer.title)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .layoutPriority(1)
                    .padding(.horizontal, answer.parts.isEmpty ? 0 : 8)
                    .frame(minHeight: answer.parts.isEmpty ? 0 : 28)
                    .background(box(isShown: !answer.parts.isEmpty, isChosen: chosen == 0))
                    .onHover { if $0, pointerMoved { part = 0 } }
                ForEach(Array(answer.parts.enumerated()), id: \.offset) { index, piece in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if !piece.label.isEmpty {
                            Text(piece.label)
                                .foregroundStyle(.secondary)
                        }
                        Text(piece.value)
                            .monospacedDigit()
                    }
                    .font(.body)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 28)
                    .background(box(isShown: true, isChosen: chosen == index + 1))
                    .onHover { if $0, pointerMoved { part = index + 1 } }
                }
                if !answer.caption.isEmpty, answer.parts.isEmpty {
                    Text(answer.caption)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if let leg = answer.leg {
                HStack(spacing: 8) {
                    place(leg.from)
                    ProgressView(value: leg.done)
                        .controlSize(.small)
                        .frame(minWidth: 40, idealWidth: 60)
                        .layoutPriority(-1)
                    place(leg.to)
                }
                .accessibilityHidden(true)
            }
            if let body = answer.body {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let isLive = answer.isLive, !answer.isPending {
                        Image(systemName: "circle.fill")
                            .font(.caption2)
                            .foregroundStyle(isLive ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                            .accessibilityHidden(true)
                    }
                    Text(answer.isPending ? "Looking up…" : body)
                        .font(.callout)
                        .foregroundStyle(answer.isPending ? .tertiary : .secondary)
                        .lineLimit(answer.leg == nil ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// one of an answer's results, set apart; the chosen one is what ↵ copies
    private func box(isShown: Bool, isChosen: Bool) -> some View {
        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            .fill(.primary.opacity(isShown ? (isChosen ? 0.2 : 0.08) : 0))
    }

    /// an airport as its code and city; the city gives way first
    private func place(_ airport: (code: String, name: String)) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(airport.code)
                .font(.callout.weight(.semibold))
                .layoutPriority(1)
            Text(airport.name)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
    }

    private func answerBody(_ item: CommandItem) -> String {
        guard case .answer(let answer) = item.kind, !answer.isPending else { return "" }
        let leg = answer.leg.map { "\($0.from.name) to \($0.to.name), " } ?? ""
        return (answer.plane.map { "\($0), " } ?? "") + leg + (answer.body ?? "")
    }

    /// the space's own colour marks the row ↵ will take; a glass space has none
    private var selectionFill: Color {
        let appearance = tabManager.currentSpace.appearance
        return appearance.fill == .glass ? .primary.opacity(0.1) : appearance.accent.opacity(0.28)
    }

    /// the letters that matched, emboldened, so a fuzzy hit shows its working
    private func titleText(_ item: CommandItem) -> Text {
        let characters = Array(item.title)
        guard !item.ranges.isEmpty, characters.count == item.title.utf8.count else {
            return Text(item.title)
        }
        var out = Text("")
        var cursor = 0
        for range in item.ranges where range.upperBound <= characters.count {
            if range.lowerBound > cursor {
                out = out + Text(String(characters[cursor..<range.lowerBound]))
            }
            out = out + Text(String(characters[range])).fontWeight(.semibold)
            cursor = range.upperBound
        }
        if cursor < characters.count {
            out = out + Text(String(characters[cursor...]))
        }
        return out
    }

    @ViewBuilder
    private func rowIcon(_ item: CommandItem, size: CGFloat) -> some View {
        switch item.kind {
        case .tab(let tab):
            favicon(for: tab.faviconHost, size: size)
        case .space(let space):
            SpaceGlyph(icon: space.icon, size: size - 4)
                .foregroundStyle(space.appearance.accent)
        case .action(let action): symbol(action.symbol, size: size - 4)
        case .bang: symbol("exclamationmark.circle", size: size - 4)
        case .suggestion, .search: symbol("magnifyingglass", size: size - 4)
        case .recent: symbol("clock.arrow.circlepath", size: size - 4)
        case .answer(let answer):
            switch answer.art {
            case .symbol(let name): symbol(name, size: size - 4)
            case .swatch(let red, let green, let blue):
                RoundedRectangle(cornerRadius: Radius.glyph, style: .continuous)
                    .fill(Color(.sRGB, red: red, green: green, blue: blue))
                    .strokeBorder(.primary.opacity(0.18))
                    .frame(width: size, height: size)
            }
        case .scope(let mode): symbol(mode.symbol, size: size - 4)
        case .closed, .history, .pageText, .recall, .openURL:
            favicon(for: item.url?.host(), size: size)
        }
    }

    /// favicons are drawn for white pages, so in dark mode they sit on a white tile.
    /// a light one, drawn for a dark page, sits bare there and on a black tile in light mode
    @ViewBuilder
    private func favicon(for host: String?, size: CGFloat) -> some View {
        if let image = FaviconStore.shared.icon(for: host) {
            let isLight = FaviconStore.shared.isLightIcon(for: host)
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: size - 4, height: size - 4)
                .frame(width: size + 2, height: size + 2)
                .background(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(
                            isLight
                                ? .black.opacity(colorScheme == .light ? 0.92 : 0)
                                : .white.opacity(colorScheme == .dark ? 0.92 : 0)))
        } else {
            symbol("globe", size: size - 4)
        }
    }

    @ViewBuilder private func symbol(_ name: String, size: CGFloat) -> some View {
        if name == Broom.name {
            // its 14 pt box sits beside 12 pt text as a symbol's does
            Image(nsImage: Broom.image).resizable().frame(width: size * 7 / 6, height: size * 7 / 6)
                .foregroundStyle(.secondary)
        } else {
            Image(systemName: name)
                .font(.system(size: size))
                .foregroundStyle(.secondary)
        }
    }

    /// the space a listed tab lives in, when that isn't the one you're looking at
    private func elsewhere(_ tab: BrowserTab) -> Space? {
        guard !tab.isEssential, let space = tabManager.space(of: tab),
            space.id != tabManager.selectedSpaceID
        else { return nil }
        return space
    }

    private func keycap(_ cap: String) -> some View {
        Text(cap)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 20)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(.primary.opacity(0.08))
            )
    }

    // MARK: - What ↵ does

    /// ⌘T's own ⌘ can lift before the bar hears it, so the flags are read live, not only on flagsChanged
    private func syncModifiers(_ flags: NSEvent.ModifierFlags = liveFlags()) {
        var now: EventModifiers = []
        if flags.contains(.shift) { now.insert(.shift) }
        if flags.contains(.command) { now.insert(.command) }
        if flags.contains(.option) { now.insert(.option) }
        if heldModifiers != now { heldModifiers = now }
    }

    /// the launch a held modifier would pick, for results it changes
    private func heldLaunch(for item: CommandItem) -> CommandLaunch {
        let launch = engine.launch(for: heldModifiers, address: address)
        switch item.kind {
        case .tab: return launch == .beside ? .beside : .normal
        case .space, .action, .scope: return .normal
        case .answer(let answer):
            if case .open(let url) = answer.action, url.scheme == "https" { return launch }
            return .normal
        default: return launch
        }
    }

    /// what the selected row's keys do, ↵ last
    private func hints(for item: CommandItem) -> [(verb: String, cap: String)] {
        var hints = [(verb(item), keys(for: item))]
        guard case .answer(let answer) = item.kind, !answer.isPending else { return hints }
        if answer.fills {
            hints.insert(("Fill", "⇥"), at: 0)
        } else if case .open = answer.action {
            hints.insert(("Copy", "⌘C"), at: 0)
        }
        return hints
    }

    /// an answer's keys as VoiceOver says them: `Fill, Tab, Copy, Return`
    private func spokenKeys(_ item: CommandItem) -> String {
        guard case .answer = item.kind else { return verb(item) }
        let names: [Character: String] = ["↵": "Return", "⇥": "Tab", "⌘": "Command ", "⇧": "Shift ", "⌥": "Option ", "C": "C"]
        return hints(for: item).map { hint in "\(hint.verb), " + hint.cap.map { names[$0] ?? "" }.joined() }.joined(separator: ", ")
    }

    private func keys(for item: CommandItem) -> String {
        switch heldLaunch(for: item) {
        case .normal: "↵"
        case .scout: "⇧↵"
        case .beside: "⌘↵"
        case .current: address ? "↵" : "⌥↵"
        }
    }

    /// what a result is, said before what it would do
    private func kindName(_ item: CommandItem) -> String {
        switch item.kind {
        case .tab: "Open tab"
        case .closed: "Recently closed"
        case .history, .pageText: "History"
        case .recall: "From your history"
        case .space: "Space"
        case .action: "Command"
        case .bang: "Search shortcut"
        case .suggestion: "Suggestion"
        case .openURL: "Address"
        case .search: "Web search"
        case .scope: "Scope"
        case .answer(let answer): answer.kind
        case .recent: "Recent search"
        }
    }

    private func verb(_ item: CommandItem) -> String {
        switch heldLaunch(for: item) {
        case .scout: return "Open in Little Window"
        case .beside: return "Open in Split"
        case .current where !address: return "Open Here"
        case .current, .normal: break
        }
        switch item.kind {
        case .tab: return "Switch to Tab"
        case .space: return "Switch to Space"
        case .action: return "Run"
        case .answer(let answer): return answer.verb
        case .closed: return heldLaunch(for: item) == .normal ? "Reopen" : "Open"
        case .scope: return "Narrow"
        case .bang, .suggestion: return "Search"
        case .search, .recent: return "Search \((searchEngine ?? tabManager.currentProfile.searchEngine).label)"
        case .history, .pageText, .recall, .openURL: return "Open"
        }
    }
}

extension CommandBar {
    /// a still of the empty bar's leading end with its scopes out, for Settings
    struct ScopePicture: View {
        static let size = CGSize(width: 132, height: 82)
        private static let scale: CGFloat = 0.45
        /// where the magnifier sits: the ring's farthest scopes clear the picture's edges
        private static let magnifier = CGPoint(x: 49, y: 46)
        let layout: ScopeLayout
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let scale = Self.scale, pill = Metrics.pill(layout) * scale
            SettingsStage(height: Self.size.height) { _ in
                ZStack(alignment: .topLeading) {
                    HStack(spacing: Metrics.iconGap * scale) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15 * scale))
                            .foregroundStyle(.secondary)
                            .frame(width: Metrics.icon * scale)
                        Text("Search or enter URL").font(.system(size: 22 * scale)).foregroundStyle(.tertiary).fixedSize()
                    }
                    .padding(.horizontal, Metrics.padding * scale)
                    .frame(width: Metrics.width * scale, height: Metrics.fieldHeight * scale, alignment: .leading)
                    .glassEffect(.regular, in: .capsule)
                    .background(Capsule().fill(colorScheme == .dark ? .black.opacity(0.62) : .white.opacity(0.7)))
                    .offset(x: Self.magnifier.x - Metrics.magnifier * scale, y: Self.magnifier.y - Metrics.fieldHeight / 2 * scale)
                    ForEach(Array(zip(CommandScope.allCases, Metrics.spots(layout, CommandScope.allCases.count, rows: false))), id: \.0) { mode, spot in
                        Image(systemName: mode.symbol)
                            .font(.system(size: Metrics.scopeSymbol * scale, weight: .medium))
                            .frame(width: pill, height: pill)
                            .glassEffect(.regular, in: .circle)
                            .offset(
                                x: Self.magnifier.x + spot.width * scale - pill / 2,
                                y: Self.magnifier.y - spot.height * scale - pill / 2)
                    }
                }
                // the tile's own ink is the accent colour when chosen
                .foregroundStyle(Color.primary)
                .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
            }
            .frame(width: Self.size.width)
            .accessibilityHidden(true)
        }
    }
}

/// a scope's symbol `tinted` of the way from the primary ink to `tint`, exactly either at the ends
private struct Ink: ViewModifier, Animatable {
    var tinted: Double
    let tint: Color

    var animatableData: Double {
        get { tinted }
        set { tinted = newValue }
    }

    func body(content: Content) -> some View {
        content.foregroundStyle(tinted <= 0 ? .primary : tinted >= 1 ? tint : Color.primary.mix(with: tint, by: tinted))
    }
}

/// all but the field, in a scope's own space while it sits `offset` from the magnifier
private struct FieldCut: Shape {
    var offset: CGSize
    /// the field's outline, the magnifier at the origin
    let field: Path

    var animatableData: CGSize.AnimatableData {
        get { offset.animatableData }
        set { offset.animatableData = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let own = CGAffineTransform(translationX: rect.midX - offset.width, y: rect.midY - offset.height)
        return Path(rect.insetBy(dx: -2 * rect.width, dy: -2 * rect.height)).subtracting(field.applying(own))
    }
}
