// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import Compression
import CryptoKit
import Foundation
import Observation
import os

/// downloads a request in chunks up to `cap` bytes, cancelling immediately on task
/// cancellation, a rejected response, or byte overflow
nonisolated enum ChunkedDownload {
    enum Outcome: Sendable {
        case data(Data)
        case refused
        case unreachable
    }

    static func load(
        _ request: URLRequest,
        via session: URLSession,
        cap: Int,
        accept: @escaping @Sendable (URLResponse) -> Bool = { _ in true }
    ) async -> Outcome {
        let loader = Loader(cap: cap, accept: accept)
        let task = session.dataTask(with: request)
        task.delegate = loader
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                loader.start(task, continuation: continuation)
            }
        } onCancel: {
            loader.cancel()
        }
    }

    private nonisolated final class Loader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct State {
            var task: URLSessionDataTask?
            var continuation: CheckedContinuation<Outcome, Never>?
            var data = Data()
            var finished = false
            var cancelled = false
        }

        private let cap: Int
        private let accept: @Sendable (URLResponse) -> Bool
        private let state = OSAllocatedUnfairLock(initialState: State())

        init(cap: Int, accept: @escaping @Sendable (URLResponse) -> Bool) {
            self.cap = cap
            self.accept = accept
        }

        func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<Outcome, Never>) {
            let shouldResume = state.withLock { s -> Bool in
                if s.cancelled {
                    s.finished = true
                    return false
                }
                s.task = task
                s.continuation = continuation
                return true
            }
            if shouldResume {
                task.resume()
            } else {
                task.cancel()
                continuation.resume(returning: .unreachable)
            }
        }

        func cancel() {
            let (task, continuation) = state.withLock { s -> (URLSessionDataTask?, CheckedContinuation<Outcome, Never>?) in
                s.cancelled = true
                s.finished = true
                s.data = Data()
                let task = s.task
                let continuation = s.continuation
                s.task = nil
                s.continuation = nil
                return (task, continuation)
            }
            task?.cancel()
            continuation?.resume(returning: .unreachable)
        }

        private func finish(_ outcome: Outcome) {
            let continuation = state.withLock { s -> CheckedContinuation<Outcome, Never>? in
                s.finished = true
                s.task = nil
                s.data = Data()
                let continuation = s.continuation
                s.continuation = nil
                return continuation
            }
            continuation?.resume(returning: outcome)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            guard accept(response) else {
                completionHandler(.cancel)
                finish(.unreachable)
                return
            }
            let expected = response.expectedContentLength
            guard expected <= Int64(cap) else {
                completionHandler(.cancel)
                finish(.refused)
                return
            }
            if expected > 0 {
                state.withLock { s in
                    guard !s.finished else { return }
                    s.data.reserveCapacity(min(Int(expected), min(cap, 1 << 20)))
                }
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            let overflow = state.withLock { s -> CheckedContinuation<Outcome, Never>? in
                guard !s.finished else { return nil }
                if chunk.count > cap - s.data.count {
                    s.finished = true
                    s.task = nil
                    s.data = Data()
                    let continuation = s.continuation
                    s.continuation = nil
                    return continuation
                }
                s.data.append(chunk)
                return nil
            }
            if let overflow {
                dataTask.cancel()
                overflow.resume(returning: .refused)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let result = state.withLock { s -> (CheckedContinuation<Outcome, Never>, Outcome)? in
                guard let continuation = s.continuation else { return nil }
                s.finished = true
                s.task = nil
                s.continuation = nil
                let payload = s.data
                s.data = Data()
                return (continuation, error == nil ? .data(payload) : .unreachable)
            }
            if let (continuation, outcome) = result {
                continuation.resume(returning: outcome)
            }
        }
    }
}

