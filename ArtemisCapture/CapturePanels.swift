// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import SwiftUI

private struct PanelSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let shown: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 74, alignment: .leading)
            Slider(value: $value, in: range)
                .controlSize(.small)
                .accessibilityLabel(title)
            Text(shown)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
        .font(.callout)
    }
}

/// a titled pick of one of a few, its title in line with a slider's
private struct PanelSegments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.callout).frame(width: 74, alignment: .leading)
            GlassSegments(title: title, selection: $selection, options: options, width: 250)
        }
    }
}

/// the quick picks, then any colour; `none` puts no colour at all before them
private struct InkRow: View {
    let title: String
    @Binding var ink: CaptureInk?
    var none = false

    private func pick(_ name: String, _ value: CaptureInk?) -> some View {
        let isOn = value == ink
        return Button { ink = value } label: {
            Circle().fill(value.map { Color(cgColor: $0.cgColor) } ?? .clear)
                .overlay { if value == nil { Image(systemName: "circle.slash").font(.subheadline) } }
                .overlay(Circle().strokeBorder(.primary.opacity(0.2)))
                .padding(3)
                .overlay(Circle().strokeBorder(.primary.opacity(isOn ? 0.9 : 0), lineWidth: 1.5))
                .frame(width: 22, height: 22)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .tooltip(name)
        .accessibilityLabel("\(title) \(name)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    var body: some View {
        let opacity = ink?.a ?? 1
        HStack(spacing: 4) {
            Text(title).font(.callout).frame(width: 60, alignment: .leading)
            if none { pick("None", nil) }
            ForEach(CaptureInk.picks, id: \.name) { pick($0.name, $0.ink.faded(opacity)) }
            Spacer(minLength: 4)
            Capture.host.design.colorSwatch(
                Binding { ink.map { Color(cgColor: $0.cgColor) } ?? .clear } set: { new in
                    guard let color = NSColor(new).usingColorSpace(.sRGB) else { return }
                    ink = CaptureInk(r: color.redComponent, g: color.greenComponent, b: color.blueComponent, a: opacity)
                })
        }
    }
}

/// the subject's colour, its fill where it has one, its opacity, and pinning the colour to the bar
struct CaptureInkPanel: View {
    @Bindable var editor: CaptureEditor

    var body: some View {
        let color = editor.style.color, isPinned = editor.isPinned(color), isShape = editor.subject == .shape
        VStack(alignment: .leading, spacing: 10) {
            InkRow(title: isShape ? "Outline" : "Colour", ink: Binding { color } set: { editor.style.color = $0 ?? color })
            if isShape, (editor.pickedMark?.kind ?? editor.kind) != .line { InkRow(title: "Fill", ink: $editor.style.fill, none: true) }
            PanelSlider(title: "Opacity", value: $editor.style.color.a, range: 0.1...1, shown: "\(Int((color.a * 100).rounded()))")
            Button(isPinned ? "Unpin from Bar" : "Pin to Bar", systemImage: isPinned ? "pin.slash" : "pin") { editor.togglePin(color) }
                .controlSize(.small)
                .disabled(!isPinned && editor.pins.count >= CaptureEditor.pinLimit)
        }
        .padding(14)
        .frame(width: 304, alignment: .leading)
    }
}

/// the subject's width or type size: three to pick from, or any
struct CaptureWeightPanel: View {
    @Bindable var editor: CaptureEditor

    var body: some View {
        let title = editor.subject == .text || editor.subject == .counter ? "Size" : "Width"
        VStack(alignment: .leading, spacing: 10) {
            GlassSegments(title: title, selection: $editor.style.weight, options: [(0.6, "Small"), (1.0, "Medium"), (2.0, "Large")], width: nil)
            PanelSlider(title: "Custom", value: $editor.style.weight, range: CaptureStyle.weights, shown: String(format: "%.1f", editor.style.weight))
        }
        .padding(14)
        .frame(width: 304, alignment: .leading)
    }
}

/// how strongly a blur or pixelate covers; with `applies` also how the selection is hidden, shown on it as it is set
struct CaptureCoverPanel: View {
    @Bindable var editor: CaptureEditor
    let applies: Bool

    private var kind: CaptureMark.Kind? { applies ? editor.way.kind : editor.pickedMark?.kind }
    private var strength: Double {
        applies
            ? editor.strength(of: editor.way.kind, sensitive: editor.selection.map(editor.isSensitive) ?? false)
            : editor.pickedMark?.style.weight ?? 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if applies {
                PanelSegments(title: "Hide With", selection: $editor.way, options: CaptureAction.allCases.filter(\.hidesText).map { ($0, $0.rawValue) })
            }
            PanelSlider(
                title: "Strength", value: Binding { strength } set: { (editor.blur, editor.pixel) = ($0, $0) },
                range: CaptureStyle.strengths, shown: String(format: "%.1f×", strength))
            .disabled(kind != .blur && kind != .pixelate)
            if applies {
                Toggle("Only Text", isOn: $editor.textOnly)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.callout)
            }
        }
        .padding(14)
        .frame(width: applies ? 360 : 304, alignment: .leading)
    }
}

