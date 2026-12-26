// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import Security
import os
import UniformTypeIdentifiers

/// a saved login; its password is a Keychain item of its own, read on demand
nonisolated struct SavedLogin: Codable, Identifiable, Hashable {
    let id: UUID
    /// `scheme://host[:port]`, as `SitePermissionStore.originString` writes it
    var origin: String
    var username: String
    var created: Date
    var updated: Date
    var lastUsed: Date?
    var notes: String?
    /// other names the same account signs in with (an email, a phone number); `username` is what autofill fills
    var otherNames: [String]?
    /// a verification-code setup is kept beside the password
    var hasOneTimeCode: Bool?
    /// nil is the default profile, which every login before profiles belongs to
    var profileID: UUID? = nil
    /// a label an export gave the login
    var title: String? = nil

    var host: String { URL(string: origin)?.host() ?? origin }
    var profile: UUID { profileID ?? Profile.defaultID }
}

/// a passkey this Mac holds; its private key (or Secure Enclave blob) is a Keychain item of its own
nonisolated struct SavedPasskey: Codable, Identifiable, Hashable {
    /// base64url
    let id: String
    /// lowercase
    let rpID: String
    /// base64url
    let userHandle: String
    var userName: String
    var displayName: String
    let created: Date
    /// the data is a `SecureEnclave.P256` blob rather than a raw software key
    let enclave: Bool
    /// nil is the default profile
    var profileID: UUID? = nil

    var profile: UUID { profileID ?? Profile.defaultID }
}

/// Generic-password items in the login keychain whose attributes say nothing: a UUID or
/// credential ID account and the service as label. Sites and usernames live in each service's
/// `index` item. The data-protection keychain answers -34018 here (no application-identifier).
nonisolated enum Keychain {
    /// the login keychain is shared by every build on the Mac: any bundle ID but the
    /// original keeps its own items, and the original keeps the names its items have
    static let owner: String = {
        if let name = AppStorageLocation.storageName { return name }
        let id = Bundle.main.bundleIdentifier ?? "dev.findles.Artemis"
        return id == "dev.findles.Artemis" ? "Artemis" : id
    }()
    static let passwords = "\(owner) Passwords"
    static let passkeys = "\(owner) Passkeys"
    static let cards = "\(owner) Cards"
    static let index = "index"
    private static let nextSuffix = ".next"
    /// where an item's new value waits while the item itself is deleted and added again
    private static func next(_ account: String) -> String { account + nextSuffix }
    /// a profile's suggested-password recipes, roots included, in the passwords service
    static func recipes(_ profile: UUID) -> String { "recipes." + profile.uuidString }

    /// a login's verification-code setup, in the passwords service
    static func code(_ login: UUID) -> String { login.uuidString + ".code" }

    private static func query(_ service: String, _ account: String? = nil) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let account { q[kSecAttrAccount as String] = account }
        return q
    }

    private static let isInMemory = AppStorageLocation.isTestRun
    /// a Mac test run's items, by service then account: there no call may reach the system
    /// Keychain, which can ask on the user's screen
    private static let memory = isInMemory ? OSAllocatedUnfairLock(initialState: [String: [String: Data]]()) : nil

    #if ARTEMIS_LAB
        /// asked before each write to the test run's items, with whether it adds or deletes: anything but success refuses it
        nonisolated(unsafe) static var onWrite: (@Sendable (_ service: String, _ account: String, _ adds: Bool) -> OSStatus)?
    #endif

    /// added to every item `put` writes; an app sets them once at launch
    nonisolated(unsafe) static var itemAttributes: [String: Any] = [:]

    @discardableResult
    static func put(_ service: String, _ account: String, _ data: Data) -> OSStatus { put(service, [(account, data)]) }

    /// All of `items`, or none when an add is refused. A replaced item is deleted and added, so it carries Artemis' own
    /// access list, and only once every new value is in; if its own add is then refused, `read` finds the `next` copy.
    static func put(_ service: String, _ items: [(String, Data)]) -> OSStatus {
        var added: [String] = []
        for (account, data) in items {
            let name = stored(service, account, data: false).status == errSecItemNotFound ? account : next(account)
            var status = add(service, name, data)
            if status == errSecDuplicateItem, name != account {
                remove(service, name)
                status = add(service, name, data)
            }
            if status == errSecSuccess { added.append(name) }
            guard status == errSecSuccess else {
                for name in added { remove(service, name) }
                return status
            }
        }
        for (n, (account, data)) in items.enumerated() {
            if added[n] != account {
                let status = remove(service, account)
                guard status == errSecSuccess else {
                    for name in added[n...] { remove(service, name) }
                    return status
                }
                guard add(service, account, data) == errSecSuccess else { continue }
            }
            remove(service, next(account))
        }
        return errSecSuccess
    }

    private static func add(_ service: String, _ account: String, _ data: Data) -> OSStatus {
        if let memory {
            #if ARTEMIS_LAB
                if let status = onWrite?(service, account, true), status != errSecSuccess { return status }
            #endif
            return memory.withLock {
                guard $0[service]?[account] == nil else { return errSecDuplicateItem }
                $0[service, default: [:]][account] = data
                return errSecSuccess
            }
        }
        let item = query(service, account).merging([
            kSecValueData as String: data, kSecAttrLabel as String: service,
        ]) { $1 }.merging(itemAttributes) { $1 }
        return SecItemAdd(item as CFDictionary, nil)
    }

    /// succeeds when there is nothing to remove
    @discardableResult
    private static func remove(_ service: String, _ account: String) -> OSStatus {
        if let memory {
            #if ARTEMIS_LAB
                if let status = onWrite?(service, account, false), status != errSecSuccess { return status }
            #endif
            memory.withLock { $0[service]?[account] = nil }
            return errSecSuccess
        }
        let status = SecItemDelete(query(service, account) as CFDictionary)
        return status == errSecItemNotFound ? errSecSuccess : status
    }

    static func secret(_ service: String, _ account: String) -> Data? { read(service, account).data }

    static func read(_ service: String, _ account: String) -> (data: Data?, status: OSStatus) {
        let own = stored(service, account)
        return own.status == errSecItemNotFound ? stored(service, next(account)) : own
    }

    /// one item by its exact name; without `data` only its attributes are asked for, which never prompts
    private static func stored(_ service: String, _ account: String, data wanted: Bool = true) -> (data: Data?, status: OSStatus) {
        if let memory {
            let data = memory.withLock { $0[service]?[account] }
            return (data, data == nil ? errSecItemNotFound : errSecSuccess)
        }
        var q = query(service, account)
        q[(wanted ? kSecReturnData : kSecReturnAttributes) as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        return (status == errSecSuccess ? out as? Data : nil, status)
    }

    /// succeeds when there is nothing to delete
    @discardableResult
    static func delete(_ service: String, _ account: String) -> OSStatus {
        let copy = remove(service, next(account)), own = remove(service, account)
        return own == errSecSuccess ? copy : own
    }

    static func accounts(_ service: String) -> [String] {
        let names: [String]
        if let memory {
            names = memory.withLock { $0[service].map { Array($0.keys) } ?? [] }
        } else {
            var q = query(service)
            q[kSecMatchLimit as String] = kSecMatchLimitAll
            q[kSecReturnAttributes as String] = true
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]]
            else { return [] }
            names = items.compactMap { $0[kSecAttrAccount as String] as? String }
        }
        return Array(Set(names.map { $0.hasSuffix(nextSuffix) ? String($0.dropLast(nextSuffix.count)) : $0 }))
    }

    /// items still carrying their metadata in `kSecAttrGeneric`, to be migrated
    static func legacy(_ service: String) -> [(account: String, meta: Data)] {
        guard memory == nil else { return [] }
        var q = query(service)
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
            let items = out as? [[String: Any]]
        else { return [] }
        return items.compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String,
                let meta = item[kSecAttrGeneric as String] as? Data
            else { return nil }
            return (account, meta)
        }
    }
}

