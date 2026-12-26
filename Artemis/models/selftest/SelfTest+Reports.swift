// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import MetricKit
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// the report and its outbox, built but never sent: no request leaves the Mac
    static func testReports() async {
        let request = Reports.request
        record(
            "reports: a JSON POST to the feedback server",
            request.httpMethod == "POST"
                && request.url?.absoluteString == "https://feedback.artemisbrowser.app/v1/reports"
                && request.value(forHTTPHeaderField: "Content-Type") == "application/json")

        let event = Diagnostics.event(area: "selftest", message: "a test error", level: .warning)
        let report = Reports.body(kind: "errors", events: [event])
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let events = report?["events"] as? [[String: Any]]
        record(
            "reports: an errors report carries the contract's fields",
            report?["kind"] as? String == "errors" && !(report?["install"] as? String ?? "").isEmpty
                && (report?["os"] as? String)?.hasPrefix("macOS ") == true
                && !(report?["model"] as? String ?? "").isEmpty
                && ((report?["app"] as? [String: Any])?["build"] as? String)?.count == 13
                && events?.first?["sig"] as? String == event.sig && events?.first?["t"] is String,
            "\(report.map { Array($0.keys).sorted() } ?? [])")

        let older = Reports.App(version: "0.9.0", build: "00000000-0000", channel: "beta", commit: "0123abc")
        var theirs = Diagnostics.event(area: "selftest", message: "an older build's error")
        theirs.app = older
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let line = #"{"t":"2026-11-10T22:02:57Z","level":"warning","area":"selftest","message":"no build","sig":"0123456789abcdef"}"#
        let unstamped = try? decoder.decode(Diagnostics.Event.self, from: Data(line.utf8))
        let filed = Reports.errorReports([event, theirs] + (unstamped.map { [$0] } ?? []))
            .compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        var messagesByBuild: [String: [String]] = [:]
        var wireKeys = Set<String>()
        for report in filed {
            let build = (report["app"] as? [String: Any])?["build"] as? String ?? "?"
            for sent in report["events"] as? [[String: Any]] ?? [] {
                messagesByBuild[build, default: []].append(sent["message"] as? String ?? "?")
                wireKeys.formUnion(sent.keys)
            }
        }
        let ownBuild: [String]? = messagesByBuild[Reports.App.current.build]
        let olderBuild: [String]? = messagesByBuild[older.build]
        let filedByLogger: Bool = filed.count == 2 && ownBuild == [event.message] && olderBuild == [theirs.message]
        let fiveKeys: Bool = wireKeys == ["t", "level", "area", "message", "sig"]
        record(
            "reports: an error is filed under the build that logged it, one with no build under none",
            unstamped != nil && unstamped?.app == nil && filedByLogger && fiveKeys,
            "\(filed.count) reports \(messagesByBuild) keys \(wireKeys.sorted())")

        func frames(_ chain: [(String, Int)]) -> [String] {
            let root = chain.reversed().reduce(nil as [String: Any]?) { caller, frame in
                ["binaryName": frame.0, "offsetIntoBinaryTextSegment": frame.1, "subFrames": caller.map { [$0] } ?? []]
            }
            let thread: [String: Any] = ["threadAttributed": true, "callStackRootFrames": [root ?? [:]]]
            return Reports.innermostFrames(["callStackTree": ["callStacks": [thread]]], sampled: false)
        }
        let app = ProcessInfo.processInfo.processName
        let built = frames([(app, 100), (app, 200), ("SwiftUI", 7), ("AppKit", 9)])
        record(
            "reports: a crash groups across builds by the frames outside Artemis",
            built == [app, "SwiftUI+7", "AppKit+9"]
                && built == frames([(app, 140), ("SwiftUI", 7), ("AppKit", 9)])
                && built != frames([(app, 100), ("SwiftUI", 8), ("AppKit", 9)]),
            built.joined(separator: "|"))

        final class Thrown: MXCrashDiagnosticObjectiveCExceptionReason {
            override var exceptionName: String { "NSRangeException" }
            override var composedMessage: String { "secret page text" }
        }
        final class Crash: MXCrashDiagnostic {
            override var exceptionReason: MXCrashDiagnosticObjectiveCExceptionReason? { Thrown() }
            override func jsonRepresentation() -> Data {
                let thrown: [String: Any] = [
                    "exceptionName": "NSRangeException", "className": "NSException", "exceptionType": "",
                    "composedMessage": "secret page text", "formatString": "secret %@", "arguments": ["secret page text"],
                ]
                let meta: [String: Any] = ["signal": 6, "objectiveCexceptionReason": thrown]
                return (try? JSONSerialization.data(withJSONObject: ["diagnosticMetaData": meta])) ?? Data()
            }
        }
        let entry = Reports.crashEntry(Crash()).map { String(decoding: $0, as: UTF8.self) } ?? "none"
        record(
            "reports: a crash names its exception and leaves out the exception's text",
            entry.contains("NSRangeException") && entry.contains("NSException") && !entry.contains("secret"), entry)

        final class Deep: MXCrashDiagnostic {
            override func jsonRepresentation() -> Data {
                let frames = (0..<600).map { #"{"binaryName":"Deep \"}]","offsetIntoBinaryTextSegment":\#($0),"subFrames":["# }
                return Data(
                    (#"{"callStackTree":{"callStacks":[{"threadAttributed":true,"callStackRootFrames":["# + frames.joined()
                        + String(repeating: "]}", count: 600) + "]}]}}").utf8)
            }
        }
        let deep = Reports.crashEntry(Deep())
        let site = deep.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .map { Reports.innermostFrames($0["payload"] as Any, sampled: false) }
        let sendable = deep.map { Reports.crashReports([$0], logged: []).allSatisfy { $0.body != nil } }
        record(
            "reports: a crash 600 frames deep is reported, cut at its outer end",
            site?.first == #"Deep "}]+0"# && sendable == true, "frames \(site?.prefix(2) ?? []), sendable \(sendable ?? false)")

        // a hang, CPU or disk-write tree is sampled and starts at the outermost frame
        func sampled(hot: String) -> [String] {
            func chain(_ names: [String], _ samples: Int) -> [String: Any] {
                names.reversed().reduce(nil as [String: Any]?) { callee, name in
                    [
                        "binaryName": name, "offsetIntoBinaryTextSegment": 1, "sampleCount": samples,
                        "subFrames": callee.map { [$0] } ?? [],
                    ]
                } ?? [:]
            }
            let root: [String: Any] = [
                "binaryName": "dyld", "offsetIntoBinaryTextSegment": 5, "sampleCount": 11,
                "subFrames": [chain([app, "AppKit", "Cold"], 2), chain([app, "AppKit", "SwiftUI", hot], 9)],
            ]
            return Reports.innermostFrames(
                ["callStackTree": ["callStacks": [["callStackRootFrames": [root]]]]], sampled: true)
        }
        let hot = sampled(hot: "WebCore")
        record(
            "reports: a hang, CPU or disk-write report groups by its heaviest path's innermost frames",
            hot.first == "WebCore+1" && hot != sampled(hot: "CoreText"),
            hot.joined(separator: "|"))

        func crash(in build: String?, version: String = "0.9.0", bundle: String = "1") -> Data {
            let frame: [String: Any] = [
                "binaryName": "AppKit", "binaryUUID": "11111111-2222-3333-4444-555555555555",
                "subFrames": build.map { [["binaryName": app, "binaryUUID": $0 + "-0000-0000-000000000000"]] } ?? [],
            ]
            let payload: [String: Any] = [
                "diagnosticMetaData": ["appVersion": version, "appBuildVersion": bundle],
                "callStackTree": ["callStacks": [["callStackRootFrames": [frame]]]],
            ]
            return (try? JSONSerialization.data(withJSONObject: ["payload": payload])) ?? Data()
        }
        let earlier = Reports.app(ofCrash: crash(in: "AAAAAAAA-BBBB"))
        let frameless = Reports.app(ofCrash: crash(in: nil))
        let bundle = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let beta = Reports.App(version: "0.9.0", build: "AAAAAAAA-BBBB", channel: "beta", commit: "abc1234")
        var betaError = Diagnostics.event(area: "selftest", message: "a beta build's error")
        betaError.app = beta
        let named = Reports.app(ofCrash: crash(in: "AAAAAAAA-BBBB"), logged: [betaError])
        record(
            "reports: a crash is filed under the build it ran in, not the one that sends it",
            Reports.app(ofCrash: crash(in: Reports.App.current.build)) == .current
                && earlier == Reports.App(version: "0.9.0", build: "AAAAAAAA-BBBB")
                && frameless == Reports.App(version: "0.9.0", build: "1")
                && Reports.app(ofCrash: crash(in: nil, version: Reports.App.current.version, bundle: bundle)) == .current,
            "\(earlier) \(frameless)")
        let ownError = Diagnostics.event(area: "selftest", message: "this build's error")
        let batches = Reports.crashReports(
            [crash(in: Reports.App.current.build), crash(in: "AAAAAAAA-BBBB")], logged: [ownError, betaError])
        let sent = batches.compactMap { $0.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
        var crashMessages: [String: [String]] = [:]
        for report in sent {
            let app = report["app"] as? [String: Any]
            let key = "\(app?["build"] as? String ?? "?") \(app?["channel"] as? String ?? "-")"
            crashMessages[key] = (report["events"] as? [[String: Any]] ?? []).map { $0["message"] as? String ?? "?" }
        }
        record(
            "reports: a crash from another build goes out with that build's channel and logged events",
            named == beta && sent.count == 2 && batches.flatMap { $0.entries }.sorted() == [0, 1] && crashMessages["AAAAAAAA-BBBB beta"] == [betaError.message]
                && crashMessages["\(Reports.App.current.build) \(Reports.App.current.channel ?? "-")"] == [ownError.message],
            "\(named) \(crashMessages)")

        let logs = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-logs-\(UUID().uuidString).json")
        let saved = await Reports.saveLogs(to: logs, diagnostics: ["tabs": 3])
        let exported = (try? Data(contentsOf: logs)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        try? FileManager.default.removeItem(at: logs)
        record(
            "reports: exported logs are a report on disk, with the snapshot it was given",
            saved && exported?["kind"] as? String == "export" && (exported?["diagnostics"] as? [String: Any])?["tabs"] as? Int == 3
                && exported?["app"] != nil)

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-outbox-\(UUID().uuidString)")
        for index in 0..<(Reports.outboxCap + 3) {
            Reports.enqueue(Data("\(index)".utf8), in: folder, cap: Reports.outboxCap)
            // names sort by millisecond, so each write gets one of its own
            try? await Task.sleep(for: .milliseconds(3))
        }
        let kept = Reports.queued(in: folder).compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        try? FileManager.default.removeItem(at: folder)
        record(
            "reports: the outbox keeps the newest \(Reports.outboxCap)",
            kept == (3..<(Reports.outboxCap + 3)).map(String.init), kept.joined(separator: ","))

        let mixed = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-outbox-\(UUID().uuidString)")
        Reports.enqueue(Data("kept".utf8), in: mixed, cap: 2)
        for index in 0..<3 {
            try? await Task.sleep(for: .milliseconds(3))
            Reports.enqueue(Data("expendable \(index)".utf8), in: mixed, cap: 2, expendable: true)
        }
        let survivors = Reports.queued(in: mixed).compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        try? FileManager.default.removeItem(at: mixed)
        record(
            "reports: past the cap an expendable file goes before the rest",
            survivors == ["kept", "expendable 2"], survivors.joined(separator: ","))

        record(
            "reports: a lab copy starts no reporter, however it was started",
            !AppStorageLocation.reportsAndUpdates(testRun: false, bundleID: "dev.findles.Artemis.SbtA")
                && AppStorageLocation.reportsAndUpdates(testRun: false, bundleID: "dev.findles.Artemis")
                && AppStorageLocation.reportsAndUpdates(testRun: false, bundleID: "app.artemisbrowser.Artemis")
                && !AppStorageLocation.reportsAndUpdates(testRun: true, bundleID: "app.artemisbrowser.Artemis"))

        let raised = NSException(
            name: NSExceptionName("SelfTestRaised"), reason: "no layout for 0x600003e1c0a0 at https://secret.example/x",
            userInfo: nil)
        let stack = Diagnostics.throwSite()
        for _ in 0..<2 { Diagnostics.record(raised: raised, stack: stack, inPrivate: false) }
        let logged = Diagnostics.recent.filter { $0.message.hasPrefix("SelfTestRaised:") }
        let parts = logged.last?.message.components(separatedBy: " | ") ?? []
        record(
            "reports: a raised exception is logged with its name, redacted reason and throw site",
            logged.last?.area == "exception" && parts.count == 2
                && parts[0] == "SelfTestRaised: no layout for 0x at <url>" && parts[1].contains("Artemis")
                && parts[1].range(of: #"\+\d+"#, options: .regularExpression) != nil,
            logged.last?.message ?? "nothing logged")
        record("reports: a throw site that repeats is logged once", logged.count == 1, "\(logged.count)")

        func message(_ name: String, reason: String, stack: [UInt], inPrivate: Bool) -> String {
            Diagnostics.record(
                raised: NSException(name: NSExceptionName(name), reason: reason, userInfo: nil), stack: stack,
                inPrivate: inPrivate)
            return Diagnostics.recent.last { $0.message.hasPrefix(name) }?.message ?? "nothing logged"
        }
        let hidden = message(
            "SelfTestPrivate", reason: "no layout for secret.example", stack: Array(stack.dropFirst()), inPrivate: true)
        record(
            "reports: with a private window open a raised exception keeps its name and stack and loses its reason",
            hidden.hasPrefix("SelfTestPrivate: in a private window | ") && hidden.contains("+"), hidden)
        let long = message(
            "SelfTestLong", reason: "data:" + String(repeating: "a", count: 1990) + " secret@example.com and more",
            stack: Array(stack.dropFirst(2)), inPrivate: false)
        record(
            "reports: a long reason is clipped at a whole word before it is redacted",
            long.hasPrefix("SelfTestLong: <url> | "), String(long.prefix(80)))
        await testErrorReportsStart()
    }

    /// nothing here reaches the server: the backoff holds every automatic report in the outbox
    private static func testErrorReportsStart() async {
        let defaults = UserDefaults.standard, through = "reportErrorsThrough", on = "reportsOnSince"
        let keys = [Reports.enabledKey, through, on, "reportBackoffUntil"]
        let prior = keys.map { ($0, defaults.object(forKey: $0)) }
        defaults.set(Date.distantFuture, forKey: "reportBackoffUntil")
        let outbox = AppStorageLocation.file("Outbox"), crashes = AppStorageLocation.file("Crashes")
        let log = AppStorageLocation.file("diagnostics.jsonl"), logged = try? Data(contentsOf: log)
        // a self-test run logs to memory alone, and the reports read the disk
        func write(_ events: [(message: String, ago: TimeInterval)]) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let lines = events.compactMap { message, ago -> Data? in
                let event = Diagnostics.Event(
                    t: .now - ago, level: .error, area: "selftest", message: message, sig: message)
                return (try? encoder.encode(event)).map { $0 + Data("\n".utf8) }
            }
            try? lines.reduce(Data(), +).write(to: log)
        }
        /// what is waiting in the outbox, then empties it
        func takeOutbox() -> String {
            Reports.queued(in: outbox).map { file in
                defer { try? FileManager.default.removeItem(at: file) }
                return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            }.joined()
        }
        func turn(_ isOn: Bool) { defaults.set(isOn, forKey: Reports.enabledKey) }
        func entry(_ summary: String) -> Data {
            Data(#"{"sig":"\#(summary)","summary":"\#(summary)","payload":{}}"#.utf8)
        }
        func wait(_ summary: String, expendable: Bool) {
            Reports.enqueue(entry(summary), in: crashes, cap: 5, expendable: expendable)
        }
        _ = takeOutbox()
        for file in Reports.queued(in: crashes) { try? FileManager.default.removeItem(at: file) }
        // already on, with no time stored
        turn(true)
        defaults.removeObject(forKey: on)
        defaults.set(Date.now - 7200, forKey: through)
        write([("early-error", 10)])
        wait("kept-hang", expendable: true)
        Reports.enqueue(Data("queued-earlier".utf8), in: outbox, cap: Reports.outboxCap, expendable: true)
        Reports.watchSwitch()
        await Reports.sendErrors()
        await Reports.sendCrashes(automatic: true)
        let kept = takeOutbox()
        record(
            "reports: found already on, nothing waiting is dropped and errors from before the launch still go",
            ["queued-earlier", "kept-hang", "early-error"].allSatisfy { kept.contains($0) }, String(kept.prefix(300)))
        turn(false)

        write([("old-error", 7200)])
        defaults.removeObject(forKey: through)
        wait("old-hang", expendable: true)
        wait("old-crash", expendable: false)
        turn(true)
        let left = Reports.queued(in: crashes).compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        record(
            "reports: turning them on drops a waiting hang and keeps a waiting crash",
            left.contains("old-crash") && !left.contains("old-hang"), left)
        await Reports.sendErrors()
        await Reports.sendCrashes(automatic: true)
        let first = takeOutbox()
        record(
            "reports: once on, an automatic crash report leaves out errors logged before",
            first.contains("old-crash") && !first.contains("old-error"), String(first.prefix(300)))

        // on for two hours, with one error from before and one since
        write([("old-error", 10800), ("new-error", 1800)])
        defaults.set(Date.now - 7200, forKey: on)
        await Reports.sendErrors()
        let due = takeOutbox()
        record(
            "reports: the hourly report holds what was logged since reports were turned on, never before",
            due.contains("new-error") && !due.contains("old-error"), String(due.prefix(300)))

        defaults.set(Date.now - 7200, forKey: on)
        defaults.set(Date.now - 7200, forKey: through)
        Reports.enqueue(Data("queued-before-off".utf8), in: outbox, cap: Reports.outboxCap, expendable: true)
        let start = Date.now
        turn(false)
        turn(true)
        let restarted = (defaults.object(forKey: on) as? Date).map { $0 >= start } == true
        await Reports.sendErrors()
        let after = takeOutbox()
        record(
            "reports: off and on again between two passes starts over from the later moment",
            restarted && after.isEmpty, "restarted \(restarted), outbox \(after.prefix(300))")

        final class Hang: MXHangDiagnostic {
            override var hangDuration: Measurement<UnitDuration> { .init(value: 3, unit: .seconds) }
            override func jsonRepresentation() -> Data { Data("{}".utf8) }
        }
        final class Crash: MXCrashDiagnostic {
            var json = "{}"
            override func jsonRepresentation() -> Data { Data(json.utf8) }
        }
        final class Payload: MXDiagnosticPayload {
            var began = Date.now
            var crashed: [MXCrashDiagnostic]?
            override var timeStampBegin: Date { began }
            override var crashDiagnostics: [MXCrashDiagnostic]? { crashed }
            override var hangDiagnostics: [MXHangDiagnostic]? { [Hang()] }
            override var cpuExceptionDiagnostics: [MXCPUExceptionDiagnostic]? { nil }
            override var diskWriteExceptionDiagnostics: [MXDiskWriteExceptionDiagnostic]? { nil }
        }
        func receive(began: Date) {
            let payload = Payload()
            payload.began = began
            CrashCatcher.shared.didReceive([payload])
        }
        func deliver(began: Date) async -> Bool {
            receive(began: began)
            await settle(.seconds(3)) { !Reports.queued(in: outbox).isEmpty }
            return takeOutbox().contains("hang:")
        }
        let late = await deliver(began: start - 60), fresh = await deliver(began: .now + 1)
        record(
            "reports: a hang from before reports were turned on is not sent when it arrives after",
            !late && fresh, "before \(late), after \(fresh)")

        turn(false)
        receive(began: .now)
        wait("declined-crash", expendable: false)
        let export = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-logs-\(UUID().uuidString).json")
        _ = await Reports.saveLogs(to: export, diagnostics: [:])
        let exported = (try? String(contentsOf: export, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: export)
        let carried = Reports.crashReports(
            Reports.waiting(automatic: false).compactMap { try? Data(contentsOf: $0) }, logged: []
        ).compactMap { $0.body.map { String(decoding: $0, as: UTF8.self) } }.joined()
        record(
            "reports: a hang kept while they are off is in an export and not in what Send carries",
            exported.contains("hang:") && carried.contains("declined-crash") && !carried.contains("hang:"),
            "exported \(exported.contains("hang:")), carried \(carried.prefix(300))")

        Reports.answerCrash(.alertThirdButtonReturn)
        turn(true)
        await Reports.sendCrashes(automatic: true)
        let declined = takeOutbox()
        record(
            "reports: a crash answered Don’t Send never goes out, even once reports are on",
            !declined.contains("declined-crash"), String(declined.prefix(300)))

        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = await Reports.deliver(Data("cancelled-send".utf8), automatic: true)
        }.value
        _ = await Reports.deliver(Data("standing-send".utf8), automatic: true)
        let sends = takeOutbox()
        record(
            "reports: a send that was cancelled is not kept for later",
            !sends.contains("cancelled-send") && sends.contains("standing-send"), String(sends.prefix(300)))

        // reports off, and a crash whose diagnostic can't be read arrives beside a hang, then one that can
        // stays swapped for the rest of the run: a question still waiting its three seconds must not reach the screen
        var asked = 0
        Reports.askCrash = { asked += 1 }
        turn(false)
        let unread = Payload(), read = Payload()
        (unread.crashed, read.crashed) = ([Crash()], [Crash()])
        (unread.crashed?.first as? Crash)?.json = "["
        CrashCatcher.shared.didReceive([unread])
        try? await Task.sleep(for: .seconds(3.5))
        let early = asked
        CrashCatcher.shared.didReceive([read])
        await settle(.seconds(5)) { asked > early }
        record(
            "reports: the crash question follows only a crash that left something to send",
            early == 0 && asked == 1, "\(early) then \(asked)")

        for file in Reports.queued(in: crashes) { try? FileManager.default.removeItem(at: file) }
        for (key, value) in prior { defaults.set(value, forKey: key) }
        if let logged { try? logged.write(to: log) } else { try? FileManager.default.removeItem(at: log) }
    }
}
#endif
