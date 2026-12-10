// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Network
import SwiftUI
import WebKit

/// 8 preset colors for profile distinction, matching container palettes
enum ProfileColor: String, CaseIterable, Identifiable, Codable {
    case blue, teal, green, yellow, orange, red, pink, purple

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .blue: Color(red: 0.22, green: 0.68, blue: 1.0)
        case .teal: Color(red: 0.0, green: 0.78, blue: 0.60)
        case .green: Color(red: 0.32, green: 0.72, blue: 0.28)
        case .yellow: Color(red: 1.0, green: 0.74, blue: 0.31)
        case .orange: Color(red: 1.0, green: 0.44, blue: 0.22)
        case .red: Color(red: 1.0, green: 0.29, blue: 0.33)
        case .pink: Color(red: 0.89, green: 0.36, blue: 0.73)
        case .purple: Color(red: 0.56, green: 0.35, blue: 1.0)
        }
    }

    /// the colour for a profile that never picked one, derived from the id's bytes:
    /// `hashValue` is seeded per process, so it changed colour on every relaunch
    static func stable(for id: UUID) -> ProfileColor {
        let sum = withUnsafeBytes(of: id.uuid) { Array($0) }.reduce(0) { $0 &+ Int($1) }
        return allCases[sum % allCases.count]
    }
}

/// a browsing identity: its own cookies and site data, favourites, history,
/// archive, page index and saved passwords. every space belongs to exactly one
@Observable
final class Profile: Identifiable {
    /// the profile every install starts with. its jar is `WKWebsiteDataStore.default()`
    /// and its files are the app's top-level ones, so it can never be deleted
    nonisolated static let defaultID = UUID(uuidString: "A27E0000-0000-4000-8000-000000000001")!

    let id: UUID
    var name: String
    /// SF Symbol name or emoji glyph, like a space's
    var icon: String
    /// color theme for tabs overriding their space's profile
    var color: String?
    /// the favourites grid shown above every space in this profile
    var essentials: [BrowserTab] = []

    /// the chosen colour, or the stable default when none is chosen (or it no longer parses)
    var preset: ProfileColor {
        if let color, let chosen = ProfileColor(rawValue: color) {
            return chosen
        }
        return .stable(for: id)
    }

    var displayColor: Color { preset.color }

    // the default profile also writes its choices to the app-wide keys, which
    // backups and older builds read
    var searchEngine: SearchEngine {
        didSet { mirror(searchEngine.rawValue, SearchEngine.storageKey) }
    }
    var suggestsSearches: Bool {
        didSet { mirror(suggestsSearches, SearchSuggest.enabledKey) }
    }
    /// how long an untouched Today tab waits before it's archived; 0 is never
    var archiveAfterHours: Double {
        didSet { mirror(archiveAfterHours, TabManager.autoArchiveHoursKey) }
    }
    static let archiveChoices: [Double] = [0, 6, 12, 24, 48, 168]

    static func archiveLabel(_ hours: Double) -> String {
        switch hours {
        case 0: "Never"
        case ..<24: "\(Int(hours)) hours"
        case 24: "1 day"
        case 168: "1 week"
        default: "\(Int(hours / 24)) days"
        }
    }

    @ObservationIgnored private var openedHistory: HistoryStore?
    @ObservationIgnored private var openedArchive: ArchiveStore?
    @ObservationIgnored private var openedInputHistory: InputHistory?
    @ObservationIgnored private var openedSitePermissions: SitePermissionStore?

    var history: HistoryStore {
        if let openedHistory { return openedHistory }
        let store = HistoryStore(fileURL: file("history.json"))
        openedHistory = store
        return store
    }

    var archive: ArchiveStore {
        if let openedArchive { return openedArchive }
        let store = ArchiveStore(fileURL: file("archive.json"))
        openedArchive = store
        return store
    }

    var inputHistory: InputHistory {
        if let openedInputHistory { return openedInputHistory }
        let store = InputHistory(fileURL: file("input-history.json"))
        openedInputHistory = store
        return store
    }

    /// the default profile's is the app-wide file builds before profiles kept
    var sitePermissions: SitePermissionStore {
        if let openedSitePermissions { return openedSitePermissions }
        let store = SitePermissionStore(fileURL: file("permissions.json"))
        openedSitePermissions = store
        return store
    }

    /// the default profile's are the app-wide files builds before profiles kept
    @ObservationIgnored private(set) lazy var certificateTrust = CertificateTrust(
        fileURL: file("certificate-exceptions.json"), strictURL: file("strict-transport.json"))
    @ObservationIgnored private(set) lazy var pageIndex = FullTextIndex(fileURL: file("pagetext.sqlite"))
    @ObservationIgnored private(set) lazy var translationRules = TranslationRules(
        fileURL: file("translation-rules.json"))

    /// unset settings start from the app-wide ones, which are the default profile's
    init(
        id: UUID = UUID(), name: String, icon: String, color: String? = nil, searchEngine: SearchEngine? = nil,
        suggestsSearches: Bool? = nil, archiveAfterHours: Double? = nil
    ) {
        let defaults = UserDefaults.standard
        self.id = id
        self.name = name
        self.icon = icon
        self.color = color
        self.searchEngine = searchEngine ?? SearchEngine.stored
        self.suggestsSearches = suggestsSearches ?? defaults.bool(forKey: SearchSuggest.enabledKey)
        self.archiveAfterHours = archiveAfterHours
            ?? defaults.object(forKey: TabManager.autoArchiveHoursKey) as? Double
            ?? TabManager.defaultAutoArchiveHours
        if !isDefault { AppStorageLocation.keepWrites(under: Self.directory(for: id)) }
    }

