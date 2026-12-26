// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// Privacy & Security: the native content blocker, incognito, fingerprinting, site
/// permissions and error reports. Clearing a profile's data lives under Profiles.
struct PrivacySettings: View {
    @State private var forgettingAll = false
    @Environment(TabManager.self) private var tabManager
    @AppStorage(SpaceLock.incognitoRequiresUnlockKey) private var incognitoRequiresUnlock = false

    private var blocker = ContentBlocker.shared
    private var permissions: SitePermissionStore { tabManager.currentProfile.sitePermissions }
    /// names whose permissions the card holds, once there is more than one profile
    private var inProfile: String { tabManager.profiles.count > 1 ? " in “\(tabManager.currentProfile.name)”" : "" }
    @AppStorage(FingerprintNoise.enabledKey) private var fingerprintDefence = true
    @AppStorage(LinkCleaner.enabledKey) private var cleansLinks = LinkCleaner.enabledByDefault
    @AppStorage(LinkCopy.swappedKey) private var copiesLinksClean = false
    @AppStorage(Reports.enabledKey) private var sendsErrorReports = false
    @AppStorage(Scripting.allowsJavaScriptKey) private var allowsScriptedJavaScript = false
    @AppStorage(Scripting.showsIncognitoKey) private var showsIncognitoToScripts = true
    @AppStorage(SpotlightIndex.enabledKey) private var showsInSpotlight = SpotlightIndex.enabledByDefault
    @AppStorage(FaviconStore.duckDuckGoFallbackKey) private var faviconsFromDuckDuckGo = true

