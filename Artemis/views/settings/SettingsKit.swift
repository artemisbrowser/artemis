// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// a settings page of cards: 20 pt margins, 30 pt between sections
struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) { content }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension ContainerValues {
    /// a row's inset from its card's edge; a picture row nests at card radius − inset
    @Entry var cardRowInset: CGFloat = 10
}

/// one section: an optional bold title over a flat card, hairlines between its rows
struct SettingsCard<Content: View>: View {
    var title: String?
    var info: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(spacing: 6) {
                    Text(title).font(.body.weight(.bold))
                    if let info { InfoButton(info) }
                }
                .padding(.leading, 10)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Divider().padding(.horizontal, 10) }
                        row.padding(row.containerValues.cardRowInset)
                    }
                }
            }
            .font(.body)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: Radius.card, style: .continuous))
        }
    }
}

/// a slider row: title, value chip and, when `changed`, a reset, over the system slider. a drag calls `set` with
/// `saving` false until release; a step from the keyboard or VoiceOver saves at once. `ends` names each end in
/// Settings; panels pass none and get the tighter row
struct SettingsSliderRow: View {
    let title: String
    var info: String?
    let chip: String
    let changed: Bool
    let value: Double
    let range: ClosedRange<Double>
    /// the stored value's snap; a VoiceOver step is never smaller, or rounding takes it back
    var step: Double?
    var ends: (low: String, high: String)?
    var resetHint = "Reset to default"
    let set: (Double, _ saving: Bool) -> Void
    let reset: () -> Void
    @State private var dragging = false
    /// the drag's latest value: the slider's end-of-drag callback can be the one made when the drag began
    @State private var dragged: Double?

    var body: some View {
        VStack(spacing: ends == nil ? 6 : 8) {
            HStack(spacing: 6) {
                Text(title)
                if let info { InfoButton(info) }
                Spacer(minLength: 6)
                if changed {
                    Button(action: reset) {
                        Image(systemName: "arrow.counterclockwise").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .tooltip(resetHint)
                    .accessibilityLabel("Reset \(title)")
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
                }
                Text(chip)
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.primary.opacity(0.08), in: .capsule)
            }
            .font(.body)
            .animation(Motion.hover, value: changed)
            if let ends {
                HStack(spacing: 10) {
                    Text(ends.low)
                    slider.frame(height: 18)
                    Text(ends.high)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            } else {
                slider
            }
        }
    }

    private var slider: some View {
        Slider(
            value: Binding { value } set: {
                dragged = $0
                set($0, !dragging)
            }, in: range,
            onEditingChanged: { editing in
                dragging = editing
                if editing { dragged = nil } else { set(dragged ?? value, true) }
            })
        .labelsHidden()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(chip)
        .accessibilityAdjustableAction { direction in
            let by = max((range.upperBound - range.lowerBound) / 20, step ?? 0)
            set(min(max(value + (direction == .increment ? by : -by), range.lowerBound), range.upperBound), true)
        }
    }
}

extension SettingsSliderRow {
    /// a stored setting: every value snaps to `step`, and the reset returns `standard`
    init(
        title: String, info: String, chip: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double,
        standard: Double, ends: (low: String, high: String)
    ) {
        self.init(
            title: title, info: info, chip: chip, changed: abs(value.wrappedValue - standard) >= step / 2,
            value: value.wrappedValue, range: range, step: step, ends: ends,
            set: { next, _ in value.wrappedValue = (next / step).rounded() * step }, reset: { value.wrappedValue = standard })
    }
}

/// a picture of the real thing on the current space's colours; glass spaces get a flat dark stage
struct SettingsStage<Content: View>: View {
    @Environment(TabManager.self) private var tabManager
    let height: Double
    /// built with the ink that reads on the stage
    @ViewBuilder var content: (Color) -> Content

    var body: some View {
        let look = tabManager.currentSpace.appearance
        ZStack {
            if look.fill == .glass { Color(white: 0.16) } else { FillLayer(appearance: look) }
            content(look.fill == .glass ? .white : look.chromeInk)
        }
        .frame(height: height)
        .clipShape(.rect(cornerRadius: Radius.row, style: .continuous))
        .containerValue(\.cardRowInset, Radius.card - Radius.row)
    }
}

/// a plain row: title, optional ⓘ, and its control at the trailing edge; 37 pt tall in a card
struct SettingsPlainRow<Control: View>: View {
    let title: String
    var info: String?
    var alignment = VerticalAlignment.center
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: alignment, spacing: 6) {
            Text(title)
            if let info { InfoButton(info) }
            Spacer(minLength: 12)
            control
        }
        .font(.body)
        .frame(minHeight: 17)
    }
}

struct SettingsToggle: View {
    let title: String
    var info: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingsPlainRow(title: title, info: info) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }
}

/// a pop-up drawn bare: the chosen value's text and a round chevron badge
struct SettingsPopUp<Value: Hashable>: View {
    let title: String
    var info: String?
    @Binding var selection: Value
    let options: [(value: Value, label: String)]