/// Artemis' own password and passkey vault: indexes in memory, everything in the Keychain.
/// Keychain writes run in order on `queue` (an add measured ~30 ms); reads wait for them.
@MainActor
@Observable
final class PasswordStore {
    static let offerToSaveKey = "passwordsOfferToSave"
    static let fillFromSuggestionsKey = "passwordsFillFromSuggestions"
    private static let neverSaveKey = "passwordsNeverSave"
    private nonisolated static let queue = DispatchQueue(label: "Artemis.Passwords")

    private(set) var logins: [SavedLogin] = [] { didSet { revision &+= 1 } }
    @ObservationIgnored private var revision = 0
    private(set) var passkeys: [SavedPasskey] = []
    private(set) var recipes: [PasswordRecipe] = []
    /// profiles whose recipes item couldn't be read; nothing is written over it
    @ObservationIgnored private var unreadableRecipes: Set<UUID> = []
    var hasUnreadableRecipes: Bool { isUnreadable || !unreadableRecipes.isEmpty }
    /// hosts the person said never to offer saving for
    private(set) var neverSave: [String] =
        UserDefaults.standard.stringArray(forKey: neverSaveKey) ?? []
    /// an index exists but couldn't be read or decoded; nothing is written over it
    private(set) var isUnreadable = false
    /// whether this install still has a profile; a login naming one it doesn't belongs to the default
    @ObservationIgnored private let profileExists: (UUID) -> Bool

    var offersToSave: Bool { UserDefaults.standard.object(forKey: Self.offerToSaveKey) as? Bool ?? true }
    var fillsFromSuggestions: Bool {
        UserDefaults.standard.object(forKey: Self.fillFromSuggestionsKey) as? Bool ?? true
    }

    typealias Loaded = ([SavedLogin]?, [SavedPasskey]?, ([PasswordRecipe], Set<UUID>))

    /// `loaded` from `load()` skips the Keychain reads, so a caller can make them off main
    init(loaded: Loaded? = nil, profileExists: @escaping (UUID) -> Bool) {
        self.profileExists = profileExists
        let loaded = loaded ?? Self.load()
        isUnreadable = loaded.0 == nil || loaded.1 == nil
        (recipes, unreadableRecipes) = loaded.2
        logins = (loaded.0 ?? []).sorted(by: Self.loginOrder)
        passkeys = (loaded.1 ?? []).sorted { ($0.rpID, $0.userName) < ($1.rpID, $1.userName) }
    }

    nonisolated static func load() -> Loaded {
        queue.sync {
            (index(Keychain.passwords, SavedLogin.self), index(Keychain.passkeys, SavedPasskey.self), storedRecipes())
        }
    }

    private nonisolated static func loginOrder(_ a: SavedLogin, _ b: SavedLogin) -> Bool {
        (a.host, a.username) < (b.host, b.username)
    }

