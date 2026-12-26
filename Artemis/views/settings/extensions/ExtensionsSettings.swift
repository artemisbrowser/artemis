// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// the extensions manager: install, toggle, pin to the url bar, inspect permissions, remove.
/// the master switch disables every extension without forgetting each one's own state
struct ExtensionsSettings: View {
    @Environment(ExtensionManager.self) private var extensions
    @State private var addError: String?
    @State private var isAdding = false
    @State private var storeURL = ""
    @State private var pendingRemoval: (name: String, remove: () -> Void)?

    var body: some View {
        @Bindable var extensions = extensions
        return SettingsPage {
            SettingsHero(
                symbol: SettingsPane.extensions.symbol, title: "Extensions",
                sentence: "From the Chrome Web Store and Firefox Add-ons.")
            SettingsCard {
                SettingsPlainRow(title: "Ad and tracker blocking") {
                    Button("Privacy & Security…") { SettingsView.open(.privacy) }
                }
            }

            SettingsCard(title: "Installed") {
                if extensions.installed.isEmpty, extensions.notLoaded.isEmpty {
                    Text("No extensions installed yet.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsAnchor(.installedExtensions)
                } else if !extensions.installed.isEmpty {
                    ExtensionRows(installed: extensions.installed) { ext in pendingRemoval = (ext.name, { extensions.remove(ext) }) }
                }
                ForEach(extensions.notLoaded) { lost in
                    NotLoadedRow(lost: lost) { pendingRemoval = (lost.name, { extensions.remove(lost) }) }
                        .settingsAnchor(extensions.installed.isEmpty && lost.id == extensions.notLoaded.first?.id ? .installedExtensions : nil)
                }
            }

            SettingsCard(
                title: "Add from a Store",
                info: "Paste a Firefox Add-ons or Chrome Web Store link to install. Chrome Web Store installs may not always work."
            ) {
                HStack {
                    TextField(
                        "Paste a Chrome Web Store or Firefox Add-ons URL", text: $storeURL)
                        .textFieldStyle(.roundedBorder)
                    Button("Install") { installFromStore() }
                        .disabled(isAdding || storeURL.trimmingCharacters(in: .whitespaces).isEmpty)
                        .tooltip("Install from this URL")
                }
                .settingsAnchor(.extensionStore)
            }

            SettingsCard(title: "Suggested") {
                ForEach(CatalogEntry.curated) { entry in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.name).font(.body.weight(.medium))
                            Text(entry.blurb).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Install") { installFromStore(entry.storeURL) }
                            .controlSize(.small)
                            .disabled(isAdding)
                            .tooltip("Install \(entry.name)")
                    }
                    .settingsAnchor(entry.id == CatalogEntry.curated.first?.id ? .suggestedExtensions : nil)
                }
            }

            SettingsCard(
                title: "From Disk",
                info: "Installs an extension folder, a .zip, .xpi or .crx archive, or a Safari extension's app. Some extensions may only partly work."
            ) {
                Button {
                    pickAndInstall()
                } label: {
                    Label(isAdding ? "Adding…" : "Add from Disk…", systemImage: "plus")
                }
                .disabled(isAdding)
                .tooltip("Sideload an unpacked extension")
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsAnchor(.extensionFromDisk)

                if let addError {
                    Text(addError)
                        .font(.caption)
                        .foregroundStyle(.error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .alert(
            "Remove \(pendingRemoval?.name ?? "Extension")?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } })
        ) {
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
            Button("Remove", role: .destructive) {
                pendingRemoval?.remove()
                pendingRemoval = nil
            }
        } message: {
            Text("This deletes the extension and its data from Artemis.")
        }
    }

    private func pickAndInstall() {
        guard let url = ExtensionPicker.run() else { return }
        addError = nil
        isAdding = true
        Task {
            do {
                let ext = try await extensions.installFromDisk(url)
                await ExtensionInstallFlow.finalize(ext, manager: extensions)
            } catch {
                addError = error.localizedDescription
            }
            isAdding = false
        }
    }

    private func installFromStore(_ explicit: String? = nil) {
        let raw = (explicit ?? storeURL).trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: raw), url.scheme?.hasPrefix("http") == true else {
            addError = "Enter a valid https store URL."
            return
        }
        addError = nil
        isAdding = true
        Task {
            do {
                let ext = try await extensions.installFromStore(pageURL: url)
                await ExtensionInstallFlow.finalize(ext, manager: extensions)
                if explicit == nil { storeURL = "" }
            } catch {
                addError = error.localizedDescription
            }
            isAdding = false
        }
    }
}

/// an .artemisboost file, from Settings' Import or opened in Finder
enum BoostFile {
    static let type = UTType("app.artemisbrowser.boost") ?? UTType(filenameExtension: "artemisboost", conformingTo: .json) ?? .json

    /// Finder's file is ours to take while Boosts are offered; otherwise it opens as a page
    static func claims(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == "artemisboost" && BoostInjection.isAvailable
    }

    /// the file and the Boost it holds, never reading more than Import takes
    static func read(_ url: URL) -> (data: Data, boost: Boost)? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1 << 20,
            let data = try? Data(contentsOf: url), let boost = try? JSONDecoder().decode(Boost.self, from: data)
        else { return nil }
        return (data, boost)
    }

    /// asks first, then takes it in as Import does: switched off and unapproved, shown in Settings
    static func open(_ url: URL) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        guard let file = read(url) else {
            alert.messageText = "This file isn't a Boost Artemis can read."
            alert.runModal()
            return
        }
        alert.messageText = "Import a Boost for \(Boost(host: file.boost.host).title)?"
        alert.informativeText = "It arrives switched off. Any CSS or script in it stays off until you review it in Settings."
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if BoostStore.shared.importFile(file.data) {
            SettingsSpotlight.shared.reveal(.boosts)
        } else {
            let taken = NSAlert()
            taken.messageText = "\(Boost(host: file.boost.host).title) already has a Boost, or this one can't be used."
            taken.runModal()
        }
    }
}

