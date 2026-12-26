// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import SwiftUI

/// a site installed as an app: a window of its own over the jar of the space it came from
struct WebApp: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var url: URL
    var spaceID: UUID
    var profileID: UUID
    var icon = Icon.favicon
    /// how the window's frame is painted; `appearance` holds a solid or gradient's colours
    var look = ScoutBarStyle.glass
    var appearance = SpaceAppearance()
    /// the toolbar hides until the pointer reaches the window's top edge
    var collapsed = false
    /// the page card's rim in points; nil follows the browser window's
    var edgeInset: Double?
    var showsNavigation = true
    /// links to other sites stay in the window
    var keepsLinks = false
    var floats = false
    /// the Dock tile shows the count a page puts in its title, like "Inbox (3)"
    var badges = true

    enum Icon: Codable, Equatable {
        case favicon
        /// an emoji or an SF Symbol name
        case glyph(String)
        /// the image picked from disk, kept at `WebApps.pickedImage(of:)`
        case image
    }

    /// the space it was installed from, else another in the same profile
    func space(in spaces: [Space]) -> Space? {
        spaces.first { $0.id == spaceID } ?? spaces.first { $0.profileID == profileID }
    }

    /// `url` is on this app's site: the same registrable domain, or the same host where there is none
    func covers(_ url: URL) -> Bool {
        guard let site = TabManager.baseDomain(of: url), let home = TabManager.baseDomain(of: self.url) else { return true }
        return site == home
    }

    /// `tab` shows, or is asked to sign in to, anything but the app's own origin; a page with no address yet is home
    func isAway(_ tab: BrowserTab?) -> Bool {
        guard let shown = UrlField.shownURL(for: tab) else { return false }
        return SitePermissionStore.originString(shown) != SitePermissionStore.originString(url)
    }

    /// the count in a title like "Inbox (3)" or "(12) Chat"
    static func badge(in title: String) -> String? {
        title.firstMatch(of: /\((\d{1,4}\+?)\)/).map { String($0.1) }
    }
}

extension WebApp {
    /// an app saved before a field existed takes that field's default
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = WebApp(
            name: try c.decode(String.self, forKey: .name), url: try c.decode(URL.self, forKey: .url),
            spaceID: try c.decode(UUID.self, forKey: .spaceID), profileID: try c.decode(UUID.self, forKey: .profileID))
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        self = base
        id = try c.decode(UUID.self, forKey: .id)
        icon = value(.icon, base.icon)
        look = value(.look, base.look)
        appearance = value(.appearance, base.appearance)
        collapsed = value(.collapsed, base.collapsed)
        edgeInset = value(.edgeInset, base.edgeInset)
        showsNavigation = value(.showsNavigation, base.showsNavigation)
        keepsLinks = value(.keepsLinks, base.keepsLinks)
        floats = value(.floats, base.floats)
        badges = value(.badges, base.badges)
    }

    /// everything about the window's look and behaviour back to how an install starts
    mutating func resetLook() {
        let fresh = WebApp(name: name, url: url, spaceID: spaceID, profileID: profileID)
        (look, appearance, collapsed, edgeInset) = (fresh.look, fresh.appearance, fresh.collapsed, fresh.edgeInset)
        (showsNavigation, keepsLinks, floats, badges) = (fresh.showsNavigation, fresh.keepsLinks, fresh.floats, fresh.badges)
    }
}

/// the installed apps, and the launcher each has in Applications
@MainActor
@Observable
final class WebApps {
    static let shared = WebApps()

    private(set) var apps: [WebApp]

    private let fileURL = AppStorageLocation.file("apps.json")
    /// the add-on's plug-in, while it is loaded
    private var launchers: WebAppLaunchers? { AddonPlugins.shared.service(.webApps) }

    /// a test run's launchers stay in its own data folder, out of Spotlight and Launchpad
    private static let launchers: URL =
        AppStorageLocation.isTestRun
        ? AppStorageLocation.file("Apps")
        : FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications/Artemis Apps")

    private init() {
        apps = AppStorageLocation.loadRows([WebApp].self, from: fileURL) ?? []
    }

    func app(_ id: UUID?) -> WebApp? { apps.first { $0.id == id } }

    static func canInstall(_ tab: BrowserTab) -> Bool {
        Addons.shared.installed.contains(.webApps) && !tab.isPrivate && tab.manager?.webAppID == nil && ["https", "http"].contains(tab.url?.scheme)
    }

