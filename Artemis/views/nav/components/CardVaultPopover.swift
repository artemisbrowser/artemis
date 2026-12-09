// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import Foundation
import SwiftUI
import WebKit

/// url-bar and toolbar button opening the Payment Card Vault popover
struct CardVaultButton: View {
    @Environment(TabManager.self) private var tabManager
    let tab: BrowserTab?
    /// false while a collapsed sidebar holds the button off the window
    var isOnScreen = true
    @State private var isHovering = false
    @State private var isShowingPanel = false

    private var profileID: UUID { tab?.loginProfile ?? tabManager.currentProfile.id }
    private var hasCards: Bool { !AutofillStore.shared.cards(in: profileID).isEmpty }
    private var isCheckoutPage: Bool { tab?.hasCardForm == true }
    private var isVisible: Bool { hasCards || isCheckoutPage || tabManager.isCardVaultOpen }

    var body: some View {
        if isVisible {
            Button {
                tabManager.toggleCardVault()
            } label: {
                Image(systemName: isShowingPanel ? "creditcard.fill" : "creditcard")
                    .font(.system(size: 12, weight: .bold))
                    .modifier(
                        ChromeButtonFace(
                            isHovering: isHovering || isShowingPanel,
                            boxSize: 22,
                            inUrlBar: true,
                            tint: isCheckoutPage && hasCards ? .accentColor : nil))
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .tooltip("Payment Card Vault", keys: ["⌥", "⌘", "Y"])
            .accessibilityLabel("Payment Card Vault")
            .holdsSidebar(while: isShowingPanel)
            .onChange(of: tabManager.isCardVaultOpen, initial: true) { _, open in
                syncPanel(open: open, onScreen: isOnScreen)
            }
            .onChange(of: isOnScreen, initial: true) { _, onScreen in
                syncPanel(open: tabManager.isCardVaultOpen, onScreen: onScreen)
            }
            .onChange(of: isShowingPanel) { _, shown in
                if !shown, tabManager.isCardVaultOpen { tabManager.isCardVaultOpen = false }
            }
            .popover(isPresented: $isShowingPanel, arrowEdge: .bottom) {
                CardVaultPopover(tab: tab, profileID: profileID, profiles: tabManager.profiles) {
                    isShowingPanel = false
                }
            }
            .transition(Motion.grow(from: 0.8))
        }
    }

    private func syncPanel(open: Bool, onScreen: Bool) {
        if open {
            if onScreen { isShowingPanel = true }
        } else if isShowingPanel {
            isShowingPanel = false
        }
    }
}

/// popover listing a profile's saved payment cards with 1-click fill, concealed copy and inline add/edit
struct CardVaultPopover: View {
    let tab: BrowserTab?
    let profileID: UUID
    let profiles: [Profile]
    let close: () -> Void

    @State private var query = ""
    @State private var revealedNumbers: [SavedCard.ID: String] = [:]
    @State private var revealedCVCs: [SavedCard.ID: String] = [:]
    @State private var feedback: CardFeedback?
    @State private var confirmDeleteID: SavedCard.ID?
    @State private var draft: CardDraft?
    @State private var hoveringAdd = false
    @State private var hoveringSettings = false

    private var store: AutofillStore { .shared }
    private var allCards: [SavedCard] { store.cards(in: profileID) }

