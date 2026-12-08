// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

extension String {
    /// a space icon is either an SF Symbol name (all ASCII, e.g. "circle.fill")
    /// or an emoji glyph — emoji carry non-ASCII scalars, symbol names never do
    var isEmojiIcon: Bool { !isEmpty && !allSatisfy(\.isASCII) }
}

/// a space icon as a tinted SF Symbol or an emoji glyph, which keeps its own
/// colours; every place that shows `space.icon` goes through this
struct SpaceGlyph: View {
    let icon: String
    var size: CGFloat = 13
    var weight: Font.Weight = .regular

    var body: some View {
        if icon.isEmojiIcon {
            // nudge emoji up a hair larger so they optically match a symbol
            Text(icon).font(.system(size: size + 1))
        } else {
            Image(systemName: icon).font(.system(size: size, weight: weight))
        }
    }
}

/// how much room each space gets in a row `width` points wide: every space is
/// a dot, bar one icon-width slot for whichever space is expanded
private struct SpaceRowLayout {
    static let full: CGFloat = 28
    static let dot: CGFloat = 13
    static let minDot: CGFloat = 6

    let slot: CGFloat
    /// the row, one space expanded, is no wider than `width`
    let fits: Bool

    init(count: Int, width: CGFloat) {
        let room = (width - Self.full) / CGFloat(max(1, count - 1))
        slot = max(Self.minDot, min(Self.dot, room))
        fits = room >= Self.minDot
    }
}

/// a row of space icons at the bottom of the sidebar
struct SpaceSwitcher: View {
    @Environment(TabManager.self) private var tabManager
    /// which space the cursor is on, held here because the neighbours collapse
    /// to dots in response — a local hover in each icon can't be read sideways
    @State private var hovered: Space.ID?
    /// the row's order mid-drag; the model takes it on release
    @State private var dragOrder: [Space.ID]?
    /// the dot being dragged, held expanded under the cursor
    @State private var dragged: Space.ID?
    @Environment(SidebarDragState.self) private var drag
    /// ⌃ alone is held in this window: the first nine dots show the ⌃1–⌃9 numbers
    @State private var showsNumbers = false
    @State private var flagsMonitor: Any?

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("SpaceSwitcher")
        #endif
        // dots in a capsule that hugs them; a hovered dot grows into its icon
        // and the glass widens around it
        GeometryReader { geo in
            let inset: CGFloat = 7
            let layout = SpaceRowLayout(count: tabManager.spaces.count, width: geo.size.width - 2 * inset)
            let row = icons(layout).padding(.horizontal, inset)
            // a row too long for its slot scrolls inside it, never under the library or profile
            Group {
                if layout.fits { row } else { ScrollView(.horizontal) { row }.scrollIndicators(.hidden) }
            }
            .chromeGlass(in: .capsule)
            .animation(Motion.pop, value: hovered)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: SidebarMetrics.glassSide)
        // a slot the cursor leaves diagonally can miss its own exit event
        .onHover { if !$0 { hovered = nil } }
        .onAppear {
            guard tabManager.kind == .main, flagsMonitor == nil else { return }
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) {
                [tabManager] event in
                showsNumbers = BrowserWindows.shared.manager(for: event.window) === tabManager
                    && event.modifierFlags.intersection([.shift, .control, .option, .command]) == .control
                return event
            }
        }
        .onDisappear {
            if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
            flagsMonitor = nil
        }
        // a ⌃ released in another app never reaches the monitor
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) {
            _ in showsNumbers = false
        }
    }

    private func icons(_ layout: SpaceRowLayout) -> some View {
        let shown = dragOrder?.compactMap { id in tabManager.spaces.first { $0.id == id } } ?? tabManager.spaces
        let hover = Binding { dragged ?? hovered } set: { if dragged == nil { hovered = $0 } }
        return HStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, space in
                SpaceIcon(
                    space: space, index: index, layout: layout, hovered: hover,
                    showsNumber: showsNumbers && index < 9
                )
                // outranks the dot's button only once the cursor has moved, so a click still switches
                .highPriorityGesture(reorderGesture(space))
            }
        }
    }

    /// a dot dragged onto a neighbour's slot takes it; the release commits the order
    private func reorderGesture(_ space: Space) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(SidebarDragState.contentSpace))
            .onChanged { value in
                DragCursor.hold()
                dragged = space.id
                var order = dragOrder ?? tabManager.spaces.map(\.id)
                let x = value.location.x
                if let from = order.firstIndex(of: space.id),
                    let to = order.firstIndex(where: { id in
                        drag.spaceDropFrames[id].map { $0.minX <= x && x < $0.maxX } ?? false
                    }),
                    to != from
                {
                    order.move(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
                }
                withAnimation(Motion.pop) { dragOrder = order }
            }
            .onEnded { _ in
                if let index = dragOrder?.firstIndex(of: space.id) { tabManager.moveSpace(space, to: index) }
                dragOrder = nil
                dragged = nil
            }
    }
}

