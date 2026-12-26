// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// one profile's details and cards, and how Artemis offers them
struct AutofillSettings: View {
    let profileID: Profile.ID
    @AppStorage(AutofillStore.fillAddressesKey) private var fillsAddresses = true
    @AppStorage(AutofillStore.fillCardsKey) private var fillsCards = true
    @AppStorage(AutofillStore.offerToSaveKey) private var offersToSave = true
    @State private var editingAddress: SavedAddress?
    @State private var editingCard: SavedCard?
    private var store: AutofillStore { .shared }

    var body: some View {
        SettingsPage {
            if store.isUnreadable {
                Label("Artemis couldn't read its saved details and cards, so nothing new will be saved.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.warning)
                    .padding(.horizontal, 10)
            }

            SettingsCard(title: "Your Details", info: "Only this profile's. They stay on this Mac.") {
                ForEach(store.addresses(in: profileID)) { address in
                    savedRow(
                        address.name.isEmpty ? address.summary : address.name, address.name.isEmpty ? nil : address.summary,
                        edit: { open(address) }
                    ) {
                        if confirmDelete("Delete \(address.name.isEmpty ? "these details" : address.name)?", address.summary) { store.delete(address) }
                    }
                }
                Button("Add Details…") { editingAddress = SavedAddress(profileID: PasswordStore.stored(profileID)) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .settingsAnchor(.addresses)
            }

            SettingsCard(
                title: "Cards",
                info: "Card numbers stay in your keychain. A security code is kept only if you add one, fills only from the Payment Card Vault and never reaches an agent."
            ) {
                ForEach(store.cards(in: profileID)) { card in
                    savedRow(
                        card.label, card.holder.isEmpty ? "Expires \(card.expiry)" : "\(card.holder), expires \(card.expiry)",
                        edit: { open(card) }
                    ) {
                        if confirmDelete("Delete \(card.label)?", "Its number and security code are removed from your keychain.") { store.delete(card) }
                    }
                }
                Button("Add Card…") {
                    editingCard = SavedCard(
                        expiryMonth: 1, expiryYear: Calendar.current.component(.year, from: Date()), brand: .other,
                        last4: "", profileID: PasswordStore.stored(profileID))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsAnchor(.cards)
            }

            SettingsCard(title: "Options", info: "These apply to every profile.") {
                SettingsToggle(
                    title: "Fill details", info: "Suggests your saved details in the fields they have a value for.",
                    isOn: $fillsAddresses.undoable("Fill Details"))
                .settingsAnchor(.fillAddresses)
                SettingsToggle(
                    title: "Fill cards", info: "Suggests a saved card when you click into a card field on a secure page.",
                    isOn: $fillsCards.undoable("Fill Cards"))
                .settingsAnchor(.fillCards)
                SettingsToggle(
                    title: "Offer to save",
                    info: "Asks to save new details or a card after you submit a form. Incognito windows never save.",
                    isOn: $offersToSave.undoable("Offer to Save"))
                .settingsAnchor(.offerToSaveAutofill)
            }

            SettingsCard(
                title: "Ask for \(OwnerUnlock.method)",
                info: "Locking, sleeping or switching user always asks again. These apply to every profile."
            ) {
                UnlockPicker(.cards, info: "Covers filling cards and seeing their numbers.")
                    .settingsAnchor(.unlockCards)
                UnlockPicker(.addresses, info: "Covers filling and editing your details.")
                    .settingsAnchor(.unlockAddresses)
            }
        }
        .sheet(item: $editingAddress) { AddressEditor(address: $0) }
        .sheet(item: $editingCard) { CardEditor(card: $0) { editingCard = nil }.frame(width: 400) }
        // a saved card or address leaves the screen when the Mac locks or sleeps
        .onReceive(NotificationCenter.default.publisher(for: OwnerUnlock.away)) { _ in (editingAddress, editingCard) = (nil, nil) }
    }

    private func savedRow(
        _ title: String, _ detail: String?, edit: @escaping () -> Void, delete: @escaping () -> Void
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 12)
            Button("Edit", action: edit).controlSize(.small)
            Button(role: .destructive, action: delete) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .tooltip("Delete")
                .accessibilityLabel("Delete")
        }
    }

    private func open(_ address: SavedAddress) {
        Task { if await OwnerUnlock.authenticate(.addresses, "edit your details") { editingAddress = address } }
    }

    private func open(_ card: SavedCard) {
        Task { if await OwnerUnlock.authenticate(.cards, "see your \(card.label)") { editingCard = card } }
    }
}

/// why something wasn't saved; VoiceOver reads the words alone
struct WarningNote: View {
    let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.warning)
                .accessibilityHidden(true)
            Text(message).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
    }
}