    /// Only what the index lists is trusted; nil when it is there but unreadable. Without
    /// one, items still carrying `kSecAttrGeneric` metadata are migrated into one, and lose that metadata
    /// only once the index holds it.
    nonisolated static func index<T: Codable>(_ service: String, _: T.Type) -> [T]? {
        let decoder = JSONDecoder()
        let stored = Keychain.read(service, Keychain.index)
        guard stored.status == errSecItemNotFound else {
            return stored.data.flatMap { try? decoder.decode([T].self, from: $0) }
        }
        let legacy = Keychain.legacy(service).compactMap { account, meta -> (String, T, Data)? in
            guard let value = try? decoder.decode(T.self, from: meta), let data = Keychain.secret(service, account)
            else { return nil }
            return (account, value, data)
        }
        let migrated = legacy.map(\.1)
        guard !legacy.isEmpty, let data = try? JSONEncoder().encode(migrated),
            Keychain.put(service, Keychain.index, data) == errSecSuccess
        else { return migrated }
        for (account, _, secret) in legacy { Keychain.put(service, account, secret) }
        return migrated
    }

    /// The index goes after the items it names, so a crash leaves an orphan rather than a hole.
    /// Nothing is deleted unless the new index was kept.
    private func persist(_ service: String, writing items: [(String, Data)] = [], deleting gone: [String] = []) {
        guard !isUnreadable else { return }
        let snapshot: any Encodable & Sendable = if service == Keychain.passwords { logins } else { passkeys }
        Self.queue.async {
            for (account, data) in items { Keychain.put(service, account, data) }
            guard let index = try? JSONEncoder().encode(snapshot), Keychain.put(service, Keychain.index, index) == errSecSuccess
            else { return }
            for account in gone { Keychain.delete(service, account) }
        }
        // after the write is queued, so the export's reads wait for it
    }

    /// returns once every queued Keychain write has landed, for `applicationWillTerminate`
    nonisolated static func saveNow() { queue.sync {} }

    // MARK: - Logins

    func password(for login: SavedLogin) -> String? {
        Self.queue.sync { Keychain.secret(Keychain.passwords, login.id.uuidString) }
            .flatMap { String(data: $0, encoding: .utf8) }
    }

    /// each login with its password and code setup, read in one job on `queue`; a login whose password
    /// is gone is left out
    private func secrets(of logins: [SavedLogin]) async -> [(login: SavedLogin, password: String, code: String?)] {
        await withCheckedContinuation { continuation in
            Self.queue.async {
                func text(_ account: String) -> String? {
                    Keychain.secret(Keychain.passwords, account).flatMap { String(data: $0, encoding: .utf8) }
                }
                continuation.resume(
                    returning: logins.compactMap { login in
                        text(login.id.uuidString).map {
                            (login, $0, login.hasOneTimeCode == true ? text(Keychain.code(login.id)) : nil)
                        }
                    })
            }
        }
    }

    func logins(in profile: UUID) -> [SavedLogin] { logins.filter { owner($0.profile) == profile } }

    func passkeys(in profile: UUID) -> [SavedPasskey] { passkeys.filter { owner($0.profile) == profile } }

    /// a profile this install doesn't have (a restored backup, an older build's
    /// rewrite) hands its logins to the default one rather than hiding them
    private func owner(_ profile: UUID) -> UUID {
        profileExists(profile) ? profile : Profile.defaultID
    }

    /// the profile's logins for exactly this origin, then for its www. twin
    func matches(for origin: String, in profile: UUID) -> [SavedLogin] {
        let recent = { (a: SavedLogin, b: SavedLogin) in (a.lastUsed ?? a.updated) > (b.lastUsed ?? b.updated) }
        let twin = Self.wwwTwin(origin)
        let own = logins(in: profile)
        return own.filter { $0.origin == origin }.sorted(by: recent)
            + own.filter { $0.origin == twin }.sorted(by: recent)
    }

    /// `https://www.example.com` ↔ `https://example.com`
    nonisolated static func wwwTwin(_ origin: String) -> String {
        origin.contains("://www.")
            ? origin.replacingOccurrences(of: "://www.", with: "://")
            : origin.replacingOccurrences(of: "://", with: "://www.")
    }

    /// adds, or replaces the password of the login with the same origin and username
    @discardableResult
    func save(origin: String, username: String, password: String, in profile: UUID) -> SavedLogin {
        let now = Date()
        var login =
            logins(in: profile).first { $0.origin == origin && $0.username == username }
            ?? SavedLogin(
                id: UUID(), origin: origin, username: username, created: now, updated: now,
                profileID: Self.stored(profile))
        login.updated = now
        login.lastUsed = now
        replace(login, password: password)
        return login
    }

    /// `login` is found again by id, so a caller's older copy reverts nothing; a deleted one stays deleted
    func edit(
        _ login: SavedLogin, username: String, password: String?, notes: String? = nil,
        otherNames: [String]? = nil, title: String? = nil
    ) {
        guard var changed = logins.first(where: { $0.id == login.id }) else { return }
        changed.username = username
        if let notes { changed.notes = notes.isEmpty ? nil : notes }
        if let otherNames { changed.otherNames = otherNames.isEmpty ? nil : otherNames }
        if let title { changed.title = title.isEmpty ? nil : title }
        changed.updated = Date()
        replace(changed, password: password)
    }

    func markUsed(_ login: SavedLogin) {
        guard var used = logins.first(where: { $0.id == login.id }) else { return }
        used.lastUsed = Date()
        replace(used, password: nil)
    }

