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
                Label("Artemis couldn't read its saved addresses and cards, so nothing new will be saved.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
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

            SettingsCard(title: "Cards", info: "Card numbers and optional security codes are kept in your keychain.") {
                ForEach(store.cards(in: profileID)) { card in
                    savedRow(
                        card.label, card.holder.isEmpty ? "Expires \(card.expiry)" : "\(card.holder), expires \(card.expiry)",
                        edit: { open(card) }
                    ) {
                        if confirmDelete("Delete \(card.label)?", "Its number and security code are removed from your keychain.") {
                            store.delete(card)
                        }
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
        .sheet(item: $editingCard) { CardEditor(card: $0) }
    }

    private func savedRow(
        _ title: String, _ detail: String?, edit: @escaping () -> Void, delete: @escaping () -> Void
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 12)
            Button("Edit", action: edit).controlSize(.small)
            Button(role: .destructive, action: delete) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Delete")
        }
    }

    private func open(_ address: SavedAddress) {
        Task { if await OwnerUnlock.authenticate(.addresses, "edit your address") { editingAddress = address } }
    }

    private func open(_ card: SavedCard) {
        Task { if await OwnerUnlock.authenticate(.cards, "see your \(card.label)") { editingCard = card } }
    }
}

/// a grouped form whose ideal height is its rows, so a fitted sheet shows them all and scrolls only when it
/// gets less room than that
private struct FittedForm: ViewModifier {
    @State private var height: CGFloat?

    func body(content: Content) -> some View {
        content
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom
            } action: { _, rows in
                height = rows
            }
            .frame(idealHeight: height)
    }
}

/// a name, plus only the parts the person added: company, address, phone, email
private struct AddressEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var address: SavedAddress
    @State private var added: Set<Part> = []
    @FocusState private var focused: Part?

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
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    AutofillStore.shared.save(address)
                    dismiss()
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

private struct CardEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var card: SavedCard
    @State private var number = ""
    @State private var securityCode = ""
    @State private var refused = false
    @FocusState private var editingField: Field?

    private enum Field { case number, cvc }

    private var isNew: Bool { !AutofillStore.shared.cards.contains { $0.id == card.id } }
    private var editingNumber: Bool { editingField == .number }
    private var editingCVC: Bool { editingField == .cvc }
    private var detectedBrand: CardBrand {
        let digits = number.filter(\.isNumber)
        return digits.isEmpty ? card.brand : CardBrand(number: digits)
    }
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

    /// masked when unfocused so onlookers never read the code at rest
    private var shownSecurityCode: Binding<String> {
        Binding(
            get: {
                guard !editingCVC, !securityCode.isEmpty else { return securityCode }
                return String(repeating: "•", count: securityCode.count)
            },
            set: { if editingCVC { securityCode = String($0.filter(\.isNumber).prefix(4)) } })
    }

    private var isCVCValid: Bool {
        securityCode.isEmpty || CardBrand.isValidSecurityCode(securityCode)
    }

    private var problem: String? {
        let digits = number.filter(\.isNumber)
        let finished = !editingNumber || digits.count >= CardBrand(number: digits).lengths.last ?? 19
        if !digits.isEmpty, finished, !CardBrand.isValid(digits) { return "That isn't a valid card number." }
        if !securityCode.isEmpty, !editingCVC, !CardBrand.isValidSecurityCode(securityCode) {
            return "Security code must be 3 or 4 digits."
        }
        return card.isExpired ? "This card has expired." : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Nickname (optional)", text: $card.nickname, prompt: Text("Personal Visa"))
                    TextField("Card number", text: shownNumber, prompt: Text(isNew ? "" : "•••• \(card.last4)"))
                        .focused($editingField, equals: .number)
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
                    TextField(
                        "Security code (optional)",
                        text: shownSecurityCode,
                        prompt: Text(detectedBrand == .amex ? "4 digits" : "3 digits")
                    )
                    .focused($editingField, equals: .cvc)
                }
            }
            .modifier(FittedForm())
            HStack {
                // beside the buttons, so it never changes the form's height
                if let message = refused ? "Your keychain didn't keep this card, so it wasn't saved." : problem {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    let saved = AutofillStore.shared.saveCard(
                        card,
                        number: number.isEmpty ? nil : number,
                        nickname: card.nickname,
                        securityCode: securityCode.isEmpty ? nil : securityCode)
                    if saved { dismiss() } else { refused = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled((number.isEmpty ? isNew : !CardBrand.isValid(number)) || !isCVCValid || card.isExpired)
            }
            .padding()
        }
        .frame(width: 400)
        .presentationSizing(.fitted)
        .background(CaptureShield())
        // opened only through a cards check
        .onAppear {
            if !isNew {
                number = CardBrand.grouped(AutofillStore.shared.number(for: card) ?? "")
                securityCode = card.hasSecurityCode ? (AutofillStore.shared.securityCode(for: card) ?? "") : ""
            }
        }
    }
}