    func launcher(of app: WebApp) -> URL {
        Self.launchers.appending(path: Self.fileName(app.name) + ".app")
    }

    static func pickedImage(of app: WebApp) -> URL { AppStorageLocation.file("App Icons/\(app.id.uuidString).png") }

    /// asks for a name, then installs the page `tab` shows and opens its window
    func askToInstall(_ tab: BrowserTab) {
        guard Self.canInstall(tab), let url = tab.url, let manager = tab.manager else { return }
        // a Scout page's space is its window's own, so it installs from one in the same profile
        let own = manager.space(of: tab) ?? manager.currentSpace
        guard let space = manager.spaces.first(where: { $0 === own }) ?? manager.spaces.first(where: { $0.profileID == own.profileID })
        else { return }
        let alert = NSAlert()
        alert.messageText = "Install as App"
        alert.informativeText =
            "It opens in a window of its own, signed in as \(space.name). Keep it in the Dock from Applications › Artemis Apps."
        let suggested = tab.displayTitle.isEmpty ? url.host() ?? "" : tab.displayTitle
        let field = NSTextField(string: suggested)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard let window = tab.webView.window else { return }
        alert.beginSheetModal(for: window) { [self] response in
            guard response == .alertFirstButtonReturn else { return }
            let typed = field.stringValue.trimmingCharacters(in: .whitespaces)
            open(install(url, name: typed.isEmpty ? suggested : typed, from: space, icon: tab.favicon))
        }
    }

    /// a name another app holds gets a number
    func install(_ url: URL, name: String, from space: Space, icon: NSImage?) -> WebApp {
        let app = WebApp(name: uniqueName(name), url: url, spaceID: space.id, profileID: space.profileID)
        apps.append(app)
        save()
        writeLauncher(for: app, favicon: icon)
        return app
    }

    #if ARTEMIS_LAB
    /// an app as an older build could have saved it, its name unchecked
    func adopt(_ app: WebApp) { apps.append(app) }
    #endif

    private static func fileName(_ name: String) -> String { name.replacingOccurrences(of: "/", with: "-") }

    /// whether two names give one launcher file on a case-insensitive volume
    private static func sameLauncher(_ a: String, _ b: String) -> Bool {
        fileName(a).caseInsensitiveCompare(fileName(b)) == .orderedSame
    }

    private func uniqueName(_ name: String, except id: UUID? = nil) -> String {
        var unique = name, n = 1
        // one waiting on a rename keeps its old name
        while (apps + launcherBefore.values).contains(where: { Self.sameLauncher($0.name, unique) && $0.id != id }) {
            n += 1
            unique = "\(name) \(n)"
        }
        return unique
    }

    /// saves an edit and carries it to the launcher and the open window
    func update(_ edited: WebApp) {
        guard let index = apps.firstIndex(where: { $0.id == edited.id }) else { return }
        var app = edited
        let name = app.name.trimmingCharacters(in: .whitespaces)
        // a name an older build let share a launcher stays until the user changes it
        app.name = name == apps[index].name ? name : uniqueName(name, except: app.id)
        if app.name.isEmpty { app.name = apps[index].name }
        let old = apps[index]
        guard app != old else { return }
        apps[index] = app
        scheduleSave()
        var recolours = false
        if case .glyph = app.icon { recolours = app.look != old.look || app.appearance != old.appearance }
        if app.name != old.name || app.icon != old.icon || recolours { refreshLauncher(from: old, to: app) }
        if app.badges != old.badges, !app.badges { launchers?.badge(app.id, nil) }
        guard let window = window(of: app) else { return }
        window.level = app.floats ? .floating : .normal
        window.title = app.name
        if app.spaceID != old.spaceID {
            // a page can't move jars, so the window opens again over the new one
            window.close()
            DispatchQueue.main.async { self.open(app) }
        }
    }

    /// the launcher as it stands before edits, or a removal, still on their way to it
    @ObservationIgnored private var launcherBefore: [UUID: WebApp] = [:]
    @ObservationIgnored private var launcherTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    /// once edits settle, so a drag signs one bundle rather than one per frame
    private func refreshLauncher(from old: WebApp, to app: WebApp) {
        let before = launcherBefore[app.id] ?? old
        launcherBefore[app.id] = before
        launcherTasks[app.id]?.cancel()
        launcherTasks[app.id] = Task {
            try? await Task.sleep(for: .milliseconds(400))
            await landing(app.id)
            guard !Task.isCancelled, let app = self.app(app.id) else { return }
            launcherBefore[app.id] = nil
            rewriteLauncher(from: before, to: app)
        }
    }

