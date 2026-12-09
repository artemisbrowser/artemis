// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// which profile the Profiles pane shows, and which of its pages. Shared so the
/// password key, the command bar and the profile button can open straight to one
@MainActor
@Observable
final class ProfilesNavigator {
    static let shared = ProfilesNavigator()

    nonisolated enum Page { case passwords, autofill, clearData }

    var selected: Profile.ID?
    var page: Page?
    /// a profile just added, whose name field takes the keyboard when it shows
    var naming: Profile.ID?

    /// open Settings on `profile`, at `page` or its overview
    static func show(_ page: Page? = nil, for profile: Profile.ID) {
        shared.selected = profile
        shared.page = page
        SettingsView.open(.profiles)
    }

    /// the profile on show, falling back to the one the browser is in
    var profile: Profile {
        let core = BrowserCore.shared
        return core.profile(selected)
            ?? BrowserWindows.shared.browserScope?.currentProfile ?? core.defaultProfile
    }
}

nonisolated extension ProfilesNavigator.Page {
    var title: String {
        switch self {
        case .passwords: "Passwords"
        case .autofill: "Autofill"
        case .clearData: "Clear Browsing Data"
        }
    }
}

/// Profiles: the identities spaces browse as. A list on the left, the chosen
/// profile on the right, and its passwords and data one level down.
struct ProfilesSettings: View {
    @State private var navigator = ProfilesNavigator.shared

    var body: some View {
        let profile = navigator.profile
        switch navigator.page {
        case .passwords:
            PasswordsSettings(profileID: profile.id)
                .id(profile.id)
                .transition(Motion.slide(.trailing))
        case .autofill:
            AutofillSettings(profileID: profile.id)
                .id(profile.id)
                .transition(Motion.slide(.trailing))
        case .clearData:
            ClearBrowsingDataSettings(profile: profile)
                .id(profile.id)
                .transition(Motion.slide(.trailing))
        case nil:
            overview(profile).transition(Motion.slide(.leading))
        }
    }

