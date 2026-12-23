// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the command bar (⌘T): one input for switching tabs, opening urls, searching
/// the web, jumping between spaces and running commands
struct CommandBar: View {
    /// editing the page's address (⌘L, the url pill): starts on its url and
    /// opens in this tab
    var address = false
    /// inside the AddressBar growing out of the pill, which draws the glass
    var grown = false
    /// false while it closes: it takes no seed and no focus
    var live: () -> Bool = { true }
    /// counts worked out again since launch; none come once the bar closes
    private(set) static var ticks = 0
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
    @FocusState private var isFocused: Bool

    /// held by the window so the menu's ⌘1–4 can switch it mid-query
    private var scope: CommandScope? {
        get { tabManager.commandBarScope }
        nonmutating set { tabManager.commandBarScope = newValue }
    }

    /// once you pick a scope or type, the buttons fold into the field
    private var isFolded: Bool { grown || scope != nil || !query.isEmpty }

    private enum Metrics {
        /// the whole bar: the field and its buttons, or the field folded over them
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
        static let gap: CGFloat = 10
        static let buttons = 4 * button + 3 * gap
    }

    static let addressFieldHeight: CGFloat = 44
    static let addressFontSize: CGFloat = 16
    /// where the typed text starts, from the bar's leading edge
    static let textLeading = Metrics.padding + Metrics.icon + Metrics.iconGap

    private var fieldHeight: CGFloat { grown ? Self.addressFieldHeight : Metrics.fieldHeight }

    private var engine: CommandBarEngine {
        CommandBarEngine(manager: tabManager, pageFeeds: pageFeeds, searchEngine: searchEngine)
    }

    private var restingIndex: Int { typed.isEmpty && scope == nil ? -1 : 0 }

