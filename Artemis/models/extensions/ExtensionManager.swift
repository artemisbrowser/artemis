// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import UniformTypeIdentifiers
import WebKit

extension WKWebExtensionContext {
    /// WebKit's MV3 mode cuts every frame's script-src to 'self', so a site framed in the page
    /// loses its CDN; it is dropped only where the manifest's policy, sent with each page of the
    /// package, already keeps the extension's own scripts there
    var pageConfiguration: WKWebViewConfiguration? {
        guard let configuration = webViewConfiguration else { return nil }
        let setMode = Selector(("_setContentSecurityPolicyModeForExtension:"))
        if ExtensionCompat.pagePolicyHoldsScripts(webExtension.manifest), configuration.responds(to: setMode) {
            typealias Setter = @convention(c) (AnyObject, Selector, Int) -> Void
            unsafeBitCast(configuration.method(for: setMode), to: Setter.self)(configuration, setMode, 0)
        }
        return configuration
    }
}

/// a manifest's sandbox pages, which WebKit serves under the extension_pages policy: served here to
/// frames in the extension's own pages, under the sandbox policy and with no extension API
final class SandboxPages: NSObject, WKURLSchemeHandler {
    static let scheme = "artemis-sandbox"
    static let shared = SandboxPages()

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let host = task.request.url?.host()
        guard let url = task.request.url,
            let context = WebExtensionRuntime.controllers.values.lazy
                .compactMap({ $0.extensionContexts.first { $0.baseURL.host() == host } }).first,
            let id = ExtensionManager.shared.installed.first(where: { $0.webExtension === context.webExtension })?.id
        else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        let manifest = context.webExtension.manifest
        let sandbox = manifest["sandbox"] as? [String: Any]
        let pages = Set((sandbox?["pages"] as? [String] ?? []).map { String($0.trimmingPrefix("/")) })
        let dir = ExtensionInstaller.storageRoot.appendingPathComponent(id, isDirectory: true)
        let root = (ExtensionInstaller.manifestRoot(under: dir) ?? dir).standardizedFileURL.resolvingSymlinksInPath()
        let path = String(url.path(percentEncoded: false).trimmingPrefix("/"))
        let file = root.appending(path: path).standardizedFileURL.resolvingSymlinksInPath()
        let main = task.request.mainDocumentURL
        guard !pages.isEmpty, main?.host() == host, main?.scheme == context.baseURL.scheme,
            file.path.hasPrefix(root.path + "/"),
            pages.contains(path) || !["html", "htm"].contains(file.pathExtension.lowercased()),
            let data = try? Data(contentsOf: file)
        else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        let policy = ExtensionCompat.admittingSandboxScheme((manifest["content_security_policy"] as? [String: Any])?["sandbox"] as? String
            ?? sandbox?["content_security_policy"] as? String
            ?? "sandbox allow-scripts allow-forms allow-popups allow-modals; script-src 'self' 'unsafe-inline' 'unsafe-eval'; child-src 'self'")
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": type, "Content-Security-Policy": policy])!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// one `WKWebExtensionController` per profile, made with the profile's first tab; each keeps its
/// own extension storage and answers from its profile's jar. the default profile's runs on
/// `Configuration.default()`, where its extensions' storage lives
enum WebExtensionRuntime {
    private(set) static var controllers: [UUID: WKWebExtensionController] = [:]

    static func controller(for profile: UUID) -> WKWebExtensionController {
        if let existing = controllers[profile] { return existing }
        let configuration: WKWebExtensionController.Configuration =
            profile == Profile.defaultID ? .default() : .init(identifier: profile)
        configuration.defaultWebsiteDataStore = ProfileStore.dataStore(for: profile)
        let webViews = configuration.webViewConfiguration ?? WKWebViewConfiguration()
        #if ARTEMIS_LAB
            ExtensionLab.quiet(webViews.preferences)
        #endif
        FingerprintNoise.hideInstalledFonts(from: webViews.preferences)
        webViews.setURLSchemeHandler(SandboxPages.shared, forURLScheme: SandboxPages.scheme)
        configuration.webViewConfiguration = webViews
        let controller = WKWebExtensionController(configuration: configuration)
        controller.delegate = ExtensionManager.shared
        controllers[profile] = controller
        ExtensionManager.shared.controllerCreated(for: profile)
        return controller
    }

    /// nil is WebKit's default store, the default profile's
    static func profile(of store: WKWebsiteDataStore?) -> UUID {
        store?.identifier ?? Profile.defaultID
    }

    /// Chrome's rule for a web page sending a tab to an extension's page: the extension runs in the tab's
    /// profile (in incognito, only once allowed there) and its manifest lists the page as web accessible,
    /// in manifest v3 to `origin`
    @MainActor
    static func opens(_ page: URL, to origin: URL?, in profile: UUID, isPrivate: Bool) -> Bool {
        guard let context = controllers[profile]?.extensionContext(for: page),
            let ext = ExtensionManager.shared.owner(of: context), !isPrivate || ext.allowsIncognito
        else { return false }
        let path = String(page.path().drop { $0 == "/" })
        let lists = { (resources: Any?) in
            (resources as? [String] ?? []).contains { resource in
                let pattern = resource.drop { $0 == "/" }.split(separator: "*", omittingEmptySubsequences: false)
                    .map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: ".*")
                return path.range(of: "^\(pattern)$", options: .regularExpression) != nil
            }
        }
        let manifest = ext.webExtension.manifest
        if manifest["manifest_version"] as? Int == 2 { return lists(manifest["web_accessible_resources"]) }
        return (manifest["web_accessible_resources"] as? [[String: Any]] ?? []).contains { entry in
            lists(entry["resources"]) && (entry["matches"] as? [String] ?? []).contains {
                (try? WKWebExtension.MatchPattern(string: $0))?.matches(origin) == true
            }
        }
    }

    static func profile(of controller: WKWebExtensionController) -> UUID? {
        controllers.first { $0.value === controller }?.key
    }

    static func remove(_ profile: UUID) -> WKWebExtensionController? {
        controllers.removeValue(forKey: profile)
    }
}

/// errors surfaced from the install pipeline
enum ExtensionError: LocalizedError {
    case alreadyInstalled(String)

    var errorDescription: String? {
        switch self {
        case .alreadyInstalled(let name): "“\(name)” is already installed."
        }
    }
}

/// owns the installed extensions and drives each profile's controller. an extension is granted
/// only what its manifest requested, after the consent UI; the master switch unloads every one
/// without forgetting its state
@Observable
final class ExtensionManager: NSObject, WKWebExtensionControllerDelegate {
    static let shared = ExtensionManager()

    /// the controller of the profile the user is in
    var controller: WKWebExtensionController { WebExtensionRuntime.controller(for: currentProfile) }