private struct SpaceIcon: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(SidebarDragState.self) private var drag
    @Environment(\.chromeInk) private var ink
    let space: Space
    let index: Int
    let layout: SpaceRowLayout
    @Binding var hovered: Space.ID?
    let showsNumber: Bool

    private var isHovering: Bool { hovered == space.id }

    /// a tab is being dragged over this icon — drop it here to move it into this
    /// space, cookie jar and all
    private var isDropTarget: Bool { drag.spaceDropTarget == space.id }

    /// 1 when this space is centred, falling to 0 one slot away. reads the
    /// backdrop's tint position, not the filmstrip's, whose spring overshoots
    private var selectedness: Double {
        // the strip's slot, not the row's: mid-jump the origin sits beside the
        // destination, and its dot fades out from there
        let slot = tabManager.stripSpaces.firstIndex { $0.id == space.id } ?? index
        return max(0, 1 - abs(tabManager.tintPosition - Double(slot)))
    }

    /// only the hovered space, or one under a dragged tab, shows its icon
    private var isExpanded: Bool { isHovering || isDropTarget }

    /// grey when idle, the space's accent when centred, blended in between
    private var iconColor: Color {
        // a pale accent vanishes into glass, so dots stay in ink
        if !isExpanded { return ink.opacity(0.3 + 0.6 * selectedness) }
        return ink.opacity(isHovering ? 0.8 : 0.45).mix(with: space.appearance.accent, by: selectedness)
    }

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("SpaceIcon")
        #endif
        Button {
            tabManager.selectSpace(space)
        } label: {
            ZStack {
                SpaceGlyph(icon: space.icon, size: 13, weight: .medium)
                    .foregroundStyle(iconColor)
                    .opacity(isExpanded ? 1 : 0)
                    .scaleEffect(isExpanded ? 1 : 0.5)
                Circle()
                    .fill(iconColor)
                    .frame(width: 5, height: 5)
                    .opacity(isExpanded || showsNumber ? 0 : 1)
                    .scaleEffect(isExpanded ? 2.2 : 1)
                if showsNumber, !isExpanded {
                    Text("\(index + 1)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(ink.opacity(0.55 + 0.45 * selectedness))
                        .transition(.opacity)
                }
            }
            .animation(Motion.fade, value: showsNumber)
            .frame(
                width: isExpanded ? SpaceRowLayout.full : layout.slot,
                height: SidebarMetrics.glassSide)
            // lit only under a dragged tab; the active space reads as active via colour
            .background(Capsule().fill(space.appearance.accent.opacity(isDropTarget ? 0.85 : 0)))
            .animation(Motion.hover, value: isHovering)
            .animation(Motion.pop, value: isExpanded)
            // grows a touch under a dragged tab, so the target is unmistakable
            .scaleEffect(isDropTarget ? 1.18 : 1)
            .animation(Motion.pop, value: isDropTarget)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        // publish the icon's frame in the sidebar's drag coordinate space so the
        // drop can be resolved without the gesture needing to know about spaces
        .onGeometryChange(for: CGRect.self) { proxy in
            let frame = proxy.frame(in: .named(SidebarDragState.contentSpace))
            // a dot scrolled out of the row takes no drop
            guard let port = proxy.bounds(of: .scrollView) else { return frame }
            let shown = port.intersection(CGRect(origin: .zero, size: proxy.size))
            return shown.offsetBy(dx: frame.minX, dy: frame.minY)
        } action: { frame in
            drag.spaceDropFrames[space.id] = frame
        }
        .onDisappear { drag.spaceDropFrames[space.id] = nil }
        .onHover { hovering in
            if hovering {
                hovered = space.id
            } else if isHovering {
                hovered = nil
            }
        }
        // with several profiles, the tip says which one the space browses as
        .tooltip(
            tabManager.profiles.count > 1
                ? "\(space.name) · \(tabManager.core.profile(of: space).name)" : space.name,
            style: .centered)
        .accessibilityAddTraits(space.id == tabManager.selectedSpaceID ? .isSelected : [])
        .contextMenu {
            Button {
                tabManager.selectSpace(space)
                tabManager.editSpacePending = space.id
            } label: {
                Label("Edit Space…", systemImage: "pencil").labelStyle(.titleAndIcon)
            }
            if tabManager.spaces.count > 1 {
                Button(role: .destructive) {
                    Task { await confirmDeleting(space, in: tabManager) }
                } label: {
                    Label("Delete Space…", systemImage: "trash").labelStyle(.titleAndIcon)
                }
            }
        }
    }
}

