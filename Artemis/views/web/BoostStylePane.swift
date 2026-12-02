// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// Style: the common changes as round toggles, the fine ones as sliders behind More
struct BoostStylePane: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    @AppStorage("boostMoreControls") private var showsMore = false
    @State private var choosesWidth = false
    let boost: Boost
    let change: BoostChange

    var body: some View {
        let edit = StyleEdit(boost: boost, change: change)
        let style = edit.style
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 0) {
                RoundToggle("Dark", "moon.fill", on: style.dark == true) { edit.set(\.dark, style.dark == true ? nil : true) }
                RoundToggle("Colour", "paintpalette.fill", on: style.tint != nil) {
                    edit.set(\.tint, style.tint == nil ? StyleEdit.tints[1].hue : nil)
                }
                widthMenu(edit)
                if let tab = tabManager.selectedTab {
                    let zoomed = abs(tab.zoomLevel - 1) > 0.001
                    RoundToggle(zoomed ? "\(Int((tab.zoomLevel * 100).rounded()))%" : "Larger", "textformat.size", on: zoomed) {
                        zoomed ? tab.resetZoom() : tab.zoomIn()
                    }
                    .accessibilityLabel("Text size")
                }
            }
            if style.tint != nil {
                TintSwatches(edit: edit)
                FillSlider(fine: StyleEdit.strength, edit: edit)
            }
            CapsuleRow("Font", "textformat") {
                Picker("Font", selection: Binding { style.font } set: { edit.set(\.font, $0) }) {
                    Text("Site's Own").tag(String?.none)
                    ForEach(StyleEdit.fonts, id: \.family) { Text($0.name).tag(String?.some($0.family)) }
                    if let font = style.font, !StyleEdit.fonts.contains(where: { $0.family == font }) {
                        Text(font).tag(String?.some(font))
                    }
                }
            }
            FillSlider(fine: StyleEdit.brightness, edit: edit)
            FillSlider(fine: StyleEdit.lineSpacing, edit: edit)
            Button {
                withAnimation(Motion.hover) { showsMore.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text(showsMore ? "Fewer Controls" : "More Controls")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(showsMore ? 180 : 0))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(0.7))
                .padding(.horizontal, 12)
                .frame(height: 26)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            if showsMore {
                ForEach(StyleEdit.more, id: \.title) { FillSlider(fine: $0, edit: edit) }
                CapsuleRow("Text case", "textformat.abc") {
                    Picker(
                        "Text case",
                        selection: Binding { StyleEdit.cases.contains(style.textCase ?? "") ? style.textCase : nil } set: { edit.set(\.textCase, $0) }
                    ) {
                        Text("Site's Own").tag(String?.none)
                        Text("UPPERCASE").tag(String?.some("uppercase"))
                        Text("lowercase").tag(String?.some("lowercase"))
                        Text("Title Case").tag(String?.some("capitalize"))
                    }
                }
            }
        }
    }

    private func widthMenu(_ edit: StyleEdit) -> some View {
        let width = edit.style.width
        let name: String = switch width {
        case nil: "Off"
        case 72: "Comfortable"
        case 60: "Narrow"
        case let width?: "Custom (\(width.isFinite ? Int(min(max(width, 30), 200).rounded()) : 30))"
        }
        return Button {
            choosesWidth = true
        } label: {
            RoundFace(title: width == nil ? "Width" : name, symbol: "text.justify.left", on: width != nil)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $choosesWidth, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                let custom: [(Double?, String)] = width.map { $0 == 72 || $0 == 60 ? [] : [($0, name)] } ?? []
                ForEach(Array(([(nil, "Off"), (72, "Comfortable"), (60, "Narrow")] + custom).enumerated()), id: \.offset) { _, option in
                    Button {
                        edit.set(\.width, option.0)
                        choosesWidth = false
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).opacity(option.0 == width ? 1 : 0)
                            Text(option.1).font(.system(size: 13))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
            .frame(width: 170)
        }
        .accessibilityLabel("Reading width")
        .accessibilityValue(name)
    }
}

