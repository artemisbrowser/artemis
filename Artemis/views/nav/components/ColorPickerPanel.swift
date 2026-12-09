// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// a colour swatch that opens `ColorPickerPanel` in a popover
struct ColorSwatchPicker: View {
    @Binding var color: Color
    @State private var showing = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        Button { showing.toggle() } label: {
            shape.fill(color)
                .frame(width: 26, height: 26)
                .overlay(shape.strokeBorder(.primary.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .tooltip("Colour")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ColorPickerPanel(color: $color)
        }
    }
}

/// a colour as the picker holds it, each part 0...1. hue survives a trip through grey
struct HSB: Equatable {
    var h = 0.0
    var s = 1.0
    var b = 1.0

    var color: Color { Color(hue: h, saturation: s, brightness: b) }

    var rgb: (r: Double, g: Double, b: Double) {
        let sector = floor(h * 6), f = h * 6 - sector
        let p = b * (1 - s), q = b * (1 - f * s), t = b * (1 - (1 - f) * s)
        switch Int(sector) % 6 {
        case 0: return (b, t, p)
        case 1: return (q, b, p)
        case 2: return (p, b, t)
        case 3: return (p, q, b)
        case 4: return (t, p, b)
        default: return (b, p, q)
        }
    }

    var hsl: (s: Double, l: Double) {
        let l = b * (1 - s / 2), m = min(l, 1 - l)
        return (m == 0 ? 0 : (b - l) / m, l)
    }

    mutating func set(r: Double, g: Double, b blue: Double) {
        let top = max(r, g, blue), spread = top - min(r, g, blue)
        if spread > 0 {
            let sixth = top == r ? (g - blue) / spread : top == g ? 2 + (blue - r) / spread : 4 + (r - g) / spread
            h = (sixth / 6 + 1).truncatingRemainder(dividingBy: 1)
        }
        s = top == 0 ? 0 : spread / top
        b = top
    }

    mutating func set(hslSaturation: Double, lightness: Double) {
        b = lightness + hslSaturation * min(lightness, 1 - lightness)
        s = b == 0 ? 0 : 2 * (1 - lightness / b)
    }
}

/// how the picker writes a colour out and reads one back
enum ColorFormat: String, CaseIterable {
    case hex = "Hex"
    case rgb = "RGB"
    case hsl = "HSL"
    case hsv = "HSV"

    func text(_ c: HSB) -> String {
        func n(_ value: Double, _ scale: Double) -> Int { Int((value * scale).rounded()) }
        let (r, g, b) = c.rgb
        switch self {
        case .hex: return String(format: "#%02X%02X%02X", n(r, 255), n(g, 255), n(b, 255))
        case .rgb: return "rgb(\(n(r, 255)), \(n(g, 255)), \(n(b, 255)))"
        case .hsl: return "hsl(\(n(c.h, 360)), \(n(c.hsl.s, 100))%, \(n(c.hsl.l, 100))%)"
        case .hsv: return "hsv(\(n(c.h, 360)), \(n(c.s, 100))%, \(n(c.b, 100))%)"
        }
    }

    /// `text` read onto `current`, whose hue a grey keeps; nil when it isn't in this format
    func parse(_ text: String, onto current: HSB) -> HSB? {
        var c = current
        if self == .hex {
            let digits = text.trimmingCharacters(in: .whitespaces).drop { $0 == "#" }
            guard digits.count == 6, let v = Int(digits, radix: 16) else { return nil }
            c.set(r: Double(v >> 16 & 0xFF) / 255, g: Double(v >> 8 & 0xFF) / 255, b: Double(v & 0xFF) / 255)
            return c
        }
        let n = text.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
            .compactMap(Double.init)
        guard n.count >= 3 else { return nil }
        func unit(_ value: Double, _ scale: Double) -> Double { min(max(value / scale, 0), 1) }
        switch self {
        case .rgb: c.set(r: unit(n[0], 255), g: unit(n[1], 255), b: unit(n[2], 255))
        case .hsl:
            c.h = unit(n[0], 360)
            c.set(hslSaturation: unit(n[1], 100), lightness: unit(n[2], 100))
        default: c = HSB(h: unit(n[0], 360), s: unit(n[1], 100), b: unit(n[2], 100))
        }
        return c
    }
}

/// a colour picker: a saturation and brightness field, a hue rail, the value as editable
/// text in a chosen format, and a slider for each of that format's channels
struct ColorPickerPanel: View {
    @Binding var color: Color

    @State private var hsb = HSB()
    @State private var format = ColorFormat.hex
    @State private var text = ""

    private static let knobSize: CGFloat = 16
    private static let hues = stride(from: 0.0, through: 1.0, by: 1.0 / 12).map {
        Color(hue: $0, saturation: 1, brightness: 1)
    }

