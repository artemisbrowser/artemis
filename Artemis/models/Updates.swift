// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Security
import Sparkle
import SwiftUI

/// where an update stands, from the check to the relaunch
enum UpdateFlow: Equatable {
    case idle, checking, upToDate
    case available(String)
    /// nil until the server says how much is coming
    case downloading(Double?)
    case preparing(Double)
    case ready(String)
    case installing
    case failed(String)
    /// this copy runs from a read-only place no update can replace
    case misplaced(Misplacement)

    /// the press this state waits for, and the sidebar pill's words for it
    var offer: (symbol: String, title: String, pill: String)? {
        switch self {
        case .available: ("arrow.down", "Download", "Update Available")
        case .ready: ("arrow.clockwise", "Relaunch", "Relaunch to Update")
        case .failed: ("arrow.clockwise", "Try Again", "Update Failed")
        case .misplaced(.released): ("arrow.clockwise", "Relaunch", "Relaunch to Fix Updates")
        case .misplaced(.outside): ("folder", "Move", "Move to Applications")
        default: nil
        }
    }

    var title: String? {
        switch self {
        case .idle: nil
        case .checking: "Checking for updates"
        case .upToDate: "Up to date"
        case .available(let version): "Artemis \(version) available"
        case .downloading(let fraction): fraction.map { "Downloading \(Int($0 * 100))%" } ?? "Downloading"
        case .preparing: "Unpacking"
        case .ready(let version): "Artemis \(version) ready"
        case .installing: "Installing"
        case .failed: "Update failed"
        case .misplaced(.outside(nil)): "Not in Applications"
        case .misplaced(.outside): "Couldn't move Artemis"
        case .misplaced(.released): "Relaunch to turn updates back on"
        case .misplaced: "Updates are off"
        }
    }

    var symbol: String {
        if case .misplaced(.stuck) = self { return "exclamationmark.triangle" }
        return offer?.symbol ?? "arrow.down"
    }

    /// the share of the one bar the download fills; unpacking fills the rest
    static let downloadShare = 0.7

    /// how far along from the download's start to ready, while there is an amount to show; it never goes back
    var progress: Double? {
        switch self {
        case .downloading(let fraction): (fraction ?? 0) * Self.downloadShare
        case .preparing(let fraction): Self.downloadShare + min(1, max(0, fraction)) * (1 - Self.downloadShare)
        default: nil
        }
    }

    var isBusy: Bool { self == .checking || self == .installing || progress != nil }

    /// what an animation keys on: every state but a bar's progress, which changes many times a second
    var phase: UpdateFlow? { progress == nil ? self : nil }

    /// worth the sidebar's pill: a press it waits for, or an update on its way
    var showsPill: Bool {
        if case .misplaced = self { return true }
        return offer != nil || isBusy && self != .checking
    }
}

enum Misplacement: Equatable {
    /// the real copy, in Applications and free of its quarantine: its next launch runs in place
    case released(URL)
    /// on a disk image or in a folder like Downloads, with why the last move there failed
    case outside(String?)
    case stuck(String)

    var info: String {
        switch self {
        case .released:
            "macOS was opening Artemis from a read-only copy, which updates can't replace. That's fixed, and updates work again once you relaunch."
        case .outside:
            "Artemis can only update from the Applications folder. Move puts a copy there and opens it. Your download stays where it is."
        case .stuck(let why): why
        }
    }

    static let unknown =
        "Artemis can't update from where macOS opened it. Quit it, then drag it into Applications in Finder. If it's already there, drag it out and back in."
    static let altered = "This copy of Artemis is damaged or has been changed, so it can't update. Download it again from artemisbrowser.app."
    static let refused =
        "Your account can't change the copy of Artemis in Applications, so it can't update. An administrator of this Mac can replace it with a new download."
}

/// Sparkle behind Artemis's own update UI, for builds that carry a feed; a build
/// without one never updates itself. Scheduled updates download quietly and wait
/// as `.ready`: nothing opens over browsing on its own.
@Observable
final class Updates: NSObject {
    static let shared = Updates()
    /// "beta" adds the beta channel, "nightly" adds beta and nightly; anything else is release only
    static let channelKey = "updateChannel"
    /// the channel tools/release.sh built this for; nil for a local build
    nonisolated static let buildChannel = (Bundle.main.object(forInfoDictionaryKey: "ArtemisChannel") as? String)
        .flatMap { ["release", "beta", "nightly"].contains($0) ? $0 : nil }
    /// the commit this was built from, without deploy.sh's "-dirty"
    static let buildCommit: String? = {
        let hex = (Bundle.main.object(forInfoDictionaryKey: "ArtemisGitSHA") as? String ?? "")
            .prefix { "0123456789abcdef".contains($0) }
        return hex.count >= 7 ? String(hex) : nil
    }()
    /// the running version as "1.1.0 Beta"; the channel is named only off Release
    static let running: String = {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        return short + (buildChannel.flatMap { $0 == "release" ? nil : " \($0.capitalized)" } ?? "")
    }()

