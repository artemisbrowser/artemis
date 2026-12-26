// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI
import UniformTypeIdentifiers

/// import from another browser: pick it, choose where each of its profiles lands, tick what to bring
struct ImportSheet: View {
    @Environment(TabManager.self) private var tabManager
    let model: ImportModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.phase {
            case .choosing: chooser
            case .working(let step): progress(step)
            case .done(let landed): summary(landed)
            case .refused: refused
            case .reviewing: review
            }
        }
        .padding(18)
        .frame(width: 420)
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
    }

    // MARK: - Choosing

    @ViewBuilder
    private var chooser: some View {
        Text("Import from Another Browser")
            .font(.title3.weight(.semibold))

        if model.looking, model.browsers.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking for browsers…")
                    .font(.callout)
                    .foregroundStyle(.primary.opacity(0.6))
            }
            .padding(8)
        } else if model.browsers.isEmpty {
            note("No other browser's data was found on this Mac.")
        } else {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.browsers) { browser in
                        browserRow(browser)
                    }
                }
            }
            .frame(maxHeight: 160)
            .fixedSize(horizontal: false, vertical: true)
        }
        Button { model.importBookmarksFile(into: tabManager) } label: {
            HStack(spacing: 10) {
                Image(systemName: "doc.text")
                    .font(.system(size: 15))
                    .foregroundStyle(.primary.opacity(0.6))
                    .frame(width: 20, height: 20)
                Text("Bookmarks File…")
                    .font(.system(size: 13))
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .contentShape(RoundedRectangle(cornerRadius: Radius.field, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(model.reading || model.looking)

        if let browser = model.browser {
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    chosen(browser)
                }
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
        }

        HStack {
            Button("Not Now") { model.cancel(in: tabManager) }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
            Spacer()
            capsule("Import", enabled: model.canImport) { model.run(into: tabManager) }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func chosen(_ browser: ImportedBrowser) -> some View {
        if let wall = browser.wall { self.wall(wall, of: browser) }
        if model.reading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading \(browser.name)…")
                    .font(.callout)
                    .foregroundStyle(.primary.opacity(0.6))
            }
            .padding(8)
        } else {
            note(
                "Nothing in \(browser.name) changes."
                    + (model.available.contains(.passwords)
                        ? " A password already saved here is kept unless \(browser.name)'s is newer." : ""))
            VStack(spacing: 2) {
                ForEach(browser.profiles, id: \.id) { profile in
                    profileRow(profile, alone: browser.profiles.count == 1)
                }
            }
            categories(browser)
            let fresh = browser.profiles.filter { profile in
                model.included.contains(profile.id) && model.destinations[profile.id] == profile.id
                    && !tabManager.profiles.contains { $0.id == profile.id }
            }
            if !fresh.isEmpty {
                note("\(fresh.map(\.name).formatted(.list(type: .and))) will be new \(fresh.count == 1 ? "profile" : "profiles") here.")
            }
            if model.needsKey {
                note(
                    "macOS will ask for your Mac's password so Artemis can read \(browser.name)'s "
                        + "\(model.keyed.formatted(.list(type: .and))). Choose Allow.")
            }
        }
    }

    // MARK: - Browsers and profiles

    private func browserRow(_ browser: ImportedBrowser) -> some View {
        let isOn = model.browser?.id == browser.id
        return Button { model.choose(browser) } label: {
            HStack(spacing: 10) {
                Image(nsImage: Self.icon([browser.bundleID] + browser.aliases))
                    .resizable()
                    .frame(width: 20, height: 20)
                Text(browser.name)
                    .font(.system(size: 13, weight: isOn ? .medium : .regular))
                    .lineLimit(1)
                if browser.profiles.count > 1 {
                    Text(ImportModel.count(browser.profiles.count, "profile"))
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.5))
                }
                Spacer(minLength: 0)
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                    .fill(.primary.opacity(isOn ? 0.08 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: Radius.field, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .disabled(model.reading)
    }

    /// one source profile: whether it comes, what it holds, and which profile here takes it
    private func profileRow(_ profile: ImportedProfile, alone: Bool) -> some View {
        let isOn = model.included.contains(profile.id)
        return HStack(spacing: 8) {
            if !alone {
                Toggle(
                    "Include \(profile.name)",
                    isOn: Binding { isOn } set: { if $0 { model.included.insert(profile.id) } else { model.included.remove(profile.id) } }
                )
                .toggleStyle(.checkbox)
                .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(profile.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(Self.contents(profile))
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Picker("Into", selection: destination(profile)) {
                if !tabManager.profiles.contains(where: { $0.id == profile.id }) {
                    Text("New profile").tag(profile.id)
                }
                ForEach(tabManager.profiles) { here in
                    Text(here.name).tag(here.id)
                }
            }
            .labelsHidden()
            .fixedSize()
            .controlSize(.small)
            .disabled(!isOn)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .opacity(isOn ? 1 : 0.55)
    }

    private func destination(_ profile: ImportedProfile) -> Binding<UUID> {
        Binding(
            get: { model.destinations[profile.id] ?? profile.id },
            set: { model.destinations[profile.id] = $0 })
    }

    /// "3 spaces · 41 tabs · 6 folders", or what else the profile has, and what of it couldn't be read
    static func contents(_ profile: ImportedProfile) -> String {
        let (tabs, folders) = tally(profile.spaces.flatMap { $0.pinned + $0.today })
        var parts: [String] = []
        if !profile.spaces.isEmpty { parts.append(ImportModel.count(profile.spaces.count, "space")) }
        if tabs > 0 { parts.append(ImportModel.count(tabs, "tab")) }
        if folders > 0 { parts.append(ImportModel.count(folders, "folder")) }
        if parts.isEmpty, profile.historyCount > 0 { parts.append(ImportModel.count(profile.historyCount, "page")) }
        if !profile.locked.isEmpty { parts.append(parts.isEmpty ? "Readable once macOS allows it" : "more once macOS allows it") }
        if !profile.unreadable.isEmpty {
            parts.append((parts.isEmpty ? "Couldn't" : "couldn't") + " read " + profile.unreadable.formatted(.list(type: .and)))
        }
        return parts.isEmpty ? "Nothing to import" : parts.joined(separator: " · ")
    }

    /// "Not imported: passkeys (…)", for what the chosen profiles hold that nothing brings across
    static func notImported(_ profiles: [ImportedProfile]) -> String? {
        let all = profiles.flatMap(\.notImported).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return all.isEmpty ? nil : "Not imported: \(all.formatted(.list(type: .and)))."
    }

    private static func tally(_ items: [ImportedItem]) -> (tabs: Int, folders: Int) {
        var out = (tabs: 0, folders: 0)
        for item in items {
            switch item {
            case .tab: out.tabs += 1
            case .split(let panes, _): out.tabs += panes.count
            case .folder(_, _, let children):
                let inner = tally(children)
                out.tabs += inner.tabs
                out.folders += inner.folders + 1
            }
        }
        return out
    }

    // MARK: - Categories

    @ViewBuilder
    private func categories(_ browser: ImportedBrowser) -> some View {
        let available = model.available
        if available.isEmpty, browser.wall == nil {
            note((ImportModel.unread(model.chosen) ?? "Nothing to import from the profiles chosen") + ".")
        }
        if let missing = Self.notImported(model.chosen) { note(missing) }
        ForEach(model.chosen.flatMap(\.caveats), id: \.self) { note($0) }
        VStack(spacing: 2) {
            ForEach(available, id: \.self) { category in
                if category == .passwords, model.passwordsNeedFile {
                    passwordFile
                } else {
                    ImportChoice(
                        Self.symbol(category), category.title, detail(category, of: browser),
                        isOn: selected(category))
                }
            }
        }
    }

    private func selected(_ category: ImportCategory) -> Binding<Bool> {
        Binding(
            get: { model.selection.contains(category) },
            set: { if $0 { model.selection.insert(category) } else { model.selection.remove(category) } })
    }

    private func detail(_ category: ImportCategory, of browser: ImportedBrowser) -> String {
        let profiles = model.chosen
        let sealed = "Readable once macOS allows it"
        func sum(_ value: (ImportedProfile) -> Int) -> Int { profiles.reduce(0) { $0 + value($1) } }
        switch category {
        case .spaces:
            let spaces = sum { $0.spaces.count }
            guard spaces > 0 else { return sealed }
            let (tabs, folders) = Self.tally(profiles.flatMap { $0.spaces.flatMap { $0.pinned + $0.today } })
            return "\(ImportModel.count(spaces, "space")) · \(ImportModel.count(tabs, "tab")) · "
                + ImportModel.count(folders, "folder")
        case .favourites:
            let favourites = sum { $0.favourites.count }
            return favourites > 0 ? "\(ImportModel.count(favourites, "tab")) pinned to the top" : sealed
        case .bookmarks:
            let links = sum { Self.tally($0.bookmarks).tabs }
            return links > 0 ? "\(ImportModel.count(links, "link")) as pinned folders" : sealed
        case .archive:
            let archived = sum { $0.archive.count }
            return archived > 0 ? "\(ImportModel.count(archived, "tab")) \(browser.name) archived" : sealed
        case .history:
            let pages = sum(\.historyCount)
            let line = ImportModel.count(pages, "page")
            return pages > Importers.historyLimit
                ? "\(line). The newest \(Importers.historyLimit.formatted()) per profile come across." : line
        case .cookies:
            return "\(ImportModel.count(sum(\.cookieCount), "cookie")), so you stay signed in"
        case .passwords:
            let logins = sum(\.loginCount)
            return logins > 0 ? "\(ImportModel.count(logins, "login")), into Artemis Passwords" : "Into Artemis Passwords"
        case .searches:
            return "\(ImportModel.count(sum { $0.searches.count }, "site search")) you made, by keyword"
        case .addresses:
            return "\(ImportModel.count(sum { $0.addresses.count }, "address")) for AutoFill"
        case .cards:
            return "\(ImportModel.count(sum(\.cardCount), "card")) for AutoFill"
        case .permissions:
            return "\(ImportModel.count(Set(profiles.flatMap(\.permissions.keys)).count, "site")): refusals stay, the rest ask again"
        case .unblocked:
            return "\(ImportModel.count(Set(profiles.flatMap(\.unblocked).map(ContentBlocker.site(of:))).count, "site")) where you turned \(browser.name)'s blocking off"
        case .extensions:
            return "\(ImportModel.count(sum { $0.extensions.count }, "extension")), as links to add them here"
        }
    }


    private static func symbol(_ category: ImportCategory) -> String {
        switch category {
        case .spaces: "square.stack"
        case .favourites: "star"
        case .bookmarks: "bookmark"
        case .archive: "archivebox"
        case .history: "clock.arrow.circlepath"
        case .cookies: "person.badge.key"
        case .passwords: "key"
        case .searches: "magnifyingglass"
        case .addresses: "person.text.rectangle"
        case .cards: "creditcard"
        case .permissions: "hand.raised"
        case .unblocked: "shield.slash"
        case .extensions: "puzzlepiece.extension"
        }
    }

    /// a browser whose passwords leave only as an exported CSV
    private var passwordFile: some View {
        let hint = model.chosen.lazy.compactMap { if case .csvOnly(let hint) = $0.logins { hint } else { nil } }.first
        return HStack(spacing: 6) {
            Image(systemName: "key")
                .font(.subheadline)
                .foregroundStyle(.primary.opacity(0.5))
                .frame(width: 14)
            Text("Passwords").font(.body.weight(.medium))
            InfoButton((hint.map { $0 + " " } ?? "") + "Bitwarden and 1Password CSVs work too.")
                .font(.subheadline)
            Spacer()
            if let file = model.passwordFile {
                Text(file.lastPathComponent)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Button(model.passwordFile == nil ? "Choose File…" : "Change…") { model.choosePasswordFile() }
                .controlSize(.small)
        }
        .padding(.vertical, 6)
        .padding(.leading, 32)
        .padding(.trailing, 8)
    }

    // MARK: - Walls

    @ViewBuilder
    private func wall(_ wall: Wall, of browser: ImportedBrowser) -> some View {
        switch wall {
        case .fullDiskAccess:
            note("\(browser.name)'s data needs Full Disk Access. macOS turns it on once Artemis is reopened. You can also choose the file its File menu exports.")
            HStack(spacing: 8) {
                Button("Open Privacy Settings") { Self.openPrivacy("Privacy_AllFiles") }
                Button("Check Again") { model.readLive() }
                Button("Choose Exported File…") { model.chooseExport() }
            }
            .controlSize(.small)
            .padding(.horizontal, 8)
        case .exportOnly:
            note("\(browser.name) keeps its data sealed. In \(browser.name), choose File > Export > Bookmarks, then choose that file.")
            Button("Choose Bookmarks File…") { model.chooseBookmarksFile() }
                .controlSize(.small)
                .padding(.horizontal, 8)
        }
    }

    private static func openPrivacy(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    /// the browser's own icon, or a plain one when it's no longer installed
    private static func icon(_ bundleIDs: [String]) -> NSImage {
        guard let app = bundleIDs.lazy.compactMap(NSWorkspace.shared.urlForApplication(withBundleIdentifier:)).first
        else { return NSWorkspace.shared.icon(for: .applicationBundle) }
        return NSWorkspace.shared.icon(forFile: app.path)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.primary.opacity(0.5))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
    }

    // MARK: - Running, and after

    @ViewBuilder
    private func progress(_ step: String) -> some View {
        Text("Importing from \(model.browser?.name ?? "another browser")")
            .font(.title3.weight(.semibold))
        lines(model.landed)
        HStack(spacing: 8) {
            ProgressView(value: model.progress).progressViewStyle(.circular).controlSize(.small)
            Text(model.stopping ? "Stopping…" : step)
                .font(.callout)
                .foregroundStyle(.primary.opacity(0.6))
            Spacer()
            Button("Stop") { model.stop() }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
                .disabled(model.stopping)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func summary(_ landed: [ImportModel.Line]) -> some View {
        let brought = landed.contains { if case .ok = $0 { true } else { false } }
        Text(model.tookBack ? "Removed" : landed.allSatisfy(\.isOK) ? "Imported" : brought ? "Partly imported" : "Nothing imported")
            .font(.title3.weight(.semibold))
        lines(landed)
        HStack {
            if model.canTakeBack {
                Button("Remove What Was Imported…") { Task { await model.reviewTakeBack(in: tabManager) } }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
            }
            Spacer()
            capsule("Done", enabled: true) { model.cancel(in: tabManager) }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private var review: some View {
        let going = model.removal?.going ?? []
        let staying = model.removal?.staying ?? []
        let rows = Self.rows(going) + (staying.isEmpty ? [] : [(text: "Staying", header: true)] + Self.rows(staying))
        Text(
            going.isEmpty ? "Nothing left to remove"
                : model.removal?.changed == true ? "Some of it changed just now. Remove the rest?"
                : "Remove what came in from \(model.receipt?.source ?? "the import")?")
            .font(.title3.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Text(row.text)
                        .font(row.header ? .callout.weight(.semibold) : .callout)
                        .foregroundStyle(row.header ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.top, row.header ? 6 : 0)
                        .accessibilityAddTraits(row.header ? .isHeader : [])
                }
            }
        }
        .frame(maxHeight: 360)
        .fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("Cancel") { model.cancelTakeBack() }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
            Spacer()
            capsule("Remove", enabled: !going.isEmpty) { Task { await model.takeBack(in: tabManager) } }
        }
        .padding(.top, 2)
    }

    private static func rows(_ groups: [(kind: String, names: [String])]) -> [(text: String, header: Bool)] {
        groups.flatMap { group -> [(text: String, header: Bool)] in
            [(text: "\(group.kind) (\(group.names.count))", header: true)] + group.names.map { (text: $0, header: false) }
        }
    }

    private func lines(_ landed: [ImportModel.Line]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(landed.map(Self.look).enumerated()), id: \.offset) { _, look in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: look.symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(look.tint)
                        .frame(width: 14)
                        .padding(.top, 3)
                        .accessibilityLabel(look.status)
                    Text(look.text)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private static func look(_ line: ImportModel.Line) -> (symbol: String, tint: Color, status: String, text: String) {
        switch line {
        case .ok(let text): ("checkmark", .accentColor, "Done", text)
        case .note(let text): ("info.circle", .secondary, "Note", text)
        case .warning(let text): ("exclamationmark.triangle.fill", .orange, "Warning", text)
        case .failed(let text): ("xmark.circle.fill", .red, "Failed", text)
        }
    }

    @ViewBuilder
    private var refused: some View {
        let name = model.browser?.name ?? "The browser"
        Text("\(name)'s \(model.keyed.formatted(.list(type: .and))) need its key")
            .font(.title3.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
        Text("macOS asked for the key and didn't get it. Try again and choose Allow, or import everything else now.")
            .font(.callout)
            .foregroundStyle(.primary.opacity(0.6))
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("Back") { model.phase = .choosing }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button("Import Without Them") { model.run(into: tabManager, withoutKey: true) }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            capsule("Try Again", enabled: true) { model.run(into: tabManager) }
        }
        .padding(.top, 2)
    }

    private func capsule(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!enabled)
    }
}

/// a checkable line in an import sheet: what it is, and how much of it there is
struct ImportChoice: View {
    let symbol: String
    let title: String
    let detail: String
    @Binding var isOn: Bool

    init(_ symbol: String, _ title: String, _ detail: String, isOn: Binding<Bool>) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Image(systemName: symbol)
                            .font(.subheadline)
                            .foregroundStyle(.primary.opacity(0.5))
                            .frame(width: 14)
                        Text(title).font(.body.weight(.medium))
                    }
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                }
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                .fill(.primary.opacity(isOn ? 0.06 : 0)))
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}

extension ImportCategory {
    var title: String {
        switch self {
        case .spaces: "Spaces & tabs"
        case .favourites: "Favourites"
        case .bookmarks: "Bookmarks"
        case .archive: "Archive"
        case .history: "History"
        case .cookies: "Cookies"
        case .passwords: "Passwords"
        case .searches: "Site searches"
        case .addresses: "Addresses"
        case .cards: "Cards"
        case .permissions: "Site permissions"
        case .unblocked: "Sites with blocking off"
        case .extensions: "Extensions"
        }
    }
}
