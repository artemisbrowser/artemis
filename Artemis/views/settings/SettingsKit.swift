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

/// one section: an optional bold title over a flat card, hairlines between its rows
struct SettingsCard<Content: View>: View {
    var title: String?
    var info: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .bold))
                    if let info { InfoButton(info) }
                }
                .padding(.leading, 10)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Divider().padding(.horizontal, 10) }
                        row.padding(10)
                    }
                }
            }
            .font(.system(size: 13))
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 14, style: .continuous))
        }
    }
}

/// a slider row: title and value chip, and a thick track between a word for each end. Off `standard`, a reset
/// button shows beside the chip
struct SettingsSliderRow: View {
    let title: String
    let info: String
    let chip: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let standard: Double
    let ends: (low: String, high: String)

    var body: some View {
        let changed = abs(value - standard) >= step / 2
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text(title)
                InfoButton(info)
                Spacer()
                if changed {
                    Button { value = standard } label: {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .tooltip("Reset to default")
                    .accessibilityLabel("Reset \(title) to default")
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
                }
                Text(chip)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.primary.opacity(0.08), in: .capsule)
            }
            .font(.system(size: 13))
            .animation(Motion.hover, value: changed)
            HStack(spacing: 10) {
                Text(ends.low)
                track
                Text(ends.high)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
    }

    private var track: some View {
        GeometryReader { geometry in
            let thumb = 22.0, travel = geometry.size.width - thumb
            let x = travel * (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.12)).frame(height: 5)
                Capsule().fill(Color.accentColor).frame(width: x + thumb / 2, height: 5)
                Capsule().fill(.white)
                    .frame(width: thumb, height: 14)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let fraction = min(max((drag.location.x - thumb / 2) / travel, 0), 1)
                    let raw = range.lowerBound + fraction * (range.upperBound - range.lowerBound)
                    value = (raw / step).rounded() * step
                })
        }
        .frame(height: 18)
        .accessibilityRepresentation { Slider(value: $value, in: range, step: step) }
        .accessibilityLabel(title)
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
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
    }
}

/// a plain row: title, optional ⓘ, and its control at the trailing edge; 37 pt tall in a card
struct SettingsPlainRow<Control: View>: View {
    let title: String
    var info: String?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            if let info { InfoButton(info) }
            Spacer(minLength: 12)
            control
        }
        .font(.system(size: 13))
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

/// a choice that has a look: one drawn tile per option at the row's trailing edge, the chosen one ringed
struct SettingsTiles<Value: Hashable, Art: View>: View {
    let title: String
    var info: String?
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    /// drawn in a 64 × 40 pt tile
    @ViewBuilder var art: (Value) -> Art

    var body: some View {
        SettingsPlainRow(title: title, info: info) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(options, id: \.value) { option in
                    let chosen = option.value == selection
                    Button { selection = option.value } label: {
                        VStack(spacing: 4) {
                            art(option.value)
                                .foregroundStyle(chosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                                .frame(width: 64, height: 40)
                                .background(.primary.opacity(0.08), in: .rect(cornerRadius: 8, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.accentColor, lineWidth: chosen ? 2 : 0)
                                }
                            Text(option.label)
                                .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                                .foregroundStyle(chosen ? .primary : .secondary)
                                .fixedSize()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.label)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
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
                .background(.primary.opacity(0.08), in: .rect(cornerRadius: 18, style: .continuous))
                .padding(.bottom, 6)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 24, weight: .bold))
            Text(sentence).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
    }
}