/// off until the owner reads it here and approves it
struct BoostsSection: View {
    @State private var removing: UUID?
    @State private var store = BoostStore.shared
    @AppStorage(BoostInjection.enabledKey) private var isEnabled = true
    @AppStorage(BoostInjection.indicatorKey) private var indicator = BoostInjection.Indicator.tint
    @AppStorage(BoostInjection.darkKey) private var dark = BoostInjection.Dark.recolour
    @State private var editing: Boost?
    @State private var reviewing: Boost?
    @State private var newHost = ""
    @State private var importNote: String?

    private func export(_ boost: Boost) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [BoostFile.type]
        panel.nameFieldStringValue = boost.title
        guard panel.runModal() == .OK, let url = panel.url, let data = BoostStore.file(of: boost) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func importBoost() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [BoostFile.type]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let taken = BoostFile.read(url).map { store.importFile($0.data) } == true
        importNote =
            taken
            ? "Imported switched off. Review it, then turn it on."
            : "That file isn't a Boost, or its site already has one."
    }

    var body: some View {
        SettingsCard(
            title: "Boosts",
            info: "Your own style and script for a site and its subdomains. Add * to style every site."
        ) {
            SettingsToggle(title: "Enable Boosts", isOn: $isEnabled.undoable("Boosts"))
                .settingsAnchor(.boostsEnabled)
                .onChange(of: isEnabled) { BoostInjection.refresh() }
            SettingsPopUp(
                title: "Indicator", info: "How the address bar shows a Boost is on for the page.",
                selection: $indicator, options: [(.dot, "Dot"), (.bolt, "Bolt"), (.tint, "Tint")])
                .settingsAnchor(.boostIndicator)
                .disabled(!isEnabled)
            SettingsPopUp(
                title: "Dark", info: "How Dark turns a page dark: each colour rewritten, or a filter over the page.",
                selection: $dark, options: [(.recolour, "Recolour"), (.filter, "Filter")])
                .settingsAnchor(.boostDark)
                .disabled(!isEnabled)
                .onChange(of: dark) { BoostInjection.refresh() }
            ForEach(store.boosts) { boost in
                HStack(spacing: 8) {
                    Toggle(
                        boost.title,
                        isOn: Binding(
                            get: { store.boosts.first { $0.id == boost.id }?.isEnabled ?? false },
                            set: { store.setEnabled(boost, $0) }
                        ).undoable("Boost")
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(boost.title).font(.body.weight(.medium))
                        Text(summary(for: boost)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if BoostInjection.isTrusted(boost) {
                        Button("Edit") { editing = boost }
                            .accessibilityLabel("Edit \(boost.title)")
                    } else {
                        Button("Review…") { reviewing = boost }
                            .accessibilityLabel("Review \(boost.title)")
                    }
                    Button("Export…") { export(boost) }
                        .accessibilityLabel("Export \(boost.title)")
                    Button("Remove", role: .destructive) { removing = boost.id }
                        .accessibilityLabel("Remove \(boost.title)")
                        .confirmationDialog(
                            "Remove \(boost.title)?", isPresented: Binding { removing == boost.id } set: { if !$0 { removing = nil } }
                        ) {
                            Button("Remove", role: .destructive) { store.remove(boost) }
                        }
                }
                .controlSize(.small)
                .disabled(!isEnabled)
            }
            HStack {
                TextField("Add a site (e.g. example.com)", text: $newHost)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(createBoost)
                Button("Add Boost", action: createBoost)
                    .disabled(newHost.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Import…", action: importBoost)
            }
            .settingsAnchor(.boosts)
            if let importNote {
                Text(importNote).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(item: $editing) { boost in
            BoostEditor(boost: boost) { edited in
                store.save(edited)
                editing = nil
            } onCancel: {
                editing = nil
            }
        }
        .sheet(item: $reviewing) { boost in
            BoostReview(boost: boost) { reviewing = nil }
        }
    }

    private func summary(for boost: Boost) -> String {
        let everySite = boost.host == Boost.everySite
        let trusted = BoostInjection.isTrusted(boost)
        var parts: [String] = []
        if boost.style?.css.isEmpty == false { parts.append("Style") }
        if let zaps = boost.zaps, !zaps.isEmpty { parts.append("\(zaps.count) hidden") }
        if !boost.css.isEmpty { parts.append(trusted ? "CSS" : "CSS not applied") }
        if !boost.js.isEmpty, !everySite { parts.append(trusted ? "Script" : "Script not run") }
        return parts.isEmpty ? "Empty" : parts.joined(separator: " · ")
    }

    private func createBoost() {
        guard let created = store.create(host: newHost) else {
            importNote = "Add a site such as example.com that has no Boost yet."
            return
        }
        (newHost, importNote) = ("", nil)
        editing = created
    }
}

/// the CSS and script editor for one Boost
private struct BoostEditor: View {
    @State var boost: Boost
    let onSave: (Boost) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Boost").font(.headline)
            TextField("Site", text: $boost.host)
                .textFieldStyle(.roundedBorder)
            Text("CSS").font(.caption).foregroundStyle(.secondary)
            code($boost.css, height: 140)
            if boost.host != Boost.everySite {
                InfoLabel("Script", info: "Runs once the page has loaded. After you turn a Boost off, reload open pages to stop its script.")
                    .font(.caption).foregroundStyle(.secondary)
                code($boost.js, height: 100)
                Toggle(isOn: Binding { boost.pageAccess == true } set: { boost.pageAccess = $0 ? true : nil }) {
                    InfoLabel("Page access", info: "Lets the script call the site's own code. The site can then see the script.")
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { onSave(boost) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(BoostStore.shared.free(boost.host, for: boost.id) == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func code(_ text: Binding<String>, height: CGFloat) -> some View {
        TextEditor(text: text)
            .font(.system(.caption, design: .monospaced))
            .frame(height: height)
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(.separator))
    }
}

/// a script, or CSS for every site, that came from a backup, sync or another Mac, shown in full before it may apply
struct BoostReview: View {
    let boost: Boost
    let onDone: () -> Void

    private var everySite: Bool { boost.host == Boost.everySite }
    /// only CSS waits for approval: every site's Boost never runs a script
    private var cssOnly: Bool { everySite || boost.js.isEmpty }

    var reach: String {
        let profile = boost.profile.map { "Only in the profile \(BrowserCore.shared.profile($0)?.name ?? "that no longer exists")." }
        let frames = cssOnly ? nil : "It also runs where another site shows \(boost.host) inside its own page."
        let incognito =
            cssOnly ? "It also applies in incognito windows."
            : boost.inPrivate == true ? "Also runs in incognito windows."
            : boost.css.isEmpty ? nil : "Its CSS also applies in incognito windows, but its script doesn't."
        return [profile, frames, incognito].compactMap { $0 }.joined(separator: " ")
    }

    var power: String {
        if everySite { return "It can restyle every page you open, and CSS can send parts of a page to another site." }
        let site = "\(boost.host) and its subdomains"
        if cssOnly { return "It can restyle \(site), and CSS can send parts of its pages to another site." }
        return "It can read and change everything on \(site), including what you type there"
            + (boost.pageAccess == true ? ", and call the site's own code." : ".")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(everySite ? "Apply this CSS on every site?" : cssOnly ? "Apply this CSS on \(boost.host)?" : "Run this script on \(boost.host)?")
                .font(.headline)
            Text(power).font(.callout).foregroundStyle(.secondary)
            if !reach.isEmpty { Text(reach).font(.callout) }
            ScrollView {
                Text(everySite ? boost.css : [boost.css, boost.js].filter { !$0.isEmpty }.joined(separator: "\n\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(height: 180)
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(.separator))
            HStack {
                Button(cssOnly ? "Delete CSS" : "Delete Code", role: .destructive) {
                    if var cleared = BoostStore.shared.boosts.first(where: { $0.id == boost.id }) {
                        (cleared.css, cleared.js) = ("", "")
                        BoostStore.shared.put(cleared, unsaved: !BoostStore.shared.isSaved(cleared))
                    }
                    onDone()
                }
                Spacer()
                Button("Not Now", action: onDone)
                    .keyboardShortcut(.cancelAction)
                Button(cssOnly ? "Apply CSS" : "Run Script") {
                    Task {
                        guard await OwnerUnlock.check(cssOnly ? "approve a Boost's CSS" : "approve a Boost's script") else { return }
                        BoostInjection.trust(boost)
                        onDone()
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

/// one card row of every installed extension, built only as it scrolls into view
struct ExtensionRows: View {
    let installed: [InstalledExtension]
    let onRemove: (InstalledExtension) -> Void

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(installed) { ext in
                if ext.id != installed.first?.id { Divider().padding(.vertical, 10) }
                ExtensionRow(ext: ext) { onRemove(ext) }
                    .settingsAnchor(ext.id == installed.first?.id ? .installedExtensions : nil)
            }
        }
    }
}

/// one row in the installed list: icon + identity, enable/pin controls, and a
/// disclosure of the permissions the extension was granted
struct ExtensionRow: View {
    @Environment(ExtensionManager.self) private var extensions
    let ext: InstalledExtension
    let onRemove: () -> Void
    /// read once — it comes off the manifest file on disk
    @State private var coverage: (bridged: [String], missing: [String]) = ([], [])

    private var otherProfiles: [Profile] {
        (extensions.tabManager?.profiles ?? []).filter { $0.id != extensions.currentProfile }
    }

    private func enabled(in profile: UUID) -> Binding<Bool> {
        Binding(
            get: { ext.profiles.contains(profile) },
            set: { extensions.setEnabled(ext, $0, in: profile) }
        ).undoable(ext.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(ext.name).font(.body.weight(.semibold)).lineLimit(1)
                    Text([ext.version.map { "v\($0)" }, ext.source.label].compactMap(\.self).joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !otherProfiles.isEmpty {
                    Menu("Also in") {
                        ForEach(otherProfiles) { profile in
                            Toggle(profile.name, isOn: enabled(in: profile.id))
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .tooltip("Use \(ext.name) in other profiles too")
                }
                Toggle("Use \(ext.name) in this profile", isOn: enabled(in: extensions.currentProfile))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tooltip("Use \(ext.name) in this profile")
            }

            if let summary = ext.summary, !summary.isEmpty {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 6) {
                Text("Allow in incognito")
                InfoButton(ext.refusesIncognito
                    ? "This extension doesn't run in incognito windows."
                    : "It can see and change pages in incognito windows.")
                Spacer()
                Toggle("Allow \(ext.name) in incognito", isOn: Binding(
                    get: { ext.allowsIncognito }, set: { extensions.setAllowsIncognito(ext, $0) }
                ).undoable("\(ext.name) in Incognito"))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(ext.refusesIncognito)
            }
            .font(.callout)

            if ext.refusesMoreSites || ext.scriptSitesAllowed == false || !ext.extraSites.isEmpty || !ext.extraPermissions.isEmpty {
                HStack(spacing: 6) {
                    Text("Access since install")
                    InfoButton(
                        ((ext.extraPermissions.sorted() + ext.extraSites.sorted()).isEmpty
                            ? "" : "Allowed: " + (ext.extraPermissions.sorted() + ext.extraSites.sorted()).joined(separator: ", ") + ". ")
                            + (ext.refusesMoreSites ? "It can't ask about other sites. " : "")
                            + "Reset to be asked again.")
                    Spacer()
                    Button("Reset") { extensions.resetExtraAccess(ext) }
                        .controlSize(.mini)
                        .tooltip("Forget what \(ext.name) was allowed or refused since you installed it")
                }
                .font(.callout)
            }

            // the master switch unloads every context, and another profile's isn't this one's
            if extensions.isMasterEnabled, ext.profiles.contains(extensions.currentProfile), !ext.context.isLoaded {
                Text("This extension couldn't start.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !ext.requestedPermissionLabels.isEmpty || !ext.requestedHostLabels.isEmpty {
                DisclosureGroup("Permissions") {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(ext.requestedPermissionLabels, id: \.self) { p in
                            Label(p, systemImage: "key.fill").font(.caption)
                        }
                        ForEach(ext.requestedHostLabels, id: \.self) { h in
                            Label(h, systemImage: "globe").font(.caption)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                }
                .font(.caption)
            }

            DisclosureGroup("Diagnostics") {
                VStack(alignment: .leading, spacing: 3) {
                    diag("Manifest", "v\(Int(ext.webExtension.manifestVersion))")
                    diag("Background", ext.webExtension.hasBackgroundContent
                        ? (ext.webExtension.hasPersistentBackgroundContent ? "persistent" : "event page")
                        : "none")
                    diag("Content scripts", ext.webExtension.hasInjectedContent ? "yes" : "no")
                    diag("Options page", ext.webExtension.hasOptionsPage ? "yes" : "no")
                    diag("Commands", ext.webExtension.hasCommands ? "yes" : "no")
                    diag("Loaded", ext.context.isLoaded ? "running" : "stopped")
                    if !coverage.bridged.isEmpty {
                        diag("Filled in by Artemis", coverage.bridged.joined(separator: ", "))
                    }
                    if !coverage.missing.isEmpty {
                        diag("Not available", coverage.missing.joined(separator: ", "))
                    }
                    if let errorText = ext.loadErrorText {
                        Text("Reported by the extension").font(.caption).padding(.top, 2)
                        Text(errorText).font(.caption2.monospaced()).textSelection(.enabled)
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            }
            .font(.caption)

            HStack(spacing: 12) {
                Button(ext.isPinned ? "Unpin from URL Bar" : "Pin to URL Bar") {
                    Binding(get: { ext.isPinned }, set: { _ in extensions.togglePin(ext) })
                        .undoable("URL Bar Pin").wrappedValue.toggle()
                }
                .controlSize(.small)
                .disabled(!ext.isEnabled)

                if ext.webExtension.hasOptionsPage {
                    Button("Options") {
                        extensions.openOptionsPage(for: ext)
                    }
                    .controlSize(.small)
                    .disabled(!extensions.isMasterEnabled || !ext.profiles.contains(extensions.currentProfile))
                }

                Spacer()

                Button("Remove", role: .destructive, action: onRemove)
                    .controlSize(.small)
                    .accessibilityLabel("Remove \(ext.name)")
            }
        }
        .onAppear { coverage = ExtensionManager.permissionCoverage(of: ext.webExtension.manifest) }
    }

    private func diag(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.caption)
            Spacer()
            Text(value).font(.caption.monospaced())
        }
    }

    @ViewBuilder private var icon: some View {
        if let image = ext.icon(size: 32) {
            Image(nsImage: image).resizable().interpolation(.high)
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: Radius.field, style: .continuous))
        } else {
            Self.placeholder
        }
    }

    static var placeholder: some View {
        RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
            .fill(.quaternary)
            .frame(width: 32, height: 32)
            .overlay(Image(systemName: "puzzlepiece.extension.fill").foregroundStyle(.secondary))
    }
}

/// a saved extension that didn't load: what it was, why, and Reinstall where its store can send it again
struct NotLoadedRow: View {
    @Environment(ExtensionManager.self) private var extensions
    let lost: NotLoadedExtension
    let onRemove: () -> Void
    @State private var failure: String?
    private var isReinstalling: Bool { extensions.reinstalling.contains(lost.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ExtensionRow.placeholder
                VStack(alignment: .leading, spacing: 2) {
                    Text(lost.name).font(.body.weight(.semibold)).lineLimit(1)
                    HStack(spacing: 4) {
                        Text("Not loaded · \(lost.record.source.label)")
                        InfoButton(lost.cause + " Nothing of it runs.")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }

            if let failure {
                Text(failure).font(.caption).foregroundStyle(.error)
            }

            HStack(spacing: 12) {
                Spacer()
                if lost.storeID != nil {
                    Button("Reinstall") {
                        Task {
                            do {
                                failure = nil
                                _ = try await extensions.reinstall(lost, confirm: ExtensionConsent.confirm(for:))
                            } catch {
                                failure = error.localizedDescription
                            }
                        }
                    }
                    .controlSize(.small)
                    .disabled(isReinstalling)
                    .tooltip("Download \(lost.name) again from its store")
                }
                Button("Remove", role: .destructive, action: onRemove)
                    .controlSize(.small)
                    .disabled(isReinstalling)
                    .accessibilityLabel("Remove \(lost.name)")
            }
        }
    }
}
