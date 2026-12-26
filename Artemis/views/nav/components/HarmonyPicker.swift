// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// HarmonyPicker's pad, knob and swatch measures are adapted from MIT-licensed code (Settings ▸ Acknowledgements)
import AppKit
import SwiftUI

/// guided space colours on a dotted pad over the space as it will look. a knob's angle is its hue and its distance
/// from the centre how pale it is; − and + on the pad set how many, and the swatch page sets the harmony
struct HarmonyPicker: View {
    @Binding var appearance: SpaceAppearance
    /// shows a drag's theme on the space; `appearance` takes it as the drag starts and ends
    let wear: (SpaceAppearance) -> Void
    @State private var dragged: SpaceAppearance?
    @State private var harmony: Harmony
    @State private var page = 0
    @State private var grabbed: Int?
    /// a press on a knob moves nothing until it travels `slop`
    @State private var held = false
    @State private var hovered = false

    init(appearance: Binding<SpaceAppearance>, wear: @escaping (SpaceAppearance) -> Void) {
        _appearance = appearance
        self.wear = wear
        _harmony = State(initialValue: Harmony(reading: appearance.wrappedValue.effectiveMeshPoints.map(\.color)))
    }

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("HarmonyPicker")
        #endif
        VStack(spacing: 12) {
            pad.padding(.horizontal, -Self.overhang)
            swatches
        }
        .onChange(of: appearance) {
            // a harmony's own colours compute back exactly; an undo's or Discard's may be another's
            if harmony.colours(lead: lead, count: count) != colours { harmony = Harmony(reading: colours) }
        }
    }

    // MARK: Pad

    /// the editor popover's corner is 20 pt (measured, macOS 26) and its content sits 16 pt in; the pad reaches to `inset`
    private static let inset: CGFloat = 6, overhang = 16 - inset, corner = Radius.inner(20, padding: inset)
    private static let side = GlassControl.width + 2 * overhang, lead: CGFloat = 36, follower: CGFloat = 22, slop: CGFloat = 3
    /// points from the centre where saturation would reach 0; a press never pales a colour below `palest`
    private static let fade = side / 2 * 1.05, palest = 0.1

    private var shown: SpaceAppearance { dragged ?? appearance }
    private var colours: [RGBA] { shown.effectiveMeshPoints.map(\.color) }

    private var ink: Color {
        let luma = colours.map { 0.2126 * $0.r + 0.7152 * $0.g + 0.0722 * $0.b }.reduce(0, +) / Double(max(colours.count, 1))
        return luma > 0.6 ? .black : .white
    }

    private func place(of colour: RGBA, centre: CGPoint) -> CGPoint {
        let hsb = colour.hsb
        let d = hsb.saturation < 0.01 ? 0 : (1 - max(hsb.saturation, Self.palest)) * Self.fade
        return CGPoint(x: centre.x + cos(hsb.hue * 2 * .pi) * d, y: centre.y + sin(hsb.hue * 2 * .pi) * d)
    }

    private var pad: some View {
        let centre = CGPoint(x: Self.side / 2, y: Self.side / 2)
        let places = colours.map { place(of: $0, centre: centre) }
        let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
        // the space's colours laid out by their knobs, so each knob sits on its own colour
        var fill = shown
        fill.meshPoints = zip(shown.effectiveMeshPoints, places).map { point, place in
            var point = point
            point.x = Double(place.x / Self.side)
            point.y = Double(place.y / Self.side)
            return point
        }
        return ZStack {
            FillLayer(appearance: fill)
            Canvas { context, size in
                var dots = Path()
                for x in stride(from: 4.0, to: size.width, by: 4) {
                    for y in stride(from: 4.0, to: size.height, by: 4) { dots.addEllipse(in: CGRect(x: x - 0.5, y: y - 0.5, width: 1, height: 1)) }
                }
                context.fill(dots, with: .color(ink.opacity(0.12)))
            }
            ForEach(Array(zip(colours, places).enumerated().reversed()), id: \.offset) { i, knob in
                let size = i == 0 ? Self.lead : Self.follower
                Circle().fill(knob.0.color)
                    .overlay(Circle().strokeBorder(.white, lineWidth: i == 0 ? 4 : 2.5))
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                    .frame(width: size, height: size)
                    .scaleEffect(grabbed == i ? 0.92 : hovered || grabbed != nil ? 1.1 : 1)
                    .animation(Motion.quick, value: grabbed == i)
                    .animation(Motion.quick, value: hovered || grabbed != nil)
                    .position(knob.1)
                    .onHover { hovered = $0 }
                    .pointerStyle(grabbed == i ? .grabActive : .grabIdle)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.15)))
        .contentShape(shape)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let start = value.startLocation
                    if grabbed == nil {
                        let under = places.indices.reversed().first {
                            hypot(places[$0].x - start.x, places[$0].y - start.y) <= ($0 == 0 ? Self.lead : Self.follower) / 2
                        }
                        grabbed = under ?? 0
                        held = under != nil
                    }
                    DragCursor.hold()
                    if held, hypot(value.location.x - start.x, value.location.y - start.y) < Self.slop { return }
                    held = false
                    let dx = value.location.x - centre.x, dy = value.location.y - centre.y
                    let hue = Double(atan2(dy, dx)) / (2 * .pi) - harmony.turns(count)[grabbed ?? 0] / 360
                    let first = lead.hsb
                    let brightness = first.saturation < 0.01 ? max(first.brightness, 0.2) : first.brightness
                    drag(lead: RGBA(hue: wrapped(hue), saturation: max(Self.palest, min(1, 1 - hypot(dx, dy) / Self.fade)), brightness: brightness))
                }
                .onEnded { _ in
                    if let dragged { appearance = dragged }
                    dragged = nil
                    grabbed = nil
                })
        .accessibilityElement()
        .accessibilityLabel("Lead colour")
        .accessibilityValue("hue \(Int((lead.hsb.hue * 360).rounded())) degrees")
        .accessibilityAdjustableAction { direction in
            let hsb = lead.hsb
            set(lead: RGBA(hue: wrapped(hsb.hue + (direction == .increment ? 1.0 : -1.0) / 24), saturation: hsb.saturation, brightness: hsb.brightness))
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 16) {
                padButton("minus", "Remove a colour", count > Harmony.counts.lowerBound) { recount(count - 1) }
                padButton("plus", "Add a colour", count < Harmony.counts.upperBound && lead.hsb.saturation >= 0.01) { recount(count + 1) }
            }
            .padding(.bottom, 12)
        }
    }

    private func padButton(_ symbol: String, _ label: String, _ enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(width: 24, height: 24).contentShape(.rect)
        }
        .buttonStyle(PadInk(ink: ink))
        .disabled(!enabled)
        .accessibilityLabel(label)
        .tooltip(label)
    }

    // MARK: Swatches

    private var swatches: some View {
        let shelf = Harmony.padShelves[page]
        return HStack(spacing: 0) {
            turnPage(to: page - 1, "chevron.left", "Previous colours")
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                ForEach(Array(shelf.sets.enumerated()), id: \.offset) { i, swatch in
                    let worn = swatch.count > 1 ? swatch : shelf.harmony.colours(lead: swatch[0], count: count)
                    Button {
                        harmony = shelf.harmony
                        appearance.meshPoints = appearance.harmonised(worn)
                    } label: {
                        Circle()
                            .fill(LinearGradient(colors: swatch.map(\.color), startPoint: .topLeading, endPoint: .bottomTrailing))
                            .overlay(Circle().strokeBorder(.primary.opacity(0.15)))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(SwatchPress())
                    .accessibilityValue(swatch.map { NSColor($0.color).accessibilityName }.joined(separator: ", "))
                    .accessibilityAddTraits(worn == colours ? .isSelected : [])
                    .tooltip("\(shelf.name) \(i + 1)")
                }
            }
            Spacer(minLength: 0)
            turnPage(to: page + 1, "chevron.right", "Next colours")
        }
    }

    private func turnPage(to target: Int, _ symbol: String, _ label: String) -> some View {
        Button { page = target } label: { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .disabled(!Harmony.padShelves.indices.contains(target))
            .accessibilityLabel(label)
            .tooltip(label)
    }

    // MARK: Writes

    private var lead: RGBA { colours[0] }
    private var count: Int { colours.count }

    private func recount(_ next: Int) { appearance.meshPoints = appearance.harmonised(harmony.colours(lead: lead, count: next)) }

    private func set(lead: RGBA) { appearance.meshPoints = appearance.harmonised(harmony.colours(lead: lead, count: count)) }

    private func drag(lead: RGBA) {
        var next = shown
        next.meshPoints = next.harmonised(harmony.colours(lead: lead, count: count))
        if dragged == nil { appearance = next }
        dragged = next
        wear(next)
    }
}

