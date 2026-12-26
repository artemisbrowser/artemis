// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SQLite3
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
        // the shim's `runtime.getContexts` lists only offscreen documents Artemis holds itself
        BrowserTab.setFeature("WebExtensionOffscreenEnabled", false, on: webViews.preferences)
        webViews.setURLSchemeHandler(SandboxPages.shared, forURLScheme: SandboxPages.scheme)
        WebRTCRelay.shared.install(into: webViews.userContentController, extensionPagesOf: profile)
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
    /// profile and its manifest lists the page as web accessible, in manifest v3 to `origin`. an incognito
    /// tab refuses the page whatever this says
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
    case notOffered(String)
    case notTheSame(String)
    case reinstalling(String)

    var errorDescription: String? {
        switch self {
        case .alreadyInstalled(let name): "“\(name)” is already installed."
        case .notOffered(let name): "Its store doesn't offer “\(name)”."
        case .notTheSame(let name): "The store's copy isn't signed as “\(name)”."
        case .reinstalling(let name): "“\(name)” is already being reinstalled."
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

    /// saved extensions that didn't load: listed, and kept on record, while nothing of them runs
    private(set) var notLoaded: [NotLoadedExtension] = []
    /// not-loaded extensions a Reinstall has under way: neither Remove nor another Reinstall takes them meanwhile
    private(set) var reinstalling: Set<String> = []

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
    @ObservationIgnored private var createdWindows: [CreatedExtensionWindow] = []
    /// the window WebKit last heard had focus: every focus event reaches every extension
    @ObservationIgnored private var focusedWindow: ExtensionWindow?
    /// rules databases whose context was unloaded with a rule update still in flight
    @ObservationIgnored private var cutRuleWrites: Set<String> = []
    /// the background process of each id's last unloaded context in a profile and when it started, keyed "id profile"
    @ObservationIgnored private var lastBackgroundProcess: [String: (pid: pid_t, start: UInt64)] = [:]
    /// "id profile" keys whose next load waits for a relaunch to see the old background process end
    @ObservationIgnored private var relaunching: Set<String> = []
    /// ids whose update is between unloading the old package and installing the new one
    @ObservationIgnored private var updating: Set<String> = []
    /// "id profile" of contexts waiting to load until a rule write their unload cut short resolves
    @ObservationIgnored private var awaitingRules: Set<String> = []

    static let recordsKey = "extensionRecordsV1"
    static let unreadableRecordsKey = "extensionRecordsV1.unreadable"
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
        _ = NotificationCenter.default.addObserver(
            forName: WKWebExtensionContext.errorsDidUpdateNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { (note.object as? WKWebExtensionContext).map { self?.relaunchIfStranded($0) } }
        }
        for name in [
            WKWebExtensionContext.permissionMatchPatternsWereGrantedNotification,
            WKWebExtensionContext.grantedPermissionMatchPatternsWereRemovedNotification,
            WKWebExtensionContext.grantedPermissionsWereRemovedNotification,
        ] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let context = note.object as? WKWebExtensionContext, let ext = self.owner(of: context),
                        let profile = ext.contexts.first(where: { $0.value === context })?.key
                    else { return }
                    if name != WKWebExtensionContext.permissionMatchPatternsWereGrantedNotification {
                        self.forgetGivenUp(note.userInfo ?? [:], by: context, of: ext)
                    }
                    UserScriptWorld.regrant(context, in: profile)
                }
            }
        }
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
        ExtensionProxyBridge.shared.incognitoAccessChanged()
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

            try refuseSecondCopy(of: ext, storedAs: id)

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

    /// a second copy is matched by id or name, the one id shared by every store and disk; a not-loaded
    /// extension other than `lost` counts as installed
    @MainActor
    private func refuseSecondCopy(of ext: WKWebExtension, storedAs id: String, besides lost: String? = nil) throws {
        let name = ext.displayName ?? ext.displayShortName ?? ""
        let copies = installed.map { ($0.id, $0.name) } + notLoaded.filter { $0.id != lost }.map { ($0.id, $0.name) }
        if let copy = copies.first(where: { $0.0 == id || $0.1.caseInsensitiveCompare(name) == .orderedSame }) {
            throw ExtensionError.alreadyInstalled(copy.1)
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
        for name in ext.extraPermissions { context.setPermissionStatus(status, for: .init(rawValue: name)) }
        grantSites(of: ext, to: context)
        askAboutScriptSites(ext)
    }

    private func grantSites(of ext: InstalledExtension, to context: WKWebExtensionContext) {
        for pattern in ext.consentedMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
        // after the grants, so a manifest naming file pages exactly can't re-grant them
        if let files = try? WKWebExtension.MatchPattern(string: "file:///*") {
            context.setPermissionStatus(.deniedExplicitly, for: files)
        }
    }

    @ObservationIgnored private var askingAboutScriptSites: Set<String> = []

    /// an extension installed before the install sheet listed its content scripts' sites is asked
    /// about them once, for every profile; until then their pages are refused without a prompt.
    /// the sheet opens on `window`, else the focused browser window, or the first to open
    @MainActor
    func askAboutScriptSites(_ ext: InstalledExtension, over window: NSWindow? = nil) {
        let unlisted = ext.scriptMatchPatterns.subtracting(ext.hostMatchPatterns)
        guard ext.scriptSitesAllowed == nil, !unlisted.isEmpty, askingAboutScriptSites.insert(ext.id).inserted
        else { return }
        Task {
            if window == nil, BrowserWindows.shared.current == nil {
                _ = await NotificationCenter.default.notifications(named: BrowserWindows.didRegisterNotification)
                    .map { _ in true }.first { $0 }
            }
            let answer = await askToEscalate(ext, items: unlisted.map(\.string).sorted(), kind: .sites, over: window)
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
        let key = "\(ext.id) \(profile)"
        guard isMasterEnabled, hasRehydrated, !relaunching.contains(key), !awaitingRules.contains(key),
            !updating.contains(ext.id), let controller = WebExtensionRuntime.controllers[profile]
        else { return }
        grantRequestedAccess(for: ext, in: profile)
        let context = ext.context(in: profile)
        guard !context.isLoaded else { return }
        let rules = rulesDatabase(of: ext, in: controller)
        if let rules, cutRuleWrites.remove(rules) != nil { return loadOnceWritten(ext, in: profile, rules: rules) }
        prepareStorage(for: ext, in: profile, context: context)
        for tab in openTabs(in: profile) { context.didOpenTab(tab) }
        let replays = rules.map { ExtensionAPIBridge.shared.restoreRulesJournal(context, in: profile, from: journal(beside: $0)) } ?? false
        do { try controller.load(context) } catch { ExtensionProxyBridge.shared.release(owner: ext.id, in: profile) }
        // the background replays it, and one that waits for an event would not start
        if replays { context.loadBackgroundContent { _ in } }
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
        let target = storageFolder(of: ext.id, in: profile)
        guard !FileManager.default.fileExists(atPath: target.path) else { return }
        let source = storageFolder(of: ext.id, in: Profile.defaultID)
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
    private func storageFolder(of id: String, in profile: UUID) -> URL {
        let webKit = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WebKit", isDirectory: true)
        return (AppStorageLocation.isContainerised
            ? webKit : webKit.appendingPathComponent(Bundle.main.bundleIdentifier ?? "", isDirectory: true))
            .appendingPathComponent("WebExtensions", isDirectory: true)
            .appendingPathComponent(
                profile == Profile.defaultID ? "Default" : profile.uuidString.uppercased(), isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    /// a context unloaded mid rule update has the write land after its next load, which then drops rules
    @MainActor
    private func unloadWhenWritten(_ ext: InstalledExtension, in profile: UUID) {
        guard let context = ext.contexts[profile], context.isLoaded, ExtensionAPIBridge.shared.writesRules(context)
        else { return unload(ext, in: profile) }
        Task {
            await ExtensionAPIBridge.shared.rulesWritten([context])
            if !isMasterEnabled || !ext.profiles.contains(profile) { unload(ext, in: profile) }
        }
    }

    @MainActor
    private func unload(_ ext: InstalledExtension, in profile: UUID) {
        guard let context = ext.contexts[profile], context.isLoaded,
            let controller = WebExtensionRuntime.controllers[profile]
        else { return ExtensionProxyBridge.shared.stopped(ext.id, in: profile) }
        if let rules = rulesDatabase(of: ext, in: controller) {
            let writing = ExtensionAPIBridge.shared.writesRules(context)
            if writing { cutRuleWrites.insert(rules) }
            ExtensionAPIBridge.shared.keepRulesJournal(context, writing: writing, in: journal(beside: rules))
        }
        if let background = context.spiValue(forKey: "_backgroundWebView") as? WKWebView,
            let process = background.spiValue(forKey: "_webProcessIdentifier") as? pid_t, process > 0,
            let start = processStart(process)
        {
            lastBackgroundProcess["\(ext.id) \(profile)"] = (process, start)
        }
        // keyed by the controller, which an unloaded context no longer has
        ExtensionAPIBridge.shared.tearDown(context)
        try? controller.unload(context)
        gatePageNamespace(in: profile)
    }

    /// WebKit can hand a reloaded worker to the process that served the previous context, where it runs
    /// without the extension's API and fails; loaded once more after that process ends (20 s at most)
    @MainActor
    private func relaunchIfStranded(_ context: WKWebExtensionContext) {
        guard context.isLoaded,
            context.errors.contains(where: {
                let error = $0 as NSError
                return error.domain == WKWebExtensionContext.errorDomain
                    && error.code == WKWebExtensionContext.Error.Code.backgroundContentFailedToLoad.rawValue
            }),
            let ext = installed.first(where: { $0.contexts.values.contains(context) }),
            let profile = ext.contexts.first(where: { $0.value === context })?.key,
            case let key = "\(ext.id) \(profile)",
            let old = lastBackgroundProcess.removeValue(forKey: key), processStart(old.pid) == old.start
        else { return }
        relaunch(ext, in: profile, after: old)
    }

    @MainActor
    private func relaunch(_ ext: InstalledExtension, in profile: UUID, after old: (pid: pid_t, start: UInt64)) {
        let key = "\(ext.id) \(profile)"
        unload(ext, in: profile)
        lastBackgroundProcess[key] = nil  // once: a second failure is left to stand
        relaunching.insert(key)
        Task {
            for _ in 0..<200 where processStart(old.pid) == old.start { try? await Task.sleep(for: .milliseconds(100)) }
            relaunching.remove(key)
            guard let current = installed.first(where: { $0.id == ext.id }), current.profiles.contains(profile)
            else { return }
            load(current, in: profile)
        }
    }

    #if ARTEMIS_LAB
        /// the stranded-worker relaunch, waiting on `pid`, for a WebKit that no longer strands a worker itself
        @MainActor
        func relaunchForTesting(_ ext: InstalledExtension, waitingOn pid: pid_t) -> Bool {
            guard let start = processStart(pid) else { return false }
            relaunch(ext, in: Profile.defaultID, after: (pid, start))
            return true
        }
    #endif

    /// when process `pid` started, nil once it has ended; a reused pid starts later
    private func processStart(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    /// a context whose unload cut a rule write short loads once the database has gone a second without a write
    /// transaction: WebKit has then rolled that write back, and the next background replays the shim's journal
    @MainActor
    private func loadOnceWritten(_ ext: InstalledExtension, in profile: UUID, rules path: String) {
        let key = "\(ext.id) \(profile)"
        awaitingRules.insert(key)
        // closed before the context loads: WebKit, which deletes a database it cannot open, never meets it recovering the log
        var opened: OpaquePointer?
        let rules = sqlite3_open_v2(path, &opened, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK
            && sqlite3_exec(opened, "SELECT 1 FROM sqlite_master LIMIT 1", nil, nil, nil) == SQLITE_OK ? opened : nil
        if rules == nil { sqlite3_close(opened) }
        Task {
            var free = 0
            for _ in 0..<600 where rules != nil && free < 10 {
                try? await Task.sleep(for: .milliseconds(100))
                free = sqlite3_exec(rules, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_BUSY ? 0 : free + 1
                sqlite3_exec(rules, "ROLLBACK", nil, nil, nil)
            }
            sqlite3_close(rules)
            awaitingRules.remove(key)
            // an update in the wait replaced the package
            if let current = installed.first(where: { $0.id == ext.id }), current.profiles.contains(profile) { load(current, in: profile) }
        }
    }

    /// at quit, the journal of each extension whose rule write it cuts short is kept for the next launch
    @MainActor
    func keepRulesJournals() {
        for ext in installed {
            for (profile, context) in ext.contexts where context.isLoaded {
                guard let controller = WebExtensionRuntime.controllers[profile],
                    let rules = rulesDatabase(of: ext, in: controller)
                else { continue }
                ExtensionAPIBridge.shared.keepRulesJournal(
                    context, writing: ExtensionAPIBridge.shared.writesRules(context), in: journal(beside: rules))
            }
        }
    }

    private func journal(beside rules: String) -> URL {
        URL(fileURLWithPath: rules).deletingLastPathComponent().appendingPathComponent("ArtemisRulesJournal.json")
    }

    /// a context's rules database, shared by every context of the extension in that profile
    private func rulesDatabase(of ext: InstalledExtension, in controller: WKWebExtensionController) -> String? {
        (controller.configuration.spiValue(forKey: "_storageDirectoryPath") as? String)
            .map { "\($0)/\(ext.id)/DeclarativeNetRequestRules.db" }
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
        WebRTCRelay.shared.forget(profile)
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
            installed.contains {
                $0.id == owner && $0.canSetProxy && ($0.contexts[profile]?.isLoaded == true || updating.contains(owner))
            }
        }
        ExtensionProxyBridge.shared.incognitoAccessChanged()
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
        if !installed.contains(where: \.canSetProxy) { ExtensionProxyBridge.shared.forgetUnread() }
        forget(ext.id)
    }

    @MainActor
    func remove(_ lost: NotLoadedExtension) {
        guard !reinstalling.contains(lost.id) else { return }
        notLoaded.removeAll { $0.id == lost.id }
        forget(lost.id)
    }

    private func forget(_ id: String) {
        cutRuleWrites = cutRuleWrites.filter { !$0.hasSuffix("/\(id)/DeclarativeNetRequestRules.db") }
        ExtensionInstaller.removeStorage(forID: id)
        // Chrome's uninstall drops every profile's data, run this session or not
        for profile in allProfiles { try? FileManager.default.removeItem(at: storageFolder(of: id, in: profile)) }
        ExtensionAPIBridge.shared.forgetPanelSettings(of: id)
        ExtensionAPIBridge.shared.forgetRulesJournal(of: id)
        ExtensionAPIBridge.shared.forgetContentSettings(of: id)
        for profile in allProfiles {
            UserDefaults.standard.removeObject(forKey: "extensionPageRules." + id + "@" + profile.uuidString)
        }
        ExtensionProxyBridge.shared.release(owner: id)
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

    /// `actionTab` for one instance of an extension: nil while that page browses in another profile
    @MainActor
    func actionTab(for context: WKWebExtensionContext) -> BrowserTab? {
        actionTab.flatMap { controller(of: $0) === context.webExtensionController ? $0 : nil }
    }

    /// the action (icon, badge, popup) for an extension in the current tab; a view reading it
    /// redraws on the extension's `actionRevision`
    @MainActor
    func action(for ext: InstalledExtension) -> WKWebExtension.Action? {
        _ = ext.actionRevision
        return ext.context.action(for: actionTab(for: ext.context))
    }

    /// click handler shared by the pinned bar and the dropdown grid: run the
    /// action, which either toggles state or asks us to present a popup
    @MainActor
    func performAction(for ext: InstalledExtension) {
        let presentsPopup = action(for: ext)?.presentsPopup ?? false
        ExtensionAPIBridge.shared.gestured(ext.context)
        guard !ExtensionAPIBridge.shared.handleActionClick(for: ext.context, presentsPopup: presentsPopup)
        else { return }
        ext.context.performAction(for: actionTab(for: ext.context))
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

    /// a tab in the front window's space, else the profile's first, never a locked one: none while all
    /// are, and the window leaves the profile's locked space to show it. an extension's own page needs the loaded
    /// context's configuration, or WebKit refuses it (-1008)
    @MainActor
    @discardableResult
    func openTab(
        _ url: URL?, for context: WKWebExtensionContext?, configuration given: WKWebViewConfiguration? = nil,
        select: Bool = true
    ) -> BrowserTab? {
        guard let manager = BrowserWindows.shared.browserOrSeed ?? tabManager
        else { return nil }
        let controller = given?.webExtensionController ?? context?.webExtensionController
        let profile = controller.flatMap(WebExtensionRuntime.profile(of:)) ?? manager.currentSpace.profileID
        let open = { (space: Space) in space.profileID == profile && !SpaceLock.shared.isLocked(space) }
        guard let home = open(manager.currentSpace) ? manager.currentSpace : manager.spaces.first(where: open)
        else { return nil }
        let ownPage = url != nil && url?.scheme == context?.baseURL.scheme
        let configuration = ownPage ? context?.pageConfiguration : given
        if ownPage, configuration == nil { return nil }
        if select, manager.currentSpace.profileID == profile, SpaceLock.shared.isLocked(manager.currentSpace) {
            manager.selectSpace(home)
        }
        return manager.newTab(
            url: url, configuration: configuration, select: select && home === manager.currentSpace, in: home,
            byExtension: context != nil)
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
                if context.performCommand(for: event) {
                    ExtensionAPIBridge.shared.gestured(context)
                    return nil
                }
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
        PopupCloseWatch.windowClosed(manager)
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

    #if ARTEMIS_LAB
        /// every tab event sent, for self-tests; an empty set is the tab opening
        var sentTabEvents: [(BrowserTab.ID, WKWebExtension.TabChangedProperties)] = []
        var sentTabCloses: [BrowserTab.ID] = []
        var sentTabActivations: [BrowserTab.ID] = []
    #endif

    func tabDidOpen(_ tab: BrowserTab) {
        #if ARTEMIS_LAB
            sentTabEvents.append((tab.id, []))
        #endif
        if tab.isPrivate, let manager = tab.manager { openPrivateWindow(of: manager) }
        controller(of: tab)?.didOpenTab(tab)
    }

    func tabDidClose(_ tab: BrowserTab, windowIsClosing: Bool = false) {
        #if ARTEMIS_LAB
            sentTabCloses.append(tab.id)
        #endif
        controller(of: tab)?.didCloseTab(tab, windowIsClosing: windowIsClosing)
        for created in createdWindows where created.pages.contains(where: { $0 === tab }) {
            created.pages.removeAll { $0 === tab }
            guard created.pages.isEmpty else { continue }
            createdWindows.removeAll { $0 === created }
            created.controller?.didCloseWindow(created)
        }
    }

    /// a previous tab of another profile is that profile's business, not this one's; one a lock hides is no one's
    func tabDidActivate(_ tab: BrowserTab, previous: BrowserTab?) {
        #if ARTEMIS_LAB
            sentTabActivations.append(tab.id)
        #endif
        guard let controller = controller(of: tab) else { return }
        let previous = previous.flatMap { controller === self.controller(of: $0) && !$0.isLockedAway ? $0 : nil }
        controller.didActivateTab(tab, previousActiveTab: previous)
    }

    /// WebKit never derives this from navigation: `chrome.tabs.onUpdated` fires only when told
    func tabDidChange(_ properties: WKWebExtension.TabChangedProperties, for tab: BrowserTab) {
        #if ARTEMIS_LAB
            sentTabEvents.append((tab.id, properties))
        #endif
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

    /// asks every background holding rule writes as it starts to land them, then calls `done` once none holds or
    /// after 5 s; false, without calling it, when none holds. a run-loop timer: a quit asked from a main-queue job
    /// runs no task until it is answered
    @MainActor
    func landHeldWrites(then done: @escaping @MainActor () -> Void) -> Bool {
        let held = { ExtensionAPIBridge.shared.landHeld(self.installed.flatMap { $0.contexts.values }) }
        guard held() else { return false }
        let end = Date.now.addingTimeInterval(5)
        let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard !held() || Date.now > end else { return }
                timer.invalidate()
                done()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    // MARK: - Master switch

    @MainActor
    private func applyMasterState() {
        for ext in installed {
            for profile in ext.profiles {
                if isMasterEnabled { load(ext, in: profile) } else { unloadWhenWritten(ext, in: profile) }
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
                extraSites: $0.extraSites, refusesMoreSites: $0.refusesMoreSites, name: $0.name,
                geckoID: $0.source == .firefox ? ExtensionStores.geckoID(of: $0.webExtension.manifest) : nil)
        } + unrestored + notLoaded.map(\.record)
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.recordsKey)
        }
    }

    /// the saved list without the records that don't decode; the next save drops those, so the list is kept
    /// as it was under `unreadableRecordsKey`
    static func savedRecords(in defaults: UserDefaults = .standard) -> [ExtensionRecord] {
        guard let data = defaults.data(forKey: recordsKey) else { return [] }
        let rows = try? JSONDecoder().decode([Lossy<ExtensionRecord>].self, from: data)
        let records = rows?.compactMap(\.value) ?? []
        if rows?.count != records.count {
            defaults.set(data, forKey: unreadableRecordsKey)
            Diagnostics.record(area: "extensions", message: "saved extensions couldn't be read: \(rows.map { "\($0.count - records.count)" } ?? "all")")
        }
        return records
    }

    @MainActor
    private func loadPersisted() async {
        defer {
            hasRehydrated = true
            for profile in WebExtensionRuntime.controllers.keys { controllerCreated(for: profile) }
            startStoreWork()
        }
        let records = Self.savedRecords()
        unrestored = records
        for record in records { await restore(record) }
    }

    /// a saved extension back as it was, or listed as not loaded with why: nothing of it runs, and the site
    /// settings it made are forgotten. its record stays until it is removed
    @MainActor
    private func restore(_ record: ExtensionRecord) async {
        ExtensionInstaller.promoteStaged(for: record.id)
        let cause: String
        if let resourceURL = await ExtensionCompat.prepare(storedID: record.id) {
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
                // saved before its gecko id was: Reinstall finds its store copy by it
                if record.source == .firefox, record.geckoID == nil { persist() }
                return
            } catch {
                cause = "Artemis couldn't read it: \(error.localizedDescription)"
            }
        } else if FileManager.default.fileExists(atPath: ExtensionInstaller.storageRoot.appendingPathComponent(record.id).path) {
            cause = "Its files link outside its folder or can't be unpacked."
        } else {
            cause = "Its files are missing."
        }
        Diagnostics.record(area: "extensions", message: "a stored extension wasn't loaded: \(cause)")
        notLoaded.append(NotLoadedExtension(record: record, cause: cause))
        unrestored.removeAll { $0.id == record.id }
        ExtensionAPIBridge.shared.forgetContentSettings(of: record.id)
    }

    /// a not-loaded store extension fetched again, checked as an update is and asked for as a first install
    /// is; false when the user declines. it takes back its id, and with it its data, only once agreed.
    /// `feed` stands in for the Chrome Web Store's update service
    @MainActor
    func reinstall(_ lost: NotLoadedExtension, feed: URL? = nil, confirm: @MainActor (InstalledExtension) -> Bool) async throws -> Bool {
        guard reinstalling.insert(lost.id).inserted else { throw ExtensionError.reinstalling(lost.name) }
        defer { reinstalling.remove(lost.id) }
        guard let storeID = lost.storeID,
            let release = try await ExtensionStores.release(of: storeID, from: lost.record.source, feed: feed)
        else { throw ExtensionError.notOffered(lost.name) }
        let file = try await ExtensionStores.download(release)
        defer { try? FileManager.default.removeItem(at: file) }
        // an empty folder holds `lost.id`, so the store's copy can't land there before the user agrees
        let holder = ExtensionInstaller.storageRoot.appendingPathComponent(lost.id, isDirectory: true)
        let held = !FileManager.default.fileExists(atPath: holder.path)
            && (try? FileManager.default.createDirectory(at: holder, withIntermediateDirectories: true)) != nil
        let id: String
        do {
            defer { if held { try? FileManager.default.removeItem(at: holder) } }
            id = try await ExtensionInstaller.install(from: file, fromStore: true)
        }
        do {
            guard let root = await ExtensionCompat.prepare(storedID: id) else { throw ExtensionInstaller.InstallError.holdsLink }
            let package = try await WKWebExtension(resourceBaseURL: root)
            try refuseSecondCopy(of: package, storedAs: id, besides: lost.id)
            let proven = lost.record.source == .firefox
                ? ExtensionStores.geckoID(of: package.manifest) : ExtensionInstaller.packageOrigin(forStoredID: id)
            guard proven == storeID else { throw ExtensionError.notTheSame(lost.name) }
            guard confirm(InstalledExtension(id: id, source: lost.record.source, webExtension: package, profiles: [], isPinned: false)),
                let index = notLoaded.firstIndex(where: { $0.id == lost.id })
            else {
                ExtensionInstaller.removeStorage(forID: id)
                return false
            }
            var consented = lost.record
            consented.allowsIncognito = false
            consented.scriptSitesAllowed = true
            consented.extraPermissions = nil
            consented.extraSites = nil
            notLoaded[index] = NotLoadedExtension(record: consented, cause: lost.cause)
            persist()
            try ExtensionInstaller.stage(id, for: lost.id)
        } catch {
            ExtensionInstaller.removeStorage(forID: id)
            throw error
        }
        guard ExtensionInstaller.promoteStaged(for: lost.id),
            let root = await ExtensionCompat.prepare(storedID: lost.id)
        else { throw ExtensionInstaller.InstallError.notReadable }
        let webExtension = try await WKWebExtension(resourceBaseURL: root)
        let ext = InstalledExtension(
            id: lost.id, source: lost.record.source, webExtension: webExtension, profiles: [], isPinned: lost.record.isPinned)
        // the consent listed its content scripts' sites
        ext.scriptSitesAllowed = true
        ext.seedsFromDefault = lost.record.profiles == nil
        notLoaded.removeAll { $0.id == lost.id }
        installed.append(ext)
        let profiles = lost.record.profiles.map(Set.init) ?? (lost.record.isEnabled ? allProfiles : [])
        for profile in profiles.intersection(allProfiles) { setEnabled(ext, true, in: profile) }
        persist()
        return true
    }

    #if ARTEMIS_LAB
        /// the extension saved as `id` as the next launch finds it: its record as `edit` leaves it, its package
        /// as it now is
        @MainActor
        func relaunchForTesting(_ id: String, edit: (inout ExtensionRecord) -> Void = { _ in }) async {
            guard let data = UserDefaults.standard.data(forKey: Self.recordsKey),
                var record = (try? JSONDecoder().decode([ExtensionRecord].self, from: data))?.first(where: { $0.id == id })
            else { return }
            edit(&record)
            if let ext = installed.first(where: { $0.id == id }) {
                // the quit's own wait, unloading in the turn it ends as the quit terminates in it
                await withCheckedContinuation { landed in
                    let off: @MainActor () -> Void = {
                        for profile in ext.contexts.keys { self.unload(ext, in: profile) }
                        landed.resume()
                    }
                    if !landHeldWrites(then: off) { off() }
                }
            }
            installed.removeAll { $0.id == id }
            notLoaded.removeAll { $0.id == id }
            unrestored.append(record)
            persist()
            await restore(record)
            for profile in WebExtensionRuntime.controllers.keys { controllerCreated(for: profile) }
        }
    #endif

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
        await ExtensionAPIBridge.shared.rulesWritten(Array(ext.contexts.values))
        // a held write dies with its context, and a profile that loaded during the wait may hold one
        guard !isInUse(ext), !ext.contexts.values.contains(where: { $0.isLoaded && ExtensionAPIBridge.shared.holds($0) })
        else { return .deferred }
        updating.insert(ext.id)
        for profile in ext.contexts.keys { unload(ext, in: profile) }
        #if ARTEMIS_LAB
            await updateHoldForTesting?()
        #endif
        guard ExtensionInstaller.promoteStaged(for: ext.id),
            let root = await ExtensionCompat.prepare(storedID: ext.id),
            let webExtension = try? await WKWebExtension(resourceBaseURL: root),
            let index = installed.firstIndex(where: { $0 === ext })
        else {
            updating.remove(ext.id)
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
        updating.remove(ext.id)
        installed[index] = next
        if !next.canSetProxy { ExtensionProxyBridge.shared.release(owner: next.id) }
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
        guard (package.version ?? "").compare(ext.webExtension.version ?? "", options: .numeric) == .orderedDescending else {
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
            let arrived = MainActor.assumeIsolated { ExtensionAPIBridge.shared.arrival(of: extensionContext) }
            Task { @MainActor in
                #if ARTEMIS_LAB
                    ExtensionLab.record(dict, from: extensionContext)
                #endif
                // nil once the extension unloaded, which can come between its message and this turn
                guard let profile = ExtensionAPIBridge.profile(of: extensionContext) else { return replyHandler([:], nil) }
                if let reply = await ExtensionAPIBridge.shared.handle(dict, for: extensionContext, arrived: arrived) {
                    return replyHandler(reply, nil)
                }
                replyHandler(
                    await ExtensionProxyBridge.shared.handle(dict, from: extensionContext.uniqueIdentifier, in: profile), nil)
            }
        case PasswordManagerBridge.bitwardenAppID:
            Task { @MainActor in
                guard let reply = await PasswordManagerBridge.handle(dict, from: extensionContext) else {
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
            + createdWindows.filter { $0.controller === controller }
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
        await ExtensionAPIBridge.shared.landHeld(before: context)
        guard context.isLoaded else { throw Self.noOpenSpace }
        // an incognito window's request stays in it; an extension's own pages need a normal one
        if let window = configuration.window, window.isPrivate?(for: context) == true,
            configuration.url?.scheme != context.baseURL.scheme
        {
            let made = (window as? CreatedExtensionWindow)?.pages.first(where: \.isPrivate)
            guard let manager = (window as? ExtensionWindow)?.tabManager ?? made?.manager, !SpaceLock.shared.isLocked(manager.currentSpace)
            else { throw Self.noOpenSpace }
            return manager.newTab(url: configuration.url, select: configuration.shouldBeActive, byExtension: true)
        }
        guard let tab = openTab(configuration.url, for: context, select: configuration.shouldBeActive)
        else { throw Self.noOpenSpace }
        return tab
    }

    /// `windows.create`. a popup can close before the task's turn, so the window it was over is read as the call arrives
    @MainActor
    func webExtensionController(
        _ controller: WKWebExtensionController,
        openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
        for context: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void
    ) {
        let incognito = PopupCloseWatch.incognitoWindow(of: context)
        Task {
            do {
                completionHandler(try await openWindow(configuration, over: incognito, for: context, in: controller), nil)
            } catch { completionHandler(nil, error) }
        }
    }

    /// the pages open as tabs, behind a window the extension can focus and close. asked for by an add-on whose
    /// popup is over an `incognito` window, a site opens in that one, or not at all once it has locked or closed
    @MainActor
    private func openWindow(
        _ configuration: WKWebExtension.WindowConfiguration, over incognito: TabManager?, for context: WKWebExtensionContext,
        in controller: WKWebExtensionController
    ) async throws -> CreatedExtensionWindow {
        if configuration.tabURLs.contains(where: \.isFileURL) { throw Self.fileURLRefused }
        let moved = configuration.tabs.compactMap { $0 as? BrowserTab }
        if configuration.shouldBePrivate || moved.contains(where: \.isPrivate) { throw Self.noPrivateWindow }
        let waited = await ExtensionAPIBridge.shared.landHeld(before: context)
        guard context.isLoaded else { throw Self.noOpenSpace }
        if waited, moved.contains(where: { tab in !context.openTabs.contains { ($0 as? BrowserTab) === tab } }) { throw Self.tabLocked }
        if moved.contains(where: \.isLockedAway) { throw Self.tabLocked }
        for created in createdWindows where created.pages.contains(where: { page in moved.contains { $0 === page } }) {
            created.pages.removeAll { page in moved.contains { $0 === page } }
            guard created.pages.isEmpty else { continue }
            createdWindows.removeAll { $0 === created }
            controller.didCloseWindow(created)
        }
        let urls: [URL?] = configuration.tabURLs.isEmpty && moved.isEmpty ? [nil] : configuration.tabURLs
        let pages = moved + urls.enumerated().compactMap { index, url in
            let select = index == 0 && moved.isEmpty && configuration.shouldBeFocused
            guard let incognito, let url, ["http", "https"].contains(url.scheme) else { return openTab(url, for: context, select: select) }
            guard BrowserWindows.shared.window(of: incognito) != nil, !SpaceLock.shared.isLocked(incognito.currentSpace) else { return nil }
            return incognito.newTab(url: url, select: select, byExtension: true)
        }
        guard !pages.isEmpty else { throw Self.noOpenSpace }
        if configuration.shouldBeFocused, let first = moved.first { first.manager?.selectedTabID = first.id }
        let created = CreatedExtensionWindow(pages: pages, type: configuration.windowType, controller: controller)
        createdWindows.append(created)
        controller.didOpenWindow(created)
        return created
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
    func escalate(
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
            for (profile, context) in ext.contexts {
                grantRequestedAccess(for: ext, in: profile)
                if open.contains("userScripts") { UserScriptWorld.sync(context, in: profile) }
            }
        }
        escalating[ext.id] = task
        await task.value
    }

    /// forgets every answer given since the install
    @MainActor
    func resetExtraAccess(_ ext: InstalledExtension) {
        ext.refusesMoreSites = false
        if ext.scriptSitesAllowed == false { ext.scriptSitesAllowed = nil }
        takeBack(ext.extraPermissions, sites: ext.extraSites, from: ext)
        askAboutScriptSites(ext, over: NSApp.keyWindow)
    }

    /// takes access allowed since the install back from every profile's instance, with what rests on it: the proxy,
    /// the page scripts and a Mac kept awake
    @MainActor
    func takeBack(_ permissions: Set<String>, sites: Set<String>, from ext: InstalledExtension) {
        ext.extraPermissions.subtract(permissions)
        ext.extraSites.subtract(sites)
        for (profile, context) in ext.contexts {
            for name in permissions { context.setPermissionStatus(.unknown, for: .init(rawValue: name)) }
            for pattern in sites.compactMap({ try? WKWebExtension.MatchPattern(string: $0) }) {
                context.setPermissionStatus(.unknown, for: pattern)
            }
            // removing a wide site takes the narrower ones inside it along
            if !sites.isEmpty { grantSites(of: ext, to: context) }
            if permissions.contains("userScripts") { UserScriptWorld.sync(context, in: profile) }
            if permissions.contains("power"), !ExtensionData.declares("power", context) {
                ExtensionAPIBridge.shared.endKeepAwake(ExtensionAPIBridge.key(of: context, in: profile))
            }
        }
        if permissions.contains("proxy"), !ext.canSetProxy { ExtensionProxyBridge.shared.release(owner: ext.id) }
        if !installed.contains(where: \.canSetProxy) { ExtensionProxyBridge.shared.forgetUnread() }
        persist()
    }

    /// access one instance gave up leaves the extension's record, so it is asked about again. the `notice`
    /// also comes when a grant for one tab lapses, with the site itself still allowed
    @MainActor
    private func forgetGivenUp(_ notice: [AnyHashable: Any], by context: WKWebExtensionContext, of ext: InstalledExtension) {
        typealias Key = WKWebExtensionContext.NotificationUserInfoKey
        let names = notice[Key.permissions] as? Set<WKWebExtension.Permission> ?? []
        let patterns = notice[Key.matchPatterns] as? Set<WKWebExtension.MatchPattern> ?? []
        let held: Set<WKWebExtensionContext.PermissionStatus> = [.grantedExplicitly, .grantedImplicitly]
        let permissions = ext.extraPermissions.intersection(
            names.filter { !held.contains(context.permissionStatus(for: $0)) }.map(\.rawValue))
        let sites = ext.extraSites.filter { site in
            guard let site = try? WKWebExtension.MatchPattern(string: site) else { return false }
            return patterns.contains { $0.matches(site) } && !held.contains(context.permissionStatus(for: site))
        }
        if !permissions.isEmpty || !sites.isEmpty { takeBack(permissions, sites: sites, from: ext) }
    }

    /// the escalation sheet on the focused window, "Don't Allow" its default button; nil when there is
    /// no window to ask in
    @MainActor
    private func askToEscalate(
        _ ext: InstalledExtension, items: [String], kind: EscalationKind, over window: NSWindow? = nil
    ) async -> EscalationAnswer? {
        #if ARTEMIS_LAB
            // the lab answers from launch: extensions it left installed ask before its run starts
            escalationsAskedForTesting += 1
            if let stubbed = escalationAnswerForTesting ?? (ExtensionLab.isRequested ? .allow : nil) { return stubbed }
        #endif
        let windows = BrowserWindows.shared
        guard let window = window ?? windows.current.flatMap(windows.window(of:)) else { return nil }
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
        /// awaited by update() once the old package is unloaded
        @ObservationIgnored var updateHoldForTesting: (() async -> Void)?
        /// answers the escalation sheet in place of the user
        @ObservationIgnored var escalationAnswerForTesting: EscalationAnswer?
        /// how many times the escalation sheet would have shown
        @ObservationIgnored var escalationsAskedForTesting = 0
    #endif

    /// a badge, icon or title changed: the extension's buttons redraw, unless it is another tab's,
    /// which they show only once that tab is the action tab
    func webExtensionController(
        _ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
        forExtensionContext context: WKWebExtensionContext
    ) {
        guard action.associatedTab.map({ ($0 as? BrowserTab) === actionTab }) ?? true else { return }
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

    /// what a call on a locked space's tab, or one closed while it waited, rejects with, as Chrome does for an id it doesn't know
    static let tabLocked = NSError(
        domain: "ArtemisExtensions", code: 5, userInfo: [NSLocalizedDescriptionKey: "No tab with this id."])

    /// what tabs.create and windows.create reject with when every space they could use is locked
    private static let noOpenSpace = NSError(
        domain: "ArtemisExtensions", code: 6, userInfo: [NSLocalizedDescriptionKey: "Cannot open a tab right now."])

    private static let noPrivateWindow = NSError(
        domain: "ArtemisExtensions", code: 4,
        userInfo: [NSLocalizedDescriptionKey: "Extensions can't open an incognito window."])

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