    /// the profile of the space the user is in; an incognito window's parent while it has focus
    var currentProfile: UUID {
        let windows = BrowserWindows.shared
        let scope = windows.current?.kind == .incognito ? windows.current : windows.browserScope
        return (scope ?? tabManager)?.currentSpace.profileID ?? Profile.defaultID
    }

    private var allProfiles: Set<UUID> {
        Set((tabManager?.profiles ?? []).map(\.id) + [Profile.defaultID])
    }

    private(set) var installed: [InstalledExtension] = []

    /// master "compatibility mode" switch — when off, every context is unloaded
    /// but each extension's own enabled state is remembered for when it flips on
    var isMasterEnabled: Bool {
        didSet {
            guard oldValue != isMasterEnabled else { return }
            UserDefaults.standard.set(isMasterEnabled, forKey: Self.masterKey)
            applyMasterState()
        }
    }

    /// an extension's request to show its popup; a repeat from the same extension is still a new value
    struct PopupRequest: Equatable {
        let extensionID: String
        let id = UUID()
    }

    /// set when an extension asks to show its popup; the focused window's site-settings button presents it
    var pendingPopup: PopupRequest?

    @ObservationIgnored weak var tabManager: TabManager?
    @ObservationIgnored private var window: ExtensionWindow?
    /// each incognito window, presented to its parent profile's controller as a private one
    @ObservationIgnored private var privateWindows: [ObjectIdentifier: ExtensionWindow] = [:]
    /// the window WebKit last heard had focus: every focus event reaches every extension
    @ObservationIgnored private var focusedWindow: ExtensionWindow?

    private static let recordsKey = "extensionRecordsV1"
    private static let masterKey = "extensionsMasterEnabledV1"

    private override init() {
        isMasterEnabled = UserDefaults.standard.object(forKey: Self.masterKey) as? Bool ?? true
        super.init()
        for scheme in ["chrome-extension", "moz-extension"] {
            WKWebExtension.MatchPattern.registerCustomURLScheme(scheme)
        }
    }

    /// wire the manager to the live tab model and rehydrate persisted
    /// extensions. called once, early, from `TabManager`.
    func attach(tabManager: TabManager) {
        guard self.tabManager == nil else { return }
        self.tabManager = tabManager
        self.window = ExtensionWindow(tabManager: tabManager)
        focusedWindow = window
        installCommandKeyMonitor()
        SharedWebContent.everywhere { StorePageCleaner.install(into: $0) }
        BoostInjection.start()
        // before any tab loads: a VPN extension restores "connected" from its own storage and
        // may never set its proxy again
        ExtensionProxyBridge.shared.restorePersisted()
        Task { @MainActor in await loadPersisted() }
    }

    /// the single browser window exposed to the runtime (nil until attached)
    var browserWindow: (any WKWebExtensionWindow)? { window }

    /// those on in the profile the user is in
    var enabledExtensions: [InstalledExtension] {
        guard isMasterEnabled else { return [] }
        let profile = currentProfile
        return installed.filter { $0.profiles.contains(profile) }
    }

    /// pinned + enabled extensions, shown directly in the url bar
    var pinnedExtensions: [InstalledExtension] {
        enabledExtensions.filter(\.isPinned)
    }

    /// what a window offers: an incognito one, only the extensions allowed there
    func enabledExtensions(in window: TabManager) -> [InstalledExtension] {
        window.kind == .incognito ? enabledExtensions.filter(\.allowsIncognito) : enabledExtensions
    }

    @MainActor
    func setAllowsIncognito(_ ext: InstalledExtension, _ allowed: Bool) {
        ext.allowsIncognito = allowed && !ext.refusesIncognito
        for (profile, context) in ext.contexts {
            gatePageNamespace(in: profile)
            UserScriptWorld.sync(context, in: profile)
        }
        persist()
    }

    // MARK: - Install

    /// sideload a folder, .zip, .xpi, .crx or Safari extension's app, added switched off: the
    /// caller's consent sheet enables it
    @MainActor
    func installFromDisk(_ url: URL) async throws -> InstalledExtension {
        try await register(id: ExtensionInstaller.install(from: url), source: .disk)
    }

    /// install from a Chrome Web Store or Firefox Add-ons page, added switched off like a sideload
    @MainActor
    func installFromStore(pageURL: URL) async throws -> InstalledExtension {
        let (tempFile, source) = try await ExtensionStores.download(from: pageURL)
        defer { try? FileManager.default.removeItem(at: tempFile) }
        return try await register(id: ExtensionInstaller.install(from: tempFile, fromStore: true), source: source)
    }

    /// add freshly stored resources as an extension in no profile; a failure removes them
    @MainActor
    private func register(id: String, source: ExtensionSource) async throws -> InstalledExtension {
        do {
            guard let resourceURL = await ExtensionCompat.prepare(storedID: id) else {
                throw ExtensionInstaller.InstallError.holdsLink
            }
            let ext = try await WKWebExtension(resourceBaseURL: resourceURL)

            // a second copy is matched by name, the one id shared by every store and disk
            let name = ext.displayName ?? ext.displayShortName ?? ""
            if let existing = installed.first(where: {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
            }) {
                throw ExtensionError.alreadyInstalled(existing.name)
            }

            let installedExt = InstalledExtension(
                id: id, source: source, webExtension: ext, profiles: [], isPinned: false)
            // the install sheet lists its content scripts' sites
            installedExt.scriptSitesAllowed = true
            installed.append(installedExt)
            persist()
            return installedExt
        } catch {
            ExtensionInstaller.removeStorage(forID: id)
            if !(error is ExtensionError) {
                Diagnostics.record(area: "extensions", message: "install failed: \(error.localizedDescription)")
            }
            throw error
        }
    }

    /// grants exactly what the user agreed to, nothing broader, and never a file page
    @MainActor
    private func grantRequestedAccess(for ext: InstalledExtension, in profile: UUID) {
        let context = ext.context(in: profile)
        let status = WKWebExtensionContext.PermissionStatus.grantedExplicitly
        for permission in ext.webExtension.requestedPermissions {
            context.setPermissionStatus(status, for: permission)
        }
        for pattern in ext.consentedMatchPatterns {
            context.setPermissionStatus(status, for: pattern)
        }
        for name in ext.extraPermissions { context.setPermissionStatus(status, for: .init(rawValue: name)) }
        // after the grants, so a manifest naming file pages exactly can't re-grant them
        if let files = try? WKWebExtension.MatchPattern(string: "file:///*") {
            context.setPermissionStatus(.deniedExplicitly, for: files)
        }
        askAboutScriptSites(ext)
    }

    @ObservationIgnored private var askingAboutScriptSites: Set<String> = []

