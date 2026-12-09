// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// where links open: rules sending a site to a space, links handed over by
/// other apps, the Peek and Scout previews, and installed apps. A rule is a glob over
/// `host/path`, and the first one that matches wins, so the list is reorderable.
struct LinksSettings: View {
    @State private var removingApp: UUID?
    @Environment(TabManager.self) private var tabManager
    @AppStorage("externalLinkRouting") private var externalRaw = ExternalLinkRouting.scout.rawValue
    @AppStorage(PeekControlsCorner.storageKey) private var peekControlsCornerRaw = PeekControlsCorner.topTrailing.rawValue
    @State private var routing = RoutingStore.shared
    @State private var webApps = WebApps.shared
    @State private var addons = Addons.shared
    @State private var draftPattern = ""
    @State private var draftSpaceID: UUID?
    @State private var sentence = ""
    @State private var proposal: RoutingProposal?
    @State private var thinking = false
    @State private var declined: String?
    /// the rule a dragged rule would take the slot of
    @State private var dropTarget: UUID?

    var body: some View {
        SettingsPage {
            SettingsCard(
                title: "Rules",
                info: "A rule sends a site to a space, and a space signs in as its profile, so the same site can be two different logins. Patterns match the host and path, so *.github.com covers every subdomain. Logins differ only between spaces in different profiles. Drag a rule onto another to take its place."
            ) {
                if routing.rules.isEmpty {
                    Text("No rules yet.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(routing.rules) { rule in
                    let slot = routing.rules.firstIndex(of: rule) ?? 0
                    ruleRow(rule)
                        .contentShape(.rect)
                        .background(Color.accentColor.opacity(dropTarget == rule.id ? 0.18 : 0), in: .rect(cornerRadius: Radius.control, style: .continuous))
                        .draggable(rule.id.uuidString)
                        .dropDestination(for: String.self) { ids, _ in
                            guard let id = ids.first.flatMap(UUID.init(uuidString:)) else { return false }
                            return routing.move(id, to: slot)
                        } isTargeted: { dropTarget = $0 ? rule.id : dropTarget == rule.id ? nil : dropTarget }
                        .accessibilityAction(named: "Move up") { routing.move(rule.id, to: slot - 1) }
                        .accessibilityAction(named: "Move down") { routing.move(rule.id, to: slot + 1) }
                }
                addRow.settingsAnchor(.routingRules)
            }

            SettingsCard(
                title: "Describe a rule",
                info: "Write a sentence and Artemis drafts a rule from it on this Mac. Nothing is added until you approve it."
            ) {
                HStack(spacing: 10) {
                    TextField(
                        "", text: $sentence,
                        prompt: Text("Keep my work GitHub in the Work space"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .onSubmit(ask)
                    Button("Draft", action: ask)
                        .disabled(thinking || sentence.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .settingsAnchor(.describeRule)
                if thinking {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Drafting, then checking it against its own examples…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let declined {
                    Label(declined, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.warning)
                        .labelStyle(.titleAndIcon)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let proposal { proposalView(proposal) }
            }

            SettingsCard(title: "Links from other apps") {
                SettingsPopUp(
                    title: "A link that matches a rule",
                    info: "Links that match no rule always open in Scout.",
                    selection: $externalRaw.undoable("Links from Other Apps"),
                    options: ExternalLinkRouting.allCases.map { (value: $0.rawValue, label: $0.title) })
                    .settingsAnchor(.externalLinks)
            }

            if addons.installed.contains(.webApps) {
                SettingsCard(
                    title: "Apps",
                    info: "File › Install as App… gives the site you're on a window of its own. An app signs in as the space it was installed from, and opens links to other sites here. Drag its launcher from Applications › Artemis Apps to the Dock to keep it there."
                ) {
                    if webApps.apps.isEmpty {
                        Text("No apps yet.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .settingsAnchor(.webApps)
                    }
                    ForEach(webApps.apps) { app in
                        appRow(app).settingsAnchor(app.id == webApps.apps.first?.id ? .webApps : nil)
                    }
                }
            }

            SettingsCard(title: "Peek") {
                SettingsTiles(
                    title: "Controls corner",
                    info: "The corner that holds Peek's buttons. ⇧-click a link to open it in Peek.",
                    selection: $peekControlsCornerRaw.undoable("Peek Controls Corner"),
                    options: PeekControlsCorner.allCases.map { (value: $0.rawValue, label: $0.label) }
                ) { option in
                    Capsule()
                        .frame(width: 14, height: 5)
                        .frame(width: 44, height: 26, alignment: PeekControlsCorner(rawValue: option)?.alignment ?? .topTrailing)
                        .background(.primary.opacity(0.1), in: .rect(cornerRadius: 3, style: .continuous))
                }
                    .settingsAnchor(.peekCorner)
            }

            SettingsCard(title: "Scout") {
                ScoutBarSetting().settingsAnchor(.scoutFrame)
            }
        }
    }

    /// what the model drafted, with the outcome of checking it; a rule that fails
    /// its own examples is shown with the problem but can't be added
    @ViewBuilder
    private func proposalView(_ proposal: RoutingProposal) -> some View {
        let destination = tabManager.spaces.first { $0.name == proposal.spaceName }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(proposal.pattern)
                    .font(.system(.body, design: .monospaced))
                Text("→ \(proposal.spaceName)")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(
                    proposal.source == .model
                        ? (proposal.revised ? "corrected on the second pass" : "drafted on device")
                        : "read from your sentence")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let problem = proposal.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.warning)
                    .labelStyle(.titleAndIcon)
            } else if !proposal.examples.isEmpty {
                Text("Catches \(proposal.examples.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                Button("Add rule") {
                    if let destination {
                        routing.add(pattern: proposal.pattern, spaceID: destination.id)
                    }
                    self.proposal = nil
                    sentence = ""
                }
                .disabled(destination == nil || proposal.problem != nil)
                Button("Discard") { self.proposal = nil }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ask() {
        let request = sentence
        guard !thinking, !request.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        proposal = nil
        declined = nil
        let names = tabManager.spaces.map(\.name)
        Intelligence.refreshReadiness()
        guard Intelligence.canRun(Intelligence.routingRulesKey) else {
            propose(RoutingRule.suggest(from: request, spaces: names))
            return
        }
        thinking = true
        Task {
            let answer = await Intelligence.shared.routingRule(from: request, spaces: names)
            thinking = false
            propose(answer ?? RoutingRule.suggest(from: request, spaces: names))
        }
    }

    private func propose(_ answer: RoutingProposal?) {
        proposal = answer
        declined = answer == nil ? "Nothing in that sentence named a site and a space." : nil
    }

    @ViewBuilder
    private func ruleRow(_ rule: RoutingRule) -> some View {
        let destination = tabManager.spaces.first { $0.id == rule.spaceID }
        HStack(spacing: 10) {
            Text(rule.pattern)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1)
            Spacer(minLength: 8)
            if let destination {
                SpaceGlyph(icon: destination.icon, size: 12)
                    .foregroundStyle(destination.appearance.accent)
                Text(destination.name)
                    .foregroundStyle(.secondary)
            } else {
                Label("Space deleted", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.warning)
                    .labelStyle(.titleAndIcon)
            }
            Button {
                routing.remove(rule)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .tooltip("Remove rule")
            .accessibilityLabel("Remove rule")
            .foregroundStyle(.secondary)
        }
    }

    private func appRow(_ app: WebApp) -> some View {
        HStack(spacing: 10) {
            Group {
                if let icon = FaviconStore.shared.icon(for: app.url.host()) {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else {
                    Image(systemName: "globe")
                }
            }
            .frame(width: 16, height: 16)
            Text(app.name).lineLimit(1)
            Text(app.url.host() ?? "")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let space = app.space(in: tabManager.spaces) {
                SpaceGlyph(icon: space.icon, size: 12)
                    .foregroundStyle(space.appearance.accent)
                Text(space.name)
                    .foregroundStyle(.secondary)
            } else {
                Label("Profile deleted", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.warning)
                    .labelStyle(.titleAndIcon)
            }
            Button("Open") { webApps.open(app) }
                .disabled(app.space(in: tabManager.spaces) == nil)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([webApps.launcher(of: app)])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .tooltip("Show launcher in Finder")
            .accessibilityLabel("Show \(app.name)’s launcher in Finder")
            Button {
                removingApp = app.id
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .tooltip("Remove app")
            .accessibilityLabel("Remove \(app.name)")
            .confirmationDialog(
                "Remove \(app.name) and its launcher?", isPresented: Binding { removingApp == app.id } set: { if !$0 { removingApp = nil } }
            ) {
                Button("Remove", role: .destructive) { webApps.remove(app) }
            }
        }
    }

    private var addRow: some View {
        HStack(spacing: 10) {
            TextField("*.example.com/path/*", text: $draftPattern)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .onSubmit(commit)
            Picker("Space", selection: $draftSpaceID) {
                Text("Choose a space").tag(UUID?.none)
                ForEach(tabManager.spaces) { space in
                    Text(space.name).tag(UUID?.some(space.id))
                }
            }
            .labelsHidden()
            .frame(width: 160)
            Button("Add", action: commit)
                .disabled(draftPattern.trimmingCharacters(in: .whitespaces).isEmpty
                    || draftSpaceID == nil)
        }
    }

    private func commit() {
        guard let spaceID = draftSpaceID, !draftPattern.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        routing.add(pattern: draftPattern, spaceID: spaceID)
        draftPattern = ""
    }
}

extension RoutingStore {
    /// puts the rule in `slot`, counted in the order as it stands; false when it is there already or the slot is out of range
    @discardableResult
    func move(_ id: UUID, to slot: Int) -> Bool {
        guard let from = rules.firstIndex(where: { $0.id == id }), rules.indices.contains(slot), from != slot else { return false }
        move(fromOffsets: [from], toOffset: slot > from ? slot + 1 : slot)
        return true
    }
}
