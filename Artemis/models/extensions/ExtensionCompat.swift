// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CryptoKit
import Foundation

/// patches a stored package so the `__artemis/compat.js` shim runs before the extension's own
/// code in its background, pages and content scripts, filling the namespaces WebKit lacks and
/// bridging to native over `runtime.sendNativeMessage`
nonisolated enum ExtensionCompat {
    /// manifest permissions whose namespaces are `undefined` in WebKit and
    /// which the shim fills, bridging to native code where the page can't
    static let shimmedPermissions: Set<String> = [
        "proxy", "privacy", "idle", "notifications", "offscreen", "identity", "sidePanel",
        "tabGroups", "management", "downloads", "search", "browsingData", "history", "topSites",
        "sessions", "fontSettings", "system", "tts", "userScripts", "contentSettings", "favicon", "printerProvider",
        "pageCapture", "power", "declarativeContent",
    ]

    /// service-worker globals, or a stand-in `document` assigned, keep a background in a real
    /// worker; any other background becomes a scripts array, which WebKit runs as a document
    private static let serviceWorkerOnlyAPIs = [
        "skipWaiting", "clients.claim", "clients.matchAll", "self.registration",
        "importScripts", "addEventListener(\"fetch\"", "addEventListener('fetch'", ".document={",
    ]

    /// the application id the shim passes to `runtime.sendNativeMessage`, so
    /// the delegate can tell compat traffic from real native-messaging hosts
    static let nativeAppID = "app.artemis.compat"

    /// marker key written into patched manifests (WebKit ignores unknown keys)
    static let markerKey = "artemis_compat"
    /// manifest key holding the host `identity.getRedirectURL` answers with;
    /// `runtime.getManifest()` exposes it to the shim synchronously
    static let redirectHostKey = "artemis_redirect_host"
    /// manifest key telling the shim whether WebKit runs redirect rules of one priority last listed first
    static let laterRedirectsFirstKey = "artemis_later_redirects_first"
    /// a rule knows its place in the list only in a WebKit that sorts redirects by it
    static let laterRedirectsFirst = NSClassFromString("_WKWebExtensionDeclarativeNetRequestRule")?
        .instancesRespond(to: Selector(("declarationOrder"))) ?? false
    /// manifest key naming the permissions the patch added, which the consent leaves out
    static let addedPermissionsKey = "artemis_added_permissions"
    /// what the patch can add: the bridge channel, the registry userScripts runs on, and the name
    /// WebKit wants before a rule may redirect. a package can ship `addedPermissionsKey` itself,
    /// so the consent hides no other name
    static let patchPermissions: Set<String> = ["nativeMessaging", "scripting", "declarativeNetRequestWithHostAccess"]
    /// manifest key mapping the worker's literal importScripts targets that run no code
    /// to whether they exist (an empty file) or not (a failed fetch)
    private static let inertImportsKey = "artemis_inert_imports"
    /// bumped whenever the shim or the patch changes, so stored packages re-patch
    static let shimVersion = 135

    // MARK: - Entry point

    /// unpack and patch a stored extension in place, returning the URL for
    /// `WKWebExtension(resourceBaseURL:)`; nil for a package that is missing, holds a link or won't unpack.
    /// idempotent per shim version
    @concurrent static func prepare(storedID id: String) async -> URL? {
        guard var root = await migrateZipIfNeeded(id: id), !holdsLink(root) else { return nil }
        if let dir = ExtensionInstaller.manifestRoot(under: root) { root = dir }
        dropShippedOrigin(storedID: id, packageRoot: root)
        patchIfNeeded(packageRoot: root, storedID: id)
        return root
    }

    // MARK: - Zip migration

    /// a stored `extension.zip` unpacked into the package directory, which can be patched as
    /// files; nil when unpacking fails, as an archive left packed is never checked or stripped
    private static func migrateZipIfNeeded(id: String) async -> URL? {
        let dir = ExtensionInstaller.storageRoot.appendingPathComponent(id, isDirectory: true)
        let zip = dir.appendingPathComponent("extension.zip")
        let fm = FileManager.default
        guard fm.fileExists(atPath: zip.path) else {
            return fm.fileExists(atPath: dir.path) ? dir : nil
        }
        let unpacked = dir.appendingPathComponent("unpacked", isDirectory: true)
        try? fm.removeItem(at: unpacked)
        guard await ZipArchive.extract(zip, to: unpacked) == .unpacked, !holdsLink(unpacked),
            let root = ExtensionInstaller.manifestRoot(under: unpacked),
            (try? stripPatchKeys(packageRoot: root)) != nil
        else {
            debugLog("compat: unzip failed for \(id)")
            try? fm.removeItem(at: unpacked)
            return nil
        }
        try? fm.removeItem(at: zip)
        debugLog("compat: unpacked \(id) for patching")
        return dir
    }

    /// the installer writes the origin sidecar only beside an archive, which unpacks into `unpacked/`;
    /// beside any other package, the package shipped it
    private static func dropShippedOrigin(storedID id: String, packageRoot root: URL) {
        // compared resolved: a directory listing hands back symlink-resolved paths
        let dir = ExtensionInstaller.storageRoot.appendingPathComponent(id, isDirectory: true)
        let archive = dir.appendingPathComponent("extension.zip").resolvingSymlinksInPath().path
        let unpacked = dir.appendingPathComponent("unpacked", isDirectory: true).resolvingSymlinksInPath().path
        let path = root.resolvingSymlinksInPath().path
        guard path != archive, path != unpacked, !path.hasPrefix(unpacked + "/") else { return }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(ExtensionInstaller.packageOriginFile))
    }

    /// a package as shipped carries no `artemis_` manifest keys, so the patch reads back only what
    /// it wrote itself; a manifest it can't parse is left as it is
    static func stripPatchKeys(packageRoot: URL) throws {
        let url = packageRoot.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url),
            let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            manifest.keys.contains(where: { $0.hasPrefix("artemis_") })
        else { return }
        try JSONSerialization.data(
            withJSONObject: manifest.filter { !$0.key.hasPrefix("artemis_") }, options: [.prettyPrinted, .sortedKeys]
        ).write(to: url, options: .atomic)
    }

    /// WebKit serves a package's files through a link in it, and the patch would write through one
    private static func holdsLink(_ dir: URL) -> Bool {
        let key = URLResourceKey.isSymbolicLinkKey
        let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [key])
        return walker?.contains { (try? ($0 as? URL)?.resourceValues(forKeys: [key]))?.isSymbolicLink == true }
            ?? true
    }

    /// a manifest-named file, nil when `..` takes it out of `root`. lexical: `standardizedFileURL`
    /// drops a `/private` prefix only from paths that exist
    private static func packageFile(_ path: String, in root: URL) -> URL? {
        let file = root.appendingPathComponent(path).standardized
        return file.path.hasPrefix(root.standardized.path + "/") ? file : nil
    }

    // MARK: - Patching

    /// the origin its own store gives it (`chrome-extension://<store id>`, `moz-extension:`),
    /// which extension code checks for. set explicitly: WebKit fixes a context's base
    /// URL when it is built, before the stored id is assigned
    @MainActor static func baseURL(storedID id: String) -> URL? {
        guard PerfFlags.on("ext-scheme") else { return nil }
        let scheme = switch ExtensionInstaller.packageOrigin(forStoredID: id) {
        case "xpi", ExtensionInstaller.unverifiedXPI: "moz-extension"
        case .some: "chrome-extension"
        case nil: "webkit-extension"
        }
        return URL(string: "\(scheme)://\(id.lowercased())/")!
    }

    /// every extension gets the shim: WebKit's namespace methods return undefined when called
    /// detached from their namespace, as `webextension-polyfill` calls them (`bindNamespaces`)
    static func needsShim(manifest: [String: Any]) -> Bool {
        (manifest["manifest_version"] as? NSNumber) != nil || manifest["background"] != nil
    }

    /// does this manifest want the natively-bridged namespaces too?
    static func needsProxyBridge(manifest: [String: Any]) -> Bool {
        let declared = (["permissions", "optional_permissions"].flatMap {
            (manifest[$0] as? [Any]) ?? []
        }).compactMap { $0 as? String }
        return !shimmedPermissions.isDisjoint(with: declared)
    }

    /// false when there was nothing to patch or some of it couldn't be written, which the next load patches again
    @discardableResult
    static func patchIfNeeded(packageRoot: URL, storedID: String? = nil) -> Bool {
        let manifestURL = packageRoot.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
            var manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            needsShim(manifest: manifest),
            (manifest[markerKey] as? Int) != shimVersion
                || manifest[laterRedirectsFirstKey] as? Bool != laterRedirectsFirst
        else { return false }

        var isWhole = true

        // 1. the shim itself, inside the package so `script-src 'self'` allows it
        let shimDir = packageRoot.appendingPathComponent("__artemis", isDirectory: true)
        try? FileManager.default.createDirectory(at: shimDir, withIntermediateDirectories: true)
        for (name, source) in [("compat.js", pageJS(reaching: manifest)), ("compat-content.js", contentJS)] {
            guard (try? source.write(
                to: shimDir.appendingPathComponent(name), atomically: true, encoding: .utf8))
                != nil
            else { return false }
        }
        isWhole = retireUserScripts(in: shimDir)

        // 2. a worker that must stay one keeps its URL, which its relative imports resolve
        // against, and imports the shim first; any other becomes a scripts array, which WebKit
        // runs as a document (scripts > service_worker)
        if var background = manifest["background"] as? [String: Any] {
            // unwrap the scripts pair older shim versions built around such a worker
            if background["preferred_environment"] as? String == "service_worker",
                let scripts = background["scripts"] as? [String],
                scripts.count == 2, scripts[0] == "__artemis/compat.js"
            {
                background = background.filter { $0.key == "type" }
                background["service_worker"] = scripts[1]
            }
            // a manifest naming both (Chrome reads the worker, Firefox the scripts):
            // WebKit runs the scripts as a document, which has no importScripts
            let scriptsWin = !((background["scripts"] as? [String]) ?? []).isEmpty
            if scriptsWin, let worker = background["service_worker"] as? String,
                let file = packageFile(worker, in: packageRoot), let data = try? Data(contentsOf: file)
            {
                let stripped = withoutShimImport(data)
                if stripped != data { isWhole = write(stripped, to: file) && isWhole }
            }
            if !scriptsWin, let worker = background["service_worker"] as? String,
                let file = packageFile(worker, in: packageRoot)
            {
                let isModule = (background["type"] as? String) == "module"
                if needsServiceWorkerEnvironment(file, isModule: isModule) {
                    isWhole = importShim(into: file, isModule: isModule) && isWhole
                    manifest[inertImportsKey] = inertImports(packageRoot: packageRoot, worker: worker)
                } else {
                    background["scripts"] = ["__artemis/compat.js", worker]
                    background.removeValue(forKey: "service_worker")
                }
            } else if var scripts = background["scripts"] as? [String],
                !scripts.contains("__artemis/compat.js")
            {
                scripts.insert("__artemis/compat.js", at: 0)
                background["scripts"] = scripts
            }
            if Bundle.main.object(forInfoDictionaryKey: "ArtemisNoPersistentBackgrounds") as? Bool == true,
                (manifest["manifest_version"] as? Int) == 2, background["persistent"] as? Bool != false
            {
                background["persistent"] = false
            }
            // background.page is covered by the HTML pass below
            manifest["background"] = background
        }

        // 3. content scripts get the content variant first: the same
        // detached-call bug, none of the bridged namespaces
        if var scripts = manifest["content_scripts"] as? [[String: Any]] {
            for index in scripts.indices {
                var js = ((scripts[index]["js"] as? [String]) ?? []).filter { !$0.hasPrefix("__artemis/") }
                js.insert("__artemis/compat-content.js", at: 0)
                scripts[index]["js"] = js
            }
            manifest["content_scripts"] = withoutRepeats(scripts)
        }

        // 4. the bridge channel: sendNativeMessage is permission-gated. userScripts
        // runs on scripting's registry, which WebKit only exposes when declared
        var permissions = (manifest["permissions"] as? [Any])?.compactMap { $0 as? String } ?? []
        var added = Set((manifest[addedPermissionsKey] as? [String]) ?? [])
        var needed = ["nativeMessaging"]
        if permissions.contains("userScripts") { needed.append("scripting") }
        // WebKit lets a rule redirect on granted hosts only under this name; Chrome needs no second name
        if permissions.contains("declarativeNetRequest") { needed.append("declarativeNetRequestWithHostAccess") }
        for permission in needed where !permissions.contains(permission) {
            permissions.append(permission)
            added.insert(permission)
        }
        manifest["permissions"] = permissions
        manifest[addedPermissionsKey] = added.sorted()

        // entries Chrome accepts without effect and WebKit reports as errors: an empty policy or
        // command, and MV2's action names in an MV3 manifest's commands
        if (manifest["content_security_policy"] as? [String: Any])?.isEmpty == true {
            manifest.removeValue(forKey: "content_security_policy")
        }
        let gecko = manifest["browser_specific_settings"] ?? manifest["applications"]
        if gecko != nil, (manifest["manifest_version"] as? Int) == 2 {
            manifest["content_security_policy"] = admittingWasm(manifest["content_security_policy"] as? String)
        }
        if let commands = manifest["commands"] as? [String: Any] {
            let mv2Actions: Set = ["_execute_browser_action", "_execute_page_action"]
            manifest["commands"] = commands.filter { name, entry in
                (entry as? [String: Any])?.isEmpty == false
                    && !((manifest["manifest_version"] as? Int) == 3 && mv2Actions.contains(name))
            }.mapValues { entry -> Any in
                // "Ctrl + Shift + Y": one spaced key and WebKit drops every command
                guard var command = entry as? [String: Any], let keys = command["suggested_key"] as? [String: Any] else { return entry }
                command["suggested_key"] = keys.mapValues { key -> Any in
                    (key as? String).map { $0.replacingOccurrences(of: " ", with: "") } ?? key
                }
                return command
            }
        }
        // ftp sites and a port wildcard, which Chrome reads and WebKit rejects with the whole entry
        let readable = { (patterns: [String]) -> [String] in
            patterns.filter { !$0.hasPrefix("ftp://") }.map { $0.replacing(/^([^\/]*:\/\/[^\/]*):\*\//, with: { "\($0.1)/" }) }
        }
        if var resources = manifest["web_accessible_resources"] as? [[String: Any]] {
            for index in resources.indices {
                if let matches = resources[index]["matches"] as? [String] { resources[index]["matches"] = readable(matches) }
            }
            manifest["web_accessible_resources"] = resources
        }
        if var connectable = manifest["externally_connectable"] as? [String: Any], let matches = connectable["matches"] as? [String] {
            connectable["matches"] = readable(matches)
            manifest["externally_connectable"] = connectable
        }

        // 5. declarativeNetRequest rulesets trimmed to what WebKit will compile:
        // every enabled ruleset becomes ONE content-rule-list, capped at 150,000
        // rules, and the translator emits one rule per `requestDomains` entry
        let hasRules = budgetRulesets(packageRoot: packageRoot, manifest: &manifest)

        manifest[laterRedirectsFirstKey] = laterRedirectsFirst
        if let storedID {
            manifest[redirectHostKey] = redirectHost(storedID: storedID, manifest: manifest)
        }
        // 0 is a patch under way: the shim is in, and the next load starts over
        let mark = { (version: Int) in
            manifest[markerKey] = version
            return (try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]))
                .map { write($0, to: manifestURL) } ?? false
        }
        guard mark(0) else { return false }
        if hasRules { try? FileManager.default.removeItem(at: rulesOffFile(in: packageRoot)) }

        // 6. every packaged HTML page loads the shim first
        isWhole = patchHTMLFiles(under: packageRoot, sandboxFrames: (manifest["sandbox"] as? [String: Any])?["pages"] != nil) && isWhole
        isWhole = markScriptsUTF8(under: packageRoot) && isWhole
        isWhole = uncommentLocales(under: packageRoot) && isWhole
        guard hasRules, isWhole, mark(shimVersion) else { return false }

        debugLog("compat: patched \(packageRoot.lastPathComponent) (shim v\(shimVersion))")
        return true
    }

    /// user scripts moved out of `user`, whose files WebKit still runs for registrations older shims made. those
    /// stay, running nothing: WebKit loads none of an extension's registered scripts when a file of one is missing
    private static func retireUserScripts(in shimDir: URL) -> Bool {
        let fm = FileManager.default
        let old = shimDir.appendingPathComponent("user"), scripts = shimDir.appendingPathComponent("userscripts")
        guard fm.fileExists(atPath: old.path) else { return true }
        if !fm.fileExists(atPath: scripts.path), (try? fm.copyItem(at: old, to: scripts)) == nil {
            try? fm.removeItem(at: scripts)
            return false
        }
        return (fm.subpaths(atPath: old.path) ?? []).filter { $0.hasSuffix(".js") }
            .allSatisfy { write(Data(";".utf8), to: old.appendingPathComponent($0)) }
    }

    private static func write(_ data: Data, to file: URL) -> Bool { (try? data.write(to: file, options: .atomic)) != nil }

    /// Firefox compiles WebAssembly in an MV2 extension's pages whatever their policy says
    static func admittingWasm(_ policy: String?) -> String {
        guard let policy, !policy.isEmpty else { return "script-src 'self' 'wasm-unsafe-eval'; object-src 'self'" }
        guard !policy.contains("unsafe-eval"), let scripts = policy.range(of: "script-src") else { return policy }
        return policy.replacingCharacters(in: scripts, with: "script-src 'wasm-unsafe-eval'")
    }

    /// the OAuth redirect host the store registered: `<id>.chromiumapp.org` for a proven CRX id,
    /// `<sha1 hex of the add-on id>.extensions.allizom.org` for a store xpi, else the stored id,
    /// which no provider has registered
    static func redirectHost(storedID: String, manifest: [String: Any]) -> String {
        let origin = ExtensionInstaller.packageOrigin(forStoredID: storedID)
        let gecko = (manifest["browser_specific_settings"] ?? manifest["applications"])
            .flatMap { ($0 as? [String: Any])?["gecko"] as? [String: Any] }
        if origin == "xpi", let addonID = gecko?["id"] as? String {
            let digest = Insecure.SHA1.hash(data: Data(addonID.utf8))
            return digest.map { String(format: "%02x", $0) }.joined() + ".extensions.allizom.org"
        }
        let id = origin.flatMap { $0.hasPrefix("xpi") ? nil : $0 } ?? storedID.lowercased()
        return id + ".chromiumapp.org"
    }

    // MARK: - declarativeNetRequest budget

    /// WebKit's ceiling on one compiled content-rule-list (`maxRuleCount`,
    /// ContentExtensionParser). every enabled ruleset lands in that one list
    private static let translatedRuleCap = 150_000
    /// a ruleset that is off by default may cost this much when switched on
    private static let optionalRulesetBudget = 20_000
    /// what the default-enabled rulesets may spend together; the rest of the cap
    /// covers a later-enabled ruleset and the estimate's own error
    private static let enabledRulesetBudget = translatedRuleCap - 2 * optionalRulesetBudget
    /// maps a trimmed ruleset back to the file it came from, so a later re-patch
    /// budgets the original rules rather than the trimmed ones
    private static let rulesetSourceKey = "artemis_dnr_sources"

    /// the single rules switched off, by ruleset, while a patch has them back on
    private static func rulesOffFile(in packageRoot: URL) -> URL { packageRoot.appendingPathComponent("__artemis/rules-off.json") }

    /// trim rulesets into `__artemis/dnr/` copies that fit the cap. one oversized
    /// ruleset fails the whole compile, and WebKit then rolls the enabled state
    /// back, so the extension blocks nothing while its UI reports blocking on. false when a file couldn't be written
    private static func budgetRulesets(packageRoot: URL, manifest: inout [String: Any]) -> Bool {
        guard var dnr = manifest["declarative_net_request"] as? [String: Any],
            var resources = dnr["rule_resources"] as? [[String: Any]]
        else { return true }

        var sources = (manifest[rulesetSourceKey] as? [String: String]) ?? [:]
        let outDir = packageRoot.appendingPathComponent("__artemis/dnr", isDirectory: true)
        let sourcePath = { (entry: [String: Any]) -> String? in
            guard let id = entry["id"] as? String else { return nil }
            return sources[id] ?? (entry["path"] as? String)
        }
        let readRules = { (path: String) -> [[String: Any]]? in
            guard let data = packageFile(path, in: packageRoot).flatMap({ try? Data(contentsOf: $0) })
            else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        }

        // single rules switched off come back for the budget, and go off again after it
        let live = { (entry: [String: Any]) in (entry["path"] as? String).flatMap { packageFile($0, in: packageRoot) } }
        let offFile = rulesOffFile(in: packageRoot)
        let cutShort = (try? Data(contentsOf: offFile)).flatMap { try? JSONDecoder().decode([String: [Int]].self, from: $0) }
        var off = cutShort ?? [:]
        if cutShort == nil {
            for entry in resources {
                guard let id = entry["id"] as? String, let file = live(entry),
                    let ids = switchRules(of: id, at: file, in: packageRoot), !ids.isEmpty
                else { continue }
                off[id] = ids
            }
            guard off.isEmpty || (try? JSONEncoder().encode(off)).map({ write($0, to: offFile) }) == true else { return false }
        }
        var isWhole = true
        for entry in resources {
            guard let id = entry["id"] as? String, let ids = off[id], let file = live(entry) else { continue }
            isWhole = switchRules(of: id, at: file, in: packageRoot, on: ids) != nil && isWhole
        }
        guard isWhole else { return false }

        // cheapest first, so small rulesets survive whole; costed in a pass of its own so
        // only one parsed ruleset is alive at a time
        let order = resources.indices.compactMap { index -> (index: Int, cost: Int)? in
            autoreleasepool {
                guard let path = sourcePath(resources[index]), let rules = readRules(path)
                else { return nil }
                return (index, rules.reduce(0) { $0 + translatedCost(of: $1) })
            }
        }.sorted { $0.cost < $1.cost }

        var spent = 0
        var trimmed = false
        for (index, _) in order {
            autoreleasepool {
                guard let id = resources[index]["id"] as? String,
                    let path = sourcePath(resources[index]), let rules = readRules(path)
                else { return }

                let isEnabled = (resources[index]["enabled"] as? Bool) ?? false
                let allowance =
                    isEnabled ? max(0, enabledRulesetBudget - spent) : optionalRulesetBudget
                let (kept, cost) = fit(rules: rules, within: allowance)
                if isEnabled { spent += cost }
                guard kept.count < rules.count else { return }

                try? FileManager.default.createDirectory(
                    at: outDir, withIntermediateDirectories: true)
                guard let out = try? JSONSerialization.data(withJSONObject: kept),
                    let file = packageFile("\(id).json", in: outDir)
                else { return }
                guard write(out, to: file) else {
                    isWhole = false
                    return
                }

                sources[id] = path
                resources[index]["path"] = "__artemis/dnr/\(id).json"
                trimmed = true
                debugLog(
                    "compat: dnr ruleset \(id) trimmed \(rules.count) → \(kept.count) rules"
                        + " (\(cost) of \(allowance) translated)")
            }
        }

        for entry in resources {
            guard let id = entry["id"] as? String, let ids = off[id], let file = live(entry) else { continue }
            isWhole = switchRules(of: id, at: file, in: packageRoot, off: ids) != nil && isWhole
        }
        guard trimmed else { return isWhole }
        dnr["rule_resources"] = resources
        manifest["declarative_net_request"] = dnr
        manifest[rulesetSourceKey] = sources
        return isWhole
    }

    /// switch single rules of one static ruleset off or on, answering the ids now off; nil for a
    /// ruleset the manifest doesn't name, or past Chrome's ceiling of 5,000 rules off
    static func switchRules(of ruleset: String, off: [Int] = [], on: [Int] = [], packageRoot: URL) -> [Int]? {
        guard let data = try? Data(contentsOf: packageRoot.appendingPathComponent("manifest.json")),
            let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let resources = (manifest["declarative_net_request"] as? [String: Any])?["rule_resources"]
                as? [[String: Any]],
            let path = resources.first(where: { $0["id"] as? String == ruleset })?["path"] as? String,
            let live = packageFile(path, in: packageRoot)
        else { return nil }
        return switchRules(of: ruleset, at: live, in: packageRoot, off: off, on: on)
    }

    /// held across each read-modify-write of a ruleset's files: updates run on detached tasks
    private static let ruleSwitch = NSLock()

    /// `live` is the file WebKit compiles; `<ruleset>.whole.json` holds it as budgeted while any rule is off
    private static func switchRules(
        of ruleset: String, at live: URL, in packageRoot: URL, off: [Int] = [], on: [Int] = []
    ) -> [Int]? {
        ruleSwitch.lock()
        defer { ruleSwitch.unlock() }
        guard let whole = packageFile("__artemis/dnr/\(ruleset).whole.json", in: packageRoot) else { return nil }
        let fm = FileManager.default
        let kept = fm.fileExists(atPath: whole.path)
        guard kept || !off.isEmpty else { return [] }
        let rules = { (file: URL) in
            (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]]
        }
        guard let all = rules(kept ? whole : live), let current = kept ? rules(live) : all else { return nil }
        let ids = Set(all.compactMap { $0["id"] as? Int })
        let was = ids.subtracting(current.compactMap { $0["id"] as? Int })
        let now = was.union(off).subtracting(on).intersection(ids)
        guard now.count <= 5000 else { return nil }
        guard now != was else { return now.sorted() }
        if now.isEmpty {
            guard (try? fm.replaceItemAt(live, withItemAt: whole)) != nil else { return nil }
            return []
        }
        if !kept {
            try? fm.createDirectory(at: whole.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? fm.copyItem(at: live, to: whole)) != nil else { return nil }
        }
        let left = all.filter { rule in (rule["id"] as? Int).map(now.contains) != true }
        guard let out = try? JSONSerialization.data(withJSONObject: left),
            (try? out.write(to: live, options: .atomic)) != nil
        else { return nil }
        return now.sorted()
    }

    /// keep as many rules as the allowance buys, non-block rules first: dropping
    /// an `allow` while its `block` survives blocks more than the author meant
    private static func fit(rules: [[String: Any]], within allowance: Int)
        -> (kept: [[String: Any]], cost: Int)
    {
        let isBlock = { (rule: [String: Any]) in
            (rule["action"] as? [String: Any])?["type"] as? String == "block"
        }
        var spent = 0
        var kept = Set<Int>()
        for blocking in [false, true] {
            for (index, rule) in rules.enumerated() where isBlock(rule) == blocking {
                let cost = translatedCost(of: rule)
                guard spent + cost <= allowance else { continue }
                spent += cost
                kept.insert(index)
            }
        }
        return (rules.indices.filter(kept.contains).map { rules[$0] }, spent)
    }

    /// how many content-rule-list rules WebKit's translator emits for one DNR
    /// rule: one per request domain × method, one per excluded domain × method,
    /// doubled when the rule carries both initiator and excluded-initiator lists
    private static func translatedCost(of rule: [String: Any]) -> Int {
        let condition = (rule["condition"] as? [String: Any]) ?? [:]
        let action = (rule["action"] as? [String: Any])?["type"] as? String
        let count = { (key: String) in (condition[key] as? [Any])?.count ?? 0 }
        let isAllowAll = action == "allowAllRequests"
        let methods = isAllowAll ? 0 : count("requestMethods")
        let excludedMethods = isAllowAll ? 0 : count("excludedRequestMethods")
        let domains = condition["regexFilter"] == nil ? count("requestDomains") : 0

        var units = domains > 0 ? domains * max(1, methods) : max(1, methods)
        let excluded = count("excludedRequestDomains")
        units += excluded > 0 ? excluded * max(1, excludedMethods) : excludedMethods

        var perUnit = 1
        if condition["initiatorDomains"] != nil, condition["excludedInitiatorDomains"] != nil,
            !isAllowAll
        {
            perUnit += 1
        }
        if action == "upgradeScheme" { perUnit += 1 }
        return units * perUnit
    }

    /// Chrome injects a file into a frame once however many entries list it; WebKit runs it again
    /// and the second copy dies redeclaring its globals. a file a match-everything entry already
    /// injects the same way goes
    private static func withoutRepeats(_ scripts: [[String: Any]]) -> [[String: Any]] {
        let timing = { (entry: [String: Any]) in
            "\(entry["run_at"] as? String ?? "document_idle")|\(entry["world"] as? String ?? "ISOLATED")"
        }
        let allFrames = { (entry: [String: Any]) in entry["all_frames"] as? Bool ?? false }
        let files = { (entry: [String: Any], key: String) in (entry[key] as? [String]) ?? [] }
        let everywhere = { (entry: [String: Any]) -> Bool in
            let matches = Set(files(entry, "matches"))
            let narrowed = ["exclude_matches", "include_globs", "exclude_globs"].contains {
                !files(entry, $0).isEmpty
            }
            return !narrowed && (matches.contains("<all_urls>") || matches.contains("*://*/*")
                || matches.isSuperset(of: ["http://*/*", "https://*/*"]))
        }
        let broad = scripts.filter(everywhere)
        return scripts.compactMap { entry in
            guard !everywhere(entry) else { return entry }
            let covered = Set(broad.filter { timing($0) == timing(entry) && (allFrames($0) || !allFrames(entry)) }
                .flatMap { files($0, "js") + files($0, "css") })
            var entry = entry
            for key in ["js", "css"] where entry[key] != nil {
                entry[key] = files(entry, key).filter { $0.hasPrefix("__artemis/") || !covered.contains($0) }
            }
            let own = (files(entry, "js") + files(entry, "css")).filter { !$0.hasPrefix("__artemis/") }
            return own.isEmpty ? nil : entry
        }
    }

    /// the worker's first line loads the shim, from the package root
    /// guarded: an extension page may load the same file as a plain script
    private static let classicImport =
        "if (typeof importScripts === \"function\") importScripts(\"/__artemis/compat.js\");\n"
    private static let moduleImport = "import \"/__artemis/compat.js\";\n"

    private static func importShim(into worker: URL, isModule: Bool) -> Bool {
        guard let original = try? Data(contentsOf: worker) else { return true }
        var data = withoutShimImport(original)
        let bom = Data([0xEF, 0xBB, 0xBF])
        let at = data.starts(with: bom) ? bom.count : 0
        data.insert(contentsOf: Data((isModule ? moduleImport : classicImport).utf8), at: at)
        return data == original || write(data, to: worker)
    }

    /// the shim's import is always the file's first line, in any form a shim version has written
    private static func withoutShimImport(_ data: Data) -> Data {
        let bom = Data([0xEF, 0xBB, 0xBF])
        let start = data.starts(with: bom) ? bom.count : 0
        for line in [classicImport, moduleImport, "importScripts(\"/__artemis/compat.js\");\n"] {
            let bytes = Data(line.utf8)
            if data[start...].starts(with: bytes) {
                var trimmed = data
                trimmed.removeSubrange(start..<(start + bytes.count))
                return trimmed
            }
        }
        return data
    }

    /// does this background use APIs only a real service worker has? a textual check, whose
    /// false positive keeps the environment the extension asked for
    private static func needsServiceWorkerEnvironment(_ entry: URL, isModule: Bool) -> Bool {
        if isModule { return true }  // module backgrounds are worker-shaped anyway
        guard let source = try? String(contentsOf: entry, encoding: .utf8)
        else { return true }  // unreadable → assume it needs what it asked for
        return serviceWorkerOnlyAPIs.contains { source.contains($0) }
    }

    /// WebKit's importScripts drains microtasks even for an empty or missing file,
    /// which closes any startup window the worker keeps; the shim answers these itself
    private static func inertImports(packageRoot: URL, worker: String) -> [String: Bool] {
        guard let source = try? String(
            contentsOf: packageRoot.appendingPathComponent(worker), encoding: .utf8)
        else { return [:] }
        let base = URL(fileURLWithPath: "/" + worker)
        let paths = source.matches(of: /importScripts\(\s*["']([^"'?#:]+)["']/).compactMap { match in
            URL(string: String(match.1), relativeTo: base)?.standardized.path
        }
        var inert: [String: Bool] = [:]
        for path in paths {
            guard let file = packageFile(path, in: packageRoot), let data = try? Data(contentsOf: file) else {
                inert[path] = false
                continue
            }
            let code = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(["\u{FEFF}"]))
            if code.isEmpty { inert[path] = true }
        }
        return inert
    }

    /// WebKit's generated background page has no charset, so its scripts decode
    /// as Windows-1252; Chrome and Firefox read every extension script as UTF-8.
    /// a byte-order mark overrides the page's encoding for that one script
    private static func markScriptsUTF8(under root: URL) -> Bool {
        let bom = Data([0xEF, 0xBB, 0xBF])
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        else { return true }
        var isWhole = true
        for case let url as URL in walker where ["js", "mjs"].contains(url.pathExtension.lowercased()) {
            guard let data = try? Data(contentsOf: url), !data.starts(with: bom),
                data.contains(where: { $0 >= 0x80 })
            else { continue }
            isWhole = write(bom + data, to: url) && isWhole
        }
        return isWhole
    }

    /// Firefox accepts whole-line `//` comments in messages.json; WebKit rejects the file
    private static func uncommentLocales(under root: URL) -> Bool {
        var isWhole = true
        let locales = root.appendingPathComponent("_locales")
        for locale in (try? FileManager.default.contentsOfDirectory(at: locales, includingPropertiesForKeys: nil)) ?? [] {
            let file = locale.appendingPathComponent("messages.json")
            guard let json = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let clean = json.replacing(#/(?m)^[ \t]*//.*$/#, with: "")
            if clean != json { isWhole = write(Data(clean.utf8), to: file) && isWhole }
        }
        return isWhole
    }

    private static func patchHTMLFiles(under root: URL, sandboxFrames: Bool) -> Bool {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { return true }
        var isWhole = true
        let tag = "<script src=\"/__artemis/compat.js\"></script>"
        for case let url as URL in walker where ["html", "htm"].contains(url.pathExtension.lowercased()) {
            guard let original = try? String(contentsOf: url, encoding: .utf8) else { continue }
            var html = ""
            var rest = original[...]
            for meta in sandboxFrames ? original.matches(of: /<meta\b[^>]*>/.ignoresCase()) : []
            where meta.output.lowercased().contains("content-security-policy") {
                guard let content = meta.output.firstMatch(of: /(?i:content)\s*=\s*"([^"]*)"/) else { continue }
                html += original[rest.startIndex..<content.output.1.startIndex] + admittingSandboxScheme(String(content.output.1))
                rest = original[content.output.1.endIndex...]
            }
            html += rest
            if !html.contains("/__artemis/compat.js") {
                if let range = html.range(of: "<head>") {
                    html.insert(contentsOf: tag, at: range.upperBound)
                } else if let range = html.range(of: "<script") {
                    html.insert(contentsOf: tag, at: range.lowerBound)
                }
            }
            if html != original { isWhole = write(Data(html.utf8), to: url) && isWhole }
        }
        return isWhole
    }

    /// 'self' in a package page's policy covers the package's sandbox pages, which load through
    /// `SandboxPages.scheme` and, framed with a sandbox attribute, match no 'self' of their own
    static func admittingSandboxScheme(_ policy: String) -> String {
        let source = SandboxPages.scheme + ":"
        guard !policy.contains(source) else { return policy }
        return policy.split(separator: ";", omittingEmptySubsequences: false).map { directive in
            directive.split(whereSeparator: \.isWhitespace).contains { $0.lowercased() == "'self'" }
                ? String(directive[..<(directive.lastIndex { !$0.isWhitespace }.map(directive.index(after:)) ?? directive.startIndex)])
                    + " " + source
                : String(directive)
        }.joined(separator: ";")
    }

    // MARK: - The shim

    /// `compat.js`, injected first into the background and every extension page:
    /// fills the namespaces WebKit lacks and bridges them over sendNativeMessage
    static let compatJS = pageJS(reaching: nil)

    /// a JS function: whether any glob of a list is the whole of a string. `*` is any run, U+0001 any one character.
    /// it runs in the page's world: syntax over primitives and in-range indices only, since a method,
    /// a global or an index past the end reads what the page can replace
    static let anyGlob = #"""
        (globs, text) => {
          for (let g = 0; g < globs.length; g++) {
            const glob = globs[g];
            let i = 0, j = 0, star = -1, mark = 0;
            while (j < text.length) {
              if (i < glob.length && glob[i] === "*") { star = i++; mark = j; }
              else if (i < glob.length && (glob[i] === text[j] || glob[i] === "\u0001")) { i++; j++; }
              else if (star < 0) break;
              else { i = star + 1; j = ++mark; }
            }
            while (i < glob.length && glob[i] === "*") i++;
            if (i === glob.length && j === text.length) return true;
          }
          return false;
        }
        """#

    private static let shimSource: String = {
        guard let url = Bundle.main.url(forResource: "compat", withExtension: "js"),
            let source = try? String(contentsOf: url, encoding: .utf8)
        else { preconditionFailure("compat.js missing from the app bundle") }
        return source
    }()

    /// Chrome's enums, constants and events by namespace (tools/compat-gaps.py)
    private static let gaps: [String: Any] = {
        guard let url = Bundle.main.url(forResource: "compat-gaps", withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let table = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { preconditionFailure("compat-gaps.json missing from the app bundle") }
        return table
    }()

    /// namespaces Chrome exposes without a permission
    private static let openNamespaces: Set<String> = [
        "action", "browserAction", "commands", "extension", "i18n", "management", "omnibox", "pageAction",
        "permissions", "runtime", "tabs", "windows",
    ]

    private static let bridgedJSON = (try? JSONSerialization.data(withJSONObject: InstalledExtension.bridgedPermissions.sorted()))
        .map { String(decoding: $0, as: UTF8.self) } ?? "[]"

    /// the page shim with only the gap entries this manifest can reach inlined;
    /// nil manifest inlines them all and holds no rule writes
    private static func pageJS(reaching manifest: [String: Any]?) -> String {
        let declared = Set(["permissions", "optional_permissions"].flatMap {
            ((manifest?[$0] as? [Any]) ?? []).compactMap { $0 as? String }
        }).subtracting((manifest?[addedPermissionsKey] as? [String]) ?? [])
        let reachable = gaps.filter { name, _ in
            let root = String(name.split(separator: ".")[0])
            // declarativeNetRequestWithHostAccess and kin open declarativeNetRequest
            return manifest == nil || openNamespaces.contains(root) || declared.contains { $0.hasPrefix(root) }
                || (root == "contextMenus" && declared.contains("menus"))
        }
        let json = (try? JSONSerialization.data(withJSONObject: reachable, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return shimSource.replacingOccurrences(of: "/*@gaps*/{}", with: json)
            .replacingOccurrences(of: "/*@glob*/null", with: anyGlob)
            .replacingOccurrences(of: "/*@bridged*/[]", with: bridgedJSON)
            .replacingOccurrences(of: "/*@holdRules*/false", with: String(manifest != nil))
    }

    /// an MV3 manifest whose extension-page policy keeps scripts to the package, as Chrome requires
    static func pagePolicyHoldsScripts(_ manifest: [String: Any]) -> Bool {
        guard manifest["manifest_version"] as? Int == 3,
            let policy = (manifest["content_security_policy"] as? [String: Any])?["extension_pages"] as? String
        else { return false }
        // directive names are case-insensitive, and the -elem and -attr ones override script-src
        let directives = policy.lowercased().split(separator: ";").map { $0.split(whereSeparator: \.isWhitespace) }
        guard let scripts = directives.first(where: { $0.first == "script-src" })
            ?? directives.first(where: { $0.first == "default-src" })
        else { return false }
        return ([scripts] + directives.filter { $0.first == "script-src-elem" || $0.first == "script-src-attr" })
            .allSatisfy { $0.dropFirst().allSatisfy { ["'self'", "'none'", "'wasm-unsafe-eval'"].contains($0) } }
    }

    /// the content-script variant: the generic fixes only, cut at the markers.
    /// content scripts run in every frame and have no native bridge to use the rest
    static let contentJS: String = {
        let cut = shimSource.range(of: "  // @content-cut")!
        let resume = shimSource.range(of: "  // @content-resume")!
        return String(shimSource[..<cut.lowerBound] + shimSource[resume.lowerBound...])
    }()
}
