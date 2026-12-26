// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import SwiftUI

/// a key and its modifiers, spelt the way a menu shows it: "⇧⌘T"
struct KeyCombo: Hashable {
    /// lowercase, as AppKit spells a key equivalent; arrows and F-keys are their private-use scalars
    let key: Character
    private let rawModifiers: UInt

    fileprivate static let flags: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    private static let glyphs: [(NSEvent.ModifierFlags, Character)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
    private static let named: [(name: String, key: Character)] =
        [("←", "\u{F702}"), ("→", "\u{F703}"), ("↑", "\u{F700}"), ("↓", "\u{F701}"), ("⇥", "\t")]
        + (1...19).map { ("F\($0)", Character(UnicodeScalar(0xF703 + $0)!)) }

    var modifiers: NSEvent.ModifierFlags { .init(rawValue: rawModifiers) }
    fileprivate var isFunctionKey: Bool { key.unicodeScalars.first.map { (0xF704...0xF716).contains($0.value) } == true }

    init(_ key: Character, _ modifiers: NSEvent.ModifierFlags) {
        self.key = key
        rawModifiers = modifiers.intersection(Self.flags).rawValue
    }

    init?(_ glyphs: String) {
        var rest = Substring(glyphs)
        var modifiers: NSEvent.ModifierFlags = []
        while rest.count > 1, let flag = Self.glyphs.first(where: { $0.1 == rest.first })?.0 {
            modifiers.insert(flag)
            rest.removeFirst()
        }
        guard let key = Self.named.first(where: { $0.name == rest })?.key ?? (rest.count == 1 ? rest.lowercased().first : nil)
        else { return nil }
        self.init(key, modifiers)
    }

    /// the key read through ⌘'s layout, as AppKit matches key equivalents; nil for a key no shortcut can use
    init?(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(Self.flags)
        guard let key = event.characters(byApplyingModifiers: modifiers.intersection(.command))?.lowercased().first,
            Self.named.contains(where: { $0.key == key }) || (key.isASCII && !key.isWhitespace && key.asciiValue! > 0x20 && key.asciiValue! < 0x7F)
        else { return nil }
        self.init(key, modifiers)
    }

    /// a menu item's key equivalent; an uppercase one carries its ⇧ in the letter
    init?(_ item: NSMenuItem) {
        guard let key = item.keyEquivalent.first else { return nil }
        self.init(Character(key.lowercased()), item.keyEquivalentModifierMask.union(key.isUppercase ? .shift : []))
    }

    /// one cap per modifier and one for the key
    var caps: [String] {
        Self.glyphs.filter { modifiers.contains($0.0) }.map { String($0.1) } + [Self.named.first { $0.key == key }?.name ?? key.uppercased()]
    }

    var description: String { caps.joined() }

    /// what two combinations on one physical key share: SwiftUI's "+" is the "=" key
    var slot: KeyCombo { key == "+" ? KeyCombo("=", modifiers) : self }

    fileprivate func shortcut(localized: Bool) -> KeyboardShortcut {
        KeyboardShortcut(KeyEquivalent(key), modifiers: EventModifiers(modifiers), localization: localized ? .automatic : .custom)
    }
}

/// every command whose key can be changed. A raw value shared with a command-bar action's id ties the two
enum ShortcutCommand: String, CaseIterable, Identifiable {
    case about, checkUpdates = "check-updates", gift, feedback
    case newTab, newWindow, incognito, close, closeWindow, reopenClosed = "reopen-closed", pin, duplicate
    case clearToday = "clear-today", sortTabs = "sort-tabs", openFile, copyURL = "copy-url", copyMarkdown = "copy-markdown", openLocation
    case find, findNext, findPrevious, askPage, agent, exportBackup, restoreBackup
    case importBrowser = "import", print, exportPDF = "export-pdf", exportArchive = "export-archive"
    case capture, captureVisible = "capture-visible", captureFull = "export-image", installApp
    case pasteMatch, cardVault = "card-vault"
    case zoomIn = "zoom-in", zoomOut = "zoom-out", zoomReset = "zoom-reset", reader, translateSelection
    case translatePage = "translate-page", mute, sidebar = "toggle-sidebar", toolbar, boostSite = "boost-site"
    case boostZap = "boost-zap", split, addPane, closePane, nextPane, previousPane, pip
    case developerMode = "developer-mode", devConsole = "dev-console", devViewport = "dev-viewport", nextExtension
    case reload, reloadFromOrigin, back, backAlternate, forward, forwardAlternate, nextTab, nextTabAlternate
    case previousTab, previousTabAlternate, history, archive, downloads, library
    case newSpace = "new-space", previousSpace = "previous-space", nextSpace = "next-space"
    case newLiveFolder = "new-live-folder", captures, passwords, boosts, boostToggle = "boost-toggle"
    case fillPassword = "fill-password", translateAlways = "translate-always", translateNever = "translate-never"
    case backHome = "back-home", stopCapture = "stop-capture", keepLoaded = "keep-loaded"

