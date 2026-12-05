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
    private(set) var destination: URL?
    private(set) var errorText: String?
    private(set) var mimeType: String?
    private(set) var bytes: Int64 = 0

    /// from an incognito window: shown as "Private download", never by name
    let isPrivate: Bool
    /// never started: the site's Downloads setting is Block
    let isBlocked: Bool

    @ObservationIgnored private var download: WKDownload?
    func isFrom(_ webView: WKWebView) -> Bool { download?.webView === webView }
    @ObservationIgnored private var progressObservation: NSKeyValueObservation?
    /// the name the requester chose, over the one the response suggests
    @ObservationIgnored private let preferredFilename: String?
    /// destination set by an agent tool call; skips the save panel
    @ObservationIgnored var forcedDestination: URL?
    /// fired once when the download finishes, fails, or cancels
    @ObservationIgnored var onSettled: ((DownloadItem) -> Void)?
    /// where WebKit writes until the download finishes: `name.download`, so Finder,
    /// Spotlight and launchers never offer a half-written file under its real name
    @ObservationIgnored private var partial: URL?
    /// `destination` came from a save panel, which has already confirmed replacing a file there
    @ObservationIgnored private var replacesDestination = false

    var stateName: String {
        switch state {
        case .downloading: "downloading"
        case .finished: "finished"
        case .failed: "failed"
        case .cancelled: "cancelled"
        }
    }

    var agentSummary: [String: Any] {
        var out: [String: Any] = [
            "id": id.uuidString,
            "filename": filename,
            "state": stateName,
            "bytes": bytes,
            "progress": fractionCompleted,
        ]
        if let destination { out["path"] = destination.path }
        if let mimeType { out["mimeType"] = mimeType }
        if let errorText { out["error"] = errorText }
        return out
    }

    private func notifySettled() {
        let handler = onSettled
        onSettled = nil
        handler?(self)
    }

    init(download: WKDownload, filename: String? = nil) {
        self.download = download
        preferredFilename = filename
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
    }

    init(blocked filename: String, isPrivate: Bool) {
        if !filename.isEmpty { self.filename = filename }
        preferredFilename = nil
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
        self.isPrivate = isPrivate
        isBlocked = false
        super.init()
    }

    func cancel() {
        let active = download
        state = .cancelled
        finishLifecycle()
        active?.cancel()
        discardPartial()
        DownloadManager.shared.changed(self)
        notifySettled()
    }

    private func finishLifecycle() {
        progressObservation?.invalidate()
        progressObservation = nil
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

    /// `url`, or a numbered sibling of it: never a file that's already there
    static func uniqueURL(for url: URL) -> URL {
        var candidate = url
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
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
        mimeType = response.mimeType
        if response.expectedContentLength > 0 { bytes = response.expectedContentLength }
        if let forced = forcedDestination {
            let safeName = Self.sanitizedFilename(preferredFilename ?? suggestedFilename)
            var isDir: ObjCBool = false
            let target: URL
            let replacing: Bool
            if forced.hasDirectoryPath
                || (FileManager.default.fileExists(atPath: forced.path, isDirectory: &isDir) && isDir.boolValue)
            {
                try? FileManager.default.createDirectory(at: forced, withIntermediateDirectories: true)
                target = Self.uniqueURL(for: forced.appendingPathComponent(safeName))
                replacing = false
            } else {
                try? FileManager.default.createDirectory(
                    at: forced.deletingLastPathComponent(), withIntermediateDirectories: true)
                target = forced
                replacing = true
            }
            replacesDestination = replacing
            start(at: target, download, completionHandler)
            return
        }
        Self.chooseDestination(for: preferredFilename ?? suggestedFilename, in: download.webView?.window) {
            [weak self] url, picked in
            guard let self, state != .cancelled, let url else { return completionHandler(nil) }
            replacesDestination = picked
            start(at: url, download, completionHandler)
        }
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let shown = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !$0.properties.isBidiControl }))
        let clean = URL(fileURLWithPath: shown).lastPathComponent
        return clean.isEmpty || clean == "/" || clean == "." || clean == ".." ? "Download" : clean
    }

    /// a non-clashing name in the chosen folder, or where a save panel says when asking each time,
    /// `picked` then meaning the panel already confirmed replacing; nil when the panel is cancelled
    static func chooseDestination(
        for name: String, in window: NSWindow?, _ chosen: @escaping (URL?, _ picked: Bool) -> Void
    ) {
        // bidi controls can show `gpj.command` as `dnammoc.jpg`
        let shown = String(String.UnicodeScalarView(name.unicodeScalars.filter { !$0.properties.isBidiControl }))
        let name = shown.isEmpty ? "Download" : shown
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
        let partial = Self.uniqueURL(for: url.appendingPathExtension("download"))
        self.partial = partial
        debugLog("download destination chosen: \(url.path)")
        completionHandler(partial)
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let partial, let destination {
            do {
                let target = try Self.place(partial, at: destination, replacing: replacesDestination)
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
        if let destination,
            let size = try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize
        {
            bytes = Int64(size)
        }
        state = .finished
        finishLifecycle()
        DownloadManager.shared.changed(self)
        notifySettled()
        debugLog("download finished: \(filename)")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        debugLog("download FAILED: \(error as NSError) userInfo: \((error as NSError).userInfo)")
        discardPartial()
        finishLifecycle()

        if state == .cancelled { return }

        // a -999 we didn't ask for is WebKit dropping a duplicate of another download
        if (error as NSError).code == NSURLErrorCancelled {
            DownloadManager.shared.remove(self)
            notifySettled()
            return
        }

        state = .failed
        errorText = error.localizedDescription
        DownloadManager.shared.changed(self)
        notifySettled()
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

    /// the share of everything on the shelf still running that has arrived
    var fraction: Double {
        let running = shelf.filter { $0.state == .downloading }
        guard !running.isEmpty else { return 1 }
        return running.map(\.fractionCompleted).reduce(0, +) / Double(running.count)
    }

    static let agentDownloadsFolder: URL = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "artemis-agent-downloads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    @ObservationIgnored private var agentWaiters: [BrowserTab.ID: (destination: URL?, onItem: (DownloadItem) -> Void)] = [:]

    func hasAgentWaiter(for tabID: BrowserTab.ID) -> Bool {
        agentWaiters[tabID] != nil
    }

    func armAgentWaiter(for tabID: BrowserTab.ID, destination: URL?, onItem: @escaping (DownloadItem) -> Void) {
        agentWaiters[tabID] = (destination, onItem)
    }

    func cancelAgentWaiter(for tabID: BrowserTab.ID) {
        agentWaiters.removeValue(forKey: tabID)
    }

    @discardableResult
    func register(
        _ download: WKDownload, filename: String? = nil, tabID: BrowserTab.ID? = nil,
        destination: URL? = nil, onSettled: ((DownloadItem) -> Void)? = nil
    ) -> DownloadItem {
        debugLog("download registered: \(download.originalRequest?.url?.absoluteString ?? "nil")")
        let item = DownloadItem(download: download, filename: filename)
        if let destination {
            item.forcedDestination = destination
        } else if let tabID, let waiter = agentWaiters.removeValue(forKey: tabID) {
            item.forcedDestination = waiter.destination ?? Self.agentDownloadsFolder
            items.insert(item, at: 0)
            shelf.insert(item, at: 0)
            updateDock()
            waiter.onItem(item)
            return item
        }
        item.onSettled = onSettled
        items.insert(item, at: 0)
        shelf.insert(item, at: 0)
        updateDock()
        return item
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
