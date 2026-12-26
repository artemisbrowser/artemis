// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import WebKit

/// present while the profile has a saved card or its popover is open; lit on a page with a card form
struct CardVaultButton: View {
    @Environment(TabManager.self) private var tabManager
    let tab: BrowserTab
    /// false while a collapsed sidebar holds the button off the window; an open request waits for it
    var isOnScreen = true
    @State private var isHovering = false
    @State private var isShowingPanel = false

    var body: some View {
        if tabManager.isCardVaultOpen || !AutofillStore.shared.cards(in: tab.loginProfile).isEmpty {
            Button { tabManager.toggleCardVault() } label: {
                Image(systemName: "creditcard")
                    .font(.system(size: 12, weight: .bold))
                    .modifier(ChromeButtonFace(
                        isHovering: isHovering, boxSize: 22, inUrlBar: true, tint: tab.hasCardForm ? .accentColor : nil))
            }
            .accessibilityLabel("Payment Card Vault")
            .onHover { isHovering = $0 }
            .tooltip("Payment Card Vault", keys: Shortcuts.shared.combo(.cardVault)?.caps ?? [])
            .urlBarButton()
            .holdsSidebar(while: tabManager.isCardVaultOpen)
            // presents only once the button is in place; the command bar grows out of this pill, so it waits for that too
            .task(id: isOnScreen && !tabManager.isCommandBarVisible && tabManager.isCardVaultOpen) {
                isShowingPanel = isOnScreen && !tabManager.isCommandBarVisible && tabManager.isCardVaultOpen
            }
            .onChange(of: isShowingPanel) { _, shown in if !shown { tabManager.isCardVaultOpen = false } }
            // the button goes with the page; the flag must too, or the next page opens the vault unasked
            .onDisappear { if tabManager.unlockedContentTab == nil { tabManager.isCardVaultOpen = false } }
            .popover(isPresented: $isShowingPanel, arrowEdge: .bottom) { CardVaultPanel(tab: tab) }
            .transition(Motion.grow(from: 0.8))
        }
    }
}

/// the profile's cards: fill one into this page, or open one, after a cards check, to see, copy or change it
struct CardVaultPanel: View {
    /// how long a revealed number stays on screen; the self-test shortens it
    static var revealFor = Duration.seconds(15)

    let tab: BrowserTab
    @Environment(\.controlActiveState) private var activeState
    @State private var query = ""
    @State private var opened: Opened?
    /// the row whose unlock is under way; one that ends after another click, or the panel's close, opens nothing
    @State private var opening: UUID?
    @State private var editing: SavedCard?
    @State private var isRevealed = false
    @State private var note: String?

    /// a card the owner unlocked, with its secrets, while its row is open
    private struct Opened: Equatable {
        let card: SavedCard
        let number: String
        let code: String?
    }

