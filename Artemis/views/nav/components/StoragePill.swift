// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// whether saves are failing now; `AppStorageLocation` and the Easels add-on each retry their own, a capture's at `retry`
@Observable
final class StorageNotice {
    static let shared = StorageNotice()
    /// set by `AppStorageLocation`
    var failure: AppStorageLocation.SaveFailure?
    private var easels: AppStorageLocation.SaveFailure?
    private var captures: AppStorageLocation.SaveFailure?
    var addons: AppStorageLocation.SaveFailure? { captures == .diskFull ? captures : easels ?? captures }
    var shown: AppStorageLocation.SaveFailure? { failure ?? addons }

    private init() {
        for (name, failure) in [("ArtemisEasels.saves", \StorageNotice.easels), ("ArtemisCapture.saves", \.captures)] {
            NotificationCenter.default.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { [weak self] note in
                let reason = note.userInfo?["failure"] as? String
                MainActor.assumeIsolated { self?[keyPath: failure] = reason.map { $0 == "disk full" ? .diskFull : .other } }
            }
        }
    }

    func retry() {
        AppStorageLocation.enqueueDurable { AppStorageLocation.retryUnsaved() }
        if easels != nil { Addons.easels?.flushAll() }
        if captures != nil { Addons.capture?.flushAll() }
    }
}

/// the sidebar footer's word that saves are failing, up from the first failed save until every one has landed
struct StoragePill: View {
    @Environment(\.chromeInk) private var ink

    var body: some View {
        if let failure = StorageNotice.shared.shown {
            let isDiskFull = failure == .diskFull
            Button {
                if isDiskFull {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!)
                } else {
                    StorageNotice.shared.retry()
                }
            } label: {
                Label(isDiskFull ? "Disk Full" : "Can’t Save Changes", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ink.opacity(0.9))
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .chromeGlass(in: .capsule, interactive: true)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .tooltip(
                isDiskFull
                    ? "Changes aren’t being saved. Click to open Storage settings."
                    : "Changes aren’t being saved. Click to try again."
            )
            .transition(Motion.grow(from: 0.95))
            // space is freed in another app
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                StorageNotice.shared.retry()
            }
        }
    }
}