/// a file an add-on fetches over HTTPS or from inside the app: at most `size` bytes, stored only when its SHA-256 matches
/// the pin. a pin with a `cdhash` is a zipped plug-in bundle, see `AddonPlugins`
nonisolated enum AddonDownload {
    struct Entry: Codable, Sendable, Equatable {
        let sha256: String
        let size: Int
        var cdhash: String? = nil
        /// the `artemisKitAPI` a plug-in was built against
        var kit: Int? = nil

        func matches(_ data: Data) -> Bool {
            data.count == size && SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    /// HTTPS; a lab build's test run may use plain loopback too
    private static func allowed(_ url: URL?) -> Bool {
        #if ARTEMIS_LAB
            if AppStorageLocation.isTestRun, url?.scheme == "http", url?.host == "127.0.0.1" { return true }
        #endif
        return url?.scheme == "https"
    }

    enum Failure: Error {
        /// nothing usable came: offline, timed out, or not served
        case unreachable
        /// something came that isn't what was pinned
        case refused
    }

    /// at most `cap` bytes within `limit`, from the web or from a file inside the sealed app
    @concurrent static func get(_ url: URL, cap: Int, within limit: Duration = .seconds(300)) async -> Data? {
        try? await load(url, cap: cap, within: limit).get()
    }

    @concurrent static func load(_ url: URL, cap: Int, within limit: Duration) async -> Result<Data, Failure> {
        if url.isFileURL {
            guard url.standardizedFileURL.path.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path + "/"),
                let data = try? Data(contentsOf: url)
            else { return .failure(.unreachable) }
            return data.count <= cap ? .success(data) : .failure(.refused)
        }
        guard allowed(url) else { return .failure(.unreachable) }
        let request = URLRequest(url: url)
        let download = Task { () -> Result<Data, Failure> in
            switch await ChunkedDownload.load(request, via: session, cap: cap, accept: { response in
                (response as? HTTPURLResponse)?.statusCode == 200 && allowed(response.url)
            }) {
            case .data(let data): .success(data)
            case .refused: .failure(.refused)
            case .unreachable: .failure(.unreachable)
            }
        }
        let timer = Task {
            try await Task.sleep(for: limit)
            download.cancel()
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await download.value
        } onCancel: {
            download.cancel()
        }
    }

    /// nil once `file` holds what `entry` pins
    @concurrent static func fetch(_ url: URL, _ entry: Entry, to file: URL, within limit: Duration = .seconds(300)) async -> Failure? {
        let data: Data
        switch await load(url, cap: entry.size, within: limit) {
        case .success(let got): data = got
        case .failure(let failure): return failure
        }
        guard entry.matches(data) else { return .refused }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: file, options: .atomic)) != nil ? nil : .unreachable
    }

    /// `zip` unpacked beside itself, then deleted: plain files and folders only, all under `root`, at most `cap` bytes
    @concurrent static func unzip(_ zip: URL, root: String, cap: Int = 64 << 20) async -> Bool {
        defer { try? FileManager.default.removeItem(at: zip) }
        guard let archive = try? Data(contentsOf: zip) else { return false }
        let bytes = [UInt8](archive)
        func number(_ at: Int, _ width: Int) -> Int? {
            guard at >= 0, at + width <= bytes.count else { return nil }
            return (0..<width).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        let ends = stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 0xFFFF), by: -1)
        guard let end = ends.first(where: { number($0, 4) == 0x0605_4b50 }), let count = number(end + 10, 2),
            var at = number(end + 16, 4)
        else { return false }
        /// raw DEFLATE that comes to exactly `size` bytes; never inflates past one byte more
        func inflate(_ packed: Data, _ size: Int) -> Data? {
            guard !packed.isEmpty else { return nil }
            var out = Data(count: size + 1)
            let made = out.withUnsafeMutableBytes { into in
                packed.withUnsafeBytes {
                    compression_decode_buffer(
                        into.baseAddress!.assumingMemoryBound(to: UInt8.self), size + 1,
                        $0.baseAddress!.assumingMemoryBound(to: UInt8.self), packed.count, nil, COMPRESSION_ZLIB)
                }
            }
            return made == size ? out.prefix(size) : nil
        }
        var total = 0
        for _ in 0..<count {
            guard number(at, 4) == 0x0201_4b50, let method = number(at + 10, 2), let packed = number(at + 20, 4),
                let size = number(at + 24, 4), let nameLength = number(at + 28, 2), let extra = number(at + 30, 2),
                let comment = number(at + 32, 2), let mode = number(at + 38, 4).map({ $0 >> 16 }), let local = number(at + 42, 4),
                at + 46 + nameLength <= bytes.count, let name = String(bytes: bytes[at + 46..<at + 46 + nameLength], encoding: .utf8),
                number(local, 4) == 0x0403_4b50, let localName = number(local + 26, 2), let localExtra = number(local + 28, 2)
            else { return false }
            at += 46 + nameLength + extra + comment
            let isFolder = name.hasSuffix("/")
            let parts = name.split(separator: "/", omittingEmptySubsequences: false).dropLast(isFolder ? 1 : 0)
            let kind = mode & 0xF000
            total += size
            guard parts.first.map(String.init) == root, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                kind == (isFolder ? 0x4000 : 0x8000) || kind == 0, total <= cap
            else { return false }
            // ditto's AppleDouble companions carry extended attributes only
            if parts.last?.hasPrefix("._") == true { continue }
            let target = zip.deletingLastPathComponent().appending(path: parts.joined(separator: "/"))
            if isFolder {
                guard (try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)) != nil else { return false }
                continue
            }
            let start = local + 30 + localName + localExtra
            guard start + packed <= bytes.count else { return false }
            let stored = Data(bytes[start..<start + packed])
            let data = method == 0 ? stored : method == 8 ? inflate(stored, size) : nil
            guard let data, data.count == size,
                (try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
                (try? data.write(to: target)) != nil,
                (try? FileManager.default.setAttributes([.posixPermissions: mode & 0o111 == 0 ? 0o644 : 0o755], ofItemAtPath: target.path))
                    != nil
            else { return false }
        }
        return true
    }
}