/// a delete takes every tab, pin and folder with the space, so it is confirmed;
/// a locked space has the owner open it before its tab count shows
private func confirmDeleting(_ space: Space, in tabManager: TabManager) async {
    guard await SpaceLock.shared.unlock(space, to: "delete the \u{201C}\(space.name)\u{201D} space") else { return }
    let tabs = space.tabs.count
    let detail = tabs == 0 ? "" : tabs == 1 ? "Its 1 tab goes with it. " : "Its \(tabs) tabs go with it. "
    guard confirmDelete("Delete \u{201C}\(space.name)\u{201D}?", detail + "You can undo this.") else { return }
    tabManager.deleteSpace(space)
}

/// name / icon / appearance editor shown in a popover from the space header
struct SpaceEditor: View {
    @Environment(TabManager.self) private var tabManager
    let space: Space
    @State private var name = ""
    @State private var appearance = SpaceAppearance()
    // the space wears `appearance` live, uncommitted until the tick;
    // `original` is the committed theme the x and a close go back to
    @State private var original = SpaceAppearance()
    @State private var grainPct = 0  // mirror of grain×100, animated for the rolling label
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    IconRow(
                        icon: Binding(get: { space.icon }, set: { tabManager.updateSpace(space, icon: $0) }),
                        name: name
                    ) {
                        TextField("Space name", text: $name)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 12)
                            .frame(height: GlassControl.height)
                            .glassEffect(.regular, in: .capsule)
                            .onSubmit { commitName() }
                    }

                    GlassSegments(
                        title: "Fill", selection: $appearance.fill, options: SpaceFill.allCases.map { ($0, $0.label) })

                    fillControls
                    if appearance.fill != .glass { grainRow }
                    section("Presets") { presets }

                    Divider()
                    HStack {
                        InfoLabel(
                            "Profile",
                            info: "The space uses this profile's sign-ins, history and favourites. Changing it reloads the space's tabs.")
                        Spacer()
                        // committed at once: a profile change rebuilds the space's web views in the new jar
                        ProfilePicker(
                            selection: Binding(
                                get: { space.profileID }, set: { tabManager.setProfile($0, for: space) }))
                    }
                    HStack {
                        InfoLabel("Require Touch ID", info: "Locks again whenever Artemis is in the background.")
                        Spacer()
                        Toggle("Require Touch ID to open", isOn: requiresUnlock)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }

                    if tabManager.spaces.count > 1 {
                        Divider()
                        Button(role: .destructive) {
                            Task { await confirmDeleting(space, in: tabManager) }
                        } label: {
                            Label("Delete Space…", systemImage: "trash")
                        }
                    }
                }
                .padding(16)
                .animation(Motion.fade, value: appearance.fill)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            // the popover is as tall as the fill's controls, and scrolls past 480
            .frame(height: min(contentHeight, 480))

            Divider()
            HStack {
                Spacer()
                Button("Discard") { appearance = original }
                    .buttonStyle(.glass)
                    .accessibilityLabel("Discard changes")
                Button("Save") {
                    tabManager.commitTheme()
                    original = appearance
                }
                .buttonStyle(.glassProminent)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(appearance == original)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .font(.body)
        .controlSize(.small)
        .frame(width: GlassControl.width + 32)
        .onAppear {
            name = space.name
            appearance = space.appearance
            original = appearance
            grainPct = Int(appearance.grain * 100)
            tabManager.isSidebarPopoverOpen = true  // keep the overlay pinned
        }
        // roll the grain label off an animated mirror (the slider stays direct)
        .onChange(of: appearance.grain) { _, v in
            withAnimation(Motion.hover) { grainPct = Int(v * 100) }
        }
        // switching to gradient needs ≥2 colours for a mesh
        .onChange(of: appearance.fill) { _, fill in
            if fill == .gradient, appearance.colors.count < 2 {
                let base = appearance.colors.first ?? RGBA(0.2, 0.16, 0.42)
                appearance.colors = [base, RGBA(base.r * 1.5, base.g * 1.5, base.b * 1.5)]
            }
        }
        .onChange(of: appearance) { _, worn in tabManager.wearTheme(worn, on: space) }
        // a ⌘Z step changes the space under the editor
        .onChange(of: space.appearance) { _, worn in if worn != appearance { appearance = worn } }
        .onDisappear {
            commitName()
            tabManager.revertTheme()
            tabManager.isSidebarPopoverOpen = false
        }
    }

    // MARK: - Rows

    @ViewBuilder private var fillControls: some View {
        switch appearance.fill {
        case .solid:
            HStack {
                Text("Colour")
                Spacer()
                ColorSwatchPicker(color: colorBinding(0))
            }
        case .gradient:
            MeshEditor(appearance: $appearance, canvasHeight: 124)
        case .glass:
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                frostRow("Sidebar", $appearance.sidebarFrost)
                frostRow("Background", $appearance.backgroundFrost)
                GridRow {
                    Text("Brightness")
                    Image(systemName: "sun.min").frame(width: 17)
                    Slider(value: $appearance.glassBrightness, in: 0...1).accessibilityLabel("Brightness")
                    Image(systemName: "sun.max").frame(width: 17)
                }
            }
        }
    }

    /// clear (left) → frosted (right), matching the macOS slider
    private func frostRow(_ title: String, _ value: Binding<Double>) -> some View {
        GridRow {
            Text(title)
            GlassEndIcon(blurred: false)
            Slider(value: value, in: 0...1).accessibilityLabel(title)
            GlassEndIcon(blurred: true)
        }
    }

    private var grainRow: some View {
        HStack(spacing: 10) {
            Text("Grain")
            Slider(value: $appearance.grain, in: 0...1).accessibilityLabel("Grain")
            // rolls off a mirror animated in onChange, so the knob never lags the pointer
            Text("\(grainPct)%")
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }

    private var presets: some View {
        HStack(spacing: 0) {
            ForEach(SpacePreset.all) { preset in
                Button {
                    appearance = preset.appearance
                } label: {
                    PresetSwatch(appearance: preset.appearance, size: 22)
                }
                .buttonStyle(.plain)
                .tooltip(preset.name)
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Bindings

    private var requiresUnlock: Binding<Bool> {
        Binding(
            get: { space.requiresUnlock },
            set: { on in
                Task {
                    if on {
                        SpaceLock.shared.requireUnlock(for: space)
                    } else {
                        await SpaceLock.shared.stopRequiringUnlock(for: space)
                    }
                    tabManager.scheduleSave()
                }
            })
    }

    private func colorBinding(_ index: Int) -> Binding<Color> {
        Binding(
            get: {
                appearance.colors.indices.contains(index) ? appearance.colors[index].color : .black
            },
            set: { newValue in
                var colors = appearance.colors
                while colors.count <= index { colors.append(RGBA(.black)) }
                colors[index] = RGBA(newValue)
                appearance.colors = colors
            })
    }

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != space.name {
            tabManager.updateSpace(space, name: trimmed)
        }
    }
}

/// a labelled block of the space editor or creator
private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title).foregroundStyle(.secondary)
        content()
    }
}

