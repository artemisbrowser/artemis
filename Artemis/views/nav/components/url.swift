// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SecurityInterface
import SwiftUI
import WebKit

/// url pill — a clean domain at rest; a click grows it into the command bar,
/// editing the full url. persists when a space has no tabs: what you type there
/// opens the space's first tab
struct UrlField: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(\.chromeInk) private var ink
    @Environment(ExtensionManager.self) private var extensions
    @AppStorage(BrowserToolbar.shownKey) private var showsToolbarSetting = false
    @AppStorage(WindowChrome.tabsOnTopKey) private var storedTabsOnTop = false
    private var tabsOnTop: Bool { WindowChrome.allowsTop(storedTabsOnTop) }
    private var showsToolbar: Bool { showsToolbarSetting || tabsOnTop }
    @AppStorage(BrowserToolbar.fullURLKey) private var showsFullURL = false
    var inToolbar = false
    /// the toolbar row a developer page brought: the address without the page's buttons
    var alone = false

    var body: some View {
        #if ARTEMIS_LAB
            let _ = Bench.tick("UrlField")
        #endif
        let locked = SpaceLock.shared.isLocked(tabManager.currentSpace)
        let tab = tabManager.unlockedContentTab
        HStack(spacing: 6) {
            if inToolbar, !alone, let tab { CopyURLButton(tab: tab, standalone: true) }
            pill(tab)
            if inToolbar, !alone { PageActions(tab: tab) }
        }
        .disabled(tab == nil && locked)
    }

    /// in the toolbar the pill hugs its url and keeps only the pinned extensions;
    /// the page's buttons sit either side of it
    private func pill(_ tab: BrowserTab?) -> some View {
        let pinned = extensions.enabledExtensions(in: tabManager).contains(where: \.isPinned)
        return HStack(spacing: 6) {
            Group {
                if tab?.isDevPage == true {
                    DevAddress(tab: tab, showsScheme: inToolbar)
                } else {
                    Text(Self.displayText(for: tab, full: inToolbar && showsFullURL))
                        .font(.body)
                        .foregroundStyle(ink.opacity(tab?.url == nil ? 0.45 : 0.9))
                        .lineLimit(1)
                        // a host cut short loses its start, never the registrable domain at its end
                        .truncationMode(inToolbar && showsFullURL ? .tail : .head)
                        .contentTransition(.opacity)
                }
            }
                .frame(maxWidth: inToolbar ? nil : .infinity, alignment: .leading)
                .accessibilityHidden(true)
            if !inToolbar, let tab {
                ReaderButton(tab: tab)
                PageTranslationButton(tab: tab)
                PasswordKeyButton(tab: tab, isOnScreen: tabManager.isSidebarSettled)
                AutofillOfferButton(tab: tab, isOnScreen: tabManager.isSidebarSettled)
                CardVaultButton(tab: tab, isOnScreen: tabManager.isSidebarSettled)
            }
            PinnedExtensionsBar()
            if !inToolbar {
                if let tab { CopyURLButton(tab: tab) }
                SiteSettingsButton(tab: tab)
            }
        }
        .modifier(PillChrome(hugs: inToolbar, endsInButton: !inToolbar || pinned))
        .alignmentGuide(.address) { $0[HorizontalAlignment.center] }
        // the whole pill is tappable, not just the text
        .contentShape(Rectangle())
        .onTapGesture { tabManager.editAddress() }
        // the address as one element behind the pill's buttons, so its focus ring is the pill's outline
        .background {
            Color.clear
                .contentShape(.focusEffect, .capsule)
                .focusable(interactions: .activate)
                .onKeyPress(keys: [.return, .space]) { _ in
                    tabManager.editAddress()
                    return .handled
                }
                .accessibilityElement()
                .accessibilityLabel("Address")
                .accessibilityValue(tab?.url?.absoluteString ?? "")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { tabManager.editAddress() }
        }
        .contextMenu {
            if !tabsOnTop {
                Button(showsToolbarSetting ? "Hide Toolbar" : "Show Toolbar") { showsToolbarSetting.toggle() }
            }
            if inToolbar {
                Button(showsFullURL ? "Hide Full URL" : "Show Full URL") { showsFullURL.toggle() }
            }
        }
        .animation(Motion.address, value: Self.displayText(for: tab, full: inToolbar && showsFullURL))
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
            tabManager.urlPillFrame = frame
            // the address bar grown from this pill follows it, as when the sidebar pins
            if tabManager.isCommandBarVisible, let origin = tabManager.addressBarOrigin, !origin.isEmpty,
                tabManager.isInWindow(frame), frame != origin
            {
                withAnimation(Motion.address) { tabManager.addressBarOrigin = frame }
            }
        }
        // moving between sidebar and toolbar, the outgoing pill may leave after the new one lands
        .onDisappear { if alone || inToolbar == showsToolbar { tabManager.urlPillFrame = nil } }
        // the address bar draws this pill's stand-in while it grows and shrinks
        .opacity(tabManager.addressBarOrigin == nil ? 1 : 0)
        .animation(Motion.fade, value: tabManager.addressBarOrigin == nil)
    }

    /// the committed page's address, a sign-in's, or one the user asked for that hasn't answered
    /// yet; never a load the page started that hasn't committed
    static func shownURL(for tab: BrowserTab?) -> URL? {
        // attempted url keeps the pill honest when a load fails
        tab?.pendingDialog?.url ?? tab?.requestedURL ?? tab?.url ?? tab?.lastAttemptedURL
    }

    static func displayText(for tab: BrowserTab?, full: Bool = false) -> String {
        // a popup's blank first page belongs to, and may be written by, the page that opened it
        let page = shownURL(for: tab)
        let opener = (page.map { $0.scheme == "about" } ?? true) ? tab?.openerOrigin.flatMap(URL.init(string:)) : nil
        guard let url = opener ?? page else { return "Search or enter URL" }
        // a blob: address is named by the origin that made it
        let named = url.scheme == "blob" ? URL(string: String(url.absoluteString.dropFirst(5))) ?? url : url
        guard let host = named.host() else { return "Search or enter URL" }
        if full {
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            parts?.user = nil
            parts?.password = nil
            let text = parts?.string ?? url.absoluteString
            guard let range = text.range(of: host) else { return text }
            return text.replacingCharacters(in: range, with: keepingDomain(host))
        }
        let shown = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard let port = named.port, port != (named.scheme == "https" ? 443 : 80) else { return shown }
        return "\(shown):\(port)"
    }

    /// a long host cut before its registrable domain, which stays whole
    static func keepingDomain(_ host: String) -> String {
        let domain = PasswordStore.registrableDomain(host) ?? host
        let lead = host.dropLast(domain.count + 1), room = max(6, 38 - domain.count)
        return host.count > 40 && lead.count > room ? "\(lead.prefix(room))….\(domain)" : host
    }
}