    var body: some View {
        SettingsPage {
            SettingsCard(title: "Content Blocking", info: "Each switch works on its own. Lists update themselves, as often as each list allows.") {
                SettingsToggle(title: "Block ads & trackers", info: "Stops ads, trackers and pop-up ad pages before they load. A blocked request never leaves your Mac.", isOn: blockingBinding.undoable("Block Ads & Trackers"))
                .disabled(blocker.isUpdating)
                .settingsAnchor(.blockAds)

                ForEach(ContentBlocker.catalog) { list in
                    SettingsToggle(title: list.name, info: list.detail, isOn: Binding(
                            get: { blocker.isOn(list) },
                            set: { blocker.setList(list, enabled: $0) }
                        ).undoable(list.name.capitalized))
                    .disabled(blocker.isUpdating)
                    .settingsAnchor(list.id == "cookies" ? .hideCookies : .hideAnnoyances)
                }

                SettingsToggle(title: "Clean links", info: "Takes out the codes that tell a site who you are or what you clicked. A site with blocking off is left alone.", isOn: $cleansLinks.undoable("Clean Links"))
                    .settingsAnchor(.cleanLinks)

                SettingsToggle(title: "Copy Clean Links with ⌘C", info: "⌘C and Copy Link take tracking out of a copied address, and \(Shortcuts.shared.combo(.copyURL)?.description ?? "holding ⇧") copies it as it is. When off, it's the other way round.", isOn: $copiesLinksClean.undoable("Copy Clean Links with ⌘C"))
                    .settingsAnchor(.copyCleanLinks)

                SettingsPlainRow(title: blocker.statusLine) {
                    if blocker.isUpdating {
                        ProgressView().controlSize(.small)
                    } else {
                        Button {
                            Task { await blocker.updateLists(force: true) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .disabled(!blocker.isActive)
                        .accessibilityLabel("Update Blocklists")
                        .tooltip("Update blocklists now")
                    }
                }
                .foregroundStyle(.secondary)
                .settingsAnchor(.updateBlocklists)
                Text(
                    "Lists by [EasyList](https://easylist.to) (GPL-3.0, CC BY-SA 3.0), [Fanboy](https://fanboy.co.nz) (CC BY 3.0) and [HaGeZi](https://github.com/hagezi/dns-blocklists) (GPL-3.0)."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            SettingsCard(title: "Incognito and Your Data", info: "Nothing from an incognito window is saved. Each profile clears its own history and cookies.") {
                SettingsToggle(title: "Touch ID for incognito windows", info: "Incognito windows lock whenever Artemis isn't the active app. Your password works too.", isOn: Binding(
                        get: { incognitoRequiresUnlock },
                        set: { on in Task { await SpaceLock.shared.setIncognitoRequiresUnlock(on) } }))
                .settingsAnchor(.incognitoTouchID)
                VStack(alignment: .leading, spacing: 2) {
                    SettingsToggle(title: "Keep adult sites out of history", info: "Adult sites are left out of history and suggestions. The check happens on your Mac, and nothing is blocked.", isOn: Binding(
                            get: { blocker.keepsAdultSitesOutOfHistory },
                            set: { blocker.keepsAdultSitesOutOfHistory = $0 }
                        ).undoable("Keep Adult Sites Out of History"))
                    .settingsAnchor(.adultHistory)
                    if blocker.awaitsAdultList {
                        Text("History is paused until the adult-site list downloads.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                SettingsToggle(title: "Site icons from DuckDuckGo", info: "Sites whose own icon can't be found get one from DuckDuckGo, which sees the site's name. Off shows a globe instead.", isOn: $faviconsFromDuckDuckGo.undoable("Site Icons from DuckDuckGo"))
                .settingsAnchor(.faviconsFromDuckDuckGo)
                SettingsPlainRow(title: "Browsing data") {
                    Button("Clear…") { ProfilesNavigator.show(.clearData, for: tabManager.currentProfile.id) }
                }
            }

            SettingsCard(title: "Fingerprint Defence") {
                SettingsToggle(title: "Randomise device readings", info: "Gives each site slightly different hardware readings and hides the fonts you installed, so trackers can't build a stable fingerprint. Takes effect on the next launch.", isOn: $fingerprintDefence.undoable("Fingerprint Defence"))
                .settingsAnchor(.fingerprintDefence)
            }

            SettingsCard(title: "Site Permissions" + inProfile, info: "A site only gets what you granted to its exact origin, in this profile. Answers given in incognito are never saved to disk.") {
                if permissions.sorted.isEmpty {
                    Text(
                        "No site has been given the camera, the microphone, your location, notifications or downloads yet. Artemis asks the first time a site wants one, and remembers your answer here."
                    )
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .settingsAnchor(.sitePermissions)
                } else {
                    ForEach(permissions.sorted) { record in
                        HStack(alignment: .firstTextBaseline) {
                            Text(SitePermissionStore.asker(record.origin))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 12)
                            ForEach(SitePermission.allCases) { permission in
                                if let decision = record.decisions[permission] {
                                    Label(
                                        permission.label,
                                        systemImage: decision == .allow
                                            ? permission.icon : permission.blockedIcon
                                    )
                                    .labelStyle(.iconOnly)
                                    .foregroundStyle(decision == .allow ? .success : .secondary)
                                    .tooltip(
                                        "\(permission.label): "
                                            + (decision == .allow ? "allowed" : "blocked"))
                                }
                            }
                            Button("Forget") { permissions.forget(record.origin) }
                                .buttonStyle(.link)
                        }
                        .settingsAnchor(record.id == permissions.sorted.first?.id ? .sitePermissions : nil)
                    }
                    Button("Forget All Sites", role: .destructive) { forgettingAll = true }
                        .confirmationDialog("Forget what every site may do\(inProfile)?", isPresented: $forgettingAll) {
                            Button("Forget All Sites", role: .destructive) { tabManager.currentProfile.forgetSites() }
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .settingsAnchor(.forgetAllSites)
                }
            }

            SettingsCard(title: "Blocking by Site", info: "Sites where blocking is off, or where trackers, ads or cookie banners differ from the switches above. Change it from a page's site settings. Forget a site to follow them again.") {
                let sites = blocker.sitesOff.union(blocker.siteChoices.keys).sorted()
                if sites.isEmpty {
                    Text("No site has its own blocking yet.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsAnchor(.siteBlocking)
                } else {
                    ForEach(sites, id: \.self) { site in
                        HStack(alignment: .firstTextBaseline) {
                            Text(site)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 12)
                            if blocker.sitesOff.contains(site) {
                                Text("Off").foregroundStyle(.secondary)
                            } else {
                                ForEach(BlockingKind.allCases) { kind in
                                    if let on = blocker.siteChoices[site]?[kind] {
                                        Label(kind.label, systemImage: kind.icon)
                                            .labelStyle(.iconOnly)
                                            .foregroundStyle(on ? .success : .secondary)
                                            .tooltip("\(kind.label): \(on ? "on" : "off")")
                                    }
                                }
                            }
                            Button("Forget") { blocker.forgetSite(site) }
                                .buttonStyle(.link)
                        }
                        .settingsAnchor(site == sites.first ? .siteBlocking : nil)
                    }
                }
            }

            SettingsCard(title: "Automation") {
                SettingsToggle(title: "JavaScript from Apple Events", info: "Lets AppleScript and Shortcuts run code inside your pages. Only turn this on for scripts you trust.", isOn: $allowsScriptedJavaScript.undoable("JavaScript from Apple Events"))
                .settingsAnchor(.appleEventsJavaScript)
                SettingsToggle(title: "Incognito tabs in AppleScript", info: "When off, scripts can't see or change incognito windows' tabs.", isOn: $showsIncognitoToScripts.undoable("Incognito in AppleScript"))
                .settingsAnchor(.incognitoAppleScript)
                SettingsToggle(title: "Spaces and tabs in Spotlight", info: "Spotlight can find your spaces and open tabs, and Siri can go to a space by name. Incognito and locked spaces never appear.", isOn: Binding(
                    get: { showsInSpotlight },
                    set: { showsInSpotlight = $0; SpotlightIndex.enabledDidChange() }
                ).undoable("Spotlight"))
                .settingsAnchor(.spotlight)
            }

            SettingsCard(title: "Reports") {
                SettingsToggle(title: "Send error reports", info: Reports.disclosure, isOn: $sendsErrorReports.undoable("Error Reports"))
                .settingsAnchor(.errorReports)
            }
        }
    }

    private var blockingBinding: Binding<Bool> {
        Binding(get: { blocker.isEnabled }, set: { blocker.isEnabled = $0 })
    }
}
