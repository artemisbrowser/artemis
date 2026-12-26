// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import UniformTypeIdentifiers

extension BackupArchive {
    /// the settings a backup carries; window frames, one-off UI flags and
    /// extension grants stay with the machine
    fileprivate static let preferenceKeys: [String] = [
        TabManager.autoArchiveHoursKey,
        TabManager.autoPictureInPictureKey,
        TabManager.swipeNavigationKey,
        Haptics.reorderKey,
        Haptics.spaceSwitchKey,
        Haptics.resizeStepKey,
        DownloadManager.asksEachTimeKey,
        CaptureLibrary.showsScreenshotsKey,
        TabManager.hibernateAfterMinutesKey,
        SearchEngine.storageKey,
        SearchSuggest.enabledKey,
        SplitOrientation.defaultKey,
        PinnedSeparationKeep.storageKey,
        PinnedSeparationDestination.storageKey,
        TabManager.pinnedLinksPeekKey,
        PeekControlsCorner.storageKey,
        MiniPlayer.cornerRadiusKey,
        MiniPlayer.skipSecondsKey,
        ContentBlocker.enabledKey,
        "sidebarWidth",
        EssentialsGridMath.inFoursKey,
        SidebarResizeHandle.stepsKey,
        PageBlur.enabledKey,
        "sidebarRevealDelay",
        "sidebarHoverAreaWidth",
        "sidebarRevealDuration",
        "spaceTransitionDuration",
        SpaceHeaderStyle.storageKey,
        "dimInactivePanes",
        "splitGapMatchesEdge",
        "splitPaneGap", "splitPaneHold", "splitInnerCorners",
        "autoResizeSplitOnDrag",
        "defaultSplitLinked",
        "showSplitDropGuides",
        TabPreviewCard.enabledKey,
        Shortcuts.storageKey,
    ] + TabPreviewCard.Kind.allCases.map(\.storageKey) + PageBlur.allCases.map(\.key)

    @MainActor
    static func make(from manager: TabManager) -> BackupArchive {
        var preferences: [String: BackupValue] = [:]
        for key in preferenceKeys {
            if let value = UserDefaults.standard.object(forKey: key),
                let wrapped = BackupValue(value) {
                preferences[key] = wrapped
            }
        }
        return BackupArchive(
            session: manager.sessionSnapshot(),
            boosts: BoostStore.shared.saved,
            zoomLevels: ZoomStore.shared.levels,
            preferences: preferences, bangs: Bangs.custom)
    }
}

/// save/open panels and the apply step for backups
@MainActor
enum BackupIO {
    private static let fileExtension = "artemisbackup"

    /// what a restore is allowed to touch
    struct RestoreOptions {
        var spaces = true
        var boosts = true
        var preferences = true
    }