    enum Group: String, CaseIterable {
        case app = "Artemis", file = "File", edit = "Edit", view = "View", navigate = "Navigate", spaces = "Spaces"
        case window = "Window"
        /// actions the menus don't hold; their keys run them through the command bar's catalogue
        case commandBar = "Command Bar"
    }

    var id: Self { self }

    private var spec: (title: String, group: Group, standard: String?) {
        switch self {
        case .about: ("About Artemis", .app, nil)
        case .checkUpdates: ("Check for Updates…", .app, nil)
        case .gift: ("\(Gift.title)…", .app, nil)
        case .feedback: ("Send Feedback…", .app, nil)
        case .newTab: ("New Tab…", .file, "⌘T")
        case .newWindow: ("New Window", .file, "⌘N")
        case .incognito: ("New Incognito Window", .file, "⇧⌘N")
        case .close: ("Close Tab", .file, "⌘W")
        case .closeWindow: ("Close Window", .file, "⇧⌘W")
        case .reopenClosed: ("Reopen Closed Tab", .file, "⇧⌘T")
        case .pin: ("Pin Tab", .file, "⌘D")
        case .duplicate: ("Duplicate Tab", .file, nil)
        case .clearToday: ("Clear Unpinned Tabs", .file, "⇧⌘K")
        case .sortTabs: ("Tidy Tabs", .file, "⌃⌘K")
        case .openFile: ("Open File…", .file, "⌘O")
        case .copyURL: (LinkCopy.title(shift: true), .file, "⇧⌘C")
        case .copyMarkdown: ("Copy Page Link as Markdown", .file, "⌥⇧⌘C")
        case .openLocation: ("Open Location…", .file, "⌘L")
        case .find: ("Find…", .file, "⌘F")
        case .findNext: ("Find Next", .file, "⌘G")
        case .findPrevious: ("Find Previous", .file, "⇧⌘G")
        case .askPage: ("Ask About This Page…", .file, "⌥⌘F")
        case .agent: ("Ask Agent…", .file, "⌃⌘A")
        case .exportBackup: ("Export Backup…", .file, nil)
        case .restoreBackup: ("Restore from Backup…", .file, nil)
        case .importBrowser: ("Import from Browser…", .file, nil)
        case .print: ("Print…", .file, "⌘P")
        case .exportPDF: ("Export Page as PDF", .file, nil)
        case .exportArchive: ("Export Page as Web Archive", .file, nil)
        case .capture: ("Capture Element or Area…", .file, "⇧⌘2")
        case .captureVisible: ("Capture Visible Area", .file, nil)
        case .captureFull: ("Capture Full Page", .file, nil)
        case .installApp: ("Install as App…", .file, nil)
        case .pasteMatch: ("Paste and Match Style", .edit, "⇧⌘V")
        case .cardVault: ("Payment Card Vault…", .edit, "⌥⌘Y")
        case .zoomIn: ("Zoom In", .view, "⌘+")
        case .zoomOut: ("Zoom Out", .view, "⌘-")
        case .zoomReset: ("Actual Size", .view, "⌘0")
        case .reader: ("Show Reader", .view, "⇧⌘R")
        case .translateSelection: ("Translate Selection…", .view, "⌥⇧⌘T")
        case .translatePage: ("Translate Page", .view, "⌥⌘T")
        case .mute: ("Mute Tab", .view, "⇧⌘M")
        case .sidebar: ("Show Sidebar", .view, "⌘S")
        case .toolbar: ("Show Toolbar", .view, "⇧⌘D")
        case .boostSite: ("Boost This Site", .view, "⌥⌘B")
        case .boostZap: ("Hide Elements…", .view, "⌥⌘Z")
        case .split: ("Split View", .view, "⌥⌘V")
        case .addPane: ("Add Split Pane", .view, "⌃⇧+")
        case .closePane: ("Close Split Pane", .view, "⌃⇧-")
        case .nextPane: ("Focus Next Pane", .view, "⌥⌘]")
        case .previousPane: ("Focus Previous Pane", .view, "⌥⌘[")
        case .pip: ("Mini-Player", .view, "⇧⌘P")
        case .developerMode: ("Toggle Developer Mode for This Site", .view, nil)
        case .devConsole: ("Show Page Console", .view, "⌥⌘C")
        case .devViewport: ("Toggle Responsive Viewport", .view, "⌃⌘R")
        case .nextExtension: ("Next Extension", .view, "⌘E")
        case .reload: ("Reload Page", .navigate, "⌘R")
        case .reloadFromOrigin: ("Reload from Origin", .navigate, "⌥⌘R")
        case .back: ("Back", .navigate, "⌘[")
        case .backAlternate: ("Back", .navigate, "⌘←")
        case .forward: ("Forward", .navigate, "⌘]")
        case .forwardAlternate: ("Forward", .navigate, "⌘→")
        case .nextTab: ("Next Tab", .navigate, "⇧⌘]")
        case .nextTabAlternate: ("Next Tab", .navigate, "⌥⌘↓")
        case .previousTab: ("Previous Tab", .navigate, "⇧⌘[")
        case .previousTabAlternate: ("Previous Tab", .navigate, "⌥⌘↑")
        case .history: ("History", .navigate, "⌘Y")
        case .archive: ("Archive", .navigate, "⇧⌘Y")
        case .downloads: ("Downloads", .navigate, "⇧⌘J")
        case .library: ("Library", .navigate, "⇧⌘L")
        case .newSpace: ("New Space…", .spaces, "⇧⌘E")
        case .previousSpace: ("Previous Space", .spaces, "⌥⌘←")
        case .nextSpace: ("Next Space", .spaces, "⌥⌘→")
        case .newLiveFolder: ("New Live Folder…", .commandBar, nil)
        case .captures: ("Captures", .commandBar, nil)
        case .passwords: ("Passwords", .commandBar, nil)
        case .boosts: ("Manage Boosts", .commandBar, nil)
        case .boostToggle: ("Turn Boost On or Off for This Site", .commandBar, nil)
        case .fillPassword: ("Fill Password", .commandBar, nil)
        case .translateAlways: ("Always Translate This Language", .commandBar, nil)
        case .translateNever: ("Never Translate This Site", .commandBar, nil)
        case .backHome: ("Back to Pinned Page", .commandBar, nil)
        case .stopCapture: ("Stop Camera and Microphone", .commandBar, nil)
        case .keepLoaded: ("Keep Tab Loaded", .commandBar, nil)
        }
    }

