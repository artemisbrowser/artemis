// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// the browser for an icon or an emoji, shown in a popover wherever one is chosen
struct IconPicker: View {
    @Binding var icon: String
    /// what the icon is for, which leads the list with suggestions
    var name = ""
    /// the colour the chosen icon sits on
    var tint = Color.accentColor

    private enum Kind: String, CaseIterable { case icons = "Icons", emoji = "Emoji" }
    @State private var kind: Kind
    @State private var query = ""
    @State private var results: [String] = []
    @State private var suggested: [String] = []
    @State private var askingModel = false
    @State private var position = ScrollPosition(edge: .top)
    @State private var shown = Shown()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let width: CGFloat = 312
    /// under the bar's symbols, so they keep 3:1 whatever colour shows through the popover
    static let barBacking = Color(nsColor: .windowBackgroundColor).opacity(0.7)
    static let barSymbolOpacity = 0.85
    private static let fade: CGFloat = 24

    init(icon: Binding<String>, name: String = "", tint: Color = .accentColor) {
        _icon = icon
        self.name = name
        self.tint = tint
        // open on whichever kind the current icon already is
        _kind = State(initialValue: icon.wrappedValue.isEmojiIcon ? .emoji : .icons)
    }

    private var groups: [IconGroup] { kind == .emoji ? IconGroup.emoji : IconGroup.symbols }

    /// the groups under the name's suggestions
    private var sections: [IconGroup] {
        let mine = suggested.filter { $0.isEmojiIcon == (kind == .emoji) }
        return (mine.isEmpty ? [] : [IconGroup(name: IconGroup.suggested, symbol: "", icons: mine)]) + groups
    }

    var body: some View {
        VStack(spacing: 10) {
            GlassSegments(title: "Kind", selection: $kind, options: Kind.allCases.map { ($0, $0.rawValue) }, width: Self.width)
                .onChange(of: kind) {
                    query = ""
                    position.scrollTo(edge: .top)
                }
            searchField
            list
            groupBar
        }
        .padding(14)
        .frame(width: Self.width + 28)
        .onChange(of: query) { if !query.isEmpty { position.scrollTo(edge: .top) } }
        .task(id: name) { await suggest() }
        .task(id: "\(kind.rawValue)\n\(query)") { await search(query, emoji: kind == .emoji) }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search, or describe it", text: $query).textFieldStyle(.plain)
            if askingModel { ProgressView().controlSize(.mini) }
            if !query.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(.primary.opacity(0.06), in: .capsule)
    }

