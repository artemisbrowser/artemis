// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// profiles whose pages load without the proxy an extension asked for; `ExtensionProxyBridge` sets it
@Observable
final class ProxyNotice {
    enum Reason: Equatable {
        /// the saved settings can't be read, so not even whose they are is known
        case unread
        /// the extension by this id set a proxy Artemis has no way to use
        case unusable(String)
    }

    static let shared = ProxyNotice()
    var reasons: [Profile.ID: Reason] = [:]

    /// the extension's name, when it is known whose proxy is not in use, and why; nil when no extension
    /// running in these pages could own the proxy
    func notice(in profile: Profile.ID, incognito: Bool) -> (name: String?, detail: String)? {
        guard let reason = reasons[profile], ExtensionManager.shared.isMasterEnabled else { return nil }
        let askers = ExtensionManager.shared.installed.filter {
            $0.profiles.contains(profile) && (!incognito || $0.allowsIncognito) && $0.canSetProxy
        }
        switch reason {
        case .unread:
            guard let first = askers.first else { return nil }
            guard askers.count == 1 else {
                return (nil, "Artemis couldn’t read an extension’s proxy settings, so pages load without its proxy. Connect again in the extension.")
            }
            return (first.name, "Artemis couldn’t read \(first.name)’s settings, so pages load without it. Connect again in the extension.")
        case .unusable(let id):
            guard let name = askers.first(where: { $0.id == id })?.name else { return nil }
            return (name, "Artemis can’t use the settings \(name) chose, so pages load without it. Try another server or mode in the extension.")
        }
    }
}

/// the sidebar footer's word that pages load without an extension's proxy, up until it sets one that works
struct ProxyPill: View {
    @Environment(\.chromeInk) private var ink
    @Environment(TabManager.self) private var tabManager
    /// over the page a backing keeps the text at 4.5:1 or more on any colour
    var isOverPage = false

    var body: some View {
        if let (name, detail) = ProxyNotice.shared.notice(in: tabManager.currentProfile.id, incognito: tabManager.kind == .incognito) {
            Button { SettingsSpotlight.shared.reveal(.installedExtensions) } label: {
                HStack(spacing: 0) {
                    Image(systemName: "exclamationmark.triangle.fill").padding(.trailing, 6)
                    Text(name ?? "VPN or Proxy").truncationMode(.middle)
                    Text(" Isn’t Working").fixedSize()
                }
                .lineLimit(1)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(0.9))
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background {
                    if isOverPage {
                        Capsule().fill((ChromeGlassScheme.scheme(under: ink) == .dark ? Color.black : .white).opacity(0.6))
                    }
                }
                .chromeGlass(in: .capsule, interactive: true)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .tooltip(detail)
            .accessibilityLabel("\(name ?? "VPN or Proxy") Isn’t Working")
            .accessibilityValue(detail)
            .transition(Motion.grow(from: 0.95))
        }
    }
}