/// the shared glass pill around the url text
private struct PillChrome: ViewModifier {
    private let metrics = SidebarMetrics.standard
    /// as wide as its contents, rather than the width it's offered
    var hugs = false
    var endsInButton = true

    func body(content: Content) -> some View {
        let leading: CGFloat = 14
        content
            // tighter on the trailing side so a trailing button tucks to the
            // pill edge; the text keeps its breathing room on the left. the
            // capsule insets the button by its own vertical gap, so it nests
            .padding(.leading, leading)
            .padding(.trailing, endsInButton ? (metrics.rowHeight - 22) / 2 : leading)
            // pin the pill to a row's height — the 22pt settings button would
            // otherwise inflate it past rowHeight via the vertical padding
            .frame(
                maxWidth: hugs ? nil : .infinity, minHeight: metrics.rowHeight, maxHeight: metrics.rowHeight,
                alignment: .leading)
            .chromeGlass(in: .capsule)
    }
}

/// the page's buttons right of the toolbar's pill, gathered in one glass capsule
struct PageActions: View {
    let tab: BrowserTab?

    var body: some View {
        ActionCapsule {
            if let tab {
                ReaderButton(tab: tab)
                PageTranslationButton(tab: tab)
                PasswordKeyButton(tab: tab)
                AutofillOfferButton(tab: tab)
                CardVaultButton(tab: tab)
            }
            SiteSettingsButton(tab: tab)
        }
    }
}

/// the toolbar row's 22pt buttons in one glass capsule; a button alone makes a circle matching the nav buttons
struct ActionCapsule<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 14) { content }
            .padding(.horizontal, (SidebarMetrics.glassSide - 22) / 2)
            .frame(height: SidebarMetrics.glassSide)
            .chromeGlass(in: .capsule, interactive: true)
    }
}

/// shown only while the reader is on: an exit, never an invitation. entering
/// is deliberate, via ⌘⇧R, the menu or the command bar
private struct ReaderButton: View {
    @Environment(\.chromeInk) private var ink
    let tab: BrowserTab

