// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import WebKit

/// a single in-flight or completed download
@Observable
final class DownloadItem: NSObject, Identifiable {
    enum State {
        case downloading, finished, failed, cancelled
    }

    let id = UUID()
    private(set) var filename = "Download"
    private(set) var state: State = .downloading
    private(set) var fractionCompleted: Double = 0
    /// bytes so far, while the server hasn't said how many are coming
    private(set) var unsizedBytes: Int64?
    private(set) var destination: URL?
    private(set) var errorText: String?

    /// from an incognito window: shown as "Private download", never by name
    let isPrivate: Bool
    /// never started: the site's Downloads setting is Block
    let isBlocked: Bool

    @ObservationIgnored private var download: WKDownload?
    /// kept weakly so `isFrom(_:)` still matches finished or failed downloads after `download` is released
    @ObservationIgnored private weak var sourceWebView: WKWebView?
    /// an agent's download, saved here without a panel
    @ObservationIgnored let agentFolder: URL?
    func isFrom(_ webView: WKWebView) -> Bool { sourceWebView === webView }
    @ObservationIgnored private var progressObservation: NSKeyValueObservation?
    @ObservationIgnored private var bytesObservation: NSKeyValueObservation?
    /// the name the requester chose, over the one the response suggests
    @ObservationIgnored private let preferredFilename: String?
    /// where WebKit writes until the download finishes: `name.download`, so Finder,
    /// Spotlight and launchers never offer a half-written file under its real name
    @ObservationIgnored private var partial: URL?
    /// `destination` came from a save panel, which has already confirmed replacing a file there
    @ObservationIgnored private var replacesDestination = false

