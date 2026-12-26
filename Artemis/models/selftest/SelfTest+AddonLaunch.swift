// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// the add, launch and update checks of every plug-in add-on, against one signature check of each bundle
    static func testAddonLaunchCheck() async {
        // the longest the main thread went without a turn while `work` ran
        func held(_ work: () async -> Void) async -> Duration {
            let beat = Task {
                var (last, longest) = (ContinuousClock.now, Duration.zero)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(2))
                    let now = ContinuousClock.now
                    (longest, last) = (max(longest, now - last), now)
                }
                return longest
            }
            try? await Task.sleep(for: .milliseconds(20))
            await work()
            beat.cancel()
            return await beat.value
        }
        let addons = Addons.shared
        let had = Addons.added
        let plugins = Addons.ID.offered.filter { Addons.manifest[$0]?.values.contains { $0.cdhash != nil } == true }
        let adds = plugins.filter { !addons.installed.contains($0) }
        let bundles = plugins.flatMap { id in
            (Addons.manifest[id] ?? [:]).compactMap { name, entry in entry.cdhash.map { (Addons.bundle(id, name, entry), $0) } }
        }
        let fresh = bundles.filter { bundle, _ in
            let code = bundle.appending(path: "Contents/MacOS/\(bundle.deletingPathExtension().lastPathComponent)")
            guard let loaded = dlopen(code.path, RTLD_NOLOAD) else { return true }
            dlclose(loaded)
            return false
        }.count
        let adding = await held { for id in plugins { await addons.install(id) } } / .seconds(1)
        let once = measure(iterations: 3) { _ = bundles.allSatisfy { AddonPlugins.valid($0.0, cdhash: $0.1) } }
        var settled: Set<Addons.ID> = []
        var (launch, launchWait) = (Double.infinity, Double.infinity)
        for _ in 0..<3 {
            var took = Duration.zero
            let wait = await held {
                let start = ContinuousClock.now
                settled = await Addons.settled()
                took = .now - start
            }
            (launch, launchWait) = (min(launch, took / .seconds(1)), min(launchWait, wait / .seconds(1)))
        }
        var wait = Double.infinity
        for _ in 0..<3 { wait = min(wait, await held { await addons.update() } / .seconds(1)) }
        let kept = Set(plugins).isSubset(of: addons.installed)
        for id in plugins where !had.contains(id) { addons.uninstall(id) }
        record(
            "perf: adding a plug-in add-on checks and loads it off the main thread",
            !plugins.isEmpty && Set(adds).isSubset(of: settled) && adding < 0.05,
            "\(adds.count) added, \(fresh) plug-ins loaded for the first time, longest main-thread wait while adding \(ms(adding))")
        record(
            "perf: launch checks each added plug-in's signature once",
            !bundles.isEmpty && Set(plugins).isSubset(of: settled) && launch < once * 1.4,
            "\(bundles.count) plug-ins, one check each \(ms(once)), launch check \(ms(launch)), unloaded \(Set(plugins).subtracting(settled).map(\.rawValue))")
        record(
            "perf: the launch check runs plug-in signature checks off the main thread",
            !bundles.isEmpty && launchWait < once / 2,
            "\(bundles.count) plug-ins, one check each \(ms(once)), longest main-thread wait during a launch check \(ms(launchWait))")
        record(
            "perf: the update check re-checks plug-in signatures off the main thread",
            !bundles.isEmpty && kept && wait < once / 2,
            "\(bundles.count) plug-ins, one check each \(ms(once)), longest main-thread wait during an update \(ms(wait)), kept \(kept)")
    }
}
#endif
