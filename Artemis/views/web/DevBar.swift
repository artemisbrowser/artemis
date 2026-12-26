// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import SwiftUI
import WebKit

/// developer mode's items in the toolbar row, in the row's own glass capsules
struct DevBar: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    let tab: BrowserTab

    var body: some View {
        let console = ConsoleItem(tab: tab).popover(isPresented: shows(.console), arrowEdge: .bottom) {
            DevConsolePanel(tab: tab) { tab.devOpen = nil; inspect("showConsole") }
        }
        // a row too narrow for every item keeps the console and folds the rest into a menu
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                ActionCapsule {
                    console
                    button("network", "Network") { inspect("showResources") }
                    button("scope", "Inspect Element") { inspect("toggleElementSelection") }
                    button("camera.viewfinder", "Capture Element or Area", action: capture)
                }
                ActionCapsule {
                    HStack(spacing: 4) {
                        button(viewportSymbol, "Viewport", keys: ["⌃", "⌘", "R"]) { tab.devOpen = .size }
                            .accessibilityValue(tab.devViewport.map { DevMode.readout($0, scale: tab.devScale) } ?? "Fit Window")
                        if let viewport = tab.devViewport {
                            Text(DevMode.readout(viewport, scale: tab.devScale))
                                .font(.callout.weight(.medium).monospacedDigit())
                                .foregroundStyle(ink.opacity(0.9))
                                .contentTransition(.numericText())
                                .onTapGesture { tab.devOpen = .size }
                                .accessibilityHidden(true)
                        }
                    }
                    .popover(isPresented: shows(.size), arrowEdge: .bottom) { DevViewportPanel(tab: tab) }
                    button(appearanceSymbol, "Appearance") { tab.devOpen = .scheme }
                        .popover(isPresented: shows(.scheme), arrowEdge: .bottom) { appearancePanel }
                    button("qrcode", "Open on Phone") { tab.devOpen = .phone }
                        .popover(isPresented: shows(.phone), arrowEdge: .bottom) { DevPhonePanel(url: tab.url) }
                }
            }
            ActionCapsule {
                console
                button("ellipsis", "More Developer Items") {
                    NativeMenu.popUp([
                        ("Network", { inspect("showResources") }), ("Inspect Element", { inspect("toggleElementSelection") }),
                        ("Capture Element or Area", capture), nil,
                        ("Viewport…", { tab.devOpen = .size }), ("Appearance…", { tab.devOpen = .scheme }),
                        ("Open on Phone…", { tab.devOpen = .phone }),
                    ])
                }
                .popover(isPresented: shows(.size), arrowEdge: .bottom) { DevViewportPanel(tab: tab) }
                .popover(isPresented: shows(.scheme), arrowEdge: .bottom) { appearancePanel }
                .popover(isPresented: shows(.phone), arrowEdge: .bottom) { DevPhonePanel(url: tab.url) }
            }
        }
    }

    private var appearanceSymbol: String {
        tab.devPrint ? "printer.fill" : tab.devDark.map { $0 ? "moon.fill" : "sun.max.fill" } ?? "circle.lefthalf.filled"
    }

    private var appearancePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            GlassSegments(
                title: "Appearance", selection: Bindable(tab).devDark,
                options: [(nil, "System"), (false, "Light"), (true, "Dark")])
            Toggle("Print Styles", isOn: Bindable(tab).devPrint)
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding()
    }

    /// a button's box in an `ActionCapsule`
    fileprivate static let side: CGFloat = 22

    static func summary(errors: Int, warnings: Int) -> String {
        guard errors + warnings > 0 else { return "Console: no errors or warnings" }
        return [(errors, "error"), (warnings, "warning")].filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: ", ")
    }

    private var viewportSymbol: String {
        guard let width = tab.devViewport?.width else { return "ipad.and.iphone" }
        return width < 600 ? "iphone" : width < 1100 ? "ipad" : "laptopcomputer"
    }

    private func shows(_ panel: DevMode.Panel) -> Binding<Bool> {
        Binding { tab.devOpen == panel } set: { if !$0, tab.devOpen == panel { tab.devOpen = nil } }
    }

    private func button(_ symbol: String, _ title: String, keys: [String] = [], action: @escaping () -> Void) -> some View {
        HoverIconButton(symbol, boxSize: Self.side, action: action)
            .tooltip(title, keys: keys)
            .accessibilityLabel(title)
    }

    private func capture() {
        guard let capture = Addons.capture else { return tabManager.card = .addon(.capture) }
        capture.pick(on: tab.webView)
    }

    /// the add-on's command opens the inspector docked under the page; `panel` is a `_WKInspector` selector
    private func inspect(_ panel: String) {
        guard let plugin = AddonPlugins.shared.commands.first(where: { $0.id == "devtools.inspector" }) else {
            tabManager.card = .addon(.devTools)
            return
        }
        let inspector = DevMode.inspector(of: tab.webView)
        if inspector?.value(forKey: "isVisible") as? Bool != true { plugin.command.run(tab.webView) }
        inspector?.perform(NSSelectorFromString(panel))
    }
}