    /// `-previewUpdate ready` at launch: that state with nothing behind it, to see how it looks;
    /// a fraction is a download that far along, `play` one that runs to ready over and over.
    /// Only a launch argument counts, never a value saved in the defaults.
    static var preview: String? { argument("previewUpdate") }
    private static func argument(_ key: String) -> String? {
        UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[key] as? String
    }

    /// the appcast channel of the update on offer: nil for Release, else "beta" or "nightly";
    /// `-previewUpdateChannel beta` poses one
    private(set) var channel = Updates.argument("previewUpdateChannel")
    /// the icon whose colour fills the bar for an update from `channel`
    static func tint(for channel: String?) -> AppIconChoice {
        switch channel {
        case "beta": .betelgeuse
        case "nightly": .nebula
        default: .rigel
        }
    }
    var tint: Color { Self.tint(for: channel).glyph.base }

    private(set) var flow: UpdateFlow =
        switch Updates.preview {
        case "checking": .checking
        case "uptodate": .upToDate
        case "available": .available("1.2.0")
        case "downloading": .downloading(0.42)
        case "ready": .ready("1.2.0")
        case "failed": .failed("The update could not be downloaded.")
        case "released": .misplaced(.released(Bundle.main.bundleURL))
        case "outside": .misplaced(.outside(nil))
        case "stuck": .misplaced(.stuck(Misplacement.unknown))
        case let fraction?: Double(fraction).map { UpdateFlow.downloading($0) } ?? .idle
        default: .idle
        }
    {
        didSet {
            debugLog("update: \(flow)")
            guard oldValue.progress != nil, case .ready = flow else { return }
            let now = Date.now
            finishing = now
            Task {
                try? await Task.sleep(for: .seconds(Self.finish))
                if finishing == now { finishing = nil }
                if restartsWhenReady, reply != nil { act() }
            }
        }
    }
    /// when a download that was showing turned ready, for the `finish` seconds its bar plays that out
    private(set) var finishing: Date?
    static let finish = 0.9
    /// the bar while there is one to draw: the flow's progress, or full while a finish plays out
    var bar: (progress: Double, finishing: Bool)? {
        let finishing = !Motion.reduceMotion && self.finishing != nil
        return flow.progress.map { ($0, finishing) } ?? (finishing ? (1, true) : nil)
    }
    /// Sparkle's open question behind `.available`, and behind a `.ready` the user downloaded
    @ObservationIgnored private var reply: ((SPUUserUpdateChoice) -> Void)?
    /// installs the quietly downloaded update; does nothing once its session ends
    @ObservationIgnored private var install: (() -> Void)?
    /// Update & restart was pressed on the offer that stands: its download relaunches once its finish has played
    @ObservationIgnored private var restartsWhenReady = false
    @ObservationIgnored private var updater: SPUUpdater?
    /// watches the session a check waits behind, until it has closed
    @ObservationIgnored private var sessionEnd: NSKeyValueObservation?
    @ObservationIgnored private var version = ""
    @ObservationIgnored private var expected: UInt64 = 0
    @ObservationIgnored private var received: UInt64 = 0

    /// fixed by the build, so the menu knows before the updater starts
    let isEnabled = !((Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String) ?? "").isEmpty
    #if ARTEMIS_LAB
        func pose(_ state: UpdateFlow) { flow = state }
        func pose(updater posed: SPUUpdater?) { updater = posed }
    #endif

    var checksAutomatically: Bool {
        get {
            access(keyPath: \.checksAutomatically)
            return updater?.automaticallyChecksForUpdates ?? false
        }
        set { withMutation(keyPath: \.checksAutomatically) { updater?.automaticallyChecksForUpdates = newValue } }
    }

    /// off, a scheduled check stops at `.available` and waits for a press
    var installsAutomatically: Bool {
        get {
            access(keyPath: \.installsAutomatically)
            return updater?.automaticallyDownloadsUpdates ?? false
        }
        set { withMutation(keyPath: \.installsAutomatically) { updater?.automaticallyDownloadsUpdates = newValue } }
    }

