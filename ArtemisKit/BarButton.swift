// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

extension EnvironmentValues {
    /// the host's design, which draws a bar's tooltips; none draws no tooltips
    @Entry public var addonDesign: (any AddonDesign)? = nil
    /// a bar's glyphs, rings and highlights: white on a dark bar, `.primary` on glass over a page
    @Entry public var barInk: Color = .white
    /// the bar's one button: it is as big as the glass, not 4 pt clear of its edge
    @Entry var isAloneInBar = false
}

/// a bar button's round face: a circle of ink under the pointer, a firmer one while it's on
public struct BarFace: ViewModifier {
    let isOn: Bool
    @Environment(\.barInk) private var ink
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isAloneInBar) private var isAlone
    @State private var isHovering = false

    public init(isOn: Bool) { self.isOn = isOn }

    public func body(content: Content) -> some View {
        content
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ink.opacity(isEnabled ? (isOn || isHovering ? 1 : 0.8) : 0.3))
            .frame(width: isAlone ? 38 : 30, height: isAlone ? 38 : 30)
            .background(ink.opacity(isOn ? 0.22 : isHovering && isEnabled ? 0.13 : 0), in: Circle())
            .contentShape(Circle())
            .onHover { isHovering = $0 }
            .animation(Motion.hover, value: isHovering)
    }
}

/// a round bar button; its tooltip shows `keys` as keycaps
public struct BarButton: View {
    let symbol: String
    let label: String
    let keys: [String]
    let isOn: Bool
    let action: () -> Void
    @Environment(\.addonDesign) private var design

    public init(_ symbol: String, _ label: String, keys: [String] = [], isOn: Bool = false, action: @escaping () -> Void) {
        (self.symbol, self.label, self.keys, self.isOn, self.action) = (symbol, label, keys, isOn, action)
    }

    public var body: some View {
        let button = Button(action: action) { Image(systemName: symbol).modifier(BarFace(isOn: isOn)) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        if let design { design.tooltip(AnyView(button), label, keys: keys) } else { button }
    }
}

/// a colour in a bar: a dot ringed in the bar's ink, the ring firmer on the one in use
public struct BarDot: View {
    let color: Color
    let label: String
    let isOn: Bool
    let action: () -> Void
    @Environment(\.barInk) private var ink
    @Environment(\.addonDesign) private var design

    public init(_ color: Color, _ label: String, isOn: Bool, action: @escaping () -> Void) {
        (self.color, self.label, self.isOn, self.action) = (color, label, isOn, action)
    }

    public var body: some View {
        let dot = Button(action: action) {
            // the on ring sits outside the dot, so it shows on a dot the colour of the ink
            Circle().fill(color)
                .overlay(Circle().strokeBorder(ink.opacity(0.3), lineWidth: 1))
                .frame(width: 14, height: 14)
                .padding(3)
                .overlay(Circle().strokeBorder(ink.opacity(isOn ? 0.95 : 0), lineWidth: 1.5))
                .frame(width: 20, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        if let design { design.tooltip(AnyView(dot), label, keys: []) } else { dot }
    }
}

/// bar buttons that sit together in one glass capsule
public struct BarGroup<Content: View>: View {
    let content: Content

    public init(@ViewBuilder _ content: () -> Content) { self.content = content() }

    public var body: some View {
        Group(subviews: content) { buttons in
            HStack(spacing: 2) { buttons }
                .padding(buttons.count == 1 ? 0 : 4)
                .environment(\.isAloneInBar, buttons.count == 1)
                .glassEffect(.regular, in: .capsule)
        }
    }
}