    var body: some View {
        if tab.isReaderMode {
            Button {
                Task { await tab.toggleReader() }
            } label: {
                Image(systemName: "doc.plaintext.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(ink.opacity(0.95))
                    .frame(width: 22, height: 22)
                    .background(UrlBarHighlight(fill: ink.opacity(0.16)))
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .tooltip("Hide Reader", keys: ["⌘", "⇧", "R"])
            .transition(Motion.grow(from: 0.8))
        }
    }
}

/// present only while a page translation is running, shown or failed. it offers the way
/// back to the original, the language to translate into and the rules, and carries any error
private struct PageTranslationButton: View {
    @Environment(\.chromeInk) private var ink
    let tab: BrowserTab
    @State private var isHovering = false
    @State private var isShowingPanel = false
    @State private var targets: [Locale.Language] = []

    private var status: String {
        switch tab.pageTranslation {
        case .idle: ""
        case .detecting: "Translating on device…"
        case .translating(_, _, let progress): "Translating on device… \(Int(progress * 100))%"
        case .translated(let from, let to):
            "Translated on device from \(PageTranslation.name(of: from)) to \(PageTranslation.name(of: to))"
        case .failed(let message): message
        }
    }

    private var progress: Double? {
        switch tab.pageTranslation {
        case .detecting: 0
        case .translating(_, _, let progress): progress
        default: nil
        }
    }

    var body: some View {
        if tab.pageTranslation != .idle {
            Button {
                isShowingPanel.toggle()
            } label: {
                Group {
                    if let progress {
                        ProgressView(value: progress)
                            .progressViewStyle(.circular)
                            .controlSize(.mini)
                            .tint(ink)
                    } else {
                        Image(systemName: tab.pageTranslation.isActive ? "translate" : "exclamationmark.triangle")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(ink.opacity(isHovering ? 0.9 : 0.7))
                    }
                }
                .frame(width: 22, height: 22)
                .background(UrlBarHighlight(fill: ink.opacity(isHovering ? 0.13 : 0)))
                .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .animation(Motion.hover, value: isHovering)
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .tooltip(status, keys: tab.pageTranslation.isActive ? ["⌥", "⌘", "T"] : [])
            .holdsSidebar(while: isShowingPanel)
            .popover(isPresented: $isShowingPanel, arrowEdge: .bottom) { panel }
            .transition(Motion.grow(from: 0.8))
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(status)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            if let languages = tab.pageTranslation.languages {
                Picker("Translate to", selection: target(languages.to)) {
                    ForEach(targets, id: \.self) { Text(PageTranslation.name(of: $0)).tag($0) }
                }
                .pickerStyle(.menu)
                .disabled(targets.isEmpty)
                // incognito obeys the rules but never makes them
                if !tab.isPrivate, let rules = tab.translationRules {
                    Toggle(
                        "Always translate \(PageTranslation.name(of: languages.from))",
                        isOn: Binding(
                            get: { rules.alwaysTranslates(languages.from) },
                            set: { tab.setAlwaysTranslates(languages.from, $0) }))
                    Toggle(
                        "Never translate this site",
                        isOn: Binding(get: { rules.neverTranslates(tab.url) }, set: { tab.setNeverTranslatesSite($0) }))
                }
            }
            Button(tab.pageTranslation.isActive ? "Show Original" : "Dismiss") {
                isShowingPanel = false
                tab.showOriginal()
            }
        }
        .padding(12)
        .frame(width: 260, alignment: .leading)
        .task { targets = await PageTranslation.targetLanguages() }
    }

    private func target(_ current: Locale.Language) -> Binding<Locale.Language> {
        Binding(
            get: { targets.first { PageTranslation.sameTarget($0, current) } ?? current },
            set: { language in Task { await tab.translatePage(to: language) } })
    }
}

/// present while this site has saved logins, or a save the person hasn't answered;
/// a fresh save offer opens its popover once, as the direct answer to a sign-in
private struct PasswordKeyButton: View {
    let tab: BrowserTab
    /// false while a collapsed sidebar holds the button off the window; an offer waits for it
    var isOnScreen = true
    @State private var isHovering = false
    @State private var isShowingPanel = false
    @State private var target: LoginTarget?

    var body: some View {
        if tab.loginOffer != nil || !PasswordAutofill.shared.logins(in: tab).isEmpty {
            Button {
                target = PasswordAutofill.shared.target(in: tab)
                isShowingPanel.toggle()
            } label: {
                Image(systemName: tab.loginOffer == nil ? "key" : "key.fill")
                    .font(.system(size: 13, weight: .bold))
                    // a waiting save offer stays lit
                    .modifier(ChromeButtonFace(isHovering: isHovering || tab.loginOffer != nil, boxSize: 22, inUrlBar: true))
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .tooltip(tab.loginOffer == nil ? "Passwords for this site" : "Save password")
            .task(id: isOnScreen ? tab.loginOffer?.id : nil) {
                guard isOnScreen, tab.loginOffer?.shown == false else { return }
                tab.loginOffer?.shown = true
                target = PasswordAutofill.shared.target(in: tab)
                isShowingPanel = true
            }
            .holdsSidebar(while: isShowingPanel)
            .popover(isPresented: $isShowingPanel, arrowEdge: .bottom) {
                PasswordPanel(tab: tab, target: target) { isShowingPanel = false }
            }
            .transition(Motion.grow(from: 0.8))
        }
    }
}

/// present only while a submitted address or card waits on an answer; its popover opens once, as the
/// direct answer to the submit
private struct AutofillOfferButton: View {
    let tab: BrowserTab
    /// false while a collapsed sidebar holds the button off the window; an offer waits for it
    var isOnScreen = true
    @State private var isShowingPanel = false

    var body: some View {
        if let offer = tab.autofillOffer {
            Button {
                isShowingPanel.toggle()
            } label: {
                Image(systemName: offer.card == nil ? "house.fill" : "creditcard.fill")
                    .font(.system(size: 12, weight: .bold))
                    // a waiting offer stays lit
                    .modifier(ChromeButtonFace(isHovering: true, boxSize: 22, inUrlBar: true))
            }
            .buttonStyle(.plain)
            .tooltip(offer.card == nil ? "Save address" : "Save card")
            .task(id: isOnScreen ? offer.id : nil) {
                guard isOnScreen, tab.autofillOffer?.shown == false else { return }
                tab.autofillOffer?.shown = true
                isShowingPanel = true
            }
            .holdsSidebar(while: isShowingPanel)
            .popover(isPresented: $isShowingPanel, arrowEdge: .bottom) {
                AutofillOfferPanel(tab: tab, offer: offer) { isShowingPanel = false }
            }
            .transition(Motion.grow(from: 0.8))
        }
    }
}

private struct AutofillOfferPanel: View {
    let tab: BrowserTab
    let offer: AutofillOffer
    let close: () -> Void

    private var title: String {
        let verb = offer.updatesAddress || offer.updatesCard ? "Update" : "Save"
        return switch (offer.address, offer.card) {
        case (.some, .some): "\(verb) this address and card?"
        case (.some, nil): "\(verb) this address?"
        default: "\(verb) this card?"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.body.weight(.semibold))
            if let address = offer.address {
                Text([address.name, address.summary].filter { !$0.isEmpty }.joined(separator: "\n"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let card = offer.card {
                Text("\(card.label), expires \(card.expiry)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Not Now") {
                    tab.autofillOffer = nil
                    close()
                }
                Button(offer.updatesAddress || offer.updatesCard ? "Update" : "Save") {
                    Autofill.shared.accept(in: tab)
                    close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .frame(width: 280, alignment: .leading)
    }
}

/// the key's popover: the pending save, else this site's logins
private struct PasswordPanel: View {
    let tab: BrowserTab
    let target: LoginTarget?
    let close: () -> Void
    /// what a row's menu last copied, said on that row for a moment
    @State private var copied: Copy?
    @State private var isHoveringNever = false
    @State private var hoveringMore: SavedLogin.ID?

    private struct Copy: Equatable {
        let login: SavedLogin.ID
        let note: String
        let at = Date()
    }

    private var logins: [SavedLogin] {
        guard let target, tab.offersCredentials(to: target.origin) else { return [] }
        return PasswordStore.shared.matches(for: target.origin, in: tab.loginProfile)
    }

    var body: some View {
        if let offer = tab.loginOffer {
            VStack(alignment: .leading, spacing: 10) {
                Text(offer.replacing == nil ? "Save password for \(offer.host)?" : "Update password for \(offer.host)?")
                    .font(.body.weight(.semibold))
                Text(offer.username.isEmpty ? "No username" : offer.username)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Never for This Site") {
                        PasswordAutofill.shared.decline(in: tab, forever: true)
                        close()
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(isHoveringNever ? .primary : .secondary)
                    .onHover { isHoveringNever = $0 }
                    .animation(Motion.hover, value: isHoveringNever)
                    Spacer()
                    Button("Not Now") {
                        PasswordAutofill.shared.decline(in: tab, forever: false)
                        close()
                    }
                    Button(offer.replacing == nil ? "Save" : "Update") {
                        PasswordAutofill.shared.accept(in: tab)
                        close()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(12)
            .frame(width: 280, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(logins) { login in
                    HStack(spacing: 2) {
                        SuggestionRow(
                            icon: "key.fill", title: login.username.isEmpty ? "No username" : login.username,
                            detail: copied?.login == login.id ? copied?.note : login.host, action: fill(login))
                        Button {
                            NativeMenu.popUp([
                                ("Copy Username", login.username.isEmpty
                                    ? nil : { copy(login.username, "Username copied", from: login) }),
                                ("Copy Password", {
                                    Task {
                                        guard await OwnerUnlock.authenticate(.passwords, "copy the password for \(login.host)"),
                                            let password = PasswordStore.shared.password(for: login)
                                        else { return }
                                        copy(password, "Password copied", from: login, concealed: true)
                                    }
                                }),
                            ])
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(width: 24, height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                        .fill(.primary.opacity(hoveringMore == login.id ? 0.1 : 0)))
                                .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("More")
                        .onHover { hoveringMore = $0 ? login.id : nil }
                        .animation(Motion.hover, value: hoveringMore)
                        .padding(.trailing, 2)
                        .tooltip("More")
                    }
                }
                Divider().padding(.vertical, 2)
                SuggestionRow(icon: "gearshape", title: "Manage Passwords…", detail: nil) {
                    close()
                    ProfilesNavigator.show(.passwords, for: tab.loginProfile)
                }
            }
            .padding(6)
            .frame(width: 280)
            .task(id: copied) {
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { copied = nil }
            }
        }
    }

    /// a row fills only into a login form the page reported; only a report gives a target its frame
    private func fill(_ login: SavedLogin) -> (() -> Void)? {
        guard tab.loginTarget != nil, let target, target.frame != nil else { return nil }
        return {
            close()
            Task { await PasswordAutofill.shared.fill(login, into: target, in: tab) }
        }
    }

    private func copy(_ text: String, _ note: String, from login: SavedLogin, concealed: Bool = false) {
        if concealed {
            NSPasteboard.general.copySecret(text)
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        copied = Copy(login: login.id, note: note)
    }
}

struct CopyURLButton: View {
    let tab: BrowserTab?
    var standalone = false
    @State private var isHovering = false
    @State private var copied = false

    private var url: URL? { tab?.url }

    var body: some View {
        Button {
            guard let url else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            copied = true
        } label: {
            Image(systemName: copied ? "checkmark" : "link")
                .font(.system(size: 13, weight: .bold))
                .modifier(ChromeButtonFace(
                    isHovering: isHovering, standalone: standalone, boxSize: standalone ? 28 : 22,
                    inUrlBar: !standalone))
                .animation(Motion.pop, value: copied)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .disabled(url == nil)
        .opacity(url == nil ? 0.4 : 1)
        .tooltip(copied ? "Copied!" : "Copy URL")
        .accessibilityLabel("Copy URL")
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.2))
            copied = false
        }
    }
}

private struct SiteSettingsButton: View {
    @Environment(ExtensionManager.self) private var extensions
    @Environment(TabManager.self) private var tabManager
    let tab: BrowserTab?
    @State private var isHovering = false
    @State private var isShowingPanel = false
    /// the popup an extension opened itself (`chrome.action.openPopup`), anchored here
    @State private var programmaticPopup: WKWebExtension.Action?
    @State private var showProgrammaticPopup = false
    @AppStorage(BoostInjection.enabledKey) private var boostsOn = true
    @AppStorage(BoostInjection.indicatorKey) private var indicator = BoostInjection.Indicator.tint

    private var boostMark: BoostInjection.Indicator? {
        guard BoostInjection.isAvailable, boostsOn, let tab, let site = BoostStore.site(of: tab.url),
            let boost = BoostStore.shared.covering(site), boost.isEnabled, boost.reaches(tab.loginProfile)
        else { return nil }
        return indicator
    }

    var body: some View {
        let mark = boostMark
        if mark == .bolt {
            Image(systemName: "bolt.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
        }
        Button {
            isShowingPanel.toggle()
        } label: {
            SiteSettingsGlyph(mark: mark, isHovering: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .tooltip("Site settings")
        .accessibilityLabel("Site settings")
        .accessibilityValue(mark == nil ? "" : "Boost on")
        .accessibilityIdentifier("site-settings" + (mark.map { "-boost-\($0.rawValue)" } ?? ""))
        .holdsSidebar(while: isShowingPanel)
        .popover(isPresented: $isShowingPanel, arrowEdge: .bottom) {
            // popovers don't always inherit @Observable environment on macOS;
            // re-inject so the Extensions section finds the managers
            SiteSettingsPanel(tab: tab)
                .environment(ExtensionManager.shared)
                .environment(tabManager)
        }
        .popover(isPresented: $showProgrammaticPopup, arrowEdge: .bottom) {
            if let programmaticPopup {
                ExtensionPopupContainer(action: programmaticPopup) { showProgrammaticPopup = false }
            }
        }
        // every window has one of these buttons; the focused window's presents
        .onChange(of: extensions.pendingPopup) { _, request in
            guard let request, tabManager === BrowserWindows.shared.current else { return }
            extensions.pendingPopup = nil
            guard let ext = extensions.enabledExtensions(in: tabManager).first(where: { $0.id == request.extensionID })
            else { return }
            programmaticPopup = extensions.action(for: ext)
            showProgrammaticPopup = programmaticPopup?.presentsPopup == true
        }
        .onChange(of: showProgrammaticPopup) { _, shown in
            if !shown { programmaticPopup?.closePopup() }
        }
    }
}

/// the site-settings button's face: the chrome's ink, or the accent under Tint
struct SiteSettingsGlyph: View {
    let mark: BoostInjection.Indicator?
    var isHovering = false

    var body: some View {
        TwoKnobs()
            .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            .frame(width: 16, height: 12)
            .overlay(alignment: .topTrailing) {
                if mark == .dot { Circle().fill(Color.accentColor).frame(width: 5, height: 5).offset(x: 3, y: -3) }
            }
            .modifier(
                ChromeButtonFace(isHovering: isHovering, boxSize: 22, inUrlBar: true, tint: mark == .tint ? .accentColor : nil))
    }
}

/// the site-settings glyph: two slider knobs, unboxed (SF only ships them in a square)
struct TwoKnobs: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let d: CGFloat = 5.2
        for (y, x) in [(r.minY + d / 2, r.minX + r.width * 0.66), (r.maxY - d / 2, r.minX + r.width * 0.34)] {
            p.move(to: CGPoint(x: r.minX, y: y))
            p.addLine(to: CGPoint(x: x - d / 2, y: y))
            p.addEllipse(in: CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d))
            p.move(to: CGPoint(x: x + d / 2, y: y))
            p.addLine(to: CGPoint(x: r.maxX, y: y))
        }
        return p
    }
}

/// the site-settings popover: extensions, connection security and data clearing,
/// site permissions and the Chrome disguise
/// every row's icon in one 18 pt column, so the titles share a leading edge
private struct IconColumn: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.frame(width: 18)
            configuration.title
        }
    }
}

/// the columns of the extensions grid, which the quick actions above it line up with
private let siteTileColumns = 4
private let siteTileSize: CGFloat = 44
private let siteTileGap: CGFloat = 8

/// the site-settings popover: quick actions, extensions, tracking protection and the connection.
/// this site's permissions and compatibility sit one page in
struct SiteSettingsPanel: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ExtensionManager.self) private var extensions
    let tab: BrowserTab?
    @State private var page = Page.overview
    @State private var secureHover = false
    @State private var menuHover = false
    @State private var showActions = false

    private enum Page { case overview, protection, site }

    private var isTrustedManually: Bool {
        guard let tab, let host = tab.url?.host() else { return false }
        return tab.certificateTrust?.hasException(for: host, ephemeral: tab.isPrivate) == true
    }

    /// the page's host while it is a web page, the only kind these settings apply to
    private var webHost: String? {
        guard let url = tab?.url, url.scheme == "https" || url.scheme == "http" else { return nil }
        return url.host()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch page {
            case .overview:
                overview
            case .protection:
                if let tab, let host = webHost {
                    subpage("Tracking Protection") { SiteBlockingRows(tab: tab, host: host) }
                }
            case .site:
                if let tab, let host = webHost {
                    subpage("Site Settings") { siteRows(tab, host) }
                }
            }
        }
        .labelStyle(IconColumn())
        .padding(12)
        .frame(width: siteTileSize * CGFloat(siteTileColumns) + siteTileGap * CGFloat(siteTileColumns - 1) + 24)
        // a redirect can leave a web page while one of its pages is open
        .onChange(of: webHost) { _, host in if host == nil { page = .overview } }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let tab { SiteQuickActions(tab: tab) { dismiss() } }

            ExtensionsDropdownSection()

            if let tab, let host = webHost {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.9))
                    SiteSettingsLink(
                        title: "Tracking Protection", symbol: "shield.lefthalf.filled",
                        detail: ContentBlocker.shared.blocks(.trackers, on: host, ephemeral: tab.isPrivate)
                            ? "Enabled" : "Off"
                    ) { page = .protection }
                    SiteSettingsLink(
                        title: "Site Settings", symbol: "slider.horizontal.3", detail: "Permissions and compatibility"
                    ) { page = .site }
                }
            }

            Divider().overlay(.primary.opacity(0.08))

            connectionRow
        }
    }

    private func subpage<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { page = .overview } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.primary.opacity(0.9))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back from \(title)")