    func start() {
        if let preview = Self.preview {
            if preview == "play" { play() }
            return
        }
        guard isEnabled else { return }
        Task {
            if let misplaced = await Self.misplacement(of: Bundle.main.bundleURL) { return flow = .misplaced(misplaced) }
            let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
            do {
                try updater.start()
                self.updater = updater
                if case .failed = flow { check() }
            } catch {
                debugLog("updater did not start: \(error)")
                flow = .failed(error.localizedDescription)
            }
        }
    }

    /// where an update can replace a copy; a self-test names its own folders
    nonisolated(unsafe) static var applications = [
        URL(filePath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications"),
    ]

    /// nil for a copy an update can replace, its quarantine cleared so launchd runs Sparkle's installer
    @concurrent nonisolated static func misplacement(
        of app: URL, in folders: [URL] = applications, original: @Sendable (URL) -> URL? = Updates.original
    ) async -> Misplacement? {
        let isTranslocated = app.path.contains("/AppTranslocation/")
        guard isTranslocated || (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true else {
            _ = release(app)
            return nil
        }
        guard let real = isTranslocated ? original(app) : app else { return .stuck(Misplacement.unknown) }
        guard folders.contains(where: { real.path.hasPrefix($0.path + "/") }) else { return .outside(nil) }
        return switch release(real) {
        case nil: .released(real)
        case errSecSuccess?: .stuck(Misplacement.refused)
        default: .stuck(Misplacement.altered)
        }
    }

    /// where a translocated `app` really is, by Security's private lookup; nil when it can't tell
    nonisolated static func original(of app: URL) -> URL? {
        typealias Lookup = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecTranslocateCreateOriginalPathForURL"),
            let real = unsafeBitCast(symbol, to: Lookup.self)(app as CFURL, nil)?.takeRetainedValue() as URL?,
            real.path != app.path, !real.path.contains("/AppTranslocation/")
        else { return nil }
        return real
    }

    /// `app`'s whole seal against this running app's designated requirement
    nonisolated static func seal(of app: URL) -> OSStatus {
        var running: SecCode?, me: SecStaticCode?, own: SecRequirement?, code: SecStaticCode?
        let flags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSRestrictSymlinks)
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
            SecCodeCopyStaticCode(running, [], &me) == errSecSuccess, let me,
            SecCodeCopyDesignatedRequirement(me, [], &own) == errSecSuccess, let own,
            SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code
        else { return errSecCSInternalError }
        return SecStaticCodeCheckValidity(code, flags, own)
    }

    /// nil once no file of `app` is quarantined; only a bundle whose seal checks out loses its quarantine.
    /// otherwise the seal's verdict: success when it holds but a file couldn't be changed
    nonisolated private static func release(_ app: URL) -> OSStatus? {
        let quarantine = "com.apple.quarantine"
        let files = [app] + (FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        let held = files.filter { getxattr($0.path, quarantine, nil, 0, 0, XATTR_NOFOLLOW) >= 0 }
        guard !held.isEmpty else { return nil }
        let verdict = seal(of: app)
        guard verdict == errSecSuccess else {
            debugLog("update: \(app.path) fails its seal (\(verdict)), quarantine kept on \(held.count) files")
            return verdict
        }
        let cleared = held.filter { removexattr($0.path, quarantine, XATTR_NOFOLLOW) == 0 }.count
        debugLog("update: quarantine cleared from \(cleared) of \(held.count) files")
        return cleared == held.count ? nil : errSecSuccess
    }

    enum Move: Equatable {
        case open(URL), failed(String)
    }

    /// a copy of `app` in the first of `folders` that takes one, checked before it gets its name. An Artemis
    /// already in either stays unless it is ours, older and not running; one as new is the copy to open
    @concurrent nonisolated static func move(
        _ app: URL, into folders: [URL] = applications,
        running: Set<URL> = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL }),
        build: @Sendable (URL) -> String = {
            NSDictionary(contentsOf: $0.appending(path: "Contents/Info.plist"))?["CFBundleVersion"] as? String ?? "0"
        },
        check: @Sendable (URL) -> OSStatus = Updates.seal
    ) async -> Move {
        let files = FileManager.default
        let places = folders.map { $0.appending(path: "Artemis.app") }
        let old = places.first { files.fileExists(atPath: $0.path) }
        if let old {
            guard check(old) == errSecSuccess else {
                return .failed("A different app called Artemis is already in Applications. Move it somewhere else, then try again.")
            }
            if SUStandardVersionComparator.default.compareVersion(build(old), toVersion: build(app)) != .orderedAscending {
                return release(old) == nil ? .open(old) : .failed(Misplacement.refused)
            }
            guard !running.contains(old.standardizedFileURL) else {
                return .failed("An older Artemis is open from Applications. Quit it, then try again.")
            }
        }
        if let home = folders.last { try? files.createDirectory(at: home, withIntermediateDirectories: true) }
        guard let place = old ?? places.first(where: { files.isWritableFile(atPath: $0.deletingLastPathComponent().path) }) else {
            return .failed("Your account can't add apps to Applications.")
        }
        let fresh = place.deletingLastPathComponent().appending(path: ".Artemis-\(UUID().uuidString).app")
        var isSpare = true
        defer { if isSpare { try? files.removeItem(at: fresh) } }
        do { try files.copyItem(at: app, to: fresh) } catch { return .failed("Artemis couldn't be copied: \(error.localizedDescription)") }
        guard check(fresh) == errSecSuccess, release(fresh) == nil else { return .failed(Misplacement.altered) }
        guard renamex_np(fresh.path, place.path, UInt32(old == nil ? RENAME_EXCL : RENAME_SWAP)) == 0 else {
            return .failed("Artemis couldn't be moved into Applications: \(String(cString: strerror(errno))).")
        }
        // after a swap the old copy waits under `fresh`'s name until the new one checks out in place
        guard check(place) == errSecSuccess else {
            if old == nil {
                try? files.removeItem(at: place)
            } else {
                isSpare = renamex_np(fresh.path, place.path, UInt32(RENAME_SWAP)) == 0
            }
            return .failed(Misplacement.altered)
        }
        return .open(place)
    }

