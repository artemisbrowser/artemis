// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// the current space as a glass circle. a tap opens every space in a pill to its right that
/// switches and closes on click, reorders by drag and closes when the pointer leaves; a held press opens
/// the same pill and switches to the space it is released over
struct SpaceBall: View {
    static let side: CGFloat = 32
    static let pitch: CGFloat = 30
    private static let holdDelay: Duration = .milliseconds(250)
    private static let inset = (side - pitch) / 2

    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    @State private var mode: Mode?
    @State private var hovered: Space.ID?
    /// the pill's order mid-drag; the model takes it on release
    @State private var order: [Space.ID]?
    @State private var dragged: Space.ID?
    @State private var hold: Task<Void, Never>?
    @State private var isInside = false

    private enum Mode { case tapped, held }

    private var shown: [Space] {
        order?.compactMap { id in tabManager.spaces.first { $0.id == id } } ?? tabManager.spaces
    }

    var body: some View {
        let current = tabManager.currentSpace
        Color.clear
            .frame(width: Self.side, height: Self.side)
            .contentShape(.circle)
            .gesture(press)
            .overlay(alignment: .leading) { pill }
            .animation(Motion.pop, value: mode)
            .tooltip(mode == nil ? current.name : "")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Space: \(current.name)")
            .accessibilityAddTraits(.isButton)
            .accessibilityActions {
                ForEach(tabManager.spaces) { space in
                    Button("Switch to \(space.name)") { tabManager.selectSpace(space) }
                }
            }
    }

    /// one glass shape: the ball's circle, grown to the right into every space when open, the
    /// current space's icon riding from the ball's middle to its own slot
    private var pill: some View {
        let open = mode != nil
        let current = tabManager.currentSpace.id
        return ZStack(alignment: .leading) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, space in
                let visible = open || space.id == current
                item(space, open: open)
                    .opacity(visible ? 1 : 0)
                    .scaleEffect(visible ? (open ? 1 : 14 / 13) : 0.5)
                    .offset(x: open ? Self.pitch * CGFloat(index) : 0)
            }
        }
        .padding(.horizontal, Self.inset)
        .frame(width: open ? Self.inset * 2 + Self.pitch * CGFloat(shown.count) : Self.side, height: Self.side, alignment: .leading)
        .chromeGlass(in: .capsule, interactive: true)
        .coordinateSpace(.named(Self.space))
        .allowsHitTesting(mode == .tapped)
        .onHover {
            isInside = $0
            if !$0, dragged == nil { close() }
        }
        .animation(Motion.pop, value: order)
        .animation(Motion.hover, value: hovered)
    }

    private static let space = "spaceBall"

    private func item(_ space: Space, open: Bool) -> some View {
        let isCurrent = space.id == tabManager.currentSpace.id
        let lit = hovered == space.id || dragged == space.id
        return SpaceGlyph(icon: space.icon, size: 13, weight: .semibold)
            .foregroundStyle(space.appearance.accent)
            .frame(width: Self.pitch - 4, height: Self.pitch - 4)
            .background(Circle().fill(ink.opacity(lit ? 0.2 : isCurrent && open ? 0.1 : 0)))
            .scaleEffect(dragged == space.id ? 1.15 : 1)
            .frame(width: Self.pitch, height: Self.side)
            .contentShape(Rectangle())
            .onHover { if $0 { hovered = space.id } else if hovered == space.id { hovered = nil } }
            .onTapGesture {
                tabManager.selectSpace(space)
                close()
            }
            .highPriorityGesture(reorder(space))
            .tooltip(space.name)
    }

    /// the pill's slot under `x`, measured from the ball's leading edge
    private func slot(at x: CGFloat) -> Int? {
        let index = Int(((x - Self.inset) / Self.pitch).rounded(.down))
        return shown.indices.contains(index) ? index : nil
    }

    /// short: opens the pill for clicking. held past `holdDelay`: opens it now, and the release picks
    private var press: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if hold == nil, mode == nil {
                    hold = Task {
                        try? await Task.sleep(for: Self.holdDelay)
                        if !Task.isCancelled { mode = .held }
                    }
                }
                if mode == .held { hovered = slot(at: value.location.x).map { shown[$0].id } }
            }
            .onEnded { value in
                hold?.cancel()
                hold = nil
                if mode == .held {
                    if let index = slot(at: value.location.x) { tabManager.selectSpace(shown[index]) }
                    close()
                } else {
                    mode = .tapped
                }
            }
    }

    private func reorder(_ space: Space) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .onChanged { value in
                DragCursor.hold()
                dragged = space.id
                var next = order ?? tabManager.spaces.map(\.id)
                if let from = next.firstIndex(of: space.id), let to = slot(at: value.location.x), to != from {
                    next.move(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
                    order = next
                }
            }
            .onEnded { _ in
                if let index = order?.firstIndex(of: space.id) { tabManager.moveSpace(space, to: index) }
                order = nil
                dragged = nil
                if !isInside { close() }
            }
    }

    private func close() {
        mode = nil
        hovered = nil
    }
}