            Divider().overlay(.primary.opacity(0.08))

            content()
        }
    }

    @ViewBuilder private func siteRows(_ tab: BrowserTab, _ host: String) -> some View {
        if let origin = SitePermissionStore.originString(tab.url), let store = tab.sitePermissions {
            SitePermissionRows(origin: origin, store: store, ephemeral: tab.isPrivate)
        }
        if !tab.isPrivate {
            TrustedAppRows(site: host, profile: ProfileStore.proxyProfile(of: tab.dataStore))
        }
        ChromeDisguiseRow(tab: tab, host: host)
        if DevMode.isEnabled, !tab.isPrivate, let url = tab.url {
            HStack {
                Label("Developer Mode", systemImage: "hammer").font(.system(size: 12))
                Spacer()
                Toggle("Developer Mode", isOn: Binding { DevMode.isOn(url) } set: { _ in DevMode.toggle(for: tab) })
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
        }
        if BoostInjection.isAvailable, let manager = tab.manager, manager.kind != .scout,
            let site = BoostStore.site(of: tab.url)
        {
            BoostSiteRow(manager: manager, site: site) { dismiss() }
        }
    }

    private var connectionRow: some View {
        let isSecure = tab?.isSecure == true
        return HStack(spacing: 10) {
            // opens the native certificate-trust panel for the page's server trust
            Button {
                let trust = tab?.webView.serverTrust
                dismiss()
                // let the popover close before the sheet attaches to the window
                DispatchQueue.main.async {
                    CertificateTrust.showViewer(trust: trust)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isSecure ? "lock.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(isSecure ? "Secure" : "Not Secure")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(.primary.opacity(0.9))
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                        .fill(.primary.opacity(secureHover ? 0.14 : 0.08))
                )
                .contentShape(RoundedRectangle(cornerRadius: Radius.field, style: .continuous))
                .animation(Motion.hover, value: secureHover)
            }
            .buttonStyle(.plain)
            .onHover { secureHover = $0 }
            .disabled(tab?.webView.serverTrust == nil)
            // the row reads as a status, so say that it is also a button
            .tooltip(isSecure ? "View certificate" : "Check this certificate")

            Spacer(minLength: 0)

            // a Button and popover, not a Menu: Menu swallows pointer tracking,
            // so .onHover never reaches its label
            Button {
                showActions = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary.opacity(menuHover ? 0.9 : 0.55))
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                            .fill(.primary.opacity(menuHover ? 0.18 : 0))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: Radius.field, style: .continuous))
                    .animation(Motion.hover, value: menuHover)
            }
            .buttonStyle(.plain)
            .onHover { menuHover = $0 }
            .tooltip("More actions")
            .popover(isPresented: $showActions, arrowEdge: .bottom) { actionsMenu }
            .disabled(tab?.url?.host() == nil)
        }
    }

    private var actionsMenu: some View {
        let canInstall = tab.map { WebApps.canInstall($0) } == true
        return VStack(alignment: .leading, spacing: 2) {
            if let tab, let host = tab.url?.host(), isTrustedManually {
                PopoverActionRow(title: "Stop Trusting This Certificate", icon: "xmark.shield") {
                    showActions = false
                    tab.certificateTrust?.forget(host)
                    tab.reload()
                }
            }
            if let tab, canInstall {
                PopoverActionRow(title: "Install as App…", icon: "plus.app") {
                    showActions = false
                    // after the popover closes, so the alert isn't under it
                    DispatchQueue.main.async { WebApps.shared.askToInstall(tab) }
                }
            }
            if isTrustedManually || canInstall { menuDivider }

            PopoverActionRow(title: "Clear Cookies and Site Data…", icon: "trash") {
                showActions = false
                dismiss()
                if let tab { DispatchQueue.main.async { SiteSettingsPanel.askToClear(tab) } }
            }
            .disabled(tab?.url?.host() == nil)

            menuDivider

            PopoverActionRow(title: "Manage Extensions", icon: "puzzlepiece.extension") {
                showActions = false
                dismiss()
                DispatchQueue.main.async { SettingsSpotlight.shared.reveal(.installedExtensions) }
            }
            PopoverActionRow(title: "Add Extensions", icon: "plus") {
                showActions = false
                dismiss()
                extensions.openStorePage(ExtensionStores.chromeWebStoreHome)
            }

            menuDivider

            PopoverActionRow(title: "All Site Settings", icon: "gearshape") {
                showActions = false
                dismiss()
                DispatchQueue.main.async { SettingsSpotlight.shared.reveal(.sitePermissions) }
            }
        }
        .padding(6)
        .frame(width: 240)
    }

    private var menuDivider: some View {
        Divider().overlay(.primary.opacity(0.08)).padding(.vertical, 2)
    }

    /// asks whether to clear every kind of data or only cookies for the tab's site. an `NSAlert`,
    /// since a SwiftUI alert won't attach from inside a popover
    @MainActor
    static func askToClear(_ tab: BrowserTab) {
        guard let host = tab.url?.host() else { return }
        let alert = NSAlert()
        alert.messageText = "Clear data for \(host)?"
        alert.informativeText =
            "Only this tab's profile is affected. The page reloads, and you may be signed out of the site."
        alert.addButton(withTitle: "Clear Cookies and Site Data").hasDestructiveAction = true
        alert.addButton(withTitle: "Clear Cookies Only")
        alert.addButton(withTitle: "Cancel")
        let answer: (NSApplication.ModalResponse) -> Void = { response in
            switch response {
            case .alertFirstButtonReturn:
                if !tab.isPrivate {
                    ExternalSchemes.forget(site: host, in: ProfileStore.proxyProfile(of: tab.dataStore))
                }
                Task { await SiteSettingsPanel.clear(WKWebsiteDataStore.allWebsiteDataTypes(), of: tab) }
            case .alertSecondButtonReturn:
                Task { await SiteSettingsPanel.clear([WKWebsiteDataTypeCookies], of: tab) }
            default:
                break
            }
        }
        if let window = tab.webView.window {
            alert.beginSheetModal(for: window, completionHandler: answer)
        } else {
            answer(alert.runModal())
        }
    }

    /// clears `types` for the tab's site (its host and parent domains) in the tab's own
    /// data store only, then reloads the page so it stops using what was cleared
    @MainActor
    static func clear(_ types: Set<String>, of tab: BrowserTab) async {
        guard let host = tab.url?.host()?.lowercased() else { return }
        let store = tab.dataStore
        let records = await store.dataRecords(ofTypes: types).filter {
            host == $0.displayName || host.hasSuffix("." + $0.displayName)
        }
        await store.removeData(ofTypes: types, for: records)
        tab.reload()
    }
}

