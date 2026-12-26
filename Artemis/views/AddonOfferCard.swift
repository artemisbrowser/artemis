// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import SwiftUI

/// offered over the window when a missing add-on's shortcut or ⌘T action is used; once added, the
/// add-on's first command runs on the page, as the shortcut would have
struct AddonOfferCard: View {
    let manager: TabManager
    let id: Addons.ID
    @State private var addons = Addons.shared

    var body: some View {
        let adding = addons.installing.contains(id)
        let gone = Addons.withdrawn(id)
        VStack(spacing: 14) {
            AddonScreenshot(id: id, radius: GiftTicket.radius)
            VStack(spacing: 5) {
                Text("Add \(id.title)?")
                    .font(.title2.weight(.semibold))
                Text(id.detail)
                    .foregroundStyle(.secondary)
            }
            .font(.body)
            .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                CardButton(label: "Not now") { manager.card = nil }
                CardButton(label: adding ? "Adding…" : "Add", tint: .accentColor) {
                    Task {
                        await addons.install(id)
                        guard addons.installed.contains(id), manager.card == .addon(id) else { return }
                        manager.card = nil
                        if id == .agent { manager.showAgent() }
                        if id == .intelligence { SettingsView.open(.addon(.intelligence)) }
                        if id == .easels { manager.newEasel() }
                        if id == .capture, let tab = manager.unlockedContentTab, tab.url != nil { Addons.capture?.pick(on: tab.webView) }
                        if let tab = manager.unlockedContentTab, tab.url != nil,
                            let command = AddonPlugins.shared.commands.first(where: { $0.owner == id })
                        {
                            command.command.run(tab.webView)
                        }
                    }
                }
                .disabled(adding || gone)
            }
            Text(gone ? "Not available right now." : addons.failure(id) ?? footnote)
                .font(.subheadline)
                .foregroundStyle(addons.failed[id] != nil ? AnyShapeStyle(.error) : AnyShapeStyle(.tertiary))
        }
        .windowCard(manager)
        .onDisappear { addons.forgive(id) }
    }

    private var footnote: String {
        let remove = "Remove it any time in Settings › Add-ons."
        return id.isBuiltIn ? remove : "\(id.footnote). \(remove)"
    }
}
