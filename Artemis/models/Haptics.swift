// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit

/// trackpad taps for the sidebar's physical moments, each behind its own switch in Settings.
/// the trackpad plays them only while a finger is on it
enum Haptics {
    static let reorderKey = "hapticsReorder"
    static let spaceSwitchKey = "hapticsSpaceSwitch"
    static let resizeStepKey = "hapticsResizeStep"

    #if ARTEMIS_LAB
        static var played: [String] = []
    #endif

    /// a dragged tab's landing spot moved
    static func reorder() { tap(reorderKey, .alignment) }

    /// a swipe reached the point where letting go switches space
    static func spaceSwitch() { tap(spaceSwitchKey, .levelChange) }

    /// a stepped resize aims at its next width
    static func resizeStep() { tap(resizeStepKey, .alignment) }

    private static func tap(_ key: String, _ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard UserDefaults.standard.object(forKey: key) as? Bool ?? true else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        #if ARTEMIS_LAB
            played.append(key)
        #endif
    }
}
