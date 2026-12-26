// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation
import WebKit

extension SelfTest {
    /// a module worker switched off and on while its old background process is held stopped, as a starved
    /// process outlives its page on a busy Mac; the first wake may be lost, the next must be answered
    static func recordStoppedWorkerRelaunch() async {
        let manager = ExtensionManager.shared
        let name = "extensions: a module worker switched off and on while its old process lingers comes back and answers"
        let root = relaunchProbe(version: "1.0")
        defer { try? FileManager.default.removeItem(at: root) }
        guard let ext = try? await manager.installFromDisk(root) else { return record(name, false, "install failed") }
        defer { manager.remove(ext) }
        guard let (old, mark) = await strandWorker(ext) else { return record(name, false, "first launch") }
        let wake = manager.tabManager?.newTab(url: URL(string: "https://workerrelaunch.selftest.example/wake")!, select: false)
        await settle(.seconds(40)) { relaunchHeard(mark, "ready") }
        let asked = ExtensionProxyBridge.shared.probeReports.count
        let tab = manager.tabManager?.newTab(url: URL(string: "https://workerrelaunch.selftest.example/ask")!, select: false)
        await settle(.seconds(15)) { relaunchHeard(asked, "created") }
        for opened in [wake, tab].compactMap({ $0 }) { manager.tabManager?.close(opened) }
        record(name, relaunchHeard(mark, "ready") && relaunchHeard(asked, "created"),
            "relaunched \(relaunchHeard(mark, "ready")) answered \(relaunchHeard(asked, "created")) "
                + "pid \(old)→\(backgroundProcess(of: ext.context(in: Profile.defaultID))) oldAlive \(kill(old, 0) == 0)")
    }

    /// an update that swaps the package while a stranded worker waits for its old process to end
    static func recordUpdateDuringRelaunch() async {
        let manager = ExtensionManager.shared
        let name = "extensions: an update landing while a stranded worker waits to relaunch runs the new version alone"
        let (v1, v2) = (relaunchProbe(version: "1.0"), relaunchProbe(version: "2.0"))
        defer { for root in [v1, v2] { try? FileManager.default.removeItem(at: root) } }
        guard let ext = try? await manager.installFromDisk(v1) else { return record(name, false, "install failed") }
        defer {
            manager.setEnabled(ext, false, in: Profile.defaultID)
            for current in manager.installed where current.id == ext.id { manager.remove(current) }
        }
        guard let staged = try? await ExtensionInstaller.install(from: v2),
            (try? ExtensionInstaller.stage(staged, for: ext.id)) != nil
        else { return record(name, false, "v2 not staged") }
        guard var (old, mark) = await strandWorker(ext) else { return record(name, false, "first launch") }
        let wake = manager.tabManager?.newTab(url: URL(string: "https://workerrelaunch.selftest.example/wake")!, select: false)
        await settle(.seconds(20)) { !ext.context(in: Profile.defaultID).isLoaded }
        // a WebKit that runs the woken worker in a fresh process gets the relaunch driven, waiting on a stand-in process
        let linger = Process()
        defer { if linger.isRunning { linger.terminate() } }
        let driven = ext.context(in: Profile.defaultID).isLoaded
        if driven {
            linger.executableURL = URL(fileURLWithPath: "/bin/sleep")
            linger.arguments = ["4"]
            guard (try? linger.run()) != nil, manager.relaunchForTesting(ext, waitingOn: linger.processIdentifier)
            else { return record(name, false, "driven: no stand-in process") }
            old = linger.processIdentifier
        }
        let stranded = !ext.context(in: Profile.defaultID).isLoaded
        // the update sits between packages until the relaunch's own wait for the old process is over
        manager.updateHoldForTesting = { [old] in
            await settle(.seconds(25)) { kill(old, 0) != 0 }
            try? await Task.sleep(for: .seconds(1))
        }
        defer { manager.updateHoldForTesting = nil }
        let outcome = await manager.update(ext)
        let next = manager.installed.first { $0.id == ext.id }
        await settle(.seconds(20)) { relaunchHeard(mark, "ready", version: "2.0") }
        let asked = ExtensionProxyBridge.shared.probeReports.count
        let tab = manager.tabManager?.newTab(url: URL(string: "https://workerrelaunch.selftest.example/ask")!, select: false)
        await settle(.seconds(15)) { relaunchHeard(asked, "created") }
        for opened in [wake, tab].compactMap({ $0 }) { manager.tabManager?.close(opened) }
        let oldRuns = ext.contexts[Profile.defaultID]?.isLoaded == true
        let nextRuns = next.map { $0 !== ext && $0.contexts[Profile.defaultID]?.isLoaded == true } ?? false
        let ready = relaunchHeard(mark, "ready", version: "2.0"), answered = relaunchHeard(asked, "created")
        record(name, stranded && outcome == .updated && nextRuns && !oldRuns && ready && answered,
            "\(driven ? "driven" : "WebKit stranded") stranded \(stranded) \(outcome) new runs \(nextRuns) old runs \(oldRuns) v2 ready \(ready) answered \(answered)")
    }