    var title: String { spec.title }

    /// the title, and the other words a search finds the command by
    var searchText: String {
        switch self {
        case .pip: title + " picture in picture"
        case .clearToday: title + " today"
        default: title
        }
    }
    var group: Group { spec.group }
    var standard: KeyCombo? { spec.standard.flatMap(KeyCombo.init) }

    /// the second key the same menu command answers to, shown in its row
    var alternate: ShortcutCommand? {
        switch self {
        case .back: .backAlternate
        case .forward: .forwardAlternate
        case .nextTab: .nextTabAlternate
        case .previousTab: .previousTabAlternate
        default: nil
        }
    }

    var isAlternate: Bool { [.backAlternate, .forwardAlternate, .nextTabAlternate, .previousTabAlternate].contains(self) }

    /// false while the command's feature is off, so its key is free
    var isAvailable: Bool {
        switch self {
        case .checkUpdates: Updates.shared.isEnabled
        case .captures: Addons.shared.installed.contains(.capture)
        case .boostSite, .boostZap, .boosts, .boostToggle: BoostInjection.isAvailable
        default: true
        }
    }
}

/// what recording a combination for a command would do
enum ShortcutVerdict: Equatable {
    case free
    case needsModifier
    /// held by something no shortcut may take, named
    case kept(String)
    case taken(ShortcutCommand)

