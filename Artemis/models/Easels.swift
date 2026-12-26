// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import UniformTypeIdentifiers
import WebKit

extension Addons {
    /// the easels plug-in, while it is added and loaded
    static var easels: EaselService? { AddonPlugins.shared.service(.easels) }
}

/// an easel's tab: a blank page at `artemis-easel://<id>` that the easels add-on's canvas covers
final class EaselPages: NSObject, WKURLSchemeHandler, EaselHost {
    static let shared = EaselPages()
    nonisolated static let scheme = "artemis-easel"
    /// the longest side, in pixels, the plug-in keeps a picture at
    static let maxSide = 16_384
    /// the most pixels the plug-in keeps a picture at, whatever its shape
    static let maxPixels = 4096 * 4096
    private static let canvas = NSUserInterfaceItemIdentifier("easel-canvas")
    /// posted after an import, so lists of easels read the folder again
    static let imported = Notification.Name("EaselPages.imported")

    static func url(_ id: String) -> URL { URL(string: "\(scheme)://\(id)")! }

    static func id(of url: URL?) -> String? { url?.scheme == scheme ? url?.host() : nil }

    nonisolated static let folderName = "Easels"

    static func folder(of profile: Profile) -> URL { profile.file(folderName) }

    /// the profile whose folder holds `id`, `tab`'s own before any other; nil for an incognito page, and for another
    /// profile's easel in a locked space unless `tab` is in a locked one too
    static func owner(of id: String, for tab: BrowserTab) -> Profile? {
        guard !tab.isPrivate else { return nil }
        let own = ProfileStore.proxyProfile(of: tab.dataStore)
        let holds = { (profile: Profile) in
            FileManager.default.fileExists(atPath: folder(of: profile).appendingPathComponent("\(id)/easel.json").path)
        }
        let profiles = BrowserCore.shared.profiles
        if let mine = profiles.first(where: { $0.id == own }), holds(mine) { return mine }
        guard !locked().contains(id) || tab.manager?.space(of: tab).map(SpaceLock.shared.isLocked) == true else { return nil }
        return profiles.first { $0.id != own && holds($0) }
    }

    /// true when `action` may load an easel: the tab's own load, reload or history, never a page's link or frame
    static func allows(_ action: WKNavigationAction, in tab: BrowserTab) -> Bool {
        guard let url = action.request.url, url.scheme == scheme else { return true }
        return action.targetFrame?.isMainFrame == true
            && (url == tab.requestedURL || url == tab.webView.url || action.navigationType == .backForward)
    }

    /// puts the canvas over `tab` while it shows an easel, and takes it off once it doesn't
    func cover(_ tab: BrowserTab) {
        let page = tab.webView
        for old in page.subviews where old.identifier == Self.canvas { old.removeFromSuperview() }
        guard let id = Self.id(of: page.url), let owner = Self.owner(of: id, for: tab),
            let canvas = Addons.easels?.canvas(id, in: Self.folder(of: owner))
        else { return }
        canvas.identifier = Self.canvas
        canvas.frame = page.bounds
        canvas.autoresizingMask = [.width, .height]
        page.addSubview(canvas)
        Self.notePlaces()
        if tab.manager?.selectedTab === tab { tab.webHost?.focusHostedWebView() }
    }

    /// the canvas over `tab`, while it shows an easel
    static func canvas(over tab: BrowserTab) -> NSView? { tab.webView.subviews.first { $0.identifier == canvas } }

    /// after the add-on comes or goes, in locked spaces too
    func reloadAll() {
        let core = BrowserCore.shared
        for tab in core.allEssentials + core.spaces.flatMap(\.tabs) where Self.id(of: tab.url) != nil { tab.webView.reload() }
    }

