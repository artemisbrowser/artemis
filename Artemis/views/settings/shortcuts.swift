// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// every command's key, grouped as the menus are: click one, press the new keys
struct ShortcutsSettings: View {
    @Environment(\.controlActiveState) private var activeState
    @State private var shortcuts = Shortcuts.shared
    @State private var query = ""
    @State private var changedOnly = false
    @State private var confirmsReset = false
    @State private var showsTour = false

    var body: some View {
        // a misspelling is only guessed at when nothing matches as typed
        let exact = rows(near: false)
        let (commands, fixed) = exact.commands.isEmpty && exact.fixed.isEmpty ? rows(near: true) : exact
        SettingsPage {
            HStack(spacing: 10) {
                SettingsSearchField(prompt: "Search by name or keys", text: $query).settingsAnchor(.shortcuts)
                InfoButton("Click a shortcut, then press the new keys. Esc cancels. Delete removes the shortcut.")

                if !shortcuts.custom.isEmpty {
                    let changed = Button("Changed") { changedOnly.toggle() }
                        .accessibilityAddTraits(changedOnly ? .isSelected : [])
                        .tooltip("Show only the shortcuts you changed")
                    Group {
                        if changedOnly { changed.buttonStyle(.glassProminent) } else { changed.buttonStyle(.glass) }
                    }
                    .transition(Motion.grow(from: 0.8))
                }
                Button("Reset All") { confirmsReset = true }
                    .buttonStyle(.glass)
                    .disabled(shortcuts.custom.isEmpty)
                    .settingsAnchor(.resetShortcuts)
                    .confirmationDialog("Reset all shortcuts?", isPresented: $confirmsReset, titleVisibility: .visible) {
                        Button("Reset", role: .destructive) { shortcuts.resetAll() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Every shortcut goes back to its default.")
                    }
            }
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .animation(Motion.hover, value: shortcuts.custom.isEmpty)

            if query.isEmpty, !changedOnly {
                SettingsCard {
                    SettingsPlainRow(title: "The shortcuts that do most of the work") {
                        Button("Learn the Essentials") { showsTour = true }
                    }
                    .settingsAnchor(.shortcutsTour)
                }
            }

            ForEach(ShortcutCommand.Group.allCases, id: \.self) { group in
                let rows = commands.filter { $0.group == group }, locked = fixed.filter { $0.group == group }
                if !rows.isEmpty || !locked.isEmpty {
                    SettingsCard(
                        title: group.rawValue,
                        info: group == .commandBar ? "Command bar actions the menus don't hold. Give one a key to run it directly." : nil
                    ) {
                        ForEach(rows) { ShortcutRow(command: $0, shortcuts: shortcuts) }
                        ForEach(locked) { row in
                            SettingsPlainRow(title: row.title) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.tertiary)
                                    .tooltip("Can't be changed")
                                if let first = row.keys.first { KeyCaps(combo: first) }
                                if row.keys.count > 1, let last = row.keys.last {
                                    Text("–").foregroundStyle(.secondary)
                                    KeyCaps(combo: last)
                                }
                            }
                        }
                    }
                }
            }
            if commands.isEmpty, fixed.isEmpty {
                Text("Nothing matches “\(query)”")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $showsTour) { EssentialsTour() }
        .onChange(of: SettingsSpotlight.shared.pending, initial: true) { _, id in
            if id == .shortcutsTour { query = ""; changedOnly = false }
        }
        .onChange(of: activeState) { if activeState != .key { shortcuts.recording = nil } }
        .onDisappear { shortcuts.recording = nil }
    }

    private func rows(near: Bool) -> (commands: [ShortcutCommand], fixed: [Shortcuts.Fixed]) {
        let onlyChanged = changedOnly && !shortcuts.custom.isEmpty
        return (
            ShortcutCommand.allCases.filter { command in
                let pair = [command] + [command.alternate].compactMap { $0 }
                return !command.isAlternate && command.isAvailable && (!onlyChanged || pair.contains(where: shortcuts.isCustom))
                    && Self.matches(query, command.searchText, pair.compactMap(shortcuts.combo), near: near)
            },
            onlyChanged ? [] : Shortcuts.fixed.filter { Self.matches(query, $0.title, $0.keys, near: near) }
        )
    }

