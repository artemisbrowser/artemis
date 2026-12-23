// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import Security

/// a postal address with the contact details checkouts ask beside it
nonisolated struct SavedAddress: Codable, Identifiable, Hashable {
    var id = UUID()
    var givenName = ""
    var familyName = ""
    var organization = ""
    /// one street line per line
    var street = ""
    var city = ""
    /// a state, province or county, as the person writes it
    var region = ""
    var postalCode = ""
    /// ISO 3166-1 alpha-2, uppercase
    var country = ""
    var phone = ""
    var email = ""
    var created = Date()
    var updated = Date()
    var lastUsed: Date?
    /// nil is the default profile
    var profileID: UUID?

    var profile: UUID { profileID ?? Profile.defaultID }
    var name: String { [givenName, familyName].filter { !$0.isEmpty }.joined(separator: " ") }
    var streetLines: [String] {
        street.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    /// the first street line and the town, else the email or phone, for a one-line list row
    var summary: String {
        let place = [streetLines.first ?? "", city.isEmpty ? postalCode : city].filter { !$0.isEmpty }.joined(separator: ", ")
        return place.isEmpty ? [email, phone].first { !$0.isEmpty } ?? "" : place
    }

    /// `other` names the same place: its first street line and postal code, ignoring case and spacing
    func isSamePlace(as other: SavedAddress) -> Bool {
        let key = { (a: SavedAddress) in
            ((a.streetLines.first ?? "") + "|" + a.postalCode).lowercased().filter { !$0.isWhitespace && $0 != "," && $0 != "." }
        }
        return key(self) == key(other)
    }

    /// `other`'s filled fields over this one's
    func merging(_ other: SavedAddress) -> SavedAddress {
        var merged = self
        let fields: [WritableKeyPath<SavedAddress, String>] = [
            \.givenName, \.familyName, \.organization, \.street, \.city, \.region, \.postalCode, \.country, \.phone, \.email,
        ]
        for field in fields where !other[keyPath: field].isEmpty { merged[keyPath: field] = other[keyPath: field] }
        return merged
    }
}

nonisolated enum CardBrand: String, Codable, CaseIterable {
    case visa, mastercard, amex, discover, diners, jcb, unionpay, maestro, other

    init(number: String) {
        let d = number.filter(\.isNumber)
        let two = Int(d.prefix(2)) ?? 0, four = Int(d.prefix(4)) ?? 0
        self =
            switch true {
            case d.hasPrefix("4"): .visa
            case (51...55).contains(two) || (2221...2720).contains(four): .mastercard
            case two == 34 || two == 37: .amex
            case d.hasPrefix("6011") || d.hasPrefix("65") || (644...649).contains(Int(d.prefix(3)) ?? 0): .discover
            case two == 36 || two == 38 || (300...305).contains(Int(d.prefix(3)) ?? 0): .diners
            case two == 35: .jcb
            case two == 62: .unionpay
            case two == 50 || (56...58).contains(two) || d.hasPrefix("6"): .maestro
            default: .other
            }
    }

    var name: String {
        switch self {
        case .visa: "Visa"
        case .mastercard: "Mastercard"
        case .amex: "American Express"
        case .discover: "Discover"
        case .diners: "Diners Club"
        case .jcb: "JCB"
        case .unionpay: "UnionPay"
        case .maestro: "Maestro"
        case .other: "Card"
        }
    }

    /// the digit counts this network issues
    var lengths: [Int] {
        switch self {
        case .visa: [13, 16, 19]
        case .mastercard: [16]
        case .amex: [15]
        case .diners: Array(14...19)
        case .discover, .jcb, .unionpay: Array(16...19)
        case .maestro, .other: Array(12...19)
        }
    }

    /// the digits spaced as printed on the card (Amex 4-6-5, 14-digit Diners 4-6-4, else fours);
    /// digits past what the card can hold are dropped
    static func grouped(_ number: String) -> String {
        var rest = Substring(number.filter(\.isNumber))
        let brand = CardBrand(number: String(rest))
        let sizes = brand == .amex || (brand == .diners && rest.count <= 14) ? [4, 6, 5] : [4, 4, 4, 4, 3]
        var groups: [Substring] = []
        for size in sizes where !rest.isEmpty {
            groups.append(rest.prefix(size))
            rest = rest.dropFirst(size)
        }
        return groups.joined(separator: " ")
    }

    /// a length its network issues, passing the Luhn check
    static func isValid(_ number: String) -> Bool {
        let digits = number.compactMap(\.wholeNumberValue)
        guard CardBrand(number: number).lengths.contains(digits.count),
            digits.count == number.filter({ !$0.isWhitespace && $0 != "-" }).count
        else { return false }
        let sum = digits.reversed().enumerated().reduce(0) { sum, item in
            let doubled = item.offset % 2 == 1 ? item.element * 2 : item.element
            return sum + (doubled > 9 ? doubled - 9 : doubled)
        }
        return sum % 10 == 0
    }
}

/// a payment card's display details; its number, and a security code if one was added, are Keychain items of their own.
/// `nickname` and `hasSecurityCode` stay on this Mac: sync carries neither
nonisolated struct SavedCard: Codable, Identifiable, Hashable {
    var id = UUID()
    var nickname = ""
    var holder = ""
    /// 1–12
    var expiryMonth: Int
    /// four digits
    var expiryYear: Int
    var brand: CardBrand
    var last4: String
    var hasSecurityCode = false
    var created = Date()
    var updated = Date()
    var lastUsed: Date?
    /// nil is the default profile
    var profileID: UUID?

    var profile: UUID { profileID ?? Profile.defaultID }
    var label: String { "\(nickname.isEmpty ? brand.name : nickname) •••• \(last4)" }
    var expiry: String { String(format: "%02d/%02d", expiryMonth, expiryYear % 100) }
    var isExpired: Bool {
        let now = Calendar.current.dateComponents([.year, .month], from: Date())
        return (expiryYear, expiryMonth) < (now.year ?? 0, now.month ?? 0)
    }
}

nonisolated extension SavedCard {
    /// a card saved before nicknames and security codes has neither
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(UUID.self, forKey: .id), nickname: try c.decodeIfPresent(String.self, forKey: .nickname) ?? "",
            holder: try c.decode(String.self, forKey: .holder), expiryMonth: try c.decode(Int.self, forKey: .expiryMonth),
            expiryYear: try c.decode(Int.self, forKey: .expiryYear), brand: try c.decode(CardBrand.self, forKey: .brand),
            last4: try c.decode(String.self, forKey: .last4),
            hasSecurityCode: try c.decodeIfPresent(Bool.self, forKey: .hasSecurityCode) ?? false,
            created: try c.decode(Date.self, forKey: .created), updated: try c.decode(Date.self, forKey: .updated),
            lastUsed: try c.decodeIfPresent(Date.self, forKey: .lastUsed), profileID: try c.decodeIfPresent(UUID.self, forKey: .profileID))
    }
}

