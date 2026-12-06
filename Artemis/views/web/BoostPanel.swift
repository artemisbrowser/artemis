// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// the Boost panel on the window edge opposite the sidebar: the page stays live beside it, so every
/// change shows at once
struct BoostPanel: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    @State private var store = BoostStore.shared
    /// stays up while the panel slides away, then lets go of its views
    @State private var isMounted = false
    @State private var isEverySite = false
    @State private var reviewing: Boost?
    @AppStorage(BoostInjection.enabledKey) private var boostsOn = true

    /// the open page's site, when it can hold a Boost
    private var pageSite: String? { BoostStore.site(of: tabManager.selectedTab?.url) }
    private var site: String? { isEverySite || pageSite == nil ? Boost.everySite : pageSite }
    /// the stored Boost, or the one the first change will store
    private var boost: Boost { site.flatMap(store.covering) ?? Boost(host: site ?? Boost.everySite) }

    var body: some View {
        Group {
            if isMounted {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            switch tabManager.boostPane {
                            case .style: BoostStylePane(boost: boost, change: turningOn)
                            case .zap: BoostZapPane(boost: boost, change: change)
                            case .code: BoostCodePane(boost: boost, change: change) { reviewing = boost }.id(boost.host)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                    }
                    .scrollIndicators(.never)
                }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(ink)
        .task(id: tabManager.isBoostPanelVisible) {
            guard !tabManager.isBoostPanelVisible else { return isMounted = true }
            try? await Task.sleep(for: .seconds(Motion.sidebarSpring.settlingDuration))
            if !Task.isCancelled { isMounted = false }
        }
        .sheet(item: $reviewing) { boost in
            BoostReview(boost: boost) { reviewing = nil }
        }
        .onChange(of: BoostInjection.isAvailable) { _, available in
            if !available { tabManager.isBoostPanelVisible = false }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Boost")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                scopeMenu
                Spacer(minLength: 0)
                Toggle("On", isOn: Binding { boost.isEnabled } set: { on in change { $0.isEnabled = on } })
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .tooltip(boost.isEnabled ? "Turn this Boost off" : "Turn this Boost on")
                    .accessibilityLabel("Boost on")
                    .padding(.horizontal, 8)
                    .frame(height: SidebarMetrics.glassSide)
                    .chromeGlass(in: .capsule, interactive: true)
                HoverIconButton("xmark", size: 12, standalone: true) { tabManager.isBoostPanelVisible = false }
                    .tooltip("Hide")
                    .accessibilityLabel("Hide")
            }
            paneSwitch
            notice
        }
        .padding(.horizontal, 14)
        .padding(.top, BrowserToolbar.top)
        .padding(.bottom, 14)
    }

    private var paneSwitch: some View {
        GlassSwitch(
            label: "Section", options: BoostPane.allCases.map { ($0, $0.rawValue) },
            selection: Binding { tabManager.boostPane } set: { tabManager.boostPane = $0 }
        )
        .frame(maxWidth: .infinity)
    }

    /// which site the panel edits, and the Boost-wide choices that don't need a row of their own
    private var scopeMenu: some View {
        Menu {
            if let pageSite {
                Picker("Applies to", selection: $isEverySite) {
                    Label(pageSite, systemImage: "safari").tag(false)
                    Label("Every Site", systemImage: "globe").tag(true)
                }
                .pickerStyle(.inline)
                Divider()
            }
            if boost.host != Boost.everySite {
                let profile = boost.profile.flatMap(BrowserCore.shared.profile) ?? tabManager.currentProfile
                Toggle(
                    "Only in \(profile.name)",
                    isOn: Binding { boost.profile != nil } set: { only in change { $0.profile = only ? profile.id : nil } })
            }
            Button("Reset Style", role: .destructive) { change { $0.style = nil } }
                .disabled(boost.style == nil)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: boost.host == Boost.everySite ? "globe" : "safari")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ink.opacity(0.7))
                Text(boost.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.5))
            }
            .padding(.horizontal, 10)
            .frame(height: SidebarMetrics.glassSide)
            .chromeGlass(in: .capsule, interactive: true)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Boost for \(boost.title)")
    }

    /// why what the panel changes doesn't reach the open page
    @ViewBuilder private var notice: some View {
        let profile = tabManager.selectedTab?.loginProfile ?? tabManager.currentProfile.id
        if !boostsOn {
            HStack {
                Text("Boosts are off.").font(.system(size: 12))
                Spacer(minLength: 0)
                Button("Turn On") {
                    boostsOn = true
                    BoostInjection.refresh()
                }
                .buttonStyle(.glass)
                .modifier(ChromeGlassScheme())
            }
        } else if !boost.reaches(profile) {
            Text("Only in \(boost.profile.flatMap(BrowserCore.shared.profile)?.name ?? "another profile"), so not on this page.")
                .font(.system(size: 12))
                .foregroundStyle(ink.opacity(0.6))
        }
    }

    /// a Boost made from an incognito page stays in memory
    private func change(saving: Bool = true, _ edit: (inout Boost) -> Void) {
        store.edit(boost, saving: saving, unsaved: tabManager.selectedTab?.isPrivate == true, edit)
    }

    /// a style change shows at once, so it turns the Boost on
    private func turningOn(saving: Bool, _ edit: (inout Boost) -> Void) {
        change(saving: saving) {
            edit(&$0)
            $0.isEnabled = true
        }
    }
}