/// a developer page's whole url: monospaced, its host and port at full ink
struct DevAddress: View {
    @Environment(\.chromeInk) private var ink
    let tab: BrowserTab?
    /// the sidebar's pill has no room for the scheme
    var showsScheme = true

    var body: some View {
        var text = AttributedString(UrlField.displayText(for: tab, full: true))
        text.foregroundColor = ink.opacity(0.6)
        if let lead = text.range(of: "://") {
            let end = text.characters[lead.upperBound...].firstIndex { "/?#".contains($0) } ?? text.endIndex
            text[lead.upperBound..<end].foregroundColor = ink.opacity(0.95)
            text[..<lead.upperBound].foregroundColor = ink.opacity(0.5)
            if !showsScheme { text.removeSubrange(..<lead.upperBound) }
        }
        return Text(text)
            .font(.callout.monospaced())
            .lineLimit(1)
            .truncationMode(showsScheme ? .middle : .tail)
    }
}

/// the bar's console button: the only part of the bar that reads the log, so a batch of rows leaves the rest
/// of the bar, and the open panel's presentation, alone
private struct ConsoleItem: View {
    let tab: BrowserTab

    var body: some View {
        let (errors, warnings) = tab.devLog.reduce(into: (0, 0)) { if $1.isError { $0.0 += $1.count } else { $0.1 += $1.count } }
        let summary = DevBar.summary(errors: errors, warnings: warnings)
        Group {
            if errors + warnings == 0 {
                HoverIconButton("terminal", boxSize: DevBar.side) { tab.devOpen = .console }
            } else {
                Button {
                    (tab.devOpen, tab.devToast) = (.console, nil)
                } label: {
                    ConsoleCount(errors: errors, warnings: warnings, toast: tab.devToast?.text)
                }
                .buttonStyle(.plain)
            }
        }
        .tooltip(tab.devToast?.text ?? summary, keys: ["⌥", "⌘", "C"])
        .accessibilityLabel("Console")
        .accessibilityValue(summary)
        .task(id: tab.devToast?.id) {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { tab.devToast = nil }
        }
    }
}

/// each count that isn't zero, and a new error's text for a moment
private struct ConsoleCount: View {
    @Environment(\.chromeInk) private var ink
    let errors: Int
    let warnings: Int
    let toast: String?
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 0) {
            if errors > 0 { count(errors, "xmark.octagon.fill", .red) }
            if let toast {
                let text = Text(toast).font(.caption.monospaced()).foregroundStyle(ink.opacity(0.9)).lineLimit(1).padding(.leading, 5)
                // whole up to the cap, else half the cap, else nothing: the row's address never gives way to it
                ViewThatFits(in: .horizontal) {
                    text.frame(maxWidth: GlassControl.width).fixedSize()
                    text.frame(width: GlassControl.width / 2)
                    Color.clear.frame(width: 0, height: 0)
                }
                .transition(.opacity)
            }
            if warnings > 0 { count(warnings, "exclamationmark.triangle.fill", .yellow).padding(.leading, errors > 0 ? 5 : 0) }
        }
        .padding(.horizontal, 7)
        .frame(minHeight: 22)
        .background(Capsule().fill(ink.opacity(isHovering ? 0.2 : 0.1)))
        .contentShape(.capsule)
        .onHover { isHovering = $0 }
        .animation(Motion.hover, value: isHovering)
        .animation(Motion.pop, value: [errors, warnings])
        .animation(Motion.pop, value: toast == nil)
    }

    private func count(_ value: Int, _ symbol: String, _ colour: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.caption2.weight(.bold))
                .foregroundStyle(colour)
            Text(value > 99 ? "99+" : "\(value)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(ink.opacity(0.9))
        }
        .fixedSize()
    }
}

/// the page's errors and warnings since it loaded, newest last
private struct DevConsolePanel: View {
    let tab: BrowserTab
    let inspect: () -> Void
    @State private var copied = false
    @State private var filter = DevMode.Filter.all
    @State private var query = ""
    /// ids of the rows shown past six lines
    @State private var whole: Set<Int> = []

