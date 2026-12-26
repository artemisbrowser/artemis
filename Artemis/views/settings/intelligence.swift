// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// the Intelligence add-on's cards: the engines that can run a feature, then one switch per
/// feature, each off until it is turned on
struct IntelligenceSections: View {
    @State private var removing: UUID?
    /// a copy the cards can observe: the add-on's readiness is a plain cache
    @State private var isReady = Addons.intelligence?.isReady ?? false
    @State private var engines = IntelligenceEngine.all
    @State private var isAdding = false
    @State private var addons = Addons.shared

    var body: some View {
        Group {
            SettingsCard(
                title: "Engines",
                info: "Apple's model is built into macOS and never leaves this Mac. Add a local server or your own API key to read longer pages."
            ) {
                SettingsPlainRow(title: "Apple on-device model") {
                    Text(isReady ? "Ready" : "Unavailable").foregroundStyle(.secondary)
                }
                .settingsAnchor(.onDeviceModel)
                if !isReady {
                    HStack {
                        Label(Addons.intelligence?.readinessNote ?? "", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.warning)
                        Spacer(minLength: 12)
                        Button("Open Apple Intelligence Settings") {
                            if let url = URL(
                                string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")
                            {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
                ForEach(engines) { engine in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(engine.name)
                            Text("\(engine.model) · \(engine.isOnThisMac ? "this Mac" : engine.host)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Button("Remove", role: .destructive) { removing = engine.id }
                            .controlSize(.small)
                            .confirmationDialog(
                                "Remove \(engine.name)?", isPresented: Binding { removing == engine.id } set: { if !$0 { removing = nil } }
                            ) {
                                Button("Remove", role: .destructive) { remove(engine) }
                            }
                    }
                }
                Button("Add Engine…") { isAdding = true }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .settingsAnchor(.addEngine)
            }

            SettingsCard(title: "Features") {
                FeatureRow(
                    IntelligenceKeys.tidyTitles, "Tidy tab names",
                    info: "Gives pinned tabs and favourites short names. Tabs you named yourself are never changed.",
                    sends: "page titles and descriptions", anchor: .tidyTabNames, engines: engines, isAppleReady: isReady
                ) {
                    // names you typed yourself are untouched
                    TabNameStore.shared.clearAllGenerated()
                    Task { await Addons.intelligence?.reset() }
                }
                FeatureRow(
                    IntelligenceKeys.askPage, "Ask about this page (⌘F)",
                    info: "Adds a question mode to Find that answers only from the current page.",
                    sends: "the page's text and your question", anchor: .askAboutPage, engines: engines,
                    isAppleReady: isReady)
                FeatureRow(
                    IntelligenceKeys.iconIdeas, "Icon ideas",
                    info: "Suggests icons for a space from its name, and for what you type in the icon picker.",
                    sends: "what you type", anchor: .iconIdeas, engines: engines, isAppleReady: isReady)
                FeatureRow(
                    IntelligenceKeys.settingsSearch, "Ask in Settings search",
                    info: "Finds a setting from a question when no name matches.",
                    sends: "what you type", anchor: .askSettings, engines: engines, isAppleReady: isReady)
                FeatureRow(
                    IntelligenceKeys.askHistory, "Ask your history",
                    info: "Orders the pages ⌘T finds for a question like \"the recipe from last week\" and says why each fits.",
                    sends: "your question and the titles of pages it found", anchor: .askHistory, engines: engines,
                    isAppleReady: isReady)
                FeatureRow(
                    IntelligenceKeys.routingRules, "Link rules from a sentence",
                    info: "Drafts a link rule from a sentence you write. Nothing is saved until you confirm it.",
                    sends: "your sentence and space names", anchor: .rulesFromWords, engines: engines,
                    isAppleReady: isReady)
                FeatureRow(
                    IntelligenceKeys.sortTabs, "Name tidied folders",
                    info: "Tidy Tabs groups tabs by what they are for. On, a model names each folder it makes.",
                    sends: "words and titles from a group of tabs", anchor: .sortTabs, engines: engines, isAppleReady: isReady)
                if addons.installed.contains(.capture) { FeatureRow(
                    IntelligenceKeys.captureSecrets, "Spot secrets in captures",
                    info: "Scan in the capture editor asks about strings its patterns can't settle. It runs only on a model on this Mac.",
                    sends: "unclear strings from a capture", anchor: .captureSecrets, engines: engines,
                    isAppleReady: isReady) }
            }
        }
        .onAppear(perform: refreshReadiness)
        // coming back from System Settings, where Apple Intelligence is switched on
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshReadiness()
        }
        .sheet(isPresented: $isAdding) {
            AddEngineSheet { engine in
                engines.append(engine)
                IntelligenceEngine.all = engines
            }
        }
    }

    private func refreshReadiness() {
        Addons.intelligence?.refreshReadiness()
        isReady = Addons.intelligence?.isReady ?? false
    }

    /// features that ran on the engine go back to Apple's model
    private func remove(_ engine: IntelligenceEngine) {
        engine.key = ""
        engines.removeAll { $0.id == engine.id }
        IntelligenceEngine.all = engines
        for key in IntelligenceKeys.all.map(IntelligenceKeys.engine)
        where UserDefaults.standard.string(forKey: key) == engine.id.uuidString {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

struct BuiltInAgentCard: View {
    @AppStorage(AgentTask.enabledKey) private var agentIsOn = false
    @AppStorage(AgentTask.fillsSavedKey) private var agentFillsSaved = false

    var body: some View {
        SettingsCard(title: "Built-in Agent") {
            TaggedSwitchRow(
                title: "Built-in agent",
                info: "Works in your tabs when you ask, from File > Ask Agent. It runs on Claude Code on this Mac, "
                    + "under your Claude account, and counts against that plan.",
                tag: "Claude Code",
                isOn: Binding(get: { agentIsOn }, set: { AgentTask.isEnabled = $0 }).undoable("Built-in agent"))
            .settingsAnchor(.builtInAgent)
            SettingsToggle(
                title: "Let the agent fill saved passwords and cards",
                info: "Artemis fills them itself and asks for \(OwnerUnlock.method) every time. The agent never sees them.",
                isOn: $agentFillsSaved)
            .disabled(!agentIsOn)
            .settingsAnchor(.agentFillsSaved)
        }
    }
}

private struct FeatureRow: View {
    private let title: String
    private let info: String
    /// what a request carries, as the words after "Sends"
    private let sends: String
    private let anchor: SettingID
    private let engines: [IntelligenceEngine]
    private let isAppleReady: Bool
    private let turnedOff: () -> Void
    @AppStorage private var isOn: Bool
    /// an engine's id, or empty for Apple's model
    @AppStorage private var engineID: String

    init(
        _ key: String, _ title: String, info: String, sends: String, anchor: SettingID,
        engines: [IntelligenceEngine], isAppleReady: Bool, turnedOff: @escaping () -> Void = {}
    ) {
        self.title = title
        self.info = info
        self.sends = sends
        self.anchor = anchor
        self.engines = engines
        self.isAppleReady = isAppleReady
        self.turnedOff = turnedOff
        _isOn = AppStorage(wrappedValue: false, key)
        _engineID = AppStorage(wrappedValue: "", IntelligenceKeys.engine(key))
    }

    var body: some View {
        let engine = engines.first { $0.id.uuidString == engineID }
        let remote = engine.flatMap { $0.isOnThisMac ? nil : $0 }
        TaggedSwitchRow(
            title: title, info: remote.map { "\(info) Sends \(sends) to \($0.host)." } ?? info,
            tag: remote?.host ?? "On this Mac", isOn: $isOn.undoable(title),
            // turning it off never needs a model
            isDisabled: engine == nil && !isAppleReady && !isOn)
        .settingsAnchor(anchor)
        .onChange(of: isOn) { if !isOn { turnedOff() } }
        if !engines.isEmpty {
            let options: [(value: String, label: String)] =
                [("", "Apple on-device model")] + engines.map { ($0.id.uuidString, "\($0.name) · \($0.model)") }
            SettingsPopUp(title: "Runs on", selection: $engineID, options: options)
        }
    }
}

/// a switch row whose tag appears beside the title while it is on; the tag is shorter than the title's line
private struct TaggedSwitchRow: View {
    let title: String
    let info: String
    let tag: String
    @Binding var isOn: Bool
    var isDisabled = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title).layoutPriority(1)
            InfoButton(info)
            if isOn {
                Text(tag)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(isDisabled)
        }
        .frame(minHeight: 17)
    }
}

private struct AddEngineSheet: View {
    let add: (IntelligenceEngine) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var id = UUID()
    @State private var preset = IntelligenceEngine.Preset.ollama
    @State private var address = IntelligenceEngine.Preset.ollama.baseURL
    @State private var key = ""
    @State private var model = ""
    @State private var models: [String] = []
    @State private var wordBudget = 1500
    @State private var problem: String?

    private var draft: IntelligenceEngine? {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespaces)), url.host() != nil else { return nil }
        return IntelligenceEngine(
            id: id, name: preset == .custom ? url.host() ?? "Custom" : preset.rawValue, baseURL: url,
            model: model.trimmingCharacters(in: .whitespaces), wordBudget: wordBudget)
    }

    var body: some View {
        Form {
            Picker("Kind", selection: $preset) {
                ForEach(IntelligenceEngine.Preset.allCases) { Text($0.rawValue).tag($0) }
            }
            TextField("Address", text: $address, prompt: Text("https://example.com/v1"))
            SecureField("API key", text: $key, prompt: Text(draft?.isOnThisMac == true ? "Not needed" : "Required"))
            if models.isEmpty {
                TextField("Model", text: $model)
            } else {
                Picker("Model", selection: $model) {
                    ForEach(models, id: \.self) { Text($0).tag($0) }
                }
            }
            Button("Find Models") { Task { await findModels() } }
                .disabled(draft == nil)
            Picker(selection: $wordBudget) {
                Text("Short, 1,500 words").tag(1500)
                Text("Medium, 6,000 words").tag(6000)
                Text("Long, 24,000 words").tag(24000)
            } label: {
                InfoLabel(
                    "Page text",
                    info: "How much of a page goes with a question. Longer needs a model with a larger context window.")
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.warning)
            } else if let draft {
                Text(draft.isOnThisMac ? "Stays on this Mac." : "Features you point here send their text to \(draft.host).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !address.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("Enter the whole address, like https://example.com/v1.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if draft?.isUnencrypted == true {
                Label("Not encrypted: your key and page text can be read on the network.", systemImage: "lock.open")
                    .font(.caption)
                    .foregroundStyle(.warning)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") {
                    guard let draft else { return }
                    draft.key = key
                    add(draft)
                    dismiss()
                }
                .disabled(draft?.model.isEmpty != false)
            }
        }
        .onChange(of: preset) {
            address = preset.baseURL
            models = []
            model = ""
            problem = nil
            wordBudget = draft?.isOnThisMac == true ? 1500 : 6000
        }
        // a local server needs no key, so its models can be listed straight away
        .task(id: preset) { if draft?.isOnThisMac == true { await findModels() } }
    }

    private func findModels() async {
        guard let draft else { return }
        let asked = [address, key]
        do {
            let found = try await draft.models(key: key)
            // the answer is for the address and key it was asked with
            guard asked == [address, key] else { return }
            models = found
            if !models.contains(model) { model = models.first ?? "" }
            problem = models.isEmpty ? "The server lists no models." : nil
        } catch {
            guard asked == [address, key] else { return }
            problem =
                switch (error as? IntelligenceEngine.Refusal)?.status {
                case 401: "The server refused the key."
                case let status?: "The server answered \(status)."
                case nil: "Couldn't reach \(draft.host). Is the server running?"
                }
        }
    }
}