    init(download: WKDownload, filename: String? = nil, into agentFolder: URL? = nil) {
        self.download = download
        sourceWebView = download.webView
        preferredFilename = filename
        self.agentFolder = agentFolder
        isPrivate = download.webView.map { !$0.configuration.websiteDataStore.isPersistent } ?? false
        isBlocked = false
        super.init()
        download.delegate = self
        // whole percents only: every view showing progress redraws per update
        progressObservation = download.progress.observe(
            \.fractionCompleted, options: [.initial, .new]
        ) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            DispatchQueue.main.async {
                guard let self, self.state == .downloading else { return }
                guard fraction - self.fractionCompleted >= 0.01 || (fraction >= 1 && self.fractionCompleted < 1) else { return }
                self.fractionCompleted = fraction
            }
        }
        // whole MB only, for the same reason
        bytesObservation = download.progress.observe(\.completedUnitCount) { [weak self] progress, _ in
            let bytes = progress.completedUnitCount
            guard progress.totalUnitCount < 0 else { return }
            DispatchQueue.main.async {
                guard let self, self.state == .downloading else { return }
                guard bytes - (self.unsizedBytes ?? -(1 << 20)) >= 1 << 20 else { return }
                self.unsizedBytes = bytes
            }
        }
    }

    /// how far it has got: a percentage, or the bytes so far while the size is unknown
    var progressText: String {
        unsizedBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "\(Int(fractionCompleted * 100))%"
    }

    init(blocked filename: String, isPrivate: Bool) {
        if !filename.isEmpty { self.filename = filename }
        preferredFilename = nil
        agentFolder = nil
        self.isPrivate = isPrivate
        isBlocked = true
        state = .failed
        super.init()
    }

    /// a file the app wrote itself, such as the PDF viewer's save, or failed to write with `error`
    init(saved file: URL, isPrivate: Bool, error: Error? = nil) {
        filename = file.lastPathComponent
        destination = error == nil ? file : nil
        state = error == nil ? .finished : .failed
        fractionCompleted = error == nil ? 1 : 0
        errorText = error?.localizedDescription
        preferredFilename = nil
        agentFolder = nil
        self.isPrivate = isPrivate
        isBlocked = false
        super.init()
    }

    func cancel() {
        let active = download
        state = .cancelled
        finishLifecycle()
        active?.cancel()
        // the path stays known, so a finish WebKit already had in flight is deleted too
        if let partial { try? FileManager.default.removeItem(at: partial) }
        DownloadManager.shared.changed(self)
    }

    private func finishLifecycle() {
        progressObservation?.invalidate()
        progressObservation = nil
        bytesObservation?.invalidate()
        bytesObservation = nil
        download = nil
    }

    func open() {
        guard state == .finished, let destination else { return }
        NSWorkspace.shared.open(destination)
    }

    /// marks a finished download as a web download, as Safari does, so Gatekeeper
    /// checks an app inside it before it first runs. LaunchServices logs `source`
    /// in a database that outlives the file, so a private download passes none
    nonisolated static func quarantine(_ file: URL, from source: URL?) {
        var properties: [String: Any] = [
            kLSQuarantineAgentNameKey as String: "Artemis",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
        ]
        if let source { properties[kLSQuarantineDataURLKey as String] = source }
        var values = URLResourceValues()
        values.quarantineProperties = properties
        var file = file
        do { try file.setResourceValues(values) } catch { debugLog("download quarantine failed: \(error)") }
    }

    private func discardPartial() {
        if let partial { try? FileManager.default.removeItem(at: partial) }
        partial = nil
    }

    func revealInFinder() {
        guard let destination else { return }
        NSWorkspace.shared.activateFileViewerSelecting([destination])
    }

    /// moves a finished `partial` to `destination`, over a file already there when `replacing`, else to a
    /// numbered sibling, since another download may have taken the name meanwhile
    static func place(_ partial: URL, at destination: URL, replacing: Bool) throws -> URL {
        guard replacing, FileManager.default.fileExists(atPath: destination.path) else {
            let target = uniqueURL(for: destination)
            try FileManager.default.moveItem(at: partial, to: target)
            return target
        }
        return try FileManager.default.replaceItemAt(destination, withItemAt: partial) ?? destination
    }

    /// moves `partial` into `folder` as `name` or a numbered sibling, never over or through anything already
    /// there, and never into a folder that became a link
    private static func place(_ partial: URL, into folder: URL, as name: String) throws -> URL {
        let directory = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        for counter in 1...1000 {
            let candidate = counter == 1 ? name : ext.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(ext)"
            if renameatx_np(AT_FDCWD, partial.path, directory, candidate, UInt32(RENAME_EXCL)) == 0 {
                return folder.appendingPathComponent(candidate)
            }
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        throw POSIXError(.EEXIST)
    }

    private static let agentPartials = AppStorageLocation.directory.appendingPathComponent("Agent downloads", isDirectory: true)

    /// `url`, or a numbered sibling of it: never a name anything, even a dangling link, already has
    static func uniqueURL(for url: URL) -> URL {
        var candidate = url
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var counter = 2
        while (try? FileManager.default.attributesOfItem(atPath: candidate.path)) != nil {
            let name = ext.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(ext)"
            candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            counter += 1
        }
        return candidate
    }
}

// MARK: - WKDownloadDelegate