/// how dark a spotlight leaves the rest
struct CaptureDimPanel: View {
    @Bindable var editor: CaptureEditor

    var body: some View {
        PanelSlider(title: "Dimness", value: $editor.style.dim, range: 0.2...0.9, shown: "\(Int((editor.style.dim * 100).rounded()))")
            .padding(14)
            .frame(width: 304, alignment: .leading)
    }
}

/// what the subject has beyond colour and width
struct CaptureToolPanel: View {
    @Bindable var editor: CaptureEditor

    var body: some View {
        let tool = editor.subject
        VStack(alignment: .leading, spacing: 10) {
            if tool == .measure {
                PanelSegments(title: "Units", selection: $editor.inPixels, options: [(false, "Points"), (true, "Pixels")])
                Text("Hold 1 or 2 to fit a ruler to what's under the pointer.").font(.caption).foregroundStyle(.secondary)
            }
            if tool == .spotlight {
                PanelSlider(title: "Corner Radius", value: $editor.style.corner, range: CaptureStyle.corners, shown: "\(Int(editor.style.corner.rounded()))")
            }
            if tool == .text {
                PanelSegments(title: "Font", selection: $editor.style.face, options: CaptureStyle.Face.allCases.map { ($0, $0.rawValue) })
            }
            if tool == .arrow {
                let heads = CaptureStyle.Head.allCases.map { ($0, $0.rawValue) }
                PanelSegments(title: "Start", selection: $editor.style.tail, options: heads)
                PanelSegments(title: "End", selection: $editor.style.head, options: heads)
                PanelSegments(title: "Line", selection: $editor.style.dash, options: CaptureStyle.Dash.allCases.map { ($0, $0.rawValue) })
                PanelSlider(title: "Roundness", value: $editor.style.bend, range: CaptureStyle.bends, shown: "\(Int((min(editor.style.bend, 1) * 100).rounded()))")
            }
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
    }
}

/// a look's backdrop, padding, corners, shadow, brightness and contrast; `set` takes the next look and its undo tag
private struct CaptureLookControls: View {
    let look: CaptureLook
    let set: (CaptureLook, String?) -> Void

    /// what a backdrop or shadow brings when there is no padding to show it in
    private static let firstPadding = 32.0