    private static let glyphs = ["cmd": "⌘", "command": "⌘", "shift": "⇧", "opt": "⌥", "option": "⌥", "alt": "⌥", "ctrl": "⌃", "control": "⌃"]

    /// a query that spells a whole combination finds only that key; otherwise every typed word is in the title
    /// or names a key: "cmd" finds ⌘. `near` also takes a word one slip from the start of a title word with the
    /// same first letter, two from seven letters up; under five letters that start is never shorter than the word
    static func matches(_ query: String, _ title: String, _ keys: [KeyCombo], near: Bool) -> Bool {
        if let combo = spelt(query) { return keys.contains { $0.slot == combo.slot } }
        let title = title.lowercased()
        return query.lowercased().split(separator: " ").allSatisfy { word in
            if title.contains(word) || keys.contains(where: { $0.description.lowercased().contains(glyphs[String(word)] ?? String(word)) }) {
                return true
            }
            guard near, word.count >= 3 else { return false }
            return title.split(whereSeparator: { !$0.isLetter }).contains { candidate in
                candidate.first == word.first
                    && ((word.count >= 5 ? -1 : 0)...1).contains { slips(Array(word), Array(candidate.prefix(word.count + $0))) <= (word.count >= 7 ? 2 : 1) }
            }
        }
    }

    /// "cmd+shift+t", "shift cmd-t", "ctrl f2" or "⇧⌘T": modifiers and one key that isn't one; a last + or - is the key
    private static func spelt(_ query: String) -> KeyCombo? {
        let typed = Array(query.lowercased().trimmingCharacters(in: .whitespaces))
        let parts = String(typed.indices.map { "+-".contains(typed[$0]) && $0 < typed.count - 1 ? " " : typed[$0] })
            .split(separator: " ").map { glyphs[String($0)] ?? $0.uppercased() }
        guard let combo = KeyCombo(parts.joined()), !combo.modifiers.isEmpty, !"⌃⌥⇧⌘".contains(combo.key) else { return nil }
        return combo
    }

    /// edits between two words, a swap of neighbours counting as one
    private static func slips(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return a.count + b.count }
        var rows = [Array(0...b.count)]
        for i in 1...a.count {
            var row = [i]
            for j in 1...b.count {
                var cost = min(rows[i - 1][j] + 1, row[j - 1] + 1, rows[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { cost = min(cost, rows[i - 2][j - 2] + 1) }
                row.append(cost)
            }
            rows.append(row)
        }
        return rows[a.count][b.count]
    }
}

private struct ShortcutRow: View {
    let command: ShortcutCommand
    let shortcuts: Shortcuts