/// a space's icon beside its name field, over a strip of icons its name suggests.
/// the icon opens the icon browser in a second popover
private struct IconRow<Field: View>: View {
    @Binding var icon: String
    let name: String
    @ViewBuilder var field: Field
    @State private var showingPicker = false
    @State private var suggested: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    showingPicker.toggle()
                } label: {
                    SpaceGlyph(icon: icon, size: 15)
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(width: GlassControl.height, height: GlassControl.height)
                        .background(.primary.opacity(0.06), in: .circle)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .tooltip("Choose Icon")
                .popover(isPresented: $showingPicker, arrowEdge: .trailing) {
                    IconPicker(icon: $icon, name: name)
                }
                field
            }
            if !suggested.isEmpty {
                HStack(spacing: 4) {
                    ForEach(suggested.prefix(7), id: \.self) { glyph in
                        SpaceGlyph(icon: glyph, size: 14)
                            .foregroundStyle(.primary.opacity(0.8))
                            .frame(width: 28, height: 28)
                            .background(
                                .primary.opacity(glyph == icon ? 0.18 : 0),
                                in: .rect(cornerRadius: Radius.field, style: .continuous)
                            )
                            .contentShape(.rect)
                            .onTapGesture { withAnimation(Motion.hover) { icon = glyph } }
                            .accessibilityElement()
                            .accessibilityLabel(glyph.isEmojiIcon ? glyph : glyph.replacingOccurrences(of: ".", with: " "))
                            .accessibilityAddTraits(glyph == icon ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { icon = glyph }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Suggested icons")
                .transition(.opacity)
            }
        }
        .animation(Motion.fade, value: suggested.isEmpty)
        .task(id: name) { await suggestIcons(for: name) { suggested = $0 } }
    }
}