    private func slider(_ title: String, _ path: WritableKeyPath<CaptureLook, Double>, _ range: ClosedRange<Double>, percent: Bool = false) -> some View {
        let value = look[keyPath: path]
        return PanelSlider(
            title: title,
            value: Binding { value } set: { new in
                var next = look
                next[keyPath: path] = new
                if path == \.shadow, new > 0, next.padding == 0 { next.padding = Self.firstPadding }
                if path == \.padding, new > 0, next.backdrop == .none, look.padding == 0 { next.backdrop = .sky }
                set(next, title)
            }, range: range, shown: percent ? "\(Int((value * 100).rounded()))" : "\(Int(value.rounded()))")
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(CaptureLook.Backdrop.allCases) { backdrop in
                Button {
                    var next = look
                    (next.backdrop, next.solid) = (backdrop, nil)
                    if backdrop != .none, next.padding == 0 { next.padding = Self.firstPadding }
                    set(next, nil)
                } label: {
                    Circle()
                        .fill(LinearGradient(
                            colors: (backdrop.colors ?? [[0.5, 0.5, 0.5], [0.5, 0.5, 0.5]]).map { Color(red: $0[0], green: $0[1], blue: $0[2]) },
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                        .opacity(backdrop == .none ? 0.25 : 1)
                        .overlay { if backdrop == .none { Image(systemName: "slash.circle").font(.caption) } }
                        .frame(width: 22, height: 22)
                        .padding(3)
                        .overlay(Circle().strokeBorder(.primary.opacity(look.backdrop == backdrop && look.solid == nil ? 0.9 : 0), lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .tooltip(backdrop == .none ? "No Background" : backdrop.rawValue)
                .accessibilityLabel("\(backdrop.rawValue) Background")
                .accessibilityAddTraits(look.backdrop == backdrop && look.solid == nil ? .isSelected : [])
            }
            Capture.host.design.colorSwatch(
                Binding {
                    look.solid.map { Color(red: $0[0], green: $0[1], blue: $0[2]) } ?? .white
                } set: { new in
                    guard let color = NSColor(new).usingColorSpace(.sRGB) else { return }
                    var next = look
                    next.solid = [color.redComponent, color.greenComponent, color.blueComponent]
                    if next.padding == 0 { next.padding = Self.firstPadding }
                    set(next, "Backdrop Colour")
                })
        }
        slider("Padding", \.padding, 0...120)
        slider("Corners", \.corner, 0...40)
        slider("Shadow", \.shadow, 0...1, percent: true)
        slider("Brightness", \.brightness, -1...1, percent: true)
        slider("Contrast", \.contrast, -1...1, percent: true)
    }
}

/// how the capture is dressed
struct CaptureLookPanel: View {
    let editor: CaptureEditor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CaptureLookControls(look: editor.document.look) { editor.document.setLook($0, merging: $1) }
            HStack {
                Spacer()
                Button("Reset") { editor.document.setLook(CaptureLook()) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(editor.document.look == CaptureLook())
            }
        }
        .padding(14)
        .frame(width: 290)
    }
}

/// an export's format, quality, scale and limits; `retina` offers the scale
private struct CaptureExportControls: View {
    @Binding var export: CaptureExport
    let retina: Bool

    private func limit(_ title: String, _ value: Binding<Int>, unit: String, by factor: Int = 1) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Spacer()
            TextField(
                "None",
                value: Binding<Int?> { value.wrappedValue > 0 ? value.wrappedValue / factor : nil } set: { value.wrappedValue = min(max(0, $0 ?? 0), Int.max / factor) * factor },
                format: .number.grouping(.never)
            )
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .multilineTextAlignment(.trailing)
            .frame(width: 70)
            .accessibilityLabel(title)
            Text(unit).foregroundStyle(.secondary).frame(width: 20, alignment: .leading)
        }
    }

    var body: some View {
        let formats = CaptureExport.Format.writable
        if formats.count > 5 {
            Picker("Format", selection: $export.format) { ForEach(formats) { Text($0.rawValue).tag($0) } }
        } else {
            GlassSegments(title: "Format", selection: $export.format, options: formats.map { ($0, $0.rawValue) }, width: nil)
        }
        if export.format.isLossy {
            PanelSlider(title: "Quality", value: $export.quality, range: 0.1...1, shown: "\(Int((export.quality * 100).rounded()))")
        }
        if retina {
            HStack {
                Text("Scale")
                Spacer()
                GlassSegments(title: "Scale", selection: $export.isHalved, options: [(false, "Retina"), (true, "1×")], width: nil)
            }
        }
        limit("Longest side", $export.maxSide, unit: "px")
        limit("File size", $export.maxBytes, unit: "KB", by: 1000)
    }
}

/// the format and limits a capture is saved, shared and dragged out with, and what they come to
struct CaptureExportPanel: View {
    @Bindable var editor: CaptureEditor
    @State private var result: CaptureExport.Result?