/// a row of the site-settings popover that opens a page of its own
private struct SiteSettingsLink: View {
    let title: String
    let symbol: String
    let detail: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(.primary.opacity(0.85)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.primary.opacity(0.5))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.primary.opacity(0.9))
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.primary.opacity(isHovering ? 0.08 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .animation(Motion.hover, value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// the four actions across the top of the site-settings popover: pin, Boost, screenshot and share
private struct SiteQuickActions: View {
    @Environment(TabManager.self) private var tabManager
    let tab: BrowserTab
    /// closes the popover
    let close: () -> Void

    var body: some View {
        let hasPage = tab.url != nil
        HStack(spacing: siteTileGap) {
            if tabManager.kind != .scout { pinTile }
            boostTile
            ScreenshotTile(tab: tab, close: close)
            ShareTile(tab: tab)
        }
        .disabled(!hasPage)
        .opacity(hasPage ? 1 : 0.4)
    }

    /// Artemis keeps a page by pinning its tab, as ⌘D does: a favourite goes back to the tabs instead
    private var pinTile: some View {
        let kept = tab.isPinned || tab.isEssential
        return QuickTile(
            symbol: kept ? "bookmark.fill" : "bookmark",
            tip: tab.isEssential ? "Move to Tabs" : tab.isPinned ? "Unpin Tab" : "Pin Tab",
            keys: tab.isEssential ? [] : ["⌘", "D"]
        ) {
            if tab.isEssential { tabManager.toggleEssential(tab) } else { tabManager.togglePin(tab) }
        }
    }

    @ViewBuilder private var boostTile: some View {
        if BoostInjection.isAvailable, let manager = tab.manager, manager.kind != .scout,
            !SpaceLock.shared.isLocked(manager.currentSpace), let site = BoostStore.site(of: tab.url)
        {
            let boosted = BoostStore.shared.covering(site)?.isEnabled == true
            QuickTile(
                symbol: "wand.and.stars", tip: "Boost This Site", keys: ["⌥", "⌘", "B"],
                tint: boosted ? Color.accentColor : nil
            ) {
                manager.isBoostPanelVisible = true
                close()
            }
        }
    }
}

/// the camera: a screenshot of what the page shows or of the whole page
private struct ScreenshotTile: View {
    let tab: BrowserTab
    let close: () -> Void
    @State private var showAreas = false

    var body: some View {
        QuickTile(symbol: "camera", tip: "Screenshot") { showAreas = true }
            .popover(isPresented: $showAreas, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    PopoverActionRow(title: "Visible Area", icon: "rectangle.dashed") { take(.visible) }
                    PopoverActionRow(title: "Full Page", icon: "camera.viewfinder") { take(.fullPage) }
                }
                .padding(6)
                .frame(width: 180)
            }
    }

    private func take(_ area: CaptureArea) {
        showAreas = false
        close()
        Task { await PageCaptureFlow.take(area, of: tab) }
    }
}

/// the system share menu for the page's address, without its tracking parameters
private struct ShareTile: View {
    let tab: BrowserTab
    @State private var isHovering = false

    var body: some View {
        if let url = tab.url {
            ShareLink(item: URLInput.withoutTrackingParameters(url), subject: Text(tab.displayTitle)) {
                QuickTileFace(symbol: "square.and.arrow.up", isHovering: isHovering)
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .tooltip("Share")
            .accessibilityLabel("Share")
        } else {
            QuickTileFace(symbol: "square.and.arrow.up")
        }
    }
}

private struct QuickTile: View {
    let symbol: String
    let tip: String
    var keys: [String] = []
    var tint: Color?
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            QuickTileFace(symbol: symbol, tint: tint, isHovering: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .tooltip(tip, keys: keys)
        .accessibilityLabel(tip)
    }
}

private struct QuickTileFace: View {
    let symbol: String
    var tint: Color?
    var isHovering = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(tint ?? Color.primary.opacity(isHovering ? 0.95 : 0.75))
            .frame(width: siteTileSize, height: 32)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(.primary.opacity(isHovering ? 0.18 : 0.08))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .animation(Motion.hover, value: isHovering)
    }
}

/// Ask / Allow / Block for each permission this site can request, against the
/// same store the page's prompts and Settings › Privacy & Security read
private struct SitePermissionRows: View {
    let origin: String
    let store: SitePermissionStore
    let ephemeral: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(SitePermission.allCases) { permission in
                HStack {
                    Label(permission.label, systemImage: permission.icon)
                        .font(.system(size: 12))
                    Spacer()
                    Picker(permission.label, selection: binding(permission)) {
                        Text("Ask").tag(PermissionDecision?.none)
                        Text("Allow").tag(PermissionDecision?.some(.allow))
                        Text("Block").tag(PermissionDecision?.some(.deny))
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
            }
        }
    }

    private func binding(_ permission: SitePermission) -> Binding<PermissionDecision?> {
        Binding {
            store.decision(for: origin, permission, ephemeral: ephemeral)
        } set: { decision in
            if let decision {
                store.set(decision, for: origin, permission, ephemeral: ephemeral)
            } else {
                store.forget(origin, permission, ephemeral: ephemeral)
            }
        }
    }
}

/// the apps this site was trusted to open without asking, each removable
private struct TrustedAppRows: View {
    let site: String
    let profile: UUID
    @State private var grants: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(grants, id: \.self) { scheme in
                HStack {
                    Label(Self.label(scheme), systemImage: "arrow.up.forward.app")
                        .font(.system(size: 12))
                        .lineLimit(1)
                    Spacer()
                    Button("Remove") {
                        ExternalSchemes.forget(site: site, scheme: scheme, in: profile)
                        grants = ExternalSchemes.grants(site: site, in: profile)
                    }
                    .controlSize(.small)
                }
            }
        }
        .onAppear { grants = ExternalSchemes.grants(site: site, in: profile) }
    }

    private static func label(_ scheme: String) -> String {
        if scheme == ExternalSchemes.everyApp { return "Opens all apps" }
        let app = URL(string: "\(scheme):").flatMap(ExternalSchemes.handlerName)
        return "Opens \(app ?? "“\(scheme):” links")"
    }
}