    private var filteredCards: [SavedCard] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return allCards }
        return allCards.filter { card in
            card.nickname.lowercased().contains(needle)
                || card.brand.name.lowercased().contains(needle)
                || card.holder.lowercased().contains(needle)
                || card.last4.contains(needle)
                || card.expiry.contains(needle)
        }
    }

    private var isShowingSecrets: Bool {
        !revealedNumbers.isEmpty || !revealedCVCs.isEmpty || draft != nil
    }

    var body: some View {
        Group {
            if let draft {
                VaultCardForm(
                    draft: draft,
                    profiles: profiles,
                    onCancel: { self.draft = nil },
                    onSaved: { self.draft = nil }
                )
            } else {
                vaultList
            }
        }
        .frame(width: 356)
        .background {
            if isShowingSecrets { CaptureShield() }
        }
        .onDisappear {
            revealedNumbers.removeAll()
            revealedCVCs.removeAll()
            confirmDeleteID = nil
        }
        .task(id: feedback) {
            guard feedback != nil else { return }
            try? await Task.sleep(for: .seconds(2.4))
            if !Task.isCancelled {
                withAnimation(Motion.fade) { feedback = nil }
            }
        }
    }

    private var vaultList: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if store.isUnreadable {
                Label("Could not read saved cards from disk.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12)
            }

            if allCards.count >= 3 {
                searchField
                    .padding(.horizontal, 12)
            }

            if allCards.isEmpty {
                emptyState
            } else if filteredCards.isEmpty {
                VStack(spacing: 6) {
                    Text("No matching cards")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Button("Clear Search") { query = "" }
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(filteredCards) { card in
                            VaultCardTile(
                                card: card,
                                canFill: tab != nil,
                                isCheckoutPage: tab?.hasCardForm == true,
                                revealedNumber: revealedNumbers[card.id],
                                revealedCVC: revealedCVCs[card.id],
                                feedback: feedback?.cardID == card.id ? feedback : nil,
                                isConfirmingDelete: confirmDeleteID == card.id,
                                onToggleReveal: { toggleReveal(card) },
                                onFill: { fill(card) },
                                onCopyNumber: { copyNumber(card) },
                                onCopyExpiry: { copyExpiry(card) },
                                onCopyCVC: { copyCVC(card) },
                                onCopyName: { copyName(card) },
                                onEdit: { beginEdit(card) },
                                onRequestDelete: {
                                    withAnimation(Motion.fade) { confirmDeleteID = card.id }
                                },
                                onCancelDelete: {
                                    withAnimation(Motion.fade) { confirmDeleteID = nil }
                                },
                                onConfirmDelete: { delete(card) }
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: 430)
            }
        }
        .padding(.top, 12)
        .padding(.bottom, allCards.isEmpty ? 12 : 0)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "creditcard.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("Card Vault")
                .font(.system(size: 13, weight: .semibold))
            if !allCards.isEmpty {
                Text("\(allCards.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.primary.opacity(0.08)))
            }
            Spacer(minLength: 0)
            Button {
                beginAdd()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                    Text("Add Card")
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.primary.opacity(hoveringAdd ? 0.14 : 0.08)))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hoveringAdd = $0 }
            .animation(Motion.hover, value: hoveringAdd)
            .disabled(store.isUnreadable)

            Button {
                close()
                ProfilesNavigator.show(.autofill, for: profileID)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(.primary.opacity(hoveringSettings ? 0.12 : 0)))
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hoveringSettings = $0 }
            .animation(Motion.hover, value: hoveringSettings)
            .tooltip("Manage Cards in Settings")
            .accessibilityLabel("Manage Cards in Settings")
        }
        .padding(.horizontal, 12)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Search cards…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.primary.opacity(0.06)))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "creditcard")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary)
            VStack(spacing: 3) {
                Text("No Saved Cards")
                    .font(.system(size: 13, weight: .semibold))
                Text("Keep payment cards in your Mac's Keychain for one-click fill and auto-clearing copy.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                beginAdd()
            } label: {
                Label("Add Card", systemImage: "plus")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(store.isUnreadable)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
    }

    // MARK: - Actions

    private func beginAdd() {
        confirmDeleteID = nil
        draft = CardDraft.new(profileID: profileID)
    }

    private func beginEdit(_ card: SavedCard) {
        confirmDeleteID = nil
        Task {
            guard await OwnerUnlock.authenticate(.cards, "edit your \(card.label)") else { return }
            let number = CardBrand.grouped(store.number(for: card) ?? "")
            let cvc = card.hasSecurityCode ? (store.securityCode(for: card) ?? "") : ""
            draft = CardDraft(existing: card, number: number, securityCode: cvc)
        }
    }

    private func delete(_ card: SavedCard) {
        revealedNumbers.removeValue(forKey: card.id)
        revealedCVCs.removeValue(forKey: card.id)
        confirmDeleteID = nil
        store.delete(card)
    }

    private func toggleReveal(_ card: SavedCard) {
        if revealedNumbers[card.id] != nil {
            withAnimation(Motion.fade) {
                revealedNumbers.removeValue(forKey: card.id)
                revealedCVCs.removeValue(forKey: card.id)
            }
            return
        }
        Task {
            guard await OwnerUnlock.authenticate(.cards, "reveal your \(card.label)") else { return }
            guard let number = store.number(for: card) else {
                showFeedback(for: card.id, "Could not read card from Keychain", icon: "exclamationmark.triangle", tone: .warning)
                return
            }
            let cvc = card.hasSecurityCode ? store.securityCode(for: card) : nil
            withAnimation(Motion.fade) {
                revealedNumbers[card.id] = number
                if let cvc { revealedCVCs[card.id] = cvc }
            }
        }
    }

    private func fill(_ card: SavedCard) {
        guard let tab else { return }
        let page = tab.webView.url
        Task {
            guard let target = await Autofill.shared.cardTarget(in: tab) else {
                let insecure = page.flatMap { SitePermissionStore.originString($0) }
                    .map { !PasswordStore.isSecure($0) } ?? true
                showFeedback(
                    for: card.id,
                    insecure ? "HTTPS required to fill cards" : "No card fields found on this page",
                    icon: insecure ? "lock.slash" : "exclamationmark.circle", tone: .warning)
                return
            }
            let filled = await Autofill.shared.fill(.card(card), into: target, in: tab, by: .popover) {
                tab.webView.url == page
            }
            if filled {
                showFeedback(for: card.id, "Filled on this page", icon: "checkmark.circle.fill", tone: .success)
            } else {
                showFeedback(
                    for: card.id, "Could not fill this card here", icon: "exclamationmark.triangle", tone: .warning)
            }
        }
    }

    private func copyNumber(_ card: SavedCard) {
        Task {
            guard await OwnerUnlock.authenticate(.cards, "copy the card number for \(card.label)") else { return }
            guard let number = store.number(for: card) else {
                showFeedback(for: card.id, "Could not read card from Keychain", icon: "exclamationmark.triangle", tone: .warning)
                return
            }
            CardClipboard.copy(number)
            showFeedback(for: card.id, "Number copied (clears in 30s)", icon: "checkmark.circle.fill", tone: .success)
        }
    }

    private func copyExpiry(_ card: SavedCard) {
        CardClipboard.copy(card.expiry)
        showFeedback(for: card.id, "Expiry copied (clears in 30s)", icon: "checkmark.circle.fill", tone: .success)
    }

    private func copyCVC(_ card: SavedCard) {
        Task {
            guard await OwnerUnlock.authenticate(.cards, "copy the security code for \(card.label)") else { return }
            guard let cvc = store.securityCode(for: card), !cvc.isEmpty else {
                showFeedback(for: card.id, "No security code saved", icon: "exclamationmark.circle", tone: .warning)
                return
            }
            CardClipboard.copy(cvc)
            showFeedback(for: card.id, "CVC copied (clears in 30s)", icon: "checkmark.circle.fill", tone: .success)
        }
    }

    private func copyName(_ card: SavedCard) {
        guard !card.holder.isEmpty else { return }
        CardClipboard.copy(card.holder)
        showFeedback(for: card.id, "Name copied (clears in 30s)", icon: "checkmark.circle.fill", tone: .success)
    }

    private func showFeedback(for cardID: SavedCard.ID, _ text: String, icon: String, tone: CardFeedback.Tone) {
        withAnimation(Motion.fade) {
            feedback = CardFeedback(cardID: cardID, text: text, icon: icon, tone: tone)
        }
    }
}

