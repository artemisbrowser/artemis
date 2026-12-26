// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// Style: cards of real ranges, as Settings lays them out
struct BoostStylePane: View {
    @Environment(TabManager.self) private var tabManager
    let boost: Boost
    let change: BoostChange

    var body: some View {
        let edit = StyleEdit(boost: boost, change: change)
        let style = edit.style
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: "Colour") {
                SettingsToggle(title: "Dark", isOn: Binding { style.dark == true } set: { edit.set(\.dark, $0 ? true : nil) })
                TintRow(edit: edit)
                if style.colour != nil { SliderRow(fine: StyleEdit.strength, edit: edit) }
            }
            SettingsCard(title: "Text") {
                if let tab = tabManager.unlockedContentTab { TextSizeRow(tab: tab) }
                SettingsPlainRow(title: "Font") {
                    Picker("Font", selection: Binding { style.font } set: { edit.set(\.font, $0) }) {
                        Text("Site's Own").tag(String?.none)
                        ForEach(StyleEdit.fonts, id: \.family) { Text($0.name).tag(String?.some($0.family)) }
                        if let font = style.font, !StyleEdit.fonts.contains(where: { $0.family == font }) {
                            Text(font).tag(String?.some(font))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                ForEach(StyleEdit.text, id: \.title) { SliderRow(fine: $0, edit: edit) }
                SettingsPlainRow(title: "Text case") {
                    Picker(
                        "Text case",
                        selection: Binding { StyleEdit.cases.contains(style.textCase ?? "") ? style.textCase : nil } set: { edit.set(\.textCase, $0) }
                    ) {
                        Text("Site's Own").tag(String?.none)
                        Text("UPPERCASE").tag(String?.some("uppercase"))
                        Text("lowercase").tag(String?.some("lowercase"))
                        Text("Title Case").tag(String?.some("capitalize"))
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            SettingsCard(title: "Adjust") {
                ForEach(StyleEdit.adjust, id: \.title) { SliderRow(fine: $0, edit: edit) }
            }
        }
        .controlSize(.small)
        .modifier(ChromeGlassScheme())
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

    static let fonts: [(name: String, family: String)] = [
        ("System", "system-ui"), ("New York", "ui-serif"), ("Rounded", "ui-rounded"), ("Mono", "monospace"),
        ("Georgia", "Georgia"), ("Charter", "Charter"), ("Avenir Next", "Avenir Next"), ("Verdana", "Verdana"),
        ("OpenDyslexic", "OpenDyslexic"), ("Atkinson Hyperlegible", "Atkinson Hyperlegible"),
    ].filter { $0.family.contains("-") || $0.family == "monospace" || NSFontManager.shared.availableFontFamilies.contains($0.family) }

    static let tints: [(name: String, hue: Double)] = [
        ("Rose", 350), ("Amber", 35), ("Sage", 110), ("Teal", 175), ("Sky", 205), ("Slate", 225),
    ]

    static let cases: Set = ["uppercase", "lowercase", "capitalize"]

    struct Fine {
        let title: String
        let path: WritableKeyPath<BoostStyle, Double?>
        let range: ClosedRange<Double>
        /// where nothing is stored; a value outside `range` there, like an unlimited width, is shown at the end
        let neutral: Double
        let shown: (Double?) -> String
    }

    private static func percent(_ value: Double?) -> String { "\(Int(((value ?? 1) * 100).rounded()))%" }

    static let strength = Fine(title: "Strength", path: \.tintAmount, range: 0.1...1, neutral: 0.5) { percent($0 ?? 0.5) }
    static let text: [Fine] = [
        Fine(title: "Line spacing", path: \.lineSpacing, range: 1...2.5, neutral: 1) { $0.map { String(format: "%.1f×", $0) } ?? "Site's Own" },
        Fine(title: "Letter spacing", path: \.letterSpacing, range: 0...0.3, neutral: 0) { $0.map { String(format: "%.2f em", $0) } ?? "Site's Own" },
        Fine(title: "Reading width", path: \.width, range: 40...120, neutral: 120) {
            $0.map { "\($0.isFinite ? Int(min(max($0, 30), 200).rounded()) : 30) ch" } ?? "Site's Own"
        },
    ]
    static let adjust: [Fine] = [
        Fine(title: "Brightness", path: \.brightness, range: 0.5...1.5, neutral: 1, shown: percent),
        Fine(title: "Contrast", path: \.contrast, range: 0.5...1.5, neutral: 1, shown: percent),
        Fine(title: "Saturation", path: \.saturation, range: 0...2, neutral: 1, shown: percent),
        Fine(title: "Greyscale", path: \.grey, range: 0...1, neutral: 0) { percent($0 ?? 0) },
        Fine(title: "Sepia", path: \.sepia, range: 0...1, neutral: 0) { percent($0 ?? 0) },
    ]
}

private struct SliderRow: View {
    let fine: StyleEdit.Fine
    let edit: StyleEdit

    var body: some View {
        let stored = edit.style[keyPath: fine.path]
        SettingsSliderRow(
            title: fine.title, chip: fine.shown(stored), changed: stored != nil,
            value: min(max(stored ?? fine.neutral, fine.range.lowerBound), fine.range.upperBound), range: fine.range,
            resetHint: "Reset to the site's own"
        ) { next, saving in
            edit.set(fine.path, abs(next - fine.neutral) < (fine.range.upperBound - fine.range.lowerBound) / 200 ? nil : next, saving: saving)
        } reset: {
            edit.set(fine.path, nil)
        }
    }
}

/// the page zoom this site keeps, 50 to 200%
private struct TextSizeRow: View {
    let tab: BrowserTab

    var body: some View {
        let zoom = tab.zoomLevel
        SettingsSliderRow(
            title: "Text size", chip: "\(Int((zoom * 100).rounded()))%", changed: abs(zoom - ZoomStore.defaultZoom) > 0.001,
            value: min(max(zoom, 0.5), 2), range: 0.5...2, resetHint: "Reset to the site's own"
        ) { next, _ in
            tab.setZoom(abs(next - 1) < 0.025 ? ZoomStore.defaultZoom : (next * 20).rounded() / 20)
        } reset: {
            tab.resetZoom()
        }
    }
}

/// no colour, the quick picks, then any colour from the app's picker
private struct TintRow: View {
    let edit: StyleEdit

    var body: some View {
        let colour = edit.style.colour
        HStack(spacing: 0) {
            swatch(nil, "No colour")
            ForEach(StyleEdit.tints, id: \.hue) { swatch(BoostStyle.preset(hue: $0.hue), $0.name) }
            let custom = colour.map { picked in !StyleEdit.tints.contains { BoostStyle.preset(hue: $0.hue) == picked } } == true
            ColorSwatchPicker(color: Binding { Color(boostColour: colour ?? BoostStyle.preset(hue: 205)) } set: { edit.set(\.colour, $0.boostColour) })
                .padding(2)
                .overlay(RoundedRectangle(cornerRadius: Radius.field, style: .continuous).strokeBorder(.primary.opacity(custom ? 0.85 : 0), lineWidth: 2))
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Any colour")
        }
    }

    private func swatch(_ hex: String?, _ name: String) -> some View {
        let picked = edit.style.colour == hex
        return Button {
            edit.set(\.colour, hex)
        } label: {
            ZStack {
                if let hex {
                    Circle().fill(Color(boostColour: hex))
                } else {
                    Circle().strokeBorder(.primary.opacity(0.35), lineWidth: 1.5)
                    Image(systemName: "line.diagonal").font(.callout.weight(.semibold)).foregroundStyle(.primary.opacity(0.45))
                }
            }
            .frame(width: 20, height: 20)
            .padding(3)
            .overlay(Circle().strokeBorder(.primary.opacity(picked ? 0.85 : 0), lineWidth: 2))
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tooltip(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

private extension Color {
    init(boostColour hex: String) {
        let rgb = BoostStyle.rgb(hex) ?? (1, 1, 1)
        self.init(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    var boostColour: String? {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        return BoostStyle.hex(r: c.redComponent, g: c.greenComponent, b: c.blueComponent)
    }
}