    var body: some View {
        let pair = [command] + [command.alternate].compactMap { $0 }
        let changed = pair.contains(where: shortcuts.isCustom)
        let refused = shortcuts.recording.map(pair.contains) == true ? shortcuts.refused : nil
        VStack(alignment: .trailing, spacing: 6) {
            SettingsPlainRow(title: command.title) {
                if changed {
                    Button { pair.forEach(shortcuts.reset) } label: {
                        Image(systemName: "arrow.counterclockwise").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .tooltip("Reset to default")
                    .accessibilityLabel("Reset \(command.title) to default")
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
                }
                ForEach(pair) { ShortcutChip(command: $0, shortcuts: shortcuts) }
            }
            if let refused, let message = refused.verdict.message(for: refused.combo) {
                HStack(spacing: 8) {
                    Text(message).foregroundStyle(.warning)
                    if case .taken = refused.verdict {
                        Button("Replace") { shortcuts.replace() }.controlSize(.small)
                    }
                }
                .font(.callout)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(Motion.hover, value: changed)
        .animation(Motion.hover, value: refused?.combo)
    }
}

/// a command's key as a button: clicked, the next key press becomes the shortcut
private struct ShortcutChip: View {
    let command: ShortcutCommand
    let shortcuts: Shortcuts

    var body: some View {
        let recording = shortcuts.recording == command
        let combo = shortcuts.combo(command)
        Button { shortcuts.recording = recording ? nil : command } label: {
            Group {
                if recording {
                    Text("Type shortcut").foregroundStyle(Color.accentColor).padding(.horizontal, 8)
                } else if let combo {
                    KeyCaps(combo: combo)
                } else {
                    Text("None").foregroundStyle(.tertiary).padding(.horizontal, 6)
                }
            }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 22)
            .background(recording ? Color.accentColor.opacity(0.14) : .clear, in: .rect(cornerRadius: Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Color.accentColor, lineWidth: recording ? 1.5 : 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(Motion.hover, value: recording)
        .tooltip(recording ? "Esc cancels. Delete removes it." : "Click to change")
        .accessibilityLabel("\(command.title) shortcut")
        .accessibilityValue(recording ? "Recording" : combo?.description ?? "None")
    }
}

/// a combination drawn as keys: one cap per modifier, one for the key
struct KeyCaps: View {
    let combo: KeyCombo
    var large = false

    var body: some View {
        HStack(spacing: large ? 6 : 3) {
            ForEach(combo.caps, id: \.self) { cap in
                Text(cap)
                    .font(large ? .title.weight(.medium) : .subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, large ? 10 : 5)
                    .frame(minWidth: large ? 44 : 20, minHeight: large ? 44 : 20)
                    .background(.primary.opacity(0.08), in: .rect(cornerRadius: large ? Radius.field : Radius.glyph, style: .continuous))
            }
        }
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel(combo.description)
    }
}

/// the keys that do most of the work, one at a time; pressing a step's keys ticks it off
private struct EssentialsTour: View {
    @Environment(\.dismiss) private var dismiss
    @State private var tour = ShortcutsTour()

    var body: some View {
        VStack(spacing: 16) {
            Text("Learn the Essentials").font(.headline)
            if tour.steps.indices.contains(tour.at) {
                let step = tour.steps[tour.at], pressed = tour.pressed.contains(step.command)
                Text("\(tour.at + 1) of \(tour.steps.count)").font(.callout).foregroundStyle(.secondary)
                KeyCaps(combo: step.combo, large: true)
                VStack(spacing: 4) {
                    Text(step.command.title.replacingOccurrences(of: "…", with: "")).font(.title2.bold())
                    Text(step.sentence).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                Label(pressed ? "That's it" : "Try it now", systemImage: pressed ? "checkmark.circle.fill" : "keyboard")
                    .foregroundStyle(pressed ? AnyShapeStyle(.success) : AnyShapeStyle(.secondary))
                    .contentTransition(.symbolEffect(.replace))
                    .animation(Motion.hover, value: pressed)
            }
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Back") { tour.at -= 1 }.disabled(tour.at == 0)
                Button(tour.at + 1 < tour.steps.count ? "Next" : "Done") {
                    if tour.at + 1 < tour.steps.count { tour.at += 1 } else { dismiss() }
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 380)
        .onAppear { tour.start() }
        .onDisappear { tour.stop() }
    }
}

@Observable
final class ShortcutsTour {
    private static let essentials: [(command: ShortcutCommand, sentence: String)] = [
        (.newTab, "Search or type an address in the command bar."),
        (.openLocation, "Edit the address of the page you're on."),
        (.reopenClosed, "Bring back the tab you just closed."),
        (.copyURL, "Copy this page's link, ready to paste."),
        (.pin, "Keep this tab at the top of the sidebar."),
        (.sidebar, "Hide the sidebar for more room, and bring it back."),
        (.split, "See two tabs side by side."),
        (.nextSpace, "Move on to your next space."),
    ]

    /// the essentials that have a key now, as the user set them
    let steps: [(command: ShortcutCommand, combo: KeyCombo, sentence: String)]
    var at = 0
    private(set) var pressed: Set<ShortcutCommand> = []
    private var monitor: Any?

    init(shortcuts: Shortcuts = .shared) {
        steps = Self.essentials.compactMap { item in
            item.command.isAvailable ? shortcuts.combo(item.command).map { (item.command, $0, item.sentence) } : nil
        }
    }

    /// whether `event` was any step's keys, which then go no further than this sheet; only the shown step's tick it off
    func press(_ event: NSEvent) -> Bool {
        guard let combo = KeyCombo(event), steps.contains(where: { $0.combo == combo }) else { return false }
        if steps.indices.contains(at), steps[at].combo == combo { pressed.insert(steps[at].command) }
        return true
    }

    fileprivate func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            event.window?.sheetParent != nil && self?.press(event) == true ? nil : event
        }
    }

    fileprivate func stop() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }
}
