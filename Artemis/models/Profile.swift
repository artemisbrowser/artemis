// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Network
import WebKit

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
    /// the favourites grid shown above every space in this profile
    var essentials: [BrowserTab] = []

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
    @ObservationIgnored private var preloadingHistory = false
    @ObservationIgnored private var openedArchive: ArchiveStore?
    @ObservationIgnored private var openedInputHistory: InputHistory?
    @ObservationIgnored private var openedSitePermissions: SitePermissionStore?

    var history: HistoryStore {
        if let openedHistory { return openedHistory }
        let store = HistoryStore(fileURL: file("history.json"))
        openedHistory = store
        return store
    }

    /// reads the trail off main; asked for before it lands, `history` still reads it in place
    func preloadHistory() {
        guard openedHistory == nil, !preloadingHistory else { return }
        preloadingHistory = true
        let url = file("history.json")
        Task {
            let entries = await Task.detached { HistoryStore.read(url) }.value
            if openedHistory == nil { openedHistory = HistoryStore(fileURL: url, entries: entries ?? []) }
        }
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

    /// drops the indexed text of every page history says was visited in one of `spaces`
    func forgetPageText(visitedIn spaces: Set<UUID>) async {
        let urls = history.entries.filter { !$0.spaces.isDisjoint(with: spaces) }.map(\.url)
        if !urls.isEmpty { await pageIndex.forget(urls) }
    }
    @ObservationIgnored private(set) lazy var translationRules = TranslationRules(
        fileURL: file("translation-rules.json"))
    @ObservationIgnored private(set) lazy var pageWatches = PageWatchStore(fileURL: file("page-watches.json"))

    /// unset settings start from the app-wide ones, which are the default profile's
    init(
        id: UUID = UUID(), name: String, icon: String, searchEngine: SearchEngine? = nil,
        suggestsSearches: Bool? = nil, archiveAfterHours: Double? = nil
    ) {
        let defaults = UserDefaults.standard
        self.id = id
        self.name = name
        self.icon = icon
        self.searchEngine = searchEngine ?? SearchEngine.stored
        self.suggestsSearches = suggestsSearches ?? defaults.bool(forKey: SearchSuggest.enabledKey)
        self.archiveAfterHours = archiveAfterHours
            ?? defaults.object(forKey: TabManager.autoArchiveHoursKey) as? Double
            ?? TabManager.defaultAutoArchiveHours
        if !isDefault {
            AppStorageLocation.keepWrites(under: Self.directory(for: id))
            ProfileStore.deleted.remove(id)
        }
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

    /// for a deleted profile: gives up its easels and drops its writes, then removes its folder once the
    /// page index has closed; easels the Trash refused stay in it
    func discardFiles() {
        isDiscarded = true
        let folder = Self.directory(for: id)
        EaselPages.discard(of: self)
        AppStorageLocation.discardWrites(under: folder)
        DamagedFiles.shared.forget(under: folder)
        Self.discarding[id] = Task {
            await pageIndex.close()
            AppStorageLocation.removeDiscarded(folder, keeping: EaselPages.folderName)
        }
    }

    /// each deleted profile's page-index close and folder removal
    fileprivate static var discarding: [UUID: Task<Void, Never>] = [:]

    private static var folders: URL { AppStorageLocation.directory.appendingPathComponent("Profiles", isDirectory: true) }

    static func directory(for id: UUID) -> URL {
        folders.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// the profiles with a folder on disk, a deleted one's leftovers included
    static func folderIDs() -> [UUID] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folders.path)) ?? []).compactMap(UUID.init(uuidString:))
    }

    /// removes each empty `Profiles/<id>` that no profile in `ids` owns; `rmdir` refuses a folder holding anything
    static func sweepEmptyFolders(keeping ids: Set<UUID>) {
        for id in folderIDs() where !ids.contains(id) { rmdir(directory(for: id).path) }
    }
}

/// resolves a profile to its live `WKWebsiteDataStore`, one instance per profile,
/// and mints the throwaway stores incognito windows browse in
enum ProfileStore {
    private static var stores: [UUID: WKWebsiteDataStore] = [:]
    /// live throwaway stores and the profile each was made from
    private static let privateStores = NSMapTable<WKWebsiteDataStore, NSUUID>.weakToStrongObjects()
    /// those of them that go through their profile's proxy whatever its incognito rule
    private static let followingStores = NSHashTable<WKWebsiteDataStore>.weakObjects()

    /// each profile's proxy (the chrome.proxy compat bridge), set by a VPN enabled in it, and
    /// whether its incognito windows browse through it too: only when that VPN is allowed there
    private static var proxyConfigurations: [UUID: (configs: [ProxyConfiguration], incognito: Bool)] = [:]