/// one Boost's style: a control put back to neutral leaves nothing stored
@MainActor
private struct StyleEdit {
    let boost: Boost
    let change: BoostChange

    var style: BoostStyle { boost.style ?? BoostStyle() }

    func set<Value>(_ path: WritableKeyPath<BoostStyle, Value>, _ value: Value, saving: Bool = true) {
        change(saving) { boost in
            var style = boost.style ?? BoostStyle()
            style[keyPath: path] = value
            boost.style = style == BoostStyle() ? nil : style
        }
    }

    func value(_ path: WritableKeyPath<BoostStyle, Double?>, neutral: Double) -> Binding<Double> {
        Binding { style[keyPath: path] ?? neutral } set: { set(path, abs($0 - neutral) < 0.005 ? nil : $0, saving: false) }
    }

    func commit(_ path: WritableKeyPath<BoostStyle, Double?>) { set(path, style[keyPath: path]) }

    static let fonts: [(name: String, family: String)] = [
        ("System", "system-ui"), ("New York", "ui-serif"), ("Rounded", "ui-rounded"), ("Mono", "monospace"),
        ("Georgia", "Georgia"), ("Charter", "Charter"), ("Avenir Next", "Avenir Next"), ("Verdana", "Verdana"),
        ("OpenDyslexic", "OpenDyslexic"), ("Atkinson Hyperlegible", "Atkinson Hyperlegible"),
    ].filter { $0.family.contains("-") || $0.family == "monospace" || NSFontManager.shared.availableFontFamilies.contains($0.family) }

    /// hues as `BoostStyle.tint` takes them, degrees
    static let tints: [(name: String, hue: Double)] = [
        ("Rose", 350), ("Amber", 35), ("Sage", 110), ("Teal", 175), ("Sky", 205), ("Slate", 225),
    ]

    static let cases: Set = ["uppercase", "lowercase", "capitalize"]

    struct Fine {
        let title: String
        let symbol: String
        let path: WritableKeyPath<BoostStyle, Double?>
        let range: ClosedRange<Double>
        let neutral: Double
        let percent: Bool
    }

    static let strength = Fine(title: "Strength", symbol: "paintpalette", path: \.tintAmount, range: 0...1, neutral: 0.5, percent: true)
    static let brightness = Fine(title: "Brightness", symbol: "sun.max", path: \.brightness, range: 0.5...1.5, neutral: 1, percent: true)
    static let lineSpacing = Fine(
        title: "Line spacing", symbol: "arrow.up.and.down.text.horizontal", path: \.lineSpacing, range: 1...2.5, neutral: 1, percent: false)
    static let more: [Fine] = [
        Fine(title: "Contrast", symbol: "circle.lefthalf.filled", path: \.contrast, range: 0.5...1.5, neutral: 1, percent: true),
        Fine(title: "Saturation", symbol: "drop", path: \.saturation, range: 0...2, neutral: 1, percent: true),
        Fine(title: "Letter spacing", symbol: "character", path: \.letterSpacing, range: 0...0.3, neutral: 0, percent: false),
        Fine(title: "Greyscale", symbol: "circle.dotted", path: \.grey, range: 0...1, neutral: 0, percent: true),
        Fine(title: "Sepia", symbol: "photo", path: \.sepia, range: 0...1, neutral: 0, percent: true),
    ]

    func shown(_ fine: Fine) -> String {
        let value = style[keyPath: fine.path] ?? fine.neutral
        return fine.percent ? "\(Int((value * 100).rounded()))%" : String(format: "%.2f", value)
    }
}

private struct RoundFace: View {
    @Environment(\.chromeInk) private var ink
    let title: String
    let symbol: String
    let on: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(on ? Color.white : ink.opacity(0.85))
                .frame(width: 46, height: 46)
                .background(Circle().fill(on ? Color.accentColor : .clear))
                .chromeGlass(in: .circle, interactive: true)
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(ink.opacity(0.75))
                .lineLimit(1)
                .fixedSize()
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

private struct RoundToggle: View {
    let title: String
    let symbol: String
    let on: Bool
    let action: () -> Void