/// icons for `name` from its words at once, then again with the model's ideas
/// when Intelligence is on. debounced for typing
private func suggestIcons(for name: String, _ deliver: ([String]) -> Void) async {
    try? await Task.sleep(for: .milliseconds(250))
    guard !Task.isCancelled else { return }
    deliver(await IconSearch.shared.suggestions(for: name))
    guard Intelligence.canRun(Intelligence.iconIdeasKey), let ideas = await Intelligence.shared.iconIdeas(for: name),
        !Task.isCancelled
    else { return }
    deliver(await IconSearch.shared.suggestions(for: name, ideas: ideas))
}

/// a plain text field's chrome in the editors: the faint ink fill, no system border
struct EditorField: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: Radius.field, style: .continuous))
    }
}

/// the icon browser shown as a second popover from an ICON row (a space's or a
/// profile's). a kind toggle (Icons / Emoji) and a search field sit above a large
/// scrollable grid; cells use the same selected/idle ink fills as a sidebar tab row
struct IconPicker: View {
    @Binding var icon: String
    /// what the icon is for (a space's or profile's name), for the Suggested section
    var name = ""

    private enum Kind: String, CaseIterable { case icons = "Icons", emoji = "Emoji" }
    @State private var kind: Kind
    @State private var query = ""
    @State private var results: [String] = []
    @State private var suggested: [String] = []
    @State private var askingModel = false

    init(icon: Binding<String>, name: String = "") {
        _icon = icon
        self.name = name
        // open on whichever kind the current icon already is
        _kind = State(initialValue: icon.wrappedValue.isEmojiIcon ? .emoji : .icons)
    }

    /// both tabs browse as macOS-style categories; a search collapses to a flat
    /// result grid
    private var showsCategories: Bool { query.isEmpty }

    /// the category sections for the current tab, normalised to (title, glyphs),
    /// under the name's suggestions
    private var sections: [(String, [String])] {
        let mine = suggested.filter { $0.isEmojiIcon == (kind == .emoji) }
        return (mine.isEmpty ? [] : [("Suggested", mine)])
            + (kind == .emoji
                ? Emojis.categories.map { ($0.name, $0.emoji.map(\.glyph)) }
                : SFSymbols.categories.map { ($0.name, $0.symbols) })
    }

    // emoji read larger so they get roomier cells; symbols pack denser
    private var cellSize: CGFloat { kind == .emoji ? 40 : 36 }

