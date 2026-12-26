// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// two Hilal profiles written from HilalWorkspaces.js: workspaces each in a container of their own, a tab whose
    /// workspace moved ahead of its container, pinned tabs shared across workspaces, and pinned tabs kept per workspace
    static func testHilalAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let now = Int64(Date().timeIntervalSince1970) * 1000
        let root = "Library/Application Support/Hilal"
        let first = "\(root)/Profiles/h1.default-release"
        let second = "\(root)/Profiles/h2.second"
        // toolkit/profile/nsToolkitProfileService.cpp
        lab.put(
            """
            [Profile0]
            Name=default-release
            IsRelative=1
            Path=Profiles/h1.default-release
            Default=1

            [Profile1]
            Name=second
            IsRelative=1
            Path=Profiles/h2.second

            [General]
            StartWithLastProfile=1
            Version=2
            """, "\(root)/profiles.ini")
        // _ensureWorkspaceContainers: "Hilal Workspace - <name>", icon circle, beside Firefox's own
        func identity(_ n: Int, _ name: String) -> String {
            #"{"userContextId":\#(n),"public":true,"icon":"circle","color":"blue","name":"Hilal Workspace - \#(name)"}"#
        }
        lab.put(
            """
            {"version":5,"lastUserContextId":7,"identities":[
             {"userContextId":1,"public":true,"icon":"fingerprint","color":"blue","l10nId":"user-context-personal","accessKey":""},
             \(identity(5, "Default")),\(identity(6, "Work")),\(identity(7, "Reading"))]}
            """, "\(first)/containers.json")
        lab.put(
            #"{"version":5,"lastUserContextId":2,"identities":[\#(identity(1, "Home")),\#(identity(2, "Side"))]}"#,
            "\(second)/containers.json")
        // _saveData, _saveActive: Services.prefs string prefs, escaped as prefs.js writes them
        func prefs(_ values: [(String, String)]) -> String {
            values.map { name, value in
                let quoted = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                return "user_pref(\"\(name)\", \"\(quoted)\");"
            }.joined(separator: "\n")
        }
        lab.put(
            prefs([
                (
                    "hilal.workspaces.data",
                    #"[{"id":"default","name":"Default","emoji":"🗂","color":"purple","containerId":5},"#
                        + #"{"id":"w-work","name":"Work","emoji":"💼","color":"blue","containerId":6,"shape":"gem"},"#
                        + #"{"id":"w-read","name":"Reading","emoji":"📚","color":"green","containerId":7}]"#
                ),
                ("hilal.workspaces.active", "w-work"),
            ]), "\(first)/prefs.js")
        lab.put(
            prefs([
                (
                    "hilal.workspaces.data",
                    #"[{"id":"home","name":"Home","emoji":"🏠","color":"orange","containerId":1},"#
                        + #"{"id":"side","name":"Side","emoji":"🧪","color":"pink","containerId":2}]"#
                ),
                ("hilal.workspaces.active", "home"),
            ]) + "\nuser_pref(\"hilal.workspaces.pinned.public\", false);", "\(second)/prefs.js")
        // SessionStore.sys.mjs; setCustomTabValue keeps hilalWorkspace and hilalWorkspacePinned in extData
        func tab(_ host: String, _ container: Int, _ workspace: String?, pinned: Bool = false, marked: Bool = false) -> String {
            var ext: [String] = []
            if let workspace { ext.append(#""hilalWorkspace":"\#(workspace)""#) }
            if marked { ext.append(#""hilalWorkspacePinned":"true""#) }
            return #"{"entries":[{"url":"https://\#(host)/","title":"\#(host)","triggeringPrincipal_base64":""}],"index":1,"#
                + #""lastAccessed":\#(now),"pinned":\#(pinned),"hidden":\#(marked),"userContextId":\#(container),"#
                + #""extData":{\#(ext.joined(separator: ","))}}"#
        }
        let closed = #"{"state":\#(tab("gone.example", 7, "w-read")),"closedAt":\#(now),"title":"gone.example"}"#
        lab.lz4(
            """
            {"version":["sessionrestore",1],"windows":[
             {"tabs":[\(tab("pin.example", 5, "default", pinned: true)),\(tab("d.example", 5, "default")),
               \(tab("w.example", 6, "w-work")),\(tab("moved.example", 5, "w-work")),\(tab("r.example", 7, nil)),
               \(tab("plain.example", 0, nil))],
              "selected":3,"_closedTabs":[\(closed)]}],
             "_closedWindows":[]}
            """, "\(first)/sessionstore.jsonlz4")
        lab.lz4(
            """
            {"version":["sessionrestore",1],"windows":[
             {"tabs":[\(tab("hp.example", 1, "home", pinned: true)),\(tab("h.example", 1, "home")),
               \(tab("sp.example", 2, "side", marked: true)),\(tab("s.example", 2, "side"))],
              "selected":2,"_closedTabs":[]}],
             "_closedWindows":[]}
            """, "\(second)/sessionstore.jsonlz4")

        let manifest = ImportManifest(
            browser: "Hilal Browser",
            truth: .writerCode(
                link: "github.com/VastSea0/hilal-browser@a020c3c9 (MPL-2.0): changes/browser/base/content/hilal/HilalWorkspaces.js"),
            profiles: [
                .init(name: "default-release", spaces: [], favourites: []),
                .init(name: "Default", spaces: [.init(name: "Default", today: "d.example")], favourites: ["pin.example"]),
                .init(name: "Work", spaces: [.init(name: "Work", today: "w.example moved.example plain.example")], favourites: []),
                .init(name: "Reading", spaces: [.init(name: "Reading", today: "r.example")], favourites: []),
                .init(name: "second", spaces: [], favourites: []),
                .init(name: "Home", spaces: [.init(name: "Home", pinned: "hp.example", today: "h.example")], favourites: []),
                .init(name: "Side", spaces: [.init(name: "Side", pinned: "sp.example", today: "s.example")], favourites: []),
            ],
            order: ["Default", "Work", "Reading", "Home", "Side"])
        guard let browser = GeckoImport.detect(home: lab.home).first(where: { $0.name.hasPrefix("Hilal") }) else {
            record("hilal audit: a Hilal data folder is found", false, "nothing detected")
            return
        }
        record(
            "hilal audit: Hilal is named as its app", browser.name == "Hilal Browser" && browser.bundleID == "org.hilal.browser",
            "\(browser.name) \(browser.bundleID)")
        let work = browser.profiles.first { $0.name == "Work" }?.spaces.first
        let blue = work?.colors.first
        record(
            "hilal audit: a workspace keeps its emoji and colour",
            work?.icon == "💼" && blue.map { abs($0.r - 0x37 / 255.0) < 0.01 && abs($0.b - 1) < 0.01 } == true,
            "\(work?.icon ?? "nil") \(blue.map { "\($0)" } ?? "nil")")
        let shelf = browser.profiles.first?.archive.map { "\($0.spaceName) \($0.url)" } ?? []
        record("hilal audit: a closed tab is archived under its workspace", shelf == ["Reading https://gone.example/"], "\(shelf)")
        let unanchor = anchorSpaces(manager)
        defer { unanchor() }
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager, taking: [.spaces])
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
    }
}
#endif
