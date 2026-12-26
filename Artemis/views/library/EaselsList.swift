// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import Combine
import SwiftUI

/// the Library's easels: the current profile's, newest edit first
struct EaselsList: View {
    @Environment(TabManager.self) private var tabManager
    let query: String
    /// nil until the folder has been read
    @State private var easels: [EaselInfo]?
    @State private var unreadable: Set<String> = []
    @State private var doomed: EaselInfo?

    /// the add-on posts this as an easel is made, saved or deleted; a run of them is read at most every 2 s
    private static let changes = NotificationCenter.default.publisher(for: Notification.Name("ArtemisEasels.changed"))
        .throttle(for: .seconds(2), scheduler: RunLoop.main, latest: true)
    #if ARTEMIS_LAB
        static var reads = 0
    #endif

    private var folder: URL { EaselPages.folder(of: tabManager.currentProfile) }

    var body: some View {
        let locked = EaselPages.locked()
        let unlocked = easels?.filter { !locked.contains($0.id) }
        let visible = (unlocked ?? []).filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        Group {
            if unlocked?.isEmpty == true {
                LibraryEmptyState(title: "No easels yet", detail: "Choose New Easel from the sidebar's menu" + (Addons.shared.arcEaselImport ? ", or drop the ZIP of Arc's easels here." : "."))
            } else if unlocked != nil, visible.isEmpty {
                LibraryEmptyState(title: "No easels match", detail: "Try a different search.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(visible) { easel in
                            EaselRow(easel: easel, file: unreadable.contains(easel.id) ? folder.appendingPathComponent(easel.id) : nil) { doomed = easel }
                        }
                    }
                    .padding(.horizontal, 6)
                }
            }
        }
        .confirmationDialog(
            "Delete “\(doomed?.name ?? "")”?", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } }), presenting: doomed
        ) { easel in
            Button("Move to Trash", role: .destructive) {
                guard EaselPages.shared.delete(easel.id, in: folder) else {
                    let alert = NSAlert()
                    alert.messageText = "“\(easel.name)” couldn't be moved to the Trash."
                    alert.runModal()
                    return
                }
                easels?.removeAll { $0.id == easel.id }
            }
        } message: { _ in
            Text("Its tabs close. The easel can be put back from the Trash.")
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard Addons.shared.arcEaselImport, let url = urls.first, url.isFileURL else { return false }
            Task { await tabManager.importArcEasels(url) }
            return true
        }
        .task(id: folder) { read() }
        .onReceive(NotificationCenter.default.publisher(for: EaselPages.imported)) { _ in read() }
        .onReceive(Self.changes) { _ in read() }
    }

    private func read() {
        #if ARTEMIS_LAB
            Self.reads += 1
        #endif
        let read = Addons.easels?.easels(in: folder) ?? [], not = EaselPages.unreadable(in: folder, beside: read)
        unreadable = Set(not.map(\.id))
        easels = (read + not).sorted { $0.edited > $1.edited }
    }
}

private struct EaselRow: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    let easel: EaselInfo
    /// an unreadable easel's folder, for the Finder
    let file: URL?
    let trash: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "rectangle.3.group")
                .foregroundStyle(ink.opacity(0.7))
                .frame(width: 18)
            Text(easel.name)
                .lineLimit(1)
                .foregroundStyle(ink.opacity(0.9))
            Spacer(minLength: 4)
            Text(easel.edited, format: .relative(presentation: .named))
                .font(.subheadline)
                .foregroundStyle(ink.opacity(0.45))
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background(RowHighlight(opacity: isHovering ? 0.09 : 0))
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .animation(Motion.hover, value: isHovering)
        .onHover { isHovering = $0 }
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.return, .space]) { _ in
            tabManager.openEasel(easel.id)
            return .handled
        }
        .onTapGesture { tabManager.openEasel(easel.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tabManager.openEasel(easel.id) }
        .contextMenu {
            Group {
                if let file {
                    Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                } else {
                    Button("Open", systemImage: "arrow.up.right") { tabManager.openEasel(easel.id) }
                }
                Divider()
                Button("Delete…", systemImage: "trash", role: .destructive, action: trash)
            }
            .labelStyle(.titleAndIcon)
        }
    }
}
