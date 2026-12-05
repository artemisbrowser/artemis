// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit

/// concealed, auto-clearing clipboard helper for payment card fields
@MainActor
enum CardClipboard {
    static let clearDelay: Duration = .seconds(30)

    /// copies `text` to `pasteboard` marked concealed and transient, then clears it after `delay`
    /// only if `changeCount` is still unchanged
    @discardableResult
    static func copy(
        _ text: String, to pasteboard: NSPasteboard = .general, clearAfter delay: Duration = clearDelay
    ) -> Int {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(text, forType: .string)
        pasteboard.setString("", forType: .concealed)
        pasteboard.setString("", forType: .transient)
        let copied = pasteboard.changeCount
        Task {
            try? await Task.sleep(for: delay)
            clearIfUnchanged(pasteboard, expectedChangeCount: copied)
        }
        return copied
    }

    /// clears `pasteboard` only when nothing else has been copied since `expectedChangeCount`
    static func clearIfUnchanged(_ pasteboard: NSPasteboard, expectedChangeCount: Int) {
        guard pasteboard.changeCount == expectedChangeCount else { return }
        pasteboard.clearContents()
    }
}