    /// an extension installed before the install sheet listed its content scripts' sites is asked
    /// about them once, for every profile; until then their pages are refused without a prompt
    @MainActor
    func askAboutScriptSites(_ ext: InstalledExtension) {
        let unlisted = ext.scriptMatchPatterns.subtracting(ext.webExtension.requestedPermissionMatchPatterns)
        guard ext.scriptSitesAllowed == nil, !unlisted.isEmpty, askingAboutScriptSites.insert(ext.id).inserted
        else { return }
        Task {
            let answer = await askToEscalate(ext, items: unlisted.map(\.string).sorted(), kind: .sites)
            askingAboutScriptSites.remove(ext.id)
            guard let answer, let current = installed.first(where: { $0.id == ext.id }) else { return }
            current.scriptSitesAllowed = answer == .allow
            persist()
            for profile in current.contexts.keys { grantRequestedAccess(for: current, in: profile) }
        }
    }

    // MARK: - Lifecycle

    /// load an extension in a profile that has a controller. the profile's open tabs are announced
    /// first: restored ones never pass through tabDidOpen, WebKit can't name an unannounced tab as
    /// a sender, and announced after the load they would arrive as tabs.onCreated
    @MainActor
    private func load(_ ext: InstalledExtension, in profile: UUID) {
        guard isMasterEnabled, hasRehydrated, let controller = WebExtensionRuntime.controllers[profile]
        else { return }
        grantRequestedAccess(for: ext, in: profile)
        let context = ext.context(in: profile)
        guard !context.isLoaded else { return }
        prepareStorage(for: ext, in: profile, context: context)
        for tab in openTabs(in: profile) { context.didOpenTab(tab) }
        try? controller.load(context)
        gatePageNamespace(in: profile)
        UserScriptWorld.sync(context, in: profile)
    }

    /// while the profile runs an extension, its pages keep `browser` only where one is externally connectable
    @MainActor
    private func gatePageNamespace(in profile: UUID) {
        let running = installed.filter { $0.contexts[profile]?.isLoaded == true }
        for isPrivate in [false, true] {
            let patterns = running.filter { !isPrivate || $0.allowsIncognito }.flatMap {
                ($0.webExtension.manifest["externally_connectable"] as? [String: Any])?["matches"] as? [String] ?? []
            }
            PageNamespaceGate.apply(
                running.isEmpty ? nil : patterns,
                to: SharedWebContent.userContentController(for: profile, isPrivate: isPrivate))
        }
    }

