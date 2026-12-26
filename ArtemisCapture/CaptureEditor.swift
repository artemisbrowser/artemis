// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum CaptureTool: String, CaseIterable, Identifiable {
    case select = "Select", arrow = "Arrow", shape = "Shape", highlight = "Highlight", pen = "Pen", text = "Text"
    case counter = "Counter", spotlight = "Spotlight", measure = "Measure", picker = "Colour Picker"

    var id: Self { self }

    /// the key that picks it, alone
    var key: Character {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .shape: "r"
        case .highlight: "h"
        case .pen: "p"
        case .text: "t"
        case .counter: "n"
        case .spotlight: "s"
        case .measure: "m"
        case .picker: "i"
        }
    }

    /// a shape's is its form's
    var symbol: String {
        switch self {
        case .select: "rectangle.dashed"
        case .arrow: "arrow.up.right"
        case .shape: "square.on.circle"
        case .highlight: "highlighter"
        case .pen: "scribble"
        case .text: "textformat"
        case .counter: "1.circle"
        case .spotlight: "flashlight.on.fill"
        case .measure: "ruler"
        case .picker: "eyedropper"
        }
    }

    /// the mark a drag with it leaves; nil for a shape, whose form says, and for tools that leave none
    var kind: CaptureMark.Kind? {
        switch self {
        case .arrow: .arrow
        case .highlight: .highlight
        case .pen: .pen([])
        case .spotlight: .spotlight
        case .measure: .measure
        case .select, .shape, .text, .counter, .picker: nil
        }
    }

    /// the tool that leaves marks of `kind`; nil for a patch, which has no style
    init?(_ kind: CaptureMark.Kind) {
        switch kind {
        case .arrow: self = .arrow
        case .line, .box, .oval: self = .shape
        case .highlight, .marker: self = .highlight
        case .pen: self = .pen
        case .text: self = .text
        case .counter: self = .counter
        case .spotlight: self = .spotlight
        case .measure: self = .measure
        case .blur, .pixelate, .solid, .erase: return nil
        }
    }

    /// what its marks look like until told otherwise
    var style: CaptureStyle { self == .highlight ? CaptureStyle(color: .yellow.faded(0.45)) : CaptureStyle() }

    var hasOptions: Bool { self != .select && self != .picker }
}

/// the shape a drag with Select marks out
enum CaptureSelect: String, CaseIterable, Identifiable {
    case rectangle = "Rectangle", ellipse = "Ellipse", lasso = "Lasso"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .rectangle: "rectangle.dashed"
        case .ellipse: "circle.dashed"
        case .lasso: "lasso"
        }
    }

    /// an ellipse as an outline: the circle inside the unit square
    static let ring: [CGPoint] = (0..<180).map { CGPoint(x: 0.5 + 0.5 * cos(Double($0) * .pi / 90), y: 0.5 + 0.5 * sin(Double($0) * .pi / 90)) }
}

/// what the Shape tool draws
enum CaptureShape: String, CaseIterable, Identifiable {
    case rectangle = "Rectangle", ellipse = "Ellipse", line = "Line"

    var id: Self { self }

    /// picks the Shape tool with this form
    var key: Character {
        switch self {
        case .rectangle: "r"
        case .ellipse: "o"
        case .line: "l"
        }
    }

    var symbol: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        }
    }

    var kind: CaptureMark.Kind {
        switch self {
        case .rectangle: .box
        case .ellipse: .oval
        case .line: .line
        }
    }
}

/// what a selection's bar does to the selection, each by its own key
enum CaptureAction: String, CaseIterable, Identifiable {
    case blur = "Blur", pixelate = "Pixelate", solid = "Solid", erase = "Erase", highlight = "Highlight", spotlight = "Spotlight"

    var id: Self { self }

    var key: Character {
        switch self {
        case .blur: "b"
        case .pixelate: "x"
        case .solid: "k"
        case .erase: "e"
        case .highlight: "h"
        case .spotlight: "s"
        }
    }

    var symbol: String {
        switch self {
        case .blur: "drop"
        case .pixelate: "square.grid.3x3.fill"
        case .solid: "rectangle.fill"
        case .erase: "eraser"
        case .highlight: "highlighter"
        case .spotlight: "flashlight.on.fill"
        }
    }

    var kind: CaptureMark.Kind {
        switch self {
        case .blur: .blur
        case .pixelate: .pixelate
        case .solid: .solid
        case .erase: .erase
        case .highlight: .highlight
        case .spotlight: .spotlight
        }
    }

    /// hides what is under it: one of the Erase button's ways, which can cover only the text in the selection
    var hidesText: Bool { self != .highlight && self != .spotlight }
}

/// a capture open in its own window for marking up, copying, saving and sharing
@MainActor @Observable
final class CaptureEditor: NSObject, NSWindowDelegate {
    /// open editors; a window keeps its editor alive until it closes
    private(set) static var open: [CaptureEditor] = []
    static let exportKey = "captureExport"
    static let shapeKey = "captureShape"
    static let markerKey = "captureHighlightMarker"
    static let selectsKey = "captureSelectShape"
    static let asksToDeleteKey = CaptureKeys.asksToDelete
    static let blurKey = "captureBlurStrength"
    static let pixelKey = "capturePixelSize"
    static let textOnlyKey = "captureCoversTextOnly"
    static let wayKey = "captureCoverWay"
    static let pixelsKey = "captureMeasuresPixels"
    static let stylesKey = "captureStyles"
    static let pinsKey = "capturePinnedInks"
    static let pinLimit = 5
    static let sizeKey = "captureEditorSize"

    static let pixelatesKey = "captureRedactionPixelates"
    static let warnsKey = CaptureKeys.warns
    static let rulerZoomsKey = CaptureKeys.rulerZooms
    static var warns: Bool { UserDefaults.standard.object(forKey: warnsKey) as? Bool ?? true }

    enum Panel { case look, export, presets, scan, options, color, weight, dim, cover }

