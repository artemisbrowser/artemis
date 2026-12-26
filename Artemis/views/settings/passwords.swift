// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Vision
import WebKit

/// one profile's passwords: the logins and passkeys Artemis keeps in the Keychain,
/// and how it offers them
struct PasswordsSettings: View {
    let profileID: Profile.ID
    @AppStorage(PasswordStore.offerToSaveKey) private var offerToSave = true
    @AppStorage(PasswordStore.fillFromSuggestionsKey) private var fillFromSuggestions = true
    @AppStorage(PwnedPasswords.enabledKey) private var checksLeaks = false
    @State private var query: String
    @State private var openSite: String?
    @State private var status: String?
    @State private var editingRecipe: PasswordRecipe?
    @State private var importsFromApple = false
    /// the last Import CSV…, whose kept logins its status line offers to replace
    @State private var csvImport: ApplePasswordsImportRun?
    private var store: PasswordStore { .shared }
    private var logins: [SavedLogin] { store.logins(in: profileID) }
    private var passkeys: [SavedPasskey] { store.passkeys(in: profileID) }

    init(profileID: Profile.ID, query: String = "") {
        self.profileID = profileID
        _query = State(initialValue: query)
    }

    private func matching(_ all: [PasswordSite]) -> [PasswordSite] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter { site in
            site.domain.localizedCaseInsensitiveContains(q)
                || site.accounts.contains { account in
                    account.name.localizedCaseInsensitiveContains(q)
                        || account.logins.contains { $0.title?.localizedCaseInsensitiveContains(q) == true }
                }
        }
    }

    var body: some View {
        if let domain = openSite, let site = PasswordSite.group(logins: logins, passkeys: passkeys)
            .first(where: { $0.domain == domain })
        {
            PasswordSiteDetail(site: site, back: { withAnimation(Motion.panel) { openSite = nil } })
                .transition(Motion.slide(.trailing))
                // every value on the page, an open Edit form's too, leaves the screen when the Mac locks or sleeps
                .onReceive(NotificationCenter.default.publisher(for: OwnerUnlock.away)) { _ in openSite = nil }
        } else {
            // a site that empties drops its unlock, so new logins there ask again
            list.transition(Motion.slide(.leading)).onAppear { openSite = nil }
        }
    }

    private var list: some View {
        let all = PasswordSite.group(logins: logins, passkeys: passkeys)
        let sites = matching(all)
        return VStack(spacing: 0) {
            SettingsSearchField(prompt: "Search websites and usernames", text: $query, count: sites.count)
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .settingsAnchor(.savedPasswords)
            page(sites, of: all.count)
        }
        .sheet(item: $editingRecipe) { PasswordRecipeEditor(recipe: $0) }
        .sheet(isPresented: $importsFromApple) {
            ApplePasswordsImportSheet(run: ApplePasswordsImportRun(profile: profileID)) {
                csvImport = nil
                status = $0
            }
        }
    }

    private func page(_ sites: [PasswordSite], of total: Int) -> some View {
        SettingsPage {
            if store.isUnreadable {
                Label(
                    "Artemis couldn't open its keychain items, so nothing new will be saved. Quit and reopen Artemis, and allow access if macOS asks.",
                    systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.warning)
                    .padding(.horizontal, 10)
            }

            SettingsCard(
                title: total == 0 ? "Passwords" : total == 1 ? "1 Website" : "\(total) Websites",
                info: "Only this profile's. Passkeys made in Artemis stay on this Mac and don't sync to other devices or browsers."
            ) {
                if sites.isEmpty {
                    let none = logins.isEmpty && passkeys.isEmpty
                    VStack(spacing: 6) {
                        Image(systemName: none ? "key.horizontal" : "magnifyingglass")
                            .font(.title.weight(.medium))
                            .foregroundStyle(.tertiary)
                        Text(none ? "No saved passwords yet" : "No results for \u{201C}\(query.trimmingCharacters(in: .whitespaces))\u{201D}")
                            .font(.body.weight(.semibold))
                        Text(none ? "Artemis offers to save one after you sign in." : "Try a website or a username.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                } else {
                    // one lazy row of the card, so only the sites in view lay out; it draws the card's hairlines itself
                    LazyVStack(spacing: 0) {
                        ForEach(Array(sites.enumerated()), id: \.element.id) { index, site in
                            if index > 0 { Divider().padding(.horizontal, 10) }
                            PasswordSiteRow(site: site) {
                                Task {
                                    guard await OwnerUnlock.authenticate(.passwords, "view your saved logins for \(site.domain)") else { return }
                                    withAnimation(Motion.panel) { openSite = site.domain }
                                }
                            }
                            .padding(10)
                        }
                    }
                    .containerValue(\.cardRowInset, 0)
                }
            }

            SettingsCard(
                title: "Suggested Passwords",
                info: "A root you remember plus part of each site's name, offered when you sign up. Unless that part is scrambled, one leaked password makes the others easier to guess."
            ) {
                ForEach(store.recipes(in: profileID)) { recipe in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(recipe.name)
                            Text(recipe.masked(for: "example.com").map { "example.com: " + $0 } ?? "Its scramble key is missing")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Button("Edit") {
                            Task {
                                guard await OwnerUnlock.authenticate(.passwords, "edit your suggested password") else { return }
                                editingRecipe = recipe
                            }
                        }
                        .controlSize(.small)
                    }
                }
                Button("Add Suggested Password…") {
                    editingRecipe = PasswordRecipe(profileID: PasswordStore.stored(profileID))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .settingsAnchor(.suggestedPasswords)
                SettingsToggle(
                    title: "Check roots against known leaks",
                    info: "Asks Have I Been Pwned whether a root has leaked. Only the first 5 characters of its hash leave this Mac.",
                    isOn: $checksLeaks.undoable("Leak Checks"))
                    .settingsAnchor(.leakCheck)
            }

            SettingsCard(title: "Options", info: "These apply to every profile.") {
                SettingsToggle(
                    title: "Offer to save passwords",
                    info: "Asks to save a login to your keychain after you sign in. Incognito windows never save.",
                    isOn: $offerToSave.undoable("Offer to Save Passwords"))
                    .settingsAnchor(.offerToSavePasswords)
                SettingsToggle(
                    title: "Fill from suggestions",
                    info: "Suggests saved logins when you click into a login field.",
                    isOn: $fillFromSuggestions.undoable("Fill from Suggestions"))
                    .settingsAnchor(.fillPasswords)
            }

            SettingsCard(
                title: "Ask for \(OwnerUnlock.method)",
                info: "Locking, sleeping or switching user always asks again. These apply to every profile."
            ) {
                UnlockPicker(
                    .passwords,
                    info: "Covers filling, viewing and copying passwords and codes, and signing in with passkeys."
                )
                .settingsAnchor(.unlockPasswords)
            }

            if !store.neverSave.isEmpty {
                SettingsCard(title: "Never Saved", info: "Sites Artemis won't offer to save a password for, in any profile.") {
                    ForEach(store.neverSave, id: \.self) { host in
                        SettingsPlainRow(title: host) {
                            Button("Remove") { store.setNeverSave(host, false) }.buttonStyle(.link)
                        }
                        .settingsAnchor(host == store.neverSave.first ? .neverSaved : nil)
                    }
                }
            }

            SettingsCard(
                title: "Import & Export",
                info: "Put a CSV from another browser or password manager in Downloads, then import it into this profile. Verification codes come too, and exports save there as plain text."
            ) {
                HStack {
                    Button("Import from Apple Passwords…") { importsFromApple = true }
                        .settingsAnchor(.importApplePasswords)
                    Spacer()
                    Button("Import CSV…") { importCSV() }
                    Button("Export CSV…") { Task { await exportCSV() } }
                        .disabled(logins.isEmpty)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .settingsAnchor(.importExportPasswords)
                if let status {
                    HStack {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let csvImport, !csvImport.report.counts.kept.isEmpty {
                            Button("Replace") {
                                Task {
                                    await csvImport.replace()
                                    self.status = csvImport.report.text
                                }
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                            .disabled(csvImport.isBusy)
                            .tooltip("Write the file's copies over the logins kept as is")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.message = "Choose a password export (.csv)."
        // a picked file in iCloud-synced Documents can be refused (EPERM); Downloads is reliably readable
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let run = ApplePasswordsImportRun(profile: profileID)
        csvImport = run
        Task {
            await run.start(url)
            if case .failed(let message) = run.phase { status = message } else { status = run.report.text }
        }
    }

    private func exportCSV() async {
        let alert = NSAlert()
        alert.messageText = "Export passwords as plain text?"
        alert.informativeText = "Anyone who can open the file can read every password in it. Delete it once you've imported it elsewhere."
        alert.addButton(withTitle: "Export…")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, let export = await store.exportCSV(logins) else { return }
        csvImport = nil
        status = store.writePlaintext(export.text, suggesting: "artemis-passwords.csv", count: export.count)
    }
}

@MainActor
func confirmDelete(_ title: String, _ detail: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: "Delete").hasDestructiveAction = true
    alert.addButton(withTitle: "Cancel")
    return alert.runModal() == .alertFirstButtonReturn
}

/// everything saved for one website (a registrable domain), one row in the list
private struct PasswordSite: Identifiable {
    /// one sign-in on the site: its logins (one per website it was saved on) and passkeys
    struct Account: Identifiable {
        let name: String
        var logins: [SavedLogin] = []
        var passkeys: [SavedPasskey] = []
        var id: String { name }
        /// the login whose password the card shows, edits and copies
        var primary: SavedLogin? { logins.max { $0.updated < $1.updated } }
        var modified: Date? { (logins.map(\.updated) + passkeys.map(\.created)).max() }
    }

    let domain: String
    var accounts: [Account]
    var id: String { domain }
    var hasPasskey: Bool { accounts.contains { !$0.passkeys.isEmpty } }
    /// the host whose favicon stands for the site
    var iconHost: String { accounts.first?.logins.first?.host ?? domain }

    /// group() reads nothing but its arguments and the locale
    private static var last: (logins: [SavedLogin], passkeys: [SavedPasskey], sites: [PasswordSite])?

    static func group(logins: [SavedLogin], passkeys: [SavedPasskey]) -> [PasswordSite] {
        if let last = Self.last, last.logins == logins, last.passkeys == passkeys { return last.sites }
        var sites: [String: [String: Account]] = [:]
        for login in logins {
            let domain = PasswordStore.registrableDomain(login.host) ?? login.host
            sites[domain, default: [:]][login.username, default: Account(name: login.username)].logins.append(login)
        }
        for passkey in passkeys {
            let domain = PasswordStore.registrableDomain(passkey.rpID) ?? passkey.rpID
            sites[domain, default: [:]][passkey.userName, default: Account(name: passkey.userName)].passkeys.append(passkey)
        }
        let grouped = sites.map { domain, accounts in
            PasswordSite(domain: domain, accounts: accounts.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
        .sorted { $0.domain.localizedStandardCompare($1.domain) == .orderedAscending }
        last = (logins, passkeys, grouped)
        return grouped
    }
}

/// the site's favicon filling a rounded tile when it is a tile itself, else inset on a plain one
/// (black under a light icon in light mode); a globe when it has none
private struct SiteIcon: View {
    let host: String
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        ZStack {
            if let icon = FaviconStore.shared.croppedIcon(for: host) {
                if colorScheme == .light, FaviconStore.shared.isLightIcon(for: host) {
                    Color.black.opacity(0.92)
                } else {
                    Rectangle().fill(.background.secondary)
                }
                // a squarish tile fills; a wide or tall one fits whole
                let square = abs(icon.image.size.width / icon.image.size.height - 1) < 0.15
                Image(nsImage: icon.image).resizable().interpolation(.high)
                    .aspectRatio(contentMode: icon.isTile && square ? .fill : .fit)
                    .padding(icon.isTile ? 0 : size * 0.2)
            } else {
                Rectangle().fill(.background.secondary)
                Image(systemName: "globe").resizable().scaledToFit().padding(size * 0.24).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.08)))
    }
}

private struct PasswordSiteRow: View {
    let site: PasswordSite
    let open: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                SiteIcon(host: site.iconHost, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(site.domain).font(.body.weight(.semibold)).lineLimit(1)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if site.hasPasskey {
                    Image(systemName: "person.badge.key.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .tooltip("Has a passkey")
                }
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 3)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .fill(.primary.opacity(isHovering ? 0.06 : 0))
                .padding(-4))
        .onHover { isHovering = $0 }
        .animation(Motion.hover, value: isHovering)
    }

    private var subtitle: String {
        guard site.accounts.count == 1, let account = site.accounts.first else { return "\(site.accounts.count) accounts" }
        return account.name.isEmpty ? "No username" : account.name
    }
}

/// one website's accounts as cards; reached only after a device-owner check
private struct PasswordSiteDetail: View {
    let site: PasswordSite
    let back: () -> Void

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    SiteIcon(host: site.iconHost, size: 64)
                    Text(site.domain).font(.title.weight(.bold))
                    if site.accounts.count > 1 {
                        Text("\(site.accounts.count) accounts").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } header: {
                Button(action: back) {
                    Label("All Passwords", systemImage: "chevron.left").font(.callout.weight(.medium))
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
            }

            ForEach(site.accounts) { account in
                AccountCard(account: account)
            }
        }
        .formStyle(.grouped)
        .background(CaptureShield())
    }
}

/// keeps the hosting window out of screenshots and screen recordings while it is on screen
struct CaptureShield: NSViewRepresentable {
    final class Shield: NSView {
        private weak var shielded: NSWindow?

        override func viewDidMoveToWindow() {
            shielded?.sharingType = .readOnly
            shielded = window
            window?.sharingType = .none
        }

        override func removeFromSuperview() {
            shielded?.sharingType = .readOnly
            super.removeFromSuperview()
        }
    }

    func makeNSView(context: Context) -> Shield { Shield() }
    func updateNSView(_ nsView: Shield, context: Context) {}

    static func dismantleNSView(_ nsView: Shield, coordinator: ()) {
        nsView.window?.sharingType = .readOnly
    }
}

/// the faint rounded highlight under a hovered value, the same inset on every side
private struct HoverPill: ViewModifier {
    let isLit: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(.primary.opacity(isLit ? 0.08 : 0)))
            .contentShape(.rect)
    }
}

/// a value that copies itself when clicked, under a faint pill while hovered
private struct CopyValue: View {
    let value: String
    var shown: String?
    var monospaced = false
    var hovering: Binding<Bool>?
    /// asks the device owner first, as the passwords unlock policy says, and copies concealed
    var secret = false
    /// a code: copied concealed, with no owner check
    var concealed = false
    /// dots in place of the value while true; nil for a value that is never masked
    var masked: Bool?
    @State private var isHovering = false
    @State private var copied = false

    var body: some View {
        Button {
            Task {
                if secret, !(await OwnerUnlock.authenticate(.passwords, "copy this password")) { return }
                if secret || concealed {
                    NSPasteboard.general.copySecret(value)
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                }
                withAnimation(Motion.fade) { copied = true }
                try? await Task.sleep(for: .seconds(1.2))
                withAnimation(Motion.fade) { copied = false }
            }
        } label: {
            // every state stays laid out, so the pill never changes size under the cursor
            ZStack {
                if let masked {
                    Text(String(repeating: "●", count: 12))
                        .font(.system(size: 8))
                        .tracking(2)
                        .opacity(masked && !copied ? 1 : 0)
                }
                Text(shown ?? value)
                    .font(monospaced ? .system(.body, design: .monospaced) : .body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .opacity(masked == true || copied ? 0 : 1)
                Label("Copied", systemImage: "doc.on.doc.fill")
                    .opacity(copied ? 1 : 0)
            }
            .frame(height: 17)
            .foregroundStyle(.secondary)
            .modifier(HoverPill(isLit: isHovering || copied))
        }
        .buttonStyle(.plain)
        .onHover { over in
            isHovering = over
            hovering?.wrappedValue = over
        }
        .animation(Motion.hover, value: isHovering)
        .tooltip(copied ? "Copied" : "Click to copy", spoken: masked == true ? "Hidden" : shown ?? value)
    }
}

/// the current code, grouped for reading, beside the seconds it has left
private struct CodeValue: View {
    let code: OneTimeCode

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let current = code.code(at: context.date)
            let half = current.count / 2
            HStack(spacing: 4) {
                Text("\(code.secondsLeft(at: context.date))s")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                CopyValue(
                    value: current, shown: "\(current.prefix(half)) \(current.dropFirst(half))", monospaced: true,
                    concealed: true)
            }
        }
    }
}

/// a website pill whose click opens the native menu: open, copy, edit
private struct WebsitePill: View {
    let login: SavedLogin
    let edit: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button {
            let url = URL(string: login.origin)
            NativeMenu.popUp([
                ("Open Website", { if let url { PasswordSiteDetail.open(url) } }),
                ("Copy Website", {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(login.host, forType: .string)
                }),
                nil,
                ("Edit Websites", edit),
            ])
        } label: {
            Text(login.host)
                .foregroundStyle(.secondary)
                .modifier(HoverPill(isLit: isHovering))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(Motion.hover, value: isHovering)
    }
}

extension PasswordSiteDetail {
    /// in a new tab of the frontmost browser window, brought forward
    @MainActor
    static func open(_ url: URL) {
        guard let browser = BrowserWindows.shared.browserScope else { return }
        browser.revealTab(browser.newTab(url: url))
    }
}

/// an NSMenu at the pointer, so its items look and behave like the system's
@MainActor
enum NativeMenu {
    final class Item: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    /// nil entries are separators, and an entry without an action shows disabled
    static func popUp(_ entries: [(String, (() -> Void)?)?]) {
        let menu = NSMenu()
        var targets: [Item] = []
        for entry in entries {
            guard let (title, run) = entry else {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            if let run {
                let target = Item(run)
                targets.append(target)
                item.target = target
                item.action = #selector(Item.fire)
            }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        withExtendedLifetime(targets) {}
    }
}

/// nspasteboard.org markers that clipboard managers read
extension NSPasteboard.PasteboardType {
    static let concealed = Self("org.nspasteboard.ConcealedType")
    static let transient = Self("org.nspasteboard.TransientType")
}

extension NSPasteboard {
    /// a password or code for this Mac only, marked so clipboard histories skip it, and cleared after
    /// 90 seconds unless something else was copied since
    func copySecret(_ text: String) {
        prepareForNewContents(with: .currentHostOnly)
        setString(text, forType: .string)
        setString("", forType: .concealed)
        setString("", forType: .transient)
        let copied = changeCount
        Task {
            try? await Task.sleep(for: .seconds(90))
            if changeCount == copied { clearContents() }
        }
    }
}

private struct DraftName: Identifiable {
    let id = UUID()
    var text: String
}

extension PasswordsSettings {
    /// a self-test's stand-in for a tab that can't be captured: the scan throws it
    nonisolated(unsafe) static var tabReadFailure: (any Error)?

    /// the first verification-code QR code showing in `webView`, nil if none shows; throws when the page couldn't be captured or read
    static func oneTimeCodeQR(in webView: WKWebView) async throws -> String? {
        if let tabReadFailure { throw tabReadFailure }
        let image = try await webView.takeSnapshot(configuration: nil)
        guard let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw CocoaError(.fileReadCorruptFile) }
        return try oneTimeCodeQR(in: picture)
    }

    /// the first verification-code QR code in `picture`, nil if none shows; throws Vision's error when it couldn't look
    static func oneTimeCodeQR(in picture: CGImage) throws -> String? {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: picture).perform([request])
        return request.results?.lazy.compactMap(\.payloadStringValue).first { OneTimeCode($0) != nil }
    }
}

/// one account, Passwords-style: values copy on click; Edit turns the card into fields
private struct AccountCard: View {
    let account: PasswordSite.Account
    @State private var password: String?
    @State private var oneTimeCode: OneTimeCode?
    @State private var passwordHovered = false
    @State private var isEditing = false
    @State private var draftNames: [DraftName] = []
    @State private var newName = ""
    @State private var draftPassword = ""
    @State private var draftCode = ""
    @State private var scanNote: String?
    @State private var draftNotes = ""
    @State private var draftTitle = ""
    @State private var draftSites: [String] = []
    @State private var newSite = ""
    private var store: PasswordStore { .shared }

    var body: some View {
        Group {
            if isEditing { editor } else { viewer }
        }
        .onAppear { show(account.logins) }
    }

    /// the password of the latest of `logins`, and the first verification code among them
    private func show(_ logins: [SavedLogin]) {
        password = logins.max { $0.updated < $1.updated }.flatMap(store.password(for:))
        oneTimeCode = logins.lazy.compactMap(store.oneTimeCode(for:)).first
    }

    private var title: String { account.name.isEmpty ? "No username" : account.name }

    /// the username autofill uses, then the account's other sign-in names
    private var names: [String] {
        ([account.name] + (account.primary?.otherNames ?? [])).filter { !$0.isEmpty }
    }

    /// what a sign-in name is, by its shape
    private static func kind(of name: String) -> String {
        if name.contains("@") { return "Email" }
        if name.wholeMatch(of: /\+?[\d\s().-]{6,}/) != nil { return "Phone" }
        return "Username"
    }

    // MARK: Viewing

    private var viewer: some View {
        Section {
            ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                LabeledContent(Self.kind(of: name)) { CopyValue(value: name) }
            }
            if names.isEmpty {
                LabeledContent("Username") { Text("No username").foregroundStyle(.secondary) }
            }
            if let title = account.primary?.title {
                LabeledContent("Title") { CopyValue(value: title) }
            }
            if let password {
                // this page opened through a check, so it shows passwords until the Mac locks or sleeps
                LabeledContent("Password") {
                    CopyValue(
                        value: password, monospaced: true, hovering: $passwordHovered, secret: true,
                        masked: !(passwordHovered && (OwnerUnlock.unlockedAt != nil || OwnerUnlock.isUnlocked(.passwords))))
                }
            }
            if let oneTimeCode {
                LabeledContent("Verification Code") { CodeValue(code: oneTimeCode) }
            }
            if !account.logins.isEmpty {
                LabeledContent(account.logins.count == 1 ? "Website" : "Websites") {
                    VStack(alignment: .trailing, spacing: 2) {
                        ForEach(account.logins) { login in WebsitePill(login: login, edit: beginEditing) }
                    }
                }
            }
            ForEach(account.passkeys) { _ in
                LabeledContent("Passkey") {
                    Label("On this Mac", systemImage: "person.badge.key.fill").foregroundStyle(.secondary)
                }
            }
            if let modified = account.modified {
                LabeledContent("Modified") {
                    Text(modified.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
                }
            }
            if let notes = account.primary?.notes {
                Text(notes).foregroundStyle(.secondary).textSelection(.enabled)
            }
        } header: {
            HStack {
                Text(account.logins.isEmpty ? "Passkey" : title)
                Spacer()
                if account.primary != nil {
                    Button("Edit", action: beginEditing).controlSize(.small)
                }
            }
        }
    }

    // MARK: Editing

    /// the form shows the password and the setup key in clear, so it opens on the check a hovered password needs
    private func beginEditing() {
        Task {
            if OwnerUnlock.unlockedAt == nil, !(await OwnerUnlock.authenticate(.passwords, "edit your saved login")) { return }
            draftNames = (names.isEmpty ? [""] : names).map { DraftName(text: $0) }
            newName = ""
            draftPassword = password ?? ""
            draftCode = oneTimeCode?.setup ?? ""
            scanNote = nil
            draftNotes = account.primary?.notes ?? ""
            draftTitle = account.primary?.title ?? ""
            draftSites = account.logins.map(\.host)
            newSite = ""
            withAnimation(Motion.panel) { isEditing = true }
        }
    }

    @ViewBuilder
    private var editor: some View {
        Section {
            ForEach($draftNames) { $name in
                let isFirst = name.id == draftNames.first?.id
                LabeledContent(isFirst ? "Username" : Self.kind(of: name.text)) {
                    HStack(spacing: 8) {
                        TextField("Username", text: $name.text)
                            .multilineTextAlignment(.trailing)
                            .labelsHidden()
                        if !isFirst {
                            Button("Remove", systemImage: "minus.circle.fill") {
                                draftNames.removeAll { $0.id == name.id }
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                        }
                    }
                }
            }
            HStack {
                TextField("Add", text: $newName, prompt: Text("Add another username, email or phone"))
                    .onSubmit(addName)
                Button("Add", systemImage: "plus.circle.fill", action: addName)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            HStack {
                Text("Editing")
                Spacer()
                Button("Cancel") { withAnimation(Motion.panel) { isEditing = false } }.controlSize(.small)
                Button("Save", action: save)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draftSites.isEmpty || draftPassword.isEmpty || codeIsInvalid)
            }
        }

        Section {
            LabeledContent("Title") {
                TextField("Title", text: $draftTitle, prompt: Text("Optional"))
                    .multilineTextAlignment(.trailing)
                    .labelsHidden()
            }
            LabeledContent("Password") {
                TextField("Password", text: $draftPassword)
                    .font(.system(.body, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .labelsHidden()
            }
            if let host = draftSites.first, let url = URL(string: "https://\(host)/.well-known/change-password") {
                HStack {
                    Spacer()
                    Button("Change Password on Website…") { PasswordSiteDetail.open(url) }
                }
            }
        }

        Section {
            LabeledContent("Setup Key") {
                TextField("Setup Key", text: $draftCode, prompt: Text("Key or otpauth:// link"))
                    .font(.system(.body, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .labelsHidden()
            }
            HStack {
                if let scanNote { Text(scanNote).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Scan QR Code in Current Tab", systemImage: "qrcode.viewfinder") { Task { await scanCode() } }
            }
        } header: {
            Text("Verification Code")
        } footer: {
            if codeIsInvalid {
                Text("That isn't a setup key or otpauth:// link.").font(.caption).foregroundStyle(.error)
            }
        }

        Section(draftSites.count == 1 ? "Website" : "Websites") {
            ForEach(draftSites, id: \.self) { host in
                HStack {
                    Text(host)
                    Spacer()
                    Button("Remove \(host)", systemImage: "minus.circle.fill") {
                        draftSites.removeAll { $0 == host }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                }
            }
            HStack {
                TextField("Add Website", text: $newSite, prompt: Text("Add website"))
                    .onSubmit(addSite)
                Button("Add", systemImage: "plus.circle.fill", action: addSite)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(Self.host(newSite) == nil)
            }
        }

        Section("Notes") {
            TextField("Notes", text: $draftNotes, prompt: Text("Add notes"), axis: .vertical)
                .labelsHidden()
                .lineLimit(3...8)
        }

        Section {
            Button(role: .destructive) {
                let sites = account.logins.map(\.host).joined(separator: ", ")
                if confirmDelete("Delete this password?", "\(title) on \(sites)") {
                    account.logins.forEach(store.delete)
                }
            } label: {
                Text("Delete Password").frame(maxWidth: .infinity)
            }
        }
    }

    /// the host a typed website names, or nil if it doesn't name one
    private static func host(_ typed: String) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespaces).lowercased()
        guard !trimmed.isEmpty else { return nil }
        let url = URL(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)")
        return url?.host().flatMap { $0.contains(".") ? $0 : nil }
    }

    private var codeIsInvalid: Bool {
        !draftCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && OneTimeCode(draftCode) == nil
    }

    /// the first verification-code QR code showing in the frontmost browser tab
    private func scanCode() async {
        guard let webView = BrowserWindows.shared.browserScope?.selectedTab?.webView else { return scanNote = "No page is open to scan." }
        let found: String?
        do { found = try await PasswordsSettings.oneTimeCodeQR(in: webView) } catch { return scanNote = "Couldn't read the current tab. Try scanning again." }
        guard let found else { return scanNote = "No verification-code QR code is showing in the current tab." }
        draftCode = found
        scanNote = "Scanned from the current tab."
    }

    private func addName() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !draftNames.contains(where: { $0.text == name }) else { return }
        draftNames.append(DraftName(text: name))
        newName = ""
    }

    private func addSite() {
        guard let host = Self.host(newSite), !draftSites.contains(host) else { return }
        draftSites.append(host)
        newSite = ""
    }

    private func save() {
        let changedPassword = draftPassword == password ? nil : draftPassword
        let cleaned = draftNames.map { $0.text.trimmingCharacters(in: .whitespaces) }
        let draftUser = cleaned.first ?? ""
        let others = Array(cleaned.dropFirst().filter { !$0.isEmpty })
        let code = OneTimeCode(draftCode)
        let shown = account.primary
        var saved: Set<UUID> = []
        // a value goes only to the logins that held what the form showed for it; the shown login is written last
        for login in account.logins.filter({ $0.id != shown?.id }) + [shown].compactMap({ $0 }) {
            guard draftSites.contains(login.host) else {
                store.delete(login)
                continue
            }
            let sharesPassword = login.id == shown?.id || (password != nil && store.password(for: login) == password)
            store.edit(
                login, username: draftUser, password: sharesPassword ? changedPassword : nil,
                notes: login.notes == shown?.notes ? draftNotes : nil,
                otherNames: login.otherNames == shown?.otherNames ? others : nil,
                title: login.title == shown?.title ? draftTitle : nil)
            // a login with no code takes the form's when it signs in with the shown password
            let held = store.oneTimeCode(for: login)?.setup
            if held != code?.setup, held == oneTimeCode?.setup || (held == nil && sharesPassword) {
                store.setOneTimeCode(code, for: login)
            }
            saved.insert(login.id)
        }
        let kept = Set(account.logins.map(\.host))
        for host in draftSites where !kept.contains(host) {
            let added = store.save(
                origin: "https://\(host)", username: draftUser, password: draftPassword,
                in: account.logins.first?.profile ?? Profile.defaultID)
            store.edit(added, username: draftUser, password: nil, notes: draftNotes, otherNames: others, title: draftTitle)
            if store.oneTimeCode(for: added)?.setup != code?.setup { store.setOneTimeCode(code, for: added) }
            saved.insert(added.id)
        }
        show(store.logins.filter { saved.contains($0.id) })
        withAnimation(Motion.panel) { isEditing = false }
    }
}

/// one suggested password: its root, how each site's name joins it, and what that makes
private struct PasswordRecipeEditor: View {
    @State private var deleting = false
    @State var recipe: PasswordRecipe
    @State private var showsRoot = false
    /// the Mac locked or slept over unsaved typing: the root shows again only behind a new check
    @State private var asksToShow = false
    @State private var sample = "example.com"
    @State private var leakNote: (text: String, color: Color)?
    @AppStorage(PwnedPasswords.enabledKey) private var checksLeaks = false
    @Environment(\.dismiss) private var dismiss
    private var store: PasswordStore { .shared }
    private var isNew: Bool { !store.recipes.contains { $0.id == recipe.id } }
    private var sampleHost: String { URL(string: sample)?.host() ?? sample }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $recipe.name)
                    LabeledContent("Root") {
                        HStack {
                            if showsRoot {
                                TextField("Root", text: $recipe.root)
                            } else {
                                SecureField("Root", text: $recipe.root)
                            }
                            Button {
                                Task {
                                    if !showsRoot, asksToShow {
                                        guard await OwnerUnlock.authenticate(.passwords, "edit your suggested password") else { return }
                                        asksToShow = false
                                    }
                                    showsRoot.toggle()
                                }
                            } label: {
                                Image(systemName: showsRoot ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(showsRoot ? "Hide root" : "Show root")
                        }
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                    }
                    if !recipe.root.isEmpty { StrengthMeter(password: recipe.root) }
                    if let leakNote { Text(leakNote.text).font(.caption).foregroundStyle(leakNote.color) }
                }
                Section {
                    HStack {
                        Picker("Part of its name", selection: $recipe.sitePart) {
                            Text("Whole name").tag(PasswordRecipe.SitePart.name)
                            Text("First letters").tag(PasswordRecipe.SitePart.firstLetters)
                            Text("First letter").tag(PasswordRecipe.SitePart.initial)
                            Text("Scrambled").tag(PasswordRecipe.SitePart.scrambled)
                        }
                        if recipe.sitePart != .scrambled {
                            InfoButton("Easy to remember, but someone who sees one password could guess your others. Scrambled stops that.")
                        }
                    }
                    if recipe.sitePart == .firstLetters {
                        Stepper("\(recipe.letters) letters", value: $recipe.letters, in: 2...12)
                    }
                    if recipe.sitePart == .scrambled {
                        Stepper("\(recipe.letters) characters", value: $recipe.letters, in: 3...12)
                        if !recipe.isUsable {
                            Text("Its scramble key is missing, so it can't make passwords. Switch to another part and back to start a new key.")
                                .font(.caption)
                                .foregroundStyle(.warning)
                        }
                    } else {
                        Picker("Letters", selection: $recipe.letterCase) {
                            Text("lowercase").tag(PasswordRecipe.LetterCase.lower)
                            Text("Capitalised").tag(PasswordRecipe.LetterCase.capitalized)
                            Text("UPPERCASE").tag(PasswordRecipe.LetterCase.upper)
                        }
                    }
                    Picker("Goes", selection: $recipe.siteFirst) {
                        Text("After the root").tag(false)
                        Text("Before the root").tag(true)
                    }
                } header: {
                    InfoLabel(
                        "Each Site Adds",
                        info: "Taken from the site's name: example.com gives example. Scrambled uses characters only Artemis can work out, so it remembers them for you.")
                }
                Section("Preview") {
                    TextField("Website", text: $sample)
                    LabeledContent("Suggests") {
                        Text((showsRoot ? recipe.password(for: sampleHost) : recipe.masked(for: sampleHost)) ?? "Nothing")
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) { deleting = true }
                        .confirmationDialog("Delete this suggested password?", isPresented: $deleting) {
                            Button("Delete", role: .destructive) {
                                store.delete(recipe)
                                dismiss()
                            }
                        }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    store.save(recipe)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(
                    recipe.root.isEmpty || !recipe.isUsable || recipe.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding()
        }
        .frame(width: 440, height: 560)
        // an untouched recipe leaves the screen when the Mac locks or sleeps; one with typing in it stays, its root hidden
        .onReceive(NotificationCenter.default.publisher(for: OwnerUnlock.away)) { _ in
            if store.recipes.contains(recipe) { dismiss() } else { (showsRoot, asksToShow) = (false, true) }
        }
        .onChange(of: recipe.sitePart) {
            guard recipe.sitePart == .scrambled else { return }
            if recipe.key == nil { recipe.key = PasswordRecipe.newKey() }
            recipe.letters = max(recipe.letters, 8)
        }
        .task(id: checksLeaks ? recipe.root : "") {
            leakNote = nil
            guard checksLeaks, !recipe.root.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let count = await PwnedPasswords.count(for: recipe.root)
            guard !Task.isCancelled else { return }
            leakNote =
                switch count {
                case nil: ("Couldn't check for leaks right now.", .secondary)
                case 0?: ("Not in any known leak.", .secondary)
                case let count?: ("Seen in \(count.formatted()) leaks. Pick another root.", .error)
                }
        }
        .background(CaptureShield())
    }
}

extension PasswordStore {
    static let shared = PasswordStore { BrowserCore.shared.profile($0) != nil }

    /// writes plain-text passwords to a file the person picks inside Downloads, readable
    /// by its owner only; anywhere outside Downloads is refused
    func writePlaintext(_ csv: String, suggesting name: String, count: Int) -> String {
        guard
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?
                .resolvingSymlinksInPath()
        else { return "Downloads isn't reachable." }
        let panel = NSSavePanel()
        panel.title = "Export Passwords"
        panel.message = "This file holds \(count) passwords as plain text. Import it, then delete it."
        panel.directoryURL = downloads
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let picked = panel.url else { return "Export cancelled." }
        let url = picked.resolvingSymlinksInPath()
        let folder = url.deletingLastPathComponent().path
        guard folder == downloads.path || folder.hasPrefix(downloads.path + "/") else {
            return "Artemis can only save into Downloads."
        }
        // owner-only from the moment the file exists, and before a byte lands in it
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return "Couldn't save (\(String(cString: strerror(errno))))." }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            guard fchmod(fd, 0o600) == 0 else { throw POSIXError(.EPERM) }
            try handle.write(contentsOf: Data(csv.utf8))
            try handle.close()
        } catch {
            return "Couldn't save (\(error.localizedDescription))."
        }
        return "\(count) passwords saved to Downloads/\(url.lastPathComponent)."
    }
}