    var body: some View {
        VStack(spacing: 10) {
            GlassSegments(title: "Kind", selection: $kind, options: Kind.allCases.map { ($0, $0.rawValue) })
            .onChange(of: kind) { query = "" }

            TextField("Search, or describe it", text: $query)
                .textFieldStyle(.plain)
                .font(.body)
                .modifier(EditorField())
                .overlay(alignment: .trailing) {
                    if askingModel {
                        ProgressView().controlSize(.mini).padding(.trailing, 10)
                    }
                }

            ScrollView {
                // one lazy grid whose Section headers span all columns; the
                // selection is read once for the whole pass
                let current = icon
                LazyVGrid(
                    columns: columns, spacing: 6,
                    pinnedViews: showsCategories ? [.sectionHeaders] : []
                ) {
                    if showsCategories {
                        ForEach(sections, id: \.0) { title, glyphs in
                            Section {
                                ForEach(glyphs, id: \.self) { cell($0, selected: $0 == current) }
                            } header: {
                                sectionHeader(title)
                            }
                        }
                    } else {
                        ForEach(results, id: \.self) { cell($0, selected: $0 == current) }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 300)
        }
        .padding(14)
        .frame(width: 320)
        .task(id: name) { await suggestIcons(for: name) { suggested = $0 } }
        .task(id: "\(kind.rawValue)\n\(query)") { await search(query, emoji: kind == .emoji) }
    }

    /// matches by meaning at once; a phrase, or a word that found little, then asks
    /// the model what it brings to mind
    private func search(_ query: String, emoji: Bool) async {
        guard !query.isEmpty else { return }
        results = await IconSearch.shared.search(query, emoji: emoji)
        guard Intelligence.canRun(Intelligence.iconIdeasKey), query.contains(" ") || results.count < 8 else { return }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        askingModel = true
        defer { askingModel = false }
        guard let ideas = await Intelligence.shared.iconIdeas(for: query), !Task.isCancelled else { return }
        results = await IconSearch.shared.search(query, emoji: emoji, ideas: ideas)
    }

    private static let emojiFont = Font.title
    private static let symbolFont = Font.system(size: 16)

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: cellSize), spacing: 6)] }

    // a bare glyph and tap: no Button, no tooltip tracking area, and only the
    // selected cell draws a background
    private func cell(_ icon: String, selected: Bool) -> some View {
        glyph(icon)
            .frame(width: cellSize, height: cellSize)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                        .fill(.primary.opacity(0.18))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { self.icon = icon }
            // the glyph's own name is the only thing distinguishing one cell from
            // the next; without it the grid is 250 unnamed shapes
            .accessibilityElement()
            .accessibilityLabel(kind == .emoji ? icon : icon.replacingOccurrences(of: ".", with: " "))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { self.icon = icon }
    }

    @ViewBuilder
    private func glyph(_ icon: String) -> some View {
        if kind == .emoji {
            // verbatim: skip the LocalizedStringKey lookup Text(_:) would run on
            // every emoji string while scrolling
            Text(verbatim: icon).font(Self.emojiFont)
        } else {
            Image(systemName: icon).font(Self.symbolFont).foregroundStyle(.primary.opacity(0.8))
        }
    }

    /// pinned category label in the sidebar's muted-ink vocabulary, riding a
    /// liquid-glass capsule that hugs just the title — glyphs scrolling past the
    /// rest of the row stay visible, and the glass refracts them softly under it
    private func sectionHeader(_ title: String) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary.opacity(0.6))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .glassEffect(.regular, in: .capsule)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

/// the glass slider's end glyphs: a panel under a capsule that crosses its lower right
/// corner. clear = 1pt outlines, the panel's edges breaking where the capsule crosses;
/// blurred = both filled, the panel grown 0.5pt all round and cut 0.5pt clear of the capsule
private struct GlassEndIcon: View {
    var blurred: Bool

    /// in the glyph's top-left space, pt
    private static let panel = CGRect(x: 2.25, y: 3, width: 11.5, height: 8.5)
    private static let capsule = CGRect(x: 4.5, y: 5, width: 13.5, height: 10)