    private func replace(_ login: SavedLogin, password: String?) {
        var sorted = logins.filter { $0.id != login.id }
        // after every login that sorts equal, as a stable sort of it appended would
        var (low, high) = (0, sorted.count)
        while low < high {
            let mid = (low + high) / 2
            if Self.loginOrder(login, sorted[mid]) { high = mid } else { low = mid + 1 }
        }
        sorted.insert(login, at: low)
        logins = sorted
        persist(Keychain.passwords, writing: password.map { [(login.id.uuidString, Data($0.utf8))] } ?? [])
    }

    func delete(_ login: SavedLogin) {
        logins.removeAll { $0.id == login.id }
        persist(Keychain.passwords, deleting: [login.id.uuidString, Keychain.code(login.id)])
    }

    // MARK: - Verification codes

    func oneTimeCode(for login: SavedLogin) -> OneTimeCode? {
        guard logins.first(where: { $0.id == login.id })?.hasOneTimeCode == true else { return nil }
        return Self.queue.sync { Keychain.secret(Keychain.passwords, Keychain.code(login.id)) }
            .flatMap { String(data: $0, encoding: .utf8) }.flatMap(OneTimeCode.init)
    }

    /// nil removes it
    func setOneTimeCode(_ code: OneTimeCode?, for login: SavedLogin) {
        guard let stored = logins.first(where: { $0.id == login.id }) else { return }
        let account = Keychain.code(login.id)
        logins.removeAll { $0.id == login.id }
        var changed = stored
        changed.hasOneTimeCode = code == nil ? nil : true
        changed.updated = Date()
        logins.append(changed)
        logins.sort(by: Self.loginOrder)
        if let code {
            persist(Keychain.passwords, writing: [(account, Data(code.setup.utf8))])
        } else {
            persist(Keychain.passwords, deleting: [account])
        }
    }

    /// the profile's logins with codes on any subdomain of `origin`'s registrable domain,
    /// most recently used first
    func codeMatches(for origin: String, in profile: UUID) -> [SavedLogin] {
        guard Self.isSecure(origin), let host = URL(string: origin)?.host() else { return [] }
        let site = Self.registrableDomain(host) ?? host
        return logins(in: profile).filter {
            $0.hasOneTimeCode == true && Self.isSecure($0.origin) && (Self.registrableDomain($0.host) ?? $0.host) == site
        }
        .sorted { ($0.lastUsed ?? $0.updated) > ($1.lastUsed ?? $1.updated) }
    }

    func setNeverSave(_ host: String, _ never: Bool) {
        neverSave.removeAll { $0 == host }
        if never { neverSave.append(host) }
        UserDefaults.standard.set(neverSave, forKey: Self.neverSaveKey)
    }

    // MARK: - Recipes

    func recipes(in profile: UUID) -> [PasswordRecipe] { recipes.filter { owner($0.profile) == profile } }

    /// the usable recipes a frame on `origin` under a top document on `top` is offered; none unless both are secure
    func recipes(for origin: String, under top: String, in profile: UUID) -> [PasswordRecipe] {
        guard Self.isSecure(origin), Self.isSecure(top) else { return [] }
        return recipes(in: profile).filter(\.isUsable)
    }

    private static func recipeSitesKey(_ profile: UUID) -> String { "passwordRecipeSites." + profile.uuidString }

