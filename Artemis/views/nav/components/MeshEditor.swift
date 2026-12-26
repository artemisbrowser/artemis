// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// a mesh-gradient canvas: click to drop a colour, drag one to move it, click it to
/// select, again to recolour, ⌫ to remove. edits reach `appearance` live; the
/// SpaceEditor decides when they reach the window
struct MeshEditor: View {
    @Binding var appearance: SpaceAppearance
    let canvasHeight: CGFloat

    @State private var draft: [MeshPoint] = []
    @State private var sharpness: Double = 4
    @State private var selectedID: MeshPoint.ID?
    @State private var pickerID: MeshPoint.ID?
    @State private var dragOrigin: CGPoint?
    @State private var didDrag = false
    @State private var keyMonitor: Any?

    private let space = "meshCanvas"

    var body: some View {
        VStack(spacing: 10) {
            canvas
            HStack(spacing: 10) {
                Text("Sharpness")
                Slider(value: $sharpness, in: 1...10).accessibilityLabel("Sharpness")
                InfoButton("Click to add a colour. Click one twice to change it. Press ⌫ to remove it.")
            }
        }
        .onAppear { loadDraft(); startKeyMonitor() }
        .onDisappear { stopKeyMonitor() }
        // a preset pick (or any external change) replaces the points — resync
        .onChange(of: appearance.meshPoints) { _, _ in loadDraft() }
        .onChange(of: draft) { commit() }
        .onChange(of: sharpness) { commit() }
    }

    // MARK: Canvas

    private var canvas: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                MeshGradientView(points: draft, sharpness: sharpness)

                ForEach(draft) { point in
                    ring(for: point, in: size)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture(coordinateSpace: .named(space))
                    .onEnded { addPoint(at: $0.location, in: size) }
            )
            .coordinateSpace(name: space)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Gradient colours")
            .accessibilityAction(named: "Add Colour") {
                addPoint(at: CGPoint(x: size.width / 2, y: size.height / 2), in: size)
            }
        }
        .frame(height: canvasHeight)
        .clipShape(RoundedRectangle(cornerRadius: Radius.field, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                .strokeBorder(.primary.opacity(0.1)))
    }

    /// a draggable knob wearing its colour; the selected one grows
    private func ring(for point: MeshPoint, in size: CGSize) -> some View {
        let isSelected = point.id == selectedID
        return ColorPickerPanel.knob(point.color.color)
            .accessibilityElement()
            .accessibilityLabel("Colour \((draft.firstIndex { $0.id == point.id } ?? 0) + 1) of \(draft.count)")
            .accessibilityValue(
                "\(NSColor(point.color.color).accessibilityName), \(Int((point.x * 100).rounded())) percent across, "
                    + "\(Int((point.y * 100).rounded())) percent down")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                selectedID = point.id
                pickerID = point.id
            }
            .accessibilityActions {
                ForEach(Self.nudges, id: \.name) { nudge in
                    Button(nudge.name) {
                        move(point, to: CGPoint(x: (point.x + nudge.x) * size.width, y: (point.y + nudge.y) * size.height), in: size)
                    }
                }
                if draft.count > 1 {
                    Button("Delete") {
                        selectedID = point.id
                        _ = deleteSelected()
                    }
                }
            }
            .scaleEffect(isSelected ? 1.3 : 1)
            .position(x: point.x * size.width, y: point.y * size.height)
            .animation(Motion.pop, value: isSelected)
            // moves by translation from the grab point, so a plain tap never
            // nudges the blob
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
                    .onChanged { value in
                        if value.translation != .zero { DragCursor.hold() }
                        if dragOrigin == nil {
                            dragOrigin = CGPoint(x: point.x * size.width, y: point.y * size.height)
                            didDrag = false
                            endTextEditing()
                        }
                        if abs(value.translation.width) > 2 || abs(value.translation.height) > 2 {
                            didDrag = true
                            selectedID = point.id
                        }
                        if didDrag, let base = dragOrigin {
                            move(point, to: CGPoint(x: base.x + value.translation.width,
                                                    y: base.y + value.translation.height), in: size)
                        }
                    }
                    .onEnded { _ in
                        defer { dragOrigin = nil }
                        guard !didDrag else { return }
                        // a tap selects; a tap on the selected blob opens its picker
                        if selectedID == point.id { pickerID = point.id }
                        else { selectedID = point.id }
                    }
            )
            .popover(
                isPresented: Binding(
                    get: { pickerID == point.id },
                    set: { if !$0 { pickerID = nil } }),
                arrowEdge: .trailing
            ) {
                if let binding = colorBinding(for: point.id) {
                    ColorPickerPanel(color: binding)
                }
            }
    }

    /// VoiceOver's moves, a tenth of the canvas each
    private static let nudges: [(name: String, x: Double, y: Double)] = [
        ("Move Left", -0.1, 0), ("Move Right", 0.1, 0), ("Move Up", 0, -0.1), ("Move Down", 0, 0.1),
    ]

    // MARK: Draft ↔ appearance

    private func loadDraft() {
        draft = appearance.effectiveMeshPoints
        sharpness = appearance.meshSharpness
    }

    private func commit() {
        appearance.meshPoints = draft
        appearance.meshSharpness = sharpness
    }

    // MARK: Mutations (draft only)

    private func addPoint(at location: CGPoint, in size: CGSize) {
        let point = MeshPoint(
            x: clamp(location.x / size.width),
            y: clamp(location.y / size.height),
            color: RGBA(1, 1, 1))
        draft.append(point)
        selectedID = point.id
        endTextEditing()
    }

    private func move(_ point: MeshPoint, to location: CGPoint, in size: CGSize) {
        guard let i = draft.firstIndex(where: { $0.id == point.id }) else { return }
        draft[i].x = clamp(location.x / size.width)
        draft[i].y = clamp(location.y / size.height)
    }

    private func deleteSelected() -> Bool {
        // an empty draft reads back as the default mesh, so the last blob stays
        guard let id = selectedID, draft.count > 1, let i = draft.firstIndex(where: { $0.id == id })
        else { return false }
        draft.remove(at: i)
        selectedID = nil
        return true
    }

    // MARK: Key monitor

    /// a local monitor, since `.onKeyPress` misses a canvas inside a popover (it
    /// never holds focus). stands aside while a picker is open or text is edited
    private func startKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 51 || event.keyCode == 117,  // delete / forward-delete
                  pickerID == nil, !isEditingText(),
                  deleteSelected()
            else { return event }
            return nil
        }
    }

    private func stopKeyMonitor() {
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
    }

    private func isEditingText() -> Bool {
        NSApp.keyWindow?.firstResponder is NSText
    }

    /// a blob gesture never takes focus, so the name field would keep ⌫
    private func endTextEditing() {
        if isEditingText() { NSApp.keyWindow?.makeFirstResponder(nil) }
    }

    // MARK: Selection plumbing

    private func colorBinding(for id: MeshPoint.ID) -> Binding<Color>? {
        guard let start = draft.first(where: { $0.id == id })?.color.color else { return nil }
        // looked up by id on each access: the points can be replaced under an open picker
        return Binding(
            get: { draft.first { $0.id == id }?.color.color ?? start },
            set: { color in
                if let i = draft.firstIndex(where: { $0.id == id }) { draft[i].color = RGBA(color) }
            })
    }

    private func clamp(_ v: CGFloat) -> Double { Double(min(max(v, 0), 1)) }
}
