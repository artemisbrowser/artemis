// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the Library's captures: Artemis's own and, when allowed, macOS screenshots, as a grid that
/// follows both folders while it is on screen
struct CapturesList: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    let query: String
    @AppStorage(CaptureLibrary.showsScreenshotsKey) private var showsScreenshots = true
    /// nil until the folders have been read
    @State private var files: [CaptureFile]?

    private var unlocked: [CaptureFile]? { files.map(CaptureSpaces.unlocked) }

    private var visible: [CaptureFile] {
        (unlocked ?? []).filter { file in
            query.isEmpty
                || [file.url.lastPathComponent, file.source?.host() ?? ""].contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        Group {
            if unlocked?.isEmpty == true {
                LibraryEmptyState(title: "No captures yet", detail: "Press ⇧⌘2 on any page to take one.")
            } else if files != nil, visible.isEmpty {
                LibraryEmptyState(title: "No captures match", detail: "Try a different search.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(LibrarySidebar.grouped(visible, by: \.date), id: \.0) { label, captures in
                            Text(label)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(ink.opacity(0.55))
                                .padding(.horizontal, 9)
                                .padding(.top, 10)
                                .padding(.bottom, 4)
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                                ForEach(captures) { capture in
                                    CaptureTile(capture: capture) {
                                        if let source = capture.source { tabManager.openFromLibrary(source) }
                                    }
                                }
                            }
                            .padding(.horizontal, 5)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .task(id: showsScreenshots) {
            files = await CaptureLibrary.load()
            for await _ in CaptureLibrary.changes(in: CaptureLibrary.watched) { files = await CaptureLibrary.load() }
        }
    }
}

/// one capture: opens in the editor on click, drags out as its file
private struct CaptureTile: View {
    @Environment(\.chromeInk) private var ink
    let capture: CaptureFile
    let openSource: () -> Void
    @State private var thumbnail: CGImage?
    @State private var isHovering = false

    private func copy() {
        if let data = try? Data(contentsOf: capture.url) { CaptureLibrary.copy(data) }
    }

    private func edit() {
        Addons.capture?.show(capture.url, source: capture.source, isScreenshot: capture.isScreenshot)
    }

    private func trash() { FileNotice.trash(capture.url) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                shape.fill(ink.opacity(0.07))
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 2)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: Radius.glyph, style: .continuous))
                        .padding(6)
                        .transition(.opacity)
                }
            }
            .frame(height: 92)
            .overlay(alignment: .topTrailing) {
                if isHovering {
                    HStack(spacing: 2) {
                        HoverIconButton("doc.on.doc", size: 11, boxSize: 22, action: copy).tooltip("Copy")
                        HoverIconButton("trash", size: 11, boxSize: 22, action: trash).tooltip("Move to Trash")
                    }
                    .padding(2)
                    .chromeGlass(in: .capsule)
                    .padding(4)
                    .transition(.opacity)
                }
            }
            Text(capture.source?.host() ?? (capture.isScreenshot ? "Screenshot" : capture.url.deletingPathExtension().lastPathComponent))
                .font(.subheadline)
                .lineLimit(1)
                .foregroundStyle(ink.opacity(0.55))
                .padding(.horizontal, 3)
        }
        .padding(4)
        .background(RowHighlight(opacity: isHovering ? 0.09 : 0))
        .contentShape(shape)
        .animation(Motion.hover, value: isHovering)
        .animation(Motion.fade, value: thumbnail == nil)
        .onHover { isHovering = $0 }
        .focusable(interactions: .activate)
        .onKeyPress(keys: [.return, .space]) { _ in
            edit()
            return .handled
        }
        .onTapGesture { edit() }
        .onDrag { NSItemProvider(contentsOf: capture.url) ?? NSItemProvider() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(capture.url.lastPathComponent)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { edit() }
        .contextMenu {
            Group {
                Button("Copy", systemImage: "doc.on.doc", action: copy)
                if capture.source != nil { Button("Open Page", systemImage: "arrow.up.right", action: openSource) }
                Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([capture.url]) }
                Divider()
                Button("Move to Trash", systemImage: "trash", role: .destructive, action: trash)
            }
            .labelStyle(.titleAndIcon)
        }
        .task(id: capture) { thumbnail = await CaptureLibrary.thumbnail(of: capture.url, side: 360) }
    }
}