/// a pad glyph in the pad's ink, brighter under the pointer
private struct PadInk: ButtonStyle {
    let ink: Color
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(ink.opacity(enabled ? hovered ? 0.85 : 0.55 : 0.18))
            .animation(Motion.quick, value: hovered)
            .onHover { hovered = $0 }
    }
}

/// a swatch grows under the pointer and dips as it is pressed
private struct SwatchPress: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : hovered ? 1.08 : 1)
            .animation(Motion.quick, value: hovered)
            .animation(Motion.quick, value: configuration.isPressed)
            .onHover { hovered = $0 }
    }
}

/// a hue in 0..<1
private func wrapped(_ hue: Double) -> Double {
    (hue.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)
}

/// followers at the lead's saturation and brightness, turned from its hue
private enum Harmony: CaseIterable {
    case complementary, analogous

    static let counts = 2...5

    /// seven hues round the wheel at one saturation and brightness a page, then greys
    static let shelves: [(name: String, colours: [RGBA])] =
        [("Bright", 0.75, 0.9), ("Soft", 0.35, 0.95), ("Muted", 0.3, 0.6), ("Deep", 0.8, 0.45)].map { name, s, b in
            (name: name, colours: (0..<7).map { RGBA(hue: Double($0) / 7, saturation: s, brightness: b) })
        } + [(name: "Grey", colours: (0..<7).map { RGBA(hue: 0, saturation: 0, brightness: 0.95 - 0.8 * Double($0) / 6) })]