    private struct Asked: Equatable {
        let revision: Int
        let export: CaptureExport
    }

    @AppStorage(CaptureKeys.exportCompact) private var isCompact = false

    private var preview: some View {
        ZStack {
            if let image = result.flatMap({ NSImage(data: $0.data) }) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.primary.opacity(0.06))
        .clipShape(.rect(cornerRadius: Radius.field, style: .continuous))
        .accessibilityHidden(true)
    }

    private var actions: some View {
        HStack {
            Button("Share…") {
                editor.panel = nil
                editor.share()
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            Spacer()
            Button("Save…") { editor.save() }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func size(_ font: Font) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: result.map { "\($0.width) × \($0.height)" } ?? "…").font(font).monospacedDigit()
            Text(detail).foregroundStyle(.secondary).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Export Size")
        .accessibilityValue(result.map { "\($0.width) × \($0.height) · \(detail)" } ?? "")
    }

    var body: some View {
        Group {
            if isCompact {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        preview.frame(width: 72, height: 56)
                        size(.title3.weight(.semibold))
                    }
                    Divider()
                    CaptureExportControls(export: $editor.export, retina: editor.document.scale > 1)
                    Divider()
                    actions
                }
                .frame(width: 296)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    preview.frame(width: 240)
                        .overlay(alignment: .bottomTrailing) {
                            size(.callout.weight(.semibold))
                                .font(.caption)
                                .padding(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
                                .background(.regularMaterial, in: .rect(cornerRadius: Radius.field - 4, style: .continuous))
                                .padding(10)
                        }
                    VStack(alignment: .leading, spacing: 12) {
                        CaptureExportControls(export: $editor.export, retina: editor.document.scale > 1)
                        actions
                    }
                    .frame(width: 296)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .padding(16)
        .task(id: Asked(revision: editor.document.revision, export: editor.export)) {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let image = await editor.document.rendered() else { return }
            result = await editor.export.data(for: image, scale: editor.document.scale)
        }
    }

    private var detail: String {
        guard let result else { return editor.export.format.rawValue }
        let size = ByteCountFormatter.string(fromByteCount: Int64(result.data.count), countStyle: .file)
        let fitted = editor.export.format.isLossy && result.quality < editor.export.quality - 0.001
        return "\(size) · \(editor.export.format.rawValue)" + (fitted ? " at \(Int((result.quality * 100).rounded()))%" : "")
    }
}

/// what Scan found, each with its switch, and how it is covered
struct CaptureScanPanel: View {
    @Bindable var editor: CaptureEditor
    @AppStorage(CaptureEditor.warnsKey) private var warns = true
    /// the list's own height: a scroll view of no set height leaves the pop-out the size it opened at
    @State private var listed: CGFloat = 0
    /// categories shown as their heading alone
    @State private var folded = Set(CaptureSensitive.Kind.allCases.filter { !$0.isSecret })

    private func cover(_ title: String, _ hits: [CaptureSensitive.Hit], label: String) -> some View {
        Toggle(isOn: Binding { hits.allSatisfy(editor.isCovered) } set: { editor.setCovered(hits, $0) }) {
            Text(title).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .accessibilityLabel(label)
    }

    private func category(_ kind: CaptureSensitive.Kind, _ hits: [CaptureSensitive.Hit]) -> some View {
        DisclosureGroup(isExpanded: Binding { !folded.contains(kind) } set: { if $0 { folded.remove(kind) } else { folded.insert(kind) } }) {
            VStack(spacing: 2) {
                ForEach(hits) { hit in
                    HStack(spacing: 6) {
                        if kind == .face, let face = editor.document.base.cropping(to: hit.rect) {
                            Image(decorative: face, scale: 1).resizable().aspectRatio(contentMode: .fill).frame(width: 20, height: 20).clipShape(.circle)
                        }
                        cover(hit.text, [hit], label: "Cover \(hit.text)").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.top, 2)
            .padding(.leading, 6)
        } label: {
            cover("\(kind.heading) · \(hits.count)", hits, label: "Cover All \(kind.heading)")
        }
    }

    private var strength: Double { editor.strength(of: editor.pixelates ? .pixelate : .blur, sensitive: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassSegments(title: "Cover With", selection: $editor.pixelates, options: [(false, "Blur"), (true, "Pixelate")])
                .frame(maxWidth: .infinity)
            PanelSlider(
                title: "Strength", value: Binding { strength } set: { (editor.blur, editor.pixel) = ($0, $0) },
                range: CaptureStyle.strengths, shown: String(format: "%.1f×", strength))
            if editor.scan == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the capture…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 40)
            } else if editor.hits.isEmpty, editor.scan?.failure == nil {
                Text("Nothing sensitive found.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 40)
            } else {
                if editor.scan?.failure != nil {
                    HStack(spacing: 8) {
                        Text("Couldn't read all the text.").foregroundStyle(.secondary)
                        Button("Try Again") { editor.showScan() }
                    }
                    .frame(maxWidth: .infinity, minHeight: 40)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(CaptureSensitive.Kind.allCases.filter { kind in editor.hits.contains { $0.kind == kind } }, id: \.self) { kind in
                            category(kind, editor.hits.filter { $0.kind == kind })
                        }
                    }
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { listed = $0 }
                }
                .frame(height: min(listed, 320))
            }
            Divider()
            HStack(spacing: 6) {
                Toggle("Warn before copying, saving, sharing or dragging", isOn: $warns)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                Capture.host.design.infoButton("The capture is read on this Mac and nothing is sent anywhere. Emails, phone numbers, cards, IBANs, keys, addresses and passwords are covered for you. Names, web addresses, file names, faces and codes are listed for you to cover.")
            }
        }
        .font(.callout)
        .padding(12)
        .frame(width: 320)
    }
}

/// one saved preset's name and every step it takes, written back as it is edited
struct CapturePresetForm: View {
    let id: CapturePreset.ID
    @AppStorage(CapturePreset.key) private var stored: Data?
    @State private var name = ""

    var body: some View {
        if let preset = CapturePreset.decoded(stored).first(where: { $0.id == id }) {
            let edited = Binding { preset } set: { new in
                var presets = CapturePreset.all
                guard let index = presets.firstIndex(where: { $0.id == id }) else { return }
                presets[index] = new
                CapturePreset.all = presets
            }
            VStack(alignment: .leading, spacing: 10) {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Preset Name")
                    .onAppear { name = preset.name }
                    .onChange(of: name) {
                        let title = name.trimmingCharacters(in: .whitespaces)
                        if !title.isEmpty { edited.wrappedValue.name = title }
                    }
                CaptureLookControls(look: preset.look) { look, _ in edited.wrappedValue.look = look }
                Divider()
                CaptureExportControls(export: edited.export, retina: true)
                Divider()
                Toggle("Cover sensitive text", isOn: edited.redacts)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .accessibilityLabel("Cover sensitive text")
            }
            .font(.callout)
        }
    }
}

/// every saved preset: one tap applies it, and each can be made the default, edited or deleted
struct CapturePresetsPanel: View {
    let editor: CaptureEditor
    @AppStorage(CapturePreset.key) private var stored: Data?
    @AppStorage(CapturePreset.standingKey) private var standing = ""
    @State private var name = ""
    @State private var editing: CapturePreset.ID?
    @State private var deleting: CapturePreset?

    private func action(_ symbol: String, _ title: String, tint: Color = .secondary, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tooltip(title)
    }

    var body: some View {
        let presets = CapturePreset.decoded(stored)
        VStack(alignment: .leading, spacing: 4) {
            if let id = editing, let preset = presets.first(where: { $0.id == id }) {
                HStack {
                    Button { editing = nil } label: { Label("Presets", systemImage: "chevron.left") }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    Spacer()
                    Button("Use Current") {
                        var next = editor.preset(named: preset.name)
                        next.id = id
                        CapturePreset.all = presets.map { $0.id == id ? next : $0 }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .tooltip("Take the Look, Export Settings and Covering of This Capture")
                    .accessibilityLabel("Use Current")
                }
                .padding(.bottom, 6)
                CapturePresetForm(id: id)
            } else {
                ForEach(presets) { preset in
                    let isStanding = standing == preset.id.uuidString
                    HStack(spacing: 4) {
                        Button { Task { await editor.apply(preset) } } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(preset.name)
                                Text(preset.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Apply \(preset.name)")
                        action(
                            isStanding ? "star.fill" : "star", "Use \(preset.name) on Every Capture", tint: isStanding ? .yellow : .secondary
                        ) { standing = isStanding ? "" : preset.id.uuidString }
                        .accessibilityAddTraits(isStanding ? .isSelected : [])
                        action("pencil", "Edit \(preset.name)") { editing = preset.id }
                        action("trash", "Delete \(preset.name)") { deleting = preset }
                    }
                }
                if !presets.isEmpty { Divider().padding(.vertical, 4) }
                HStack(spacing: 6) {
                    TextField("New preset from current", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit(keep)
                    Button("Save", action: keep)
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    Capture.host.design.infoButton("A preset keeps the look, the export settings and whether sensitive text is covered. The starred one is applied to every capture as it is taken.")
                }
            }
        }
        .font(.callout)
        .padding(12)
        .frame(width: 320)
        .confirmationDialog(
            "Delete \(deleting?.name ?? "")?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible,
            presenting: deleting
        ) { doomed in
            Button("Delete", role: .destructive) { CapturePreset.all = presets.filter { $0.id != doomed.id } }
        }
    }

    private func keep() {
        let title = name.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        CapturePreset.all += [editor.preset(named: title)]
        name = ""
    }
}

/// the saved presets as Settings rows, each with its editor, and a row that adds one
struct CapturePresetRows: View {
    @AppStorage(CapturePreset.key) private var stored: Data?
    @State private var editing: CapturePreset?
    @State private var deleting: CapturePreset?

    var body: some View {
        let presets = CapturePreset.decoded(stored)
        Capture.host.design.settingsRow(
            "Presets", info: "Each preset dresses, sizes and covers a capture in one step. Apply one from the capture editor, or to every capture as it is taken.",
            setting: "capturesPresets",
            control: AnyView(
                Button("New Preset") {
                    let fresh = CapturePreset(name: "New Preset")
                    CapturePreset.all += [fresh]
                    editing = fresh
                }
                .controlSize(.small)))
        .sheet(item: $editing) { preset in
            VStack(alignment: .trailing, spacing: 14) {
                CapturePresetForm(id: preset.id)
                Button("Done") { editing = nil }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
            .frame(width: 330)
        }
        .confirmationDialog(
            "Delete \(deleting?.name ?? "")?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible,
            presenting: deleting
        ) { doomed in
            Button("Delete", role: .destructive) { CapturePreset.all = presets.filter { $0.id != doomed.id } }
        }
        ForEach(presets) { preset in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(preset.name)
                    Text(preset.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                Button("Edit") { editing = preset }
                    .controlSize(.small)
                    .accessibilityLabel("Edit \(preset.name)")
                Button(role: .destructive) { deleting = preset } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .tooltip("Delete \(preset.name)")
            }
        }
    }
}
