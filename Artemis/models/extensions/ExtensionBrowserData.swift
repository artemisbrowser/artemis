// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import WebKit

/// the namespaces that read or change the browser itself, answered from the profile the asking
/// instance runs in, never another. each answers only if the manifest declares its permission
extension ExtensionAPIBridge {
    func handleBrowserData(
        _ type: String, _ message: [String: Any], for context: WKWebExtensionContext
    ) async -> [String: Any]? {
        let manager = BrowserWindows.shared.browserScope ?? ExtensionManager.shared.tabManager
        let profileID = Self.profile(of: context)
        let profile = profileID.flatMap { id in manager?.core.profile(id) }
        let closedTabs = (manager?.reopenable ?? []).filter { closed in
            closed.browsedAs == profileID && manager?.spaces.contains { $0.id == closed.spaceID } == true
        }
        switch type {
        case "history.search":
            guard ExtensionData.declares("history", context), let profile else { return ["items": []] }
            return ["items": ExtensionData.history(shown(profile, to: context), matching: message).map(ExtensionData.item)]

        case "history.add":
            guard ExtensionData.declares("history", context), let profile,
                let url = (message["url"] as? String).flatMap(URL.init(string:)),
                url.scheme == "http" || url.scheme == "https", !ContentBlocker.shared.isAdult(url)
            else { return ["ok": false] }
            let title = message["title"] as? String ?? ""
            let hidden = profile.history.entries.contains { $0.url == url && $0.isHidden(by: SpaceLock.shared.lockedIDs) }
            guard hidden || ExtensionManager.shared.isVisitedPrivately(url) else {
                profile.history.record(url: url, title: title)
                return ["ok": true]
            }
            let key = Self.key(of: context, in: profile.id)
            let earlier = Self.added[key]?[url]?.visitCount ?? 0
            Self.added[key, default: [:]][url] = HistoryEntry(url: url, title: title, lastVisited: Date(), visitCount: earlier + 1)
            return ["ok": true]

        case "history.delete":
            guard ExtensionData.declares("history", context), let profile else { return ["urls": []] }
            if message["all"] as? Bool == true, let manager {
                return await clearHistory(since: nil, in: profile, for: context, manager: manager)
                    ? ["urls": []] : ["urls": [], "error": "Some of history could not be cleared."]
            }
            // a url, or both ends of a range: never wider than the call names
            guard message["url"] is String || (message["start"] is Double && message["end"] is Double) else {
                return ["urls": [], "error": "A history delete needs a url or both ends of a range."]
            }
            let doomed = Set(ExtensionData.history(shown(profile, to: context), matching: message.merging(
                ["maxResults": Int.max, "text": ""]) { $1 }).map(\.url))
            let key = Self.key(of: context, in: profile.id)
            Self.added[key] = Self.added[key]?.filter { !doomed.contains($0.key) }
            let locked = SpaceLock.shared.lockedIDs
            let forgotten = { (entry: HistoryEntry) in doomed.contains(entry.url) && !entry.isHidden(by: locked) }
            let gone = profile.history.entries.filter(forgotten).map(\.url)
            profile.history.forget(where: forgotten)
            // the command bar lists a page's indexed text as history
            if !gone.isEmpty, await !profile.pageIndex.forget(gone) {
                return ["urls": doomed.map(\.absoluteString), "error": "Some of history could not be cleared."]
            }
            return ["urls": doomed.map(\.absoluteString)]

        case "topSites.get":
            guard ExtensionData.declares("topSites", context), let profile else { return ["sites": []] }
            let top = shown(profile, to: context).sorted { $0.visitCount > $1.visitCount }.prefix(10)
            return ["sites": top.map { ["url": $0.url.absoluteString, "title": $0.title] }]

        case "sessions.recent":
            guard ExtensionData.declares("sessions", context), let manager else { return ["sessions": []] }
            let limit = max(0, message["maxResults"] as? Int ?? 25)
            return ["sessions": closedTabs.prefix(limit).map { closed in
                ["lastModified": Int(closed.closedAt.timeIntervalSince1970),
                 "tab": ExtensionData.sessionTab(id: closed.id.uuidString, url: closed.url, title: closed.title,
                    pinned: closed.isPinned)]
            }]

        case "sessions.restore":
            guard ExtensionData.declares("sessions", context), let manager else { return [:] }
            let wanted: ClosedTab? = (message["sessionId"] as? String).map { id in closedTabs.first { $0.id.uuidString == id } }
                ?? closedTabs.first
            guard let wanted, let tab = manager.reopen(wanted) else { return [:] }
            return ["session": ["lastModified": Int(Date().timeIntervalSince1970),
                "tab": ExtensionData.sessionTab(id: tab.id.uuidString, url: wanted.url, title: tab.title, pinned: tab.isPinned)]]

        case "browsingData.remove":
            guard ExtensionData.declares("browsingData", context), let profile, let manager else { return ["ok": false] }
            return await removeBrowsingData(message, from: profile, for: context, manager: manager)

        case "userScripts.write", "userScripts.delete", "userScripts.registry":
            guard ExtensionData.declares("userScripts", context), let profileID else { return ["ok": false] }
            let reply = ExtensionData.userScriptFiles(type, message, for: context, in: profileID)
            if message["set"] != nil { UserScriptWorld.sync(context, in: profileID) }
            return reply

        case "userScripts.reply", "userScripts.port", "userScripts.execute", "userScripts.tabMessage":
            guard ExtensionData.declares("userScripts", context), let profileID else { return ["ok": false] }
            return await UserScriptWorld.handle(type, message, for: context, in: profileID)

        // Firefox lets any MV2 extension register code for the sites it can reach
        case "contentScripts.register", "contentScripts.unregister":
            guard context.webExtension.manifestVersion < 3, let profileID else { return ["ok": false] }
            return UserScriptWorld.contentScript(type, message, for: context, in: profileID)

        case "favicon.get":
            guard ExtensionData.declares("favicon", context), let profile,
                let host = (message["pageUrl"] as? String).flatMap(URL.init(string:))?.host(),
                shown(profile, to: context).contains(where: { $0.url.host() == host }),
                let tiff = FaviconStore.shared.icon(for: host)?.tiffRepresentation,
                let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            else { return [:] }
            return ["url": "data:image/png;base64," + png.base64EncodedString()]

        case "system.display":
            guard ExtensionData.declares("system.display", context) else { return ["displays": []] }
            return ["displays": Self.displays()]

        case "contentSettings.get", "contentSettings.set", "contentSettings.clear":
            guard ExtensionData.declares("contentSettings", context) else { return ["ok": false] }
            return contentSetting(type, message, for: context)

        case "fontSettings.list":
            guard ExtensionData.declares("fontSettings", context) else { return ["fonts": []] }
            return ["fonts": NSFontManager.shared.availableFontFamilies.sorted()
                .map { ["fontId": $0, "displayName": $0] }]

        default:
            return nil
        }
    }