    /// a menu title's "…" stays out of the sentence
    func message(for combo: KeyCombo) -> String? {
        let text: String? =
            switch self {
            case .free: nil
            case .needsModifier: "Add ⌘ or ⌃."
            case .kept(let owner): "\(combo.description) is kept for \(owner)."
            case .taken(let command): "\(combo.description) is \(command.title)."
            }
        return text?.replacingOccurrences(of: "…", with: "")
    }
}

/// the keys of every menu command and command-bar action: the standard ones, and the user's changes over them
@Observable
final class Shortcuts {
    static let shared = Shortcuts()
    static let storageKey = "keyboardShortcuts"

    /// a command the user can't rebind, listed beside the ones they can
    struct Fixed: Identifiable {
        let title: String
        let group: ShortcutCommand.Group
        let keys: [KeyCombo]
        var id: String { title }
    }

    /// only the commands that differ from their standard key, by raw value; "" is no key
    var custom: [String: String] {
        didSet { UserDefaults.standard.set(Self.encode(custom), forKey: Self.storageKey) }
    }
    /// the command whose next key press becomes its shortcut
    var recording: ShortcutCommand? {
        didSet { refused = nil }
    }
    /// the last press `recording` couldn't take
    private(set) var refused: (combo: KeyCombo, verdict: ShortcutVerdict)?

    private init() { custom = Self.stored() }

    /// one "command=⇧⌘T" line per change: a single string, which a backup can carry
    private static func encode(_ custom: [String: String]) -> String {
        custom.map { "\($0)=\($1)" }.sorted().joined(separator: "\n")
    }

    private static func stored() -> [String: String] {
        let lines = (UserDefaults.standard.string(forKey: storageKey) ?? "").split(separator: "\n")
        return Dictionary(lines.compactMap { line in
            line.firstIndex(of: "=").map { (String(line[..<$0]), String(line[line.index(after: $0)...])) }
        }) { $1 }
    }

    /// after a restore wrote the stored string
    func reload() { custom = Self.stored() }

    func combo(_ command: ShortcutCommand) -> KeyCombo? {
        if let text = custom[command.rawValue] { return KeyCombo(text) }
        return command.standard
    }

    subscript(command: ShortcutCommand) -> KeyboardShortcut? {
        combo(command)?.shortcut(localized: custom[command.rawValue] == nil)
    }

    func isCustom(_ command: ShortcutCommand) -> Bool { custom[command.rawValue] != nil }

    // MARK: - Keys no shortcut may take

    static var fixed: [Fixed] {
        func row(_ title: String, _ group: ShortcutCommand.Group, _ keys: String...) -> Fixed {
            Fixed(title: title, group: group, keys: keys.compactMap(KeyCombo.init))
        }
        func digits(_ title: String, _ group: ShortcutCommand.Group, _ prefix: String, _ count: Int) -> Fixed {
            Fixed(title: title, group: group, keys: (1...count).compactMap { KeyCombo("\(prefix)\($0)") })
        }
        let plugins = AddonPlugins.shared.commands.map { plugin in
            Fixed(title: plugin.command.title(nil), group: .view, keys: plugin.command.keys.map { KeyCombo($0.key, $0.modifiers) })
        }
        return [
            row("Settings…", .app, "⌘,"), row("Hide Artemis", .app, "⌘H"), row("Hide Others", .app, "⌥⌘H"),
            row("Quit Artemis", .app, "⌘Q"), row("Open Anything…", .file, "⌥⌘N"),
            row("Undo", .edit, "⌘Z"), row("Redo", .edit, "⇧⌘Z"), row("Cut", .edit, "⌘X"), row("Copy", .edit, "⌘C"),
            row("Paste", .edit, "⌘V"), row("Select All", .edit, "⌘A"),
            digits("Focus Pane 1–\(SplitGroup.maxPanes)", .view, "⌃⇧", SplitGroup.maxPanes),
        ] + (Addons.shared.installed.contains(.devTools) ? [] : [row("Show Web Inspector", .view, "⌥⌘I")])
            + plugins.filter { !$0.keys.isEmpty } + [
            row("Recent Tab", .navigate, "⌃⇥"), row("Tab Before Last", .navigate, "⌃⇧⇥"),
            digits("Go to Tab 1–8", .navigate, "⌘", 8), digits("Go to Space 1–9", .spaces, "⌃", 9),
            row("Minimise", .window, "⌘M"), row("Enter Full Screen", .window, "⌃⌘F"),
        ]
    }

