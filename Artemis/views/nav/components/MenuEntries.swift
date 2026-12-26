// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// a context menu as data, so the menu and VoiceOver's actions come from one list
struct MenuEntry {
    enum Kind {
        case button(() -> Void)
        case divider
        /// a line of text heading the menu
        case header
        /// spoken as "<spokenPrefix> <child title>", one action per child
        case submenu([MenuEntry], spokenPrefix: String)
    }

    var title = ""
    var systemImage: String?
    var role: ButtonRole?
    let kind: Kind

    static let divider = MenuEntry(kind: .divider)
    var isDivider: Bool { if case .divider = kind { true } else { false } }

    static func button(
        _ title: String, _ systemImage: String? = nil, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> MenuEntry {
        MenuEntry(title: title, systemImage: systemImage, role: role, kind: .button(action))
    }
}

extension [MenuEntry] {
    /// no divider leads, trails or follows another
    var tidied: [MenuEntry] {
        var kept: [MenuEntry] = []
        for entry in self where !(entry.isDivider && kept.last?.isDivider ?? true) { kept.append(entry) }
        if kept.last?.isDivider == true { kept.removeLast() }
        return kept
    }
}

/// the entries as a menu's items, in order
struct MenuEntriesView: View {
    let entries: [MenuEntry]

    init(entries: [MenuEntry]) { self.entries = entries.tidied }

    var body: some View {
        ForEach(entries.indices, id: \.self) { index in
            let entry = entries[index]
            switch entry.kind {
            case .button(let action):
                Button(role: entry.role, action: action) { label(entry) }
            case .divider:
                Divider()
            case .header:
                Text(entry.title)
            case .submenu(let children, _):
                Menu { MenuEntriesView(entries: children) } label: { label(entry) }
            }
        }
    }

    @ViewBuilder private func label(_ entry: MenuEntry) -> some View {
        if entry.systemImage == Broom.name {
            Label { Text(entry.title) } icon: { Image(nsImage: Broom.image) }.labelStyle(.titleAndIcon)
        } else if let systemImage = entry.systemImage {
            Label(entry.title, systemImage: systemImage).labelStyle(.titleAndIcon)
        } else {
            Text(entry.title)
        }
    }
}

/// the same entries as accessibility actions, which only take title-string buttons
struct MenuEntryActions: View {
    let entries: [MenuEntry]

    var body: some View {
        ForEach(Array(Self.actions(entries).enumerated()), id: \.offset) { _, action in
            Button(action.title, action: action.perform)
        }
    }

    static func actions(_ entries: [MenuEntry], prefix: String? = nil) -> [(title: String, perform: () -> Void)] {
        entries.flatMap { entry -> [(title: String, perform: () -> Void)] in
            switch entry.kind {
            case .button(let perform): [(prefix.map { "\($0) \(entry.title)" } ?? entry.title, perform)]
            case .divider, .header: []
            case .submenu(let children, let spokenPrefix): actions(children, prefix: spokenPrefix)
            }
        }
    }
}

/// the same entries as an AppKit menu, for views SwiftUI's contextMenu can't reach
extension NSMenu {
    convenience init(entries: [MenuEntry]) {
        self.init()
        for entry in entries.tidied {
            switch entry.kind {
            case .button(let action): addItem(ActionItem(entry, action))
            case .divider: addItem(.separator())
            case .header: addItem(.sectionHeader(title: entry.title))
            case .submenu(let children, _):
                let item = ActionItem(entry, nil)
                item.submenu = NSMenu(entries: children)
                addItem(item)
            }
        }
    }
}

private final class ActionItem: NSMenuItem {
    private let run: (() -> Void)?

    init(_ entry: MenuEntry, _ run: (() -> Void)?) {
        self.run = run
        super.init(title: entry.title, action: run == nil ? nil : #selector(fire), keyEquivalent: "")
        target = self
        image = entry.systemImage.flatMap { $0 == Broom.name ? Broom.image : NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run?() }
}