private struct CardFeedback: Equatable {
    enum Tone: Equatable { case success, warning }

    let cardID: SavedCard.ID
    let text: String
    let icon: String
    let tone: Tone
    let nonce = UUID()
}

/// subtle native colour palette for each card network
private struct CardVisualStyle {
    let start: Color
    let end: Color
    let badgeText: String

    init(brand: CardBrand) {
        switch brand {
        case .visa:
            start = Color(red: 0.08, green: 0.14, blue: 0.30)
            end = Color(red: 0.13, green: 0.24, blue: 0.48)
            badgeText = "VISA"
        case .mastercard:
            start = Color(red: 0.12, green: 0.13, blue: 0.16)
            end = Color(red: 0.20, green: 0.18, blue: 0.17)
            badgeText = "MASTERCARD"
        case .amex:
            start = Color(red: 0.09, green: 0.22, blue: 0.26)
            end = Color(red: 0.14, green: 0.33, blue: 0.38)
            badgeText = "AMEX"
        case .discover:
            start = Color(red: 0.16, green: 0.13, blue: 0.11)
            end = Color(red: 0.26, green: 0.19, blue: 0.14)
            badgeText = "DISCOVER"
        case .diners:
            start = Color(red: 0.14, green: 0.16, blue: 0.21)
            end = Color(red: 0.21, green: 0.24, blue: 0.31)
            badgeText = "DINERS"
        case .jcb:
            start = Color(red: 0.13, green: 0.16, blue: 0.22)
            end = Color(red: 0.19, green: 0.25, blue: 0.31)
            badgeText = "JCB"
        case .unionpay:
            start = Color(red: 0.12, green: 0.18, blue: 0.23)
            end = Color(red: 0.19, green: 0.27, blue: 0.32)
            badgeText = "UNIONPAY"
        case .maestro:
            start = Color(red: 0.13, green: 0.15, blue: 0.20)
            end = Color(red: 0.21, green: 0.23, blue: 0.29)
            badgeText = "MAESTRO"
        case .other:
            start = Color(red: 0.15, green: 0.16, blue: 0.19)
            end = Color(red: 0.22, green: 0.24, blue: 0.28)
            badgeText = "CARD"
        }
    }
}