    /// the content-setting types Artemis keeps per site, as its own permissions
    private static let sitePermissions: [String: SitePermission] = [
        "automaticDownloads": .downloads, "camera": .camera, "location": .location,
        "microphone": .microphone, "notifications": .notifications,
    ]

    /// the origins each extension set in the `regular` scope, by "id|profile|permission": its `clear` and its
    /// uninstall undo only its own
    private static var contentSet: [String: Set<String>] {
        get { (UserDefaults.standard.dictionary(forKey: "extensionContentSettings") as? [String: [String]] ?? [:]).mapValues { Set($0) } }
        set { UserDefaults.standard.set(newValue.mapValues { Array($0) }, forKey: "extensionContentSettings") }
    }
    /// the same for `incognito_session_only`: never written, and gone with the incognito answers it names
    private static var incognitoContentSet: [String: Set<String>] = [:]

    /// the last incognito window closed
    static func forgetIncognitoContentSettings() {
        incognitoContentSet = [:]
    }

    /// an uninstalled extension's site settings go with it, in every profile and incognito
    func forgetContentSettings(of id: String) {
        for (entries, ephemeral) in [(Self.contentSet, false), (Self.incognitoContentSet, true)] {
            for (key, origins) in entries where key.hasPrefix(id + "|") {
                let parts = key.split(separator: "|").map(String.init)
                guard parts.count == 3, let profile = UUID(uuidString: parts[1]),
                    let permission = SitePermission(rawValue: parts[2]),
                    let store = BrowserCore.shared.profile(profile)?.sitePermissions
                else { continue }
                for origin in origins { store.forget(origin, permission, ephemeral: ephemeral) }
            }
        }
        Self.contentSet = Self.contentSet.filter { !$0.key.hasPrefix(id + "|") }
        Self.incognitoContentSet = Self.incognitoContentSet.filter { !$0.key.hasPrefix(id + "|") }
    }