    init(_ title: String, _ symbol: String, on: Bool, action: @escaping () -> Void) {
        (self.title, self.symbol, self.on, self.action) = (title, symbol, on, action)
    }

    var body: some View {
        Button(action: action) { RoundFace(title: title, symbol: symbol, on: on) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(on ? "On" : "Off")
    }
}

/// symbol and name on a glass capsule, with a native menu at the end
private struct CapsuleRow<Control: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let control: Control

    init(_ title: String, _ symbol: String, @ViewBuilder control: () -> Control) {
        (self.title, self.symbol, self.control) = (title, symbol, control())
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 16)
            Text(title).font(.system(size: 12, weight: .medium))
            Spacer(minLength: 4)
            control.labelsHidden().fixedSize().controlSize(.small)
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 34)
        .chromeGlass(in: .capsule)
    }
}

/// a row of tint colours, the first one none
private struct TintSwatches: View {
    @Environment(\.chromeInk) private var ink
    let edit: StyleEdit

    var body: some View {
        HStack(spacing: 0) {
            swatch(nil, "No colour")
            ForEach(StyleEdit.tints, id: \.hue) { swatch($0.hue, $0.name) }
        }
    }

    private func swatch(_ hue: Double?, _ name: String) -> some View {
        let picked = hue.map { hue in edit.style.tint.map { abs($0 - hue) < 1 } == true } ?? (edit.style.tint == nil)
        return Button {
            edit.set(\.tint, hue)
        } label: {
            ZStack {
                if let hue {
                    Circle().fill(Color(hue: hue / 360, saturation: 0.5, brightness: 0.9))
                } else {
                    Circle().strokeBorder(ink.opacity(0.35), lineWidth: 1.5)
                    Image(systemName: "line.diagonal").font(.system(size: 12, weight: .semibold)).foregroundStyle(ink.opacity(0.45))
                }
            }
            .frame(width: 20, height: 20)
            .padding(3)
            .overlay(Circle().strokeBorder(ink.opacity(picked ? 0.85 : 0), lineWidth: 2))
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tooltip(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// a slider that is its own track: the filled part is the value, the symbol and name sit inside
private struct FillSlider: View {
    @Environment(\.chromeInk) private var ink
    let fine: StyleEdit.Fine
    let edit: StyleEdit

    var body: some View {
        let value = edit.value(fine.path, neutral: fine.neutral)
        let span = fine.range.upperBound - fine.range.lowerBound
        let filled = min(max((value.wrappedValue - fine.range.lowerBound) / span, 0), 1)
        HStack(spacing: 8) {
            Image(systemName: fine.symbol).font(.system(size: 12, weight: .medium)).frame(width: 16)
            Text(fine.title).font(.system(size: 12, weight: .medium))
            Spacer(minLength: 4)
            Text(edit.shown(fine)).font(.system(size: 11).monospacedDigit()).foregroundStyle(ink.opacity(0.6))
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(alignment: .leading) {
            GeometryReader { geometry in
                ink.opacity(0.16).frame(width: geometry.size.width * filled)
            }
        }
        .chromeGlass(in: .capsule)
        .clipShape(.capsule)
        .overlay {
            GeometryReader { geometry in Color.clear.contentShape(.capsule).gesture(drag(value, span, geometry.size.width)) }
        }
        .accessibilityElement()
        .accessibilityLabel(fine.title)
        .accessibilityValue(edit.shown(fine))
        .accessibilityAdjustableAction { direction in
            let step = span / 20
            value.wrappedValue = min(max(value.wrappedValue + (direction == .increment ? step : -step), fine.range.lowerBound), fine.range.upperBound)
            edit.commit(fine.path)
        }
    }

    private func drag(_ value: Binding<Double>, _ span: Double, _ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value.wrappedValue = fine.range.lowerBound + min(max($0.location.x / max(width, 1), 0), 1) * span }
            .onEnded { _ in edit.commit(fine.path) }
    }
}