private struct CardBrandEmblem: View {
    let brand: CardBrand

    var body: some View {
        let style = CardVisualStyle(brand: brand)
        HStack(spacing: 5) {
            if brand == .mastercard {
                HStack(spacing: -5) {
                    Circle().fill(Color(red: 0.86, green: 0.27, blue: 0.23).opacity(0.92)).frame(width: 11, height: 11)
                    Circle().fill(Color(red: 0.92, green: 0.62, blue: 0.21).opacity(0.90)).frame(width: 11, height: 11)
                }
            } else if brand == .discover {
                Circle().fill(Color(red: 0.90, green: 0.48, blue: 0.18)).frame(width: 7, height: 7)
            }
            Text(style.badgeText)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .tracking(0.9)
                .foregroundStyle(.white.opacity(0.85))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Capsule().fill(.white.opacity(0.11)))
    }
}

private struct VaultCardTile: View {
    let card: SavedCard
    let canFill: Bool
    let isCheckoutPage: Bool
    let revealedNumber: String?
    let revealedCVC: String?
    let feedback: CardFeedback?
    let isConfirmingDelete: Bool
    let onToggleReveal: () -> Void
    let onFill: () -> Void
    let onCopyNumber: () -> Void
    let onCopyExpiry: () -> Void
    let onCopyCVC: () -> Void
    let onCopyName: () -> Void
    let onEdit: () -> Void
    let onRequestDelete: () -> Void
    let onCancelDelete: () -> Void
    let onConfirmDelete: () -> Void

    @State private var hoveringReveal = false
    @State private var hoveringMore = false

    private var style: CardVisualStyle { CardVisualStyle(brand: card.brand) }
    private var isRevealed: Bool { revealedNumber != nil }