    private var tint: Color { Color.primary.opacity(blurred ? 0.8 : 0.6) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if blurred { blurredContent } else { clearContent }
        }
        // the capsule overhangs this box's right edge by 1pt
        .frame(width: 17, height: 15, alignment: .topLeading)
    }

    // MARK: Clear

    @ViewBuilder private var clearContent: some View {
        let panel = Self.panel, capsule = Self.capsule
        let radius = capsule.height / 2
        // the capsule's semicircle centres in the panel's own space
        let centreY = capsule.minY - panel.minY + radius
        let left = CGPoint(x: capsule.minX - panel.minX + radius, y: centreY)
        let right = CGPoint(x: capsule.maxX - panel.minX - radius, y: centreY)

        // capsule first, then the panel on top, so the panel's dipping bottom
        // line shows at the capsule edge instead of hiding under the capsule
        Capsule()
            .strokeBorder(tint, lineWidth: 1)
            .frame(width: capsule.width, height: capsule.height)
            .offset(x: capsule.minX, y: capsule.minY)

        RefractedPanel(
            cornerRadius: 1.5, capCenterLeft: left, capCenterRight: right, capRadius: radius,
            bottomDrop: 1.5, bottomRunIn: 1.5, bottomShift: 1.5,
            rightDrop: 1, rightRunIn: 1, rightShift: 1
        )
        .stroke(tint, lineWidth: 1)
        .frame(width: panel.width, height: panel.height)
        .offset(x: panel.minX, y: panel.minY)
    }

    // MARK: Blurred

    @ViewBuilder private var blurredContent: some View {
        let panel = Self.panel.insetBy(dx: -0.5, dy: -0.5)
        let cut = Self.capsule.insetBy(dx: -0.5, dy: -0.5)

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(tint)
                .frame(width: panel.width, height: panel.height)
                .offset(x: panel.minX, y: panel.minY)
            Capsule()
                .fill(.black)
                .frame(width: cut.width, height: cut.height)
                .offset(x: cut.minX, y: cut.minY)
                .blendMode(.destinationOut)
        }
        .compositingGroup()

        Capsule()
            .fill(tint)
            .frame(width: Self.capsule.width, height: Self.capsule.height)
            .offset(x: Self.capsule.minX, y: Self.capsule.minY)
    }
}

/// the clear icon's panel: a rounded rectangle broken where the capsule crosses its
/// bottom and right edges, drawn as two open subpaths, an outside frame and an
/// inside corner piece whose two free tips curve away like refracted glass
private struct RefractedPanel: Shape {
    var cornerRadius: CGFloat
    var capCenterLeft: CGPoint   // centre of the capsule's left semicircle
    var capCenterRight: CGPoint  // centre of the capsule's right semicircle
    var capRadius: CGFloat
    var bottomDrop: CGFloat      // how far the bottom inside segment curves down
    var bottomRunIn: CGFloat     // flat run before the bottom curve
    var bottomShift: CGFloat     // slide the bottom tip right of the crossing
    var rightDrop: CGFloat       // how far the right inside segment curves left
    var rightRunIn: CGFloat      // flat run before the right curve
    var rightShift: CGFloat      // slide the right tip below the crossing

    func path(in rect: CGRect) -> Path {
        let r = rect  // full bounds, matching a stroked RoundedRectangle's size
        let cr = cornerRadius

        // capsule's left edge ∩ bottom line, and its top edge ∩ right line:
        // the outside segments stop here; the inside tips are slid past them
        let dyB = r.maxY - capCenterLeft.y
        let xCross = capCenterLeft.x - sqrt(max(0, capRadius * capRadius - dyB * dyB))
        let dxR = r.maxX - capCenterRight.x
        let yCross = capCenterRight.y - sqrt(max(0, capRadius * capRadius - dxR * dxR))

        let bTipX = xCross + bottomShift
        let bCurveX = min(r.maxX - cr, bTipX + bottomRunIn)
        let rTipY = yCross + rightShift
        let rCurveY = min(r.maxY - cr, rTipY + rightRunIn)

        var p = Path()
        // outside frame: right free end (at the capsule's top edge) up and around
        // to the bottom free end (at the capsule's left edge)
        p.move(to: CGPoint(x: r.maxX, y: yCross))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + cr))
        p.addQuadCurve(to: CGPoint(x: r.maxX - cr, y: r.minY), control: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + cr, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY + cr), control: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - cr))
        p.addQuadCurve(to: CGPoint(x: r.minX + cr, y: r.maxY), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: xCross, y: r.maxY))

        // inside corner piece: bottom tip → up around the bottom-right corner →
        // right tip, both free, gapped from the outside frame
        p.move(to: CGPoint(x: bTipX, y: r.maxY + bottomDrop))
        p.addQuadCurve(to: CGPoint(x: bCurveX, y: r.maxY), control: CGPoint(x: bTipX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - cr, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY - cr), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: rCurveY))
        p.addQuadCurve(
            to: CGPoint(x: r.maxX - rightDrop, y: rTipY), control: CGPoint(x: r.maxX, y: rTipY))
        return p
    }
}

/// a 26pt preview of a preset appearance. the mesh image is rendered once and
/// cached, so re-renders of the editor (e.g. dragging another slider) don't
/// recompute every swatch
private struct PresetSwatch: View {
    let appearance: SpaceAppearance
    var size: CGFloat = 26
    @State private var meshImage: CGImage?