    /// quits, then opens `app` once this process is gone; `terminate` returns only from a cancelled quit
    private func relaunch(into app: URL) {
        let waiter = Process()
        waiter.executableURL = URL(filePath: "/bin/sh")
        waiter.arguments = ["-c", "while kill -0 $1 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$2\"", "sh", "\(getpid())", app.path]
        flow = .installing
        do {
            try waiter.run()
            NSApp.terminate(nil)
            waiter.terminate()
        } catch { debugLog("update: no relaunch: \(error)") }
        flow = .misplaced(.released(app))
    }

    private func play() {
        Task {
            while true {
                for percent in 0...100 {
                    flow = percent < 70 ? .downloading(Double(percent) / 70) : .preparing(Double(percent - 70) / 30)
                    try? await Task.sleep(for: .milliseconds(30))
                }
                flow = .ready("1.2.0")
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// the press an offer waits for: download it, or relaunch into it; with no offer, a check
    func act() {
        switch flow {
        case .misplaced(.released(let app)): return relaunch(into: app)
        case .misplaced(.outside):
            flow = .installing
            Task {
                switch await Self.move(Bundle.main.bundleURL) {
                case .open(let app): relaunch(into: app)
                case .failed(let why):
                    flow = .misplaced(.outside(why))
                    SettingsView.open(.about)
                }
            }
            return
        case .misplaced: return SettingsView.open(.about)
        default: break
        }
        if let install { return install() }
        if let reply {
            self.reply = nil
            return reply(.install)
        }
        check()
    }

    /// the update waits for the next quit, or for a press that asks again
    func quitCancelled() {
        if flow == .installing { flow = .ready(version) }
    }

    /// one press for the whole way: download if need be, then relaunch into it
    func updateAndRestart() {
        restartsWhenReady = true
        act()
    }

    /// the menu's check: About shows how it goes, and an offer already there keeps waiting for its own press
    func checkNow() {
        SettingsView.open(.about)
        check()
    }

    /// Sparkle takes no check while a session is open: one in the background shows as checking, and its end asks again
    private func check() {
        switch flow {
        case .failed where updater == nil: start()
        case .idle, .upToDate, .failed:
            guard let updater else { return }
            guard updater.sessionInProgress else { return updater.checkForUpdates() }
            flow = .checking
            sessionEnd = updater.observe(\.sessionInProgress) { [weak self] _, _ in
                DispatchQueue.main.async { self?.sessionChanged() }
            }
        default: break
        }
    }

    /// Sparkle closes a session that only looked for an update to resume without telling its delegate:
    /// a check still waiting once the watched session has closed is asked here
    private func sessionChanged() {
        guard updater?.sessionInProgress != true else { return }
        sessionEnd = nil
        guard flow == .checking else { return }
        flow = .idle
        check()
    }

    /// a background check, so leaving or joining Beta doesn't wait for the next schedule
    func channelChanged() {
        guard let updater, !updater.sessionInProgress else { return }
        updater.checkForUpdatesInBackground()
    }

    /// Sparkle's found update in plain values, which the self-test can pose
    func offer(_ version: String, channel: String?, downloaded: Bool, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        self.version = version
        self.channel = channel
        self.reply = reply
        restartsWhenReady = false
        flow = downloaded ? .ready(version) : .available(version)
    }
}

extension Updates: @preconcurrency SPUUpdaterDelegate {
    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        switch UserDefaults.standard.string(forKey: Self.channelKey) {
        case "nightly": ["beta", "nightly"]
        case "beta": ["beta"]
        default: []
        }
    }

    func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock: @escaping () -> Void
    ) -> Bool {
        install = immediateInstallationBlock
        WhatsNew.remember(build: item.versionString, notes: item.itemDescription)
        flow = .ready(item.displayVersionString)
        debugLog("update ready: \(item.displayVersionString) (\(item.versionString))")
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if let error = error as NSError?, error.code != Int(SUError.noUpdateError.rawValue) { debugLog("update check failed: \(error)") }
        let waited = flow == .checking && updateCheck == .updatesInBackground
        dismissUpdateInstallation()
        if waited { check() }
    }
}

extension Updates: @preconcurrency SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        flow = .checking
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        WhatsNew.remember(build: appcastItem.versionString, notes: appcastItem.itemDescription)
        offer(appcastItem.displayVersionString, channel: appcastItem.channel, downloaded: state.stage != .notDownloaded, reply: reply)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        flow = .upToDate
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        flow = .failed(error.localizedDescription)
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        (expected, received) = (0, 0)
        flow = .downloading(nil)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expected = expectedContentLength
    }

    /// in whole percents, so the bar redraws only when it moves; the server's length can fall short of the data
    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        let next = UpdateFlow.downloading(
            expected > 0 ? min((Double(received) / Double(expected) * 100).rounded() / 100, 1) : nil)
        if next != flow { flow = next }
    }

    func showDownloadDidStartExtractingUpdate() {
        flow = .preparing(0)
    }

    /// in whole percents, as the download is
    func showExtractionReceivedProgress(_ progress: Double) {
        let next = UpdateFlow.preparing((progress * 100).rounded() / 100)
        if next != flow { flow = next }
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        self.reply = reply
        flow = .ready(version)
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void
    ) {
        flow = .installing
        if !applicationTerminated { install = retryTerminatingApplication }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    /// the session is over: its reply and install block are dead, and only its verdict stays up
    func dismissUpdateInstallation() {
        reply = nil
        install = nil
        restartsWhenReady = false
        switch flow {
        case .upToDate, .failed: break
        default: flow = .idle
        }
    }
}