    var body: some View {
        SettingsPlainRow(title: title, info: info) {
            Menu {
                Picker(title, selection: $selection) {
                    ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    Text(options.first { $0.value == selection }?.label ?? "")
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 20, height: 20)
                        .background(.primary.opacity(0.1), in: .circle)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(title)
        }
    }
}

/// the Settings sidebar search field's size, which full-row glass controls share
enum GlassControl {
    static let width: CGFloat = 220
    static let height: CGFloat = 28
}

/// a choice as the system's segmented control drawn as a toolbar draws it: glass capsule, inset pill, a lens lifted by a press
struct GlassSegments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    /// nil sizes the control to its segments
    var width: CGFloat? = GlassControl.width
    /// 36 is the toolbar switcher's own height
    var height = GlassControl.height

    var body: some View {
        SystemSegments(selection: $selection, options: options, width: width, height: height)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
    }
}

private struct SystemSegments<Value: Hashable>: NSViewRepresentable {
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    let width: CGFloat?
    let height: CGFloat

    func makeCoordinator() -> SegmentTarget { SegmentTarget() }

    func makeNSView(context: Context) -> NSGlassEffectView {
        let control = ToolbarSegments(labels: [], trackingMode: .selectOne, target: context.coordinator, action: #selector(SegmentTarget.picked))
        control.controlSize = height >= 36 ? .extraLarge : height >= 28 ? .large : .regular
        control.segmentDistribution = .fillEqually
        let glass = NSGlassEffectView()
        glass.cornerRadius = height / 2
        glass.contentView = control
        return glass
    }

    func updateNSView(_ glass: NSGlassEffectView, context: Context) {
        guard let control = glass.contentView as? NSSegmentedControl else { return }
        context.coordinator.pick = { selection = options[$0].value }
        if control.segmentCount != options.count { control.segmentCount = options.count }
        for (index, option) in options.enumerated() where control.label(forSegment: index) != option.label {
            control.setLabel(option.label, forSegment: index)
        }
        control.selectedSegment = options.firstIndex { $0.value == selection } ?? -1
        control.isEnabled = context.environment.isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSGlassEffectView, context: Context) -> CGSize? {
        CGSize(width: width ?? nsView.contentView?.fittingSize.width ?? 0, height: height)
    }
}

private final class SegmentTarget: NSObject {
    var pick: (Int) -> Void = { _ in }

    @objc func picked(_ sender: NSSegmentedControl) { pick(sender.selectedSegment) }
}

private final class ToolbarSegments: NSSegmentedControl {
    /// AppKit's own switches for the toolbar drawing, which also needs a glass view above the control. 4 is a toolbar item's context.
    /// Unread, the control draws its window style.
    @objc var computed_effectiveInCenteredToolbarItem: Bool { true }
    @objc var computed_effectiveSemanticContext: Int { 4 }
}

/// a menu as a glass capsule showing the chosen value
struct GlassMenu<Items: View>: View {
    let title: String
    let value: String
    @ViewBuilder var items: Items

    var body: some View {
        Menu {
            items
        } label: {
            HStack(spacing: 6) {
                Text(value)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
        }
        .menuIndicator(.hidden)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// a choice that has a look: one drawn tile per option at the row's trailing edge, the chosen one ringed
struct SettingsTiles<Value: Hashable, Art: View>: View {
    let title: String
    var info: String?
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    /// the size of `art` that is a picture, cornered at `Radius.row`; nil draws it as a glyph in a 64 × 40 pt tile
    var picture: CGSize?
    @ViewBuilder var art: (Value) -> Art
    @FocusState private var focused: Value?
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        // a picture's ring goes round it, a glyph tile's inside its edge
        let ring: CGFloat = picture == nil ? 2 : 3, outset = picture == nil ? 0 : ring
        let corner = picture == nil ? Radius.field : Radius.row
        SettingsPlainRow(title: title, info: info, alignment: picture == nil ? .center : .top) {
            HStack(alignment: .top, spacing: picture == nil ? 8 : 14) {
                ForEach(options, id: \.value) { option in
                    let chosen = option.value == selection
                    Button { selection = option.value } label: {
                        VStack(spacing: 4) {
                            art(option.value)
                                .foregroundStyle(chosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                                .frame(width: picture?.width ?? 64, height: picture?.height ?? 40)
                                .background(.primary.opacity(0.08), in: .rect(cornerRadius: corner, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: corner + outset, style: .continuous)
                                        .strokeBorder(Color.accentColor, lineWidth: chosen ? ring : 0)
                                        .padding(-outset)
                                }
                                .padding(outset)
                            Text(option.label)
                                .font(.subheadline.weight(chosen ? .semibold : .regular))
                                .foregroundStyle(chosen ? .primary : .secondary)
                                .fixedSize()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .focused($focused, equals: option.value)
                    .accessibilityLabel(option.label)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                guard let index = options.firstIndex(where: { $0.value == focused }) else { return .ignored }
                let next = index + ((press.key == .rightArrow) == (direction == .leftToRight) ? 1 : -1)
                guard options.indices.contains(next) else { return .handled }
                selection = options[next].value
                focused = options[next].value
                return .handled
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
        }
    }
}

/// the head of a list page: icon tile, title and one sentence, centred
struct SettingsHero: View {
    let symbol: String
    let title: String
    let sentence: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 64, height: 64)
                .background(.primary.opacity(0.08), in: .rect(cornerRadius: Radius.card, style: .continuous))
                .padding(.bottom, 6)
                .accessibilityHidden(true)
            Text(title).font(.title.bold())
            Text(sentence).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
    }
}
