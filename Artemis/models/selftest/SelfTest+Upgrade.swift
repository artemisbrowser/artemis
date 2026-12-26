// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// only when named, twice, on tools/upgrade-1.1's data after a launch killed as soon as it had migrated
    /// (tools/upgrade-lab.sh): the first checks what came over and changes it, the second that nothing repeats
    static func testUpgrade(manager: TabManager) async {
        let defaults = UserDefaults.standard, key = "selftestUpgrade", again = defaults.bool(forKey: key)
        let blocker = ContentBlocker.shared, store = BoostStore.shared, core = manager.core
        let pass = again ? "upgrade, second launch" : "upgrade"
        guard let work = core.profiles.first(where: { $0.name == "Work" }) else {
            return record("\(pass): 1.1's profiles load", false, "\(core.profiles.map(\.name))")
        }
        func answer(_ profile: Profile, _ host: String, _ permission: SitePermission) -> PermissionDecision? {
            profile.sitePermissions.decision(for: "https://\(host).upgrade.example", permission, ephemeral: false)
        }

        let spaces = core.spaces.map { "\($0.name)/\($0.tabs.count)" }, home = core.spaces.first
        record(
            "\(pass): 1.1's spaces, tabs, folder, split, favourite and tab name load",
            spaces == ["Home/5", "Office/1"] && home?.folders.map(\.name) == ["Kept folder"] && home?.splitGroups.count == 1
                && home?.pinnedTabs.first?.name == "Renamed pin" && core.allEssentials.count == 1 && core.spaces[1].profileID == work.id,
            "\(spaces), folders \(home?.folders.count ?? 0), splits \(home?.splitGroups.count ?? 0), favourites \(core.allEssentials.count)")
        let titles = (core.defaultProfile.history.entries + work.history.entries).map(\.title)
        record(
            "\(pass): 1.1's history loads, each profile its own",
            titles.contains("Read last month") && work.history.entries.contains { $0.title == "Read at work" }, "\(titles)")
        if let index = try? Data(contentsOf: AppStorageLocation.file("logins.json")) {
            let before = Keychain.secret(Keychain.passwords, Keychain.index)
            Keychain.put(Keychain.passwords, Keychain.index, index)
            let vault = PasswordStore { core.profile($0) != nil }
            record(
                "\(pass): 1.1's passwords list loads",
                !vault.isUnreadable && vault.logins.map(\.username).sorted() == ["fixture", "worker"], "\(vault.logins.count) logins")
            if let before { Keychain.put(Keychain.passwords, Keychain.index, before) } else { Keychain.delete(Keychain.passwords, Keychain.index) }
        } else {
            record("\(pass): 1.1's passwords list loads", false, "no logins.json")
        }

        await blocker.waitForIdle()
        await settle(.seconds(60)) { blocker.ruleCount > 0 }
        let features = IntelligenceKeys.all.filter(defaults.bool)
        let later = store.boosts.first { $0.host == "later.upgrade.example" }
        guard !again else {
            defaults.removeObject(forKey: key)
            record(
                "\(pass): a removed Boosts add-on stays removed, and a Boost imported after the upgrade stays unapproved",
                !Addons.added.contains(.boosts) && later.map(BoostInjection.isTrusted) == false, "\(Addons.added)")
            record(
                "\(pass): block lists stay as the owner left them",
                blocker.isEnabled && blocker.heldOut.isEmpty && blocker.blocks(.ads, on: "any.upgrade.example", ephemeral: false)
                    && !blocker.statusLine.contains("as you chose"), blocker.statusLine)
            record("\(pass): Intelligence stays as the owner left it", features == [IntelligenceKeys.sortTabs], "\(features)")
            return record(
                "\(pass): a profile's own newer answer stays, and a newer block isn't copied",
                answer(work, "blocked", .camera) == .allow && answer(work, "newer", .camera) == nil
                    && answer(core.defaultProfile, "newer", .camera) == .deny)
        }

        let came = store.boosts.sorted { $0.host < $1.host }
        let added = await Addons.shared.ready(.boosts)
        record(
            "\(pass): 1.1's Boosts are approved as they stood and their add-on arrives, after a quit before its download",
            added && BoostInjection.isEnabled && came.map(\.isEnabled) == [false, true] && came.allSatisfy(BoostInjection.isTrusted),
            "installed \(added), \(came.count) Boosts, approved \(came.filter(BoostInjection.isTrusted).count)")
        store.merge([Boost(host: "later.upgrade.example", css: "body { color: red }")])
        if let boost = store.boosts.first(where: { $0.host == "later.upgrade.example" }) { store.setEnabled(boost, true) }
        record(
            "\(pass): a Boost imported afterwards waits for approval",
            store.boosts.first { $0.host == "later.upgrade.example" }.map(BoostInjection.isTrusted) == false)

        let site = "own.upgrade.example"
        record(
            "\(pass): the list switched off in 1.1 stays out, the other works, and Settings says so",
            blocker.isEnabled && blocker.heldOut == [.ads] && !blocker.blocksGlobally(.ads) && blocker.blocksGlobally(.trackers)
                && blocker.statusLine.hasSuffix("Ads still load, as you chose before: turn blocking off and on to block them."),
            blocker.statusLine)
        blocker.setBlocks(.ads, true, on: site, ephemeral: false)
        record(
            "\(pass): a site's own choice still wins over the list kept out",
            blocker.blocks(.ads, on: site, ephemeral: false) && !blocker.blocks(.ads, on: "other-upgrade.example", ephemeral: false))
        blocker.forgetSite(ContentBlocker.site(of: site))
        blocker.isEnabled = false
        blocker.isEnabled = true
        record(
            "\(pass): turning blocking off and on brings the list back",
            blocker.heldOut.isEmpty && blocker.blocksGlobally(.ads) && blocker.blocksGlobally(.trackers))
        await blocker.waitForIdle()

        record(
            "\(pass): the old Intelligence switch carries over to the two features it had; newer ones start as on a fresh install",
            Set(features) == [IntelligenceKeys.tidyTitles, IntelligenceKeys.sortTabs], "\(features)")
        defaults.set(false, forKey: IntelligenceKeys.tidyTitles)

        record(
            "\(pass): another profile gets 1.1's blocks and none of its grants; the default profile keeps both",
            answer(work, "blocked", .camera) == .deny && answer(work, "both", .notifications) == .deny
                && answer(work, "both", .location) == nil && answer(work, "granted", .camera) == nil
                && answer(core.defaultProfile, "granted", .camera) == .allow && answer(core.defaultProfile, "blocked", .camera) == .deny)
        work.sitePermissions.set(.allow, for: "https://blocked.upgrade.example", .camera, ephemeral: false)
        core.defaultProfile.sitePermissions.set(.deny, for: "https://newer.upgrade.example", .camera, ephemeral: false)
        Addons.shared.uninstall(.boosts)
        defaults.set(true, forKey: key)
        emit("\(passed) passed, \(failed) failed")
        emit("done \(Date())")
        // quits here: the suite's end forgets the history of test hosts, which the second launch reads
        NSApp.terminate(nil)
        while true { try? await Task.sleep(for: .seconds(1)) }
    }
}
#endif