/// pins beyond the compiled ones, by add-on id then file name
nonisolated struct AddonCatalogue: Decodable, Sendable {
    let serial: Int
    /// the build channel a fetched catalogue was signed for
    var channel: String? = nil
    /// seconds since 1970 after which a newer catalogue should have replaced this one
    var expires: Double? = nil
    let addons: [String: [String: AddonDownload.Entry]]
    /// a JPEG per add-on id for the store, served as "<id>/screenshot-<first 8 of sha256>.jpg"
    var screenshots: [String: AddonDownload.Entry]? = nil
    /// an MP4 per add-on id for its settings page, served as "<id>/demo-<first 8 of sha256>.mp4"
    var videos: [String: AddonDownload.Entry]? = nil

    /// no plug-in in it needs a newer kit than this app's
    var fits: Bool { addons.values.allSatisfy { $0.values.allSatisfy { ($0.kit ?? 0) <= artemisKitAPI } } }

    /// a fetched or stored catalogue that doesn't say when it expires is past it; only the app's own may lack one
    var expired: Bool { expires.map { $0 <= Date().timeIntervalSince1970 } ?? true }
}

/// features installed on demand: files and plug-ins pinned in `manifest`, hidden until all are on disk
/// and match. removing one deletes its files, never the user's data
@MainActor @Observable
final class Addons {
    static let shared = Addons()

    nonisolated enum ID: String, CaseIterable {
        case boosts
        case devTools = "devtools"
        case webApps = "webapps"
        case intelligence
        case agent
        case capture
        case easels

        /// its code ships in the app, so adding it downloads nothing
        var isBuiltIn: Bool { self == .agent }

        /// those this build lists
        @MainActor static var offered: [ID] { allCases.filter { ($0 != .boosts || BoostInjection.offered) && ($0 != .easels || Updates.buildChannel == nil) && !Addons.withdrawn($0) } }
    }

    /// a starting set offered at setup
    enum Persona: CaseIterable {
        case developer, automator, assisted, minimalist

        var picks: Set<ID> {
            switch self {
            case .developer: [.devTools]
            case .automator: [.boosts]
            case .assisted: [.intelligence, .agent]
            case .minimalist: []
            }
        }
    }

    /// file name to entry, per add-on; tools/addons/<id>/build.sh prints these lines
    static var manifest: [ID: [String: AddonDownload.Entry]] = [
        .boosts: [
            "editor.js": .init(sha256: "47a9d6a6a0a22512f773efd6b74bad3938dede65a7fa9f18e0efd37d947bf4be", size: 538129)
        ]
    ]
    /// a fetched catalogue's pins whose files aren't all on disk, or whose plug-in isn't the build loaded this run;
    /// `manifest` stays in use until they can replace it
    static var pending: [ID: [String: AddonDownload.Entry]] = [:]
    /// the latest `expires` of any catalogue signed for this build
    static var freshUntil: Double?
    #if ARTEMIS_LAB
        /// ARTEMIS_ADDON_SITE, _CHANNEL and _KEY point a lab at a hosted catalogue as a release build of that channel
        private static let lab = ProcessInfo.processInfo.environment
        static var patience = Duration.seconds(300)
        static var base = lab["ARTEMIS_ADDON_SITE"].flatMap { URL(string: $0) } ?? site
        static var channel = lab["ARTEMIS_ADDON_CHANNEL"] ?? Updates.buildChannel
        static var catalogueURL = channel.map { base.appending(path: "catalogue-\($0).json") }
        static var catalogueKey = lab["ARTEMIS_ADDON_KEY"] ?? Bundle.main.object(forInfoDictionaryKey: "ArtemisAddonKey") as? String
    #else
        /// the longest one file's download may take
        static let patience = Duration.seconds(300)
        /// "<id>/<stem>-<first 8 of sha256>.<ext>" under this, unless the app carries the file in Resources/Addons
        static let base = site
        /// this channel's catalogue; its signature is at the same URL plus ".addonsig"
        static let catalogueURL = Updates.buildChannel.map { site.appending(path: "catalogue-\($0).json") }
        /// a key of its own, never the update key, so neither one can sign for the other
        static let catalogueKey = Bundle.main.object(forInfoDictionaryKey: "ArtemisAddonKey") as? String
        /// the channel a fetched catalogue must be signed for
        static let channel = Updates.buildChannel
    #endif
    static let signatureExtension = "addonsig"
    private static let site = URL(string: "https://artemisbrowser.app/addons/")!
    /// the serial of the newest catalogue ever accepted; nothing older is accepted again
    static let seenKey = "addonsCatalogueSerial"
    private(set) static var serial = 0
    #if ARTEMIS_LAB
        static func resetSerial(_ value: Int) { serial = value }
    #endif
    /// the owner's picks, apart from the files: an update that pins new files re-fetches, never removes
    static let addedKey = "addonsAdded"
    static let migratedKey = "addonsMigrated"
    static let builtInMigratedKey = "addonsMigratedBuiltIn"