    /// what an Arc import's alert says under its headline: what was already here and every kind of thing left out,
    /// whole easels (phrases starting "easel") first
    static func summary(of result: EaselImport) -> String {
        let whole = { (phrase: String) in phrase.hasPrefix("easel") }
        let named = result.skipped.sorted { (whole($1.key) ? 1 : 0, $1.value, $0.key) < (whole($0.key) ? 1 : 0, $0.value, $1.key) }
        let shown = named.prefix(named.count > 20 ? 19 : 20).map { "• \($0.key): \($0.value)" }
        let rest = named.dropFirst(shown.count).reduce(0) { $0 + $1.value }
        return [
            result.stopped ? "Artemis stopped partway: this export unpacks to far more than its own size." : nil,
            result.already > 0 && !result.imported.isEmpty ? "\(result.already) \(result.already == 1 ? "was" : "were") already here." : nil,
            named.isEmpty ? nil : (["Left out:"] + shown + (rest > 0 ? ["• other things: \(rest)"] : [])).joined(separator: "\n"),
        ].compactMap { $0 }.joined(separator: "\n")
    }

    /// where `tab` is, loaded or not, and its home
    private static func pages(of tab: BrowserTab) -> [URL?] { [tab.url ?? tab.pendingURL ?? tab.lastAttemptedURL, tab.pinnedURL] }
    private static func ids(on tabs: [BrowserTab]) -> [String] { tabs.flatMap(pages).compactMap { id(of: $0) } }

    /// easels of the spaces locked right now: listed nowhere, opened or deleted only from inside them
    static func locked() -> Set<String> { easels(of: BrowserCore.shared.spaces.filter(SpaceLock.shared.isLocked)) }

    /// easels with a tab in, archived from, or last shown in one of `spaces`
    static func easels(of spaces: [Space]) -> Set<String> {
        guard !spaces.isEmpty else { return [] }
        let theirs = Set(spaces.map(\.id))
        let archived = BrowserCore.shared.profiles.flatMap(\.archive.entries).filter(ArchiveStore.filed(by: spaces))
        return Set(ids(on: spaces.flatMap(\.tabs)) + archived.compactMap { id(of: $0.url) } + places.filter { theirs.contains($0.value) }.keys)
    }