extension DownloadItem: WKDownloadDelegate {
    /// a cancelled save panel cancels the download. must stay the completion-handler form: WebKit
    /// never calls the async one
    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        if let agentFolder {
            let name = Self.plainName(preferredFilename ?? suggestedFilename)
            return start(at: Self.uniqueURL(for: agentFolder.appendingPathComponent(name)), download, completionHandler)
        }
        Self.chooseDestination(for: preferredFilename ?? suggestedFilename, in: download.webView?.window) {
            [weak self] url, picked in
            guard let self, state != .cancelled, let url else { return completionHandler(nil) }
            replacesDestination = picked
            start(at: url, download, completionHandler)
        }
    }

    /// one path component, shown as it is on one line: no separators, no bidi controls, which can show
    /// `gpj.command` as `dnammoc.jpg`, no line breaks pushing the extension off the label, no leading dot
    static func plainName(_ name: String) -> String {
        let shown = name.unicodeScalars.filter(isShown).map { $0 == "/" || $0 == ":" ? "_" : $0 }
        let plain = String(String.UnicodeScalarView(shown)).drop { $0 == "." }
        return plain.isEmpty ? "Download" : String(plain)
    }

    private static func isShown(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isBidiControl { return false }
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: return false
        default: return true
        }
    }

    /// a non-clashing name in the chosen folder, or where a save panel says when asking each time,
    /// `picked` then meaning the panel already confirmed replacing; nil when the panel is cancelled
    static func chooseDestination(
        for name: String, in window: NSWindow?, _ chosen: @escaping (URL?, _ picked: Bool) -> Void
    ) {
        let name = plainName(name)
        // a test run's downloads never land in a folder the user picked
        let folder = AppStorageLocation.isTestRun ? DownloadManager.defaultFolder : DownloadManager.folder
        guard DownloadManager.asksEachTime, !AppStorageLocation.isTestRun else {
            return chosen(uniqueURL(for: folder.appendingPathComponent(name)), false)
        }
        let panel = NSSavePanel()
        panel.directoryURL = folder
        panel.nameFieldStringValue = name
        let answered: (NSApplication.ModalResponse) -> Void = { chosen($0 == .OK ? panel.url : nil, true) }
        // a sheet on the page's window can't open behind it or on another Space
        if let window, window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: answered)
        } else {
            panel.begin(completionHandler: answered)
        }
    }

    private func start(at url: URL, _ download: WKDownload, _ completionHandler: @escaping (URL?) -> Void) {
        DownloadFlight.launch(filename: url.lastPathComponent, from: download.webView)

        filename = url.lastPathComponent
        destination = url
        // an agent's partial file sits where agents can't plant a link
        if agentFolder != nil {
            try? FileManager.default.createDirectory(at: Self.agentPartials, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let partial = agentFolder == nil
            ? Self.uniqueURL(for: url.appendingPathExtension("download"))
            : Self.agentPartials.appendingPathComponent("\(UUID().uuidString).download")
        self.partial = partial
        debugLog("download destination chosen: \(url.path)")
        completionHandler(partial)
    }

    /// an agent's download follows a redirect only to another http or https address
    func download(
        _ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        decisionHandler: @escaping (WKDownload.RedirectPolicy) -> Void
    ) {
        let web = ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "") && request.url?.host() != nil
        decisionHandler(agentFolder == nil || web ? .allow : .cancel)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard state != .cancelled else {
            finishLifecycle()
            return discardPartial()
        }
        if let partial, let destination {
            do {
                let target = try agentFolder.map { try Self.place(partial, into: $0, as: destination.lastPathComponent) }
                    ?? Self.place(partial, at: destination, replacing: replacesDestination)
                self.destination = target
                filename = target.lastPathComponent
            } catch {
                self.destination = partial
                filename = partial.lastPathComponent
                debugLog("download rename failed: \(error)")
            }
            if let final = self.destination {
                Self.quarantine(final, from: isPrivate ? nil : download.originalRequest?.url)
            }
            self.partial = nil
        }
        state = .finished
        finishLifecycle()
        DownloadManager.shared.changed(self)
        debugLog("download finished: \(filename)")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        debugLog("download FAILED: \(error as NSError) userInfo: \((error as NSError).userInfo)")
        discardPartial()
        finishLifecycle()
        guard state != .cancelled else { return }

        // a -999 we didn't ask for is WebKit dropping a duplicate of another download
        if (error as NSError).code == NSURLErrorCancelled {
            DownloadManager.shared.remove(self)
            return
        }

        state = .failed
        errorText = error.localizedDescription
        DownloadManager.shared.changed(self)
        // the description can name the file, so only the code is kept
        Diagnostics.record(
            area: "downloads",
            message: "download failed: \((error as NSError).domain) \((error as NSError).code)",
            level: .warning,
            inPrivate: isPrivate)
    }
}

/// owns all downloads for the app
@Observable
final class DownloadManager {
    static let shared = DownloadManager()
    /// a folder path the user picked; absent means `defaultFolder`
    static let folderKey = "downloadsFolder"
    static let asksEachTimeKey = "downloadsAskEachTime"