/// the sidebar footer's word on an update under way; Updates.act does the rest
struct UpdatePill: View {
    @Environment(\.chromeInk) private var ink
    private var flow: UpdateFlow { Updates.shared.flow }

    var body: some View {
        if flow.showsPill {
            Button { Updates.shared.act() } label: {
                Label(flow.offer?.pill ?? flow.title ?? "", systemImage: flow.symbol)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(ink.opacity(0.9))
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .background {
                        Group {
                            if let bar = Updates.shared.bar {
                                UpdateBar(progress: bar.progress, finishing: bar.finishing, tint: Updates.shared.tint, gap: 4, ink: ink)
                                    .transition(.opacity)
                            }
                        }
                        .animation(Motion.fade, value: Updates.shared.bar == nil)
                    }
                    .chromeGlass(in: .capsule, interactive: true)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .tooltip(flow.title ?? "")
            .transition(Motion.grow(from: 0.95))
            .animation(Motion.hover, value: flow.phase)
        }
    }
}

/// the Settings toolbar's trailing word on the updater: the running version, or the update on its way
struct UpdateStatus: View {
    private var flow: UpdateFlow { Updates.shared.flow }

    /// the toolbar's capsule is 36pt tall and hugs its item: the bar is half that, a quarter clear on all four sides
    fileprivate static let bar = CGSize(width: 120, height: 18)
    fileprivate static let gap = bar.height / 2