    private var cards: [SavedCard] {
        let all = AutofillStore.shared.cards(in: tab.loginProfile)
        guard !query.isEmpty else { return all }
        return all.filter { "\($0.label) \($0.holder)".localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        Group {
            if let editing {
                CardEditor(card: editing) { self.editing = nil }
            } else {
                list
            }
        }
        .frame(width: 340)
        .animation(Motion.panel, value: opened)
        .animation(Motion.panel, value: editing)
        .onChange(of: activeState) { _, state in if state != .key { isRevealed = false } }
        .onChange(of: opened) { isRevealed = false }
        .task(id: isRevealed) {
            guard isRevealed else { return }
            try? await Task.sleep(for: Self.revealFor)
            if !Task.isCancelled { isRevealed = false }
        }
        .task(id: note) {
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { note = nil }
        }
        .onDisappear { (opened, opening) = (nil, nil) }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("Payment Cards").font(.body.weight(.semibold))
                InfoButton("Fill puts a card in the card form you last clicked, else the page's own. Only this fills a saved security code.")
                Spacer()
                Button { add() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .tooltip("Add Card")
                    .accessibilityLabel("Add Card")
                Button {
                    SettingsSpotlight.shared.reveal(.cards)
                } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .tooltip("Card Settings")
                    .accessibilityLabel("Card Settings")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            if AutofillStore.shared.cards(in: tab.loginProfile).count >= 3 {
                TextField("Search cards", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
            }
            if cards.isEmpty {
                Text(query.isEmpty ? "No saved cards" : "No matches")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
            ForEach(cards) { card in
                HStack(spacing: 4) {
                    SuggestionRow(
                        icon: "creditcard.fill", title: card.label,
                        detail: card.isExpired ? "Expired \(card.expiry)" : "Expires \(card.expiry)"
                    ) { toggle(card) }
                    Button("Fill") { fill(card) }
                        .controlSize(.small)
                        .padding(.trailing, 4)
                }
                if let opened, opened.card.id == card.id { details(opened) }
            }
            if let note {
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .transition(.opacity)
            }
        }
        .padding(6)
        .animation(Motion.fade, value: note)
    }

    private func details(_ opened: Opened) -> some View {
        let card = opened.card
        return VStack(alignment: .leading, spacing: 6) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                row("Number", isRevealed ? CardBrand.grouped(opened.number) : "•••• \(card.last4)", secret: opened.number,
                    hidden: "Card number")
                if let code = opened.code {
                    row("Security code", isRevealed ? code : "•••", secret: code, hidden: "Security code")
                }
                row("Expiry", card.expiry, plain: card.expiry)
                if !card.holder.isEmpty { row("Name", card.holder, plain: card.holder) }
            }
            .font(.callout)
            HStack {
                Button(isRevealed ? "Hide" : "Reveal") { isRevealed.toggle() }
                Button("Edit…") {
                    (self.opened, opening) = (nil, nil)
                    editing = card
                }
                Spacer()
                Button("Delete", role: .destructive) {
                    if confirmDelete("Delete \(card.label)?", "Its number and security code are removed from your keychain.") {
                        self.opened = nil
                        AutofillStore.shared.delete(card)
                    }
                }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 6)
        .background(CaptureShield())
    }

    /// a secret row's value is never read out: assistive apps hear `hidden`, and "revealed" while it shows
    @ViewBuilder
    private func row(_ title: String, _ shown: String, secret: String? = nil, plain: String? = nil, hidden: String = "")
        -> some View
    {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(shown)
                .monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(secret == nil ? shown : hidden + (isRevealed ? ", revealed" : ", hidden"))
            Button {
                if let secret { NSPasteboard.general.copySecret(secret) } else if let plain {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(plain, forType: .string)
                }
                note = "\(title) copied"
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .tooltip("Copy \(title)")
                .accessibilityLabel("Copy \(title)")
        }
    }

    private func toggle(_ card: SavedCard) {
        let attempt = UUID()
        opening = attempt
        guard opened?.card.id != card.id else { return opened = nil }
        Task {
            guard await OwnerUnlock.authenticate(.cards, "see your \(card.label)"), opening == attempt else { return }
            let (number, code) = await AutofillStore.shared.secrets(for: card, withCode: true)
            guard opening == attempt, let number else { return }
            opened = Opened(card: card, number: number, code: code)
        }
    }

    private func add() {
        (opened, opening) = (nil, nil)
        editing = SavedCard(
            expiryMonth: 1, expiryYear: Calendar.current.component(.year, from: Date()), brand: .other, last4: "",
            profileID: PasswordStore.stored(tab.loginProfile))
    }

    private func fill(_ card: SavedCard) {
        let page = tab.webView.url
        Task {
            guard let target = await Autofill.shared.cardTarget(in: tab) else {
                note = !PasswordStore.isSecure(SitePermissionStore.originString(page) ?? "")
                    ? "Cards fill only on secure pages."
                    : tab.hasCardForm ? "Click the card field to fill, then try again." : "No card form on this page."
                return
            }
            let place = URL(string: target.origin)?.host() ?? target.origin
            let filled = await Autofill.shared.fill(.card(card), into: target, in: tab, by: .popover) { tab.webView.url == page }
            note = filled ? "Filled on \(place)" : "Not filled"
        }
    }
}
