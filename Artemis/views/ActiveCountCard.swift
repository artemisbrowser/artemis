// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// asks once whether this Mac counts as active, with the switch on; only Done keeps the answer, so a
/// card closed any other way leaves the Mac uncounted
struct ActiveCountCard: View {
    let manager: TabManager
    var defaults = UserDefaults.standard
    @State private var counts = true
    /// with the card's backing, at least 4.5:1 over any page
    private static let ink = Color.primary.opacity(0.8)

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 80, height: 80)
                .accessibilityHidden(true)
            VStack(spacing: 5) {
                Text("How many Macs use Artemis?")
                    .font(.title2.weight(.semibold))
                Text(
                    "There’s no account and no tracking, so there’s no way to tell. Once a day, Artemis can send its version, its channel and whether it’s the first time this week or month. No ID, nothing about your browsing, and we don’t store your IP address."
                )
                .foregroundStyle(Self.ink)
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(.body)
            .multilineTextAlignment(.center)
            Toggle(isOn: $counts) { Text(ActiveCount.title).frame(maxWidth: .infinity, alignment: .leading) }
                .toggleStyle(.switch)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.primary.opacity(0.06), in: .rect(cornerRadius: Radius.row))
            CardButton(label: "Done", tint: .accentColor) {
                defaults.set(counts, forKey: ActiveCount.enabledKey)
                manager.card = nil
            }
            Text("Change it any time in Settings › About.")
                .font(.subheadline)
                .foregroundStyle(Self.ink)
        }
        .windowCard(manager, backing: Color(nsColor: .windowBackgroundColor).opacity(0.7))
        // the ⌘T bar a blank tab opens with waits for the card
        .onDisappear { manager.openNewTabBarIfBlank() }
    }
}