/// trackers, ads and cookie banners for this site, each following Settings until changed here; a change
/// reloads the page, since a navigation picks its rule lists as it starts
private struct SiteBlockingRows: View {
    let tab: BrowserTab
    let host: String
    private var blocker: ContentBlocker { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(BlockingKind.allCases) { kind in
                HStack {
                    Label(kind.label, systemImage: kind.icon)
                        .font(.system(size: 12))
                    if kind == BlockingKind.allCases.first {
                        InfoButton("For \(ContentBlocker.site(of: host)) only. Other sites follow Settings › Privacy & Security.")
                            .font(.subheadline)
                    }
                    Spacer()
                    Toggle(
                        kind.label,
                        isOn: Binding {
                            blocker.blocks(kind, on: host, ephemeral: tab.isPrivate)
                        } set: { on in
                            blocker.setBlocks(kind, on, on: host, ephemeral: tab.isPrivate)
                            tab.reload()
                        }
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
            }
        }
    }
}

private struct BoostSiteRow: View {
    let manager: TabManager
    let site: String
    let close: () -> Void
    @State private var store = BoostStore.shared

    var body: some View {
        let boost = store.covering(site)
        HStack {
            Label("Boost", systemImage: "wand.and.stars")
                .font(.system(size: 12))
            Spacer()
            Button(boost == nil ? "Create" : "Edit") {
                manager.isBoostPanelVisible = true
                close()
            }
            .controlSize(.small)
            if let boost {
                Toggle("Boost", isOn: Binding { boost.isEnabled } set: { on in store.edit(boost) { $0.isEnabled = on } })
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
        }
    }
}

/// per-site "Pretend to be Chrome"; a change reloads the page, since the UA is
/// chosen when a navigation starts
private struct ChromeDisguiseRow: View {
    let tab: BrowserTab
    let host: String
    @State private var isOn = false