typealias BoostChange = (_ saving: Bool, _ edit: (inout Boost) -> Void) -> Void

enum BoostPane: String, CaseIterable {
    case style = "Style"
    case zap = "Zap"
    case code = "Code"
}

extension BoostStore {
    /// stores `boost` with `edit` made. what the owner changes by hand keeps an approval the Boost
    /// already had; a preview skips the disk until the change that ends it
    func edit(_ boost: Boost, saving: Bool = true, unsaved: Bool = false, _ edit: (inout Boost) -> Void) {
        var new = boost
        edit(&new)
        let keepsTrust = BoostInjection.isTrusted(boost)
        put(new, saving: saving, unsaved: unsaved)
        if keepsTrust, let stored = boosts.first(where: { $0.id == new.id }) { BoostInjection.trust(stored) }
    }

    /// the host a Boost for `url`'s site is kept under
    static func site(of url: URL?) -> String? {
        guard let url, url.scheme == "https" || url.scheme == "http", var host = url.host()?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return isUsable(host: host) ? host : nil
    }

    /// the Boost that applies on `site`, the closest host first
    func covering(_ site: String) -> Boost? {
        boosts.filter { $0.host == site || site != Boost.everySite && site.hasSuffix("." + $0.host) }
            .max { $0.host.count < $1.host.count }
    }
}

/// Zap: pick elements to hide, and put back what was hidden
private struct BoostZapPane: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    let boost: Boost
    let change: BoostChange

    var body: some View {
        if tabManager.isZapping {
            HStack {
                Text("Click what to hide. ↑ takes in more, Esc finishes.")
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Done") { tabManager.endZap() }
                    .buttonStyle(.glass)
                    .modifier(ChromeGlassScheme())
            }
        } else {
            HStack {
                Button(boost.host == Boost.everySite ? "Hide on Every Site" : "Hide on This Site") {
                    tabManager.zap(host: boost.host)
                }
                    .tooltip("Stays hidden on every visit")
                Button("Hide Until Reload") { tabManager.zap(keep: false) }
                    .tooltip("Hidden on this page only, back when it reloads")
            }
            .buttonStyle(.glass)
            .modifier(ChromeGlassScheme())
            .disabled(BoostStore.site(of: tabManager.selectedTab?.url) == nil)
        }
        let zaps = boost.zaps ?? []
        if zaps.isEmpty {
            Text("Nothing is hidden here.")
                .font(.system(size: 12))
                .foregroundStyle(ink.opacity(0.6))
        }
        ForEach(zaps, id: \.self) { zap in
            HStack(spacing: 6) {
                Text(zap)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                HoverIconButton("xmark", size: 10, boxSize: 20) {
                    change(true) { boost in
                        boost.zaps?.removeAll { $0 == zap }
                        if boost.zaps?.isEmpty == true { boost.zaps = nil }
                    }
                }
                .tooltip("Show it again")
                .accessibilityLabel("Show \(zap) again")
            }
        }
    }
}

