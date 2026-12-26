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
        do {
            try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http")
        } catch {
            guard !isArtemis, !isDeclined(error) else { return }
            let alert = NSAlert()
            alert.messageText = "Artemis couldn't become the default browser."
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// the person kept their browser when macOS asked: a cancel, given as such or beneath a general file error
    static func isDeclined(_ error: any Error) -> Bool {
        let error = error as NSError
        return ([error] + error.underlyingErrors.map { $0 as NSError }).contains {
            $0.domain == NSCocoaErrorDomain && $0.code == NSUserCancelledError
                || $0.domain == NSOSStatusErrorDomain && $0.code == userCanceledErr
        }
    }
}

struct GeneralSettings: View {
    @Environment(TabManager.self) private var tabManager
    @AppStorage(DownloadManager.folderKey) private var downloadsFolder = ""
    @AppStorage(DownloadManager.asksEachTimeKey) private var downloadsAsk = false
    @AppStorage(TabManager.swipeNavigationKey) private var swipeNavigation = true
    @AppStorage(DevMode.enabledKey) private var developerBar = true
    @AppStorage(Haptics.reorderKey) private var hapticsReorder = true
    @AppStorage(Haptics.spaceSwitchKey) private var hapticsSpaceSwitch = true
    @AppStorage(Haptics.resizeStepKey) private var hapticsResizeStep = true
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
                    title: "Haptic feedback when switching spaces",
                    info: "The trackpad taps once when a swipe has gone far enough to switch space.",
                    isOn: $hapticsSpaceSwitch.undoable("Space Switch Haptics"))
                .settingsAnchor(.hapticsSpaceSwitch)
                SettingsToggle(
                    title: "Haptic feedback when reordering tabs",
                    info: "The trackpad taps each time a dragged tab's landing spot moves.",
                    isOn: $hapticsReorder.undoable("Reorder Haptics"))
                .settingsAnchor(.hapticsReorder)
                SettingsToggle(
                    title: "Haptic feedback when resizing in steps",
                    info: "The trackpad taps at each step while you resize the sidebar or the agent panel.",
                    isOn: $hapticsResizeStep.undoable("Resize Haptics"))
                .settingsAnchor(.hapticsResizeStep)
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
        }
    }
}
