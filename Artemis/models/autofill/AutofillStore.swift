// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import os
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
    var accounts: @Sendable () -> [String] = { [] }
    /// all of the items or none; without one, `put` takes them in order up to the first refusal
    var putAll: (@Sendable ([(String, Data)]) -> Bool)?

    func put(_ items: [(String, Data)]) -> Bool { putAll?(items) ?? items.allSatisfy { put($0.0, $0.1) } }

    static func keychain(_ service: String) -> CardVault {
        CardVault(
            put: { Keychain.put(service, $0, $1) == errSecSuccess }, read: { Keychain.secret(service, $0) },
            delete: { Keychain.delete(service, $0) }, accounts: { Keychain.accounts(service) },
            putAll: { Keychain.put(service, $0) == errSecSuccess })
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

    /// every read and write of the vault, in the order asked for
    private nonisolated static let queue = DispatchQueue(label: "Artemis.Cards")

    /// a save whose Keychain write is queued; the card's row changes, and sync hears of it, only once that is kept
    private final class PendingSave {
        let card: SavedCard
        /// digits only
        let number: String?, code: String?
        /// nil until the write ends
        nonisolated let wasKept = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        var isRecorded = false

        init(_ card: SavedCard, number: String?, code: String?) {
            (self.card, self.number, self.code) = (card, number?.filter(\.isNumber), code?.filter(\.isNumber))
        }
    }
    @ObservationIgnored private var pending: [PendingSave] = []

    private struct Saved: Codable {
        var addresses: [SavedAddress]
        var cards: [SavedCard]
    }

    private(set) var addresses: [SavedAddress] = []
    private(set) var cards: [SavedCard] = []
    /// neither the file nor its backup could be used, at this launch or an earlier one; nothing is written over it
    private(set) var isUnreadable = false
    @ObservationIgnored let file: URL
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
            isUnreadable = FileManager.default.fileExists(atPath: file.path) || AppStorageLocation.hasUnreadable(of: file)
        }
    }

    private var encoded: Data? {
        isUnreadable ? nil : try? JSONEncoder().encode(Saved(addresses: addresses, cards: cards))
    }

    private func persist() {
        if let encoded { AppStorageLocation.writeDurable(encoded, to: file) }
    }

    /// the write and any queued Keychain saves and deletes finished before it returns, for `applicationWillTerminate`,
    /// where queued work dies with the process
    func saveNow(keepsBackup: Bool = true) {
        drain()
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

    /// `save`, for a caller that waits: false when the file couldn't be written, with the addresses as they were
    func saveNow(_ address: SavedAddress) -> Bool {
        let before = addresses
        save(address)
        guard let encoded, AppStorageLocation.writeDurableNow(encoded, to: file) else {
            addresses = before
            persist()
            return false
        }
        return true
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
        let save = enqueue(card, number: number, code: code)
        drain()
        return save.isRecorded
    }

    /// `save` without holding the main thread for the Keychain; false too when the card is deleted meanwhile
    func saveInBackground(_ card: SavedCard, number: String?, code: String? = nil) async -> Bool {
        guard !isUnreadable else { return false }
        let save = enqueue(card, number: number, code: code)
        await withCheckedContinuation { done in Self.queue.async { done.resume() } }
        settle()
        return save.isRecorded
    }

    private func enqueue(_ card: SavedCard, number: String?, code: String?) -> PendingSave {
        let save = PendingSave(card, number: number, code: code)
        pending.append(save)
        let codeKey = Self.codeKey(card), clearsCode = save.code?.isEmpty == true
        let items = [(card.id.uuidString, save.number), (codeKey, clearsCode ? nil : save.code)]
            .compactMap { key, digits in digits.map { (key, Data($0.utf8)) } }
        Self.queue.async { [vault, wasKept = save.wasKept] in
            let kept = vault.put(items)
            if kept, clearsCode { vault.delete(codeKey) }
            wasKept.withLock { $0 = kept }
        }
        return save
    }

    /// waits for every queued Keychain read and write, and records what was kept
    private func drain() {
        Self.queue.sync {}
        settle()
    }

    /// records the saves whose writes have ended, oldest first, over each card's row as it is now
    private func settle() {
        while let save = pending.first, let kept = save.wasKept.withLock({ $0 }) {
            pending.removeFirst()
            guard kept else { continue }
            var card = save.card
            let stored = cards.first { $0.id == card.id }
            if let number = save.number {
                (card.brand, card.last4) = (CardBrand(number: number), String(number.suffix(4)))
            } else if let stored {
                (card.brand, card.last4) = (stored.brand, stored.last4)
            }
            if let code = save.code {
                card.hasSecurityCode = !code.isEmpty
            } else {
                card.hasSecurityCode = stored?.hasSecurityCode ?? false
                if card.nickname.isEmpty { card.nickname = stored?.nickname ?? "" }
            }
            if let used = stored?.lastUsed { card.lastUsed = max(used, card.lastUsed ?? used) }
            card.updated = Date()
            cards.removeAll { $0.id == card.id }
            cards.append(card)
            save.isRecorded = true
            persist()
        }
    }

    func delete(_ card: SavedCard) {
        // one still being saved must not come back; its items go behind that write
        pending.removeAll { $0.card.id == card.id }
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

    /// the card's digits and, `withCode`, the security code the person added, read off the main thread behind any save
    /// under way; both nil once the card is gone. Callers check the device owner first, and after it what may have changed
    func secrets(for card: SavedCard, withCode: Bool) async -> (number: String?, code: String?) {
        let (number, code): (Data?, Data?) = await withCheckedContinuation { reply in
            Self.queue.async { [vault, codeKey = Self.codeKey(card)] in
                reply.resume(returning: (vault.read(card.id.uuidString), withCode ? vault.read(codeKey) : nil))
            }
        }
        settle()
        guard let row = cards.first(where: { $0.id == card.id }) else { return (nil, nil) }
        let text = { (data: Data?) in data.flatMap { String(data: $0, encoding: .utf8) } }
        return (text(number), row.hasSecurityCode ? text(code) : nil)
    }

    /// `secrets`' code, holding the main thread
    func securityCode(for card: SavedCard) -> String? {
        guard cards.contains(where: { $0.id == card.id && $0.hasSecurityCode }) else { return nil }
        return Self.queue.sync { vault.read(Self.codeKey(card)) }.flatMap { String(data: $0, encoding: .utf8) }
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
        drain()
        let touched = { (changed: Date, used: Date?) in max(changed, used ?? changed) >= since }
        for card in cards where card.profile == profile && touched(card.updated, card.lastUsed) { delete(card) }
        addresses.removeAll { $0.profile == profile && touched($0.updated, $0.lastUsed) }
        saveNow(keepsBackup: false)
    }

    /// for a clear of everything while the file can't be read: every profile's rows, and each number and code in the vault
    func eraseUnreadable() {
        guard isUnreadable else { return }
        isUnreadable = false
        AppStorageLocation.discardUnreadable(of: file)
        let vault = vault
        Self.queue.async { vault.accounts().forEach(vault.delete) }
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