    var body: some View {
        let rows = DevMode.rows(tab.devLog, filter, matching: query)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Console").font(.body.weight(.semibold))
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    Self.copy(DevMode.transcript(rows))
                    copied = true
                }
                .disabled(rows.isEmpty)
                Button("Clear") { tab.devLog = [] }
                    .disabled(tab.devLog.isEmpty)
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.top, 10)

            HStack(spacing: 8) {
                TextField("Filter", text: $query)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .padding(.horizontal, 12)
                    .frame(height: GlassControl.height)
                    .glassEffect(.regular, in: .capsule)
                    .accessibilityLabel("Filter Console")
                GlassSegments(
                    title: "Show", selection: $filter,
                    options: [(.all, "All"), (.errors, "Errors"), (.warnings, "Warnings"), (.requests, "Requests")], width: nil)
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider().overlay(.primary.opacity(0.08))

            if rows.isEmpty {
                Text(tab.devLog.isEmpty ? "No errors or warnings" : "No matches")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // by position: a full log that turns over redraws its rows and makes none
                        ForEach(rows.indices, id: \.self) { index in
                            let entry = rows[index]
                            DevConsoleRow(entry: entry, inspect: inspect, isWhole: whole.contains(entry.id)) {
                                whole.formSymmetricDifference([entry.id])
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .defaultScrollAnchor(.bottom)
                .frame(maxHeight: 300)
            }

            Divider().overlay(.primary.opacity(0.08))

            HStack(spacing: 8) {
                PopoverActionRow(title: "Open Console", icon: "terminal", action: inspect)
                Toggle("Preserve Log", isOn: Bindable(tab).devKeepsLog)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .fixedSize()
                    .padding(.trailing, 6)
            }
            .padding(6)
        }
        .frame(width: 440)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.2))
            copied = false
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct DevConsoleRow: View {
    let entry: DevMode.Entry
    let inspect: () -> Void
    let isWhole: Bool
    let toggleWhole: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: entry.isRequest ? "network" : entry.isError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(entry.isError ? .red : .yellow)
            Text(entry.text)
                .font(.subheadline.monospaced())
                .lineLimit(isWhole ? nil : 6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if entry.count > 1 {
                Text("×\(entry.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.primary.opacity(0.1)))
            }
            if !entry.source.isEmpty {
                Button(entry.source, action: inspect)
                    .buttonStyle(.plain)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .tooltip("Open Console")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background((entry.isError ? Color.red : .yellow).opacity(0.06))
        .contextMenu {
            Button("Copy") { DevConsolePanel.copy(DevMode.transcript([entry])) }
            Button("Copy Message") { DevConsolePanel.copy(entry.text) }
            Button(isWhole ? "Show Less" : "Show Whole Message", action: toggleWhole)
        }
    }
}

/// the size the page is laid out at: a preset, typed numbers, or the card's own
private struct DevViewportPanel: View {
    let tab: BrowserTab
    @State private var hovering: String?
    @State private var width = 0
    @State private var height = 0
    @State private var breakpoints: [Int] = []
    @State private var query = ""
    @State private var brand: String?
    @State private var kind: Devices.Kind?
    @State private var year: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                field("Width", $width)
                Text("×").foregroundStyle(.secondary)
                field("Height", $height)
                Spacer(minLength: 0)
                Button("Rotate", systemImage: "rotate.right") {
                    tab.devViewport = tab.devViewport.map { CGSize(width: $0.height, height: $0.width) }
                }
                .labelStyle(.iconOnly)
                .disabled(tab.devViewport == nil)
                .tooltip("Rotate")
            }
            .controlSize(.small)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            if !breakpoints.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        Image(systemName: "ruler").font(.callout.weight(.medium)).foregroundStyle(.secondary).frame(width: 16)
                            .accessibilityHidden(true)
                        ForEach(breakpoints, id: \.self) { breakpoint in
                            Button(String(breakpoint)) { tab.devViewport = CGSize(width: breakpoint, height: height) }
                                .monospacedDigit()
                                .tooltip("The page's styles change at \(breakpoint) px wide")
                                .accessibilityLabel("Breakpoint \(breakpoint)")
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .controlSize(.small)
                .padding(.bottom, 4)
            }
            Divider().overlay(.primary.opacity(0.08)).padding(.vertical, 2)
            row("Fit Window", "macwindow", nil)
            ForEach(Devices.all.filter(\.isNewest)) { device($0) }
            Divider().overlay(.primary.opacity(0.08)).padding(.vertical, 2)
            TextField("Search Devices", text: $query)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .padding(.horizontal, 8)
                .padding(.top, 4)
            HStack(spacing: 4) {
                filter("Brand", $brand, Devices.brands) { $0 }
                filter("Kind", $kind, Devices.Kind.allCases, \.title)
                filter("Year", $year, Devices.years) { String($0) }
            }
            .controlSize(.small)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            let found = Devices.matching(query, brand: brand, kind: kind, year: year)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(found) { device($0) }
                }
            }
            .frame(height: 224)
            .overlay { if found.isEmpty { Text("No Devices").font(.callout).foregroundStyle(.secondary) } }
            .accessibilityLabel("All Devices")
        }
        .padding(6)
        .frame(width: 320)
        .onChange(of: tab.devViewport, initial: true) {
            let shown = tab.devViewport ?? tab.webView.frame.size
            (width, height) = (Int(shown.width), Int(shown.height))
        }
        .task { breakpoints = await DevMode.breakpoints(of: tab) }
    }

    private func field(_ title: String, _ value: Binding<Int>) -> some View {
        TextField(title, value: value, format: .number.grouping(.never))
            .textFieldStyle(.roundedBorder)
            .font(.callout.monospacedDigit())
            .multilineTextAlignment(.center)
            .frame(width: 58)
            .accessibilityLabel(title)
            .onSubmit {
                let range = DevMode.viewportRange
                tab.devViewport = CGSize(
                    width: min(max(CGFloat(width), range.lowerBound), range.upperBound),
                    height: min(max(CGFloat(height), range.lowerBound), range.upperBound))
            }
    }

    private func filter<Value: Hashable>(_ title: String, _ value: Binding<Value?>, _ all: [Value], _ name: @escaping (Value) -> String) -> some View {
        Picker(title, selection: value) {
            Text("Any \(title)").tag(Value?.none)
            Divider()
            ForEach(all, id: \.self) { Text(verbatim: name($0)).tag(Value?.some($0)) }
        }
        .labelsHidden()
        .tooltip(title)
    }

    private func device(_ entry: Devices.Entry) -> some View {
        row(entry.name, entry.kind.symbol, entry.size)
            .tooltip("\(entry.brand), \(String(entry.year)), \(entry.ratio.formatted())x pixels\(entry.isComputed ? ", size computed from its screen" : "")")
    }

    private func row(_ title: String, _ symbol: String, _ size: CGSize?) -> some View {
        let picked = tab.devViewport == size || size.map { tab.devViewport == CGSize(width: $0.height, height: $0.width) } == true
        return Button {
            tab.devViewport = size
            if size == nil { tab.devOpen = nil }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.callout.weight(.medium))
                    .frame(width: 16)
                Text(title).font(.body).lineLimit(1)
                Spacer(minLength: 0)
                if let size {
                    Text(verbatim: DevMode.readout(size, scale: 1))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .opacity(picked ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(.primary.opacity(hovering == title ? 0.13 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .animation(Motion.hover, value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 ? title : nil }
    }
}

/// the page's address as a phone on the same network reaches it, to scan or copy
private struct DevPhonePanel: View {
    let url: URL?
    @State private var copied = false
    @State private var link: String?
    @State private var code: CGImage?

    var body: some View {
        VStack(spacing: 10) {
            if let link, let code {
                Image(decorative: code, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 168, height: 168)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .accessibilityLabel("QR code")
                Text(link)
                    .font(.subheadline.monospaced())
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Button(copied ? "Copied" : "Copy Link") {
                        DevConsolePanel.copy(link)
                        copied = true
                    }
                    .controlSize(.small)
                    InfoButton("Your phone must be on this network, and the dev server must listen on all interfaces, not only localhost.")
                }
            } else {
                Text("No network connection")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 220)
        .onChange(of: url, initial: true) {
            link = DevMode.lanURL(for: url, address: DevMode.lanAddress)?.absoluteString
            code = link.flatMap(DevMode.code)
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.2))
            copied = false
        }
    }
}

/// a developer tab's row edge in the sidebar: yellow and black blocks that follow the outline
struct HazardEdge: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .strokeBorder(Color(red: 0.09, green: 0.09, blue: 0.1), lineWidth: Blocks.width)
            Blocks().fill(Color(red: 1, green: 0.8, blue: 0.04))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// every other block of the edge, cut square to it; a whole number of pairs fits the outline
    private struct Blocks: Shape {
        static let width: CGFloat = 2

        func path(in rect: CGRect) -> Path {
            let inset = Self.width / 2
            let line = RoundedRectangle(cornerRadius: Radius.row - inset, style: .continuous)
                .path(in: rect.insetBy(dx: inset, dy: inset))
            var length: CGFloat = 0, first = CGPoint.zero, last = CGPoint.zero
            line.cgPath.flattened(threshold: 0.05).applyWithBlock { element in
                let kind = element.pointee.type
                let point = kind == .closeSubpath ? first : element.pointee.points[0]
                if kind == .moveToPoint { first = point } else { length += hypot(point.x - last.x, point.y - last.y) }
                last = point
            }
            let block = length / (2 * max(2, (length / 10).rounded()))
            return line.strokedPath(StrokeStyle(lineWidth: Self.width, dash: [block, block]))
        }
    }
}