    var body: some View {
        // a capsule while it's only the field, a card once results hang from it
        let shape = RoundedRectangle(
            cornerRadius: items.isEmpty ? fieldHeight / 2 : Metrics.radius,
            style: .continuous)
        // the buttons are drawn first and never move off their row, so the field
        // widens over them as they slide behind it
        ZStack(alignment: .topTrailing) {
            if !grown { scopeButtons }
            field(shape)
                .padding(.trailing, isFolded ? 0 : Metrics.gap + Metrics.buttons)
        }
        .frame(maxWidth: Metrics.width)
        .padding(.horizontal, grown ? 0 : 24)
        .animation(Motion.pop, value: isFolded)
        .animation(Motion.pop, value: items.isEmpty)
        .onAppear {
            ChanceAnswer.forget()
            if address { startOnAddress() }
            syncModifiers()
            flagsMonitor.map(NSEvent.removeMonitor)
            // a pointer move carries the keys held now, so it unsticks a missed release
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .mouseMoved, .keyDown]) { event in
                guard event.type == .keyDown else {
                    syncModifiers(event.modifierFlags)
                    return event
                }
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
            guard live(), !address, let seed = tabManager.commandBarSeed else { return }
            tabManager.commandBarSeed = nil
            scope = nil
            query = seed
        }
        .onChange(of: tabManager.commandBarFocusRequest) {
            guard live() else { return }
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
        .onDisappear {
            scope = nil
            flagsMonitor.map(NSEvent.removeMonitor)
            flagsMonitor = nil
        }
        .task {
            guard tabManager.kind == .main, let tab = tabManager.selectedTab,
                !SpaceLock.shared.isLocked(tabManager.currentSpace)
            else { return }
            let feeds = await tab.declaredFeeds()
            guard !feeds.isEmpty, tabManager.selectedTab === tab else { return }
            pageFeeds = feeds
            refresh()
        }
        // folding re-hosts the field, which drops its focus
        .onChange(of: isFolded) { isFocused = true }
        .onChange(of: typed) { part = 0 }
        .onChange(of: query) { _, new in
            guard new != written else { return written = nil }
            written = nil
            enterScopeIfTyped()
            autofill(new)
            // a suggestion for what you typed a moment ago is still right while
            // you're extending it, and wrong the moment you aren't
            let trimmed = typed.trimmingCharacters(in: .whitespaces)
            let prefix = trimmed.lowercased()
            suggestions.removeAll { !$0.lowercased().hasPrefix(prefix) }
            let request =
                scope == nil
                ? LateAnswer(
                    trimmed, web: WebAnswers.isEnabled && WebAnswers.mayAsk(trimmed, incognito: tabManager.kind == .incognito),
                    unasked: SearchSuggest.isEnabled && fill == nil) : nil
            if request != late?.request { late = request.map { ($0, $0.held(in: tabManager.currentProfile.id)) } }
            selectedIndex = restingIndex
            pointerMoved = false
            hasChosen = false
            refresh()
        }
        .onChange(of: scope) {
            fill = nil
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
            guard !Task.isCancelled, late?.request == request else { return }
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
        .task(id: typed) {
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
            guard scope == nil, SearchSuggest.isEnabled, WebAnswers.mayAsk(trimmed, incognito: tabManager.kind == .incognito) else {
                if !suggestions.isEmpty {
                    suggestions = []
                    refresh()
                }
                return
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let fetched = await SearchSuggest.suggestions(for: trimmed, profile: tabManager.currentProfile.id)
            guard !Task.isCancelled else { return }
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
        items = engine.items(
            input: typed, scope: scope, textHits: textHits, suggestions: suggestions, autofill: fill,
            answer: late?.answer, recall: recall)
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
        guard let editor = BrowserWindows.shared.window(of: tabManager)?.firstResponder as? NSTextView,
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
        guard scope == nil, query.hasPrefix("@"), query.hasSuffix(" ") else { return }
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
            engine.run(item, input: typed, launch: launch)
            close()
        }
    }

    private func close() {
        tabManager.isCommandBarVisible = false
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

            TextField("URL", text: $query, selection: $selection, prompt: Text(prompt).foregroundStyle(.tertiary))
                .textFieldStyle(.plain)
                .font(grown ? .system(size: Self.addressFontSize) : .title)
                .focused($isFocused)
                .onSubmit { submit([]) }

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
        if let scope {
            Image(systemName: scope.symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(scopeTint)
        } else if query.isEmpty || selected?.isSearch != false {
            Button {
                NativeMenu.popUp(
                    SearchEngine.allCases.map { engine in
                        (engine.label, { searchEngine = engine == .current ? nil : engine })
                    })
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(searchEngine == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(scopeTint))
                    .frame(width: Metrics.icon, height: Metrics.icon)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tooltip("Search with…")
            .accessibilityLabel("Search with")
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

    /// Spotlight's browse buttons, each its own glass. they fold behind the
    /// field one after another, tabs first, and come back out in the same order
    private var scopeButtons: some View {
        HStack(spacing: Metrics.gap) {
            ForEach(Array(CommandScope.allCases.enumerated()), id: \.element) { index, mode in
                Button {
                    scope = mode
                    isFocused = true
                } label: {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: Metrics.button, height: Metrics.button)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .offset(x: isFolded ? -Metrics.button : 0)
                .opacity(isFolded ? 0 : 1)
                .allowsHitTesting(!isFolded)
                .accessibilityHidden(isFolded)
                .animation(Motion.pop.delay(Double(index) * 0.035), value: isFolded)
                .tooltip(mode.label, keys: ["⌘", "\(index + 1)"])
                .accessibilityLabel("Search \(mode.label)")
            }
        }
        .frame(height: Metrics.fieldHeight)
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

            if case .answer(let answer) = item.kind, let thumbnail = answer.thumbnail {
                Image(decorative: thumbnail, scale: 2)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.glyph, style: .continuous))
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
                        .frame(minWidth: 40)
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
        return leg + (answer.body ?? "")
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

    private func symbol(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name)
            .font(.system(size: size))
            .foregroundStyle(.secondary)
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
    private func syncModifiers(_ flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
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
        case .search, .recent: return "Search \((searchEngine ?? .current).label)"
        case .history, .pageText, .recall, .openURL: return "Open"
        }
    }
}