    /// keys that edit text in a page or a field, and the system's own
    private static let kept: [KeyCombo: String] = {
        var out: [KeyCombo: String] = [:]
        let editing = ["←", "→", "↑", "↓"].flatMap { ["⌘\($0)", "⇧⌘\($0)"] } + "abdefhklnoptvy".map { "⌃\($0)" }
        for key in editing { out[KeyCombo(key)!] = "text editing" }
        for key in ["⇧⌘3", "⇧⌘4", "⇧⌘5"] { out[KeyCombo(key)!] = "screenshots" }
        out[KeyCombo("⌘`")!] = "switching windows"
        out[KeyCombo("⌃⌘Q")!] = "locking the Mac"
        return out
    }()

    func verdict(_ combo: KeyCombo, for command: ShortcutCommand) -> ShortcutVerdict {
        if combo.slot == command.standard?.slot || combo.slot == self.combo(command)?.slot { return .free }
        if combo.modifiers.isDisjoint(with: [.command, .control]), !combo.isFunctionKey { return .needsModifier }
        if let fixed = Self.fixed.first(where: { $0.keys.contains { $0.slot == combo.slot } }) { return .kept(fixed.title) }
        if let owner = Self.kept[combo] { return .kept(owner) }
        if let other = owner(of: combo) { return .taken(other) }
        return .free
    }

    func owner(of combo: KeyCombo) -> ShortcutCommand? {
        ShortcutCommand.allCases.first { $0.isAvailable && self.combo($0)?.slot == combo.slot }
    }

    // MARK: - Changing

    /// through the Settings window's undo stack, so ⌘Z takes a change or a reset back
    private func commit(_ changed: [String: String]) {
        Bindable(self).custom.undoable("Shortcuts").wrappedValue = changed
    }

    /// gives `command` the combination, or no key; whoever held it is left with none
    func set(_ combo: KeyCombo?, for command: ShortcutCommand) {
        var changed = custom
        // an unavailable command's key goes too, or it doubles up once that feature comes back
        if let combo {
            for other in ShortcutCommand.allCases where other != command && self.combo(other)?.slot == combo.slot {
                changed[other.rawValue] = ""
            }
        }
        changed[command.rawValue] = combo == command.standard ? nil : combo?.description ?? ""
        commit(changed)
    }

    /// back to the standard key, taking it back from a command that was given it since
    func reset(_ command: ShortcutCommand) { set(command.standard, for: command) }

    func resetAll() { commit([:]) }

    // MARK: - Key presses

    /// while a row records, every key press is its answer: Esc gives up, Delete clears, a refusal stays on show
    func record(_ event: NSEvent) -> Bool {
        guard let command = recording else { return false }
        let bare = event.modifierFlags.isDisjoint(with: KeyCombo.flags)
        if bare, event.keyCode == 53 {
            recording = nil
        } else if bare, event.keyCode == 51 {
            set(nil, for: command)
            recording = nil
        } else if let combo = KeyCombo(event) {
            let verdict = verdict(combo, for: command)
            if verdict == .free {
                set(combo, for: command)
                recording = nil
            } else {
                refused = (combo, verdict)
            }
        }
        return true
    }

    /// takes the refused combination from the command holding it
    func replace() {
        guard let command = recording, let refused, case .taken = refused.verdict else { return }
        set(refused.combo, for: command)
        recording = nil
    }

    /// a command-bar action given a key runs in the key browser window, when the bar would offer it there
    func runBarAction(_ event: NSEvent) -> Bool {
        guard !custom.isEmpty, NSApp.modalWindow == nil, let combo = KeyCombo(event),
            let command = custom.keys.compactMap(ShortcutCommand.init).first(where: {
                $0.group == .commandBar && $0.isAvailable && self.combo($0) == combo
            }),
            let manager = BrowserWindows.shared.manager(for: NSApp.keyWindow),
            let action = CommandBarEngine(manager: manager).action(command.rawValue)
        else { return false }
        action.run()
        return true
    }
}