    var body: some View {
        VStack(spacing: 0) {
            cardFace
            actionBar
            if isConfirmingDelete {
                deleteConfirmation
            } else if let feedback {
                feedbackStrip(feedback)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(.primary.opacity(0.05)))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(.primary.opacity(0.08), lineWidth: 0.75))
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private var cardFace: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 6) {
                if card.nickname.isEmpty {
                    CardBrandEmblem(brand: card.brand)
                } else {
                    Text(card.nickname)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)
                    CardBrandEmblem(brand: card.brand)
                }
                Spacer(minLength: 4)
                if card.isExpired {
                    Text("Expired")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.42))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.22)))
                }
                Button(action: onToggleReveal) {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(hoveringReveal || isRevealed ? 0.95 : 0.7))
                        .frame(width: 24, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(.white.opacity(hoveringReveal ? 0.16 : 0)))
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hoveringReveal = $0 }
                .animation(Motion.hover, value: hoveringReveal)
                .tooltip(isRevealed ? "Hide Card Details" : "Reveal Card Details")
                .accessibilityLabel(isRevealed ? "Hide card details" : "Reveal card details")

                Button {
                    NativeMenu.popUp([
                        ("Edit Card…", onEdit),
                        nil,
                        ("Delete Card", onRequestDelete),
                    ])
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(hoveringMore ? 0.95 : 0.7))
                        .frame(width: 24, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(.white.opacity(hoveringMore ? 0.16 : 0)))
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hoveringMore = $0 }
                .animation(Motion.hover, value: hoveringMore)
                .tooltip("More")
                .accessibilityLabel("Card actions")
            }

            Text(revealedNumber.map(CardBrand.grouped) ?? card.maskedNumber)
                .font(.system(size: 14.5, weight: .medium, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.96))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .contentTransition(.numericText())

            HStack(alignment: .bottom, spacing: 8) {
                Text(card.holder.isEmpty ? "Cardholder" : card.holder)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(card.holder.isEmpty ? 0.45 : 0.86))
                    .lineLimit(1)
                Spacer(minLength: 6)
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Text("EXP")
                            .font(.system(size: 8.5, weight: .semibold))
                            .tracking(0.5)
                            .foregroundStyle(.white.opacity(0.52))
                        Text(card.expiry)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    if card.hasSecurityCode {
                        HStack(spacing: 3) {
                            Text("CVC")
                                .font(.system(size: 8.5, weight: .semibold))
                                .tracking(0.5)
                                .foregroundStyle(.white.opacity(0.55))
                            Text(revealedCVC ?? String(repeating: "•", count: card.brand.securityCodeLength))
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.92))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.white.opacity(0.13)))
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            ZStack {
                LinearGradient(
                    colors: [style.start, style.end],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing)
                LinearGradient(
                    colors: [.white.opacity(0.10), .clear, .black.opacity(0.12)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing)
            }
        }
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 12, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 12,
                style: .continuous
            )
            .strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
    }

    private var actionBar: some View {
        HStack(spacing: 5) {
            VaultActionChip(
                title: "Fill",
                icon: "arrow.down.doc.fill",
                emphasized: canFill && isCheckoutPage,
                disabled: !canFill,
                action: onFill)
            VaultActionChip(title: "Number", icon: "doc.on.doc", action: onCopyNumber)
            VaultActionChip(title: "Exp", icon: nil, action: onCopyExpiry)
            if card.hasSecurityCode {
                VaultActionChip(title: "CVC", icon: nil, action: onCopyCVC)
            }
            if !card.holder.isEmpty {
                VaultActionChip(title: "Name", icon: nil, action: onCopyName)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
    }

    private func feedbackStrip(_ item: CardFeedback) -> some View {
        HStack(spacing: 5) {
            Image(systemName: item.icon)
                .font(.system(size: 10.5, weight: .semibold))
            Text(item.text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(item.tone == .success ? Color.green : Color.orange)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.primary.opacity(0.04))
    }

    private var deleteConfirmation: some View {
        HStack(spacing: 8) {
            Text("Remove from Keychain?")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("Cancel", action: onCancelDelete)
                .controlSize(.small)
            Button("Delete", role: .destructive, action: onConfirmDelete)
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.red.opacity(0.08))
    }
}

private struct VaultActionChip: View {
    let title: String
    let icon: String?
    var emphasized = false
    var disabled = false
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 11, weight: emphasized ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(
                emphasized
                    ? Color.white
                    : Color.primary.opacity(disabled ? 0.35 : (isHovering ? 0.95 : 0.8)))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        emphasized
                            ? Color.accentColor.opacity(isHovering ? 0.9 : 1)
                            : Color.primary.opacity(isHovering && !disabled ? 0.12 : 0.06)))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .animation(Motion.hover, value: isHovering)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { isHovering = $0 }
    }
}

// MARK: - Inline Add / Edit Form

private struct CardDraft: Equatable {
    var id: UUID
    var isNew: Bool
    var nickname: String
    var number: String
    var holder: String
    var expiryMonth: Int
    var expiryYear: Int
    var securityCode: String
    var profileID: UUID
    var existingBrand: CardBrand
    var last4: String
    var created: Date
    var lastUsed: Date?

