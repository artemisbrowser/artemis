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

        func frames(_ chain: [(String, Int)]) -> [String] {
            let root = chain.reversed().reduce(nil as [String: Any]?) { caller, frame in
                ["binaryName": frame.0, "offsetIntoBinaryTextSegment": frame.1, "subFrames": caller.map { [$0] } ?? []]
            }
            let thread: [String: Any] = ["threadAttributed": true, "callStackRootFrames": [root ?? [:]]]
            return Reports.innermostFrames(["callStackTree": ["callStacks": [thread]]])
        }
        let app = ProcessInfo.processInfo.processName
        let built = frames([(app, 100), (app, 200), ("SwiftUI", 7), ("AppKit", 9)])
        record(
            "reports: a crash groups across builds by the frames outside Artemis",
            built == [app, "SwiftUI+7", "AppKit+9"]
                && built == frames([(app, 140), ("SwiftUI", 7), ("AppKit", 9)])
                && built != frames([(app, 100), ("SwiftUI", 8), ("AppKit", 9)]),
            built.joined(separator: "|"))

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
    }
}
#endif
