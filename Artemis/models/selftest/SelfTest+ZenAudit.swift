// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import Foundation

extension SelfTest {
    /// a Zen data folder written from zen-browser/desktop's own writers: two spaces, essentials, pinned tabs with a folder
    /// holding a collapsed one, a split, and the boosts and mods Artemis has no place for
    static func testZenAudit(manager: TabManager) async {
        let lab = LabHome()
        defer { lab.remove() }
        let root = "Library/Application Support/zen"
        let main = "\(root)/Profiles/z1.Default (release)"
        let now = Int64(Date().timeIntervalSince1970) * 1000

        // toolkit/profile/nsToolkitProfileService.cpp
        lab.put(
            """
            [Install6F193CCC56814779]
            Default=Profiles/z1.Default (release)
            Locked=1

            [Profile0]
            Name=Default (release)
            IsRelative=1
            Path=Profiles/z1.Default (release)
            Default=1

            [General]
            StartWithLastProfile=1
            Version=2
            """, "\(root)/profiles.ini")

        // TabState-sys-mjs.patch (tab fields), ZenSessionManager.sys.mjs #collectTabsData (the file),
        // ZenFolders.mjs storeDataForSessionStore, ZenViewSplitter.mjs storeDataForSessionStore
        func tab(_ id: String, _ host: String, space: String, pinned: Bool = false, essential: Bool = false, group: String? = nil) -> String {
            let entry = #"{"url":"https://\#(host)/","title":"\#(host)","triggeringPrincipal_base64":""}"#
            return #"{"entries":[\#(entry)],"index":1,"userContextId":0,"pinned":\#(pinned || essential),"zenWorkspace":"\#(space)","#
                + #""zenSyncId":"\#(id)","zenEssential":\#(essential),"zenIsEmpty":false,"zenIsGlance":false,"zenHasStaticIcon":false,"#
                + (pinned || essential ? #""_zenPinnedInitialState":{"entry":\#(entry)},"# : "")
                + (group.map { #""groupId":"\#($0)","# } ?? "") + #""lastAccessed":\#(now)}"#
        }
        func folder(_ id: String, _ name: String, collapsed: Bool, parent: String?, after: String) -> String {
            #"{"pinned":true,"essential":false,"splitViewGroup":false,"id":"\#(id)","name":"\#(name)","collapsed":\#(collapsed),"#
                + #""saveOnWindowClose":true,"parentId":\#(parent.map { "\"\($0)\"" } ?? "null"),"#
                + #""prevSiblingInfo":{"type":"tab","id":"\#(after)"},"emptyTabIds":[],"isLiveFolder":false,"workspaceId":"{s1}"}"#
        }
        let tabs = [
            tab("t-mail", "mail.example", space: "{s1}", essential: true),
            tab("t-cal", "cal.example", space: "{s1}", essential: true),
            tab("t-docs", "docs.example", space: "{s1}", pinned: true),
            tab("t-proj", "proj.example", space: "{s1}", pinned: true, group: "f1"),
            tab("t-old", "old.example", space: "{s1}", pinned: true, group: "f2"),
            tab("t-lib", "lib.example", space: "{s2}", pinned: true),
            tab("t-news", "news.example", space: "{s1}"),
            tab("t-sa", "sa.example", space: "{s2}", group: "sv1"),
            tab("t-sb", "sb.example", space: "{s2}", group: "sv1"),
            tab("t-study", "study.example", space: "{s2}"),
        ]
        let theme = #"{"type":"gradient","gradientColors":[{"c":[120,80,200],"isCustom":false}],"opacity":0.5,"rotation":45,"texture":0}"#
        lab.lz4(
            """
            {"lastCollected":\(now),
             "spaces":[
              {"uuid":"{s1}","name":"Home","icon":"🏠","containerTabId":0,"position":1000,"theme":\(theme),"hasCollapsedPinnedTabs":false},
              {"uuid":"{s2}","name":"Study","icon":"📚","containerTabId":0,"position":2000,"theme":\(theme),"hasCollapsedPinnedTabs":false}],
             "tabs":[\(tabs.joined(separator: ","))],
             "folders":[\(folder("f1", "Projects", collapsed: false, parent: nil, after: "t-docs")),
                        \(folder("f2", "Old", collapsed: true, parent: "f1", after: "t-proj"))],
             "splitViewData":[{"groupId":"sv1","gridType":"vsep","tabs":["t-sa","t-sb"],
              "layoutTree":{"type":"splitter","direction":"row","sizeInParent":100,
               "children":[{"type":"leaf","tabId":"t-sa","sizeInParent":50},{"type":"leaf","tabId":"t-sb","sizeInParent":50}]}}],
             "groups":[{"id":"f1","name":"Projects","color":"zen-workspace-color","collapsed":false,"saveOnWindowClose":true},
                       {"id":"f2","name":"Old","color":"zen-workspace-color","collapsed":true,"saveOnWindowClose":true},
                       {"id":"sv1","name":"","color":"zen-workspace-color","collapsed":false,"saveOnWindowClose":true}]}
            """, "\(main)/zen-sessions.jsonlz4")

        // boosts/ZenBoostsManager.sys.mjs #writeToDisk; mods/ZenMods.mjs modsDataFile
        lab.lz4(
            #"{"news.example":{"activeBoostId":"b1","boostEntries":{"b1":{"boostData":{"fontFamily":"serif","enableColorBoost":true}}}}}"#,
            "\(main)/zen-boosts.jsonlz4")
        lab.put(#"{"m1":{"id":"m1","name":"Lab Mod","enabled":true}}"#, "\(main)/zen-themes.json")

        let manifest = ImportManifest(
            browser: "Zen",
            truth: .writerCode(link: "github.com/zen-browser/desktop@2253f4b1 (MPL-2.0): ZenSessionManager, ZenFolders, ZenViewSplitter, TabState patch"),
            profiles: [
                .init(
                    name: "Default (release)",
                    spaces: [
                        .init(name: "Home", pinned: "docs.example [Projects* proj.example [Old old.example]]", today: "news.example"),
                        .init(name: "Study", pinned: "lib.example", today: "(sa.example|sb.example) study.example"),
                    ],
                    favourites: ["mail.example", "cal.example"],
                    notImported: ["boosts", "mods"])
            ],
            order: ["Home", "Study"])

        guard let browser = GeckoImport.detect(home: lab.home).first(where: { $0.name == "Zen" }) else {
            record("zen audit: a Zen data folder is found", false, "nothing detected")
            return
        }
        let unanchor = anchorSpaces(manager)
        let landed = await ImportAudit.check(manifest, browser: browser, manager: manager)
        let ours = Set(manifest.profiles[0].favourites ?? [])
        for tab in manager.core.defaultProfile.essentials where ours.contains((tab.pinnedURL ?? tab.url ?? tab.pendingURL)?.host() ?? "") {
            manager.removeEssential(tab)
        }
        for space in landed.spaces { manager.deleteSpace(space) }
        for profile in landed.profiles { manager.deleteProfile(profile) }
        unanchor()
    }
}
#endif