    private func rewriteLauncher(from old: WebApp, to app: WebApp) {
        guard let launchers else { return }
        let running = launchers.isRunning(app.id)
        let previous = launchers.icon(of: launcher(of: old))
        guard app.name != old.name else {
            writeLauncher(for: app, fallback: previous)
            return launchers.iconChanged(app.id)
        }
        launchers.quit(app.id)
        if !apps.contains(where: { $0.id != app.id && Self.sameLauncher($0.name, old.name) }) {
            try? FileManager.default.removeItem(at: launcher(of: old))
        }
        writeLauncher(for: app, fallback: previous)
        guard running else { return }
        // Launch Services hands an open to a launcher still quitting rather than starting the renamed one
        Task {
            for _ in 0..<50 where launchers.isRunning(app.id) { try? await Task.sleep(for: .milliseconds(40)) }
            if let app = self.app(app.id), window(of: app) != nil { launch(app) }
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { save() }
        }
    }

    /// copies a picked image in as the app's icon
    func setImage(at file: URL, for app: WebApp) {
        guard let tiff = NSImage(contentsOf: file)?.tiffRepresentation,
            let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return }
        let target = Self.pickedImage(of: app)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? png.write(to: target)) != nil else { return }
        var edited = self.app(app.id) ?? app
        if edited.icon == .image { return refreshLauncher(from: edited, to: edited) }
        edited.icon = .image
        update(edited)
    }

    /// takes its launcher and its window with it
    func remove(_ app: WebApp) {
        let app = self.app(app.id) ?? app
        apps.removeAll { $0.id == app.id }
        save()
        try? FileManager.default.removeItem(at: Self.pickedImage(of: app))
        window(of: app)?.performClose(nil)
        launcherTasks.removeValue(forKey: app.id)?.cancel()
        let before = launcherBefore[app.id] ?? app
        launcherBefore[app.id] = before
        let bundle = launcher(of: before)
        quit(app.id) {
            self.launcherBefore[app.id] = nil
            if !self.apps.contains(where: { Self.sameLauncher($0.name, before.name) }) { try? FileManager.default.removeItem(at: bundle) }
        }
    }

    /// when each launcher still to report in was asked to start
    @ObservationIgnored private var launched: [UUID: Date] = [:]

    /// asked to start and not yet heard from or gone: a launcher opens its own bundle here once it is up.
    /// Bounded so one that never starts can't hold a remove or rename for good
    private func isLaunching(_ id: UUID) -> Bool { launched[id].map { -$0.timeIntervalSinceNow < 30 } == true }

    /// returns once a launch in flight has landed. Until then its bundle stays whole and its launcher can't be quit:
    /// LaunchServices alerts when a bundle changes under a launch
    private func landing(_ id: UUID) async {
        while isLaunching(id), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// quits `id`'s launcher, after any launch in flight lands and only if its window is still closed; then `finish`
    private func quit(_ id: UUID, then finish: @escaping () -> Void = {}) {
        guard isLaunching(id) else {
            launchers?.quit(id)
            return finish()
        }
        Task {
            await landing(id)
            if ScoutWindow.window(showing: id) == nil { launchers?.quit(id) }
            finish()
        }
    }

    func window(of app: WebApp) -> NSWindow? { ScoutWindow.window(showing: app.id) }

    /// fronts its window, else opens one; the launcher, once running, holds the Dock tile
    func open(_ app: WebApp) {
        if let window = window(of: app) {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            ScoutWindow.open(app)
            window(of: app)?.level = app.floats ? .floating : .normal
            if launchers?.isRunning(app.id) == false { launch(app) }
        }
    }

    #if ARTEMIS_LAB
    /// how long Launch Services sits on a launch, as on a loaded Mac
    static var launchDelay = Duration.zero
    #endif

    private func launch(_ app: WebApp) {
        launched[app.id] = .now
        let bundle = launcher(of: launcherBefore[app.id] ?? app)
        #if ARTEMIS_LAB
        guard Self.launchDelay == .zero else {
            Task { [delay = Self.launchDelay] in
                try? await Task.sleep(for: delay)
                launchers?.launch(bundle)
            }
            return
        }
        #endif
        launchers?.launch(bundle)
    }

    /// opens the app `url` launches, once the add-on is ready; false when it is no launcher of ours.
    /// A removed app's launcher is claimed and dropped: opened as a file it raises a system alert
    func open(launcher url: URL) -> Bool {
        let info = NSDictionary(contentsOf: url.appending(path: "Contents/Info.plist"))
        let id = (info?["ArtemisAppID"] as? String).flatMap(UUID.init)
        // the launcher we started reporting in, not someone opening the app
        let ours = id.map(isLaunching) == true
        if let id { launched[id] = nil }
        guard url.pathExtension == "app", let app = apps.first(where: { $0.id == id }) else {
            // by path: the two URLs differ in a trailing slash
            return url.deletingLastPathComponent().standardizedFileURL.path == Self.launchers.standardizedFileURL.path
        }
        Task {
            if await Addons.shared.ready(.webApps) {
                if !ours || window(of: app) != nil { open(app) }
                return
            }
            for running in NSRunningApplication.runningApplications(withBundleIdentifier: info?["CFBundleIdentifier"] as? String ?? "") {
                running.forceTerminate()
            }
            guard !ours, let manager = BrowserWindows.shared.mainManagers.first else { return }
            manager.card = .addon(.webApps)
            BrowserWindows.shared.window(of: manager)?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    /// the write finished before it returns, for `applicationWillTerminate`, where a debounced or queued one dies with the process
    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard let data = try? JSONEncoder().encode(apps) else { return }
        AppStorageLocation.writeDurableNow(data, to: fileURL)
    }

    private func save() {
        saveTask?.cancel()
        saveTask = nil
        guard let data = try? JSONEncoder().encode(apps) else { return }
        AppStorageLocation.writeDurable(data, to: fileURL)
    }

    // MARK: - Launcher

    /// once at launch
    func start() {
        // a launcher gone before it reports in ends its launch, a second on so a report-in it sent lands first.
        // One started before the ask, quitting for a rename, doesn't
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { note in
            let gone = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let id = gone?.bundleIdentifier?.split(separator: ".").last.flatMap({ UUID(uuidString: String($0)) }),
                let born = gone?.launchDate
            else { return }
            MainActor.assumeIsolated {
                guard let asked = self.launched[id], born >= asked else { return }
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    if self.launched[id] == asked { self.launched[id] = nil }
                }
            }
        }
        Addons.shared.onChange(.webApps) {
            guard Addons.shared.installed.contains(.webApps) else {
                for app in self.apps { self.window(of: app)?.performClose(nil) }
                return
            }
            self.attach()
        }
        if Addons.shared.installed.contains(.webApps) { attach() }
    }

    /// the plug-in just loaded: it hears launchers quit, and rewrites any an older build wrote
    private func attach() {
        guard let launchers else { return }
        launchers.quitFromDock = { id in
            if let app = self.app(id) { self.window(of: app)?.performClose(nil) }
        }
        for app in apps where !launchers.isCurrent(launcher(of: app)) {
            writeLauncher(for: app, fallback: launchers.icon(of: launcher(of: app)))
        }
        dropStaleLaunchers()
    }

    /// deletes what a rename or removal cut short by quitting left in the launchers folder: a bundle this build wrote
    /// for a known app that is no app's own launcher, while nothing of that app runs, starts or waits on a rename
    func dropStaleLaunchers() {
        guard let launchers else { return }
        let identity = { (url: URL) in (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier }
        var own: [any NSObjectProtocol] = []
        for app in apps where FileManager.default.fileExists(atPath: launcher(of: app).path) {
            guard let mine = identity(launcher(of: app).resolvingSymlinksInPath()) else { return }
            own.append(mine)
        }
        for bundle in (try? FileManager.default.contentsOfDirectory(at: Self.launchers, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
        where bundle.pathExtension == "app" {
            guard (try? bundle.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
                let info = NSDictionary(contentsOf: bundle.appending(path: "Contents/Info.plist")),
                info["ArtemisHost"] as? String == Bundle.main.bundleIdentifier,
                let id = (info["ArtemisAppID"] as? String).flatMap(UUID.init),
                app(id) != nil, launcherBefore[id] == nil, !isLaunching(id), !launchers.isRunning(id),
                let this = identity(bundle), !own.contains(where: { $0.isEqual(this) })
            else { continue }
            try? FileManager.default.removeItem(at: bundle)
        }
    }

    /// the app's window closed: its launcher quits and gives up the Dock tile
    func windowClosed(_ id: UUID) { quit(id) }

    /// the page's title changed: the Dock tile shows the count it carries
    func titleChanged(_ title: String, for app: WebApp) {
        guard app.badges else { return }
        let badge = WebApp.badge(in: title) ?? ""
        guard lastBadge[app.id] != badge else { return }
        lastBadge[app.id] = badge
        launchers?.badge(app.id, badge)
    }

    @ObservationIgnored private var lastBadge: [UUID: String] = [:]

    /// the icon drawn here; the plug-in writes the bundle around it
    private func writeLauncher(for app: WebApp, favicon: NSImage? = nil, fallback: NSImage? = nil) {
        let icon = dockIcon(of: app, favicon: favicon) ?? fallback ?? glyphPlate(String(app.name.prefix(1)).uppercased(), of: app)
        launchers?.write(launcher(of: app), id: app.id, name: app.name, icon: icon)
    }

    // MARK: - Icon

    /// what the Dock shows for `app`: its favicon, glyph or picked image on a plate of the macOS icon grid
    func dockIcon(of app: WebApp, favicon: NSImage? = nil) -> NSImage? {
        switch app.icon {
        case .favicon:
            guard let image = favicon ?? FaviconStore.shared.icon(for: app.url.host()) else { return nil }
            // a favicon's own square background carries on across the plate, or it sits framed in white
            let fill = FaviconStore.edgeColour(image) ?? (FaviconStore.isLight(image) ? NSColor(white: 0.12, alpha: 1) : .white)
            return Self.plate(fill) { image.draw(in: $0.insetBy(dx: 192, dy: 192)) }
        case .image:
            guard let image = NSImage(contentsOf: Self.pickedImage(of: app)) else { return nil }
            return Self.plate(.white) { plate in
                let scale = max(plate.width / image.size.width, plate.height / image.size.height)
                let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: NSRect(x: plate.midX - size.width / 2, y: plate.midY - size.height / 2, width: size.width, height: size.height))
            }
        case .glyph(let glyph):
            return glyphPlate(glyph, of: app)
        }
    }

    /// an emoji, SF Symbol or letter on the plate colour
    private func glyphPlate(_ glyph: String, of app: WebApp) -> NSImage {
        let fill = NSColor(plateColour(of: app))
        let ink: NSColor = fill.isLight ? NSColor(white: 0.1, alpha: 1) : .white
        return Self.plate(fill) { plate in
            if let symbol = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 400, weight: .medium).applying(.init(paletteColors: [ink])))
            {
                let size = symbol.size
                symbol.draw(in: NSRect(x: plate.midX - size.width / 2, y: plate.midY - size.height / 2, width: size.width, height: size.height))
            } else {
                let font = glyph.isEmojiIcon ? NSFont.systemFont(ofSize: 440) : NSFont.systemFont(ofSize: 480, weight: .semibold)
                let text = NSAttributedString(string: glyph, attributes: [.font: font, .foregroundColor: ink])
                let size = text.size()
                text.draw(at: NSPoint(x: plate.midX - size.width / 2, y: plate.midY - size.height / 2))
            }
        }
    }

    /// a glyph sits on the window's colour, or the space's accent under glass
    private func plateColour(of app: WebApp) -> Color {
        switch app.look {
        case .solid, .gradient: return app.appearance.colors.first?.color ?? .accentColor
        default:
            let spaces = BrowserWindows.shared.browserScope?.spaces ?? []
            return app.space(in: spaces)?.appearance.accent ?? .accentColor
        }
    }

    /// 824 of 1024 points with a continuous 215 pt corner, the macOS 27 app icon's shape to the pixel
    static func plate(_ fill: NSColor, _ draw: @escaping (NSRect) -> Void) -> NSImage {
        NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { _ in
            let plate = NSRect(x: 100, y: 100, width: 824, height: 824)
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(Path(roundedRect: plate, cornerRadius: 215, style: .continuous).cgPath)
            context.clip()
            fill.setFill()
            plate.fill()
            draw(plate)
            return true
        }
    }
}

extension NSImage {
    func rendered(pixels: Int) -> CGImage? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}

private extension NSColor {
    var isLight: Bool {
        let c = usingColorSpace(.sRGB) ?? .gray
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent > 0.6
    }
}