    /// ~/Downloads; a test run's sits in its data folder, as touching ~/Downloads can ask on the user's screen
    static let defaultFolder: URL = {
        guard AppStorageLocation.isTestRun else { return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }
        let folder = AppStorageLocation.file("Downloads")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// the picked folder while it is a writable directory, else `defaultFolder`
    static var folder: URL {
        var isDirectory: ObjCBool = false
        guard let path = UserDefaults.standard.string(forKey: folderKey), !path.isEmpty,
            FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
            FileManager.default.isWritableFile(atPath: path)
        else { return defaultFolder }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    static var asksEachTime: Bool { UserDefaults.standard.bool(forKey: asksEachTimeKey) }

    private(set) var items: [DownloadItem] = []

    var hasActiveDownloads: Bool {
        items.contains { $0.state == .downloading }
    }

    /// a download still running that this page started
    func isDownloading(from webView: WKWebView) -> Bool {
        items.contains { $0.state == .downloading && $0.isFrom(webView) }
    }

    /// what the sidebar's download pill shows: running and failed downloads, and
    /// finished ones for a few seconds
    private(set) var shelf: [DownloadItem] = []

    /// the share of everything on the shelf still running, of known size, that has arrived
    var fraction: Double {
        let running = shelf.filter { $0.state == .downloading && $0.unsizedBytes == nil }
        guard !running.isEmpty else { return shelf.contains { $0.state == .downloading } ? 0 : 1 }
        return running.map(\.fractionCompleted).reduce(0, +) / Double(running.count)
    }

    /// the shelf's progress: the share arrived, or the bytes so far while no running download has a known size
    var progressText: String {
        let running = shelf.filter { $0.state == .downloading }
        guard !running.isEmpty, running.allSatisfy({ $0.unsizedBytes != nil }) else { return "\(Int(fraction * 100))%" }
        return ByteCountFormatter.string(fromByteCount: running.compactMap(\.unsizedBytes).reduce(0, +), countStyle: .file)
    }

    func register(_ download: WKDownload, filename: String? = nil, into agentFolder: URL? = nil) {
        debugLog("download registered: \(download.originalRequest?.url?.absoluteString ?? "nil")")
        let item = DownloadItem(download: download, filename: filename, into: agentFolder)
        items.insert(item, at: 0)
        shelf.insert(item, at: 0)
        updateDock()
    }

    /// the PDF viewer's save: a file the page already holds, written where a download would go
    func save(_ data: Data, as name: String, from source: URL?, in webView: WKWebView) {
        let isPrivate = !webView.configuration.websiteDataStore.isPersistent
        DownloadItem.chooseDestination(for: name.isEmpty ? "Download" : name, in: webView.window) { [weak self] url, _ in
            guard let self, let url else { return }
            let source = isPrivate ? nil : source
            Task {
                // off main: a network or iCloud volume can take seconds
                let error = await Task.detached { () -> Error? in
                    do {
                        try data.write(to: url, options: .atomic)
                        DownloadItem.quarantine(url, from: source)
                        return nil
                    } catch { return error }
                }.value
                if error == nil { DownloadFlight.launch(filename: url.lastPathComponent, from: webView) }
                let item = DownloadItem(saved: url, isPrivate: isPrivate, error: error)
                self.items.insert(item, at: 0)
                self.shelf.insert(item, at: 0)
                self.changed(item)
            }
        }
    }

    /// a download the site's Block setting stopped, shown on the shelf as blocked
    func refuse(_ filename: String, isPrivate: Bool) {
        let item = DownloadItem(blocked: filename, isPrivate: isPrivate)
        items.insert(item, at: 0)
        shelf.insert(item, at: 0)
    }

    /// everything but what's still running, from the Library and the sidebar's shelf
    func clearFinished() {
        items.removeAll { $0.state != .downloading }
        shelf.removeAll { $0.state != .downloading }
    }

    func remove(_ item: DownloadItem) {
        items.removeAll { $0.id == item.id }
        dismiss(item)
    }

    func dismiss(_ item: DownloadItem) {
        shelf.removeAll { $0.id == item.id }
        updateDock()
    }

    /// a download finished, failed or was cancelled
    func changed(_ item: DownloadItem) {
        switch item.state {
        case .cancelled:
            dismiss(item)
        case .finished:
            updateDock()
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            Task {
                try? await Task.sleep(for: .seconds(5))
                dismiss(item)
            }
        case .failed, .downloading:
            updateDock()
        }
    }

    /// the Dock icon counts what's still arriving
    private func updateDock() {
        let running = shelf.filter { $0.state == .downloading }.count
        NSApp.dockTile.badgeLabel = running > 0 ? "\(running)" : nil
    }
}