    /// a pattern names one site: scheme http, https or `*`, a host without wildcards, any path
    private func contentSetting(_ type: String, _ message: [String: Any], for context: WKWebExtensionContext) -> [String: Any] {
        guard let permission = Self.sitePermissions[message["type"] as? String ?? ""] else {
            return ["ok": false, "error": "Artemis doesn't offer this setting."]
        }
        let incognito = type == "contentSettings.get"
            ? message["incognito"] as? Bool == true : message["scope"] as? String == "incognito_session_only"
        guard !incognito || context.hasAccessToPrivateData else {
            return ["ok": false, "error": "You do not have permission to access incognito preferences."]
        }
        guard let profile = Self.profile(of: context), let store = BrowserCore.shared.profile(profile)?.sitePermissions else {
            return ["ok": false, "error": "This extension's profile is gone."]
        }
        let key = [context.uniqueIdentifier, profile.uuidString, permission.rawValue].joined(separator: "|")
        switch type {
        case "contentSettings.get":
            let url = (message["primaryUrl"] as? String).flatMap(URL.init(string:))
            guard let origin = SitePermissionStore.originString(url) else { return ["setting": "ask"] }
            let setting: String = switch store.decision(for: origin, permission, ephemeral: incognito) {
            case .allow: "allow"
            case .deny: "block"
            case nil: "ask"
            }
            return ["setting": setting]
        case "contentSettings.clear":
            let own = incognito ? Self.incognitoContentSet.removeValue(forKey: key) : Self.contentSet.removeValue(forKey: key)
            for origin in own ?? [] { store.forget(origin, permission, ephemeral: incognito) }
            return ["ok": true]
        default:
            let pattern = message["primaryPattern"] as? String ?? ""
            guard let match = pattern.wholeMatch(of: /(https?|\*):\/\/([^\/*\[\]]+)(\/.*)?/) else {
                return ["ok": false, "error": "Artemis keeps site settings for one site at a time."]
            }
            let schemes = match.1 == "*" ? ["https", "http"] : [String(match.1)]
            let origins = schemes.compactMap { SitePermissionStore.originString(URL(string: "\($0)://\(match.2)/")) }
            for origin in origins {
                switch message["setting"] as? String {
                case "allow": store.set(.allow, for: origin, permission, ephemeral: incognito)
                case "block": store.set(.deny, for: origin, permission, ephemeral: incognito)
                default: store.forget(origin, permission, ephemeral: incognito)
                }
            }
            if incognito {
                Self.incognitoContentSet[key, default: []].formUnion(origins)
            } else {
                Self.contentSet[key, default: []].formUnion(origins)
            }
            return ["ok": true]
        }
    }

    // MARK: - Browsing data

    /// not ok, removing nothing, when the website data can't be removed as asked, or when history can't be;
    /// as in Chrome, an origin filter on a type it can't filter, or naming something not an origin, is refused
    private func removeBrowsingData(
        _ message: [String: Any], from profile: Profile, for context: WKWebExtensionContext, manager: TabManager
    ) async -> [String: Any] {
        let requested = (message["types"] as? [String]) ?? []
        if let kept = requested.first(where: { ["downloads", "formData", "passwords"].contains($0) }) {
            return ["ok": false, "error": "Removing \(kept) is not permitted."]
        }
        let filters = ["origins", "excludeOrigins"].compactMap { message[$0] }.filter { !($0 is NSNull) }
        if !filters.isEmpty, requested.contains(where: { ExtensionData.dataTypes[$0] == nil }) {
            return ["ok": false, "error": "At least one data type doesn't support filtering by origin."]
        }
        let lists = filters.compactMap { $0 as? [String] }
        guard lists.count == filters.count else { return ["ok": false, "error": "Origins must be a list of origins."] }
        if let bad = lists.joined().first(where: { URL(string: $0)?.host()?.isEmpty != false }) {
            return ["ok": false, "error": "'\(bad)' is not a valid origin."]
        }
        guard let after = (message["since"] ?? 0.0) as? Double else {
            return ["ok": false, "error": "Error at property 'since': expected a time."]
        }
        let since = Date(timeIntervalSince1970: after / 1000)
        guard await ExtensionData.removeWebsiteData(requested, message, from: profile.dataStore) else { return ["ok": false] }
        guard requested.contains("history") else { return ["ok": true] }
        return ["ok": await clearHistory(
            since: since.timeIntervalSince1970 <= 0 ? nil : since, in: profile, for: context, manager: manager)]
    }

    // MARK: - History

    /// visits `history.add` gave a page a locked space hides or a private tab shows, by extension and
    /// profile: only that extension sees them, as it would a page never visited, and none is stored
    private static var added: [String: [URL: HistoryEntry]] = [:]

    /// the trail an extension may read or delete from: a locked space's visits are not in it, the
    /// visits it added itself are
    private func shown(_ profile: Profile, to context: WKWebExtensionContext) -> [HistoryEntry] {
        let entries = profile.history.entries(hiding: SpaceLock.shared.lockedIDs)
        guard var added = Self.added[Self.key(of: context, in: profile.id)], !added.isEmpty else { return entries }
        return entries.map { entry in
            guard let extra = added.removeValue(forKey: entry.url) else { return entry }
            let later = extra.lastVisited > entry.lastVisited ? extra : entry
            return HistoryEntry(url: entry.url, title: later.title, lastVisited: later.lastVisited,
                visitCount: entry.visitCount + extra.visitCount, typedCount: entry.typedCount)
        } + added.values
    }

    /// all of history (nil) clears as Settings' Clear Browsing Data does, input history and tab
    /// session blobs with it. while a locked space hides visits, only the pages shown go. false when some stays
    private func clearHistory(
        since: Date?, in profile: Profile, for context: WKWebExtensionContext, manager: TabManager
    ) async -> Bool {
        let key = Self.key(of: context, in: profile.id)
        Self.added[key] = Self.added[key]?.filter { entry in since.map { entry.value.lastVisited < $0 } ?? false }
        let locked = SpaceLock.shared.lockedIDs
        let lockedAway = ArchiveStore.filed(by: manager.spaces.filter { locked.contains($0.id) })
        profile.archive.forgetClosedByHand(since: since ?? .distantPast, keeping: lockedAway)
        var cleared = true
        if profile.history.entries.contains(where: { $0.isHidden(by: locked) })
            || profile.archive.entries.contains(where: { $0.isManual == true && lockedAway($0) })
        {
            let forgotten = { (entry: HistoryEntry) in
                !entry.isHidden(by: locked) && entry.lastVisited >= since ?? .distantPast
            }
            let gone = profile.history.entries.filter(forgotten).map(\.url)
            profile.history.forget(where: forgotten)
            profile.history.saveNow(keepsBackup: false)
            cleared = await profile.pageIndex.forget(gone)
        } else if let since {
            profile.history.clear(since: since)
            cleared = await profile.pageIndex.clear(since: since)
        } else {
            return await PrivacyCleaner.clear(.history, range: .all, in: profile, manager: manager).isEmpty
        }
        SpotlightIndex.forget(.profile(profile.id))
        return cleared && AppStorageLocation.unsavedClears().isDisjoint(with: [profile.history.fileURL, profile.archive.fileURL])
    }

    // MARK: - Displays

    /// Chrome's DisplayUnitInfo, in its top-left screen space
    private static func displays() -> [[String: Any]] {
        let height = NSScreen.screens.first?.frame.height ?? 0
        let rect = { (r: CGRect) -> [String: Any] in
            ["left": Int(r.minX), "top": Int(height - r.maxY), "width": Int(r.width), "height": Int(r.height)]
        }
        return NSScreen.screens.enumerated().map { index, screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let dpi = 72 * screen.backingScaleFactor
            return [
                "id": number?.stringValue ?? String(index), "name": screen.localizedName,
                "isPrimary": index == 0, "isEnabled": true, "isUnified": false,
                "isInternal": number.map { CGDisplayIsBuiltin($0.uint32Value) != 0 } ?? false,
                "bounds": rect(screen.frame), "workArea": rect(screen.visibleFrame),
                "dpiX": dpi, "dpiY": dpi, "rotation": 0, "mirroringSourceId": "",
                "mirroringDestinationIds": [], "modes": [], "displayZoomFactor": 1,
                "availableDisplayZoomFactors": [], "hasTouchSupport": false,
                "hasAccelerometerSupport": false,
                "overscan": ["left": 0, "top": 0, "right": 0, "bottom": 0],
            ]
        }
    }
}
