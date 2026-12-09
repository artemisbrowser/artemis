// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// the Home icon, offered over the window on the visit to artemisbrowser.app that unlocks it
struct HomeIconCard: View {
    let manager: TabManager
    @State private var arrived = false
    private let addons = AppIconAddons.shared

    var body: some View {
        VStack(spacing: 14) {
            if let image = AppIconChoice.home.image(dark: AppIconChoice.iconsAreDark) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 112, height: 112)
                    .opacity(addons.fetching.contains(.home) ? 0.5 : 1)
                    .overlay { if addons.fetching.contains(.home) { ProgressView().controlSize(.small) } }
                    .rotationEffect(.degrees(arrived ? 0 : -14))
                    .scaleEffect(arrived ? 1 : 0.6)
                    .animation(Motion.pop.delay(0.06), value: arrived)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 5) {
                Text("Browsing Artemis… on Artemis?!")
                    .font(.title2.weight(.semibold))
                Text("Now that's loyalty.")
                    .foregroundStyle(.secondary)
                Text("Here, have an app icon 😉")
                    .foregroundStyle(.secondary)
            }
            .font(.body)
            .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                CardButton(label: "Not now") { manager.card = nil }
                CardButton(label: "Use it", tint: AppIconChoice.home.glyph.base) {
                    addons.pick(.home) {
                        UserDefaults.standard.set(AppIconChoice.home.rawValue, forKey: AppIconChoice.storageKey)
                        AppIconChoice.apply()
                        manager.card = nil
                    }
                }
                .disabled(addons.fetching.contains(.home))
            }
            Text(
                addons.failed == .home
                    ? "Couldn't download it. Check your connection and try again."
                    : "It's also in Settings › Appearance.")
                .font(.subheadline)
                .foregroundStyle(addons.failed == .home ? AnyShapeStyle(.error) : AnyShapeStyle(.tertiary))
        }
        .windowCard(manager)
        .onAppear { DispatchQueue.main.async { arrived = true } }
    }
}

/// a capsule glass button filling its share of the card's row; `tint` makes it the prominent one to take
struct CardButton: View {
    let label: String
    var tint: Color?
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) { Text(label).frame(maxWidth: .infinity) }
            .buttonBorderShape(.capsule)
            .controlSize(.extraLarge)
        if let tint { button.buttonStyle(.glassProminent).tint(tint) } else { button.buttonStyle(.glass) }
    }
}