    static func new(profileID: UUID) -> CardDraft {
        let now = Calendar.current.dateComponents([.year, .month], from: Date())
        return CardDraft(
            id: UUID(),
            isNew: true,
            nickname: "",
            number: "",
            holder: "",
            expiryMonth: now.month ?? 1,
            expiryYear: (now.year ?? 2026) + 2,
            securityCode: "",
            profileID: profileID,
            existingBrand: .other,
            last4: "",
            created: Date(),
            lastUsed: nil)
    }

    init(
        id: UUID, isNew: Bool, nickname: String, number: String, holder: String, expiryMonth: Int,
        expiryYear: Int, securityCode: String, profileID: UUID, existingBrand: CardBrand, last4: String,
        created: Date, lastUsed: Date?
    ) {
        self.id = id
        self.isNew = isNew
        self.nickname = nickname
        self.number = number
        self.holder = holder
        self.expiryMonth = expiryMonth
        self.expiryYear = expiryYear
        self.securityCode = securityCode
        self.profileID = profileID
        self.existingBrand = existingBrand
        self.last4 = last4
        self.created = created
        self.lastUsed = lastUsed
    }

    init(existing card: SavedCard, number: String, securityCode: String) {
        self.id = card.id
        self.isNew = false
        self.nickname = card.nickname
        self.number = number
        self.holder = card.holder
        self.expiryMonth = card.expiryMonth
        self.expiryYear = card.expiryYear
        self.securityCode = securityCode
        self.profileID = card.profile
        self.existingBrand = card.brand
        self.last4 = card.last4
        self.created = card.created
        self.lastUsed = card.lastUsed
    }

    var detectedBrand: CardBrand {
        let digits = number.filter(\.isNumber)
        return digits.isEmpty ? existingBrand : CardBrand(number: digits)
    }

    var previewNumber: String {
        let digits = number.filter(\.isNumber)
        if !digits.isEmpty { return CardBrand.grouped(digits) }
        if !last4.isEmpty { return "•••• •••• •••• \(last4)" }
        return "•••• •••• •••• ••••"
    }

    var isExpired: Bool {
        let now = Calendar.current.dateComponents([.year, .month], from: Date())
        return (expiryYear, expiryMonth) < (now.year ?? 0, now.month ?? 0)
    }
}

private struct VaultCardForm: View {
    @State var draft: CardDraft
    let profiles: [Profile]
    let onCancel: () -> Void
    let onSaved: () -> Void

    @State private var refused = false
    @FocusState private var focusedField: Field?

    private enum Field { case number, nickname, holder, cvc }

    private var years: [Int] {
        let now = Calendar.current.component(.year, from: Date())
        return Array(Set(Array(now...(now + 15)) + [draft.expiryYear])).sorted()
    }

    private var numberDigits: String { draft.number.filter(\.isNumber) }
    private var cvcDigits: String { draft.securityCode.filter(\.isNumber) }

    private var isNumberValid: Bool {
        numberDigits.isEmpty ? !draft.isNew : CardBrand.isValid(numberDigits)
    }

    private var isCVCValid: Bool {
        draft.securityCode.trimmingCharacters(in: .whitespaces).isEmpty
            || CardBrand.isValidSecurityCode(draft.securityCode)
    }

    private var validationProblem: String? {
        if refused { return "Your keychain didn't keep this card, so it wasn't saved." }
        let finished = focusedField != .number || numberDigits.count >= (draft.detectedBrand.lengths.last ?? 19)
        if !numberDigits.isEmpty, finished, !CardBrand.isValid(numberDigits) {
            return "That isn't a valid card number."
        }
        if !draft.securityCode.trimmingCharacters(in: .whitespaces).isEmpty,
            focusedField != .cvc, !CardBrand.isValidSecurityCode(draft.securityCode)
        {
            return "Security code must be 3 or 4 digits."
        }
        if draft.isExpired { return "This card has expired." }
        return nil
    }

    private var canSave: Bool {
        isNumberValid && isCVCValid && !draft.isExpired
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    onCancel()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Vault")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Spacer()
                Text(draft.isNew ? "Add Card" : "Edit Card")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                // balances the leading back button so the title stays centred
                Text("Vault").font(.system(size: 12)).opacity(0).accessibilityHidden(true)
            }

            livePreview