/// the Boost's own CSS, applied as it is typed, and its script, which runs only as saved here
private struct BoostCodePane: View {
    @Environment(\.chromeInk) private var ink
    let boost: Boost
    let change: BoostChange
    let review: () -> Void
    @State private var css = ""
    @State private var js = ""
    /// the CSS this pane last stored, so its own write coming back isn't taken for a change made elsewhere
    @State private var stored: String?
    @State private var isScript = false

    private var everySite: Bool { boost.host == Boost.everySite }

    var body: some View {
        Group {
            if !BoostInjection.isTrusted(boost) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(everySite || boost.js.isEmpty ? "This CSS came from elsewhere and isn't applied." : "This code came from elsewhere and doesn't run.")
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Review…", action: review)
                        .buttonStyle(.glass)
                        .modifier(ChromeGlassScheme())
                }
            } else {
                if !everySite {
                    GlassSwitch(label: "Language", options: [(false, "CSS"), (true, "Script")], selection: $isScript)
                        .frame(maxWidth: .infinity)
                }
                if isScript, !everySite { script } else { sheet }
            }
        }
        .onChange(of: boost.css, initial: true) { _, now in
            if now != stored { (css, stored) = (now, now) }
        }
        .onChange(of: boost.js, initial: true) { _, now in js = now }
    }

    private var sheet: some View {
        editor($css, "css")
            .task(id: css) {
                guard css != boost.css else { return }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                stored = css
                change(true) { $0.css = css }
            }
    }

    @ViewBuilder private var script: some View {
        editor($js, "javascript")
        HStack {
            Text(js == boost.js ? "Runs when the page has loaded." : "Not saved.")
                .font(.system(size: 11))
                .foregroundStyle(ink.opacity(0.6))
            Spacer(minLength: 0)
            Button("Save") { change(true) { $0.js = js } }
                .buttonStyle(.glass)
                .modifier(ChromeGlassScheme())
                .disabled(js == boost.js)
        }
        Toggle(isOn: Binding { boost.pageAccess == true } set: { on in change(true) { $0.pageAccess = on ? true : nil } }) {
            InfoLabel("Page access", info: "Lets the script call the site's own code. The site can then see the script.")
        }
        .font(.system(size: 12))
        .controlSize(.small)
        Toggle("Run in incognito", isOn: Binding { boost.inPrivate == true } set: { on in change(true) { $0.inPrivate = on ? true : nil } })
            .font(.system(size: 12))
            .controlSize(.small)
    }

    private func editor(_ text: Binding<String>, _ language: String) -> some View {
        Group {
            if let source = BoostCodeEditor.source {
                BoostCodeEditor(source: source, language: language, text: text)
                    .id(language)
            } else {
                TextEditor(text: text)
                    .font(.system(size: 11, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .autocorrectionDisabled()
            }
        }
        .frame(minHeight: 260)
        .background(ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// choices on a flat track, the picked one in a lit glass capsule as the selected tab is in the sidebar
struct GlassSwitch<Value: Hashable>: View {
    @Environment(\.chromeInk) private var ink
    @Namespace private var glass
    let label: String
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                let picked = selection == value
                Button {
                    withAnimation(Motion.hover) { selection = value }
                } label: {
                    Text(title)
                        .font(.system(size: 12, weight: picked ? .semibold : .medium))
                        .foregroundStyle(ink.opacity(picked ? 1 : 0.65))
                        .padding(.horizontal, 16)
                        .frame(height: 28)
                        .contentShape(.capsule)
                        .matchedGeometryEffect(id: value, in: glass)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
        .background {
            Color.clear
                .chromeGlass(in: .capsule, lit: true)
                .matchedGeometryEffect(id: selection, in: glass, isSource: false)
        }
        .padding(3)
        .background(ink.opacity(0.07), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