    /// the pad's pages: each sets its harmony; a set of three paints its swatch as a gradient
    static let padShelves: [(name: String, harmony: Harmony, sets: [[RGBA]])] = {
        let one = shelves.map { (name: $0.name, harmony: Harmony.complementary, sets: $0.colours.map { [$0] }) }
        let sets = (name: "Bright sets", harmony: Harmony.analogous, sets: shelves[0].colours.map { analogous.colours(lead: $0, count: 3) })
        return [one[0], sets] + one.dropFirst()
    }()

    /// the nearer of the two to the second colour's turn
    init(reading colours: [RGBA]) {
        guard colours.count > 1 else {
            self = .complementary
            return
        }
        let turn = abs(colours[1].hsb.hue - colours[0].hsb.hue)
        self = min(turn, 1 - turn) < 0.25 ? .analogous : .complementary
    }

    /// each colour's turn from the lead in degrees: complementary + 180° or spread over + 150…210°,
    /// analogous + 40°, − 40°, then ± 80°
    func turns(_ count: Int) -> [Double] {
        (0..<count).map { k in
            k == 0 ? 0
                : self == .analogous ? Double((k + 1) / 2) * (k % 2 == 1 ? 40 : -40)
                : count == 2 ? 180 : 150 + 60 * Double(k - 1) / Double(count - 2)
        }
    }

    func colours(lead: RGBA, count: Int) -> [RGBA] {
        let hsb = lead.hsb
        return [lead] + turns(count).dropFirst().map {
            RGBA(hue: wrapped(hsb.hue + $0 / 360), saturation: hsb.saturation, brightness: hsb.brightness)
        }
    }
}

private extension SpaceAppearance {
    /// the mesh recoloured: points keep their places, new ones take the default spread
    func harmonised(_ colours: [RGBA]) -> [MeshPoint] {
        var spread = SpaceAppearance()
        spread.colors = colours
        let current = effectiveMeshPoints
        return zip(colours, spread.effectiveMeshPoints).enumerated().map { i, pair in
            var point = i < current.count ? current[i] : pair.1
            point.color = pair.0
            return point
        }
    }
}

private extension RGBA {
    /// hue and saturation 0…1, in sRGB
    var hsb: (hue: Double, saturation: Double, brightness: Double) {
        let ns = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        func unit(_ v: CGFloat) -> Double { min(max(Double(v), 0), 1) }
        return (unit(ns.hueComponent), unit(ns.saturationComponent), unit(ns.brightnessComponent))
    }

    init(hue: Double, saturation: Double, brightness: Double) {
        let ns = NSColor(colorSpace: .sRGB, hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
        self.init(ns.redComponent, ns.greenComponent, ns.blueComponent)
    }
}