    var body: some View {
        VStack(spacing: 12) {
            field
            HStack(spacing: 10) {
                iconButton("Pick from screen", "eyedropper", action: sample)
                hueRail
            }
            HStack(spacing: 6) {
                GlassMenu(title: "Format", value: format.rawValue) {
                    Picker("Format", selection: $format) {
                        ForEach(ColorFormat.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                TextField("Colour value", text: $text)
                    .textFieldStyle(.plain)
                    .font(.callout.monospaced())
                    .padding(.horizontal, 12)
                    .frame(height: GlassControl.height)
                    .glassEffect(.regular, in: .capsule)
                    .onSubmit(applyText)
                    .accessibilityLabel("Colour value")
                iconButton("Copy", "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                iconButton("Random", "shuffle") {
                    edit(animated: true) {
                        $0 = HSB(h: .random(in: 0..<1), s: .random(in: 0.45...1), b: .random(in: 0.5...1))
                    }
                }
            }
            if !channels.isEmpty { channelSliders }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
            hsb.set(r: ns.redComponent, g: ns.greenComponent, b: ns.blueComponent)
            text = format.text(hsb)
        }
        .onChange(of: format) { text = format.text(hsb) }
    }

    private func iconButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .tooltip(title)
    }

    static func knob(_ fill: Color) -> some View {
        Circle().fill(fill)
            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            .frame(width: knobSize, height: knobSize)
            .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
    }

    // MARK: Field and rail

    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
        return GeometryReader { geo in
            let size = geo.size
            ZStack {
                LinearGradient(
                    colors: [.white, Color(hue: hsb.h, saturation: 1, brightness: 1)],
                    startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.1)))
            .overlay(Self.knob(hsb.color).position(x: hsb.s * size.width, y: (1 - hsb.b) * size.height))
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    edit {
                        $0.s = unit(drag.location.x / size.width)
                        $0.b = 1 - unit(drag.location.y / size.height)
                    }
                })
        }
        .frame(height: 150)
        .accessibilityElement()
        .accessibilityLabel("Saturation and brightness")
    }

    /// the knob's centre runs between the rail's end caps, and the hues with it
    private var hueRail: some View {
        GeometryReader { geo in
            let cap = Self.knobSize / 2, travel = geo.size.width - Self.knobSize
            Capsule()
                .fill(
                    LinearGradient(
                        colors: Self.hues,
                        startPoint: UnitPoint(x: cap / geo.size.width, y: 0.5),
                        endPoint: UnitPoint(x: 1 - cap / geo.size.width, y: 0.5)))
                .overlay(
                    Self.knob(Color(hue: hsb.h, saturation: 1, brightness: 1))
                        .position(x: cap + hsb.h * travel, y: cap))
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { drag in
                        edit { $0.h = unit((drag.location.x - cap) / travel) }
                    })
        }
        .frame(height: Self.knobSize)
        .accessibilityElement()
        .accessibilityLabel("Hue")
    }

    // MARK: Channels

    private struct Channel {
        let label: String
        /// 0...1
        let value: Double
        let scale: Double
        var unit = ""
        let set: (inout HSB, Double) -> Void
    }

    private var channels: [Channel] {
        let (r, g, b) = hsb.rgb, (s, l) = hsb.hsl
        let hue = Channel(label: "Hue", value: hsb.h, scale: 360, unit: "°") { $0.h = $1 }
        switch format {
        case .hex: return []
        case .rgb:
            return [
                Channel(label: "Red", value: r, scale: 255) { $0.set(r: $1, g: g, b: b) },
                Channel(label: "Green", value: g, scale: 255) { $0.set(r: r, g: $1, b: b) },
                Channel(label: "Blue", value: b, scale: 255) { $0.set(r: r, g: g, b: $1) },
            ]
        case .hsl:
            return [
                hue,
                Channel(label: "Saturation", value: s, scale: 100, unit: "%") {
                    $0.set(hslSaturation: $1, lightness: l)
                },
                Channel(label: "Lightness", value: l, scale: 100, unit: "%") {
                    $0.set(hslSaturation: s, lightness: $1)
                },
            ]
        case .hsv:
            return [
                hue,
                Channel(label: "Saturation", value: hsb.s, scale: 100, unit: "%") { $0.s = $1 },
                Channel(label: "Brightness", value: hsb.b, scale: 100, unit: "%") { $0.b = $1 },
            ]
        }
    }

    private var channelSliders: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            ForEach(channels, id: \.label) { channel in
                GridRow {
                    Text(channel.label)
                    Slider(
                        value: Binding(
                            get: { channel.value * channel.scale },
                            set: { new in edit { channel.set(&$0, new / channel.scale) } }),
                        in: 0...channel.scale
                    )
                    .accessibilityLabel(channel.label)
                    // a fixed width: the slider keeps its length as the digits change
                    Text("\(Int((channel.value * channel.scale).rounded()))\(channel.unit)")
                        .monospacedDigit()
                        .frame(width: 36, alignment: .trailing)
                }
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .controlSize(.small)
    }

    // MARK: Edits

    /// drags pass `animated: false`, so the knob stays under the pointer
    private func edit(animated: Bool = false, _ change: (inout HSB) -> Void) {
        withAnimation(animated ? Motion.hover : nil) {
            change(&hsb)
            color = hsb.color
            text = format.text(hsb)
        }
    }

    private func applyText() {
        guard let parsed = format.parse(text, onto: hsb) else { return text = format.text(hsb) }
        edit(animated: true) { $0 = parsed }
    }

    private func sample() {
        NSColorSampler().show { picked in
            guard let picked = picked?.usingColorSpace(.sRGB) else { return }
            edit(animated: true) { $0.set(r: picked.redComponent, g: picked.greenComponent, b: picked.blueComponent) }
        }
    }

    private func unit(_ value: CGFloat) -> Double { Double(min(max(value, 0), 1)) }
}
