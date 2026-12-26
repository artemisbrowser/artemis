// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import os

/// what a quit would lose or leave behind, and the words that ask about it
nonisolated struct UnsavedAtQuit {
    /// why something couldn't be written; nil when everything was
    var failure: AppStorageLocation.SaveFailure?
    /// changes are lost
    var changes = false
    /// a store on disk still holds what was cleared from it
    var cleared = false

    var isNothing: Bool { !changes && !cleared }

    /// saves and erases what is still owed, waited on for at most 2 s in all: the add-ons' own limits add up to that,
    /// and the app's stores and page text run beside them
    @MainActor static func afterTrying() -> UnsavedAtQuit {
        // listening before the add-ons post
        let notice = StorageNotice.shared
        let beside = DispatchGroup(), unsaved = OSAllocatedUnfairLock(initialState: UnsavedAtQuit())
        DispatchQueue.global(qos: .userInitiated).async(group: beside) {
            let files = AppStorageLocation.unsavedNow()
            unsaved.withLock { ($0.failure, $0.changes, $0.cleared) = files }
        }
        DispatchQueue.global(qos: .userInitiated).async(group: beside) {
            FullTextIndex.settleNow()
        }
        Addons.capture?.flushAll()
        Addons.easels?.flushAll()
        beside.wait()
        var left = unsaved.withLock { $0 }
        if let addons = notice.addons {
            left.failure = addons == .diskFull ? addons : left.failure ?? addons
            left.changes = true
        }
        return left
    }

    var title: String {
        if changes { return "Some changes couldn't be saved" }
        return "Some things you cleared couldn't be erased"
    }

    var message: String {
        let isFull = failure == .diskFull
        var lines = [isFull ? "Your disk is full." : "Artemis couldn't write to disk."]
        if changes {
            lines.append(isFull ? "If you quit now, changes made since it filled up will be lost." : "If you quit now, recent changes will be lost.")
        }
        if cleared {
            lines.append(changes ? "What you cleared will be back too." : "If you quit now, what you cleared will be back next time, and changes since then may be lost.")
        }
        return lines.joined(separator: " ")
    }
}
