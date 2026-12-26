// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import WebKit

/// the browser-data namespaces' matching, shapes, website data and user-script files, which
/// the bridge uses to answer from its profiles
nonisolated enum ExtensionData {
    /// WebKit drops the permission keys it doesn't implement, so the manifest is the record: a
    /// required one, or an optional one the user granted since
    @MainActor static func declares(_ permission: String, _ context: WKWebExtensionContext) -> Bool {
        lists("permissions", permission, context)
            || lists("optional_permissions", permission, context)
                && ExtensionManager.shared.owner(of: context)?.extraPermissions.contains(permission) == true
    }

    static func lists(_ key: String, _ permission: String, _ context: WKWebExtensionContext) -> Bool {
        ((context.webExtension.manifest[key] as? [Any]) ?? []).contains { $0 as? String == permission }
    }

    // MARK: - History

    /// Chrome's history.search: every word in the url or title, within the time
    /// range (the last 24 hours unless given), newest first; a `url` matches exactly
    static func history(_ entries: [HistoryEntry], matching query: [String: Any]) -> [HistoryEntry] {
        let date = { (key: String) in (query[key] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } }
        if let url = query["url"] as? String {
            return entries.filter { $0.url.absoluteString == url }
        }
        let words = (query["text"] as? String ?? "").lowercased().split(separator: " ")
        let start = date("startTime") ?? date("start") ?? Date().addingTimeInterval(-86_400)
        let end = date("endTime") ?? date("end") ?? .distantFuture
        let limit = max(0, query["maxResults"] as? Int ?? 100)
        return entries
            .filter { entry in
                guard entry.lastVisited >= start, entry.lastVisited <= end else { return false }
                let haystack = (entry.url.absoluteString + " " + entry.title).lowercased()
                return words.allSatisfy { haystack.contains($0) }
            }
            .sorted { $0.lastVisited > $1.lastVisited }
            .prefix(limit).map { $0 }
    }

    static func item(_ entry: HistoryEntry) -> [String: Any] {
        ["url": entry.url.absoluteString, "title": entry.title,
         "lastVisitTime": entry.lastVisited.timeIntervalSince1970 * 1000,
         "visitCount": entry.visitCount, "typedCount": entry.typedCount]
    }

    static func sessionTab(id: String, url: URL, title: String, pinned: Bool) -> [String: Any] {
        ["sessionId": id, "url": url.absoluteString, "title": title, "index": -1, "windowId": -1,
         "active": false, "pinned": pinned, "highlighted": false, "incognito": false,
         "selected": false, "discarded": false, "autoDiscardable": true, "groupId": -1]
    }

    // MARK: - Browsing data

    /// passwords and form data stay: the vault is the user's, not an extension's to wipe
    static let dataTypes: [String: [String]] = [
        "appcache": [WKWebsiteDataTypeOfflineWebApplicationCache],
        "cache": [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache],
        "cacheStorage": [WKWebsiteDataTypeFetchCache],
        "cookies": [WKWebsiteDataTypeCookies],
        "fileSystems": [WKWebsiteDataTypeFileSystem],
        "indexedDB": [WKWebsiteDataTypeIndexedDBDatabases],
        "localStorage": [WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage],
        "serviceWorkers": [WKWebsiteDataTypeServiceWorkerRegistrations],
        "webSQL": [WKWebsiteDataTypeWebSQLDatabases],
    ]

    /// the website-data half of browsingData.remove, in one profile's store; false, removing
    /// nothing, for a `since` with an origin filter, as a site's records carry no date
    static func removeWebsiteData(
        _ requested: [String], _ message: [String: Any], from store: WKWebsiteDataStore
    ) async -> Bool {
        let since = Date(timeIntervalSince1970: (message["since"] as? Double ?? 0) / 1000)
        // Firefox's hostnames name hosts exactly, finer than a site's records: only cookies, of any age
        if let named = message["hostnames"] {
            guard let hosts = (named as? [String]).map({ Set($0.map { $0.lowercased() }) }), requested == ["cookies"],
                since.timeIntervalSince1970 <= 0, message["origins"] == nil, message["excludeOrigins"] == nil
            else { return false }
            let jar = store.httpCookieStore
            for cookie in await jar.allCookies() where hosts.contains(String(cookie.domain.lowercased().trimmingPrefix("."))) {
                await jar.deleteCookie(cookie)
            }
            return true
        }
        let types = Set(requested.flatMap { dataTypes[$0] ?? [] })
        guard !types.isEmpty else { return true }
        let hosts = { (key: String) in (message[key] as? [String]).map { Set($0.compactMap { URLComponents(string: $0)?.encodedHost?.lowercased() }) } }
        // an empty `origins` names no site, so removes nothing; an empty `excludeOrigins` spares none
        let only = hosts("origins"), except = hosts("excludeOrigins") ?? []
        guard only?.isEmpty != true else { return true }
        guard only != nil || !except.isEmpty else {
            await store.removeData(ofTypes: types, modifiedSince: since)
            return true
        }
        guard since.timeIntervalSince1970 <= 0 else { return false }
        // records are kept per registrable domain, so a host matches its domain's record
        let covers = { (hosts: Set<String>, domain: String) in
            hosts.contains { $0 == domain || $0.hasSuffix("." + domain) }
        }
        let records = await store.dataRecords(ofTypes: types).filter { record in
            only.map { covers($0, record.displayName) } ?? !covers(except, record.displayName)
        }
        await store.removeData(ofTypes: types, for: records)
        return true
    }

    // MARK: - User scripts

    /// each profile has its own user-script files and registry, the default profile's at the folder's top
    static func userScriptFolder(
        of context: WKWebExtensionContext, in profile: UUID
    ) -> (relative: String, folder: URL)? {
        guard let root = ExtensionInstaller.resourceURL(forStoredID: context.uniqueIdentifier) else { return nil }
        let relative = "__artemis/userscripts" + (profile == Profile.defaultID ? "" : "/" + profile.uuidString)
        return (relative, root.appendingPathComponent(relative, isDirectory: true))
    }

    /// user-script code lives as files in the extension's own package, where
    /// scripting.registerContentScripts can name it; nothing outside that folder
    static func userScriptFiles(
        _ type: String, _ message: [String: Any], for context: WKWebExtensionContext, in profile: UUID
    ) -> [String: Any] {
        guard let (relative, folder) = userScriptFolder(of: context, in: profile) else { return ["ok": false] }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = { (name: String) in
            String(name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? Character($0) : "_" })
        }
        switch type {
        case "userScripts.write":
            guard let name = message["name"] as? String, let code = message["code"] as? String
            else { return ["ok": false] }
            let file = safe(name) + ".js"
            // a byte-order mark keeps non-ASCII code UTF-8 however it is loaded
            guard (try? (Data([0xEF, 0xBB, 0xBF]) + Data(code.utf8))
                .write(to: folder.appendingPathComponent(file), options: .atomic)) != nil
            else { return ["ok": false] }
            return ["ok": true, "path": relative + "/" + file]
        case "userScripts.delete":
            for name in (message["names"] as? [String]) ?? [] {
                try? fm.removeItem(at: folder.appendingPathComponent(safe(name) + ".js"))
            }
            return ["ok": true]
        default:
            let registry = folder.appendingPathComponent("registry.json")
            if let value = message["set"] {
                guard let data = try? JSONSerialization.data(withJSONObject: value) else { return ["ok": false] }
                try? data.write(to: registry, options: .atomic)
                return ["ok": true]
            }
            let stored = (try? Data(contentsOf: registry))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [:]
            return ["ok": true, "registry": stored]
        }
    }
}
