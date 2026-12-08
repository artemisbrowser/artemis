// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import WebKit

/// whether Artemis is the browser macOS hands links to, and the one-click way to make it so
@MainActor
enum DefaultBrowser {
    private static var handler: URL? {
        NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
    }

    static var isArtemis: Bool { handler == Bundle.main.bundleURL }

    static var currentName: String? {
        handler.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
    }

    /// macOS asks the user to confirm before it changes the browser
    static func makeArtemis() async {
        try? await NSWorkspace.shared.setDefaultApplication(
            at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http")
    }
}

struct GeneralSettings: View {
    @Environment(TabManager.self) private var tabManager
    @AppStorage(DownloadManager.folderKey) private var downloadsFolder = ""
    @AppStorage(DownloadManager.asksEachTimeKey) private var downloadsAsk = false
    @AppStorage(CaptureLibrary.showsScreenshotsKey) private var capturesShowScreenshots = true
    @AppStorage(CapturePreset.standingKey) private var capturePreset = ""
    @AppStorage(CapturePreset.key) private var capturePresets: Data?
    @AppStorage(CaptureEditor.warnsKey) private var capturesWarn = true
    @AppStorage(CaptureEditor.asksToDeleteKey) private var capturesAskToDelete = true
    @AppStorage(CaptureEditor.rulerZoomsKey) private var captureRulerZooms = true
    @AppStorage(CaptureExportPanel.compactKey) private var captureExportCompact = false
    @AppStorage(TabManager.swipeNavigationKey) private var swipeNavigation = true
    @AppStorage(DevMode.enabledKey) private var developerBar = true
    /// bumped after the default-browser prompt, so the section reads the new answer
    @State private var defaultBrowserCheck = 0
    @AppStorage(AppIconChoice.storageKey) private var iconRaw = AppIconChoice.bundled.rawValue

    private func chooseDownloadsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = DownloadManager.folder
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        $downloadsFolder.undoable("Download Folder").wrappedValue = url.path
    }

    private var currentBrowserLine: String {
        guard let name = DefaultBrowser.currentName else {
            return "Links from other apps don't open in Artemis."
        }
        return "Links from other apps open in \(name)."
    }

    var body: some View {
        SettingsPage {
            SettingsCard(title: "Default Browser") {
                let _ = defaultBrowserCheck
                Group {
                    if DefaultBrowser.isArtemis {
                        HStack(spacing: 10) {
                            // a hand-drawn sheen, so the heart keeps its colour in an inactive window
                            let tint = (AppIconChoice(rawValue: iconRaw) ?? .bundled).glyph
                            ZStack {
                                Image(systemName: "heart.fill")
                                    .foregroundStyle(LinearGradient(colors: [tint.light, tint.base], startPoint: .top, endPoint: .bottom))
                                Image(systemName: "heart.fill")
                                    .foregroundStyle(LinearGradient(colors: [.white.opacity(0.5), .clear], startPoint: .top, endPoint: .center))
                                Image(systemName: "heart")
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                            .font(.system(size: 24, weight: .ultraLight))
                            .shadow(color: tint.base.opacity(0.45), radius: 3, y: 1)
                            Text("We're the default, and we love you for it.")
                                .font(.body)
                        }
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    } else {
                        SettingsPlainRow(title: currentBrowserLine) {
                            Button("Make Default") {
                                Task {
                                    await DefaultBrowser.makeArtemis()
                                    defaultBrowserCheck += 1
                                }
                            }
                            .buttonStyle(.glassProminent)
                        }
                    }
                }
                .settingsAnchor(.defaultBrowser)

                SettingsPlainRow(
                    title: "Import from another browser",
                    info: "Brings bookmarks, history, spaces and passwords into the profile you choose."
                ) {
                    Button("Import…") {
                        ImportModel.open(in: tabManager)
                        BrowserWindows.shared.window(of: tabManager)?.makeKeyAndOrderFront(nil)
                    }
                }
                .settingsAnchor(.importBrowser)
            }

            SettingsCard(title: "Navigation") {
                SettingsToggle(
                    title: "Swipe between pages",
                    info: "Swipe left or right with two fingers to go back or forward.",
                    isOn: Binding(
                        get: { swipeNavigation },
                        set: { on in
                            swipeNavigation = on
                            for manager in BrowserWindows.shared.allManagers {
                                for tab in manager.allTabs { tab.madeWebView?.allowsBackForwardNavigationGestures = on }
                            }
                        }
                    ).undoable("Swipe Navigation"))
                .settingsAnchor(.swipeNavigation)
                SettingsToggle(
                    title: "Developer Mode on local sites",
                    info: "On localhost and other local dev servers, the toolbar shows the full address, console errors, "
                        + "the Web Inspector and responsive sizes. Turn it on for any other site from its site settings or the View menu.",
                    isOn: Binding(
                        get: { developerBar },
                        set: { on in
                            developerBar = on
                            DevMode.enabledChanged()
                        }
                    ).undoable("Developer Mode"))
                .settingsAnchor(.developerBar)
            }

            SettingsCard(title: "Downloads") {
                SettingsPlainRow(title: "Save downloads to") {
                    Text((DownloadManager.folder.path as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") { chooseDownloadsFolder() }
                }
                .settingsAnchor(.downloadsFolder)
                SettingsToggle(
                    title: "Ask where to save each file",
                    isOn: $downloadsAsk.undoable("Download Prompt"))
                .settingsAnchor(.downloadsAsk)
            }

            if Addons.shared.installed.contains(.capture) { SettingsCard(title: "Captures") {
                SettingsToggle(
                    title: "Show macOS screenshots in Library",
                    isOn: $capturesShowScreenshots.undoable("Screenshots in Library"))
                .settingsAnchor(.capturesScreenshots)
                SettingsPopUp(
                    title: "Apply to every capture",
                    info: "A preset dresses, redacts and sizes a capture as it is taken. Make your own in the capture editor.",
                    selection: $capturePreset,
                    options: [(value: "", label: "Nothing")] + CapturePreset.decoded(capturePresets).map { (value: $0.id.uuidString, label: $0.name) })
                .settingsAnchor(.capturesPreset)
                CapturePresetRows()
                SettingsPlainRow(title: "Export panel") {
                    GlassSegments(
                        title: "Export panel", selection: $captureExportCompact.undoable("Export Panel"),
                        options: [(false, "Large"), (true, "Compact")])
                }
                .settingsAnchor(.capturesExport)
                SettingsToggle(
                    title: "Warn about sensitive text",
                    info: "Before a capture is copied, saved or shared with an email address, card number, password or key still readable. Captures are read on this Mac.",
                    isOn: $capturesWarn.undoable("Sensitive Text Warning"))
                .settingsAnchor(.capturesWarn)
                SettingsToggle(
                    title: "Ask before deleting a capture",
                    info: "Closing the capture editor deletes the capture and its changes. Export, copy or drag it out first to keep it.",
                    isOn: $capturesAskToDelete.undoable("Ask Before Deleting"))
                .settingsAnchor(.capturesAskToDelete)
                SettingsToggle(
                    title: "Magnify a ruler's edge",
                    info: "Hold 1 or 2 for a ruler, then ⇧ and an arrow to pick an end. A lens shows that end's pixels enlarged while you move it.",
                    isOn: $captureRulerZooms.undoable("Ruler Lens"))
                .settingsAnchor(.capturesRulerZoom)
            } }
        }
    }
}