    /// `ext` switched on, then off and on with its background process held stopped; returns once WebKit has
    /// unloaded the background that came back, with the old process still alive and the report count before
    private static func strandWorker(_ ext: InstalledExtension) async -> (old: pid_t, mark: Int)? {
        let manager = ExtensionManager.shared
        var mark = ExtensionProxyBridge.shared.probeReports.count
        manager.setEnabled(ext, true, in: Profile.defaultID)
        await settle(.seconds(20)) { relaunchHeard(mark, "ready") }
        let context = ext.context(in: Profile.defaultID)
        let old = backgroundProcess(of: context)
        guard relaunchHeard(mark, "ready"), old > 0, old != getpid() else { return nil }
        mark = ExtensionProxyBridge.shared.probeReports.count
        kill(old, SIGSTOP)
        manager.setEnabled(ext, false, in: Profile.defaultID)
        try? await Task.sleep(for: .milliseconds(500))
        manager.setEnabled(ext, true, in: Profile.defaultID)
        try? await Task.sleep(for: .milliseconds(3500))
        kill(old, SIGCONT)
        // woken just after WebKit's idle unload, while the old process sits out its termination delay
        await settle(.seconds(45)) { context.spiValue(forKey: "_backgroundWebView") == nil }
        return (old, mark)
    }

    private static func backgroundProcess(of context: WKWebExtensionContext) -> pid_t {
        (context.spiValue(forKey: "_backgroundWebView") as? WKWebView)?.spiValue(forKey: "_webProcessIdentifier") as? pid_t ?? 0
    }

    private static func relaunchHeard(_ from: Int, _ what: String, version: String? = nil) -> Bool {
        ExtensionProxyBridge.shared.probeReports.dropFirst(from).contains {
            $0["relaunch"] as? String == what && (version == nil || $0["version"] as? String == version)
        }
    }

    /// a module worker importing eight modules that reports when it starts and when a tab opens
    private static func relaunchProbe(version: String) -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest-workerrelaunch-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": "Artemis Worker Relaunch Probe", "version": version,
            "permissions": ["tabs", "nativeMessaging"], "background": ["service_worker": "bg.js", "type": "module"],
        ]
        try? JSONSerialization.data(withJSONObject: manifest).write(to: root.appendingPathComponent("manifest.json"))
        let modules = 1...8
        for n in modules {
            try? "export const v = \(n);".write(to: root.appendingPathComponent("m\(n).js"), atomically: true, encoding: .utf8)
        }
        try? (modules.map { "import { v as v\($0) } from \"./m\($0).js\";" }.joined(separator: "\n") + """

            const api = globalThis.browser ?? globalThis.chrome;
            const report = (fields) => api.runtime.sendNativeMessage("app.artemis.compat",
              Object.assign({ artemisCompat: "probe.report", version: api.runtime.getManifest().version }, fields));
            api.tabs.onCreated.addListener(() => report({ relaunch: "created" }));
            report({ relaunch: "ready", sum: String(\(modules.map { "v\($0)" }.joined(separator: " + "))) });
            """).write(to: root.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        return root
    }
}
#endif
