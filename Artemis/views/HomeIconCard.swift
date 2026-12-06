// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// the Home icon, offered over the window on the visit to artemisbrowser.app that unlocks it
struct HomeIconCard: View {
    let manager: TabManager
    @State private var arrived = false
    private let addons = AppIconAddons.shared
    private let home = LinearGradient(
        colors: [AppIconChoice.home.glyph.light, AppIconChoice.home.glyph.base], startPoint: .top, endPoint: .bottom)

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
                    .font(.system(size: 17, weight: .semibold))
                Text("Now that's loyalty.")
                    .foregroundStyle(.secondary)
                Text("Here, have an app icon 😉")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13))
            .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                CardButton(label: "Not now") { manager.card = nil }
                CardButton(label: "Use it", fill: AnyShapeStyle(home)) {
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
                .font(.system(size: 11))
                .foregroundStyle(addons.failed == .home ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
        }
        .windowCard(manager)
        .onAppear { DispatchQueue.main.async { arrived = true } }
    }
}

/// a capsule on the card's glass: a flat fill, or `fill` for the one to take
struct CardButton: View {
    let label: String
    var fill: AnyShapeStyle? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: fill == nil ? .medium : .semibold))
                .foregroundStyle(fill == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background {
                    if let fill {
                        Capsule().fill(fill).brightness(hovering ? 0.06 : 0)
                    } else {
                        Capsule().fill(.primary.opacity(hovering ? 0.34 : 0.14))
                    }
                }
                .contentShape(Capsule())
                .scaleEffect(hovering ? 1.01 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
    }
}
