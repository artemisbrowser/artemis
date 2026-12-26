// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the Agent page's cards for coding agents: which may drive Artemis over MCP, and where
struct AgentSections: View {
    private var bridge = AgentBridge.shared
    private var connector = AgentConnector.shared
    @State private var copied = false
    @State private var format = Self.setups[0].name
    @State private var powersProfile: Profile.ID?

    private static let quoted = "'" + AgentConfig.executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
    private static let setups: [(name: String, command: String)] = [
        ("MCP Configuration", String(decoding: (try? JSONSerialization.data(
            withJSONObject: ["mcpServers": [AgentConfig.server: ["command": AgentConfig.executable, "args": ["mcp"]]]],
            options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)),
        ("Claude Code Command", "claude mcp add --transport stdio artemis -- \(quoted) mcp"),
        ("Codex Command", "codex mcp add artemis -- \(quoted) mcp"),
    ]

    var body: some View {
        @Bindable var bridge = bridge
        let reach = BrowserCore.shared.spaces.filter { bridge.allowedSpaceIDs.contains($0.id) }.count
        return Group {
            SettingsCard(title: "Coding Agents") {
                SettingsToggle(
                    title: !bridge.isEnabled ? "Coding agents can't use Artemis"
                        : reach == 0 ? "Coding agents can use Artemis once you pick a space"
                        : "Coding agents can use Artemis in \(reach) \(reach == 1 ? "space" : "spaces")",
                    info: "Lets MCP clients such as Claude Code read and drive tabs in the spaces you allow. Each new agent asks first.",
                    isOn: $bridge.isEnabled)
                .settingsAnchor(.agentsEnabled)
                if let error = bridge.socketError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            SettingsCard(
                title: "Connect an Agent",
                info: "Add writes Artemis into that agent's own settings file and shows what it wrote. Remove takes out only that."
            ) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(AgentClient.allCases) { client in
                        ConnectTile(client: client, link: connector.links[client], on: bridge.isEnabled, busy: connector.busy != nil) {
                            connect(client, adding: true)
                        }
                    }
                }
                .containerValue(\.cardRowInset, 6)
                .settingsAnchor(.agentConnect)
                ForEach(AgentClient.allCases.filter { connector.links[$0]?.entry != nil }) { client in
                    WrittenRow(client: client, link: connector.links[client]!, busy: connector.busy != nil) { connect(client, adding: false) }
                }
                ForEach(AgentClient.allCases.filter { connector.links[$0]?.error != nil }) { client in
                    Label("\(client.name): \(connector.links[client]!.error!)", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if bridge.isEnabled {
                    let setup = Self.setups.first { $0.name == format } ?? Self.setups[0]
                    SettingsPopUp(title: "Other agents", selection: $format, options: Self.setups.map { ($0.name, $0.name) })
                        .settingsAnchor(.agentSetup)
                    HStack(alignment: .top) {
                        Text(setup.command)
                            .font(.system(.subheadline, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(copied ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(setup.command, forType: .string)
                            copied = true
                        }
                        .controlSize(.small)
                    }
                    .onChange(of: format) { copied = false }
                }
            }
            .task { await connector.refresh() }

            if bridge.isEnabled {
                SettingsCard(title: "What Agents May Do") {
                    AbilityRow(
                        symbol: "square.stack.3d.up", title: "Spaces", sentence: "Read and use tabs in the spaces switched on below.",
                        info: "Incognito windows are never shared.") {}
                    ForEach(BrowserCore.shared.spaces) { space in
                        SettingsToggle(
                            title: space.name,
                            isOn: Binding(
                                get: { bridge.allowedSpaceIDs.contains(space.id) },
                                set: { allowed in
                                    if allowed { bridge.allowedSpaceIDs.insert(space.id) } else {
                                        bridge.allowedSpaceIDs.remove(space.id)
                                    }
                                }))
                        .settingsAnchor(space.id == BrowserCore.shared.spaces.first?.id ? .agentSpaces : nil)
                    }
                    AbilityRow(
                        symbol: "slider.horizontal.3", title: "Powers", sentence: "From reading and clicking pages up to running scripts in them.",
                        info: PowersEditor.detail) {}
                    let profiles = BrowserCore.shared.profiles
                    let shown = profiles.first { $0.id == powersProfile } ?? profiles.first
                    if profiles.count > 1, let shown {
                        SettingsPopUp(
                            title: "Profile",
                            selection: Binding(get: { shown.id }, set: { powersProfile = $0 }),
                            options: profiles.map { ($0.id, $0.name) })
                        .settingsAnchor(.agentPowersProfile)
                    }
                    if let shown { PowersEditor(profile: shown) }
                    SettingsPlainRow(title: "Folder for agent files") {
                        Text(bridge.filesFolder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "None")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Choose…") { Self.chooseFolder().map { bridge.filesFolder = $0 } }
                    }
                    .settingsAnchor(.agentFiles)
                    ForEach(bridge.folders, id: \.self) { folder in
                        SettingsPlainRow(title: (folder.path as NSString).abbreviatingWithTildeInPath) {
                            Button("Remove") { bridge.folders.removeAll { $0 == folder } }
                                .controlSize(.small)
                        }
                        .lineLimit(1)
                        .truncationMode(.middle)
                    }
                    SettingsPlainRow(title: "More folders for files", info: "JavaScript outside pages can read and write these too, with “Files in agent folders” on.") {
                        Button("Add…") {
                            if let folder = Self.chooseFolder(), !bridge.folders.contains(folder) { bridge.folders.append(folder) }
                        }
                    }
                    .settingsAnchor(.agentFolders)
                }

                SettingsCard(title: "Approved Agents") {
                    if bridge.approved.isEmpty {
                        Text("None yet.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .settingsAnchor(.approvedAgents)
                    }
                    ForEach(bridge.approved, id: \.self) { identity in
                        SettingsPlainRow(title: identity) {
                            if let until = bridge.approvedUntil[identity] {
                                Text("Until \(until.formatted(date: .abbreviated, time: .omitted))").foregroundStyle(.secondary)
                            }
                            Button("Forget") { bridge.forget(identity) }
                                .controlSize(.small)
                        }
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .settingsAnchor(identity == bridge.approved.first ? .approvedAgents : nil)
                    }
                }

                SettingsCard(title: "Connected Agents") {
                    if bridge.sessions.isEmpty {
                        Text("No agents connected.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .settingsAnchor(.connectedAgents)
                    }
                    ForEach(bridge.sessions) { session in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text([session.name, session.version].filter { !$0.isEmpty }.joined(separator: " "))
                                if !session.parentPath.isEmpty {
                                    Text(session.parentPath).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 12)
                            Button("Disconnect") { session.close() }
                                .controlSize(.small)
                        }
                        .settingsAnchor(session.id == bridge.sessions.first?.id ? .connectedAgents : nil)
                    }
                    let advanced = BrowserCore.shared.profiles.filter { bridge.powers[$0.id]?.isEmpty == false }
                    if !advanced.isEmpty {
                        Label(
                            "Advanced tools are on in \(advanced.map(\.name).formatted(.list(type: .and))).",
                            systemImage: "exclamationmark.shield")
                            .font(.caption)
                            .foregroundStyle(.warning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    /// Add turns agents on only once the client's config holds the entry
    private func connect(_ client: AgentClient, adding: Bool) {
        Task {
            await connector.change(client, adding: adding)
            if adding, connector.links[client]?.entry != nil, connector.links[client]?.error == nil { bridge.isEnabled = true }
        }
    }

    /// a folder below the home folder and outside ~/Library, so agents never reach all of it
    private static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Agents can read, upload and change files in this folder."
        guard panel.runModal() == .OK, let url = panel.url?.resolvingSymlinksInPath() else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        guard url.path.hasPrefix(home + "/"), !url.path.hasPrefix(home + "/Library"), !CredentialPaths.refuses(url) else {
            let alert = NSAlert()
            alert.messageText = "Choose a folder inside your home folder"
            alert.informativeText = "Not your home folder itself, Library or a store of passwords and keys. Pick or make one that holds only files meant for agents."
            alert.runModal()
            return nil
        }
        return url
    }
}

/// one client: its icon and name over Add, or what stands in the way
private struct ConnectTile: View {
    let client: AgentClient
    let link: AgentLink?
    let on: Bool
    let busy: Bool
    let add: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            icon.frame(width: 32, height: 32)
            Text(client.name).font(.body.weight(.semibold)).lineLimit(1)
            if let link, let target = link.target {
                if link.current {
                    Label("Added", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.secondary)
                } else {
                    let action = !on ? "Turn On and Add" : link.entry == nil ? "Add" : "Update"
                    Button(action, action: add)
                        .accessibilityLabel("\(action), \(client.name)")
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(busy || link.error != nil)
                }
                if client == .claudeCode {
                    Text(AgentConfig.tilde(target))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .tooltip("Runs " + target.path)
                }
            } else {
                Text(link == nil ? " " : "Not on this Mac").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .top)
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: Radius.inner(Radius.card, padding: 6), style: .continuous))
        .opacity(link != nil && link?.target == nil ? 0.6 : 1)
    }

    @ViewBuilder private var icon: some View {
        if let id = client.bundleID, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable()
        } else {
            Image(systemName: "terminal").font(.title2).foregroundStyle(.secondary)
        }
    }
}

/// the entry one client's config holds, exactly as written there, with the way to take it out
private struct WrittenRow: View {
    let client: AgentClient
    let link: AgentLink
    let busy: Bool
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Added to \(client.name)")
                Spacer(minLength: 12)
                Button("Remove", action: remove).controlSize(.small).disabled(busy)
                    .accessibilityLabel("Remove, \(client.name)")
            }
            Text(
                (client == .claudeCode ? "Through \(link.target.map(AgentConfig.tilde) ?? "claude") mcp" : link.target.map(AgentConfig.tilde) ?? "")
                    + (link.current ? "" : " · opens a different copy of Artemis. Press Update."))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(link.entry ?? "")
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// `sentence` is the only visible text under the title; anything longer goes in `info`
private struct AbilityRow<Control: View>: View {
    let picture: Image
    let title: String
    let sentence: String
    var info: String?
    @ViewBuilder var control: Control

    init(symbol: String, title: String, sentence: String, info: String? = nil, @ViewBuilder control: () -> Control) {
        picture = Image(systemName: symbol)
        self.title = title
        self.sentence = sentence
        self.info = info
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            picture
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)
                .background(.primary.opacity(0.08), in: .rect(cornerRadius: Radius.field, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                    if let info { InfoButton(info) }
                }
                Text(sentence).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            control
        }
    }
}

private extension AgentPower {
    var setting: SettingID { SettingID(rawValue: "agentPower" + rawValue.prefix(1).uppercased() + rawValue.dropFirst())! }
}

/// what agents may do in one profile: its powers, then saved fill and scripts in pages, which every profile shares
struct AgentReach: Equatable {
    var powers: Set<AgentPower>
    var fills = false
    var scripts = false

    func holds(_ other: AgentReach) -> Bool {
        other.powers.isSubset(of: powers) && (fills || !other.fills) && (scripts || !other.scripts)
    }
}

/// one profile's reach: a slider of stops over a switch for each part
struct PowersEditor: View {
    let profile: Profile
    @State private var showsEach = false
    @AppStorage(AgentBridge.fillsSavedKey) private var fillsSaved = false
    private var spotlight: SettingsSpotlight { .shared }

    /// safest first, each holding the one before
    static let stops: [(name: String, adds: String, reach: AgentReach)] = {
        let powers = AgentPower.stops
        return [
            ("Basic tools", "open, read and screenshot tabs, and click, type and scroll in them", AgentReach(powers: powers[0])),
            ("See more", "a page's code, console and network activity, embedded frames, PDFs and page size",
             AgentReach(powers: powers[1])),
            ("Act more", "real clicks and keys, answering page dialogs, and downloads into the agent folder", AgentReach(powers: powers[2])),
            ("Saved fill", "asking Artemis to fill a saved password, card or code, which you approve each time", AgentReach(powers: powers[2], fills: true)),
            ("Files and code", "running its own scripts, and reading and writing files in agent folders", AgentReach(powers: powers[3], fills: true)),
            ("Act as you", "cookies of open sites, and requests signed in as you", AgentReach(powers: powers[4], fills: true)),
            ("Scripts in pages", "scripts in pages, which can read anything there, including passwords typed in",
             AgentReach(powers: powers[4], fills: true, scripts: true)),
        ]
    }()

    static var detail: String {
        stops.map { "\($0.name): \($0.adds)." }.joined(separator: "\n")
            + "\n\nSaved fill and scripts in pages reach every profile; the rest is set per profile. Never in incognito. "
            + "Agents never see your passwords, cards or codes, unless they run scripts in pages. macOS checks files they save before opening them."
    }

    private static let scriptsGrant = "run scripts in pages, which can read anything there, including passwords typed in, in every profile"
    private static let fillGrant = "ask Artemis to fill a saved password, card or code, which you approve each time, in every profile"

    /// what the stop or, off the ladder, the highest stop it holds allows, and anything beyond it
    static func sentence(_ reach: AgentReach) -> (name: String, text: String) {
        let stops = Self.stops
        let floor = stops.lastIndex { reach.holds($0.reach) } ?? 0
        let base = floor == 0 ? "Agents " + stops[0].adds : "Everything in \(stops[floor - 1].name), plus \(stops[floor].adds)"
        guard stops[floor].reach != reach else { return (stops[floor].name, base + ".") }
        let extra = AgentPower.allCases.filter { reach.powers.contains($0) && !stops[floor].reach.powers.contains($0) }.map(\.grant)
            + (reach.fills && !stops[floor].reach.fills ? [fillGrant] : []) + (reach.scripts && !stops[floor].reach.scripts ? [scriptsGrant] : [])
        return ("Custom", base + ". Also: " + extra.joined(separator: "; ") + ".")
    }

    var body: some View {
        let bridge = AgentBridge.shared
        let reach = AgentReach(
            powers: bridge.powers[profile.id] ?? [], fills: fillsSaved, scripts: bridge.allowsScripts)
        let stops = Self.stops
        let said = Self.sentence(reach)
        let revealing = AgentPower.allCases.contains { $0.setting == spotlight.pending }
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                Text("Safest")
                PowerSlider(stops: stops.count, stop: stops.lastIndex { reach.holds($0.reach) } ?? 0, name: said.name) { chosen in
                    Self.set(stops[chosen].reach, in: profile)
                }
                Text("Most capable")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(said.name)
            Text(said.text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .settingsAnchor(.agentAdvanced)
        // a view holds one id, so each search entry pointed here has its own layer
        .background { Color.clear.settingsAnchor(.agentScripts) }
        .background { Color.clear.settingsAnchor(.agentsFillSaved) }
        DisclosureGroup(
            "Each power",
            isExpanded: Binding(
                get: { showsEach || revealing },
                set: { showsEach = $0 })
        ) {
            ForEach(AgentPower.allCases) { power in
                part(power.title, info: power.info, on: reach.powers.contains(power)) {
                    $0.powers = $1 ? $0.powers.union([power]) : $0.powers.subtracting([power])
                }
                .disabled(power.needs.map { !reach.powers.contains($0) } ?? false)
                .settingsAnchor(power.setting)
            }
            part(
                "Fill saved passwords and cards", info: "Artemis fills them itself, after you approve each fill over the page and confirm with "
                    + "\(OwnerUnlock.method). Agents never see them. In every profile.", on: reach.fills
            ) { $0.fills = $1 }
            part(
                "Run scripts in pages", info: "A script can read and change anything on the page, including a password, card number or code typed there. "
                    + "It runs with the page's full access, including your signed-in session. In every profile.", on: reach.scripts
            ) { $0.scripts = $1 }
        }
        .onChange(of: revealing, initial: true) { if $1 { showsEach = true } }
    }

    private func part(_ title: String, info: String, on: Bool, change: @escaping (inout AgentReach, Bool) -> Void) -> some View {
        SettingsToggle(
            title: title, info: info,
            isOn: Binding(
                get: { on },
                set: { on in
                    // the alert can't run inside SwiftUI's update of the switch
                    RunLoop.main.perform {
                        MainActor.assumeIsolated {
                            var next = Self.reach(of: profile)
                            change(&next, on)
                            _ = Self.set(next, in: profile)
                        }
                    }
                }))
    }

    private static func reach(of profile: Profile) -> AgentReach {
        AgentReach(
            powers: AgentBridge.shared.powers[profile.id] ?? [],
            fills: UserDefaults.standard.bool(forKey: AgentBridge.fillsSavedKey),
            scripts: AgentBridge.shared.allowsScripts)
    }

    /// `chosen` less any power whose partner is off; asks first when that adds anything, naming only that
    private static func set(_ chosen: AgentReach, in profile: Profile) -> Bool {
        let now = reach(of: profile)
        let powers = chosen.powers.filter { $0.needs.map(chosen.powers.contains) ?? true }
        let added = AgentPower.allCases.filter { powers.contains($0) && !now.powers.contains($0) }.map(\.grant)
            + (chosen.fills && !now.fills ? [fillGrant] : []) + (chosen.scripts && !now.scripts ? [scriptsGrant] : [])
        guard added.isEmpty || confirm(added, in: profile) else { return false }
        AgentBridge.shared.powers[profile.id] = powers
        UserDefaults.standard.set(chosen.fills, forKey: AgentBridge.fillsSavedKey)
        AgentBridge.shared.allowsScripts = chosen.scripts
        return true
    }

    /// click-only, like an agent's own approval: a stray Return never grants anything
    private static func confirm(_ added: [String], in profile: Profile) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Give agents more power in “\(profile.name)”?"
        alert.informativeText = "Coding agents you've allowed will be able to:\n" + added.map { "• " + $0 }.joined(separator: "\n")
            + "\n\nThey never see or type your passwords, cards or codes unless you let them run scripts in pages, and never work in incognito."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Allow").keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// a tick per stop, stopping only on one; `chosen` returns whether the stop took
private struct PowerSlider: NSViewRepresentable {
    let stops: Int
    let stop: Int
    let name: String
    let chosen: (Int) -> Bool

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: Double(stop), minValue: 0, maxValue: Double(stops - 1), target: context.coordinator, action: #selector(Coordinator.moved))
        slider.numberOfTickMarks = stops
        slider.allowsTickMarkValuesOnly = true
        slider.isContinuous = false
        slider.setAccessibilityLabel("Agent powers")
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.parent = self
        slider.maxValue = Double(stops - 1)
        slider.numberOfTickMarks = stops
        slider.integerValue = stop
        slider.setAccessibilityValueDescription(name)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject {
        var parent: PowerSlider
        init(parent: PowerSlider) { self.parent = parent }

        @objc func moved(_ slider: NSSlider) {
            if !parent.chosen(slider.integerValue) { slider.integerValue = parent.stop }
        }
    }
}