    let document: CaptureDocument
    /// where the capture lives; marks are flattened into it by `flush`
    private(set) var file: URL
    private let source: URL?
    /// a private page's capture: `file` only names it, and nothing is written there
    let isTemporary: Bool
    /// a macOS screenshot is never written over: its first flush moves `file` into Artemis's folder
    private var isForeign: Bool
    private var flushing: Task<(any Error)?, Never>?
    /// opened from the Library: closing keeps `file` and asks nothing
    private let isFromLibrary: Bool
    let window: NSWindow
    private var flushed: Int
    /// a close was held back because the marks couldn't be written
    @ObservationIgnored private var saidUnsaved = false
    @ObservationIgnored fileprivate weak var shareAnchor: NSView?
    @ObservationIgnored private(set) lazy var canvas = CaptureCanvas(editor: self)
    /// where each bar and pill over the canvas sits, from the window's top left
    @ObservationIgnored var bars: [UUID: CGRect] = [:]

    var tool = CaptureTool.select {
        didSet { if tool != .select { (selection, picked) = (nil, nil) } }
    }
    /// what the Shape tool draws; kept for the next capture
    var shape = UserDefaults.standard.string(forKey: CaptureEditor.shapeKey).flatMap(CaptureShape.init) ?? .rectangle {
        didSet { UserDefaults.standard.set(shape.rawValue, forKey: Self.shapeKey) }
    }
    /// the mark a drag with the tool in hand leaves
    var kind: CaptureMark.Kind? { tool == .shape ? shape.kind : tool == .highlight && marker ? .marker([]) : tool.kind }
    /// Highlight strokes like a pen, not over a box; kept for the next capture
    var marker = UserDefaults.standard.bool(forKey: CaptureEditor.markerKey) {
        didSet { UserDefaults.standard.set(marker, forKey: Self.markerKey) }
    }
    /// whether the subject's highlight is a stroke, which has a width
    var strokes: Bool {
        guard let pickedMark else { return marker }
        if case .marker = pickedMark.kind { return true }
        return false
    }
    /// Blur and Pixelate cover the selection's text lines, not all of it; kept for the next capture
    var textOnly = UserDefaults.standard.bool(forKey: CaptureEditor.textOnlyKey) {
        didSet {
            UserDefaults.standard.set(textOnly, forKey: Self.textOnlyKey)
            recover()
        }
    }
    /// how the Erase panel hides the selection; kept for the next capture
    var way = UserDefaults.standard.string(forKey: CaptureEditor.wayKey).flatMap(CaptureAction.init) ?? .blur {
        didSet {
            UserDefaults.standard.set(way.rawValue, forKey: Self.wayKey)
            recover()
        }
    }
    /// the marks the open Erase panel has over the selection, and the undo step its changes share
    private var laid: (ids: Set<CaptureMark.ID>, step: String)?
    /// each tool's style by its name; kept for the next capture
    private var styles = UserDefaults.standard.data(forKey: CaptureEditor.stylesKey).flatMap { try? JSONDecoder().decode([String: CaptureStyle].self, from: $0) } ?? [:] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(styles), forKey: Self.stylesKey) }
    }
    /// opaque colours kept on the options bar, for every tool
    private(set) var pins = UserDefaults.standard.data(forKey: CaptureEditor.pinsKey).flatMap { try? JSONDecoder().decode([CaptureInk].self, from: $0) } ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(pins), forKey: Self.pinsKey) }
    }

    func isPinned(_ ink: CaptureInk) -> Bool { pins.contains(ink.faded(1)) }

    /// pins `ink`, or unpins it; no more than `pinLimit` are kept
    func togglePin(_ ink: CaptureInk) {
        if let index = pins.firstIndex(of: ink.faded(1)) { pins.remove(at: index) } else if pins.count < Self.pinLimit { pins.append(ink.faded(1)) }
    }

    /// whose options show: the picked mark's tool, else the one in hand
    var subject: CaptureTool { pickedMark.flatMap { CaptureTool($0.kind) } ?? tool }
    var pickedMark: CaptureMark? { picked.flatMap { id in document.marks.first { $0.id == id } } }
    /// the picked mark's style, else the tool in hand's; setting it restyles the mark and the tool that draws its like
    var style: CaptureStyle {
        get { pickedMark?.style ?? style(of: tool) }
        set {
            guard subject.hasOptions else { return }
            styles[subject.rawValue] = newValue
            guard var mark = pickedMark else { return }
            mark.style = newValue
            document.replace(mark, merging: "style")
        }
    }

    func style(of tool: CaptureTool) -> CaptureStyle { styles[tool.rawValue] ?? tool.style }
    /// the dragged-out box, in base pixels
    var selection: CGRect? {
        didSet {
            if selection == nil, !outline.isEmpty { outline = [] }
            if selection == nil, laid != nil {
                laid = nil
                if panel == .cover { panel = nil }
            } else if selection != oldValue {
                recover()
            }
        }
    }
    /// the selection's shape within its box, each point 0…1 across and down it; empty is all of the box
    var outline: [CGPoint] = []
    /// how coarse a new blur and a new pixelate are, 1 the usual; setting one recuts the picked mark of its kind, or Scan's while Scan is up
    var blur = UserDefaults.standard.object(forKey: CaptureEditor.blurKey) as? Double ?? 1 {
        didSet {
            strengthen(.blur, blur, key: Self.blurKey)
            recover()
        }
    }
    var pixel = UserDefaults.standard.object(forKey: CaptureEditor.pixelKey) as? Double ?? 1 {
        didSet {
            strengthen(.pixelate, pixel, key: Self.pixelKey)
            recover()
        }
    }

    /// what a new `kind` starts at: the strength last set, else 1, or the most there is when it is over something `sensitive`
    func strength(of kind: CaptureMark.Kind, sensitive: Bool) -> Double {
        let (last, key) = kind == .pixelate ? (pixel, Self.pixelKey) : (blur, Self.blurKey)
        return sensitive && UserDefaults.standard.object(forKey: key) == nil ? CaptureStyle.strengths.upperBound : last
    }

    func isSensitive(_ area: CGRect) -> Bool { hits.contains { $0.kind.isSecret && $0.rect.intersects(area) } }

    private func strengthen(_ kind: CaptureMark.Kind, _ strength: Double, key: String) {
        UserDefaults.standard.set(strength, forKey: key)
        let picked = pickedMark?.id
        for var mark in document.marks where mark.kind == kind && (panel == .scan ? mark.hit != nil : mark.id == picked) && mark.style.weight != strength {
            mark.style.weight = strength
            document.replace(mark, merging: "strength")
        }
    }

    /// what a drag with Select marks out; kept for the next capture
    var selects = UserDefaults.standard.string(forKey: CaptureEditor.selectsKey).flatMap(CaptureSelect.init) ?? .rectangle {
        didSet {
            UserDefaults.standard.set(selects.rawValue, forKey: Self.selectsKey)
            if selection != nil, selects != .lasso { outline = selects == .ellipse ? CaptureSelect.ring : [] }
        }
    }
    /// the mark Select last clicked
    var picked: CaptureMark.ID?
    /// `selection` in the canvas's scroll view, and its magnification; the canvas keeps both current
    var selectionAnchor: CGRect?
    var zoom: CGFloat = 1
    var isTyping = false
    /// the popover that is up
    /// Erase's panel covers the selection while it is up, and leaves its marks there when it goes
    var panel: Panel? {
        didSet {
            guard (panel == .cover) != (oldValue == .cover), selection != nil else { return }
            if panel == .cover {
                laid = ([], "cover \(UUID())")
                recover()
            } else if laid != nil {
                laid = nil
                selection = nil
            }
        }
    }
    /// kept for the next capture
    var export: CaptureExport {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(export), forKey: Self.exportKey) }
    }
    /// the capture's text as Vision read it; nil until `read` has finished
    private(set) var scan: CaptureSensitive.Scan?
    /// the sensitive text in it: the scan's own finds, and what the on-device model judged a secret
    private(set) var hits: [CaptureSensitive.Hit] = []
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// scan lines' ink boxes in `source`, by line, each fitted when a selection first reaches it
    @ObservationIgnored private var fitted: (source: CGImage, boxes: [Int: CGRect])?
    /// how Scan covers a hit; kept for the next capture
    var pixelates = UserDefaults.standard.bool(forKey: CaptureEditor.pixelatesKey) {
        didSet {
            UserDefaults.standard.set(pixelates, forKey: Self.pixelatesKey)
            for mark in document.marks where mark.hit != nil && mark.kind != redaction {
                var changed = mark
                changed.kind = redaction
                document.replace(changed, merging: "redaction \(pixelates)")
            }
        }
    }
    /// the sheet asking about text still readable, while it is up
    @ObservationIgnored private(set) var warning: NSAlert?
    /// exports written for a share; they go when the window does
    @ObservationIgnored private var staged: Set<URL> = []
    /// private captures' dragged-out files, which outlive their editors but not the app
    static var lent: Set<URL> = []
    /// a word on what just happened, shown briefly
    fileprivate(set) var toast: String?

    init(
        image: CGImage, scale: CGFloat, file: URL, source: URL?, isTemporary: Bool = false, isForeign: Bool = false, isFromLibrary: Bool = false,
        copied: Bool = true, written: Bool = true
    ) {
        document = CaptureDocument(base: image, scale: scale)
        self.file = file
        self.source = source
        self.isTemporary = isTemporary
        self.isForeign = isForeign
        self.isFromLibrary = isFromLibrary
        document.inPixels = UserDefaults.standard.bool(forKey: Self.pixelsKey)
        flushed = written ? document.revision : -1
        export = UserDefaults.standard.data(forKey: Self.exportKey).flatMap { try? JSONDecoder().decode(CaptureExport.self, from: $0) }
            ?? CaptureExport()
        toast = copied ? "Copied" : nil
        let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let (least, insets) = (CaptureEditorView.minSize, CaptureEditorView.insets)
        let size =
            UserDefaults.standard.string(forKey: Self.sizeKey).map(NSSizeFromString).flatMap { $0.width >= least.width ? $0 : nil }
            ?? CGSize(
                width: max(min(CGFloat(image.width) / scale + insets.left + insets.right, screen.width * 0.6), least.width),
                height: max(min(CGFloat(image.height) / scale + insets.top + insets.bottom, screen.height * 0.7), least.height))
        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.title = file.deletingPathExtension().lastPathComponent
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = CaptureEditorView.minSize
        window.isMovableByWindowBackground = false
        let backdrop = Backdrop()
        backdrop.canvas = canvas
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        let hosted = NSHostingView(rootView: CaptureEditorView(editor: self))
        hosted.frame = backdrop.bounds
        hosted.autoresizingMask = [.width, .height]
        backdrop.addSubview(hosted)
        window.contentView = backdrop
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        Self.open.append(self)
        if Self.warns {
            Task {
                await read()
                if toast == nil, !exposed.isEmpty { toast = "Sensitive Text Found (D)" }
                if toast == nil, scan?.failure != nil { toast = "Couldn't Read Text" }
            }
        }
    }

    /// opens a Library capture, matched to the screen off the main thread; an editor already showing it comes forward instead
    static func show(_ file: URL, source page: URL?, isScreenshot: Bool) async {
        if let showing = open.first(where: { $0.file == file }) { return showing.window.makeKeyAndOrderFront(nil) }
        guard case let (image, dpi, matched)? = await opened(file, matching: (NSApp.keyWindow?.screen ?? NSScreen.main)?.colorSpace?.cgColorSpace)
        else { return NSSound.beep() }
        if let showing = open.first(where: { $0.file == file }) { return showing.window.makeKeyAndOrderFront(nil) }
        let editor = CaptureEditor(
            image: image, scale: dpi.map { max(1, ($0 / 72 * 100).rounded() / 100) } ?? NSScreen.main?.backingScaleFactor ?? 2, file: file,
            source: page, isForeign: isScreenshot, isFromLibrary: true, copied: false)
        editor.document.matched = matched
    }

    /// `file`'s first image, its dots per inch, and it matched to `space`
    @concurrent private static func opened(_ file: URL, matching space: CGColorSpace?) async -> (CGImage, CGFloat?, CGImage?)? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let dpi = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyDPIWidth] as? CGFloat
        return (image, dpi, await CaptureDocument.matched(image, to: space))
    }

    // MARK: - Editing

    /// measurements read in pixels, not points; kept for the next capture
    var inPixels = UserDefaults.standard.bool(forKey: CaptureEditor.pixelsKey) {
        didSet {
            document.inPixels = inPixels
            UserDefaults.standard.set(inPixels, forKey: Self.pixelsKey)
        }
    }

    /// a key: an ink, a weight, a tool, or with a selection up what to do to it, where shift flips `textOnly`.
    /// false if it means nothing
    func press(_ key: Character, shift: Bool = false) -> Bool {
        if let number = key.wholeNumberValue, CaptureInk.picks.indices.contains(number - 1) {
            style.color = CaptureInk.picks[number - 1].ink.faded(style.color.a)
        } else if key == "[" || key == "]" {
            let grow: CGFloat = key == "]" ? 1 : -1
            if let selection {
                let grown = selection.insetBy(dx: -grow, dy: -grow).intersection(document.frame)
                if grown.width >= 3, grown.height >= 3 { self.selection = grown }
            } else {
                style.weight = min(max(style.weight * pow(1.25, grow), CaptureStyle.weights.lowerBound), CaptureStyle.weights.upperBound)
            }
        } else if key == "t", selection != nil {
            copyText()
        } else if key == "d" {
            showScan()
        } else if key == "k" || key == "j" {
            let wanted = key == "k" ? Panel.look : .presets
            panel = panel == wanted ? nil : wanted
        } else if selection != nil, let action = CaptureAction.allCases.first(where: { $0.key == key }) {
            apply(action, textOnly: textOnly != shift)
        } else if let form = CaptureShape.allCases.first(where: { $0.key == key }) {
            (shape, tool) = (form, .shape)
        } else if let chosen = CaptureTool.allCases.first(where: { $0.key == key }) {
            tool = chosen
        } else {
            return false
        }
        return true
    }

    private func mark(_ action: CaptureAction, over rect: CGRect) -> CaptureMark {
        var mark = CaptureMark(
            kind: action.kind, from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY), style: CaptureTool(action.kind).map(style(of:)))
        if action == .blur || action == .pixelate { mark.style.weight = strength(of: action.kind, sensitive: isSensitive(rect)) }
        if action == .solid { mark.style.color = .black }
        return mark
    }

    /// `action`'s one mark over all of `selection`, in the selection's shape
    private func whole(_ action: CaptureAction, over selection: CGRect) -> CaptureMark {
        var whole = mark(action, over: selection)
        // an ellipse of spotlight stays a spotlight's own ellipse, which its bar and menu know
        if action == .spotlight, !outline.isEmpty { whole.style.round = outline == CaptureSelect.ring }
        if action != .spotlight || outline != CaptureSelect.ring { whole.outline = outline }
        return whole
    }

    /// `action`'s marks over each line of text in `selection`
    func lines(_ action: CaptureAction, in selection: CGRect) async -> [CaptureMark] {
        await read()
        let source = document.source
        if fitted?.source !== source { fitted = (source, [:]) }
        // clear of the ink's soft edge; an erase reads its fill from 2 px outside its box
        let clear: CGFloat = action == .erase ? 2 : 1
        var boxes: [CGRect] = []
        // a fit reaches no further than its line's height past Vision's box
        for (index, line) in (scan?.lines ?? []).enumerated() where line.rect.insetBy(dx: -line.rect.height - 4, dy: -line.rect.height - 4).intersects(selection) {
            let box = fitted?.boxes[index] ?? CaptureSensitive.inked(line.rect, of: source)
            fitted?.boxes[index] = box
            boxes.append(box.insetBy(dx: -clear, dy: -clear).integral.intersection(selection))
        }
        return boxes.filter { !$0.isEmpty }.map { mark(action, over: $0) }
    }

    /// leaves `action`'s mark over the selection, or with `textOnly` over each line of text in it
    func apply(_ action: CaptureAction, textOnly: Bool = false) {
        guard let selection else { return }
        guard laid == nil else {
            way = action
            panel = nil
            return
        }
        guard textOnly, action.hidesText else {
            let mark = whole(action, over: selection)
            self.selection = nil
            return document.add(mark)
        }
        self.selection = nil
        Task {
            await read(again: true)
            let marks = await lines(action, in: selection)
            if marks.isEmpty { toast = scan?.failure == nil ? "No Text There" : "Couldn't Read Text" } else { document.add(marks) }
        }
    }

    /// lays the Erase panel's marks over the selection afresh, as `way`, the strengths and `textOnly` now ask
    private func recover() {
        guard let selection, let laid else { return }
        func lay(_ marks: [CaptureMark]) {
            guard let now = self.laid, now.step == laid.step, self.selection == selection else { return }
            document.swap(now.ids, for: marks, merging: now.step)
            self.laid?.ids = Set(marks.map(\.id))
            if marks.isEmpty { toast = scan?.failure == nil ? "No Text There" : "Couldn't Read Text" }
        }
        guard textOnly, way.hidesText else { return lay([whole(way, over: selection)]) }
        let way = way
        Task { lay(await lines(way, in: selection)) }
    }

    func cropToSelection() {
        guard let selection else { return }
        document.setCrop(selection)
        self.selection = nil
    }

    func escape() {
        if panel != nil { panel = nil } else if selection != nil || picked != nil { (selection, picked) = (nil, nil) } else { window.performClose(nil) }
    }

    func apply(_ preset: CapturePreset) async {
        document.setLook(preset.look)
        export = preset.export
        if preset.redacts { await redact() }
        toast = preset.name
    }

    /// the look, export and redaction in hand, as a preset
    func preset(named name: String) -> CapturePreset {
        CapturePreset(name: name, look: document.look, export: export, redacts: document.marks.contains { $0.hit != nil })
    }

    // MARK: - Sensitive text

    /// reads the capture's text once, on this Mac; later calls wait on the same reading. `again` reads afresh after a failed one
    func read(again: Bool = false) async {
        if reading == nil || again && scan?.failure != nil {
            let image = document.base
            scan = nil
            reading = Task {
                let found = await CaptureSensitive.scan(image)
                let host = Capture.host.capture
                let unsure = found.unsure.prefix(host.secretsAsked)
                var verdicts: [Bool]?
                if !unsure.isEmpty { verdicts = await host.secrets(among: unsure.map { ($0.text, $0.line) }) }
                (scan, hits) = (found, found.hits(adding: verdicts, asked: host.secretsAsked))
                fitted = nil
            }
        }
        await reading?.value
    }

    private var redaction: CaptureMark.Kind { pixelates ? .pixelate : .blur }

    private func cover(_ hit: CaptureSensitive.Hit) -> CaptureMark {
        let rect = hit.kind == .face ? hit.rect : hit.rect.integral
        var mark = CaptureMark(kind: redaction, from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY), hit: hit.id)
        if hit.kind == .face { mark.outline = hit.outline.isEmpty ? CaptureSelect.ring : hit.outline }
        mark.style.weight = strength(of: redaction, sensitive: true)
        return mark
    }

    private func covering(_ hit: CaptureSensitive.Hit) -> [CaptureMark] {
        document.marks.filter { mark in
            let shared = mark.rect.intersection(hit.rect)
            return mark.kind.isPatch && !shared.isNull && shared.width * shared.height >= hit.rect.width * hit.rect.height * 0.6
        }
    }

    func isCovered(_ hit: CaptureSensitive.Hit) -> Bool { !covering(hit).isEmpty }

    /// the secrets still readable in what leaves
    var exposed: [CaptureSensitive.Hit] { hits.filter { $0.kind.isSecret && document.frame.intersects($0.rect) && !isCovered($0) } }

    /// covers or uncovers all of `hits` as one step
    func setCovered(_ hits: [CaptureSensitive.Hit], _ isCovered: Bool) {
        if isCovered {
            document.add(hits.filter { !self.isCovered($0) }.map(cover))
        } else {
            document.remove(Set(hits.flatMap(covering).map(\.id)))
        }
    }

    /// covers every secret still readable
    func redact() async {
        await read(again: true)
        document.add(exposed.map(cover))
    }

    func showScan() {
        panel = .scan
        Task { await redact() }
    }

    /// the text of the selection, else of everything that leaves, with any QR code's payload
    func copyText() {
        Task {
            await read(again: true)
            guard let scan else { return }
            let lines = scan.text(in: selection ?? document.crop)
            let text = ([lines] + (selection == nil ? scan.codes : [])).filter { !$0.isEmpty }.joined(separator: "\n")
            guard !text.isEmpty else { return toast = scan.failure == nil ? "No Text Found" : "Couldn't Read Text" }
            CaptureLibrary.copy(text)
            toast = "Copied Text"
        }
    }

    /// does `action` now, or asks first when the capture's text has been read and some of it is still readable or couldn't be read
    private func guarded(_ verb: String, _ action: @escaping () -> Void) {
        let exposed = exposed
        guard Self.warns, !exposed.isEmpty || scan?.failure != nil, warning == nil else { return action() }
        let alert = NSAlert()
        alert.messageText = exposed.isEmpty ? "This capture's text couldn't be read." : "This has \(CaptureSensitive.phrase(exposed.map(\.kind)))."
        alert.addButton(withTitle: exposed.isEmpty ? "Read Again" : "\(pixelates ? "Pixelate" : "Blur") \(exposed.count == 1 ? "It" : "Them")")
        alert.addButton(withTitle: "\(verb) Anyway")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't warn me again"
        warning = alert
        alert.beginSheetModal(for: window) { [self] answer in
            warning = nil
            if alert.suppressionButton?.state == .on { UserDefaults.standard.set(false, forKey: Self.warnsKey) }
            guard answer != .alertThirdButtonReturn else { return }
            if answer == .alertFirstButtonReturn, exposed.isEmpty {
                Task { await read(again: true); guarded(verb, action) }
                return
            }
            if answer == .alertFirstButtonReturn { document.add(exposed.map(cover)) }
            action()
        }
    }

    /// the readable secrets, and why the text couldn't be read
    private var unsettled: Set<String> { Set(exposed.map(\.text)).union(scan?.failure.map { [$0] } ?? []) }
    /// what Drag Anyway let out of this window
    @ObservationIgnored private var letOut: Set<String> = []
    /// a pull on Drag Out must ask first: a drag can't start once its button is up, so the answer leaves the next pull free
    var asksBeforeDrag: Bool { Self.warns && !unsettled.isSubset(of: letOut) }

    func askBeforeDrag() {
        guarded("Drag") { [self] in
            letOut.formUnion(unsettled)
            toast = "Now Drag It Out"
        }
    }

    func delete() {
        if let picked {
            document.remove([picked])
            self.picked = nil
        } else {
            apply(.erase)
        }
    }

    /// moves the picked mark, else the selection, by `step` base pixels
    func nudge(_ step: CGSize) {
        if let mark = pickedMark {
            document.replace(mark.moved(by: step), merging: "nudge")
        } else if let selection {
            let moved = selection.offsetBy(dx: step.width, dy: step.height)
            if document.frame.contains(moved) { self.selection = moved }
        }
    }

    /// moves the selection's right and bottom edges
    func resize(_ step: CGSize) {
        guard let selection else { return }
        let sized = CGRect(
            x: selection.minX, y: selection.minY, width: max(1, selection.width + step.width), height: max(1, selection.height + step.height))
        self.selection = sized.intersection(document.frame)
    }

    func copyColor(at point: CGPoint) {
        guard document.frame.contains(point), let hex = document.hex(at: point) else { return }
        CaptureLibrary.copy(hex)
        toast = "Copied \(hex)"
    }

    // MARK: - Out

    /// writes the marked-up capture to `file` if it changed since the last write; why it couldn't.
    /// one write at a time, so a foreign capture gets one copy and an older write never lands last
    @discardableResult
    func flush() async -> (any Error)? {
        while let flushing { _ = await flushing.value }
        let task = Task {
            defer { flushing = nil }
            return await writeMarks()
        }
        flushing = task
        return await task.value
    }

    private func writeMarks() async -> (any Error)? {
        guard !isTemporary, document.revision != flushed else { return nil }
        guard let image = await document.rendered() else { return CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: file]) }
        let target = isForeign ? CaptureLibrary.freshFile(named: file.deletingPathExtension().lastPathComponent) : file
        let revision = document.revision
        do {
            try await CaptureLibrary.write(image, scale: document.scale, to: target, source: source)
        } catch {
            return error
        }
        (file, isForeign, flushed, saidUnsaved) = (target, false, revision, false)
        return nil
    }

    /// every open editor's marks written before the app quits, waited on for at most 1.5 s in all. posts whether one failed,
    /// `userInfo["failure"]` being "disk full" or "other"; the app's `StorageNotice` reads it
    static func flushAllNow() {
        var failure: String?
        let deadline = DispatchTime.now() + 1.5
        for editor in open {
            editor.canvas.commitText()
            guard !editor.isTemporary, editor.document.revision != editor.flushed else { continue }
            guard let image = editor.document.render() else {
                failure = failure ?? "other"
                continue
            }
            let target = editor.isForeign ? CaptureLibrary.freshFile(named: editor.file.deletingPathExtension().lastPathComponent) : editor.file
            if let error = CaptureLibrary.writeNow(image, scale: editor.document.scale, to: target, source: editor.source, by: deadline) {
                failure = (error as? CocoaError)?.code == .fileWriteOutOfSpace ? "disk full" : failure ?? "other"
            } else {
                (editor.file, editor.isForeign, editor.flushed) = (target, false, editor.document.revision)
            }
        }
        NotificationCenter.default.post(name: Notification.Name("ArtemisCapture.saves"), object: nil, userInfo: failure.map { ["failure": $0] })
    }

    /// removes every export made for a share or a drag, once nothing can use it
    static func dropExports() {
        for folder in open.reduce(lent, { $0.union($1.staged) }) { try? FileManager.default.removeItem(at: folder) }
    }

    func copyGuarded() { guarded("Copy") { [self] in Task { await copyImage() } } }

    /// copies the selection if there is one, else the whole capture
    func copyImage() async {
        let whole = selection == nil
        guard let image = await document.rendered(region: selection, outline: outline), let data = await CaptureExport().data(for: image, scale: document.scale)?.data
        else { return NSSound.beep() }
        CaptureLibrary.copy(data)
        toast = whole ? "Copied" : "Copied Selection"
    }

    var exportName: String {
        file.deletingPathExtension().lastPathComponent + "." + (export.format.type.preferredFilenameExtension ?? "png")
    }

    /// the capture written as `export` asks, to `url`
    func write(to url: URL) async throws {
        guard let image = await document.rendered(), let result = await export.data(for: image, scale: document.scale) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url])
        }
        try await CaptureLibrary.write(result.data, to: url, source: source)
    }

    /// the capture as `export` asks at `url`: its library file's clone where that holds the same bytes
    func lend(to url: URL) async throws {
        if !isTemporary, export == CaptureExport() {
            await flush()
            if document.revision == flushed, !isForeign, (try? FileManager.default.copyItem(at: file, to: url)) != nil { return }
        }
        try await write(to: url)
    }

    /// saves to `url`, and says why if it can't
    func save(to url: URL) async {
        do {
            try await write(to: url)
            toast = "Saved"
        } catch {
            window.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
        }
    }

    func save() {
        panel = nil
        guarded("Save") { [self] in
            let asking = NSSavePanel()
            asking.allowedContentTypes = [export.format.type]
            asking.nameFieldStringValue = exportName
            asking.directoryURL = Capture.host.capture.downloadsFolder
            asking.beginSheetModal(for: window) { [self] answer in
                guard answer == .OK, let chosen = asking.url else { return }
                Task { await save(to: chosen) }
            }
        }
    }

    /// this app's own folder in `temp`, which every app shares: each shared or dragged-out file in a folder of its own
    nonisolated static func exports(in temp: URL = .temporaryDirectory) -> URL {
        temp.appending(path: "\(Bundle.main.bundleIdentifier ?? "Artemis") Captures", directoryHint: .isDirectory)
    }

    /// drops what a crash left in `exports`, once an hour old
    @concurrent static func sweep(in temp: URL = .temporaryDirectory) async {
        let disk = FileManager.default
        for old in (try? disk.contentsOfDirectory(at: exports(in: temp), includingPropertiesForKeys: nil)) ?? [] {
            let written = (try? old.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if written.timeIntervalSinceNow < -3600 { try? disk.removeItem(at: old) }
        }
    }

    /// the file a share carries: the Library's own PNG, or a fresh export where the settings ask for more
    func exported() async -> URL? {
        guard isTemporary || export != CaptureExport() else {
            await flush()
            return file
        }
        let folder = Self.exports().appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        staged.insert(folder)
        let url = folder.appending(path: exportName)
        return (try? await write(to: url)) != nil ? url : nil
    }

    func share() {
        guarded("Share") { [self] in
            Task {
                guard let shareAnchor, let url = await exported() else { return NSSound.beep() }
                NSSharingServicePicker(items: [url]).show(relativeTo: shareAnchor.bounds, of: shareAnchor, preferredEdge: .minY)
            }
        }
    }

    /// closing deletes a capture just taken, asking first until told not to
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isFromLibrary {
            canvas.commitText()
            guard document.revision != flushed else { return true }
            Task { await saveAndClose() }
            return false
        }
        guard UserDefaults.standard.object(forKey: Self.asksToDeleteKey) as? Bool ?? true else {
            discard()
            return false
        }
        let alert = NSAlert()
        alert.messageText = "Delete this screenshot?"
        alert.informativeText = "This will delete your screenshot and any changes made to it."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t show me again"
        alert.beginSheetModal(for: window) { [self] answer in
            guard answer == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on { UserDefaults.standard.set(false, forKey: Self.asksToDeleteKey) }
            discard()
        }
        return false
    }

    /// closes once the marks are written: a first failure is only said, a later one asks whether to close without them
    private func saveAndClose() async {
        guard let error = await flush() else { return window.close() }
        guard window.attachedSheet == nil else { return }
        guard saidUnsaved else {
            saidUnsaved = true
            window.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
            return
        }
        let alert = NSAlert(), isFull = (error as? CocoaError)?.code == .fileWriteOutOfSpace
        alert.messageText = "Some changes couldn't be saved"
        alert.informativeText = (isFull ? "Your disk is full." : "Artemis couldn't write to disk.")
            + " If you close now, your latest changes to this capture will be lost."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Close Anyway")
        alert.beginSheetModal(for: window) { [self] answer in
            guard answer == .alertSecondButtonReturn else { return }
            flushed = document.revision
            window.close()
        }
    }

    private func discard() {
        flushed = document.revision
        if !isTemporary { try? FileManager.default.trashItem(at: file, resultingItemURL: nil) }
        window.close()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        UserDefaults.standard.set(NSStringFromSize(window.frame.size), forKey: Self.sizeKey)
    }

    func windowWillClose(_ notification: Notification) {
        canvas.commitText()
        Self.open.removeAll { $0 === self }
        // the hosted view holds the editor, which holds the window
        window.contentView = nil
        Task {
            await flush()
            staged.forEach { try? FileManager.default.removeItem(at: $0) }
            NotificationCenter.default.post(name: CaptureLibrary.released, object: file)
        }
    }
}