    static func setProxyConfigurations(_ configs: [ProxyConfiguration], incognito: Bool, for profile: UUID) {
        proxyConfigurations[profile] = (configs, incognito)
        dataStore(for: profile).proxyConfigurations = configs
        WebRTCRelay.shared.setActive(!configs.isEmpty, incognito: incognito, in: profile)
        for case let store as WKWebsiteDataStore in privateStores.keyEnumerator()
        where privateStores.object(forKey: store) as UUID? == profile {
            store.proxyConfigurations = incognito || followingStores.contains(store) ? configs : []
        }
    }

    /// ids whose profile is gone; an import or sync can bring one back
    fileprivate static var deleted: Set<UUID> = []
    /// each deleted id's pending jar removal
    private static var removals: [UUID: Task<Void, Never>] = [:]
    /// a revival under way; a second caller for the same id waits on it
    private static var reviving: [UUID: Task<Bool, Never>] = [:]

    static func isDeleted(_ id: UUID) -> Bool { deleted.contains(id) }

    /// readies a deleted id for a profile again: ends its jar removal, then empties the jar and `Profiles/<id>` but for
    /// easels the Trash refused; false, with the id still deleted, while more remains or the id was deleted again
    static func revive(_ id: UUID) async -> Bool {
        guard deleted.contains(id) else { return true }
        if let running = reviving[id] { return await running.value }
        let task = Task { await empty(id) }
        reviving[id] = task
        defer { reviving[id] = nil }
        return await task.value
    }

    private static func empty(_ id: UUID) async -> Bool {
        let removal = removals.removeValue(forKey: id)
        removal?.cancel()
        await removal?.value
        await Profile.discarding.removeValue(forKey: id)?.value
        await clear(id)
        guard removals[id] == nil, AppStorageLocation.removeNow(Profile.directory(for: id), keeping: EaselPages.folderName) else {
            if removals[id] == nil { stores[id] = nil }
            return false
        }
        deleted.remove(id)
        return true
    }

    /// false once the store's profile, or an incognito store's parent, is deleted
    static func isLive(_ store: WKWebsiteDataStore) -> Bool { !deleted.contains(proxyProfile(of: store)) }

    static func dataStore(for id: UUID) -> WKWebsiteDataStore {
        guard id != Profile.defaultID else { return .default() }
        if let store = stores[id] { return store }
        let store = WKWebsiteDataStore(forIdentifier: id)
        store.proxyConfigurations = proxyConfigurations[id]?.configs ?? []
        stores[id] = store
        return store
    }

    /// a fresh non-persistent jar; whoever holds it decides how long it lives. One that `followsProfile`
    /// goes through the profile's proxy as the profile's own pages do, not by incognito's rule
    static func makePrivate(parent: UUID, followsProfile: Bool = false) -> WKWebsiteDataStore {
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = proxyConfigurations[parent].flatMap { followsProfile || $0.incognito ? $0.configs : nil } ?? []
        privateStores.setObject(parent as NSUUID, forKey: store)
        if followsProfile { followingStores.add(store) }
        return store
    }

    /// the profile whose proxy a store browses through: its own, or the one a throwaway store was made from
    static func proxyProfile(of store: WKWebsiteDataStore) -> UUID {
        profileID(of: store) ?? (privateStores.object(forKey: store) as UUID?) ?? Profile.defaultID
    }

    /// the profile a store belongs to; nil for an incognito store
    static func profileID(of store: WKWebsiteDataStore) -> UUID? {
        guard store.isPersistent else { return nil }
        return store.identifier ?? Profile.defaultID
    }

    /// erase a profile's site data without deleting the profile
    static func clear(_ id: UUID) async { await erase(dataStore(for: id)) }

    private static func erase(_ store: WKWebsiteDataStore) async {
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    /// drop a deleted profile's jar from disk once nothing holds it: removal fails while a web view, a service
    /// worker or the cached store still does, so what is in it goes first. `reconcile` finishes what this gives up on
    static func destroy(_ id: UUID) {
        guard id != Profile.defaultID else { return }
        deleted.insert(id)
        ProfileFetch.cancel(in: id)
        HiddenPage.stop(in: id)
        EaselPages.shared.closeHiddenPage(in: id)
        BrowserTab.forgetWarmPage { proxyProfile(of: $0) == id }
        stores[id] = nil
        proxyConfigurations[id] = nil
        removals[id] = Task {
            for _ in 0..<20 {
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                guard !isUsed(id) else { continue }
                if (try? await WKWebsiteDataStore.remove(forIdentifier: id)) != nil {
                    debugLog("profile store destroyed: \(id)")
                    return
                }
                // every round: a closing page can still write. Not `dataStore(for:)`, which would hold the store
                if !isUsed(id) { await erase(WKWebsiteDataStore(forIdentifier: id)) }
            }
            debugLog("profile store still in use after 12 s, left to reconcile: \(id)")
        }
    }

    /// whether a profile, space or tab still browses in this jar
    private static func isUsed(_ id: UUID) -> Bool {
        BrowserWindows.shared.allManagers.contains { manager in
            manager.core.profile(id) != nil || manager.allSpaces.contains { $0.profileID == id }
                || manager.allTabs.contains { profileID(of: $0.dataStore) == id }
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
