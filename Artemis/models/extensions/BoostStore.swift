// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// owns the user's Boosts; `BoostInjection` puts them into pages
@Observable
@MainActor
final class BoostStore {
    static let shared = BoostStore()

    private static let legacyKey = "boostsV1"

    private(set) var boosts: [Boost]
    /// Boosts made in incognito: kept for this run, never saved, backed up or synced
    @ObservationIgnored private(set) var unsaved: Set<UUID> = []
    /// what may leave this run: every Boost not made in incognito
    var saved: [Boost] { boosts.filter { !unsaved.contains($0.id) } }

    func isSaved(_ boost: Boost) -> Bool { !unsaved.contains(boost.id) && boosts.contains { $0.id == boost.id } }

    /// after every change to `boosts`, saved or synced
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored let fileURL = AppStorageLocation.file("boosts.json")

    private init() {
        let file = AppStorageLocation.file("boosts.json")
        if let stored = AppStorageLocation.loadRows([Boost].self, from: file) {
            boosts = stored
        } else if let data = UserDefaults.standard.data(forKey: Self.legacyKey),
            let decoded = try? JSONDecoder().decode([Boost].self, from: data) {
            boosts = decoded
            if let encoded = try? JSONEncoder().encode(decoded) {
                AppStorageLocation.writeDurable(encoded, to: file)
            }
            UserDefaults.standard.removeObject(forKey: Self.legacyKey)
        } else {
            boosts = []
        }
    }

    func remove(_ boost: Boost) {
        boosts.removeAll { $0.id == boost.id }
        unsaved.remove(boost.id)
        persist()
    }

    /// the last incognito window closed: the Boosts it made go with it
    func forgetUnsaved() {
        guard !unsaved.isEmpty else { return }
        boosts.removeAll { unsaved.contains($0.id) }
        unsaved = []
        onChange?()
    }

    /// a Boost made in incognito stays in memory only
    func setEnabled(_ boost: Boost, _ enabled: Bool) {
        guard let i = boosts.firstIndex(where: { $0.id == boost.id }) else { return }
        boosts[i].isEnabled = enabled
        persist()
    }

    /// a Boost made in incognito is saved from now on, with its approval
    private func keep(_ id: UUID) {
        if unsaved.remove(id) != nil { BoostInjection.forget(always: true) }
    }

    /// save an edited Boost in place (the editor's Save), one made in incognito too, unless its site can't hold it
    func update(_ boost: Boost) {
        guard let i = boosts.firstIndex(where: { $0.id == boost.id }), let host = free(boost.host, for: boost.id) else { return }
        boosts[i] = boost
        boosts[i].host = host
        keep(boost.id)
        persist()
    }

    /// Settings' editor's Save: its site, CSS, script and page access over the Boost as stored now.
    /// an approval it had stays; code that arrived unapproved still waits for review, and so does a script
    /// that came with every site's Boost, whose approval never covers one
    func save(_ edited: Boost) {
        guard var current = boosts.first(where: { $0.id == edited.id }) else { return }
        let gainsScript = current.host == Boost.everySite && !current.js.isEmpty && !edited.js.isEmpty
        let keepsTrust = BoostInjection.isTrusted(current) && (!gainsScript || Self.host(of: edited.host) == Boost.everySite)
        (current.host, current.css, current.js, current.pageAccess) = (edited.host, edited.css, edited.js, edited.pageAccess)
        update(current)
        if keepsTrust, let saved = boosts.first(where: { $0.id == edited.id }) { BoostInjection.trust(saved) }
    }

    /// adds `boost` or replaces the one with its id. a preview skips the disk until the change that ends it;
    /// `unsaved` keeps a Boost this adds in memory only until a saving `put` without it, and leaves a saved one as it is
    func put(_ boost: Boost, saving: Bool = true, unsaved: Bool) {
        if let i = boosts.firstIndex(where: { $0.id == boost.id }) {
            guard !unsaved || self.unsaved.contains(boost.id) else { return }
            boosts[i] = boost
            if saving, !unsaved { keep(boost.id) }
        } else {
            boosts.append(boost)
            if unsaved { self.unsaved.insert(boost.id) }
        }
        if saving { persist() } else { onChange?() }
    }

    @discardableResult
    func create(host: String) -> Boost? {
        guard let host = free(host) else { return nil }
        let boost = Boost(host: host)
        boosts.append(boost)
        persist()
        return boost
    }

    /// `typed` as a host a Boost may take: usable, and held by no Boost other than `id`'s. one Boost per site
    func free(_ typed: String, for id: UUID? = nil) -> String? {
        let host = Self.host(of: typed)
        return Self.isUsable(host: host) && !boosts.contains { $0.host == host && $0.id != id } ? host : nil
    }

    /// every site, or a lowercase dotted host name: never one WebKit would match across sites, like a
    /// public suffix or the tail of an IP address
    static func isUsable(host: String) -> Bool {
        if host == Boost.everySite { return true }
        guard host.contains("."), host.allSatisfy({ $0.isLowercase || $0.isNumber || $0 == "-" || $0 == "." }),
            URL(string: "https://" + host)?.host() == host,
            host.split(separator: ".", omittingEmptySubsequences: false).last?.contains(where: \.isLetter) == true
        else { return false }
        return PasswordStore.isPublicSuffix?(host as CFString).boolValue == false
    }

    /// merge in Boosts from a backup or file, switched off, skipping covered or unusable hosts and any past
    /// `Boost.bounded`. one whose id is taken gets its own, so it can't inherit the approval of the one holding it
    @discardableResult
    func merge(_ incoming: [Boost]) -> Int {
        var hosts = Set(boosts.map(\.host)), ids = Set(boosts.map(\.id))
        let fresh = incoming.compactMap { boost -> Boost? in
            guard var boost = boost.bounded else { return nil }
            boost.host = Self.host(of: boost.host)
            guard Self.isUsable(host: boost.host), hosts.insert(boost.host).inserted else { return nil }
            if !ids.insert(boost.id).inserted { boost.id = UUID() }
            boost.isEnabled = false
            return boost
        }
        guard !fresh.isEmpty else { return 0 }
        boosts.append(contentsOf: fresh)
        persist()
        return fresh.count
    }

    /// `boost` as an .artemisboost file: its id, profile, incognito switch and approval stay here, and so do the
    /// zaps' names, which can quote the page
    static func file(of boost: Boost) -> Data? {
        var out = Boost(host: boost.host, css: boost.css, js: boost.js)
        (out.name, out.zaps, out.pageAccess, out.style) = (boost.name, boost.zaps, boost.pageAccess, boost.style)
        return try? JSONEncoder().encode(out)
    }

    /// takes in an .artemisboost file, switched off under an id of its own, so nothing in it is
    /// approved. false when it can't be read or its site already has a Boost
    func importFile(_ data: Data) -> Bool {
        guard data.count <= 1 << 20, var boost = try? JSONDecoder().decode(Boost.self, from: data) else { return false }
        (boost.id, boost.profile, boost.inPrivate) = (UUID(), nil, nil)
        return merge([boost]) == 1
    }

    func persist() {
        onChange?()
        guard let data = try? JSONEncoder().encode(saved) else { return }
        AppStorageLocation.writeDurableNow(data, to: fileURL)
    }

    /// a Boost's host from a typed site or a pasted url (`https://www.github.com/`), kept as `site(of:)` names it
    private static func host(of typed: String) -> String {
        let site = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let host = URL(string: site)?.host() ?? URL(string: "https://" + site)?.host() ?? site
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