    /// added, with every file on disk and matching
    private(set) var installed: Set<ID>
    /// Arc easel import is offered only in Fin's own build until a real Arc export has been tried against it
    var arcEaselImport = offersArcEaselImport(Updates.buildChannel)
    static func offersArcEaselImport(_ channel: String?) -> Bool { channel == nil }
    private(set) var installing: Set<ID> = []
    /// those whose last install or update couldn't finish
    private(set) var failed: Set<ID> = []
    /// of `failed`, those whose download came but didn't pass its check
    private(set) var refused: Set<ID> = []
    /// removed while installing: the install's result is thrown away when it ends
    @ObservationIgnored private var dropped: Set<ID> = []
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var hooks: [ID: [() -> Void]] = [:]
    /// fetched catalogue pictures that matched their pins, shown in place of the app's own
    private(set) var screenshots: [ID: NSImage] = [:]
    static var screenshotPins: [ID: AddonDownload.Entry] = [:]
    static var videoPins: [ID: AddonDownload.Entry] = [:]

    private init() {
        if let url = Bundle.main.url(forResource: "addons", withExtension: "json", subdirectory: "Addons"),
            let data = try? Data(contentsOf: url), let own = try? JSONDecoder().decode(AddonCatalogue.self, from: data)
        {
            Self.apply(own, staged: false)
        }
        Self.applyStored()
        if !AppStorageLocation.isTestRun { Self.migrate(existing: !Onboarding.isDue) }
        installed = Self.settled()
        check()
        Task(priority: .utility) { await loadScreenshots() }
    }

    /// the catalogue's picture of `id` once fetched, else the app's own; nil leaves the add-on's symbol
    func screenshot(_ id: ID) -> NSImage? { screenshots[id] ?? NSImage(named: "addon-\(id.rawValue)") }

    static func screenshotFile(_ id: ID, _ entry: AddonDownload.Entry) -> URL {
        AppStorageLocation.directory.appending(path: "Addons/screenshots/\(id.rawValue)-\(entry.sha256.prefix(16)).jpg")
    }

    static func videoFile(_ id: ID, _ entry: AddonDownload.Entry) -> URL {
        AppStorageLocation.directory.appending(path: "Addons/videos/\(id.rawValue)-\(entry.sha256.prefix(16)).mp4")
    }

    /// `id`'s pinned demo once it is on disk and matches its pin, fetched first when it isn't
    func video(_ id: ID) async -> URL? {
        guard let entry = Self.videoPins[id] else { return nil }
        let source = Self.base.appending(path: "\(id.rawValue)/demo-\(entry.sha256.prefix(8)).mp4")
        return await Self.pinned(entry, at: Self.videoFile(id, entry), from: source)
    }

    @concurrent private static func pinned(_ entry: AddonDownload.Entry, at file: URL, from source: URL) async -> URL? {
        if (try? Data(contentsOf: file)).map(entry.matches) == true { return file }
        return await AddonDownload.fetch(source, entry, to: file, within: .seconds(60)) == nil ? file : nil
    }