    var body: some View {
        Group {
            if let bar = Updates.shared.bar {
                Color.clear
                    .frame(width: Self.bar.width, height: Self.bar.height)
                    // the tooltip's words become this element's label
                    .accessibilityElement()
                    .padding(Self.gap)
                    .background { UpdateBar(progress: bar.progress, finishing: bar.finishing, tint: Updates.shared.tint) }
                    .tooltip(flow.title ?? "")
            } else {
                // the mark stands as tall as the bar and the row keeps the bar's gap from the capsule's ends
                HStack(spacing: 6) {
                    Group {
                        switch flow {
                        case .checking, .installing:
                            // a small spinner is 16pt
                            ProgressView().controlSize(.small).scaleEffect(Self.bar.height / 16)
                                .frame(width: Self.bar.height, height: Self.bar.height)
                        case .upToDate: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        case .available, .ready: Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
                        case .failed, .misplaced: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        default: EmptyView()
                        }
                    }
                    .font(.system(size: Self.bar.height))
                    // less the symbols' own side bearing
                    .padding(.leading, -1)
                    Text(flow.title ?? "Artemis \(Updates.running)")
                }
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, Self.gap)
            }
        }
        .animation(Motion.hover, value: flow.phase)
        .animation(Motion.fade, value: Updates.shared.bar == nil)
    }
}

/// About's toolbar press for an update on offer, laid out as `UpdateStatus` is
struct UpdateRestart: View {
    private var press: (symbol: String, title: String) {
        switch Updates.shared.flow {
        case .failed: ("arrow.clockwise.circle.fill", "Try Again")
        case .misplaced(.released): ("arrow.clockwise.circle.fill", "Relaunch")
        case .misplaced: ("folder.circle.fill", "Move to Applications")
        default: ("arrow.down.circle.fill", "Update & restart")
        }
    }