    private var isEligible: Bool { ChromeDisguise.isEligible(host) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Pretend to be Chrome", systemImage: "theatermasks")
                    .font(.system(size: 12))
                if isEligible {
                    InfoButton("For sites that only work in Chrome. Never used on Google sign-in pages, which block browsers that do this.")
                }
                Spacer()
                Toggle("Pretend to be Chrome", isOn: Binding {
                    isOn
                } set: { on in
                    isOn = on
                    ChromeDisguise.set(on, for: host, ephemeral: tab.isPrivate)
                    tab.reload()
                })
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(!isEligible)
            }
            if !isEligible {
                Text("Unavailable on Google sign-in pages: Google blocks browsers that pretend to be Chrome there.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // the popover outlives a redirect to another host
        .onChange(of: host, initial: true) { isOn = ChromeDisguise.isOn(for: host, ephemeral: tab.isPrivate) }
    }
}

/// one action row in a small sidebar popover
struct PopoverActionRow: View {
    let title: String
    let icon: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                Text(title)
                    .font(.body)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.primary.opacity(isHovering ? 0.95 : 0.8))
            .padding(.horizontal, 8)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(.primary.opacity(isHovering ? 0.13 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .animation(Motion.hover, value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

extension View {
    /// keeps a peeked overlay sidebar out while `open`. a view removed in the same
    /// pass that closes it (Dismiss, Never, the last tab closing) still lets go
    func holdsSidebar(while open: Bool) -> some View {
        modifier(SidebarHold(open: open))
    }
}

private struct SidebarHold: ViewModifier {
    @Environment(TabManager.self) private var tabManager
    let open: Bool
    @State private var holding = false

    func body(content: Content) -> some View {
        content
            .onChange(of: open) { _, open in
                tabManager.isSidebarPopoverOpen = open
                holding = open
            }
            .onDisappear {
                if holding { tabManager.isSidebarPopoverOpen = false }
            }
    }
}
