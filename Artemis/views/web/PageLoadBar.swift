// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI
import WebKit
import os

/// a page's load progress along its own top edge. lives inside the page's clip,
/// so it takes the card's or pane's corners; reads only its tab, so progress
/// ticks re-run this view alone
struct PageLoadBar: View {
    let tab: BrowserTab
    let accent: Color
    /// the card's top corner radii; a rounded corner holds the bar's end inside its curve
    var leadingCorner: CGFloat = 0
    var trailingCorner: CGFloat = 0

    @State private var fill: Double = 0
    @State private var shown = false
    @State private var reveal: Task<Void, Never>?

    /// a glass space's accent is white, which vanishes over a white page
    static func accent(for appearance: SpaceAppearance) -> Color {
        appearance.fill == .glass ? .accentColor : appearance.accent
    }

    /// a load quicker than this never shows a bar
    static let revealDelay: Duration = .milliseconds(150)

    /// where the bar is heading: nil while idle. finishing runs it to the end;
    /// a stopped load has no tail, so it fades where it stands
    static func target(isLoading: Bool, progress: Double, isFinishing: Bool) -> Double? {
        if isLoading { return max(progress, 0.1) }
        return isFinishing ? 1 : nil
    }

    private var target: Double? {
        Self.target(isLoading: tab.isLoading, progress: tab.progress, isFinishing: tab.isFinishingLoad)
    }

    var body: some View {
        LoadBarTrack(fill: fill, accent: accent, leadingCorner: leadingCorner, trailingCorner: trailingCorner)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(false)
            .onChange(of: target, initial: true) { _, new in update(to: new) }
            .onDisappear { reveal?.cancel() }
            .task(id: shown) { await watch() }
    }

    /// Fin's build: the tab's load trace, logged once if the bar outlasts WebKit's load by 8 s or stays 30 s
    private func watch() async {
        guard let trace = tab.loadTrace else { return }
        tab.traceLoad(shown ? "bar shown" : "bar hidden")
        guard shown else { return }
        let since = ContinuousClock.now
        while (try? await Task.sleep(for: .seconds(1))) != nil {
            let up = ContinuousClock.now - since
            let web = tab.madeWebView
            let over = (web.map { !$0.isLoading || $0.estimatedProgress >= 1 } ?? true) || trace.mainFrameEnded
            guard (over && up >= .seconds(8)) || up >= .seconds(30) else { continue }
            tab.traceLoad("watchdog: bar up \(up.components.seconds) s")
            return trace.dump(page: tab.isPrivate ? "a private tab" : tab.url?.host() ?? "-")
        }
    }

    private func update(to new: Double?) {
        guard let new else {
            reveal?.cancel()
            reveal = nil
            withAnimation(Motion.fade) { shown = false } completion: { if target == nil { fill = 0 } }
            return
        }
        if new < fill || !shown {
            // a reload over the last load's tail starts again from the left; a hidden bar has nothing to animate
            fill = new
        } else {
            withAnimation(Motion.progress) { fill = new }
        }
        if !shown, reveal == nil {
            reveal = Task {
                try? await Task.sleep(for: Self.revealDelay)
                // a task not cancelled is still the current handle
                guard !Task.isCancelled else { return }
                reveal = nil
                guard tab.isLoading else { return }
                withAnimation(Motion.fade) { shown = true }
            }
        }
    }
}

/// the bar at `fill` 0…1 along a page's top; a rounded corner holds its end inside the curve
struct LoadBarTrack: View {
    let fill: Double
    let accent: Color
    var leadingCorner: CGFloat = 0
    var trailingCorner: CGFloat = 0
    private let height: CGFloat = 7

    var body: some View {
        GeometryReader { geo in
            // flush, the leading cap sits past the edge, so the fill starts square
            let lead = leadingCorner > 0 ? nested(leadingCorner) : -height
            let span = geo.size.width - max(lead, 0) - (trailingCorner > 0 ? nested(trailingCorner) : 0)
            // the accent is a plain fill inside the glass: glass alone loses its tint in a window that isn't key
            Capsule().fill(accent).padding(2).glassEffect(.regular, in: .capsule)
                .frame(width: max(span * fill + (lead < 0 ? height : 0), 0), height: height)
                .offset(x: lead)
        }
        .frame(height: height)
        // fills from the page's left edge whichever side the sidebar is on
        .environment(\.layoutDirection, .leftToRight)
    }

    private func nested(_ radius: CGFloat) -> CGFloat { max(radius - height / 2 + 1, 0) }
}

/// Fin's build only: a tab's last 40 load events, for `PageLoadBar`'s watchdog
final class LoadBarTrace {
    static let isOn = Updates.buildChannel == nil
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Artemis", category: "loadbar")
    private static let clock = {
        let format = DateFormatter()
        format.dateFormat = "HH:mm:ss.SSS"
        return format
    }()
    private(set) var lines: [String] = []
    /// the main frame's last navigation finished or failed, and none has started since
    var mainFrameEnded = false

    func append(_ line: String) {
        lines.append("\(Self.clock.string(from: .now)) \(line)")
        if lines.count > 40 { lines.removeFirst() }
    }

    /// to the unified log and ~/Library/Logs/Artemis/artemis-loadbar.log
    func dump(page: String) {
        let text = "load bar stuck on \(page) at \(Date.now)\n" + lines.joined(separator: "\n") + "\n\n"
        Self.log.error("\(text, privacy: .public)")
        let file = AppStorageLocation.devFile("artemis-loadbar", "log")
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
        } else {
            try? Data(text.utf8).write(to: file)
        }
    }
}