/// where card numbers live, keyed by card UUID; the self-test keeps its own in memory
nonisolated struct CardVault: Sendable {
    var put: @Sendable (String, Data) -> Bool
    var read: @Sendable (String) -> Data?
    var delete: @Sendable (String) -> Void

    static func keychain(_ service: String) -> CardVault {
        CardVault(
            put: { Keychain.put(service, $0, $1) == errSecSuccess }, read: { Keychain.secret(service, $0) },
            delete: { Keychain.delete(service, $0) })
    }
}

/// Addresses and card details sit in `autofill.json`; each card number is a login-keychain item named by the
/// card's UUID. The data-protection keychain, which could demand user presence itself, answers -34018 here.
@MainActor
@Observable
final class AutofillStore {
    static let fillAddressesKey = "autofillAddresses"
    static let fillCardsKey = "autofillCards"
    static let offerToSaveKey = "autofillOfferToSave"

    /// the self-test swaps in its own
    static var shared = AutofillStore(
        file: AppStorageLocation.file("autofill.json"), vault: .keychain(Keychain.cards))

    private nonisolated static let queue = DispatchQueue(label: "Artemis.Cards")

    private struct Saved: Codable {
        var addresses: [SavedAddress]
        var cards: [SavedCard]
    }

    private(set) var addresses: [SavedAddress] = []
    private(set) var cards: [SavedCard] = []
    /// the file is there but neither it nor its backup decodes; nothing is written over it
    private(set) var isUnreadable = false
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let vault: CardVault

    var fillsAddresses: Bool { Self.flag(Self.fillAddressesKey) }
    var fillsCards: Bool { Self.flag(Self.fillCardsKey) }
    var offersToSave: Bool { Self.flag(Self.offerToSaveKey) }