    /// the registrable domains a recipe's password has been filled on
    func recipeSites(in profile: UUID) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Self.recipeSitesKey(profile)) ?? [])
    }

    func recipeFilled(on host: String, in profile: UUID) {
        guard let domain = Self.registrableDomain(host.lowercased()), !recipeSites(in: profile).contains(domain) else { return }
        UserDefaults.standard.set(recipeSites(in: profile).union([domain]).sorted(), forKey: Self.recipeSitesKey(profile))
    }

    /// what a new-password field on `host` is offered of `recipes`: none on a lookalike, which is named instead
    func offer(_ recipes: [PasswordRecipe], on host: String, in profile: UUID) -> (recipes: [PasswordRecipe], lookalike: String?) {
        guard !recipes.isEmpty, let lookalike = lookalike(of: host, in: profile) else { return (recipes, nil) }
        return ([], lookalike)
    }

    /// the registrable domain of a saved login or recipe site `host` imitates without being: the same name under another
    /// suffix or with hyphens, confusable characters, one edit away, or the saved domain inside `host`
    func lookalike(of host: String, in profile: UUID) -> String? {
        let host = host.lowercased()
        guard let domain = Self.registrableDomain(host) else { return nil }
        let known = Set(logins(in: profile).filter { Self.isSecure($0.origin) }.compactMap { Self.registrableDomain($0.host) })
            .union(recipeSites(in: profile))
        guard !known.contains(domain) else { return nil }
        let name = Self.skeleton(PasswordRecipe.siteName(domain))
        let dotted = "." + host.replacingOccurrences(of: "-", with: ".") + "."
        return known.sorted().first { saved in
            let other = Self.skeleton(PasswordRecipe.siteName(saved))
            return name == other || (other.count >= 5 && Self.oneEditApart(name, other)) || dotted.contains("." + saved + ".")
        }
    }

    private nonisolated static func skeleton(_ name: String) -> String {
        [("rn", "m"), ("vv", "w"), ("0", "o"), ("1", "l"), ("i", "l"), ("3", "e"), ("5", "s")]
            .reduce(name.lowercased()) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    private nonisolated static func oneEditApart(_ a: String, _ b: String) -> Bool {
        let (short, long) = a.count <= b.count ? (Array(a), Array(b)) : (Array(b), Array(a))
        guard long.count - short.count <= 1, short != long else { return false }
        guard let i = short.indices.first(where: { short[$0] != long[$0] }) else { return true }
        return short.count == long.count
            ? short[(i + 1)...] == long[(i + 1)...]
            : short[i...] == long[(i + 1)...]
    }

    /// adds, or replaces the recipe with the same id
    func save(_ recipe: PasswordRecipe) {
        if let i = recipes.firstIndex(where: { $0.id == recipe.id }) {
            recipes[i] = recipe
        } else {
            recipes.append(recipe)
        }
        persistRecipes(of: recipe.profile)
    }

    func delete(_ recipe: PasswordRecipe) {
        recipes.removeAll { $0.id == recipe.id }
        persistRecipes(of: recipe.profile)
    }

    /// every profile's recipes, and the profiles whose item is there but unreadable
    private nonisolated static func storedRecipes() -> ([PasswordRecipe], Set<UUID>) {
        var all: [PasswordRecipe] = []
        var unreadable: Set<UUID> = []
        for account in Keychain.accounts(Keychain.passwords) where account.hasPrefix("recipes.") {
            guard let profile = UUID(uuidString: String(account.dropFirst("recipes.".count))) else { continue }
            guard let data = Keychain.secret(Keychain.passwords, account),
                let recipes = try? JSONDecoder().decode([PasswordRecipe].self, from: data)
            else {
                unreadable.insert(profile)
                continue
            }
            all += recipes
        }
        return (all, unreadable)
    }

    /// rewrites one profile's item, or deletes it once the profile has none
    private func persistRecipes(of profile: UUID) {
        guard !isUnreadable, !unreadableRecipes.contains(profile) else { return }
        let account = Keychain.recipes(profile)
        let own = recipes.filter { $0.profile == profile }
        let data = own.isEmpty ? nil : try? JSONEncoder().encode(own)
        Self.queue.async {
            if let data { Keychain.put(Keychain.passwords, account, data) } else { Keychain.delete(Keychain.passwords, account) }
        }
    }

    // MARK: - Passkeys

    func passkeyKey(_ passkey: SavedPasskey) -> Data? {
        Self.queue.sync { Keychain.secret(Keychain.passkeys, passkey.id) }
    }

    /// The new key is written and read back before the credential it replaces (same ID, or same relying
    /// party and user handle) is removed; false when the Keychain didn't keep it or another profile owns the ID.
    func add(_ passkey: SavedPasskey, key: Data) -> Bool {
        guard !isUnreadable, !passkeys.contains(where: { $0.id == passkey.id && $0.profile != passkey.profile })
        else { return false }
        let kept = Self.queue.sync { Self.putKey(key, for: passkey) }
        guard kept else { return false }
        persist(Keychain.passkeys, deleting: settle(passkey))
        return true
    }

    private nonisolated static func putKey(_ key: Data, for passkey: SavedPasskey) -> Bool {
        Keychain.put(Keychain.passkeys, passkey.id, key) == errSecSuccess && Keychain.secret(Keychain.passkeys, passkey.id) == key
    }

    /// indexes a passkey whose key is already kept in place of the credentials it replaces, whose
    /// keys are returned for `persist` to delete
    private func settle(_ passkey: SavedPasskey) -> [String] {
        let replaced = clashes(with: passkey)
        passkeys.removeAll { old in replaced.contains { $0.id == old.id } }
        passkeys.append(passkey)
        passkeys.sort { ($0.rpID, $0.userName) < ($1.rpID, $1.userName) }
        return replaced.map(\.id).filter { $0 != passkey.id }
    }

    private func clashes(with passkey: SavedPasskey) -> [SavedPasskey] {
        passkeys.filter {
            $0.profile == passkey.profile
                && ($0.id == passkey.id || ($0.rpID == passkey.rpID && $0.userHandle == passkey.userHandle))
        }
    }

    nonisolated struct ImportedPasskey: Sendable, CustomStringConvertible {
        let passkey: SavedPasskey
        let key: Data
        var description: String { "\(passkey.rpID) \(passkey.userName)" }
    }

    /// Adds each new credential with its key written off the main thread. One whose ID, or site and user, this
    /// profile holds under another key is kept as it is unless `replacing`; an ID another profile owns is skipped.
    func importPasskeys(
        _ items: [ImportedPasskey], replacing: Bool = false
    ) async -> (added: [SavedPasskey], kept: [ImportedPasskey], skipped: Int)? {
        guard !isUnreadable else { return nil }
        var added: [SavedPasskey] = [], kept: [ImportedPasskey] = [], skipped = 0, gone: [String] = []
        for item in items {
            let passkey = item.passkey
            guard !passkeys.contains(where: { $0.id == passkey.id && $0.profile != passkey.profile }) else {
                skipped += 1
                continue
            }
            let held = clashes(with: passkey).map(\.id)
            let outcome: Bool? = await withCheckedContinuation { done in
                Self.queue.async {
                    if held.contains(where: { Keychain.secret(Keychain.passkeys, $0) == item.key }) { return done.resume(returning: nil) }
                    done.resume(returning: held.isEmpty || replacing ? Self.putKey(item.key, for: passkey) : false)
                }
            }
            switch outcome {
            case true?:
                gone += settle(passkey)
                added.append(passkey)
            case false? where !held.isEmpty && !replacing: kept.append(item)
            default: skipped += 1
            }
        }
        if !added.isEmpty { persist(Keychain.passkeys, deleting: gone) }
        return (added, kept, skipped)
    }

    func delete(_ passkey: SavedPasskey) {
        passkeys.removeAll { $0.id == passkey.id }
        persist(Keychain.passkeys, deleting: [passkey.id])
    }

    /// a deleted profile takes its logins, codes, passkeys and recipes with it
    func deleteAll(in profile: UUID) {
        let doomed = logins.filter { $0.profile == profile }
        if !doomed.isEmpty {
            logins.removeAll { $0.profile == profile }
            persist(Keychain.passwords, deleting: doomed.flatMap { [$0.id.uuidString, Keychain.code($0.id)] })
        }
        let keys = passkeys.filter { $0.profile == profile }
        if !keys.isEmpty {
            passkeys.removeAll { $0.profile == profile }
            persist(Keychain.passkeys, deleting: keys.map(\.id))
        }
        recipes.removeAll { $0.profile == profile }
        persistRecipes(of: profile)
        UserDefaults.standard.removeObject(forKey: Self.recipeSitesKey(profile))
    }

    /// what a record stores for `profile`: the default profile is nil, as before profiles
    nonisolated static func stored(_ profile: UUID) -> UUID? {
        profile == Profile.defaultID ? nil : profile
    }

    // MARK: - Sites

    typealias SuffixCheck = @convention(c) (CFString) -> DarwinBoolean
    /// CFNetwork's copy of the Public Suffix List, ICANN and private sections with their wildcards
    /// and exceptions: the one WebKit reads. Looked up in every loaded image (RTLD_DEFAULT).
    nonisolated static let isPublicSuffix = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_CFHostIsDomainTopLevel")
        .map { unsafeBitCast($0, to: SuffixCheck.self) }

    /// The site boundary for passkey rpIds, verification codes, recipes and Settings' grouping: one
    /// label more than the longest public suffix, or than the last label when none is listed. Nil for
    /// a public suffix, a bare label, or an IP address.
    nonisolated static func registrableDomain(_ host: String) -> String? {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !isIPAddress(host) else { return nil }
        let labels = host.split(separator: ".")
        let suffix =
            labels.indices.first { isPublicSuffix?(labels[$0...].joined(separator: ".") as CFString).boolValue == true }
            ?? labels.count - 1
        guard suffix > 0 else { return nil }
        return labels[(suffix - 1)...].joined(separator: ".")
    }

    nonisolated static func isIPAddress(_ host: String) -> Bool {
        host.contains(":") || (!host.isEmpty && host.allSatisfy { $0.isNumber || $0 == "." })
    }

    /// https anywhere, http only on the loopback host
    nonisolated static func isSecure(_ origin: String) -> Bool {
        guard let url = URL(string: origin), let host = url.host() else { return false }
        return url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
    }

    // MARK: - Import

    nonisolated struct ImportSummary: Sendable {
        var added = 0
        var updated = 0
        var skipped = 0
        /// rows for an app, not a website
        var appOnly = 0
        /// entries left unwritten because they differ from a login, not one this import added, at least as new as the file's copy
        var kept: [ImportEntry] = []
        /// the ids of the logins this import added
        var written: Set<UUID> = []
    }

    /// one login an import offers; it describes itself without its secrets
    nonisolated struct ImportEntry: Sendable, CustomStringConvertible {
        let origin: String
        let username: String
        let password: String
        let code: Data?
        let title: String?
        let notes: String?
        /// when the source last changed it, nil when the source doesn't say
        let modified: Date?

        init(origin: String, username: String, password: String, code: Data?, title: String?, notes: String?, modified: Date?) {
            (self.origin, self.username, self.password, self.code, self.modified) = (origin, username, password, code, modified)
            self.title = title?.isEmpty == false ? title : nil
            self.notes = notes?.isEmpty == false ? notes : nil
        }

        var description: String { "\(origin) \(username)" }
    }

    /// Chromium-family, Firefox, Safari, Bitwarden and 1Password exports, told apart by header
    /// names, parsed off the main actor; nil when the header has no url or password column, or the
    /// store is unreadable
    func importCSV(_ text: String, into profile: UUID) async -> ImportSummary? {
        guard !isUnreadable, let parsed = await Self.parseEntries(text) else { return nil }
        return await importEntries(parsed.entries, into: profile, counted: parsed.counted)
    }

    @concurrent private nonisolated static func parseEntries(_ text: String) async -> (entries: [ImportEntry], counted: ImportSummary)? {
        entries(text)
    }

    /// Writes each entry as its own job on `queue`, so a read made meanwhile waits for one entry, not
    /// the file. A differing password, code, note or title replaces ours only when `replacing` or
    /// when the entry's `modified` is newer than our login; otherwise the entry lands in `kept`.
    func importEntries(
        _ entries: [ImportEntry], into profile: UUID, counted: ImportSummary = ImportSummary(), replacing: Bool = false,
        progress: ((Double) -> Void)? = nil
    ) async -> ImportSummary? {
        guard !isUnreadable else { return nil }
        var summary = counted
        var (known, seen, dropped) = ([String: SavedLogin](), revision &- 1, [String]())
        // logins saved, edited or deleted while an entry is written are seen from the next look
        func look() {
            guard seen != revision else { return }
            (known, seen) = (Dictionary(logins(in: profile).map { ($0.origin + "\n" + $0.username, $0) }) { first, _ in first }, revision)
        }
        for (n, entry) in entries.enumerated() {
            if n % 64 == 0 { progress?(Double(n) / Double(entries.count)) }
            let key = entry.origin + "\n" + entry.username
            let put = { (existing: SavedLogin?) async -> (login: SavedLogin?, kept: Bool) in
                await withCheckedContinuation { continuation in
                    Self.queue.async {
                        continuation.resume(returning: Self.write(entry, over: existing, in: profile, replacing: replacing))
                    }
                }
            }
            look()
            var existing = known[key]
            var (written, kept) = await put(existing)
            look()
            if known[key]?.id != existing?.id, existing.map({ old in !logins.contains { $0.id == old.id } }) ?? true {
                // a login saved here, or the one written over deleted, while the entry was written: it goes over the
                // current one. One renamed meanwhile keeps the write as its update
                if existing == nil, let stray = written { dropped += [stray.id.uuidString, Keychain.code(stray.id)] }
                existing = known[key]
                (written, kept) = await put(existing)
                look()
            }
            if kept, let existing, summary.written.contains(existing.id) {
                summary.skipped += 1
            } else if kept {
                summary.kept.append(entry)
            }
            guard let written else {
                if !kept { summary.skipped += 1 }
                continue
            }
            if let existing, let i = logins.firstIndex(where: { $0.id == existing.id }) {
                // only what the import changed, over whatever was edited while it ran
                logins[i].updated = written.updated
                if written.hasOneTimeCode == true { logins[i].hasOneTimeCode = true }
                if written.notes != existing.notes { logins[i].notes = written.notes }
                if written.title != existing.title { logins[i].title = written.title }
                if logins[i].username == entry.username { known[key] = logins[i] }
                summary.updated += 1
            } else if existing == nil {
                logins.append(written)
                known[key] = written
                summary.written.insert(written.id)
                summary.added += 1
            }
            seen = revision
        }
        progress?(1)
        logins.sort(by: Self.loginOrder)
        persist(Keychain.passwords, deleting: dropped)
        return summary
    }

    /// an export's logins, one per web origin in a row, with the rows it skips and those for apps
    /// counted; nil when the header names no url or password column
    nonisolated static func entries(_ text: String) -> (entries: [ImportEntry], counted: ImportSummary)? {
        let table = parseCSV(text)
        guard let first = table.first else { return nil }
        let header = first.map {
            $0.replacingOccurrences(of: "\u{FEFF}", with: "").trimmingCharacters(in: .whitespaces).lowercased()
        }
        func column(_ names: [String]) -> Int? { names.lazy.compactMap { header.firstIndex(of: $0) }.first }
        guard
            let urlColumn = column([
                "url", "urls", "login_uri", "website", "websites", "web site", "login url", "uri", "origin", "hostname",
            ]),
            let passwordColumn = column(["password", "login_password"])
        else { return nil }
        let userColumn = column([
            "username", "login_username", "user name", "login name", "login", "email", "e-mail",
        ])
        let emailColumn = column(["email", "e-mail"])
        let moreColumn = column(["additional_urls"])
        let codeColumn = column([
            "otpauth", "login_totp", "totp", "otp", "one-time password", "otpauth url", "2fa", "otpurl", "otpsecret",
        ])
        let titleColumn = column(["title", "name", "account", "service"])
        let notesColumn = column(["notes", "note", "extra", "comment", "comments"])
        let changedColumn = column(["timepasswordchanged"])
        var entries: [ImportEntry] = []
        var counted = ImportSummary()
        for row in table.dropFirst() where row.contains(where: { !$0.isEmpty }) {
            func cell(_ index: Int?) -> String {
                guard let index, index < row.count else { return "" }
                return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let password = row.indices.contains(passwordColumn) ? row[passwordColumn] : ""
            guard !password.isEmpty, entries.count < importLimit, row.allSatisfy({ $0.utf8.count <= 65_536 }) else {
                counted.skipped += 1
                continue
            }
            // NordPass writes its further addresses as a JSON array
            let more = (try? JSONSerialization.jsonObject(with: Data(cell(moreColumn).utf8))) as? [String] ?? []
            let found = addresses(cell(urlColumn)) + more
            var seen = Set<String>()
            let origins = found.compactMap(importOrigin).filter { seen.insert($0).inserted }.prefix(16)
            guard !origins.isEmpty else {
                if found.contains(where: { $0.contains("://") && !$0.lowercased().hasPrefix("http") }) {
                    counted.appOnly += 1
                } else {
                    counted.skipped += 1
                }
                continue
            }
            // Firefox: milliseconds since 1970
            let modified = Double(cell(changedColumn)).map { $0 / 1000 }.flatMap {
                (0...4_102_444_800).contains($0) ? Date(timeIntervalSince1970: $0) : nil
            }
            let code = OneTimeCode(cell(codeColumn)).map { Data($0.setup.utf8) }
            let title = cell(titleColumn)
            for origin in origins {
                entries.append(
                    ImportEntry(
                        origin: origin, username: cell(userColumn).isEmpty ? cell(emailColumn) : cell(userColumn),
                        password: password, code: code,
                        title: URL(string: origin)?.host() == title ? nil : title,
                        notes: cell(notesColumn).replacingOccurrences(of: "\r\n", with: "\n"),
                        modified: modified))
            }
        }
        return (entries, counted)
    }

    /// the most logins one import takes
    nonisolated static let importLimit = 100_000

    /// The addresses in one url cell, split at line breaks and commas. A piece without a scheme is part
    /// of the address before it when that one has a path, query or fragment, or when it has no dot.
    nonisolated private static func addresses(_ cell: String) -> [String] {
        var list: [String] = []
        for line in cell.split(whereSeparator: \.isNewline) {
            for piece in line.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !piece.isEmpty {
                guard let last = list.last, !piece.contains("://") else {
                    list.append(piece)
                    continue
                }
                let rest = last.range(of: "://").map { last[$0.upperBound...] } ?? last[...]
                if piece.contains("."), !rest.contains(where: { "/?#".contains($0) }) { list.append(piece) }
            }
        }
        return list
    }

    /// An address's origin: lowercase scheme and host, the host in punycode without a trailing dot,
    /// no default port. Nil for anything but http(s) with a host.
    nonisolated static func importOrigin(_ address: String) -> String? {
        let address = address.contains("://") ? address : "https://" + address
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
            var host = url.host(percentEncoded: false)?.lowercased()
        else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-._:".contains($0)) })
        else { return nil }
        if host.contains(":") { host = "[\(host)]" }
        guard let port = url.port else { return "\(scheme)://\(host)" }
        guard (1...65_535).contains(port) else { return nil }
        return port == (scheme == "https" ? 443 : 80) ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port)"
    }

    /// One entry's Keychain writes, on `queue`, and the login to index: nil when it changes nothing or
    /// the Keychain refused it. Missing values are always filled; `kept` when a differing one wasn't.
    nonisolated private static func write(
        _ row: ImportEntry, over existing: SavedLogin?, in profile: UUID, replacing: Bool
    ) -> (login: SavedLogin?, kept: Bool) {
        let now = Date()
        let password = Data(row.password.utf8)
        var items: [(String, Data)] = []
        guard var login = existing else {
            var login = SavedLogin(
                id: UUID(), origin: row.origin, username: row.username, created: now, updated: now, notes: row.notes,
                profileID: stored(profile), title: row.title)
            items = [(login.id.uuidString, password)]
            if let code = row.code {
                items.append((Keychain.code(login.id), code))
                login.hasOneTimeCode = true
            }
            return (Keychain.put(Keychain.passwords, items) == errSecSuccess ? login : nil, false)
        }
        let mayReplace = replacing || row.modified.map { $0 > login.updated } == true
        var changed = false
        var kept = false
        func offer(_ ours: Bool, _ theirs: Bool, take: () -> Void) {
            guard theirs else { return }
            if ours && !mayReplace {
                kept = true
            } else {
                take()
                changed = true
            }
        }
        let storedPassword = Keychain.secret(Keychain.passwords, login.id.uuidString)
        offer(storedPassword != nil, storedPassword != password) {
            items.append((login.id.uuidString, password))
        }
        if let code = row.code {
            let storedCode = Keychain.secret(Keychain.passwords, Keychain.code(login.id))
            offer(storedCode != nil, storedCode != code) {
                items.append((Keychain.code(login.id), code))
                login.hasOneTimeCode = true
            }
        }
        if let notes = row.notes {
            offer(login.notes != nil, login.notes != notes) {
                login.notes = notes
            }
        }
        if let title = row.title {
            offer(login.title != nil, login.title != title) {
                login.title = title
            }
        }
        guard changed, Keychain.put(Keychain.passwords, items) == errSecSuccess else { return (nil, kept) }
        login.updated = now
        return (login, kept)
    }

    /// RFC 4180: quoted fields may hold commas, doubled quotes and line breaks
    nonisolated static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var pendingQuote = false
        for c in text.hasPrefix("\u{FEFF}") ? text.dropFirst() : text[...] {
            if quoted {
                if pendingQuote {
                    pendingQuote = false
                    if c == "\"" {
                        field.append(c)
                        continue
                    }
                    quoted = false
                } else if c == "\"" {
                    pendingQuote = true
                    continue
                } else {
                    field.append(c)
                    continue
                }
            }
            switch c {
            case "\"" where field.isEmpty: quoted = true
            case ",":
                row.append(field)
                field = ""
            case "\n", "\r\n", "\r":
                row.append(field)
                field = ""
                rows.append(row)
                row = []
            default: field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    /// `logins` as CSV once the owner passes a check of its own, whatever window is open or policy chosen;
    /// nil when refused
    func exportCSV(_ logins: [SavedLogin]) async -> (text: String, count: Int)? {
        guard await OwnerUnlock.check("export your saved passwords") else { return nil }
        let rows = await secrets(of: logins).map {
            (name: $0.login.host, url: $0.login.origin, username: $0.login.username, password: $0.password, code: $0.code ?? "",
                notes: $0.login.notes ?? "")
        }
        return (Self.csv(rows), rows.count)
    }

    /// Chrome's export shape, which every password manager reads, with an `otpauth` column
    /// when any row has a code
    nonisolated static func csv(
        _ rows: [(name: String, url: String, username: String, password: String, code: String, notes: String)]
    ) -> String {
        func field(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let codes = rows.contains { !$0.code.isEmpty }
        let notes = rows.contains { !$0.notes.isEmpty }
        let lines = rows.map {
            ([$0.name, $0.url, $0.username, $0.password] + (codes ? [$0.code] : []) + (notes ? [$0.notes] : []))
                .map(field).joined(separator: ",")
        }
        let head = ["name", "url", "username", "password"] + (codes ? ["otpauth"] : []) + (notes ? ["notes"] : [])
        return ([head.joined(separator: ",")] + lines).joined(separator: "\n") + "\n"
    }
}
