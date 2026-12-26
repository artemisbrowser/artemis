// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import SwiftUI

/// Capture to Easel…: a hint over the page while the picker runs in it, then a panel over the window
struct EaselCaptureOverlay: View {
    @Environment(TabManager.self) private var tabManager

    var body: some View {
        if let draft = tabManager.easelCaptureDraft {
            Group {
                if draft.isPicking {
                    Text("Click the part to capture. ↑ widens. Esc cancels.")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 14)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                } else {
                    ZStack {
                        Color.black.opacity(0.25)
                            .contentShape(Rectangle())
                            .onTapGesture { tabManager.endEaselCapture() }
                        EaselCaptureSheet(draft: draft)
                            .offset(y: -20)
                    }
                }
            }
            // read only while a capture runs: the shown tab changing by any route ends it
            .onChange(of: tabManager.unlockedContentTab?.id) { _, id in
                if let draft = tabManager.easelCaptureDraft, draft.tab.id != id { tabManager.endEaselCapture() }
            }
        }
    }
}

private struct EaselCaptureSheet: View {
    @Environment(TabManager.self) private var tabManager
    @Bindable var draft: EaselCaptureDraft

    private static let intervals: [(TimeInterval, String)] = [
        (900, "Every 15 Minutes"), (3600, "Every Hour"), (86400, "Every Day"), (0, "Only When Asked"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Capture to Easel")
                    .font(.title3.weight(.semibold))
                Text(draft.tab.displayTitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 8) {
                Image(systemName: "viewfinder")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(draft.pick?.name ?? "")
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("Pick Again…") { tabManager.pickEaselPart() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
            .padding(10)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: Radius.field, style: .continuous))

            GlassSegments(title: "Kind", selection: $draft.live, options: [(false, "Still"), (true, "Live")], width: nil)
                .tooltip("A live capture is taken again while its easel is open")

            Picker("Easel", selection: $draft.easel) {
                Text("New Easel").tag(String?.none)
                if !draft.easels.isEmpty { Divider() }
                ForEach(draft.easels) { Text($0.name).tag(Optional($0.id)) }
            }
            .pickerStyle(.menu)
            .fixedSize()

            if draft.live {
                Picker("Refresh", selection: $draft.every) {
                    ForEach(Self.intervals, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .transition(.opacity)
            }

            HStack {
                Button("Cancel") { tabManager.endEaselCapture() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add") { Task { await tabManager.addToEasel() } }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 2)
        }
        .padding(18)
        .frame(width: 400)
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
        .animation(Motion.panel, value: draft.live)
    }
}