            VStack(alignment: .leading, spacing: 8) {
                labeledField("Card Number") {
                    HStack(spacing: 6) {
                        TextField(
                            "1234 5678 9012 3456",
                            text: Binding(
                                get: { draft.number },
                                set: { draft.number = CardBrand.grouped($0) })
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                        .focused($focusedField, equals: .number)
                        if !numberDigits.isEmpty, CardBrand.isValid(numberDigits) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(.green)
                        }
                    }
                }

                labeledField("Nickname (optional)") {
                    TextField("Personal Visa, Company Amex…", text: $draft.nickname)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                        .focused($focusedField, equals: .nickname)
                }

                labeledField("Name on Card") {
                    TextField("Cardholder name", text: $draft.holder)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                        .focused($focusedField, equals: .holder)
                }

                HStack(alignment: .top, spacing: 10) {
                    labeledField("Expiry") {
                        HStack(spacing: 4) {
                            Picker("Month", selection: $draft.expiryMonth) {
                                ForEach(1...12, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            Text("/").foregroundStyle(.secondary)
                            Picker("Year", selection: $draft.expiryYear) {
                                ForEach(years, id: \.self) { Text(String(format: "%02d", $0 % 100)).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }

                    labeledField("CVC (optional)") {
                        TextField(
                            draft.detectedBrand == .amex ? "4 digits" : "3 digits",
                            text: Binding(
                                get: { draft.securityCode },
                                set: { draft.securityCode = String($0.filter(\.isNumber).prefix(4)) })
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                        .focused($focusedField, equals: .cvc)
                    }
                }

                if profiles.count > 1 {
                    labeledField("Profile") {
                        Picker("Profile", selection: $draft.profileID) {
                            ForEach(profiles) { profile in
                                Text(profile.name).tag(profile.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

            if let problem = validationProblem {
                Text(problem)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Card number and optional CVC stay in your Mac's Keychain.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(draft.isNew ? "Save Card" : "Update Card", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
            .controlSize(.regular)
        }
        .padding(12)
        .onAppear {
            if draft.isNew { focusedField = .number }
        }
    }

    private var livePreview: some View {
        let style = CardVisualStyle(brand: draft.detectedBrand)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                if draft.nickname.trimmingCharacters(in: .whitespaces).isEmpty {
                    CardBrandEmblem(brand: draft.detectedBrand)
                } else {
                    Text(draft.nickname)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)
                    CardBrandEmblem(brand: draft.detectedBrand)
                }
                Spacer()
                if !cvcDigits.isEmpty {
                    Text("CVC \(String(repeating: "•", count: cvcDigits.count))")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.white.opacity(0.14)))
                }
            }
            Text(draft.previewNumber)
                .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
            HStack {
                Text(draft.holder.isEmpty ? "Cardholder" : draft.holder)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(draft.holder.isEmpty ? 0.45 : 0.85))
                    .lineLimit(1)
                Spacer()
                Text(String(format: "%02d/%02d", draft.expiryMonth, draft.expiryYear % 100))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            LinearGradient(colors: [style.start, style.end], startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
    }

    private func labeledField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func save() {
        let card = SavedCard(
            id: draft.id,
            nickname: draft.nickname.trimmingCharacters(in: .whitespaces),
            holder: draft.holder.trimmingCharacters(in: .whitespaces),
            expiryMonth: draft.expiryMonth,
            expiryYear: draft.expiryYear,
            brand: draft.detectedBrand,
            last4: numberDigits.isEmpty ? draft.last4 : String(numberDigits.suffix(4)),
            hasSecurityCode: !cvcDigits.isEmpty,
            created: draft.created,
            updated: Date(),
            lastUsed: draft.lastUsed,
            profileID: PasswordStore.stored(draft.profileID))
        let saved = AutofillStore.shared.save(
            card,
            number: numberDigits.isEmpty ? nil : numberDigits,
            code: cvcDigits.isEmpty ? nil : cvcDigits)
        if saved {
            onSaved()
        } else {
            refused = true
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
        .onDisappear { opened = nil }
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
                    self.opened = nil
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
        guard opened?.card.id != card.id else { return opened = nil }
        Task {
            guard await OwnerUnlock.authenticate(.cards, "see your \(card.label)"),
                let number = AutofillStore.shared.number(for: card)
            else { return }
            opened = Opened(card: card, number: number, code: AutofillStore.shared.securityCode(for: card))
        }
    }

    private func add() {
        opened = nil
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