    /// in an easel's own folder: the id of the space it was last shown in, or nothing for a favourite
    private nonisolated static let placeFile = "space"
    private static var places: [String: UUID] = {
        let all = BrowserCore.shared.profiles.flatMap { easels(in: folder(of: $0)) }
        return Dictionary(all.compactMap { easel in
            (try? String(contentsOf: easel.appendingPathComponent(placeFile), encoding: .utf8)).flatMap(UUID.init(uuidString:))
                .map { (easel.lastPathComponent, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }()

    /// records `space` as the easel's, unless the one it has is locked right now
    static func place(_ id: String, in space: UUID?) {
        guard places[id] != space, places[id].map(SpaceLock.shared.lockedIDs.contains) != true else { return }
        write(id, space)
    }

    /// the easel's own folder, in whichever profile has it
    private static func home(of id: String) -> URL? {
        BrowserCore.shared.profiles.lazy.map { folder(of: $0).appendingPathComponent(id) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// whether `space` locks and an easel on this Mac is hidden with it
    static func hides(with space: Space) -> Bool { space.requiresUnlock && easels(of: [space]).contains { home(of: $0) != nil } }

    private static func write(_ id: String, _ space: UUID?) {
        guard let easel = home(of: id) else { return }
        places[id] = space
        AppStorageLocation.enqueueDurable {
            try? Data((space?.uuidString ?? "").utf8).write(to: easel.appendingPathComponent(placeFile), options: .atomic)
        }
    }

    /// records where each easel with a tab is; of several spaces, one that locks
    static func notePlaces() {
        let core = BrowserCore.shared
        var found: [String: UUID?] = [:]
        for id in ids(on: core.allEssentials) { found.updateValue(nil, forKey: id) }
        for space in core.spaces.filter({ !$0.requiresUnlock }) + core.spaces.filter(\.requiresUnlock) {
            for id in ids(on: space.tabs) { found.updateValue(space.id, forKey: id) }
        }
        for (id, space) in found { place(id, in: space) }
    }

    /// at launch, for easels from builds that recorded no space: where a tab has them, else what the archive says,
    /// a space that locks before the newest
    static func placeOld() {
        notePlaces()
        let core = BrowserCore.shared
        for profile in core.profiles {
            let bare = easels(in: folder(of: profile)).filter {
                places[$0.lastPathComponent] == nil && !FileManager.default.fileExists(atPath: $0.appendingPathComponent(placeFile).path)
            }
            guard !bare.isEmpty else { continue }
            let entries = Dictionary(grouping: core.profiles.flatMap(\.archive.entries)) { id(of: $0.url) }
            for easel in bare.map(\.lastPathComponent) {
                let spaces = (entries[easel] ?? []).compactMap { entry in core.spaces.first { ArchiveStore.filed(by: [$0])(entry) } }
                write(easel, (spaces.first(where: \.requiresUnlock) ?? spaces.first)?.id)
            }
        }
    }

    /// the drag pasteboard's change count as a drag last began on an incognito page
    static var incognitoDrag: Int?
    /// what is being dropped came from an incognito page; the next drag of any app moves the count on
    static var dropsFromIncognito: Bool { incognitoDrag == NSPasteboard(name: .drag).changeCount }

    /// replaced by a self-test, so nothing of its own lands in the Trash
    static var moveToTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// says that `count` easels stayed in a deleted profile's `folder`, once the delete or sync that asked has finished
    static var sayKept: (_ count: Int, _ folder: URL) -> Void = { count, folder in
        Task {
            let alert = NSAlert()
            alert.messageText = count == 1 ? "An easel couldn't be moved to the Trash." : "\(count) easels couldn't be moved to the Trash."
            alert.informativeText = "The profile is deleted, but \(count == 1 ? "its easel is" : "its easels are") still on this Mac."
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Show in Finder")
            if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
        }
    }

    /// replaced by a self-test; shown once the click that asked is over
    static var sayUnmade: () -> Void = {
        Task {
            let alert = NSAlert()
            alert.messageText = "The easel couldn't be made."
            alert.informativeText = "Artemis couldn't write to disk. Check that it has free space."
            alert.runModal()
        }
    }

    /// each easel's own folder in `folder`, unreadable ones too
    static func easels(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    }

    /// the easels in `folder` the add-on can't read, for the Library
    static func unreadable(in folder: URL, beside read: [EaselInfo]) -> [EaselInfo] {
        let known = Set(read.map(\.id))
        return easels(in: folder).filter { !known.contains($0.lastPathComponent) }.compactMap { easel in
            let file = easel.appendingPathComponent("easel.json")
            guard let edited = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
            return EaselInfo(id: easel.lastPathComponent, name: "Unreadable easel", edited: edited)
        }
    }

    /// the easels a tab has once `gone` is deleted, each with the profile of that tab
    static func kept(without gone: Profile) -> [String: Profile] {
        let core = BrowserCore.shared
        let homes = core.profiles.filter { $0.id != gone.id }.map { ($0.essentials, $0) } + core.spaces.map { ($0.tabs, core.profile(of: $0)) }
        return Dictionary(homes.flatMap { tabs, home in ids(on: tabs).map { ($0, home) } }, uniquingKeysWith: { first, _ in first })
    }

    /// a deleted profile's easels go to the Trash with their last edits, less those a tab still has, which go to that
    /// tab's profile; its folder stays only with those refused
    static func discard(of gone: Profile) {
        Addons.easels?.flushAll()
        let folder = Self.folder(of: gone), homes = kept(without: gone)
        for id in easels(in: folder).map(\.lastPathComponent) {
            if let home = homes[id] { move(id, from: folder, to: Self.folder(of: home)) } else { trash(id, in: folder) }
        }
        let left = easels(in: folder).count
        if left > 0 { sayKept(left, folder) } else { try? FileManager.default.removeItem(at: folder) }
    }

    private static func move(_ id: String, from folder: URL, to home: URL) {
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        guard (try? FileManager.default.moveItem(at: folder.appendingPathComponent(id), to: home.appendingPathComponent(id))) != nil else { return }
        // gone from `folder`, so this only drops the add-on's open copy
        Addons.easels?.delete(id, in: folder)
        for tab in Scripting.tabs(incognito: false) where tab.madeWebView != nil && self.id(of: tab.url) == id && canvas(over: tab) != nil {
            tab.webView.reload()
        }
    }

    /// false when the Trash refuses, with the easel still open and on disk; flush the add-on first
    @discardableResult private static func trash(_ id: String, in folder: URL) -> Bool {
        guard (try? moveToTrash(folder.appendingPathComponent(id, isDirectory: true))) != nil else { return false }
        // gone from `folder`, so this only drops the add-on's open copy
        Addons.easels?.delete(id, in: folder)
        return true
    }

    /// moves the easel to the Trash with its last edits and closes its tabs; false, with both kept, when the Trash refuses
    @discardableResult func delete(_ id: String, in folder: URL) -> Bool {
        guard !Self.locked().contains(id) else { return false }
        Addons.easels?.flushAll()
        guard Self.trash(id, in: folder) else { return false }
        for tab in Scripting.tabs(incognito: false) where Self.pages(of: tab).contains(Self.url(id)) {
            tab.manager?.close(tab, files: false)
        }
        return true
    }

    func open(_ url: URL, from canvas: NSView, flags: NSEvent.ModifierFlags) {
        guard ["http", "https"].contains(url.scheme?.lowercased()), let tab = (canvas.superview as? WKWebView)?.navigationDelegate as? BrowserTab
        else { return }
        tab.onOpenLink?(url, LinkClick.route(flags) ?? .peek)
    }

    func isPrivate(_ source: Any?) -> Bool {
        guard let view = source as? NSView else { return false }
        return ((view as? WKWebView)?.navigationDelegate as? BrowserTab)?.isPrivate == true
            || BrowserWindows.shared.manager(for: view.window)?.kind == .incognito
    }

    /// one hidden page at a time, app-wide
    private var queue: Task<EaselSnapshot, Never>?
    /// the hidden page a run of pictures shares; the add-on asks one at a time, so it closes 2 s after the last
    private var page: PageSnapshot?
    private var closing: Task<Void, Never>?
    #if ARTEMIS_LAB
    var hiddenPage: ObjectIdentifier? { page.map { ObjectIdentifier($0) } }
    func adopt(_ hidden: PageSnapshot) { page = hidden }
    #endif

    /// ends the picture under way in a deleted profile
    func closeHiddenPage(in profile: UUID) {
        guard let page, ProfileStore.profileID(of: page.store) == profile else { return }
        page.close()
        self.page = nil
    }

    func snapshot(_ live: EaselLiveSource, at url: URL, for canvas: NSView) async -> EaselSnapshot {
        guard ["http", "https"].contains(url.scheme?.lowercased()), !ProcessInfo.processInfo.isLowPowerModeEnabled,
            canvas.window?.occlusionState.contains(.visible) == true,
            let tab = (canvas.superview as? WKWebView)?.navigationDelegate as? BrowserTab, let manager = tab.manager,
            manager.isShowing(tab), let space = Self.admitted(tab, in: manager), let id = tab.easelID, let owner = Self.owner(of: id, for: tab)
        else { return .waiting }
        let previous = queue
        let task = Task {
            _ = await previous?.value
            closing?.cancel()
            defer {
                closing = Task {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    page?.close()
                    page = nil
                }
            }
            guard Self.admitted(tab, in: manager) === space, manager.isShowing(tab), canvas.window?.occlusionState.contains(.visible) == true
            else { return EaselSnapshot.waiting }
            guard BrowserCore.shared.profile(owner.id) != nil else { return .waiting }
            let store = owner.dataStore
            let shared = page.flatMap { $0.store === store ? $0 : nil } ?? PageSnapshot(store: store)
            if shared !== page {
                page?.close()
                page = shared
            }
            let shot = await shared.picture(live, at: url)
            // the space may have locked while the page loaded
            return Self.admitted(tab, in: manager) === space ? shot : .waiting
        }
        queue = task
        return await task.value
    }

    /// one player per canvas, by the canvas
    private var players: [ObjectIdentifier: EaselPlayer] = [:]
    /// runs only while a player exists
    private var watch: Timer?

    func isVideo(_ url: URL) -> Bool { EaselPlayer.embed(for: url) != nil }

    func play(_ url: URL, in canvas: NSView, frame: CGRect) -> Bool {
        guard let embed = EaselPlayer.embed(for: url), canvas.window?.occlusionState.contains(.visible) == true,
            let tab = (canvas.superview as? WKWebView)?.navigationDelegate as? BrowserTab, Self.id(of: tab.url) != nil,
            let manager = tab.manager, manager.isShowing(tab), let space = Self.admitted(tab, in: manager)
        else { return false }
        stopPlayer(in: canvas)
        let player = EaselPlayer(embed: embed, tab: tab, space: space)
        canvas.addSubview(player, positioned: .below, relativeTo: canvas.subviews.first)
        player.frame = frame
        players[ObjectIdentifier(canvas)] = player
        if watch == nil {
            // a hidden tab's page stays mounted and a relock leaves it in place, so its player is stopped from here
            let watch = Timer(timeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let pages = EaselPages.shared
                    for player in pages.players.values {
                        if let tab = player.tab, let manager = tab.manager, player.window?.occlusionState.contains(.visible) == true,
                            manager.isShowing(tab), Self.admitted(tab, in: manager) === player.space
                        {
                            continue
                        }
                        pages.stop(player)
                    }
                }
            }
            RunLoop.main.add(watch, forMode: .common)
            self.watch = watch
        }
        return true
    }

    /// a relock stops the player over `page` at once
    func locked(_ page: WKWebView) {
        for player in players.values where player.superview?.superview === page { stop(player) }
    }

    func movePlayer(in canvas: NSView, frame: CGRect) { players[ObjectIdentifier(canvas)]?.frame = frame }

    func stopPlayer(in canvas: NSView) {
        if let player = players[ObjectIdentifier(canvas)] { stop(player) }
    }

    func stop(_ player: EaselPlayer) {
        guard let key = players.first(where: { $0.value === player })?.key else { return }
        players[key] = nil
        player.pauseAllMediaPlayback(completionHandler: nil)
        player.stopLoading()
        player.navigationDelegate = nil
        player.uiDelegate = nil
        player.removeFromSuperview()
        if players.isEmpty {
            watch?.invalidate()
            watch = nil
        }
    }

    #if ARTEMIS_LAB
        func player(in canvas: NSView) -> EaselPlayer? { players[ObjectIdentifier(canvas)] }
    #endif

    /// the space `tab`'s live captures and players run for; nil while private or locked
    static func admitted(_ tab: BrowserTab, in manager: TabManager) -> Space? {
        let space = manager.space(of: tab) ?? manager.currentSpace
        guard !tab.isPrivate, let profile = LiveSource.admittedProfile(of: space), profile == tab.profileID else { return nil }
        return space
    }

    func renamed(_ id: String, to name: String) {
        guard let title = try? JSONEncoder().encode(name) else { return }
        for tab in Scripting.tabs(incognito: false) where Self.id(of: tab.url) == id {
            tab.webView.evaluateJavaScript("document.title = \(String(decoding: title, as: UTF8.self))")
        }
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let headers = ["Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'"]
        // only an easel's own tab learns anything of it
        let isPage = task.request.mainDocumentURL == url
        guard isPage else {
            task.didReceive(HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: headers)!)
            task.didReceive(Data())
            return task.didFinish()
        }
        let id = Self.id(of: url) ?? ""
        let owner = (webView.navigationDelegate as? BrowserTab).flatMap { Self.owner(of: id, for: $0) }
        // a damaged easel is listed by its name, but has no canvas
        let folder = owner.map(Self.folder).flatMap { Addons.easels?.canvas(id, in: $0) == nil ? nil : $0 }
        let name = folder.flatMap { Addons.easels?.easels(in: $0).first { $0.id == id }?.name }
        let note =
            name != nil ? "" : Addons.easels == nil ? "Add Easels in Settings to open this easel."
            : owner != nil ? "This easel can't be read. It may be from a newer version of Artemis." : "This easel isn't on this Mac."
        let title = (name ?? "Easel").replacing("&", with: "&amp;").replacing("<", with: "&lt;")
        let html =
            "<!doctype html><meta charset=utf-8><meta name=color-scheme content='light dark'><title>\(title)</title>"
            + "<body style='font:menu;display:grid;place-items:center;height:100vh;margin:0;opacity:.6'>\(note)"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(Data(html.utf8))
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

extension BrowserTab {
    var easelID: String? { EaselPages.id(of: url ?? pinnedURL) }
    /// the symbol a row shows for a tab with no site icon
    var glyph: String { easelID != nil ? "rectangle.3.group" : "globe" }
}

extension TabManager {
    /// a new easel as a pinned tab of the current space; offers the add-on when it isn't added
    func newEasel() {
        guard kind == .main, Addons.ID.offered.contains(.easels) else { return }
        guard Addons.shared.installed.contains(.easels) else { return card = .addon(.easels) }
        guard !asksToUnlock(), let easels = Addons.easels else { return }
        guard let easel = easels.create(in: EaselPages.folder(of: currentProfile)) else { return EaselPages.sayUnmade() }
        togglePin(newTab(url: EaselPages.url(easel.id), opensBar: false))
    }

    /// a web link dropped on an easel's row joins that easel; false for any other row, and for a link from incognito
    func dropLink(_ url: URL, onRowOf tab: BrowserTab?) -> Bool {
        guard kind == .main, !EaselPages.dropsFromIncognito, let tab, let id = tab.easelID, let owner = EaselPages.owner(of: id, for: tab) else { return false }
        return Addons.easels?.addLink(url, to: id, in: EaselPages.folder(of: owner)) ?? false
    }

    /// asks for an Arc easels export, then brings it in; offers the add-on when it isn't added
    func chooseArcEasels() {
        guard Addons.ID.offered.contains(.easels), Addons.shared.arcEaselImport else { return }
        guard Addons.shared.installed.contains(.easels) else { return card = .addon(.easels) }
        let panel = NSOpenPanel()
        panel.message = "Choose the ZIP that Arc's Export All Easels saved, or a folder from it."
        panel.allowedContentTypes = [.zip, .folder]
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await importArcEasels(url) }
    }

    /// brings an Arc export's easels into this profile, then says what came in
    func importArcEasels(_ export: URL) async {
        guard Addons.shared.arcEaselImport, let service = Addons.easels else { return }
        let result = await service.importArc(export, into: EaselPages.folder(of: currentProfile))
        NotificationCenter.default.post(name: EaselPages.imported, object: nil)
        let alert = NSAlert()
        guard let result else {
            alert.messageText = "No Arc easels found."
            alert.informativeText = "Choose the ZIP that Arc's Export All Easels saved."
            alert.runModal()
            return
        }
        let count = result.imported.count
        alert.messageText =
            count == 0 ? (result.already > 0 ? "These easels are already here." : "Nothing came in from Arc.")
            : count == 1 ? "Imported “\(result.imported[0].name)” from Arc." : "Imported \(count) easels from Arc."
        alert.informativeText = EaselPages.summary(of: result)
        alert.runModal()
    }

    /// shows the easel `id`, in its tab when this space has one
    func openEasel(_ id: String) {
        guard !EaselPages.locked().contains(id), !asksToUnlock() else { return }
        let url = EaselPages.url(id)
        if let tab = currentSpace.tabs.first(where: { $0.url == url || $0.pinnedURL == url }) { return focus(tab) }
        newTab(url: url, opensBar: false)
    }
}