    /// the list sits in the same 20pt margins the page beside it draws.
    /// The reader pins the pane to the window, so the two columns share its height
    private func overview(_ profile: Profile) -> some View {
        GeometryReader { geo in
            HStack(alignment: .top, spacing: 0) {
                ProfileList(selection: Binding(get: { profile.id }, set: { navigator.selected = $0 }))
                    .settingsAnchor(.profileList)
                    .frame(width: 220)
                    .frame(maxHeight: .infinity)
                    .padding([.leading, .vertical], 20)
                // one view per profile, so a pending rename commits to the profile it began on
                ProfileDetail(profile: profile)
                    .id(profile.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }
}

// MARK: - List

private struct ProfileList: View {
    @Environment(TabManager.self) private var tabManager
    @Binding var selection: Profile.ID

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                SettingsCard(title: "Your Profiles", info: "Profiles keep your data separate across spaces: logins, cookies, history, favourites and passwords. Any profile can be used by one or more spaces.") {
                    VStack(spacing: 2) {
                        ForEach(tabManager.profiles) { profile in
                            ProfileListRow(
                                profile: profile, spaces: spaces(of: profile),
                                isSelected: profile.id == selection,
                                select: { selection = profile.id },
                                menu: { showMenu(for: profile) })
                        }
                    }
                    // the card pads a row by 10; these rows carry their own selection fill 6 from its edge
                    .padding(-4)
                }
                Button(action: add) {
                    Label("New Profile", systemImage: "plus")
                        .font(.body.weight(.medium))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .scrollIndicators(.never)
    }

    private func spaces(of profile: Profile) -> [Space] {
        tabManager.spaces.filter { $0.profileID == profile.id }
    }

    private func showMenu(for profile: Profile) {
        NativeMenu.popUp([
            ("Rename…", {
                selection = profile.id
                ProfilesNavigator.shared.naming = profile.id
            }),
            nil,
            ("Delete Profile…", profile.isDefault ? nil : {
                guard ProfileDeletion.confirm(profile, in: tabManager) else { return }
                if selection == profile.id { selection = Profile.defaultID }
                tabManager.deleteProfile(profile)
            }),
        ])
    }

    private func add() {
        let profile = tabManager.createProfile(name: uniqueName(), icon: "person.crop.circle")
        ProfilesNavigator.shared.naming = profile.id
        selection = profile.id
    }

    /// "New Profile", then "New Profile 2", so a second press never makes a twin
    private func uniqueName() -> String {
        let names = Set(tabManager.profiles.map(\.name))
        var name = "New Profile"
        var n = 2
        while names.contains(name) {
            name = "New Profile \(n)"
            n += 1
        }
        return name
    }
}

/// a profile's colour: its first space's accent, grey while no space uses it
@MainActor
private func profileTint(_ spaces: [Space]) -> Color {
    spaces.first?.appearance.accent ?? .gray
}

private struct ProfileListRow: View {
    let profile: Profile
    let spaces: [Space]
    let isSelected: Bool
    let select: () -> Void
    let menu: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: 10) {
                Circle()
                    .fill(profile.displayColor)
                    .frame(width: 7, height: 7)
                SpaceGlyph(icon: profile.icon, size: 13)
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(profileTint(spaces).gradient, in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text(profile.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Text(spaces.isEmpty ? "Not used" : spaces.count == 1 ? "1 space" : "\(spaces.count) spaces")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.22) : .primary.opacity(isHovering ? 0.05 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            Button(action: menu) {
                Image(systemName: "ellipsis")
                    .font(.callout.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(.primary.opacity(0.08), in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 9)
            .opacity(isHovering || isSelected ? 1 : 0)
            .tooltip("More")
            .accessibilityLabel("More for \(profile.name)")
        }
        .onHover { isHovering = $0 }
        .animation(Motion.hover, value: isHovering)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Detail

private struct ProfileDetail: View {
    @Environment(TabManager.self) private var tabManager
    @Environment(ExtensionManager.self) private var extensions
    let profile: Profile
    @State private var name = ""
    @State private var showingIconPicker = false
    @State private var siteCount: Int?
    @State private var isRenaming = false
    @FocusState private var nameFocused: Bool

    private var spaces: [Space] { tabManager.spaces.filter { $0.profileID == profile.id } }

    /// the ring-selected swatch: the stored colour, or the deterministic default for this profile
    private var selectedColorRaw: String {
        if let color = profile.color { return color }
        let all = ProfileColor.allCases
        return all[abs(profile.id.hashValue) % all.count].rawValue
    }

    private var extensionSummary: String {
        let count = extensions.installed.filter { $0.profiles.contains(profile.id) }.count
        return count == 0 ? "None enabled" : count == 1 ? "1 enabled" : "\(count) enabled"
    }

    var body: some View {
        SettingsPage {
            header

            SettingsCard(title: "Your Data") {
                DataRow(
                    title: "Passwords", detail: passwordSummary, symbol: "key.fill", tint: .green
                ) { open(.passwords) }
                DataRow(title: "Autofill", detail: autofillSummary, symbol: "creditcard.fill", tint: .blue) {
                    open(.autofill)
                }
                DataRow(
                    title: "Clear Browsing Data",
                    detail: siteCount.map { $0 == 1 ? "1 site storing data" : "\($0) sites storing data" },
                    symbol: "trash.fill", tint: .red
                ) { open(.clearData) }
                DataRow(title: "Extensions", detail: extensionSummary, symbol: "puzzlepiece.extension.fill", tint: .purple) {
                    SettingsView.open(.extensions)
                }
            }

            SettingsCard(title: "Search") {
                // an engine whose bang is gone stays listed, so the row never reads blank
                let engines = SearchEngine.allCases + Bangs.custom.map { SearchEngine.bang($0.trigger) }
                SettingsPopUp(
                    title: "Search engine", info: "Add your own, like a self-hosted SearXNG, in Search.",
                    selection: bind(\.searchEngine, "Search Engine"),
                    options: (engines.contains(profile.searchEngine) ? engines : engines + [profile.searchEngine])
                        .map { (value: $0, label: $0.label) }
                )
                .settingsAnchor(.searchEngine)
                // the ⓘ stays outside the disabled toggle: it's what says why it's off
                SettingsPlainRow(
                    title: "Search engine suggestions",
                    info: SearchSuggest.supports(profile.searchEngine)
                        ? "Shows \(profile.searchEngine.label) completions in the command bar by sending them what you type. Never used in incognito windows."
                        : "Artemis can't get completions from \(profile.searchEngine.label), so this is unavailable."
                ) {
                    Toggle("Search engine suggestions", isOn: bind(\.suggestsSearches, "Search Suggestions"))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .disabled(!SearchSuggest.supports(profile.searchEngine))
                }
                .settingsAnchor(.searchSuggestions)
                SettingsPlainRow(title: "Bangs and shortcuts") {
                    Button("Search Settings…") { SettingsView.open(.search) }
                }
            }

            SettingsCard(title: "Tabs") {
                SettingsPopUp(
                    title: "Archive tabs after",
                    info: "Today tabs in this profile's spaces that you leave untouched move to the Library. Pinned tabs and favourites are never archived.",
                    selection: bind(\.archiveAfterHours, "Archive Timing"),
                    options: Profile.archiveChoices.map { (value: $0, label: Profile.archiveLabel($0)) }
                )
                .settingsAnchor(.archiveAfter)
            }

            TranslationSection(rules: profile.translationRules)

            if !profile.isDefault {
                Button("Delete Profile…", role: .destructive) {
                    guard ProfileDeletion.confirm(profile, in: tabManager) else { return }
                    ProfilesNavigator.shared.selected = Profile.defaultID
                    tabManager.deleteProfile(profile)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 10)
                .settingsAnchor(.deleteProfile)
            }
        }
        .onAppear(perform: takeNaming)
        .onChange(of: ProfilesNavigator.shared.naming) { takeNaming() }
        .onDisappear { if isRenaming { commitName() } }
        .task { siteCount = await PrivacyCleaner.siteRecordCount(in: profile) }
    }

    /// the profile's icon, name and the spaces that use it
    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            Button {
                showingIconPicker.toggle()
            } label: {
                SpaceGlyph(icon: profile.icon, size: 28)
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .background(profileTint(spaces).gradient, in: .rect(cornerRadius: Radius.card, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil")
                            .font(.caption.weight(.bold))
                            .frame(width: 22, height: 22)
                            .background(.regularMaterial, in: .circle)
                            .offset(x: 5, y: 5)
                    }
            }
            .buttonStyle(.plain)
            .tooltip("Change Icon")
            .accessibilityLabel("Change Icon")
            .popover(isPresented: $showingIconPicker, arrowEdge: .bottom) {
                IconPicker(
                    icon: Binding(
                        get: { profile.icon }, set: { tabManager.updateProfile(profile, icon: $0) }
                    ).undoable("Profile Icon"), name: profile.name)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if isRenaming {
                        TextField("Name", text: $name, prompt: Text("Profile name"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .font(.title3)
                            .focused($nameFocused)
                            .onSubmit(commitName)
                            .onExitCommand {
                                name = profile.name
                                isRenaming = false
                            }
                            .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
                    } else {
                        Text(profile.name)
                            .font(.title.weight(.bold))
                            .lineLimit(1)
                        Button { beginRename() } label: {
                            Image(systemName: "pencil")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .tooltip("Rename")
                        .accessibilityLabel("Rename")
                    }
                }
                .settingsAnchor(.profileName)
                HStack(spacing: 8) {
                    ForEach(ProfileColor.allCases) { pc in
                        Button {
                            tabManager.updateProfile(profile, color: pc.rawValue)
                        } label: {
                            Circle()
                                .fill(pc.color)
                                .frame(width: 20, height: 20)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white, lineWidth: selectedColorRaw == pc.rawValue ? 2.5 : 0)
                                )
                                .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
                        }
                        .buttonStyle(.plain)
                        .help(pc.rawValue.capitalized)
                    }
                }
                .padding(.top, 4)

                if spaces.isEmpty {
                    HStack(spacing: 6) {
                        Text("Not used by a space yet").foregroundStyle(.secondary)
                        InfoButton("Choose it from the profile button at the bottom right of the sidebar, or in a space's settings.")
                    }
                    .font(.callout)
                } else {
                    FlowLayout(spacing: 6) {
                        ForEach(spaces) { space in SpaceChip(space: space) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
    }

    /// a profile setting that saves with the session when it changes
    private func bind<Value: Equatable>(_ key: ReferenceWritableKeyPath<Profile, Value>, _ setting: String) -> Binding<Value> {
        Binding(
            get: { profile[keyPath: key] },
            set: {
                profile[keyPath: key] = $0
                tabManager.scheduleSave()
            }
        ).undoable(setting)
    }

    private var passwordSummary: String {
        let store = PasswordStore.shared
        let sites = Set(store.logins(in: profile.id).map(\.host)).count
        let keys = store.passkeys(in: profile.id).count
        switch (sites, keys) {
        case (0, 0): return "None saved"
        case (_, 0): return sites == 1 ? "1 website" : "\(sites) websites"
        case (0, _): return keys == 1 ? "1 passkey" : "\(keys) passkeys"
        default: return "\(sites == 1 ? "1 website" : "\(sites) websites"), \(keys == 1 ? "1 passkey" : "\(keys) passkeys")"
        }
    }

    private var autofillSummary: String {
        let store = AutofillStore.shared
        let places = store.addresses(in: profile.id).count, cards = store.cards(in: profile.id).count
        let parts = [
            places == 0 ? nil : places == 1 ? "1 address" : "\(places) addresses",
            cards == 0 ? nil : cards == 1 ? "1 card" : "\(cards) cards",
        ].compactMap { $0 }
        return parts.isEmpty ? "None saved" : parts.joined(separator: ", ")
    }

    private func open(_ page: ProfilesNavigator.Page) {
        if isRenaming { commitName() }
        withAnimation(Motion.panel) { ProfilesNavigator.shared.page = page }
    }

    /// a profile just added opens straight into naming it
    private func takeNaming() {
        guard ProfilesNavigator.shared.naming == profile.id else { return }
        ProfilesNavigator.shared.naming = nil
        beginRename()
    }

    private func beginRename() {
        name = profile.name
        isRenaming = true
        DispatchQueue.main.async { nameFocused = true }
    }

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != profile.name {
            Binding(get: { profile.name }, set: { tabManager.updateProfile(profile, name: $0) })
                .undoable("Profile Name").wrappedValue = trimmed
        }
        isRenaming = false
    }
}

/// the language pages translate into, and the rules made from the translate button
private struct TranslationSection: View {
    let rules: TranslationRules
    @State private var targets: [Locale.Language] = []

    var body: some View {
        SettingsCard(title: "Translation") {
            SettingsPopUp(
                title: "Translate pages to",
                info: "Pages are translated on this Mac. Rules are made from the translate button while a page is translated.",
                selection: Binding(
                    get: { targets.first { PageTranslation.sameTarget($0, rules.target) } ?? rules.target },
                    set: { rules.setTarget($0) }
                ).undoable("Translation Language"),
                options: targets.map { (value: $0, label: PageTranslation.name(of: $0)) }
            )
            .settingsAnchor(.translateTo)
            ForEach(rules.languages, id: \.self) { code in
                rule("Always translate \(PageTranslation.name(of: Locale.Language(identifier: code)))") {
                    rules.setAlways(code, false)
                }
                .settingsAnchor(code == rules.languages.first ? .translationRules : nil)
            }
            ForEach(rules.sites, id: \.self) { site in
                rule("Never translate \(site)") { rules.setNever(site, false) }
                    .settingsAnchor(rules.languages.isEmpty && site == rules.sites.first ? .translationRules : nil)
            }
        }
        .task { targets = await PageTranslation.targetLanguages() }
    }

    private func rule(_ title: String, remove: @escaping () -> Void) -> some View {
        SettingsPlainRow(title: title) { Button("Remove", action: remove) }
    }
}

/// a space using the profile, in its own icon and accent
private struct SpaceChip: View {
    let space: Space

    var body: some View {
        HStack(spacing: 5) {
            SpaceGlyph(icon: space.icon, size: 11)
                .foregroundStyle(space.appearance.accent)
            Text(space.name)
                .lineLimit(1)
        }
        .font(.callout)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(.primary.opacity(0.07)))
    }
}

/// rows of chips that wrap at the edge
struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, origin) in arrange(subviews, width: bounds.width).origins.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, widest, y + rowHeight)
    }
}

/// one way into a profile's data, Arc-style: a tinted badge, a title, what's
/// there, and an arrow that says it opens a page
private struct DataRow: View {
    let title: String
    let detail: String?
    let symbol: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(tint.gradient))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    if let detail {
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// the one confirmation every delete goes through, saying what goes with it
@MainActor
private enum ProfileDeletion {
    static func confirm(_ profile: Profile, in tabManager: TabManager) -> Bool {
        let store = PasswordStore.shared
        let passwords = store.logins(in: profile.id).count + store.passkeys(in: profile.id).count
        let spaces = tabManager.spaces.filter { $0.profileID == profile.id }.count
        let home = tabManager.core.defaultProfile.name
        var detail = "Its history, favourites, cookies and site data are deleted."
        if passwords > 0 {
            detail += passwords == 1 ? " So is 1 saved password." : " So are \(passwords) saved passwords and passkeys."
        }
        let autofill = AutofillStore.shared
        if !autofill.addresses(in: profile.id).isEmpty || !autofill.cards(in: profile.id).isEmpty {
            detail += " So are its saved addresses and cards."
        }
        if spaces > 0 {
            detail += spaces == 1 ? " Its space moves to \(home)." : " Its \(spaces) spaces move to \(home)."
        }
        let alert = NSAlert()
        alert.messageText = "Delete \(profile.name)?"
        alert.informativeText = detail
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

// MARK: - Clear Browsing Data

/// one profile's clear: its own history, cookies, caches, archive and page text,
/// plus the few things every profile shares
struct ClearBrowsingDataSettings: View {
    @Environment(TabManager.self) private var tabManager
    let profile: Profile

    @State private var range: ClearRange = .all
    @State private var targets: ClearTargets = [.history, .cache]
    @State private var confirming = false
    @State private var working = false
    @State private var siteCount: Int?
    @State private var clearedAt: Date?

    var body: some View {
        SettingsPage {
            SettingsCard(title: profile.name) {
                SettingsPopUp(
                    title: "Time range", selection: $range,
                    options: ClearRange.allCases.map { (value: $0, label: $0.label.capitalizedFirst) }
                )
                .settingsAnchor(.clearTimeRange)
                toggle("Browsing history", .history).settingsAnchor(.clearHistory)
                toggle("Cookies and site data", .siteData).settingsAnchor(.clearCookies)
                toggle("Cached files and images", .cache).settingsAnchor(.clearCache)
                toggle("Archived tabs", .archive).settingsAnchor(.clearArchive)
                toggle("Indexed page text", .pageText).settingsAnchor(.clearPageText)
                toggle("Saved addresses and cards", .autofill).settingsAnchor(.clearAutofill)
                toggle("Agent chats", .agentChats).settingsAnchor(.clearAgentChats)
                toggle("Site permissions", .permissions).settingsAnchor(.clearPermissions)
                if targets.contains(.siteData) {
                    Label("Signs \(profile.name) out of sites.", systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let siteCount {
                    Text(siteCount == 1 ? "1 site storing data" : "\(siteCount) sites storing data")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            SettingsCard(
                title: "Every Profile",
                info: "These aren't kept per profile, so clearing them clears them everywhere. The time range doesn't apply to them."
            ) {
                toggle("Downloads list", .downloads).settingsAnchor(.clearDownloads)
                toggle("Per-site zoom levels", .zoom).settingsAnchor(.clearZoom)
            }

            HStack {
                if let clearedAt {
                    Text("Cleared \(clearedAt.formatted(date: .omitted, time: .shortened)).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Clear…", role: .destructive) { confirming = true }
                    .disabled(targets.isEmpty || working)
            }
            .padding(.horizontal, 10)
            .settingsAnchor(.clearNow)
        }
        .task { siteCount = await PrivacyCleaner.siteRecordCount(in: profile) }
        .confirmationDialog(
            "Clear \(summary) from \(range.label)?", isPresented: $confirming, titleVisibility: .visible
        ) {
            Button("Clear", role: .destructive) { performClear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text((untimed.map { "The time range doesn't apply to \($0). " } ?? "") + "This can't be undone.")
        }
    }

    private func toggle(_ label: String, _ target: ClearTargets) -> some View {
        SettingsToggle(
            title: label,
            isOn: Binding(
                get: { targets.contains(target) },
                set: { on in
                    if on { targets.insert(target) } else { targets.remove(target) }
                }))
    }

    /// the picked items with no timestamps, which a shorter range still clears in full
    private var untimed: String? {
        guard range != .all else { return nil }
        let names: [(ClearTargets, String)] = [
            (.downloads, "the downloads list"), (.zoom, "zoom levels"), (.permissions, "site permissions"),
        ]
        let picked = names.filter { targets.contains($0.0) }.map(\.1)
        guard let last = picked.last else { return nil }
        return picked.count == 1 ? last : picked.dropLast().joined(separator: ", ") + " or " + last
    }

    /// plain-language list of what's about to go, for the confirmation title
    private var summary: String {
        let names: [(ClearTargets, String)] = [
            (.history, "history"), (.siteData, "cookies"), (.cache, "caches"), (.archive, "archived tabs"),
            (.pageText, "page text"), (.autofill, "addresses and cards"), (.agentChats, "agent chats"),
            (.downloads, "the downloads list"), (.zoom, "zoom levels"),
            (.permissions, "site permissions"),
        ]
        let picked = names.filter { targets.contains($0.0) }.map(\.1)
        let list: String
        switch picked.count {
        case 0: list = "nothing"
        case 1: list = picked[0]
        default: list = picked.dropLast().joined(separator: ", ") + " and " + picked[picked.count - 1]
        }
        return targets.subtracting(.shared).isEmpty ? list : "\(profile.name)'s \(list)"
    }

    private func performClear() {
        working = true
        Task {
            await PrivacyCleaner.clear(targets, range: range, in: profile, manager: tabManager)
            siteCount = await PrivacyCleaner.siteRecordCount(in: profile)
            clearedAt = Date()
            working = false
        }
    }
}

private extension String {
    /// "the last hour" → "The last hour", without touching the rest
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