    /// a legacy install's first instance in another profile is seeded from the
    /// default profile's storage (storage.local, and WebKit's state, so it isn't
    /// taken for a new install); any other first instance is a real install
    @MainActor
    private func prepareStorage(for ext: InstalledExtension, in profile: UUID, context: WKWebExtensionContext) {
        let target = storageFolder(of: ext, in: profile)
        guard !FileManager.default.fileExists(atPath: target.path) else { return }
        let source = storageFolder(of: ext, in: Profile.defaultID)
        if ext.seedsFromDefault, profile != Profile.defaultID,
            FileManager.default.fileExists(atPath: source.path)
        {
            try? FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: source, to: target)
        } else {
            installedThisSession.insert(ExtensionAPIBridge.key(of: context, in: profile))
        }
    }

    /// WebKit's storage and registered scripts for one extension in one profile, whether or not
    /// that profile has a controller. WebKit nests its data under the bundle ID unless it runs in
    /// a container
    private func storageFolder(of ext: InstalledExtension, in profile: UUID) -> URL {
        let webKit = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WebKit", isDirectory: true)
        return (AppStorageLocation.isContainerised
            ? webKit : webKit.appendingPathComponent(Bundle.main.bundleIdentifier ?? "", isDirectory: true))
            .appendingPathComponent("WebExtensions", isDirectory: true)
            .appendingPathComponent(
                profile == Profile.defaultID ? "Default" : profile.uuidString.uppercased(), isDirectory: true)
            .appendingPathComponent(ext.id, isDirectory: true)
    }

    /// a context unloaded mid rule update has the write land after its next load, which then drops rules
    @MainActor
    private func unloadWhenWritten(_ ext: InstalledExtension, in profile: UUID) {
        guard let context = ext.contexts[profile], context.isLoaded, ExtensionAPIBridge.shared.writesRules(context)
        else { return unload(ext, in: profile) }
        Task {
            await ExtensionAPIBridge.shared.rulesWritten(context)
            if !ext.profiles.contains(profile) { unload(ext, in: profile) }
        }
    }

    @MainActor
    private func unload(_ ext: InstalledExtension, in profile: UUID) {
        guard let context = ext.contexts[profile], context.isLoaded,
            let controller = WebExtensionRuntime.controllers[profile]
        else { return }
        // keyed by the controller, which an unloaded context no longer has
        ExtensionAPIBridge.shared.tearDown(context)
        try? controller.unload(context)
        gatePageNamespace(in: profile)
    }

    /// every window's tabs live in the shared core, so one manager lists them all
    @MainActor
    private func openTabs(in profile: UUID) -> [BrowserTab] {
        (tabManager?.allTabs ?? []).filter { !$0.isPrivate && $0.profileID == profile }
    }

    /// a deleted profile takes its extensions' state with it. its controller holds the
    /// profile's data store, which can't be removed from disk while anything uses it
    @MainActor
    func profileDeleted(_ profile: UUID) {
        guard profile != Profile.defaultID else { return }
        for ext in installed {
            unload(ext, in: profile)
            ext.forget(profile)
        }
        if let controller = WebExtensionRuntime.remove(profile),
            let storage = controller.configuration.spiValue(forKey: "_storageDirectoryPath") as? String,
            storage.contains(profile.uuidString)
        {
            try? FileManager.default.removeItem(atPath: storage)
        }
        SharedWebContent.remove(profile)
        ExtensionProxyBridge.shared.forget(profile)
        persist()
    }

    /// a profile's first tab made its controller: its extensions start there, and a proxy restored
    /// for it whose extension didn't start is no one's
    @MainActor
    fileprivate func controllerCreated(for profile: UUID) {
        guard hasRehydrated else { return }
        for ext in installed where ext.profiles.contains(profile) { load(ext, in: profile) }
        gatePageNamespace(in: profile)
        ExtensionProxyBridge.shared.releaseUnless(in: profile) { owner in
            installed.contains { $0.id == owner && $0.contexts[profile]?.isLoaded == true }
        }
    }

    /// the extension a context belongs to, whichever profile it runs in
    func owner(of context: WKWebExtensionContext) -> InstalledExtension? {
        installed.first { $0.contexts.values.contains { $0 === context } }
    }

    /// on or off in one profile
    @MainActor
    func setEnabled(_ ext: InstalledExtension, _ enabled: Bool, in profile: UUID) {
        guard ext.profiles.contains(profile) != enabled else { return }
        if enabled {
            ext.profiles.insert(profile)
            load(ext, in: profile)
        } else {
            ext.profiles.remove(profile)
            unloadWhenWritten(ext, in: profile)
        }
        persist()
    }

    /// on in every profile, or off in all of them
    @MainActor
    func setEnabled(_ ext: InstalledExtension, _ enabled: Bool) {
        let profiles = enabled ? allProfiles : []
        guard ext.profiles != profiles else { return }
        let off = ext.profiles.subtracting(profiles)
        ext.profiles = profiles
        for profile in off { unloadWhenWritten(ext, in: profile) }
        for profile in profiles { load(ext, in: profile) }
        persist()
    }

    @MainActor
    func togglePin(_ ext: InstalledExtension) {
        ext.isPinned.toggle()
        persist()
    }

    @MainActor
    func remove(_ ext: InstalledExtension) {
        for profile in ext.contexts.keys { unload(ext, in: profile) }
        installed.removeAll { $0.id == ext.id }
        ExtensionInstaller.removeStorage(forID: ext.id)
        // Chrome's uninstall drops every profile's data, run this session or not
        for profile in allProfiles { try? FileManager.default.removeItem(at: storageFolder(of: ext, in: profile)) }
        ExtensionAPIBridge.shared.forgetPanelSettings(of: ext.id)
        ExtensionAPIBridge.shared.forgetContentSettings(of: ext.id)
        persist()
    }

    /// manifest permissions whose `chrome.*` namespace WebKit leaves undefined
    /// (probed on the shipping runtime), plus the ones it accepts and ignores:
    /// `webRequestBlocking`, `webRequestAuthProvider`, `clipboardRead`, `favicon`
    static let unsupportedAPIs: Set<String> = [
        "bookmarks", "browsingData", "clipboardRead", "contentSettings", "debugger",
        "declarativeContent", "desktopCapture", "downloads", "favicon", "fontSettings", "gcm",
        "history", "identity", "idle", "management", "notifications", "offscreen",
        "pageCapture", "power", "printerProvider", "privacy", "proxy", "readingList", "search", "sessions",
        "sidePanel", "system", "tabCapture", "tabGroups", "topSites", "tts", "ttsEngine",
        "userScripts", "vpnProvider", "webRequestAuthProvider", "webRequestBlocking",
    ]

    /// declared permissions, optional ones included, that WebKit can't provide: those the shim fills
    /// and those still missing. read from the manifest, which keeps the keys `requestedPermissions`
    /// drops; `system.display` and kin count as `system`
    static func permissionCoverage(of manifest: [String: Any]) -> (bridged: [String], missing: [String]) {
        let declared = Set(
            ["permissions", "optional_permissions"]
                .flatMap { (manifest[$0] as? [Any]) ?? [] }
                .compactMap { ($0 as? String)?.split(separator: ".").first.map(String.init) })
        let gaps = declared.intersection(unsupportedAPIs)
        // the shim answers onAuthRequired with a proxy's own login, so only a proxy's counts
        let shimmed = ExtensionCompat.shimmedPermissions
            .union(declared.contains("proxy") ? ["webRequestAuthProvider"] : [])
        let bridged = manifest[ExtensionCompat.markerKey] is NSNumber ? gaps.intersection(shimmed) : []
        return (bridged.sorted(), gaps.subtracting(bridged).sorted())
    }

    /// true when this extension's package carries the Artemis compat shim
    func isCompatBridged(_ ext: InstalledExtension) -> Bool {
        ext.webExtension.manifest[ExtensionCompat.markerKey] is NSNumber
    }

    /// the page extensions act on; never an incognito one, which they can't see
    @MainActor
    var currentTab: BrowserTab? {
        actionTab.flatMap { $0.isPrivate ? nil : $0 }
    }

    /// the page an extension's button acts on, never a locked space's: incognito ones offer
    /// only extensions allowed there
    @MainActor
    var actionTab: BrowserTab? { (BrowserWindows.shared.current ?? tabManager)?.unlockedContentTab }

    /// the action (icon, badge, popup) for an extension in the current tab; a view reading it
    /// redraws on the extension's `actionRevision`
    @MainActor
    func action(for ext: InstalledExtension) -> WKWebExtension.Action? {
        _ = ext.actionRevision
        return ext.context.action(for: actionTab)
    }

    /// click handler shared by the pinned bar and the dropdown grid: run the
    /// action, which either toggles state or asks us to present a popup
    @MainActor
    func performAction(for ext: InstalledExtension) {
        let presentsPopup = action(for: ext)?.presentsPopup ?? false
        guard !ExtensionAPIBridge.shared.handleActionClick(for: ext.context, presentsPopup: presentsPopup)
        else { return }
        ext.context.performAction(for: actionTab)
    }

    @MainActor
    func openOptionsPage(for ext: InstalledExtension) {
        guard let url = ext.context.optionsPageURL else { return }
        openTab(url, for: ext.context)
    }

    /// `chrome_url_overrides.newtab` of an extension on in `manager`'s space, the latest installed
    /// winning; none in incognito, whose store an extension's own page can't use
    @MainActor
    func newTabPage(for manager: TabManager) -> (url: URL, configuration: WKWebViewConfiguration)? {
        let space = manager.currentSpace
        guard isMasterEnabled, manager.dataStore(for: space).isPersistent else { return nil }
        for ext in installed.reversed() where ext.profiles.contains(space.profileID) {
            guard let context = ext.contexts[space.profileID], context.isLoaded,
                let url = context.overrideNewTabPageURL, let configuration = context.pageConfiguration
            else { continue }
            return (url, configuration)
        }
        return nil
    }

    /// open a store landing page in a new tab so the user can browse for
    /// extensions (the in-page banner then offers one-click install)
    @MainActor
    func openStorePage(_ url: URL) {
        openTab(url, for: nil)
    }

    /// a tab in the front browser window, in `context`'s profile: that window's space when it is
    /// the profile's, else the profile's first, selected only on screen. an extension's own page
    /// needs the loaded context's configuration, or WebKit refuses it (-1008)
    @MainActor
    @discardableResult
    private func openTab(_ url: URL?, for context: WKWebExtensionContext?, select: Bool = true) -> BrowserTab? {
        guard let manager = BrowserWindows.shared.browserOrSeed ?? tabManager
        else { return nil }
        let profile = context?.webExtensionController.flatMap(WebExtensionRuntime.profile(of:))
        let home = profile.flatMap { id in
            manager.currentSpace.profileID == id ? nil : manager.spaces.first { $0.profileID == id }
        } ?? manager.currentSpace
        let ownPage = url != nil && url?.scheme == context?.baseURL.scheme
        let configuration = ownPage ? context?.pageConfiguration : nil
        if ownPage, configuration == nil { return nil }
        return manager.newTab(
            url: url, configuration: configuration, select: select && home === manager.currentSpace, in: home)
    }

    // MARK: - Extension keyboard commands

    /// routes key events to `chrome.commands`. `performCommand(for:)` claims only an exact match for
    /// a declared command, and a declared command wins over an app shortcut, as in Chrome
    @ObservationIgnored private var commandMonitor: Any?

    /// WebKit reports "install" for any extension that loads more than five seconds
    /// after its controller exists; only these instances (`key(of:)`) are new
    @ObservationIgnored private(set) var installedThisSession: Set<String> = []

    private func installCommandKeyMonitor() {
        guard commandMonitor == nil else { return }
        commandMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isMasterEnabled, Shortcuts.shared.recording == nil, let window = BrowserWindows.shared.current ?? self.tabManager,
                event.modifierFlags.intersection([.command, .control, .option]) != []
            else { return event }
            let profile = self.currentProfile
            for ext in self.enabledExtensions(in: window) {
                guard let context = ext.contexts[profile], context.isLoaded else { continue }
                if context.performCommand(for: event) { return nil }
            }
            return event
        }
    }

    // MARK: - Tab lifecycle bridge

    /// the controller of the tab's profile (an incognito tab's parent); nil until that profile has one
    private func controller(of tab: BrowserTab) -> WKWebExtensionController? {
        WebExtensionRuntime.controllers[ProfileStore.proxyProfile(of: tab.dataStore)]
    }

    /// an incognito window's face to the runtime
    @MainActor
    func privateWindow(of manager: TabManager) -> ExtensionWindow? {
        privateWindows[ObjectIdentifier(manager)]
    }

    @MainActor
    func openPrivateWindow(of manager: TabManager) {
        // a manager that went without closing its window frees its identifier for another
        for (key, stale) in privateWindows where stale.tabManager == nil {
            privateWindows[key] = nil
            stale.controller?.didCloseWindow(stale)
        }
        guard privateWindows[ObjectIdentifier(manager)] == nil else { return }
        let window = ExtensionWindow(tabManager: manager, privateTo: manager.currentSpace.profileID)
        privateWindows[ObjectIdentifier(manager)] = window
        window.controller?.didOpenWindow(window)
        focusedWindow = window
    }

    /// WebKit's idea of the focused window feeds `currentWindow` and `windows.getLastFocused`
    @MainActor
    func windowDidFocus(_ manager: TabManager) {
        let focused = privateWindows[ObjectIdentifier(manager)] ?? (manager.kind == .incognito ? nil : window)
        guard let focused, focused !== focusedWindow else { return }
        focusedWindow = focused
        if let controller = focused.controller {
            controller.didFocusWindow(focused)
        } else {
            for controller in WebExtensionRuntime.controllers.values { controller.didFocusWindow(focused) }
        }
    }

    @MainActor
    func windowDidClose(_ manager: TabManager) {
        guard let window = privateWindows.removeValue(forKey: ObjectIdentifier(manager)) else { return }
        if focusedWindow === window { focusedWindow = nil }
        window.controller?.didCloseWindow(window)
    }

    /// a page an open incognito window has been to; it never reaches history through an extension
    @MainActor
    func isVisitedPrivately(_ url: URL) -> Bool {
        (tabManager?.allTabs ?? []).contains { tab in
            guard tab.isPrivate, let list = tab.madeWebView?.backForwardList else { return false }
            return (tab.url == url
                || ([list.currentItem].compactMap { $0 } + list.backList + list.forwardList).contains { $0.url == url })
        }
    }

    func tabDidOpen(_ tab: BrowserTab) {
        if tab.isPrivate, let manager = tab.manager { openPrivateWindow(of: manager) }
        controller(of: tab)?.didOpenTab(tab)
    }

    func tabDidClose(_ tab: BrowserTab, windowIsClosing: Bool = false) {
        controller(of: tab)?.didCloseTab(tab, windowIsClosing: windowIsClosing)
    }

    /// a previous tab of another profile is that profile's business, not this one's
    func tabDidActivate(_ tab: BrowserTab, previous: BrowserTab?) {
        guard let controller = controller(of: tab) else { return }
        let previous = previous.flatMap { controller === self.controller(of: $0) ? $0 : nil }
        controller.didActivateTab(tab, previousActiveTab: previous)
    }

    /// WebKit never derives this from navigation: `chrome.tabs.onUpdated` fires only when told
    func tabDidChange(_ properties: WKWebExtension.TabChangedProperties, for tab: BrowserTab) {
        controller(of: tab)?.didChangeTabProperties(properties, for: tab)
    }

    /// a proxy change reaches only new connections: the profile's live pages reload, its
    /// incognito ones included
    @MainActor
    func reloadLiveTabs(proxyProfile profile: UUID) -> Int {
        guard let manager = tabManager else { return 0 }
        var reloaded = 0
        for tab in manager.allTabs where ProfileStore.proxyProfile(of: tab.dataStore) == profile && !tab.isHibernated && tab.url != nil {
            tab.webView.reload()
            reloaded += 1
        }
        return reloaded
    }

    // MARK: - Master switch

    @MainActor
    private func applyMasterState() {
        for ext in installed {
            for profile in ext.profiles {
                if isMasterEnabled { load(ext, in: profile) } else { unload(ext, in: profile) }
            }
        }
    }

    // MARK: - Persistence

    private func persist() {
        let records = installed.map {
            ExtensionRecord(
                id: $0.id, source: $0.source, isEnabled: $0.isEnabled, isPinned: $0.isPinned,
                profiles: Array($0.profiles), allowsIncognito: $0.allowsIncognito,
                scriptSitesAllowed: $0.scriptSitesAllowed, extraPermissions: $0.extraPermissions,
                extraSites: $0.extraSites, refusesMoreSites: $0.refusesMoreSites)
        } + unrestored
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.recordsKey)
        }
    }

    @MainActor
    private func loadPersisted() async {
        defer {
            hasRehydrated = true
            for profile in WebExtensionRuntime.controllers.keys { controllerCreated(for: profile) }
            startStoreWork()
        }
        guard let data = UserDefaults.standard.data(forKey: Self.recordsKey),
            let records = try? JSONDecoder().decode([ExtensionRecord].self, from: data)
        else { return }

        unrestored = records
        for record in records {
            ExtensionInstaller.promoteStaged(for: record.id)
            guard let resourceURL = await ExtensionCompat.prepare(storedID: record.id) else {
                // a package still on disk was refused: its record stays, as for one that fails to load
                if FileManager.default.fileExists(
                    atPath: ExtensionInstaller.storageRoot.appendingPathComponent(record.id).path)
                {
                    Diagnostics.record(
                        area: "extensions", message: "a stored extension holds a symbolic link or can't be unpacked, and wasn't loaded")
                } else {
                    debugLog("extension \(record.id): resources missing, skipping")
                    unrestored.removeAll { $0.id == record.id }
                }
                continue
            }
            do {
                let ext = try await WKWebExtension(resourceBaseURL: resourceURL)
                let profiles = record.profiles.map(Set.init) ?? (record.isEnabled ? allProfiles : [])
                let installedExt = InstalledExtension(
                    id: record.id, source: record.source, webExtension: ext,
                    profiles: profiles, isPinned: record.isPinned)
                installedExt.seedsFromDefault = record.profiles == nil
                installedExt.allowsIncognito = record.allowsIncognito ?? false
                installedExt.scriptSitesAllowed = record.scriptSitesAllowed
                installedExt.extraPermissions = record.extraPermissions ?? []
                installedExt.extraSites = record.extraSites ?? []
                installedExt.refusesMoreSites = record.refusesMoreSites ?? false
                installed.append(installedExt)
                unrestored.removeAll { $0.id == record.id }
            } catch {
                debugLog("extension \(record.id): failed to load — \(error.localizedDescription)")
                Diagnostics.record(
                    area: "extensions", message: "a stored extension failed to load: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Updates

    enum UpdateOutcome: Equatable {
        case current, updated, deferred
        case refused(String)
    }

    static let blockerID = "ddkjiahejlhfcafbddmgiahcphecmpfh"
    private static let blockerProfilesKey = "blockerProfilesV1"

    /// full blockers that would filter twice beside it: uBlock Origin, AdGuard, Adblock Plus, AdBlock, Ghostery
    private static let otherBlockerIDs: Set<String> = [
        "uBlock0@raymondhill.net", "cjpalhdlnbpafiamejdnhcphjbkeiagm", "adguardadblocker@adguard.com",
        "bgnkhhnnamicmpeenaelnjfhikgbkllg", "{d10d0bf8-f5b5-c8b4-a8b2-2b9879e08c5d}", "cfhdojbkjhnklbpkdaibdccddilifddb",
        "jid1-NIfFY2CA8fy1tg@jetpack", "gighmmpiobklfepjocnamgkkbiglidom", "firefox@ghostery.com",
        "mlomiejdfkolichcflejclcbmpeaniij",
    ]

    /// uBlock Origin Lite from the Chrome Web Store, switched on once in each profile; a failed download
    /// retries next launch. once on anywhere, its absence is the user's removal and it never returns.
    /// a profile is passed over while another full blocker is installed
    @MainActor
    func preinstallBlocker() async {
        let defaults = UserDefaults.standard
        let done = Set((defaults.stringArray(forKey: Self.blockerProfilesKey) ?? []).compactMap(UUID.init(uuidString:)))
        let pending = allProfiles.subtracting(done)
        let own = installed.first { $0.id == Self.blockerID || $0.name == "uBlock Origin Lite" }
        guard !pending.isEmpty, own != nil || done.isEmpty else { return }
        let other = installed.contains { ext in
            ["uBlock Origin", "AdGuard", "Adblock Plus", "AdBlock", "Ghostery"].contains { ext.name.hasPrefix($0) && ext !== own }
                || Self.otherBlockerIDs.contains(ExtensionStores.geckoID(of: ext.webExtension.manifest) ?? ext.id)
        }
        var blocker = own
        if blocker == nil, !other {
            blocker = try? await installFromStore(
                pageURL: URL(string: "https://chromewebstore.google.com/detail/\(Self.blockerID)")!)
        }
        guard blocker != nil || other else { return }
        // a copy the user installed before keeps the profiles they gave it
        if let blocker, !other, own == nil || !done.isEmpty {
            for profile in pending { setEnabled(blocker, true, in: profile) }
        }
        defaults.set(done.union(pending).map(\.uuidString), forKey: Self.blockerProfilesKey)
    }

    /// the extensions whose popup is on screen
    @ObservationIgnored var shownPopups: Set<String> = []

    /// uBlock Origin Lite is installed, then store installs are checked at launch and daily; an update
    /// held back while in use is retried hourly
    @MainActor
    private func startStoreWork() {
        #if ARTEMIS_LAB
            guard !(SelfTest.isRequested || ExtensionLab.isRequested || Bench.isRequested) else { return }
        #endif
        Task(priority: .background) { @MainActor in
            await preinstallBlocker()
            var checked = Date.distantPast
            while true {
                let due = Date.now.timeIntervalSince(checked) >= 86_400
                if due { checked = .now }
                for ext in installed where (due && ext.source != .disk) || ExtensionInstaller.hasStaged(for: ext.id) {
                    _ = await update(ext)
                }
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    /// fetch and stage the store's newer release, then swap it in unless the extension is in use.
    /// `feed` stands in for the Chrome Web Store's update service
    @MainActor
    func update(_ ext: InstalledExtension, feed: URL? = nil) async -> UpdateOutcome {
        if !ExtensionInstaller.hasStaged(for: ext.id) {
            var stored: String?
            do {
                guard let release = try await ExtensionStores.newerRelease(of: ext, feed: feed) else { return .current }
                let file = try await ExtensionStores.download(release)
                defer { try? FileManager.default.removeItem(at: file) }
                let id = try await ExtensionInstaller.install(from: file, fromStore: true)
                stored = id
                guard let root = await ExtensionCompat.prepare(storedID: id) else {
                    throw ExtensionInstaller.InstallError.holdsLink
                }
                if let why = refusal(of: try await WKWebExtension(resourceBaseURL: root), storedAs: id, replacing: ext) {
                    ExtensionInstaller.removeStorage(forID: id)
                    return .refused(why)
                }
                try ExtensionInstaller.stage(id, for: ext.id)
            } catch {
                if let stored { ExtensionInstaller.removeStorage(forID: stored) }
                if !(error is URLError) {
                    Diagnostics.record(area: "extensions", message: "an extension update failed: \(error.localizedDescription)")
                }
                return .refused(error.localizedDescription)
            }
        }
        guard !isInUse(ext) else { return .deferred }
        for profile in ext.contexts.keys { unload(ext, in: profile) }
        guard ExtensionInstaller.promoteStaged(for: ext.id),
            let root = await ExtensionCompat.prepare(storedID: ext.id),
            let webExtension = try? await WKWebExtension(resourceBaseURL: root),
            let index = installed.firstIndex(where: { $0 === ext })
        else {
            if installed.contains(where: { $0 === ext }) { for profile in ext.profiles { load(ext, in: profile) } }
            return .refused("the update couldn't replace the installed package")
        }
        let next = InstalledExtension(
            id: ext.id, source: ext.source, webExtension: webExtension, profiles: ext.profiles, isPinned: ext.isPinned)
        next.allowsIncognito = ext.allowsIncognito
        next.seedsFromDefault = ext.seedsFromDefault
        next.scriptSitesAllowed = ext.scriptSitesAllowed
        next.extraPermissions = ext.extraPermissions
        next.extraSites = ext.extraSites
        next.refusesMoreSites = ext.refusesMoreSites
        installed[index] = next
        for profile in next.profiles { load(next, in: profile) }
        return .updated
    }

    /// why a downloaded package may not replace `ext`: removed meanwhile, another publisher's, not newer,
    /// or asking for more
    private func refusal(of package: WKWebExtension, storedAs id: String, replacing ext: InstalledExtension) -> String? {
        guard installed.contains(where: { $0 === ext }) else { return "the extension was removed" }
        let origin = ExtensionInstaller.packageOrigin(forStoredID: id)
        guard origin != nil, origin == ExtensionInstaller.packageOrigin(forStoredID: ext.id),
            ExtensionStores.geckoID(of: package.manifest) == ExtensionStores.geckoID(of: ext.webExtension.manifest)
        else { return "the update isn't signed as the installed extension" }
        guard (package.version ?? "").compare(ext.version ?? "", options: .numeric) == .orderedDescending else {
            return "the update isn't newer"
        }
        let asks = InstalledExtension(id: id, source: ext.source, webExtension: package, profiles: [], isPinned: false)
        guard Set(asks.consentLines).isSubset(of: ext.consentLines) else { return "the update asks for more access" }
        return nil
    }

    /// its popup is open or a tab shows one of its pages
    @MainActor
    private func isInUse(_ ext: InstalledExtension) -> Bool {
        shownPopups.contains(ext.id) || (tabManager?.allTabs ?? []).contains { tab in
            ext.contexts.values.contains { tab.url?.scheme == $0.baseURL.scheme && tab.url?.host == $0.baseURL.host }
        }
    }

    /// contexts wait for the stored extensions to be rebuilt, so a profile whose
    /// first tab came earlier loads them then
    @ObservationIgnored private(set) var hasRehydrated = false
    /// stored records not rebuilt, still on the way or failing to load: `persist()` keeps them
    @ObservationIgnored private var unrestored: [ExtensionRecord] = []

    // MARK: - WKWebExtensionControllerDelegate

    /// native messaging: the compat shim's bridge and the Safari endpoint Bitwarden's extension
    /// expects. any other host is missing, as Chrome reports it
    func webExtensionController(
        _ controller: WKWebExtensionController, sendMessage message: Any,
        toApplicationWithIdentifier applicationIdentifier: String?,
        for extensionContext: WKWebExtensionContext,
        replyHandler: @escaping (Any?, (any Error)?) -> Void
    ) {
        guard let dict = message as? [String: Any] else { return replyHandler([:], nil) }
        switch applicationIdentifier {
        case ExtensionCompat.nativeAppID:
            Task { @MainActor in
                #if ARTEMIS_LAB
                    ExtensionLab.record(dict, from: extensionContext)
                #endif
                if let reply = await ExtensionAPIBridge.shared.handle(dict, for: extensionContext) {
                    return replyHandler(reply, nil)
                }
                replyHandler(
                    await ExtensionProxyBridge.shared.handle(
                        dict, from: extensionContext.uniqueIdentifier,
                        in: extensionContext.webExtensionController.flatMap(WebExtensionRuntime.profile(of:))
                            ?? Profile.defaultID), nil)
            }
        case PasswordManagerBridge.bitwardenAppID:
            Task { @MainActor in
                guard let reply = PasswordManagerBridge.handle(dict, from: extensionContext) else {
                    return replyHandler(nil, Self.hostNotFound)
                }
                replyHandler(reply, nil)
            }
        default:
            replyHandler(nil, Self.hostNotFound)
        }
    }

    private static let hostNotFound = NSError(
        domain: "ArtemisNativeMessaging", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Specified native messaging host not found."])

    /// the compat shim's push channel; no other native host exists here
    func webExtensionController(
        _ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
        for extensionContext: WKWebExtensionContext
    ) async throws {
        // a port to a missing host disconnects, as in Chrome
        guard port.applicationIdentifier == ExtensionCompat.nativeAppID else {
            return port.disconnect(throwing: Self.hostNotFound)
        }
        ExtensionAPIBridge.shared.connect(port, for: extensionContext)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, openWindowsFor context: WKWebExtensionContext
    ) -> [any WKWebExtensionWindow] {
        (window.map { [$0] } ?? []) + privateWindows.values.filter { $0.controller === controller }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext
    ) -> (any WKWebExtensionWindow)? {
        BrowserWindows.shared.current.flatMap { privateWindows[ObjectIdentifier($0)] }
            .flatMap { $0.controller === controller ? $0 : nil } ?? window
    }

    @MainActor
    func webExtensionController(
        _ controller: WKWebExtensionController,
        openNewTabUsing configuration: WKWebExtension.TabConfiguration,
        for context: WKWebExtensionContext
    ) async throws -> (any WKWebExtensionTab)? {
        if configuration.url?.isFileURL == true { throw Self.fileURLRefused }
        // an incognito window's request stays in it; an extension's own pages need a normal one
        if let window = configuration.window as? ExtensionWindow, window.isPrivate(for: context),
            configuration.url?.scheme != context.baseURL.scheme
        {
            return window.tabManager?.newTab(url: configuration.url, select: configuration.shouldBeActive)
        }
        return openTab(configuration.url, for: context, select: configuration.shouldBeActive)
    }

    @MainActor
    func webExtensionController(
        _ controller: WKWebExtensionController,
        openOptionsPageFor context: WKWebExtensionContext
    ) async throws {
        guard let url = context.optionsPageURL else { return }
        openTab(url, for: context)
    }

    /// `permissions.request()`, and WebKit's lazy grants of declared permissions: what the manifest
    /// declared was consented to at install and is granted silently; anything else is an
    /// escalation the user is asked about
    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissions permissions: Set<WKWebExtension.Permission>,
        in tab: (any WKWebExtensionTab)?,
        for context: WKWebExtensionContext
    ) async -> (Set<WKWebExtension.Permission>, Date?) {
        guard let ext = owner(of: context) else {
            return ([], nil)
        }
        await escalate(ext, from: context, items: permissions.map(\.rawValue), kind: .capabilities)
        return (permissions.filter { ext.holds($0.rawValue) }, nil)
    }

    /// a page the extension reached for outside its grants: one question per site, or per optional
    /// pattern of its manifest covering the site
    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionToAccess urls: Set<URL>,
        in tab: (any WKWebExtensionTab)?,
        for context: WKWebExtensionContext
    ) async -> (Set<URL>, Date?) {
        guard let ext = owner(of: context) else {
            return ([], nil)
        }
        // its content scripts' sites are asked about once, never page by page
        let wanted = urls.filter { url in !ext.scriptMatchPatterns.contains { $0.matches(url) } }.compactMap { url in
            ext.webExtension.optionalPermissionMatchPatterns.first { $0.matches(url) }
                ?? url.host().flatMap { try? WKWebExtension.MatchPattern(scheme: "*", host: $0, path: "/*") }
        }
        await escalate(ext, from: context, items: Set(wanted.map(\.string)).sorted(), kind: .pages)
        let consented = ext.consentedMatchPatterns
        return (urls.filter { url in consented.contains { $0.matches(url) } }, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
        in tab: (any WKWebExtensionTab)?,
        for context: WKWebExtensionContext
    ) async -> (Set<WKWebExtension.MatchPattern>, Date?) {
        guard let ext = owner(of: context) else {
            return ([], nil)
        }
        await escalate(
            ext, from: context, items: matchPatterns.subtracting(ext.scriptMatchPatterns).map(\.string).sorted(),
            kind: .sites)
        return (matchPatterns.filter { ext.holds($0.string) }, nil)
    }

    enum EscalationKind {
        case capabilities, sites
        /// sites it reached for without asking: "Don't Allow" covers every later one
        case pages
    }

    enum EscalationAnswer { case deny, allow, everywhere }

    /// one question at a time per extension
    @ObservationIgnored private var escalating: [String: Task<Void, Never>] = [:]

    /// asks about the `items` not yet held and records the answer for every profile. only the instance
    /// in the profile the user is in asks; another profile's is refused with nothing recorded
    @MainActor
    private func escalate(
        _ ext: InstalledExtension, from context: WKWebExtensionContext, items: [String], kind: EscalationKind
    ) async {
        while let earlier = escalating[ext.id] { await earlier.value }
        let open = items.filter { !ext.holds($0) }
        guard !open.isEmpty, !(kind == .pages && ext.refusesMoreSites), ext.contexts[currentProfile] === context
        else { return }
        let task = Task { @MainActor in
            defer { escalating[ext.id] = nil }
            guard let answer = await askToEscalate(ext, items: open, kind: kind),
                installed.contains(where: { $0 === ext })
            else { return }
            switch answer {
            case .deny: ext.refusesMoreSites = ext.refusesMoreSites || kind == .pages
            case .allow where kind == .capabilities: ext.extraPermissions.formUnion(open)
            case .allow: ext.extraSites.formUnion(open)
            case .everywhere: ext.extraSites.insert("*://*/*")
            }
            persist()
            for profile in ext.contexts.keys { grantRequestedAccess(for: ext, in: profile) }
        }
        escalating[ext.id] = task
        await task.value
    }

    /// forgets every answer given since the install
    @MainActor
    func resetExtraAccess(_ ext: InstalledExtension) {
        for context in ext.contexts.values {
            for name in ext.extraPermissions { context.setPermissionStatus(.unknown, for: .init(rawValue: name)) }
            for pattern in ext.extraSites.compactMap({ try? WKWebExtension.MatchPattern(string: $0) }) {
                context.setPermissionStatus(.unknown, for: pattern)
            }
        }
        ext.extraPermissions = []
        ext.extraSites = []
        ext.refusesMoreSites = false
        persist()
    }

    /// the escalation sheet on the focused window, "Don't Allow" its default button; nil when there is
    /// no window to ask in
    @MainActor
    private func askToEscalate(_ ext: InstalledExtension, items: [String], kind: EscalationKind) async
        -> EscalationAnswer?
    {
        #if ARTEMIS_LAB
            // the lab answers from launch: extensions it left installed ask before its run starts
            escalationsAskedForTesting += 1
            if let stubbed = escalationAnswerForTesting ?? (ExtensionLab.isRequested ? .allow : nil) { return stubbed }
        #endif
        let windows = BrowserWindows.shared
        guard let window = windows.current.flatMap(windows.window(of:)) else { return nil }
        let listed = items.prefix(12).joined(separator: "\n")
        let more = items.count > 12 ? "\n… and \(items.count - 12) more" : ""
        let alert = NSAlert()
        alert.messageText = "“\(ext.name)” wants more access."
        alert.informativeText =
            "It is asking for \(kind == .capabilities ? "capabilities" : "sites") you didn't agree to when you installed it:\n\n"
            + listed + more + (kind == .pages ? "\n\nDon't Allow also stops it asking about other sites." : "")
        alert.alertStyle = .warning
        if let icon = ext.icon(size: 64) { alert.icon = icon }
        alert.addButton(withTitle: "Don't Allow")
        alert.addButton(withTitle: "Allow")
        if kind == .pages { alert.addButton(withTitle: "Allow on Every Site") }
        switch await alert.beginSheetModal(for: window) {
        case .alertSecondButtonReturn: return .allow
        case .alertThirdButtonReturn: return .everywhere
        default: return .deny
        }
    }

    #if ARTEMIS_LAB
        /// answers the escalation sheet in place of the user
        @ObservationIgnored var escalationAnswerForTesting: EscalationAnswer?
        /// how many times the escalation sheet would have shown
        @ObservationIgnored var escalationsAskedForTesting = 0
    #endif

    /// a badge, icon or title changed: the extension's buttons redraw
    func webExtensionController(
        _ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
        forExtensionContext context: WKWebExtensionContext
    ) {
        owner(of: context)?.actionRevision += 1
    }

    /// an extension asked to show its popup programmatically — flag it so the url
    /// bar's settings button presents it from a sensible anchor. a context the focused window doesn't
    /// run is refused and closed, or WebKit holds it open and refuses the next
    @MainActor
    func webExtensionController(
        _ controller: WKWebExtensionController,
        presentActionPopup action: WKWebExtension.Action,
        for context: WKWebExtensionContext
    ) async throws {
        guard let window = BrowserWindows.shared.current,
            enabledExtensions(in: window).contains(where: { $0.contexts[currentProfile] === context })
        else {
            action.closePopup()
            throw Self.noPopupWindow
        }
        pendingPopup = PopupRequest(extensionID: context.uniqueIdentifier)
    }

    /// what `tabs.create` and `tabs.update` reject a file URL with, as Chrome does without file access
    static let fileURLRefused = NSError(
        domain: "ArtemisExtensions", code: 3,
        userInfo: [NSLocalizedDescriptionKey: "Cannot navigate to a file URL without local file access."])

    /// what a refused `action.openPopup()` rejects with
    private static let noPopupWindow = NSError(
        domain: "ArtemisExtensions", code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Could not find an active browser window."])
}

extension WKWebExtension.Action {
    /// `popupWebView`, nil while the context is unloaded: WebKit raises building one with no configuration,
    /// and an exception unwound through a Swift task leaves the main thread's executor tracking dangling
    var loadedPopupWebView: WKWebView? { webExtensionContext?.isLoaded == true ? popupWebView : nil }
}