/// the editor window's content; a wheel over a bar pans the canvas under it
private final class Backdrop: NSVisualEffectView {
    weak var canvas: CaptureCanvas?

    override func scrollWheel(with event: NSEvent) { canvas?.scroll.scrollWheel(with: event) }
}

struct CaptureEditorView: View {
    static let minSize = CGSize(width: 800, height: 440)
    /// what the bars cover: a fitted capture stays inside, a zoomed one scrolls under them to the window's edge
    static let insets = NSEdgeInsets(top: 58, left: 20, bottom: 66, right: 20)

    let editor: CaptureEditor

    private var document: CaptureDocument { editor.document }

    var body: some View {
        CaptureCanvasHost(editor: editor)
            .overlay { GeometryReader { proxy in selectionBar(in: proxy.size) } }
            .overlay(alignment: .top) {
                topBar.padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)).background(Capture.host.design.dragStrip())
            }
            .overlay(alignment: .top) {
                if let toast = editor.toast {
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.top, Self.insets.top + 6)
                        .transition(Motion.grow(from: 0.9, anchor: .top))
                        .accessibilityLabel(toast)
                }
            }
            .overlay(alignment: .bottom) { toolBar.padding(.bottom, 16) }
            .ignoresSafeArea()
            .animation(Motion.pop, value: editor.toast)
            .task(id: editor.toast) {
                guard editor.toast != nil else { return }
                try? await Task.sleep(for: .seconds(1.6))
                if !Task.isCancelled { editor.toast = nil }
            }
            .environment(\.addonDesign, Capture.host.design)
    }

    // MARK: - Selection

    @ViewBuilder private func selectionBar(in size: CGSize) -> some View {
        if let selection = editor.selection, let anchor = editor.selectionAnchor {
            let below = anchor.maxY + 26, above = anchor.minY - 26
            HStack(spacing: 2) {
                let unit = editor.inPixels ? 1 : document.scale
                Text(verbatim: "\(Int(selection.width / unit)) × \(Int(selection.height / unit))")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.horizontal, 8)
                BarButton("crop", "Crop", keys: ["↩"]) { editor.cropToSelection() }
                BarButton("eraser", "Erase", isOn: editor.panel == .cover) { editor.panel = .cover }
                    .popover(isPresented: shows(.cover), arrowEdge: .top) { CaptureCoverPanel(editor: editor, applies: true) }
                ForEach(CaptureAction.allCases.filter { !$0.hidesText }) { action in
                    BarButton(action.symbol, action.rawValue, keys: [action.key.uppercased()]) { editor.apply(action) }
                }
                BarButton("doc.on.doc", "Copy Selection", keys: ["⌘", "C"]) { editor.copyGuarded() }
                BarButton("text.viewfinder", "Copy Selection's Text", keys: ["T"]) { editor.copyText() }
                BarButton("plus.magnifyingglass", "Zoom to Selection", keys: ["⌘", "2"]) { editor.canvas.zoomToSelection() }
            }
            .padding(4)
            .background(.regularMaterial, in: .capsule)
            .glassEffect(.regular, in: .capsule)
            .fixedSize()
            .modifier(Bar(editor: editor))
            .position(
                x: min(max(anchor.midX, 230), max(230, size.width - 230)),
                y: below <= size.height - Self.insets.bottom - 20 ? below : above >= Self.insets.top + 20 ? above : anchor.maxY - 26)
            .transition(.opacity)
        }
    }

    // MARK: - Bars

    private var topBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Capture.host.design.trafficLights()
                    .frame(width: Capture.host.design.trafficLightsSize.width, height: Capture.host.design.trafficLightsSize.height)
                    .padding(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 8))
                    .glassEffect(.regular, in: .capsule)
                    .modifier(Bar(editor: editor))
                group {
                    BarButton("minus", "Zoom Out", keys: ["⌘", "-"]) { editor.canvas.setZoom(editor.zoom / 1.5) }
                    Button { editor.canvas.fit() } label: {
                        Text("\(Int((editor.zoom * 100).rounded()))%")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 44, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .tooltip("Zoom to Fit", keys: ["⌘", "1"])
                    .accessibilityLabel("Zoom to Fit")
                    BarButton("plus", "Zoom In", keys: ["⌘", "+"]) { editor.canvas.setZoom(editor.zoom * 1.5) }
                }
                if document.crop != nil {
                    group { BarButton("arrow.up.left.and.arrow.down.right", "Uncrop") { document.setCrop(nil) } }
                        .transition(Motion.grow(from: 0.8))
                }
                Spacer(minLength: 0)
                group {
                    BarButton("wand.and.stars", "Look", keys: ["K"], isOn: editor.panel == .look) { editor.panel = .look }
                        .popover(isPresented: shows(.look), arrowEdge: .bottom) { CaptureLookPanel(editor: editor) }
                    BarButton("square.stack.3d.up", "Presets", keys: ["J"], isOn: editor.panel == .presets) { editor.panel = .presets }
                        .popover(isPresented: shows(.presets), arrowEdge: .bottom) { CapturePresetsPanel(editor: editor) }
                }
                group {
                    BarButton("eye.slash", "Scan for Sensitive Text", keys: ["D"], isOn: editor.panel == .scan) { editor.showScan() }
                        .popover(isPresented: shows(.scan), arrowEdge: .bottom) { CaptureScanPanel(editor: editor) }
                    BarButton("text.viewfinder", "Copy Text", keys: ["⇧", "⌘", "C"]) { editor.copyText() }
                        .keyboardShortcut("c", modifiers: [.command, .shift])
                }
                group {
                    BarButton("doc.on.doc", "Copy", keys: ["⌘", "C"]) { editor.copyGuarded() }
                        .keyboardShortcut("c")
                        .disabled(editor.isTyping)
                    Image(systemName: "hand.draw").modifier(BarFace(isOn: false))
                        .overlay { CaptureDragHandle(editor: editor) }
                        .tooltip("Drag Out")
                        .accessibilityLabel("Drag Out")
                }
                Button { editor.panel = .export } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 38)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(.green).interactive(), in: .capsule)
                .modifier(Bar(editor: editor))
                .keyboardShortcut("s")
                .tooltip("Export…", keys: ["⌘", "S"])
                .accessibilityLabel("Export…")
                .popover(isPresented: shows(.export), arrowEdge: .bottom) { CaptureExportPanel(editor: editor) }
                .background(ViewAnchor { editor.shareAnchor = $0 })
            }
        }
        .animation(Motion.pop, value: document.crop != nil)
    }

    private var toolBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                group {
                    ForEach(CaptureTool.allCases) { item in
                        BarButton(
                            item == .shape ? editor.shape.symbol : item.symbol, item.rawValue, keys: item == .shape ? ["R", "O", "L"] : [item.key.uppercased()],
                            isOn: editor.tool == item
                        ) { editor.tool = item }
                    }
                }
                options
                group {
                    BarButton("arrow.uturn.backward", "Undo", keys: ["⌘", "Z"]) { document.undo() }
                        .keyboardShortcut("z")
                        .disabled(!document.canUndo || editor.isTyping)
                    BarButton("arrow.uturn.forward", "Redo", keys: ["⇧", "⌘", "Z"]) { document.redo() }
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                        .disabled(!document.canRedo || editor.isTyping)
                }
            }
        }
        .animation(Motion.hover, value: editor.tool)
        .animation(Motion.pop, value: editor.subject)
        .animation(Motion.pop, value: editor.style.round)
    }

    /// the subject's colour, its width, and whatever else is its own
    @ViewBuilder private var options: some View {
        let tool = editor.subject
        if tool == .select, editor.picked == nil {
            group {
                ForEach(CaptureSelect.allCases) { shape in
                    BarButton(shape.symbol, "Select by \(shape.rawValue)", isOn: editor.selects == shape) { editor.selects = shape }
                }
            }
        }
        if let kind = editor.pickedMark?.kind, kind == .blur || kind == .pixelate {
            group {
                BarButton("slider.horizontal.3", "Strength", isOn: editor.panel == .cover) { editor.panel = .cover }
                    .popover(isPresented: shows(.cover), arrowEdge: .top) { CaptureCoverPanel(editor: editor, applies: false) }
            }
        }
        if tool.hasOptions {
            group {
                if tool == .shape, editor.picked == nil {
                    ForEach(CaptureShape.allCases) { shape in
                        BarButton(shape.symbol, shape.rawValue, isOn: editor.shape == shape) { editor.shape = shape }
                    }
                }
                if tool == .highlight, editor.picked == nil {
                    BarButton("rectangle.fill", "Box", isOn: !editor.marker) { editor.marker = false }
                    BarButton("scribble.variable", "Marker", isOn: editor.marker) { editor.marker = true }
                }
                if tool == .spotlight {
                    BarButton("circle.lefthalf.filled", "Dimness", isOn: editor.panel == .dim) { editor.panel = .dim }
                        .popover(isPresented: shows(.dim), arrowEdge: .top) { CaptureDimPanel(editor: editor) }
                    BarButton("circle", "Ellipse", isOn: editor.style.round) { editor.style.round = true }
                    BarButton("rectangle", "Rectangle", isOn: !editor.style.round) { editor.style.round = false }
                    if !editor.style.round {
                        BarButton("rectangle.roundedtop", "Corner Radius", isOn: editor.panel == .options) { editor.panel = .options }
                            .popover(isPresented: shows(.options), arrowEdge: .top) { CaptureToolPanel(editor: editor) }
                            .transition(.opacity.combined(with: .scale(scale: 0.6)))
                    }
                }
                if tool != .spotlight {
                    Button { editor.panel = .color } label: {
                        Circle().fill(Color(cgColor: editor.style.color.cgColor).opacity(editor.style.color.a))
                            .overlay(Circle().strokeBorder(.white.opacity(0.5)))
                            .frame(width: 16, height: 16)
                            .modifier(BarFace(isOn: editor.panel == .color))
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: shows(.color), arrowEdge: .top) { CaptureInkPanel(editor: editor) }
                    .tooltip("Colour")
                    .accessibilityLabel("Colour")
                    ForEach(Array(editor.pins.enumerated()), id: \.offset) { _, pin in
                        let isOn = editor.style.color.faded(1) == pin
                        BarDot(Color(cgColor: pin.cgColor), "Pinned Colour", isOn: isOn) { editor.style.color = pin.faded(editor.style.color.a) }
                            .contextMenu { Button("Unpin") { editor.togglePin(pin) } }
                    }
                }
                if tool != .spotlight, tool != .highlight || editor.strokes {
                    let isType = tool == .text || tool == .counter
                    BarButton(isType ? "textformat.size" : "lineweight", isType ? "Size" : "Width", isOn: editor.panel == .weight) { editor.panel = .weight }
                        .popover(isPresented: shows(.weight), arrowEdge: .top) { CaptureWeightPanel(editor: editor) }
                }
                if tool == .text {
                    BarButton("bold", "Bold", isOn: editor.style.bold) { editor.style.bold.toggle() }
                    BarButton("italic", "Italic", isOn: editor.style.italic) { editor.style.italic.toggle() }
                    BarButton("underline", "Underline", isOn: editor.style.underline) { editor.style.underline.toggle() }
                    BarButton("strikethrough", "Strikethrough", isOn: editor.style.strike) { editor.style.strike.toggle() }
                }
                if tool == .arrow || tool == .measure || tool == .text {
                    BarButton("ellipsis", "More Options", isOn: editor.panel == .options) { editor.panel = .options }
                        .popover(isPresented: shows(.options), arrowEdge: .top) { CaptureToolPanel(editor: editor) }
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
    }

    private func shows(_ panel: CaptureEditor.Panel) -> Binding<Bool> {
        Binding { editor.panel == panel } set: { if !$0, editor.panel == panel { editor.panel = nil } }
    }

    private func group(@ViewBuilder _ content: () -> some View) -> some View { BarGroup(content).modifier(Bar(editor: editor)) }
}

/// tells the editor where this bar is, for the canvas's cursor
private struct Bar: ViewModifier {
    let editor: CaptureEditor
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { editor.bars[id] = $0 }
            .onDisappear { editor.bars[id] = nil }
    }
}

private struct CaptureCanvasHost: NSViewRepresentable {
    let editor: CaptureEditor

    func makeNSView(context: Context) -> NSScrollView { editor.canvas.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}

/// hands back the AppKit view behind a SwiftUI one, for AppKit pickers that anchor to a view
private struct ViewAnchor: NSViewRepresentable {
    let found: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        found(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