    /// the pinned pictures from disk, fetched first when `fetching`; pictures and demos no pin names are dropped
    func loadScreenshots(fetching: Bool = false) async {
        let pins = Self.screenshotPins
        var loaded: [ID: NSImage] = [:]
        for (id, entry) in pins {
            let file = Self.screenshotFile(id, entry)
            var data = try? Data(contentsOf: file)
            if data.map(entry.matches) != true {
                guard fetching else { continue }
                let source = Self.base.appending(path: "\(id.rawValue)/screenshot-\(entry.sha256.prefix(8)).jpg")
                guard await AddonDownload.fetch(source, entry, to: file, within: .seconds(60)) == nil else { continue }
                data = try? Data(contentsOf: file)
            }
            if let data, entry.matches(data), let image = NSImage(data: data) { loaded[id] = image }
        }
        screenshots = loaded
        let demos = Self.videoPins.map { Self.videoFile($0.key, $0.value) }
        let kept = Set((pins.map { Self.screenshotFile($0.key, $0.value) } + demos).map(\.lastPathComponent))
        for folder in ["screenshots", "videos"].map({ AppStorageLocation.directory.appending(path: "Addons/\($0)") }) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !kept.contains(name) {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
    }

    /// what the store shows: this channel's catalogue, then any picture it pins that isn't on disk
    func refreshStore() async {
        await refreshCatalogue()
        await loadScreenshots(fetching: true)
    }

    /// re-checks the added add-ons now and then every `interval`, in place of any earlier schedule
    func check(every interval: Duration = .seconds(6 * 3600)) {
        checking?.cancel()
        checking = Task {
            while !Task.isCancelled {
                await update()
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// the added add-ons whose files check out and whose plug-ins load; what an interrupted install or an old pin left goes
    static func settled() -> Set<ID> {
        for id in ID.allCases {
            if added.contains(id) { sweep(id) } else { try? FileManager.default.removeItem(at: folder(id)) }
        }
        return added.filter { verifiedAndLoaded($0) }
    }

    static var added: Set<ID> {
        get { Set((UserDefaults.standard.stringArray(forKey: addedKey) ?? []).compactMap(ID.init)) }
        set { UserDefaults.standard.set(newValue.map(\.rawValue).sorted(), forKey: addedKey) }
    }

    /// once: someone who used Artemis before add-ons keeps what moved out of the app,
    /// and the AI and web-app add-ons only where this Mac has used them
    static func migrate(existing: Bool) {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: migratedKey) {
            defaults.set(true, forKey: migratedKey)
            if existing { added.insert(.devTools) }
        }
        guard !defaults.bool(forKey: builtInMigratedKey) else { return }
        defaults.set(true, forKey: builtInMigratedKey)
        let own = Bundle.main.bundleIdentifier.flatMap(defaults.persistentDomain(forName:)) ?? [:]
        if (IntelligenceKeys.all + ["intelligenceEnabled"]).contains(where: { own[$0] as? Bool == true }) || !IntelligenceEngine.all.isEmpty { added.insert(.intelligence) }
        if defaults.bool(forKey: AgentTask.enabledKey) || defaults.bool(forKey: AgentBridge.enabledKey) { added.insert(.agent) }
        if !WebApps.shared.apps.isEmpty { added.insert(.webApps) }
    }

    /// the last catalogue fetched, when it is signed, newer than the one applied and no older than any seen; before it,
    /// each added add-on gets back the build still on disk that the catalogue kept in its name pins.
    /// past its date the last keeps only its withdrawals and the pins of added add-ons, and no pictures
    static func applyStored() {
        for id in ID.allCases where UserDefaults.standard.object(forKey: withdrawnKey(id)) != nil {
            apply(AddonCatalogue(serial: serial, addons: [id.rawValue: [:]]), staged: true)
        }
        guard let fetched = load(stored), fetched.serial > serial, fetched.serial >= UserDefaults.standard.integer(forKey: seenKey)
        else { return }
        let floor = serial
        for id in added {
            guard let lent = load(running(id)), lent.serial == UserDefaults.standard.object(forKey: runningKey(id)) as? Int,
                lent.serial > floor, lent.serial < fetched.serial, let files = lent.addons[id.rawValue], !files.isEmpty, usable(id, files)
            else { continue }
            apply(AddonCatalogue(serial: lent.serial, addons: [id.rawValue: files]), staged: true)
        }
        let inUse = fetched.addons.filter { key, files in files.isEmpty || ID(rawValue: key).map(added.contains) == true }
        apply(fetched.expired ? AddonCatalogue(serial: fetched.serial, expires: fetched.expires, addons: inUse) : fetched, staged: true)
    }

    private static func load(_ url: URL) -> AddonCatalogue? {
        guard let data = try? Data(contentsOf: url), let signature = try? Data(contentsOf: url.appendingPathExtension(signatureExtension))
        else { return nil }
        return signed(data, signature)
    }

    private static var stored: URL { AppStorageLocation.directory.appending(path: "Addons/catalogue.json") }
    /// the signed catalogue that pins the build `id` runs, valid only while `runningKey(id)` holds its serial
    private static func running(_ id: ID) -> URL { AppStorageLocation.directory.appending(path: "Addons/running-\(id.rawValue).json") }
    static func runningKey(_ id: ID) -> String { "AddonsRunning-\(id.rawValue)" }
    /// the serial of a withdrawal from a catalogue that wasn't kept; it holds at launch, and only a pin at or past it ends it
    static func withdrawnKey(_ id: ID) -> String { "AddonsWithdrawn-\(id.rawValue)" }

    static func signed(_ data: Data, _ signature: Data) -> AddonCatalogue? {
        guard let key = catalogueKey.flatMap({ Data(base64Encoded: $0) }),
            (try? Curve25519.Signing.PublicKey(rawRepresentation: key))?.isValidSignature(signature, for: data) == true
        else { return nil }
        let catalogue = try? JSONDecoder().decode(AddonCatalogue.self, from: data)
        return catalogue?.channel == channel ? catalogue : nil
    }

    /// a catalogue with no files for an add-on has taken it back: it turns off and is no longer offered
    static func withdrawn(_ id: ID) -> Bool { manifest[id]?.isEmpty == true }

    /// no catalogue has been seen that is still in date
    var stale: Bool { Self.freshUntil.map { $0 < Date().timeIntervalSince1970 } ?? false }

    /// an add-on keeps its pins when a file's name isn't plain or its plug-in needs a newer kit. `staged` pins come from
    /// a fetched catalogue: they pin plug-ins only, and wait in `pending` while the current pins work and they can't yet
    private static func apply(_ catalogue: AddonCatalogue, staged: Bool) {
        if let expires = catalogue.expires { freshUntil = max(freshUntil ?? 0, expires) }
        for (key, entry) in catalogue.screenshots ?? [:] where entry.size <= 1 << 21 {
            if let id = ID(rawValue: key) { screenshotPins[id] = entry }
        }
        for (key, entry) in catalogue.videos ?? [:] where entry.size <= 1 << 21 {
            if let id = ID(rawValue: key) { videoPins[id] = entry }
        }
        for (key, files) in catalogue.addons {
            guard let id = ID(rawValue: key), files != manifest[id], files.isEmpty || catalogue.serial >= UserDefaults.standard.integer(forKey: withdrawnKey(id)),
                !staged || files.values.allSatisfy({ $0.cdhash != nil }),
                files.allSatisfy({ name, entry in
                    !name.contains("/") && !name.hasPrefix(".") && (entry.kit ?? 0) <= artemisKitAPI
                })
            else { continue }
            if !files.isEmpty { UserDefaults.standard.removeObject(forKey: withdrawnKey(id)) }
            if staged, manifest[id]?.isEmpty == false, !usable(id, files) {
                pending[id] = files
            } else {
                (manifest[id], pending[id]) = (files, nil)
                // a withdrawn build is never lent back
                if files.isEmpty {
                    UserDefaults.standard.removeObject(forKey: runningKey(id))
                    [running(id), running(id).appendingPathExtension(signatureExtension)].forEach { try? FileManager.default.removeItem(at: $0) }
                }
            }
        }
        serial = catalogue.serial
    }

    /// every file is on disk and matches, and no other build of a plug-in is loaded
    private static func usable(_ id: ID, _ files: [String: AddonDownload.Entry]) -> Bool {
        files.allSatisfy { name, entry in
            present(id, name, entry) && entry.cdhash.map { AddonPlugins.shared.loadable(id, cdhash: $0) } ?? true
        }
    }

    /// this channel's catalogue, when it is signed, newer than any seen and for this kit
    private func refreshCatalogue() async {
        guard let url = Self.catalogueURL, let data = await AddonDownload.get(url, cap: 1 << 16, within: .seconds(15)),
            let sig = await AddonDownload.get(url.appendingPathExtension(Self.signatureExtension), cap: 1 << 10, within: .seconds(15)),
            let signature = Data(base64Encoded: String(decoding: sig, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
            let catalogue = Self.signed(data, signature)
        else { return }
        if let expires = catalogue.expires { Self.freshUntil = max(Self.freshUntil ?? 0, expires) }
        guard catalogue.serial > max(Self.serial, UserDefaults.standard.integer(forKey: Self.seenKey)) else { return }
        // past its date or for a newer kit, only its withdrawals count, each kept with its serial; the catalogue isn't kept
        guard !catalogue.expired, catalogue.fits else {
            let withdrawn = catalogue.addons.filter { $0.value.isEmpty }
            for id in withdrawn.keys.compactMap(ID.init(rawValue:)) {
                UserDefaults.standard.set(max(catalogue.serial, UserDefaults.standard.integer(forKey: Self.withdrawnKey(id))), forKey: Self.withdrawnKey(id))
            }
            return Self.apply(AddonCatalogue(serial: Self.serial, addons: withdrawn), staged: true)
        }
        try? FileManager.default.createDirectory(at: Self.stored.deletingLastPathComponent(), withIntermediateDirectories: true)
        // an added add-on running the stored catalogue's build keeps that catalogue, for a launch before its update lands
        if let old = try? Data(contentsOf: Self.stored),
            let oldSignature = try? Data(contentsOf: Self.stored.appendingPathExtension(Self.signatureExtension)),
            let named = Self.signed(old, oldSignature)
        {
            for id in Self.added where named.addons[id.rawValue].map({ !$0.isEmpty && $0 == Self.manifest[id] }) == true {
                try? oldSignature.write(to: Self.running(id).appendingPathExtension(Self.signatureExtension), options: .atomic)
                try? old.write(to: Self.running(id), options: .atomic)
                UserDefaults.standard.set(named.serial, forKey: Self.runningKey(id))
            }
        }
        guard (try? data.write(to: Self.stored, options: .atomic)) != nil,
            (try? signature.write(to: Self.stored.appendingPathExtension(Self.signatureExtension), options: .atomic)) != nil
        else { return }
        UserDefaults.standard.set(catalogue.serial, forKey: Self.seenKey)
        Self.apply(catalogue, staged: true)
    }

    /// `hook` runs on the main actor whenever `id` is installed, updated or removed
    func onChange(_ id: ID, _ hook: @escaping () -> Void) {
        hooks[id, default: []].append(hook)
    }

    static func folder(_ id: ID) -> URL {
        AppStorageLocation.directory.appending(path: "Addons/\(id.rawValue)", directoryHint: .isDirectory)
    }

    /// each pinned file has a folder named after its pin, so two builds sit side by side
    static func file(_ id: ID, _ name: String, _ entry: AddonDownload.Entry) -> URL {
        folder(id).appending(path: "\((entry.cdhash ?? entry.sha256).prefix(8))/\(name)")
    }

    /// "<stem>.zip" unpacks to "<stem>.bundle"
    static func bundle(_ id: ID, _ name: String, _ entry: AddonDownload.Entry) -> URL {
        file(id, name, entry).deletingPathExtension().appendingPathExtension("bundle")
    }

    /// a file's bytes, only while they match the manifest
    static func data(_ id: ID, _ name: String) -> Data? {
        guard let entry = manifest[id]?[name], entry.cdhash == nil, let data = try? Data(contentsOf: file(id, name, entry)),
            entry.matches(data)
        else { return nil }
        return data
    }

    private static func present(_ id: ID, _ name: String, _ entry: AddonDownload.Entry) -> Bool {
        if let cdhash = entry.cdhash { return AddonPlugins.valid(bundle(id, name, entry), cdhash: cdhash) }
        return (try? Data(contentsOf: file(id, name, entry))).map(entry.matches) == true
    }

    private static func verified(_ id: ID) -> Bool {
        guard let files = manifest[id] else { return id.isBuiltIn }
        return !files.isEmpty && files.allSatisfy { present(id, $0.key, $0.value) }
    }

    /// `verified`, with each plug-in's signature checked once, after every other file and right before any loads
    private static func verifiedAndLoaded(_ id: ID) -> Bool {
        guard let files = manifest[id] else { return id.isBuiltIn }
        let plugins = files.compactMap { name, entry in entry.cdhash.map { (bundle(id, name, entry), $0) } }
        return !files.isEmpty && files.allSatisfy { $0.value.cdhash != nil || present(id, $0.key, $0.value) }
            && plugins.allSatisfy { AddonPlugins.valid($0.0, cdhash: $0.1) }
            && plugins.allSatisfy { AddonPlugins.shared.load(id, $0.0, cdhash: $0.1) }
    }

    /// drops every folder of `id` that no current or pending pin names
    private static func sweep(_ id: ID) {
        let pins = [manifest[id], pending[id]].compactMap { $0 }.flatMap { $0.map { file(id, $0.key, $0.value) } }
        let kept = Set(pins.map { $0.deletingLastPathComponent().lastPathComponent })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder(id).path)) ?? [] where !kept.contains(name) {
            try? FileManager.default.removeItem(at: folder(id).appending(path: name))
        }
    }

    /// nil once every file of `files` is on disk. each is fetched, unpacked and checked in a folder of its own
    /// and only then takes its place
    private static func download(_ id: ID, _ files: [String: AddonDownload.Entry]) async -> AddonDownload.Failure? {
        for (name, entry) in files where !present(id, name, entry) {
            let file = URL(fileURLWithPath: name)
            let served = "\(file.deletingPathExtension().lastPathComponent)-\(entry.sha256.prefix(8)).\(file.pathExtension)"
            let source = Bundle.main.url(forResource: served, withExtension: nil, subdirectory: "Addons")
                ?? base.appending(path: "\(id.rawValue)/\(served)")
            let staging = folder(id).appending(path: ".staging-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: staging) }
            var ready = staging.appending(path: name)
            if let failure = await AddonDownload.fetch(source, entry, to: ready, within: patience) { return failure }
            if let cdhash = entry.cdhash {
                let zip = ready
                ready = staging.appending(path: bundle(id, name, entry).lastPathComponent)
                guard await AddonDownload.unzip(zip, root: ready.lastPathComponent), AddonPlugins.valid(ready, cdhash: cdhash, revocation: !source.isFileURL)
                else { return .refused }
            }
            let home = Self.file(id, name, entry).deletingLastPathComponent()
            try? FileManager.default.removeItem(at: home)
            guard (try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)) != nil,
                (try? FileManager.default.moveItem(at: ready, to: home.appending(path: ready.lastPathComponent))) != nil
            else { return .unreachable }
        }
        return nil
    }

    func install(_ id: ID) async {
        guard !installed.contains(id), !installing.contains(id) else { return }
        installing.insert(id)
        if !id.isBuiltIn { await refreshCatalogue() }
        installing.remove(id)
        guard dropped.remove(id) == nil, ID.offered.contains(id), await fetch(id) else { return }
        Self.added.insert(id)
    }

    /// re-checks every added add-on and re-fetches those whose files no longer match, as after an app update
    func update() async {
        if Self.added.contains(where: { !$0.isBuiltIn }) { await refreshCatalogue() }
        for id in installed where !Self.verified(id) {
            installed.remove(id)
            AddonPlugins.shared.stop(id)
            changed(id)
        }
        for id in ID.offered where Self.added.contains(id) && (!installed.contains(id) || Self.pending[id] != nil) {
            await fetch(id)
        }
    }

    func uninstall(_ id: ID) {
        Self.added.remove(id)
        guard !installing.contains(id) else {
            dropped.insert(id)
            return
        }
        AddonPlugins.shared.stop(id)
        try? FileManager.default.removeItem(at: Self.folder(id))
        installed.remove(id)
        forgive(id)
        changed(id)
    }

    /// true once `id` is installed, after any install or update of an added one on its way has ended
    func ready(_ id: ID) async -> Bool {
        if Self.added.contains(id), !installed.contains(id) { await fetch(id) }
        while installing.contains(id) { try? await Task.sleep(for: .milliseconds(100)) }
        return installed.contains(id)
    }

    /// drops `id`'s failure once it has been seen
    func forgive(_ id: ID) {
        failed.remove(id)
        refused.remove(id)
    }

    /// why `id`'s last install or update failed, for the person
    func failure(_ id: ID) -> String? {
        guard failed.contains(id) else { return nil }
        return refused.contains(id)
            ? "The download didn't pass its check, so it wasn't used. Try again later."
            : "Couldn't download it. Check your connection and try again."
    }

    /// pending pins take over once their files are on disk; a pending build that can't be fetched leaves the current one in use
    @discardableResult private func fetch(_ id: ID) async -> Bool {
        guard !installing.contains(id) else { return false }
        installing.insert(id)
        forgive(id)
        if let next = Self.pending[id], await Self.download(id, next) == nil, Self.pending[id] == next, Self.usable(id, next) {
            (Self.manifest[id], Self.pending[id]) = (next, nil)
        }
        let failure = await Self.download(id, Self.manifest[id] ?? [:])
        installing.remove(id)
        if dropped.remove(id) != nil {
            uninstall(id)
            return false
        }
        guard failure == nil, Self.verifiedAndLoaded(id) else {
            if !Self.added.contains(id) { try? FileManager.default.removeItem(at: Self.folder(id)) }
            failed.insert(id)
            if failure != .unreachable { refused.insert(id) }
            return false
        }
        Self.sweep(id)
        installed.insert(id)
        changed(id)
        return true
    }

    private func changed(_ id: ID) {
        for hook in hooks[id] ?? [] { hook() }
    }
}
