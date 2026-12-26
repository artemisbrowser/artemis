// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import MachO
import MetricKit
import UniformTypeIdentifiers
import os

/// Reports to the feedback server: what the user writes in Send Feedback, and,
/// once error reports are on, the error log hourly and MetricKit's crash
/// diagnostics. A report the server can't take yet waits in an outbox.
nonisolated enum Reports {
    private static let endpoint = URL(string: "https://feedback.artemisbrowser.app/v1/reports")!
    static let enabledKey = "sendsErrorReports"
    /// what turning automatic reports on agrees to, wherever it can be turned on
    static let disclosure =
        "Sends errors and crash reports with your Mac model, Artemis and macOS versions, installed extensions, how many windows and tabs you have, a few settings, and a random ID that stays the same on this Mac. Never your pages or browsing."
    static let emailKey = "feedbackEmail"
    fileprivate static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    private static let outbox = AppStorageLocation.file("Outbox")
    static let outboxCap = 10
    /// one flush at a time: a second would post the files the first is still sending
    private static let isFlushing = OSAllocatedUnfairLock(initialState: false)
    /// diagnostics from MetricKit until sent or declined; any but a crash kept while reports are off is for exports alone
    fileprivate static let pendingCrashes = AppStorageLocation.file("Crashes")
    private static let maxBody = 4_000_000
    private static let expendableSuffix = "-expendable.json"

    private static let installKey = "reportInstallID"
    private static let backoffKey = "reportBackoffUntil"
    private static let reportedThroughKey = "reportErrorsThrough"
    private static let onSinceKey = "reportsOnSince"
    private static let session = URLSession(configuration: .ephemeral)

    static let request: URLRequest = {
        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }()

    /// `issue`: the public GitHub issue a feedback report became, when it became one
    enum Outcome: Equatable { case sent(issue: URL?), queued, rejected }

    // MARK: - The report

    /// the build a report is filed under
    struct App: Codable, Hashable, Sendable {
        var version: String
        var build: String
        var channel: String?
        var commit: String?

        static let current = App(
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            build: Reports.build, channel: Updates.buildChannel, commit: Updates.buildCommit)
    }

    static func body(
        kind: String, app: App = .current, feedback: [String: any Sendable]? = nil,
        diagnostics: [String: any Sendable]? = nil, events: [Diagnostics.Event] = [], crashes: [Data] = [],
        attachments: [[String: String]] = []
    ) -> Data? {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let patch = os.patchVersion > 0 ? ".\(os.patchVersion)" : ""
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var report: [String: Any] = [
            "kind": kind,
            "install": installID,
            "os": "macOS \(os.majorVersion).\(os.minorVersion)\(patch) (\(sysctl("kern.osversion")))",
            "model": sysctl("hw.model"),
            "arch": sysctl("hw.machine"),
        ]
        report["app"] = (try? encoder.encode(app)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        if let feedback { report["feedback"] = feedback }
        if let diagnostics { report["diagnostics"] = diagnostics }
        // the server refuses an event with a key beyond its five
        let bare = events.map { event in
            var event = event
            event.app = nil
            return event
        }
        if !bare.isEmpty, let encoded = try? encoder.encode(bare) {
            report["events"] = try? JSONSerialization.jsonObject(with: encoded)
        }
        if !crashes.isEmpty { report["crashes"] = crashes.compactMap { try? JSONSerialization.jsonObject(with: $0) } }
        if !attachments.isEmpty { report["attachments"] = attachments }
        guard let data = try? JSONSerialization.data(withJSONObject: report), data.count <= maxBody
        else { return nil }
        return data
    }

    /// the start of this code's LC_UUID, which every build changes and which
    /// begins the name of the build's kept dSYM folder
    private static let build =
        uuidStart(of: #dsohandle) ?? Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"

    private static func uuidStart(of header: UnsafeRawPointer) -> String? {
        var command = header + MemoryLayout<mach_header_64>.size
        for _ in 0..<header.load(as: mach_header_64.self).ncmds {
            let load = command.load(as: load_command.self)
            if load.cmd == UInt32(LC_UUID) {
                return String(UUID(uuid: command.load(as: uuid_command.self).uuid).uuidString.prefix(13))
            }
            command += Int(load.cmdsize)
        }
        return nil
    }

    /// random, made the first time a report is built
    private static var installID: String {
        if let id = UserDefaults.standard.string(forKey: installKey) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: installKey)
        return id
    }

    static func sysctl(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        var value = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname(name, &value, &size, nil, 0)
        return String(decoding: value.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// what a UI bug needs to be reproduced, and nothing about who or what is browsing
    @MainActor static func snapshot(of manager: TabManager? = nil) -> [String: any Sendable] {
        let core = BrowserCore.shared
        let manager = manager ?? BrowserWindows.shared.current
        let appearance = manager?.currentSpace.appearance
        let workspace = NSWorkspace.shared
        return [
            "windows": BrowserWindows.shared.allManagers.count,
            "spaces": core.spaces.count,
            "tabs": core.spaces.reduce(0) { $0 + $1.tabs.count },
            "profiles": core.profiles.count,
            "extensions": ExtensionManager.shared.installed.map { ["name": $0.name, "version": $0.version ?? ""] },
            "extensionsOn": ExtensionManager.shared.isMasterEnabled,
            "blocker": ContentBlocker.shared.isEnabled,
            "blockerCompiles": ContentBlocker.compilesToday,
            "sidebarCollapsed": manager?.isSidebarCollapsed ?? false,
            "toolbar": BrowserToolbar.isShown,
            "edgeInset": WindowChrome.edgeInset,
            "spaceFill": appearance?.fill.rawValue ?? "",
            "backgroundFrost": appearance?.backgroundFrost ?? 0,
            "sidebarFrost": appearance?.sidebarFrost ?? 0,
            "glassBrightness": appearance?.glassBrightness ?? 1,
            "reduceTransparency": workspace.accessibilityDisplayShouldReduceTransparency,
            "reduceMotion": workspace.accessibilityDisplayShouldReduceMotion,
            "dark": NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
        ]
    }

    // MARK: - Export

    /// what a report would carry, as a file the user saves; nothing is sent
    @MainActor static func exportLogs(from manager: TabManager) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Artemis Logs \(Date().formatted(date: .numeric, time: .omitted)).json"
        panel.allowedContentTypes = [.json]
        panel.message = "Recent errors and crash reports, with your Mac model and versions. Never your pages or browsing."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let diagnostics = snapshot(of: manager)
        Task {
            guard await !saveLogs(to: url, diagnostics: diagnostics) else { return }
            let alert = NSAlert()
            alert.messageText = "The logs couldn't be saved."
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    @concurrent static func saveLogs(to url: URL, diagnostics: [String: any Sendable]) async -> Bool {
        let crashes = queued(in: pendingCrashes).compactMap { try? Data(contentsOf: $0) }
        let events = Diagnostics.events(after: .distantPast)
        guard let body = body(kind: "export", diagnostics: diagnostics, events: events, crashes: crashes),
            let report = try? JSONSerialization.jsonObject(with: body),
            let pretty = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        else { return false }
        return (try? pretty.write(to: url, options: .atomic)) != nil
    }

    // MARK: - Sending

    /// posts `body`, or keeps it in the outbox when the server can't take it now, unless the task was cancelled.
    /// An automatic report waits out a backoff, goes first when the outbox is
    /// full, and is dropped from it once reports are off
    @concurrent static func deliver(_ body: Data, automatic: Bool) async -> Outcome {
        let outcome = await post(body, heedingBackoff: automatic)
        switch outcome {
        case .sent: Task { await flushOutbox() }
        case .queued where !Task.isCancelled: enqueue(body, in: outbox, cap: outboxCap, expendable: automatic)
        case .queued, .rejected: break
        }
        return outcome
    }

    @concurrent private static func post(_ body: Data, heedingBackoff: Bool = true) async -> Outcome {
        let backoff = UserDefaults.standard.object(forKey: backoffKey) as? Date ?? .distantPast
        guard !heedingBackoff || Date.now >= backoff,
            let (data, response) = try? await session.upload(for: request, from: body),
            let response = response as? HTTPURLResponse
        else { return .queued }
        switch response.statusCode {
        case 200..<300:
            let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            return .sent(issue: (reply?["issue"] as? String).flatMap(URL.init(string:)))
        case 429:
            let wait = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 3600
            UserDefaults.standard.set(Date.now + wait, forKey: backoffKey)
            return .queued
        case 400..<500:
            return .rejected
        default:
            return .queued
        }
    }

    @concurrent private static func flushOutbox() async {
        let claimed = isFlushing.withLock { busy in
            defer { busy = true }
            return !busy
        }
        guard claimed else { return }
        defer { isFlushing.withLock { $0 = false } }
        for file in queued(in: outbox) {
            if isExpendable(file), !isEnabled {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            guard let body = try? Data(contentsOf: file) else { continue }
            if await post(body) == .queued { return }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// writes `data` into `folder`; past `cap` the oldest expendable files go
    /// first, then the oldest of the rest
    static func enqueue(_ data: Data, in folder: URL, cap: Int, expendable: Bool = false) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(Int(Date.now.timeIntervalSince1970 * 1000))-\(UUID().uuidString)"
        try? data.write(
            to: folder.appendingPathComponent(name + (expendable ? expendableSuffix : ".json")), options: .atomic)
        let files = queued(in: folder)
        let byPriority = files.filter(isExpendable) + files.filter { !isExpendable($0) }
        for stale in byPriority.prefix(max(0, files.count - cap)) { try? fm.removeItem(at: stale) }
    }

    private static func isExpendable(_ file: URL) -> Bool {
        file.lastPathComponent.hasSuffix(expendableSuffix)
    }

    /// oldest first
    static func queued(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: - Automatic

    /// when reports were last turned on, the distant past if `watchSwitch` found them on with no time stored;
    /// nil while they are off. No automatic report holds anything older
    fileprivate static var onSince: Date? {
        isEnabled ? UserDefaults.standard.object(forKey: onSinceKey) as? Date : nil
    }

    /// reports found on with no time stored count as on all along: nothing waiting is dropped.
    /// Then calls `noteSwitch` now and on every change to the setting, whichever control made it
    static func watchSwitch() {
        if isEnabled, onSince == nil { UserDefaults.standard.set(Date.distantPast, forKey: onSinceKey) }
        UserDefaults.standard.addObserver(CrashCatcher.shared, forKeyPath: enabledKey, options: .initial, context: nil)
    }

    /// the time is stored last: until then nothing automatic is sent, so nothing dropped here can go out
    fileprivate static func noteSwitch() {
        guard onSince == nil else { return }
        guard isEnabled else { return UserDefaults.standard.removeObject(forKey: onSinceKey) }
        for file in queued(in: pendingCrashes) + queued(in: outbox) where isExpendable(file) {
            try? FileManager.default.removeItem(at: file)
        }
        UserDefaults.standard.set(Date.now, forKey: onSinceKey)
    }

    /// subscribes to MetricKit, then from 30 s in, hourly retries the outbox and,
    /// while reports are on, sends crashes and the errors logged since last time; the day's count goes with it
    @concurrent static func run() async {
        watchSwitch()
        MXMetricManager.shared.add(CrashCatcher.shared)
        try? await Task.sleep(for: .seconds(30))
        while !Task.isCancelled {
            await ActiveCount.send(isBrowsing: !BrowserWindows.shared.mainManagers.isEmpty)
            await flushOutbox()
            await sendCrashes(automatic: true)
            await sendErrors()
            try? await Task.sleep(for: .seconds(3600))
        }
    }

    @concurrent static func sendErrors() async {
        guard let onSince else { return }
        let now = Date.now
        let since = max(onSince, UserDefaults.standard.object(forKey: reportedThroughKey) as? Date ?? .distantPast)
        // the server takes at most 100 events a report
        // a raised exception goes out with a crash report or an export, never in this one
        let events = Diagnostics.events(after: since).filter { $0.area != Diagnostics.exceptionArea }.suffix(100)
        guard now.timeIntervalSince(since) >= 3600, !events.isEmpty else { return }
        let diagnostics = await snapshot()
        for body in errorReports(Array(events), diagnostics: diagnostics) { _ = await deliver(body, automatic: true) }
        UserDefaults.standard.set(now, forKey: reportedThroughKey)
    }

    /// one errors report for each build that logged any of `events`; an event with no build is in none
    static func errorReports(_ events: [Diagnostics.Event], diagnostics: [String: any Sendable]? = nil) -> [Data] {
        Dictionary(grouping: events, by: \.app).compactMap { app, logged in
            app.flatMap { body(kind: "errors", app: $0, diagnostics: diagnostics, events: logged) }
        }
    }

    /// the waiting diagnostics a report carries; the crash question covers crashes alone
    static func waiting(automatic: Bool) -> [URL] {
        queued(in: pendingCrashes).filter { automatic || !isExpendable($0) }
    }

    @concurrent static func sendCrashes(automatic: Bool) async {
        guard let since = automatic ? onSince : .distantPast else { return }
        let pending = waiting(automatic: automatic)
        guard !pending.isEmpty else { return }
        let diagnostics = await snapshot()
        let read = pending.map { ($0, try? Data(contentsOf: $0)) }
        for (file, data) in read where data == nil { try? FileManager.default.removeItem(at: file) }
        let files = read.compactMap { file, data in data.map { (file, $0) } }
        let reports = crashReports(
            files.map(\.1), logged: Diagnostics.events(after: since), diagnostics: diagnostics)
        for report in reports {
            for index in report.entries { try? FileManager.default.removeItem(at: files[index].0) }
            if let body = report.body { _ = await deliver(body, automatic: automatic) }
        }
    }

    /// crash reports for `entries`, apart for each build they ran in and with that build's last 50 `logged`
    /// events, in as few reports as fit the size cap, each with the indices it carries; one too big to send
    /// even alone comes back with no body
    static func crashReports(
        _ entries: [Data], logged: [Diagnostics.Event], diagnostics: [String: any Sendable]? = nil
    ) -> [(body: Data?, entries: [Int])] {
        var reports: [(body: Data?, entries: [Int])] = []
        for (app, var batch) in Dictionary(grouping: entries.indices, by: { Self.app(ofCrash: entries[$0], logged: logged) }) {
            let events = Array(logged.filter { $0.app == app }.suffix(50))
            func report(_ count: Int) -> Data? {
                body(
                    kind: "crash", app: app, diagnostics: diagnostics, events: events,
                    crashes: batch.prefix(count).map { entries[$0] })
            }
            while !batch.isEmpty {
                var count = batch.count
                var next = report(count)
                while next == nil, count > 1 {
                    count -= 1
                    next = report(count)
                }
                reports.append((next, Array(batch.prefix(count))))
                batch.removeFirst(count)
            }
        }
        return reports
    }

    /// the build a crash entry's frames name: this one, or another by its version and LC_UUID start, as an
    /// event it `logged` names it when there is one; with no Artemis frame, the build its metadata names
    static func app(ofCrash entry: Data, logged: [Diagnostics.Event] = []) -> App {
        let payload = ((try? JSONSerialization.jsonObject(with: entry)) as? [String: Any])?["payload"] as? [String: Any]
        let name = ProcessInfo.processInfo.processName
        var builds: [String: String] = [:]
        func walk(_ frames: Any?) {
            for frame in frames as? [[String: Any]] ?? [] {
                if let binary = frame["binaryName"] as? String, binary == name || binary.hasSuffix(".debug.dylib") {
                    builds[binary] = (frame["binaryUUID"] as? String).map { String($0.prefix(13)) }
                }
                walk(frame["subFrames"])
            }
        }
        for stack in (payload?["callStackTree"] as? [String: Any])?["callStacks"] as? [[String: Any]] ?? [] {
            walk(stack["callStackRootFrames"])
        }
        // a Debug build's frames sit in two images, the executable and the dylib this code is in
        let mine = [App.current.build, _dyld_get_image_header(0).flatMap { uuidStart(of: UnsafeRawPointer($0)) }]
        let meta = payload?["diagnosticMetaData"] as? [String: Any]
        let version = meta?["appVersion"] as? String
        if builds.isEmpty, let version, let bundle = meta?["appBuildVersion"] as? String,
            version != App.current.version || bundle != Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        {
            return logged.last { $0.app?.version == version && $0.app?.build != App.current.build }?.app
                ?? App(version: version, build: bundle)
        }
        guard let build = builds.first(where: { $0.key != name })?.value ?? builds[name],
            !builds.values.contains(where: { mine.contains($0) })
        else { return .current }
        return logged.last { $0.app?.build == build }?.app ?? App(version: version ?? "?", build: build)
    }

    @MainActor private static var isAsking = false
    /// the only way to the crash question; the self-test swaps in its own
    @MainActor static var askCrash: () -> Void = { askAboutCrash() }

    /// the one thing reports ever pop up, and only after a crash while they are off
    @MainActor private static func askAboutCrash() {
        guard !isAsking else { return }
        isAsking = true
        defer { isAsking = false }
        let alert = NSAlert()
        alert.messageText = "Artemis quit unexpectedly"
        alert.informativeText = "Send a report to help fix it? It includes errors Artemis logged before it quit.\n\n\(disclosure)"
        // no default button: Return sends nothing, only a click does
        alert.addButton(withTitle: "Send").keyEquivalent = ""
        alert.addButton(withTitle: "Always Send")
        alert.addButton(withTitle: "Don’t Send").keyEquivalent = "\u{1b}"
        answerCrash(alert.runModal())
    }

    @MainActor static func answerCrash(_ answer: NSApplication.ModalResponse) {
        switch answer {
        case .alertFirstButtonReturn:
            Task { await sendCrashes(automatic: false) }
        case .alertSecondButtonReturn:
            UserDefaults.standard.set(true, forKey: enabledKey)
            Task { await sendCrashes(automatic: false) }
        default:
            for file in waiting(automatic: false) { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// one MetricKit diagnostic as a report's crash entry, redacted like the log
    static func crashEntry(_ diagnostic: MXDiagnostic) -> Data? {
        let reason = (diagnostic as? MXCrashDiagnostic)?.exceptionReason
        let summary =
            switch diagnostic {
            case let crash as MXCrashDiagnostic:
                "crash: exception \(crash.exceptionType?.stringValue ?? "?") signal \(crash.signal?.stringValue ?? "?")"
                    + (reason.map { " \($0.exceptionName)" } ?? "")
            case let hang as MXHangDiagnostic: "hang: \(hang.hangDuration.formatted())"
            case let cpu as MXCPUExceptionDiagnostic: "cpu exception: \(cpu.totalCPUTime.formatted())"
            case let disk as MXDiskWriteExceptionDiagnostic: "disk writes: \(disk.totalWritesCaused.formatted())"
            default: "diagnostic"
            }
        // JSONSerialization refuses more than 512 levels; a call stack nests two a frame, a crash's innermost first
        let json = shallow(diagnostic.jsonRepresentation(), depth: 400)
        guard var raw = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        // an exception's message, format and arguments can hold a private page's text: only its kind goes
        if var meta = raw["diagnosticMetaData"] as? [String: Any] {
            for key in meta.keys where key.hasSuffix("xceptionReason") {
                meta[key] = (meta[key] as? [String: Any])?.filter { ["exceptionName", "className", "exceptionType"].contains($0.key) }
            }
            raw["diagnosticMetaData"] = meta
        }
        guard let text = try? JSONSerialization.data(withJSONObject: raw, options: .withoutEscapingSlashes),
            // the server refuses a payload over 1 MiB
            text.count <= 1_000_000,
            let payload = try? JSONSerialization.jsonObject(
                with: Data(Diagnostics.redact(String(decoding: text, as: UTF8.self)).utf8))
        else { return nil }
        // a hang's duration and an exception's totals vary between occurrences
        let kind = diagnostic is MXCrashDiagnostic ? summary : String(summary.prefix { $0 != ":" })
        let frames = innermostFrames(payload, sampled: !(diagnostic is MXCrashDiagnostic))
        let sig = Diagnostics.hash(([kind] + frames).joined(separator: "|"))
        return try? JSONSerialization.data(withJSONObject: ["sig": sig, "summary": summary, "payload": payload])
    }

    /// `json` without whatever is nested deeper than `depth` levels, each array or object at that edge kept empty
    private static func shallow(_ json: Data, depth: Int) -> Data {
        var out = Data(capacity: json.count)
        var level = 0, quoted = false, escaped = false
        for byte in json {
            var kept = level <= depth
            switch (quoted, Unicode.Scalar(byte)) {
            case (true, _) where escaped: escaped = false
            case (true, "\\"): escaped = true
            case (_, "\""): quoted.toggle()
            case (false, "["), (false, "{"):
                level += 1
                kept = level <= depth + 1
            case (false, "]"), (false, "}"):
                kept = level <= depth + 1
                level -= 1
            default: break
            }
            if kept { out.append(byte) }
        }
        return out
    }

    /// the innermost frames that group one crash across reports and builds: eight outside Artemis as
    /// binary+offset, each run of Artemis's own (every build moves them) as its bare name. a sampled
    /// tree (hang, CPU, disk writes) starts outermost: its heaviest path, read from the leaf
    static func innermostFrames(_ payload: Any, sampled: Bool) -> [String] {
        let tree = (payload as? [String: Any])?["callStackTree"] as? [String: Any]
        let stacks = tree?["callStacks"] as? [[String: Any]] ?? []
        func samples(_ frame: [String: Any]) -> Int { frame["sampleCount"] as? Int ?? 0 }
        func roots(_ stack: [String: Any]) -> [[String: Any]] { stack["callStackRootFrames"] as? [[String: Any]] ?? [] }
        func next(_ frames: [[String: Any]]) -> [String: Any]? {
            sampled ? frames.max { samples($0) < samples($1) } : frames.first
        }
        let thread = stacks.first { $0["threadAttributed"] as? Bool == true }
            ?? (sampled
                ? stacks.max { roots($0).map(samples).reduce(0, +) < roots($1).map(samples).reduce(0, +) }
                : stacks.first)
        var path: [[String: Any]] = []
        var frame = thread.flatMap { next(roots($0)) }
        while let current = frame {
            path.append(current)
            frame = next(current["subFrames"] as? [[String: Any]] ?? [])
        }
        if sampled { path.reverse() }
        let app = ProcessInfo.processInfo.processName
        var out: [String] = []
        for current in path where out.count(where: { $0 != app }) < 8 {
            let binary = current["binaryName"] as? String ?? "?"
            if !binary.hasPrefix(app) {
                out.append("\(binary)+\(current["offsetIntoBinaryTextSegment"] ?? 0)")
            } else if out.last != app {
                out.append(app)
            }
        }
        return out
    }
}

/// MetricKit hands over the previous runs' crashes, hangs and CPU and disk-write
/// exceptions, on a queue of its own
nonisolated final class CrashCatcher: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = CrashCatcher()

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let crashes: [MXDiagnostic] = payloads.flatMap { $0.crashDiagnostics ?? [] }
        // a payload covers a stretch of time: one that began before reports were turned on may hold older ones
        let recent = Reports.onSince.map { on in payloads.filter { $0.timeStampBegin >= on } } ?? payloads
        let others: [MXDiagnostic] = recent.flatMap {
            ($0.hangDiagnostics ?? []) as [MXDiagnostic] + ($0.cpuExceptionDiagnostics ?? [])
                + ($0.diskWriteExceptionDiagnostics ?? [])
        }
        var storedCrash = false
        for diagnostic in crashes + others {
            guard let entry = Reports.crashEntry(diagnostic) else { continue }
            let isCrash = diagnostic is MXCrashDiagnostic
            Reports.enqueue(entry, in: Reports.pendingCrashes, cap: 5, expendable: !isCrash)
            storedCrash = storedCrash || isCrash
        }
        if Reports.isEnabled {
            Task { await Reports.sendCrashes(automatic: true) }
        } else if storedCrash {
            // once the launch's first window is up
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                Reports.askCrash()
            }
        }
    }

    override func observeValue(
        forKeyPath _: String?, of _: Any?, change _: [NSKeyValueChangeKey: Any]?, context _: UnsafeMutableRawPointer?
    ) {
        Reports.noteSwitch()
    }
}
