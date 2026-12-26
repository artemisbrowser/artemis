// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

struct AboutSettings: View {
    @Environment(TabManager.self) private var tabManager
    @AppStorage(Updates.channelKey) private var updateChannel = "release"
    @AppStorage(Reports.enabledKey) private var sendsErrorReports = false
    @AppStorage(ActiveCount.enabledKey) private var countsThisMac = false
    @AppStorage(AppIconChoice.storageKey) private var iconRaw = AppIconChoice.bundled.rawValue
    @AppStorage(WhatsNew.enabledKey) private var showsWhatsNew = true
    @State private var acknowledging = false

    static var version: String {
        "Version \(Updates.running) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"))"
    }

    /// `detail` shows beside the arrow; `info` sits behind the ⓘ
    private func link(_ title: String, info: String? = nil, detail: String? = nil, _ address: String, id: SettingID) -> some View {
        SettingsPlainRow(title: title, info: info) {
            if let detail { Text(detail).foregroundStyle(.secondary) }
            Button {
                guard let url = URL(string: address) else { return }
                tabManager.revealTab(tabManager.newTab(url: url))
            } label: {
                Image(systemName: "arrow.up.right")
            }
            .tooltip("Open \(title)")
            .accessibilityLabel("Open \(title)")
        }
        .settingsAnchor(id)
    }

    var body: some View {
        SettingsPage {
            VStack(spacing: 4) {
                let icon = AppIconChoice(rawValue: iconRaw) ?? .bundled
                Image(nsImage: icon.image(dark: AppIconChoice.iconsAreDark) ?? NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 84, height: 84)
                Text("Artemis").font(.title2.weight(.semibold))
                Text(Self.version).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)

            if Updates.shared.isEnabled {
                SettingsCard(title: "Updates") {
                    SettingsPopUp(
                        title: "Channel",
                        info: "Beta gets new features first and Nightly gets every change as it lands. Both may have bugs, and leaving takes effect at the next update.",
                        selection: Binding(
                            get: { updateChannel },
                            set: { updateChannel = $0; Updates.shared.channelChanged() }
                        ).undoable("Update Channel"),
                        options: [(value: "release", label: "Release"), (value: "beta", label: "Beta"), (value: "nightly", label: "Nightly")])
                    .settingsAnchor(.updateChannel)
                    SettingsToggle(
                        title: "Check for updates automatically",
                        isOn: Binding(
                            get: { Updates.shared.checksAutomatically },
                            set: { Updates.shared.checksAutomatically = $0 }
                        ).undoable("Automatic Updates"))
                    .settingsAnchor(.autoUpdate)
                    SettingsToggle(
                        title: "Install updates automatically",
                        info: "Downloads an update in the background and installs it when you quit. When off, Artemis tells you and waits for you to press Download.",
                        isOn: Binding(
                            get: { Updates.shared.installsAutomatically },
                            set: { Updates.shared.installsAutomatically = $0 }
                        ).undoable("Automatic Installs"))
                    .disabled(!Updates.shared.checksAutomatically)
                    .settingsAnchor(.autoInstall)
                    let flow = Updates.shared.flow
                    SettingsPlainRow(title: "Artemis \(Updates.running)") {
                        Group {
                            switch flow {
                            case .failed(let why), .misplaced(.outside(let why?)): Text(why)
                            default: if let title = flow.title { Text(title) }
                            }
                        }
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        if case .misplaced(let place) = flow { InfoButton(place.info) }
                        Button(flow.offer?.title ?? "Check Now") { Updates.shared.act() }
                            .disabled(flow.isBusy || flow.showsPill && flow.offer == nil)
                    }
                    .settingsAnchor(.checkForUpdates)
                }
            }

            SettingsCard(title: "Tours") {
                SettingsPlainRow(title: "Show onboarding", info: "Plays the intro and the setup cards again.") {
                    Button("Show") {
                        Onboarding.replay.target = tabManager
                        BrowserWindows.shared.window(of: tabManager)?.makeKeyAndOrderFront(nil)
                    }
                }
                .settingsAnchor(.showOnboarding)
                if WhatsNew.note != nil {
                    SettingsPlainRow(title: "What's new in Artemis \(Updates.running)") {
                        Button("Show") {
                            WhatsNew.replay.target = tabManager
                            BrowserWindows.shared.window(of: tabManager)?.makeKeyAndOrderFront(nil)
                        }
                    }
                    .settingsAnchor(.whatsNew)
                }
                SettingsToggle(
                    title: "Show what's new after an update",
                    info: "Plays a short look at what changed the first time an update opens.",
                    isOn: $showsWhatsNew.undoable("What's New"))
                .settingsAnchor(.showWhatsNew)
                link("Changelog", info: "Every release and what changed in it.", WhatsNew.changelog, id: .changelog)
            }

            SettingsCard(title: "Feedback & Community") {
                SettingsPlainRow(title: "Feedback", info: "Report a bug or ask for a feature.") {
                    Button("Send Feedback…") { FeedbackDraft.open(in: tabManager) }
                }
                .settingsAnchor(.sendFeedback)
                SettingsPlainRow(title: "Logs", info: "Recent errors and crash reports in one file. Nothing is sent.") {
                    Button("Export Logs…") { Reports.exportLogs(from: tabManager) }
                }
                .settingsAnchor(.exportLogs)
                link("Discord", info: "Help, ideas and news.", "https://discord.gg/Tn8CcPdt2x", id: .discord)
                link("X", detail: "@artemisbrowser", "https://x.com/artemisbrowser", id: .socialX)
                link("Bluesky", detail: "@artemisbrowser.app", "https://bsky.app/profile/artemisbrowser.app", id: .bluesky)
                link("Reddit", detail: "u/artemisbrowser", "https://www.reddit.com/user/artemisbrowser", id: .reddit)
                link("Source code", info: "Artemis is open source.", "https://github.com/artemisbrowser/artemis", id: .sourceCode)
            }

            SettingsCard(title: "Privacy") {
                SettingsPlainRow(
                    title: "Browsing data", info: "Spaces, tabs and history are files in one folder on this Mac. Cookies and site data are kept by WebKit, passwords in your keychain."
                ) {
                    Text("Stored on this Mac").foregroundStyle(.secondary)
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppStorageLocation.directory])
                    }
                }
                .settingsAnchor(.dataFolder)
                SettingsToggle(
                    title: ActiveCount.title, info: ActiveCount.disclosure, isOn: $countsThisMac.undoable(ActiveCount.title))
                .settingsAnchor(.usageAnalytics)
                SettingsPlainRow(title: "Error reports", info: Reports.disclosure) {
                    Text(sendsErrorReports ? "On" : "Off").foregroundStyle(.secondary)
                    Button("Change…") { SettingsSpotlight.shared.reveal(.errorReports) }
                }
                .settingsAnchor(.errorReportsState)
            }

            SettingsCard(title: "Backup") {
                SettingsPlainRow(
                    title: "Export",
                    info: "Spaces, tabs, favourites, Boosts and some settings in one file."
                ) {
                    Button("Export Backup…") { Task { await BackupIO.export(from: tabManager) } }
                }
                .settingsAnchor(.exportBackup)
                SettingsPlainRow(title: "Restore", info: "Replaces your spaces and tabs, and applies the backup's settings.") {
                    Button("Restore from Backup…") { BackupIO.chooseAndRestore(into: tabManager) }
                }
                .settingsAnchor(.restoreBackup)
            }

            SettingsCard(title: "Reset") {
                SettingsPlainRow(
                    title: "Hard reset", info: "Erases everything Artemis keeps on this Mac and reopens it as new."
                ) {
                    Button("Hard Reset…", role: .destructive) { HardReset.ask() }
                }
                .settingsAnchor(.hardReset)
            }

            VStack(spacing: 12) {
                SettingsCard(title: "Credits") {
                    link(
                        "Licence", detail: "GNU General Public License 3.0",
                        "https://github.com/artemisbrowser/artemis/blob/main/LICENSE", id: .licence)
                    SettingsPlainRow(title: "Acknowledgements", info: "The people and open source work Artemis builds on.") {
                        Button { acknowledging = true } label: { Image(systemName: "chevron.right") }
                            .tooltip("Show Acknowledgements")
                            .accessibilityLabel("Show Acknowledgements")
                    }
                    .settingsAnchor(.acknowledgements)
                    link("Website", detail: "artemisbrowser.app", "https://artemisbrowser.app", id: .website)
                }
                Text("Artemis is made by Fin.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $acknowledging) {
            AcknowledgementsSheet { url in
                acknowledging = false
                tabManager.revealTab(tabManager.newTab(url: url))
            }
        }
    }
}