    var isDefault: Bool { id == Self.defaultID }

    /// the opened stores' writes, made synchronously for a quit; a store never opened has
    /// nothing to write, and opening it would decode its file on main first
    func saveNow() {
        openedHistory?.saveNow()
        openedArchive?.saveNow()
        openedInputHistory?.saveNow()
        openedSitePermissions?.saveNow()
    }

    /// Forget All Sites: this profile's permission answers and the apps its sites may open
    func forgetSites() {
        sitePermissions.forgetAll()
        ExternalSchemes.forgetAll(in: id)
    }

    private func mirror(_ value: Any, _ key: String) {
        if isDefault { UserDefaults.standard.set(value, forKey: key) }
    }

    var dataStore: WKWebsiteDataStore { ProfileStore.dataStore(for: id) }

    /// set once this profile is deleted: nothing makes a folder for it again
    @ObservationIgnored private(set) var isDiscarded = false

    /// where this profile keeps a file of its own
    func file(_ name: String) -> URL {
        guard !isDefault else { return AppStorageLocation.file(name) }
        let dir = Self.directory(for: id)
        if !isDiscarded { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        return dir.appendingPathComponent(name)
    }

    /// for a deleted profile: drops its writes, then removes its folder once the page index has closed
    func discardFiles() {
        isDiscarded = true
        let folder = Self.directory(for: id)
        AppStorageLocation.discardWrites(under: folder)
        Task {
            await pageIndex.close()
            AppStorageLocation.removeDiscarded(folder)
        }
    }

    private static var folders: URL { AppStorageLocation.directory.appendingPathComponent("Profiles", isDirectory: true) }

    static func directory(for id: UUID) -> URL {
        folders.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// removes each empty `Profiles/<id>` that no profile in `ids` owns; `rmdir` refuses a folder holding anything
    static func sweepEmptyFolders(keeping ids: Set<UUID>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folders.path)) ?? [] {
            guard let id = UUID(uuidString: name), !ids.contains(id) else { continue }
            rmdir(directory(for: id).path)
        }
    }
}

/// resolves a profile to its live `WKWebsiteDataStore`, one instance per profile,
/// and mints the throwaway stores incognito windows browse in
enum ProfileStore {
    private static var stores: [UUID: WKWebsiteDataStore] = [:]
    /// live incognito stores and the profile each was opened from
    private static let privateStores = NSMapTable<WKWebsiteDataStore, NSUUID>.weakToStrongObjects()

    /// each profile's proxy (the chrome.proxy compat bridge), set by a VPN enabled
    /// in it; its incognito windows inherit it, as Chrome's do
    private static var proxyConfigurations: [UUID: [ProxyConfiguration]] = [:]

    static func setProxyConfigurations(_ configs: [ProxyConfiguration], for profile: UUID) {
        proxyConfigurations[profile] = configs
        dataStore(for: profile).proxyConfigurations = configs
        WebRTCRelay.shared.setActive(!configs.isEmpty, in: profile)
        for case let store as WKWebsiteDataStore in privateStores.keyEnumerator()
        where privateStores.object(forKey: store) as UUID? == profile {
            store.proxyConfigurations = configs
        }
    }

    static func dataStore(for id: UUID) -> WKWebsiteDataStore {
        guard id != Profile.defaultID else { return .default() }
        if let store = stores[id] { return store }
        let store = WKWebsiteDataStore(forIdentifier: id)
        store.proxyConfigurations = proxyConfigurations[id] ?? []
        stores[id] = store
        return store
    }

    /// a fresh non-persistent jar; whoever holds it decides how long it lives
    static func makePrivate(parent: UUID) -> WKWebsiteDataStore {
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = proxyConfigurations[parent] ?? []
        privateStores.setObject(parent as NSUUID, forKey: store)
        return store
    }

    /// the profile whose proxy a store browses through: its own, or its incognito window's parent
    static func proxyProfile(of store: WKWebsiteDataStore) -> UUID {
        profileID(of: store) ?? (privateStores.object(forKey: store) as UUID?) ?? Profile.defaultID
    }

    /// the profile a store belongs to; nil for an incognito store
    static func profileID(of store: WKWebsiteDataStore) -> UUID? {
        guard store.isPersistent else { return nil }
        return store.identifier ?? Profile.defaultID
    }

    /// erase a profile's site data without deleting the profile
    static func clear(_ id: UUID) async {
        await dataStore(for: id).removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    /// drop a deleted profile's jar from disk, after a delay: removal fails while a
    /// web view or the cached store still holds it. `reconcile` is the backstop
    static func destroy(_ id: UUID) {
        guard id != Profile.defaultID else { return }
        stores[id] = nil
        proxyConfigurations[id] = nil
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: id)
                debugLog("profile store destroyed: \(id)")
            } catch {
                debugLog("profile store removal failed (\(id)): \(error)")
            }
        }
    }

    /// on launch, delete any on-disk jar and empty folder no profile owns
    static func reconcile(keeping ids: Set<UUID>) {
        Profile.sweepEmptyFolders(keeping: ids)
        Task {
            // the fetch answers on WebKit's main run loop, which only the default store starts
            _ = WKWebsiteDataStore.default()
            for id in await WKWebsiteDataStore.allDataStoreIdentifiers where !ids.contains(id) {
                try? await WKWebsiteDataStore.remove(forIdentifier: id)
                debugLog("profile reconcile: swept orphan store \(id)")
            }
        }
    }
}