    private var list: some View {
        let sections = query.isEmpty ? sections : []
        let ink = SpaceAppearance.ink(over: RGBA(tint).luminance)
        return ScrollView {
            // every group holds its exact height from the start, or a jump would land beside its heading
            VStack(alignment: .leading, spacing: 0) {
                if query.isEmpty {
                    ForEach(sections) { group in
                        VStack(alignment: .leading, spacing: 0) {
                            if shown.near.contains(group.name) || group.id == sections.first?.id {
                                heading(group.name)
                                IconGrid(icons: group.icons, icon: $icon, tint: tint, ink: ink)
                            }
                        }
                        .frame(height: group.height, alignment: .top)
                    }
                } else {
                    IconGrid(icons: results, icon: $icon, tint: tint, ink: ink)
                }
            }
        }
        .scrollIndicators(.never)
        // the last row scrolls clear of the fade
        .contentMargins(.bottom, Self.fade, for: .scrollContent)
        .scrollPosition($position)
        .onScrollGeometryChange(for: Shown.self) { scroll in
            var now = Shown(), bottom: CGFloat = 0
            let top = scroll.contentOffset.y, end = top + scroll.containerSize.height
            for group in sections {
                if bottom < end + 150, bottom + group.height > top - 150 { now.near.append(group.name) }
                bottom += group.height
                // a jump can settle a point short of its heading
                if now.current == nil, group.name != IconGroup.suggested, bottom > top + IconGroup.headingHeight / 2 { now.current = group.name }
            }
            // the last group can be too short to ever reach the top
            if end >= scroll.contentSize.height - 1 { now.current = sections.last?.name }
            return now
        } action: { _, now in
            shown = now
        }
        .frame(height: 300)
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
            }
        }
    }

    private func heading(_ title: String) -> some View {
        let isSuggested = title == IconGroup.suggested
        return Text(isSuggested && !name.isEmpty ? "Suggested for “\(name)”" : title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.leading, 6)
            .frame(height: IconGroup.headingHeight)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
    }

    private var groupBar: some View {
        HStack(spacing: 0) {
            ForEach(groups) { group in
                let isCurrent = query.isEmpty && group.name == shown.current
                Button {
                    jump(to: group)
                } label: {
                    Image(systemName: group.symbol)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .foregroundStyle(.primary.opacity(isCurrent ? 1 : Self.barSymbolOpacity))
                        .background(.primary.opacity(isCurrent ? 0.12 : 0), in: .capsule)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .tooltip(group.name)
                .accessibilityLabel(group.name)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Self.barBacking, in: .capsule)
        .glassEffect(.regular, in: .capsule)
    }

    private func jump(to group: IconGroup) {
        let above = sections.prefix { $0.name != group.name }.reduce(0) { $0 + $1.height }
        let wasSearching = !query.isEmpty
        query = ""
        withAnimation(reduceMotion || wasSearching ? nil : .smooth) { position.scrollTo(y: above) }
    }

    /// icons for the name from its words at once, then again with the model's ideas
    /// when Intelligence is on. debounced for typing
    private func suggest() async {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        suggested = await IconSearch.shared.suggestions(for: name)
        guard Addons.canRun(IntelligenceKeys.iconIdeas), let ideas = await Addons.intelligence?.iconIdeas(for: name),
            !Task.isCancelled
        else { return }
        suggested = await IconSearch.shared.suggestions(for: name, ideas: ideas)
    }

    /// matches by meaning at once; a phrase, or a word that found little, then asks
    /// the model what it brings to mind
    private func search(_ query: String, emoji: Bool) async {
        guard !query.isEmpty else { return }
        results = await IconSearch.shared.search(query, emoji: emoji)
        guard Addons.canRun(IntelligenceKeys.iconIdeas), query.contains(" ") || results.count < 8 else { return }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        askingModel = true
        defer { askingModel = false }
        guard let ideas = await Addons.intelligence?.iconIdeas(for: query), !Task.isCancelled else { return }
        results = await IconSearch.shared.search(query, emoji: emoji, ideas: ideas)
    }
}

/// the groups in and beside the view, which are the only ones drawn, and the one the view is on
private struct Shown: Equatable {
    var near: [String] = []
    var current: String?
}

/// one stretch of the picker's list, and its button in the bar below
struct IconGroup: Identifiable {
    let name: String, symbol: String, icons: [String]
    var id: String { name }

    static let suggested = "Suggested"
    static let headingHeight: CGFloat = 28

    /// exact, so the bar can scroll to a group that is not drawn yet
    var height: CGFloat { Self.headingHeight + IconGrid.height(of: icons.count) }

    static let symbols: [IconGroup] = [
        ("General", "star", ["General", "Symbols & Editing", "Arrows & Navigation"]),
        ("Nature", "leaf", ["Weather & Nature", "Space & Cosmos", "Animals"]),
        ("Food", "fork.knife", ["Food & Drink"]),
        ("Travel & Home", "airplane", ["Travel & Transport", "Home & Places"]),
        ("Tech", "desktopcomputer", ["Devices & Tech"]),
        ("Media", "play.rectangle", ["Media & Audio"]),
        ("Work & Money", "briefcase", ["Files & Work", "Commerce & Finance", "Time"]),
        ("Health & Sport", "figure.run", ["Health & Fitness", "Sports & Games"]),
        ("People", "person.2", ["People & Faces", "Communication"]),
    ].map { name, symbol, categories in
        var seen = Set<String>()
        let icons = categories.flatMap { category in SFSymbols.categories.first { $0.name == category }?.symbols ?? [] }
        return IconGroup(name: name, symbol: symbol, icons: icons.filter { seen.insert($0).inserted })
    }

    static let emoji: [IconGroup] = zip(
        Emojis.categories, ["face.smiling", "hand.wave", "pawprint", "fork.knife", "car", "gamecontroller", "lightbulb", "number", "flag"]
    ).map { IconGroup(name: $0.name, symbol: $1, icons: $0.emoji.map(\.glyph)) }
}

/// rows of icons with one hover tracker for all of them
private struct IconGrid: View {
    let icons: [String]
    @Binding var icon: String
    let tint: Color
    let ink: Color

    private static let columns = 7, side: CGFloat = 40, spacing: CGFloat = 4

    static func height(of count: Int) -> CGFloat {
        let rows = CGFloat((count + columns - 1) / columns)
        return max(0, rows * (side + spacing))
    }

    var body: some View {
        // read once for the whole pass
        let current = icon
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: Self.columns), spacing: Self.spacing) {
            ForEach(icons, id: \.self) { cell($0, isSelected: $0 == current) }
        }
        .modifier(HoveredCell(count: icons.count, columns: Self.columns, side: Self.side, spacing: Self.spacing))
    }

    // a bare glyph and tap: a Button or a tooltip per cell costs the scroll its frame rate
    private func cell(_ each: String, isSelected: Bool) -> some View {
        glyph(each)
            .foregroundStyle(isSelected ? ink : .primary.opacity(0.85))
            .frame(maxWidth: .infinity)
            .frame(height: Self.side)
            .background {
                if isSelected { RoundedRectangle(cornerRadius: Radius.field, style: .continuous).fill(tint) }
            }
            .contentShape(.rect)
            .onTapGesture { icon = each }
            .accessibilityElement()
            .accessibilityLabel(each.isEmojiIcon ? each : each.replacingOccurrences(of: ".", with: " "))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { icon = each }
    }

    @ViewBuilder
    private func glyph(_ each: String) -> some View {
        if each.isEmojiIcon {
            // verbatim skips a localisation lookup per emoji
            Text(verbatim: each).font(.system(size: 23))
        } else {
            Image(systemName: each).font(.system(size: 17))
        }
    }

    /// a fill under the cell the pointer is over; its state lives here so a move never rebuilds the cells
    private struct HoveredCell: ViewModifier {
        let count: Int, columns: Int, side: CGFloat, spacing: CGFloat
        @State private var hovered: Int?
        @State private var width: CGFloat = 0

        private var step: CGFloat { (width + spacing) / CGFloat(columns) }

        func body(content: Content) -> some View {
            content
                .background(alignment: .topLeading) {
                    if let hovered {
                        RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                            .fill(.primary.opacity(0.1))
                            .frame(width: step - spacing, height: side)
                            .offset(x: CGFloat(hovered % columns) * step, y: CGFloat(hovered / columns) * (side + spacing))
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .onContinuousHover { phase in
                    guard case .active(let at) = phase, step > 0 else { return hovered = nil }
                    let index = Int(at.y / (side + spacing)) * columns + min(columns - 1, max(0, Int(at.x / step)))
                    hovered = index < count ? index : nil
                }
        }
    }
}
