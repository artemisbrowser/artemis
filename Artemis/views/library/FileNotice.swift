// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit

/// what the Library says when a file can't be used as asked
@MainActor enum FileNotice {
    /// replaced by a self-test; shown once the click that asked is over
    static var say: (_ message: String, _ detail: String) -> Void = { message, detail in
        Task {
            let alert = NSAlert()
            alert.messageText = message
            alert.informativeText = detail
            alert.runModal()
        }
    }

    /// `act` with a file still on disk; one that has gone is said to have
    static func use(_ file: URL, _ act: (URL) -> Void) {
        guard FileManager.default.fileExists(atPath: file.path) else {
            return say("“\(file.lastPathComponent)” couldn't be found.", "It may have been moved or deleted.")
        }
        act(file)
    }

    static func trash(_ file: URL) {
        use(file) {
            guard (try? FileManager.default.trashItem(at: $0, resultingItemURL: nil)) == nil else { return }
            say("“\($0.lastPathComponent)” couldn't be moved to the Trash.", "")
        }
    }

    static func open(_ file: URL) { use(file) { NSWorkspace.shared.open($0) } }
    static func reveal(_ file: URL) { use(file) { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }
}
