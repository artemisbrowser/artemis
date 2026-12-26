// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// the copies kept of files this launch couldn't read; closing the notice drops those it showed
@Observable
final class DamagedFiles {
    static let shared = DamagedFiles()
    private(set) var kept: [URL] = []

    func add(_ file: URL) {
        if !kept.contains(file) { kept.append(file) }
    }

    /// a clear deleted these copies
    func forget(_ files: [URL]) {
        if !kept.isEmpty { kept.removeAll(where: files.contains) }
    }

    /// a deleted profile's copies went with `folder`
    func forget(under folder: URL) {
        if !kept.isEmpty { kept.removeAll { $0.path.hasPrefix(folder.path + "/") } }
    }

    func close() { kept = [] }
}

/// the sidebar footer's word that a damaged file was kept aside: a click shows the copies in Finder
struct DamagedFilePill: View {
    @Environment(\.chromeInk) private var ink

    var body: some View {
        let files = DamagedFiles.shared.kept
        if !files.isEmpty {
            HStack(spacing: 0) {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting(files)
                    DamagedFiles.shared.close()
                } label: {
                    Label(files.count == 1 ? "Damaged File Kept" : "Damaged Files Kept", systemImage: "doc.badge.ellipsis")
                        .lineLimit(1)
                        .padding(.leading, 12)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .contentShape(.rect)
                }
                .tooltip(
                    files.count == 1
                        ? "One of Artemis's files was damaged, so something may be missing. Click to show the copy it kept."
                        : "\(files.count) of Artemis's files were damaged, so something may be missing. Click to show the copies it kept."
                )
                Button {
                    DamagedFiles.shared.close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 30, height: 28)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Close")
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(ink.opacity(0.9))
            .chromeGlass(in: .capsule, interactive: true)
            .transition(Motion.grow(from: 0.95))
        }
    }
}