    var body: some View {
        content
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().stroke(.white.opacity(0.15)))
            .task {
                if appearance.fill == .gradient {
                    meshImage = MeshGradientView.render(
                        points: appearance.effectiveMeshPoints, sharpness: appearance.meshSharpness)
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch appearance.fill {
        case .solid:
            appearance.colors.first?.color ?? .black
        case .gradient:
            if let meshImage {
                Image(decorative: meshImage, scale: 1).resizable().interpolation(.high)
            } else {
                appearance.colors.first?.color ?? .black
            }
        case .glass:
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Image(systemName: "snowflake")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
    }
}

// MARK: - Space creator

/// the new-space dialog: the space doesn't exist until "Create", so Cancel leaves
/// nothing behind
struct SpaceCreator: View {
    @Environment(TabManager.self) private var tabManager
    @State private var icon = "circle.fill"
    @State private var name = ""
    @State private var appearance = SpacePreset.all[0].appearance
    @State private var selectedPresetID: Int? = 0
    @State private var profileID = Profile.defaultID
    @FocusState private var nameFocused: Bool

    private var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Space")
                .font(.system(size: 15, weight: .semibold))

            IconRow(icon: $icon, name: name) {
                TextField("Name your space", text: $name)
                    .textFieldStyle(.plain)
                    .modifier(EditorField())
                    .focused($nameFocused)
                    .onSubmit { if canCreate { create() } }
            }
            section("Theme") { presetRow }
            // one profile is no choice at all, so the row waits for a second
            if tabManager.profiles.count > 1 {
                HStack {
                    Text("Profile")
                    Spacer()
                    ProfilePicker(selection: $profileID)
                }
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.plain)
                    .font(.body)
                    .foregroundStyle(.primary.opacity(0.6))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button { create() } label: {
                    Text("Create Space")
                        .font(.body.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().fill(
                                canCreate
                                    ? appearance.accent.opacity(0.9)
                                    : Color.primary.opacity(0.12)))
                        .foregroundStyle(canCreate ? .white : .primary.opacity(0.4))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
            }
            .padding(.top, 2)
        }
        .font(.body)
        .padding(18)
        .frame(width: 340)
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
        .onAppear {
            // a suggested identity, confirmed or changed before the space exists
            let n = tabManager.spaces.count
            icon = TabManager.defaultIcons[n % TabManager.defaultIcons.count]
            profileID = tabManager.currentProfile.id
            let preset = SpacePreset.all[n % SpacePreset.all.count]
            appearance = preset.appearance
            selectedPresetID = preset.id
            nameFocused = true
        }
    }

    /// the preset palettes as one row of swatches; the chosen one wears a ring.
    /// (finer control — custom meshes, grain — lives in the editor afterwards)
    private var presetRow: some View {
        HStack(spacing: 8) {
            ForEach(SpacePreset.all) { preset in
                Button {
                    appearance = preset.appearance
                    selectedPresetID = preset.id
                } label: {
                    PresetSwatch(appearance: preset.appearance)
                        .overlay(
                            Circle()
                                .stroke(
                                    selectedPresetID == preset.id
                                        ? Color.primary.opacity(0.9) : .clear,
                                    lineWidth: 2)
                                .padding(-3))
                        .animation(Motion.hover, value: selectedPresetID)
                }
                .buttonStyle(.plain)
                .tooltip(preset.name)
                .accessibilityAddTraits(selectedPresetID == preset.id ? .isSelected : [])
            }
        }
        .padding(.vertical, 3)
    }

    private func create() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        tabManager.createSpace(
            name: trimmed, icon: icon, appearance: appearance, profileID: profileID)
        dismiss()
    }

    private func dismiss() {
        tabManager.isSpaceCreatorVisible = false
    }
}

/// which profile a space browses as, by icon and name
private struct ProfilePicker: View {
    @Environment(TabManager.self) private var tabManager
    @Binding var selection: Profile.ID

    var body: some View {
        GlassMenu(title: "Profile", value: tabManager.profiles.first { $0.id == selection }?.name ?? "") {
            Picker("Profile", selection: $selection) {
                ForEach(tabManager.profiles) { profile in
                    Label { Text(profile.name) } icon: { SpaceGlyph(icon: profile.icon) }
                        .tag(profile.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }
}