/// a grouped form whose ideal height is its rows, so a fitted sheet shows them all and scrolls only when it
/// gets less room than that. also its maximum: AppKit offers a sheet its title bar's 32 pt too when it is
/// the first since its window changed size. it never drops, so taking rows away moves no buttons
private struct FittedForm: ViewModifier {
    @State private var height: CGFloat?

    func body(content: Content) -> some View {
        content
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom
            } action: { _, rows in
                height = max(height ?? 0, rows)
            }
            .frame(idealHeight: height, maxHeight: height)
    }
}

/// a name, plus only the parts the person added: company, address, phone, email
private struct AddressEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var address: SavedAddress
    @State private var added: Set<Part> = []
    @FocusState private var focused: Part?
    @State private var refused = false

    private enum Part: CaseIterable {
        case company, address, phone, email

        var label: String {
            switch self {
            case .company: "Company"
            case .address: "Address"
            case .phone: "Phone"
            case .email: "Email"
            }
        }

        var icon: String {
            switch self {
            case .company: "building.2"
            case .address: "house"
            case .phone: "phone"
            case .email: "envelope"
            }
        }

        var fields: [WritableKeyPath<SavedAddress, String>] {
            switch self {
            case .company: [\.organization]
            case .address: [\.street, \.city, \.region, \.postalCode, \.country]
            case .phone: [\.phone]
            case .email: [\.email]
            }
        }
    }

    private static let countries: [(code: String, name: String)] = Locale.Region.isoRegions
        .map(\.identifier).filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }
        .compactMap { code in Locale.current.localizedString(forRegionCode: code).map { (code, $0) } }
        .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }

    private func shows(_ part: Part) -> Bool {
        added.contains(part) || part.fields.contains { !address[keyPath: $0].isEmpty }
    }

    private var isEmpty: Bool {
        address.name.isEmpty && !Part.allCases.contains { $0.fields.contains { !address[keyPath: $0].isEmpty } }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("First name", text: $address.givenName)
                    TextField("Last name", text: $address.familyName)
                }
                if shows(.company) { Section { line(.company, $address.organization) } }
                if shows(.address) {
                    Section {
                        TextField("Street", text: $address.street, axis: .vertical).lineLimit(1...3)
                            .focused($focused, equals: .address)
                        TextField("Town or city", text: $address.city)
                        TextField("State or region", text: $address.region)
                        TextField("Postcode", text: $address.postalCode)
                        Picker("Country", selection: $address.country) {
                            Text("None").tag("")
                            ForEach(Self.countries, id: \.code) { Text($0.name).tag($0.code) }
                        }
                    } header: {
                        HStack {
                            Text("Address")
                            Spacer()
                            removeButton(.address)
                        }
                    }
                }
                if shows(.phone) { Section { line(.phone, $address.phone) } }
                if shows(.email) { Section { line(.email, $address.email) } }
            }
            .modifier(FittedForm())
            HStack {
                let missing = Part.allCases.filter { !shows($0) }
                if !missing.isEmpty {
                    Menu {
                        ForEach(missing, id: \.self) { part in
                            Button(part.label, systemImage: part.icon) {
                                added.insert(part)
                                DispatchQueue.main.async { focused = part }
                            }
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    .fixedSize()
                }
                if refused {
                    WarningNote("Artemis couldn't write to disk, so these details weren't saved.")
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if AutofillStore.shared.saveNow(address) { dismiss() } else { refused = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isEmpty)
            }
            .padding()
        }
        .frame(width: 420)
        .presentationSizing(.fitted)
    }

    private func line(_ part: Part, _ text: Binding<String>) -> some View {
        HStack {
            TextField(part.label, text: text).focused($focused, equals: part)
            removeButton(part)
        }
    }

    private func removeButton(_ part: Part) -> some View {
        Button {
            for field in part.fields { address[keyPath: field] = "" }
            added.remove(part)
        } label: {
            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .tooltip("Remove \(part.label)")
        .accessibilityLabel("Remove \(part.label)")
    }
}

/// opened only through a cards check
struct CardEditor: View {
    @State var card: SavedCard
    let close: () -> Void
    @State private var number = ""
    @State private var code = ""
    /// the card has a code the Keychain didn't give; left blank, it is kept
    @State private var hasUnreadCode = false
    @State private var isLoaded = false
    @State private var isSaving = false
    @State private var refused = false
    @FocusState private var editingNumber: Bool

    private var isNew: Bool { !AutofillStore.shared.cards.contains { $0.id == card.id } }
    private var years: [Int] {
        let now = Calendar.current.component(.year, from: Date())
        return Array(Set(Array(now...(now + 15)) + [card.expiryYear])).sorted()
    }

    /// spaced as printed; while not being typed, every digit but the last four hidden
    private var shownNumber: Binding<String> {
        Binding(
            get: {
                let hidden = number.filter(\.isNumber).count - 4
                guard !editingNumber, hidden > 0 else { return number }
                var seen = 0
                return String(number.map { c -> Character in
                    guard c.isNumber else { return c }
                    seen += 1
                    return seen <= hidden ? "•" : c
                })
            },
            set: { if editingNumber { number = CardBrand.grouped($0) } })
    }

    private var problem: String? {
        let digits = number.filter(\.isNumber)
        let finished = !editingNumber || digits.count >= CardBrand(number: digits).lengths.last ?? 19
        if !digits.isEmpty, finished, !CardBrand.isValid(digits) { return "That isn't a valid card number." }
        if !isCodeValid { return "The security code needs \(codeLength) digits." }
        return card.isExpired ? "This card has expired." : nil
    }

    private var codeLength: Int { (number.isEmpty ? card.brand : CardBrand(number: number)) == .amex ? 4 : 3 }
    private var isCodeValid: Bool { code.isEmpty || code.count == codeLength }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Nickname", text: $card.nickname, prompt: Text("Optional"))
                    TextField("Card number", text: shownNumber, prompt: Text(isNew ? "" : "•••• \(card.last4)"))
                        .focused($editingNumber)
                    TextField("Name on card", text: $card.holder)
                    LabeledContent("Expiry") {
                        HStack(spacing: 6) {
                            Picker("Expiry month", selection: $card.expiryMonth) {
                                ForEach(1...12, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                            }
                            .fixedSize()
                            Text("/").foregroundStyle(.secondary)
                            Picker("Expiry year", selection: $card.expiryYear) {
                                ForEach(years, id: \.self) { Text(String($0)).tag($0) }
                            }
                            .fixedSize()
                        }
                        .labelsHidden()
                    }
                    SecureField(
                        "Security code", text: Binding(get: { code }, set: { code = String($0.filter(\.isNumber).prefix(4)) }),
                        prompt: Text("Optional"))
                }
            }
            .modifier(FittedForm())
            HStack {
                // beside the buttons, so it never changes the form's height
                if let message = refused ? "Your keychain didn't keep this card, so it wasn't saved." : problem {
                    WarningNote(message)
                }
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Button("Save") {
                    card.nickname = card.nickname.trimmingCharacters(in: .whitespaces)
                    let code = hasUnreadCode && code.isEmpty ? nil : code
                    (isSaving, refused) = (true, false)
                    Task {
                        let isKept = await AutofillStore.shared.saveInBackground(card, number: number.isEmpty ? nil : number, code: code)
                        isSaving = false
                        if isKept { close() } else { refused = true }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isLoaded || isSaving || (number.isEmpty ? isNew : !CardBrand.isValid(number)) || !isCodeValid || card.isExpired)
            }
            .padding()
        }
        .presentationSizing(.fitted)
        .background(CaptureShield())
        .interactiveDismissDisabled(isSaving)
        .task {
            defer { isLoaded = true }
            guard !isNew else { return }
            let stored = await AutofillStore.shared.secrets(for: card, withCode: true)
            // what was typed meanwhile stays
            if number.isEmpty { number = CardBrand.grouped(stored.number ?? "") }
            if code.isEmpty { code = stored.code ?? "" }
            hasUnreadCode = card.hasSecurityCode && stored.code == nil
        }
    }
}
