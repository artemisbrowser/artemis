// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// how often `kind` asks the device owner; a looser choice needs a check first, and Never a confirm
struct UnlockPicker: View {
    let kind: OwnerUnlock.Kind
    let info: String
    @AppStorage private var policy: UnlockPolicy

    init(_ kind: OwnerUnlock.Kind, info: String) {
        self.kind = kind
        self.info = info
        _policy = AppStorage(wrappedValue: kind.standard, kind.key)
    }

    var body: some View {
        SettingsPopUp(
            title: kind.name.capitalized, info: info,
            selection: Binding(get: { shown }, set: { choice in Task<Void, Never> { await choose(choice) } }),
            options: options.map { ($0, $0.title) })
    }

    private var shown: UnlockPolicy { policy }
    private var options: [UnlockPolicy] { UnlockPolicy.allCases }

    private func choose(_ choice: UnlockPolicy) async {
        guard choice.isLooser(than: policy) else { return policy = choice }
        if choice == .never {
            let alert = NSAlert()
            alert.messageText = "Never ask before using your \(kind.name)?"
            alert.informativeText = "Anyone using this Mac could use your saved \(kind.name)."
            alert.addButton(withTitle: "Never Ask")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        guard await OwnerUnlock.authenticate(kind, "ask less often before using your \(kind.name)") else { return }
        policy = choice
    }
}