    var body: some View {
        Button { Updates.shared.updateAndRestart() } label: {
            HStack(spacing: 6) {
                Image(systemName: press.symbol)
                    .font(.system(size: UpdateStatus.bar.height))
                    .padding(.leading, -1)
                Text(press.title)
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(.tint)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, UpdateStatus.gap)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

/// the update bar drawn as layers the render server animates, so nothing here runs per frame
struct UpdateBar: NSViewRepresentable {
    var progress: Double
    var finishing: Bool
    /// the fill and the finish's dots
    var tint: Color
    /// clear room between the bar and the glass round it, on every side
    var gap = UpdateStatus.gap
    /// the chrome's ink, for words over the bar: the tint then draws see-through; nil draws it solid
    var ink: Color?

    func makeNSView(context: Context) -> Layers { Layers(gap: gap) }
    func updateNSView(_ view: Layers, context: Context) {
        view.given = ink.map { NSColor($0).cgColor }
        view.tint = NSColor(tint).cgColor
        view.show(progress, finishing: finishing)
    }

    final class Layers: NSView {
        private let gap: CGFloat
        /// the view less `gap` on every side
        private var bar = CGSize.zero
        /// the light's half-lit point sits this far into its layer, all of it lit behind that; the layer ends dark
        private var lit: CGFloat { bar.width + 20 }
        private static let dot = stencil(CGSize(width: 2, height: 2)) { x, y in (1 - hypot(x - 1, y - 1)) * 3 }

        let capsule = CALayer()
        private let lens = CALayer(), glass = CALayer(), light = CALayer(), front = CALayer()
        let flood = CALayer()
        let dust = CAEmitterLayer()
        /// the finish's dots, each where it comes to rest
        let sparks = CALayer()
        /// the glass capsule the item fills: dust and sparks leave the bar but are never drawn past this
        let glassClip = CALayer()
        private var shown: (progress: Double, finishing: Bool)?
        /// the specks: `given`, else white on dark glass and the accent on light
        private var ink = CGColor.white
        var given: CGColor? {
            didSet { if given != oldValue { needsDisplay = true } }
        }
        var tint = CGColor.white {
            didSet { if tint != oldValue { needsDisplay = true } }
        }

        override var isFlipped: Bool { true }
        override var wantsUpdateLayer: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        init(gap: CGFloat) {
            self.gap = gap
            super.init(frame: .zero)
            wantsLayer = true
            glass.contentsScale = 3
            front.contentsScale = 3
            lens.mask = glass
            light.mask = front
            let mote = CAEmitterCell()
            mote.name = "mote"
            mote.contents = Self.dot
            mote.contentsScale = 3
            mote.birthRate = 14
            mote.lifetime = 0.7
            mote.lifetimeRange = 0.3
            mote.velocity = 26
            mote.velocityRange = 14
            mote.emissionRange = 0.2
            mote.scale = 0.3
            mote.scaleRange = 0.12
            mote.scaleSpeed = 0.15
            mote.alphaRange = 0.2
            mote.alphaSpeed = -0.25
            dust.emitterShape = .rectangle
            dust.emitterCells = [mote]
            lens.addSublayer(light)
            capsule.sublayers = [lens, flood]
            glassClip.masksToBounds = true
            glassClip.sublayers = [sparks, capsule, dust]
            layer?.addSublayer(glassClip)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            let bar = CGSize(width: max(0, size.width - 2 * gap), height: max(0, size.height - 2 * gap))
            guard bar != self.bar else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if bar.height != self.bar.height { cut(bar.height) }
            self.bar = bar
            let whole = CGRect(origin: .zero, size: bar)
            capsule.position = CGPoint(x: size.width / 2, y: size.height / 2)
            lens.frame = whole
            glass.frame = whole
            flood.position = CGPoint(x: bar.width / 2, y: bar.height / 2)
            for layer in [capsule, flood] {
                layer.bounds = whole
                layer.cornerRadius = bar.height / 2
            }
            light.bounds = CGRect(x: 0, y: 0, width: lit + bar.height * 1.1, height: bar.height)
            light.anchorPoint = CGPoint(x: lit / light.bounds.width, y: 0.5)
            light.position.y = bar.height / 2
            front.frame = light.bounds
            dust.frame = whole.offsetBy(dx: gap, dy: gap)
            dust.emitterSize = CGSize(width: bar.height * 2.8, height: bar.height * 1.3)
            glassClip.frame = CGRect(origin: .zero, size: size)
            glassClip.cornerRadius = size.height / 2
            reach(shown?.progress ?? 0, still: true)
            // a bar that turned up finishing plays it once it has a size
            if shown?.finishing == true, sparks.sublayers == nil, !Motion.reduceMotion { finish() }
            CATransaction.commit()
        }

        /// the glass and front masks for a bar this tall; both stretch along the bar, so no width redraws them
        private func cut(_ high: CGFloat) {
            let radius = high / 2
            // the capsule the light shows through, dimmer at the rim
            glass.contents = Self.stencil(CGSize(width: high + 1, height: high)) { x, y in
                let inside = radius - hypot(min(max(x, radius), radius + 1) - x, y - radius)
                let rise = min(1, inside / 1.8)
                return min(1, inside * 3) * (1 - 0.15 * (1 - rise * rise * (3 - 2 * rise)))
            }
            glass.contentsCenter = CGRect(x: radius / (high + 1), y: 0, width: 1 / (high + 1), height: 1)
            // alpha across the light's front, half lit at `behind`; the rows nearer the rim trail the middle one
            let behind = high * 4, wide = behind + high * 1.1
            front.contents = Self.stencil(CGSize(width: wide, height: high)) { x, y in
                let row = (y - radius) / radius
                return 1.03 / (1 + exp(((x - behind) / high + 0.25 * row * row) / 0.2))
            }
            front.contentsCenter = CGRect(x: 0, y: 0, width: 1 / (wide * 3), height: 1)
        }

        override func updateLayer() {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ink = given ?? (dark ? .white : NSColor.controlAccentColor.cgColor)
            capsule.backgroundColor = given?.copy(alpha: 0.08) ?? NSColor.labelColor.withAlphaComponent(0.12).cgColor
            // dark ink means a light backdrop: light and flood thin by one factor, so the bar's ends still match
            let thin: CGFloat = given.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB)?.brightnessComponent }.map { $0 < 0.5 ? 0.4 : 1 } ?? 1
            light.backgroundColor = given == nil ? tint : tint.copy(alpha: 0.6 * thin)
            // the full light under its flood, drawn as one layer
            flood.backgroundColor = given == nil ? tint : tint.copy(alpha: 0.85 * thin)
            dust.setValue(ink.copy(alpha: 0.3), forKeyPath: "emitterCells.mote.color")
        }

        func show(_ progress: Double, finishing: Bool) {
            let calm = Motion.reduceMotion
            let part = min(1, max(0, progress)), full = part >= 1
            let spread = 0.6 + 1.5 * part * part, lean = 0.72 - 1.15 * part
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let still = calm || shown == nil
            glide(light, "transform", to: CATransform3DMakeAffineTransform(CGAffineTransform(a: spread, b: 0, c: lean, d: 1, tx: 0, ty: 0)), still: still)
            reach(part, still: still)
            // dust falls only while the front moves, so a stalled bar asks for no frames
            let moving = !still && !full && part != shown.map({ min(1, max(0, $0.progress)) })
            dust.birthRate = moving ? 1 : 0
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(rest), object: nil)
            if moving { perform(#selector(rest), with: nil, afterDelay: 0.5) }
            flood.opacity = full ? 1 : 0
            lens.opacity = full ? 0 : 1
            if finishing != (shown?.finishing ?? false) {
                sparks.sublayers = nil
                // the dots' outline needs the bar's size: NaN positions raise inside SwiftUI's update
                if finishing, !calm, bar.height > 0 { finish() }
            }
            CATransaction.commit()
            shown = (progress, finishing)
        }

        @objc private func rest() { dust.birthRate = 0 }

        /// the light's edge and the dust it sheds, `part` of the way along the bar
        private func reach(_ part: Double, still: Bool) {
            let edge = bar.width * min(1, max(0, part))
            glide(light, "position.x", to: edge, still: still)
            glide(dust, "emitterPosition", to: CGPoint(x: edge + bar.height * 1.1, y: bar.height / 2), still: still)
        }

        /// sets a layer's value, the layer moving to it at an even pace from where it shows now
        private func glide(_ layer: CALayer, _ key: String, to value: Any, still: Bool) {
            if !still {
                let move = CABasicAnimation(keyPath: key)
                move.fromValue = (layer.presentation() ?? layer).value(forKeyPath: key)
                move.duration = 0.25
                layer.add(move, forKey: key)
            }
            layer.setValue(value, forKeyPath: key)
        }

        /// dots leave the bar's outline all round, slow to a stop and fade
        private func finish() {
            for dot in 0..<80 {
                let (from, out) = outline((Double(dot) + Self.unit(dot, 7)) / 80)
                let far = Self.unit(dot, 8), size = 0.3 + 1.5 * Self.unit(dot, 9)
                let reach = (gap - size / 2) * (0.16 + 0.73 * far * far)
                let spark = CALayer()
                spark.bounds.size = CGSize(width: size, height: size)
                spark.cornerRadius = size / 2
                spark.position = CGPoint(x: from.x + out.dx * reach, y: from.y + out.dy * reach)
                spark.opacity = 0
                spark.backgroundColor =
                    switch dot % 8 {
                    case 0: CGColor(red: 1, green: 0.82, blue: 0.62, alpha: 1)
                    case 1: CGColor(red: 0.76, green: 0.7, blue: 1, alpha: 1)
                    default: tint
                    }
                let fly = CABasicAnimation(keyPath: "position")
                fly.fromValue = from
                fly.timingFunction = CAMediaTimingFunction(controlPoints: 0.05, 0.9, 0.15, 1)
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                let peak = 0.3 + 0.55 * Self.unit(dot, 10)
                fade.values = [peak, peak * 0.5, peak * 0.4, 0]
                fade.keyTimes = [0, 0.25, 0.55, 1]
                let both = CAAnimationGroup()
                both.animations = [fly, fade]
                both.duration = Updates.finish * (0.5 + 0.5 * Self.unit(dot, 11))
                spark.add(both, forKey: nil)
                sparks.addSublayer(spark)
            }
        }

        /// a point on the bar's outline in the view's space and the way out from it, `along` going once round
        private func outline(_ along: Double) -> (CGPoint, CGVector) {
            let radius = bar.height / 2, straight = bar.width - bar.height
            // half a lap is the top's straight and the trailing end's turn; the other half is that turned round
            let half = straight + .pi * radius
            let far = along >= 0.5, run = (far ? along - 0.5 : along) * 2 * half
            let angle = -Double.pi / 2 + max(0, run - straight) / radius
            let out = CGVector(dx: cos(angle), dy: sin(angle))
            let point = CGPoint(x: min(run, straight) - straight / 2 + out.dx * radius, y: out.dy * radius)
            let sign: Double = far ? -1 : 1
            return (
                CGPoint(x: gap + bar.width / 2 + sign * point.x, y: gap + radius + sign * point.y),
                CGVector(dx: sign * out.dx, dy: sign * out.dy)
            )
        }

        /// a fixed value in 0..<1 for a seed and a purpose
        private static func unit(_ seed: Int, _ salt: UInt32) -> Double {
            var x = UInt32(truncatingIfNeeded: seed) &* 2_654_435_761 ^ salt &* 0x9E37_79B9
            x ^= x >> 15
            x = x &* 0x2C1B_3C6D
            x ^= x >> 12
            return Double(x % 10_000) / 10_000
        }

        /// a white picture `size` points big at 3x, its alpha at each point `alpha(x, y)`
        private static func stencil(_ size: CGSize, alpha: (Double, Double) -> Double) -> CGImage {
            let wide = Int(size.width * 3), high = Int(size.height * 3)
            var pixels = (0..<wide * high).flatMap { at -> [UInt8] in
                let value = alpha((Double(at % wide) + 0.5) / 3, (Double(at / wide) + 0.5) / 3)
                return [UInt8](repeating: UInt8(255 * min(1, max(0, value))), count: 4)
            }
            return pixels.withUnsafeMutableBytes {
                CGContext(
                    data: $0.baseAddress, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
            }
        }
    }
}