    private static func flag(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    init(file: URL, vault: CardVault) {
        self.file = file
        self.vault = vault
        if let saved = AppStorageLocation.loadDurable(Saved.self, from: file) {
            addresses = saved.addresses
            cards = saved.cards
        } else {
            isUnreadable = FileManager.default.fileExists(atPath: file.path)
        }
    }

    private var encoded: Data? {
        isUnreadable ? nil : try? JSONEncoder().encode(Saved(addresses: addresses, cards: cards))
    }

    private func persist() {
        if let encoded { AppStorageLocation.writeDurable(encoded, to: file) }
    }

    /// the write and any queued Keychain deletes finished before it returns, for `applicationWillTerminate`,
    /// where queued work dies with the process
    func saveNow(keepsBackup: Bool = true) {
        Self.queue.sync {}
        if let encoded { AppStorageLocation.writeDurableNow(encoded, to: file, keepsBackup: keepsBackup) }
    }

    private static func recent(_ a: Date?, _ b: Date?) -> Bool { (a ?? .distantPast) > (b ?? .distantPast) }

    /// most recently used first
    func addresses(in profile: UUID) -> [SavedAddress] {
        addresses.filter { $0.profile == profile }.sorted { Self.recent($0.lastUsed ?? $0.updated, $1.lastUsed ?? $1.updated) }
    }

    func cards(in profile: UUID) -> [SavedCard] {
        cards.filter { $0.profile == profile }.sorted { Self.recent($0.lastUsed ?? $0.updated, $1.lastUsed ?? $1.updated) }
    }

    /// adds, or replaces the address with the same id
    func save(_ address: SavedAddress) {
        var address = address
        address.updated = Date()
        addresses.removeAll { $0.id == address.id }
        addresses.append(address)
        persist()
    }

    func delete(_ address: SavedAddress) {
        addresses.removeAll { $0.id == address.id }
        persist()
    }

    /// adds, or replaces the card with the same id; a nil `number` keeps the stored one, and a nil `code` keeps the
    /// stored code, code flag and nickname, which sync never carries. False when the Keychain refused a write.
    @discardableResult
    func save(_ card: SavedCard, number: String?, code: String? = nil) -> Bool {
        guard !isUnreadable else { return false }
        var card = card
        var undo = {}
        if let code {
            let digits = code.filter(\.isNumber)
            let key = Self.codeKey(card)
            let (kept, before) = Self.queue.sync {
                let before = vault.read(key)
                if digits.isEmpty { vault.delete(key); return (true, before) }
                return (vault.put(key, Data(digits.utf8)), before)
            }
            guard kept else { return false }
            // a number that fails to save takes the code change back with it
            undo = { [vault] in Self.queue.sync { if let before { _ = vault.put(key, before) } else { vault.delete(key) } } }
            card.hasSecurityCode = !digits.isEmpty
        } else {
            let stored = cards.first { $0.id == card.id }
            card.hasSecurityCode = stored?.hasSecurityCode ?? false
            if card.nickname.isEmpty { card.nickname = stored?.nickname ?? "" }
        }
        if let number {
            let digits = number.filter(\.isNumber)
            let kept = Self.queue.sync { vault.put(card.id.uuidString, Data(digits.utf8)) }
            guard kept else {
                undo()
                return false
            }
            card.brand = CardBrand(number: digits)
            card.last4 = String(digits.suffix(4))
        }
        card.updated = Date()
        cards.removeAll { $0.id == card.id }
        cards.append(card)
        persist()
        return true
    }

    /// off-main variant of `save(_:number:code:)` so Keychain IPC never blocks the main actor
    @discardableResult
    func saveAsync(_ card: SavedCard, number: String?, code: String? = nil) async -> Bool {
        guard !isUnreadable else { return false }
        var card = card
        let stored = cards.first { $0.id == card.id }
        if let code {
            card.hasSecurityCode = !code.filter(\.isNumber).isEmpty
        } else {
            card.hasSecurityCode = stored?.hasSecurityCode ?? false
            if card.nickname.isEmpty { card.nickname = stored?.nickname ?? "" }
        }
        let numberDigits = number.map { $0.filter(\.isNumber) }
        if let numberDigits {
            card.brand = CardBrand(number: numberDigits)
            card.last4 = String(numberDigits.suffix(4))
        }
        let codeDigits = code.map { $0.filter(\.isNumber) }
        let vault = self.vault
        let cardKey = card.id.uuidString
        let cvcKey = Self.codeKey(card)
        let kept: Bool = await withCheckedContinuation { continuation in
            Self.queue.async {
                var previousCode: Data?
                if let codeDigits {
                    previousCode = vault.read(cvcKey)
                    let codeKept: Bool
                    if codeDigits.isEmpty {
                        vault.delete(cvcKey)
                        codeKept = true
                    } else {
                        codeKept = vault.put(cvcKey, Data(codeDigits.utf8))
                    }
                    guard codeKept else {
                        continuation.resume(returning: false)
                        return
                    }
                }
                if let numberDigits {
                    guard vault.put(cardKey, Data(numberDigits.utf8)) else {
                        if codeDigits != nil {
                            if let previousCode { _ = vault.put(cvcKey, previousCode) } else { vault.delete(cvcKey) }
                        }
                        continuation.resume(returning: false)
                        return
                    }
                }
                continuation.resume(returning: true)
            }
        }
        guard kept, !isUnreadable else { return false }
        card.updated = Date()
        cards.removeAll { $0.id == card.id }
        cards.append(card)
        persist()
        return true
    }

    func delete(_ card: SavedCard) {
        cards.removeAll { $0.id == card.id }
        persist()
        let vault = vault
        Self.queue.async {
            vault.delete(card.id.uuidString)
            vault.delete(Self.codeKey(card))
        }
    }

    /// the card's digits; callers check the device owner first
    func number(for card: SavedCard) -> String? {
        Self.queue.sync { vault.read(card.id.uuidString) }.flatMap { String(data: $0, encoding: .utf8) }
    }

    /// the security code the person added; only the card popover's fill and the editor read it, after an unlock
    func securityCode(for card: SavedCard) -> String? {
        guard cards.contains(where: { $0.id == card.id && $0.hasSecurityCode }) else { return nil }
        return Self.queue.sync { vault.read(Self.codeKey(card)) }.flatMap { String(data: $0, encoding: .utf8) }
    }

    /// off-main card secret read in a single Keychain queue job; callers check the device owner first
    func secretsAsync(for card: SavedCard, includeCode: Bool) async -> (number: String, code: String?)? {
        let shouldReadCode = includeCode && cards.contains { $0.id == card.id && $0.hasSecurityCode }
        let vault = self.vault
        let cardKey = card.id.uuidString
        let cvcKey = Self.codeKey(card)
        return await withCheckedContinuation { continuation in
            Self.queue.async {
                guard let number = vault.read(cardKey).flatMap({ String(data: $0, encoding: .utf8) }) else {
                    continuation.resume(returning: nil)
                    return
                }
                let code = shouldReadCode
                    ? vault.read(cvcKey).flatMap { String(data: $0, encoding: .utf8) }
                    : nil
                continuation.resume(returning: (number, code))
            }
        }
    }

    private nonisolated static func codeKey(_ card: SavedCard) -> String { card.id.uuidString + ".cvc" }

    /// the profile's card with these digits
    func card(numbered number: String, in profile: UUID) -> SavedCard? {
        let digits = number.filter(\.isNumber)
        return cards(in: profile).first { $0.last4 == String(digits.suffix(4)) && self.number(for: $0) == digits }
    }

    func markUsed(_ address: SavedAddress) {
        guard let i = addresses.firstIndex(where: { $0.id == address.id }) else { return }
        addresses[i].lastUsed = Date()
        persist()
    }

    func markUsed(_ card: SavedCard) {
        guard let i = cards.firstIndex(where: { $0.id == card.id }) else { return }
        cards[i].lastUsed = Date()
        persist()
    }

    /// the profile's addresses and cards, and their numbers, last changed or used since `since`
    func deleteAll(in profile: UUID, since: Date = .distantPast) {
        let touched = { (changed: Date, used: Date?) in max(changed, used ?? changed) >= since }
        for card in cards where card.profile == profile && touched(card.updated, card.lastUsed) { delete(card) }
        addresses.removeAll { $0.profile == profile && touched($0.updated, $0.lastUsed) }
        saveNow(keepsBackup: false)
    }

    /// ISO code for what a country field holds: a code, or a name in English or this Mac's language
    nonisolated static func countryCode(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let regions = Locale.Region.isoRegions.map(\.identifier).filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }
        if trimmed.count == 2, regions.contains(trimmed.uppercased()) { return trimmed.uppercased() }
        let folded = { (s: String) in s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let wanted = folded(trimmed)
        for locale in [Locale.current, Locale(identifier: "en")] {
            if let code = regions.first(where: { locale.localizedString(forRegionCode: $0).map(folded) == wanted }) {
                return code
            }
        }
        return ["uk": "GB", "usa": "US", "united states of america": "US"][wanted]
    }
}