    static func export(from manager: TabManager) async {
        guard await mayExport() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Artemis \(Date().formatted(date: .numeric, time: .omitted)).\(fileExtension)"
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = true
        panel.message = "Spaces, tabs, favourites, Boosts and some settings. Easels, captures, history, passwords and extensions aren't included."
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let archive = BackupArchive.make(from: manager)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(archive).write(to: url, options: .atomic)
            debugLog("backup: exported \(archive.session.spaces.count) spaces to \(url.lastPathComponent)")
        } catch {
            alert("The backup couldn't be saved.", error)
        }
    }

    /// a backup lists every space's tabs, so while any space is locked only the owner may take one
    static func mayExport() async -> Bool {
        if SpaceLock.shared.lockedIDs.isEmpty { return true }
        return await OwnerUnlock.check("export a backup of your locked spaces")
    }

    /// read a backup file the user picks; nil if they cancel or it can't be read, which they're told
    static func chooseArchive() -> BackupArchive? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json, .data]
        panel.message = "Choose an Artemis backup file."
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(BackupArchive.self, from: Data(contentsOf: url))
        } catch is DecodingError {
            alert("\(url.lastPathComponent) isn't an Artemis backup.", nil)
        } catch {
            alert("\(url.lastPathComponent) couldn't be read.", error)
        }
        return nil
    }

    /// pick a backup file and, once confirmed, restore it over the current spaces
    static func chooseAndRestore(into manager: TabManager) {
        guard let archive = chooseArchive() else { return }
        guard restoreAlert(for: archive).runModal() == .alertFirstButtonReturn else { return }
        if !restore(archive, options: .init(), into: manager) {
            alert("The backup couldn't be restored. Nothing was changed.", nil)
        }
    }

    /// the confirmation: its first button restores
    static func restoreAlert(for archive: BackupArchive) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Restore this backup?"
        let spaces = archive.session.spaces.count
        alert.informativeText = """
            From \(archive.createdAt.formatted(date: .abbreviated, time: .shortened)) \
            (Artemis \(archive.appVersion)).

            \(spaces) \(spaces == 1 ? "space" : "spaces") will REPLACE your current spaces and tabs, \
            and saved settings will be applied.
            """
        if BoostInjection.isAvailable, !archive.boosts.isEmpty {
            let boosts = archive.boosts.count
            alert.informativeText +=
                "\n\n\(boosts) \(boosts == 1 ? "Boost arrives" : "Boosts arrive") switched off. "
                + "Turn on the ones you trust in Settings › \(Addons.ID.boosts.title)."
        }
        let tabs = archive.session.spaces.flatMap(\.tabs) + archive.session.profiles.flatMap(\.favourites)
        if tabs.contains(where: { [$0.url, $0.pinnedURL ?? ""].contains { EaselPages.id(of: URL(string: $0)) != nil } }) {
            alert.informativeText += "\n\nEasels aren't in backups. Their tabs open only if the easel is on this Mac."
        }
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    private static func alert(_ message: String, _ error: Error?) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = error?.localizedDescription ?? ""
        alert.alertStyle = .warning
        alert.runModal()
    }

    /// apply a backup: spaces are replaced, profiles and Boosts merged; its Boosts arrive switched off.
    /// false, with nothing applied, when its session can't be written
    @discardableResult
    static func restore(
        _ archive: BackupArchive, options: RestoreOptions, into manager: TabManager
    ) -> Bool {
        if options.spaces {
            // restored through the session file, the same path as a launch; a profile
            // the backup doesn't name stays, or the reload would sweep its jar
            var session = archive.session
            let named = Set(session.profiles.map(\.id))
            // a kept profile's favourite can be a tab the backup holds too: one id, one tab
            let taken = Set(
                session.spaces.flatMap(\.tabs).map(\.id) + session.profiles.flatMap(\.favourites).map(\.id))
            for var profile in manager.sessionSnapshot().profiles where !named.contains(profile.id) {
                for i in profile.favourites.indices where taken.contains(profile.favourites[i].id) {
                    profile.favourites[i].id = UUID()
                }
                session.profiles.append(profile)
            }
            guard SessionStore.replace(with: session) else {
                manager.scheduleSave()
                return false
            }
        }
        if options.preferences {
            for (key, value) in archive.preferences where BackupArchive.preferenceKeys.contains(key) {
                UserDefaults.standard.set(value.raw, forKey: key)
            }
            Bangs.merge(archive.bangs ?? [])
            Shortcuts.shared.reload()
            // the blocker reads its default only at launch; setting it applies the rules now
            ContentBlocker.shared.isEnabled =
                UserDefaults.standard.object(forKey: ContentBlocker.enabledKey) as? Bool
                ?? ContentBlocker.shared.isEnabled
            for (host, zoom) in archive.zoomLevels {
                ZoomStore.shared.setZoom(zoom, for: URL(string: "https://\(host)/"))
            }
        }
        if options.boosts {
            BoostStore.shared.merge(archive.boosts)
        }
        if options.spaces { manager.reloadFromDisk() }
        debugLog("backup: restored \(archive.session.spaces.count) spaces")
        return true
    }
}
