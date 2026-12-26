// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// which corner the Peek's floating control stack sits in
enum PeekControlsCorner: String, CaseIterable, Identifiable {
    case topTrailing, topLeading, bottomTrailing, bottomLeading

    var id: String { rawValue }

    var label: String {
        switch self {
        case .topTrailing: return "Top Right"
        case .topLeading: return "Top Left"
        case .bottomTrailing: return "Bottom Right"
        case .bottomLeading: return "Bottom Left"
        }
    }

    var alignment: Alignment {
        switch self {
        case .topTrailing: return .topTrailing
        case .topLeading: return .topLeading
        case .bottomTrailing: return .bottomTrailing
        case .bottomLeading: return .bottomLeading
        }
    }

    static let storageKey = "peekControlsCorner"
}

/// a floating preview of a ⇧-clicked link over the current page. the preview
/// (`TabManager.peekTab`) is born in the current space's container, so logins carry
struct PeekView: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.colorScheme) private var scheme
    @AppStorage(PeekControlsCorner.storageKey) private var cornerRaw = PeekControlsCorner.topTrailing.rawValue
    let tab: BrowserTab
    @State private var escMonitor: Any?
    @State private var isGrown = false

    private var corner: PeekControlsCorner { PeekControlsCorner(rawValue: cornerRaw) ?? .topTrailing }

    var body: some View {
        ZStack {
            // a click anywhere off the panel dismisses
            Color.black.opacity(0.32)
                .contentShape(Rectangle())
                .onTapGesture { tabManager.closePeek() }

            panel
                .frame(maxWidth: 1120, maxHeight: 820)
                .padding(56)
                .scaleEffect(isGrown || Motion.reduceMotion ? 1 : 0.97)
        }
        // the scrim only fades: scaled with the panel, its edges would show sliding in
        .transition(.opacity)
        .onAppear { withAnimation(Motion.fade) { isGrown = true } }
        .onAppear { startEscMonitor() }
        .onDisappear { stopEscMonitor() }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            origin
            ZStack {
                WebViewContainer(tab: tab)
                    // a container rebuild (new web view, same tab) re-mounts the host
                    .id("\(tab.id)#\(tab.webViewGeneration)")
                    .opacity(tab.loadError == nil ? 1 : 0)
                if tab.loadError != nil { ErrorPage(tab: tab) }
            }
            .overlay(alignment: .topTrailing) {
                if tabManager.isFindBarVisible { FindBar(tab: tab) }
            }
            .pageQuestions(permission: tabManager.peekPermissionRequest, fill: tabManager.peekAgentFill)
            .pageDialog(for: tab)
        }
        .background(Color(white: scheme == .dark ? 0.1 : 0.9))
        .clipShape(RoundedRectangle(cornerRadius: Radius.window, style: .continuous))
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.window))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.window, style: .continuous)
                .strokeBorder(.contrast.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.4), radius: 30, y: 12)
        .overlay(alignment: corner.alignment) {
            controls.offset(controlsOffset)
        }
    }

    /// whose page this is, as the address pill would say it; drawn outside the page
    private var origin: some View {
        let notSecure = UrlField.warnsNotSecure(tab)
        let site = UrlField.displayText(for: tab)
        return HStack(spacing: 4) {
            if notSecure {
                Image(systemName: "exclamationmark.triangle.fill")
                Text("Not Secure ·").fixedSize()
            }
            Text(site).lineLimit(1).truncationMode(.head)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.contrast.opacity(0.6))
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(notSecure ? "Not Secure, \(site)" : site)
    }

    private var controls: some View {
        // SwiftUI's hover responders keep a dismissed Peek's buttons, so their actions hold no page
        VStack(spacing: 8) {
            PeekControlButton(symbol: "xmark", help: "Close", keys: ["esc"]) { [tabManager] in
                tabManager.closePeek()
            }
            PeekControlButton(symbol: "rectangle.stack.badge.plus", help: "Open as a tab") { [tabManager] in
                tabManager.promotePeek()
            }
            PeekControlButton(symbol: "rectangle.split.2x1", help: "Split with the current tab") { [tabManager] in
                tabManager.splitPeekWithCurrent()
            }
        }
    }

    /// pushes the control stack outside the panel; the overlay alignment anchors it vertically
    private var controlsOffset: CGSize {
        let dx: CGFloat = 42  // button (30) + gap, clears the panel edge
        switch corner {
        case .topTrailing, .bottomTrailing: return CGSize(width: dx, height: 0)
        case .topLeading, .bottomLeading: return CGSize(width: -dx, height: 0)
        }
    }

    /// a local key monitor: SwiftUI key handling never sees keys over a WKWebView. it
    /// sees every window's keys, leaves Esc to a page dialog or an IME composition, and closes the find bar first
    private func startEscMonitor() {
        stopEscMonitor()
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak tabManager, weak tab] event in
            guard event.keyCode == 53, !PointerLock.isHeld,  // Esc
                let tabManager, let tab,
                let window = event.window, BrowserWindows.shared.manager(for: window) === tabManager,
                tab.pendingDialog == nil,
                (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true
            else { return event }
            if tabManager.isFindBarVisible {
                tabManager.isFindBarVisible = false
            } else {
                tabManager.closePeek()
            }
            return nil
        }
    }

    private func stopEscMonitor() {
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        escMonitor = nil
    }
}

/// a single liquid-glass round button in the Peek control stack
private struct PeekControlButton: View {
    let symbol: String
    let help: String
    var keys: [String] = []
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white.opacity(isHovering ? 1 : 0.8))
                .frame(width: 30, height: 30)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .tooltip(help, keys: keys)
    }
}
