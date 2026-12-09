// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// the Intelligence pane's cards for coding agents: which may drive Artemis over MCP, and where
struct AgentSections: View {
    private var bridge = AgentBridge.shared
    @State private var copied: String?
    @State private var powersProfile: Profile.ID?

    private static let executable = Bundle.main.executablePath!

    private static let setups: [(name: String, command: String)] = [
        ("Claude Code", "claude mcp add --transport stdio artemis -- \"\(executable)\" mcp"),
        ("Codex", "codex mcp add artemis -- \"\(executable)\" mcp"),
        ("JSON", String(decoding: (try? JSONSerialization.data(
            withJSONObject: ["mcpServers": ["artemis": ["command": executable, "args": ["mcp"]]]],
            options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)),
    ]

    var body: some View {
        @Bindable var bridge = bridge
        return Group {
            SettingsCard(title: "Coding Agents") {
                SettingsToggle(
                    title: "Allow coding agents to use Artemis",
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

            if bridge.isEnabled {
                SettingsCard(title: "Agent Setup") {
                    ForEach(Self.setups, id: \.name) { setup in
                        HStack(alignment: .top) {
                            Text(setup.command)
                                .font(.system(.subheadline, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button(copied == setup.name ? "Copied" : "Copy \(setup.name)") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(setup.command, forType: .string)
                                copied = setup.name
                            }
                            .controlSize(.small)
                        }
                        .settingsAnchor(setup.name == Self.setups.first?.name ? .agentSetup : nil)
                    }
                }

                SettingsCard(title: "Spaces Agents Can Reach", info: "Incognito windows are never shared.") {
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
                    SettingsToggle(
                        title: "Let agents run scripts in pages",
                        info: "Scripts run with the page's full access, including your signed-in session.",
                        isOn: $bridge.allowsScripts)
                    .settingsAnchor(.agentScripts)
                }

                SettingsCard(
                    title: "Advanced Agent Tools",
                    info: "What coding agents may do beyond reading and driving pages, per profile. Never in incognito. "
                        + "Agents never see your passwords, cards or codes, and files they save arrive quarantined."
                ) {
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

private extension AgentPower {
    var setting: SettingID { SettingID(rawValue: "agentPower" + rawValue.prefix(1).uppercased() + rawValue.dropFirst())! }
}

/// one profile's powers: a five-stop preset over a switch per power
struct PowersEditor: View {
    let profile: Profile
    @State private var showsEach = false
    private var spotlight: SettingsSpotlight { .shared }

    var body: some View {
        let powers = AgentBridge.shared.powers[profile.id] ?? []
        let stop = AgentPower.stops.firstIndex(of: powers)
        let revealing = AgentPower.allCases.contains { $0.setting == spotlight.pending }
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                Text("Safest")
                PowerSlider(stop: stop ?? AgentPower.stops.lastIndex { $0.isSubset(of: powers) } ?? 0) { chosen in
                    Self.set(AgentPower.stops[chosen], in: profile)
                }
                Text("Most capable")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(stop.map { AgentPower.stopNames[$0] } ?? "Custom")
        }
        .settingsAnchor(.agentAdvanced)
        DisclosureGroup(
            "Each power",
            isExpanded: Binding(
                get: { showsEach || revealing },
                set: { showsEach = $0 })
        ) {
            ForEach(AgentPower.allCases) { power in
                SettingsToggle(
                    title: power.title, info: power.info,
                    isOn: Binding(
                        get: { powers.contains(power) },
                        set: { on in
                            // the alert can't run inside SwiftUI's update of the switch
                            RunLoop.main.perform {
                                MainActor.assumeIsolated {
                                    let now = AgentBridge.shared.powers[profile.id] ?? []
                                    Self.set(on ? now.union([power]) : now.subtracting([power]), in: profile)
                                }
                            }
                        }))
                .disabled(power.needs.map { !powers.contains($0) } ?? false)
                .settingsAnchor(power.setting)
            }
        }
        .onChange(of: revealing, initial: true) { if $1 { showsEach = true } }
    }

    /// `chosen` less any power whose partner is off; asks first when that adds any, naming only those
    @discardableResult
    private static func set(_ chosen: Set<AgentPower>, in profile: Profile) -> Bool {
        let next = chosen.filter { $0.needs.map(chosen.contains) ?? true }
        let added = AgentPower.allCases.filter { next.contains($0) && AgentBridge.shared.powers[profile.id]?.contains($0) != true }
        guard added.isEmpty || confirm(added, in: profile) else { return false }
        AgentBridge.shared.powers[profile.id] = next
        return true
    }

    /// click-only, like an agent's own approval: a stray Return never grants anything
    private static func confirm(_ added: [AgentPower], in profile: Profile) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Give agents more power in “\(profile.name)”?"
        alert.informativeText = "Coding agents you've allowed will be able to:\n" + added.map { "• " + $0.grant }.joined(separator: "\n")
            + "\n\nThey never see or type your passwords, cards or codes, and never work in incognito."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Allow").keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// five ticks, stopping only on one; `chosen` returns whether the stop took
private struct PowerSlider: NSViewRepresentable {
    let stop: Int
    let chosen: (Int) -> Bool

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: Double(stop), minValue: 0, maxValue: 4, target: context.coordinator, action: #selector(Coordinator.moved))
        slider.numberOfTickMarks = 5
        slider.allowsTickMarkValuesOnly = true
        slider.isContinuous = false
        slider.setAccessibilityLabel("Agent powers")
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.parent = self
        slider.integerValue = stop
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

