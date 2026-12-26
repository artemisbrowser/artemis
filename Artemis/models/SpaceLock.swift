// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import Combine
import SwiftUI
import WebKit

/// which spaces asking for Touch ID are open right now — incognito windows'
/// included. Every one of them locks again the moment Artemis stops being the active app
@MainActor
@Observable
final class SpaceLock {
    static let shared = SpaceLock()

    /// Settings › Privacy & Security: every incognito window asks for Touch ID once Artemis has been away
    static let incognitoRequiresUnlockKey = "incognitoRequiresUnlock"

    private var unlocked: Set<UUID> = []
    /// spaces another device stopped locking: the lock comes off here at the next unlock
    var lockOffElsewhere: Set<UUID> = []
    /// the window whose locked space last asked by itself, until that window or Artemis is left
    @ObservationIgnored private weak var asked: NSWindow?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        observers = [
            NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    guard !OwnerUnlock.isPrompting else { return }
                    SpaceLock.shared.relock()
                }
            },
            // under an owner sheet, another app with a Dock tile taking focus locks; the sheet's own agent has none
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let other = app.map { $0.activationPolicy == .regular && $0.processIdentifier != getpid() } ?? false
                MainActor.assumeIsolated {
                    if other, OwnerUnlock.isPrompting { SpaceLock.shared.relock() }
                }
            },
            // the lobby takes key as an owner sheet comes up too, which leaves no window
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    if let window, !Lobby.isLobby(window), SpaceLock.shared.asked !== window { SpaceLock.shared.asked = nil }
                }
            },
        ]
    }

    /// locks every space again, as when the app loses focus
    func relock() {
        // an easel moved out of a space is recorded elsewhere only while that space is open
        if !unlocked.isEmpty { EaselPages.notePlaces() }
        unlocked.removeAll()
        asked = nil
        hideLocked()
        BrowserWindows.shared.current?.offerHandoff()
    }

    /// takes down what still shows a locked space's pages, the Peek opened there included, and ends what reads them
    func hideLocked() {
        let player = BrowserCore.shared.miniPlayer
        if let tab = player.tab, tab.manager?.space(of: tab).map(isLocked) == true {
            player.exitIfActive(for: tab)
        }
        for manager in BrowserWindows.shared.allManagers {
            if isLocked(manager.currentSpace) || manager.peekSpace.map(isLocked) == true { manager.closePeek() }
            // a favourite stays on screen over a locked space, and so does its address
            if isLocked(manager.currentSpace), manager.unlockedContentTab == nil { manager.closeAddressEdit() }
            if manager.easelCaptureDraft.map({ isLocked($0.space) }) == true { manager.endEaselCapture() }
            for space in manager.spaces + [manager.currentSpace] where isLocked(space) {
                for page in space.tabs.compactMap(\.madeWebView) {
                    AddonPlugins.shared.locked(page)
                    page.isInspectable = false
                }
                // an agent's fill prompt names saved logins and cards, which a lock hides
                for request in AgentBridge.shared.fills where !request.isAnswered && space.tabs.contains(where: { $0.id == request.tabID }) {
                    request.answer(nil)
                }
            }
        }
    }

    func isLocked(_ space: Space) -> Bool { space.requiresUnlock && !unlocked.contains(space.id) }

    /// the spaces locked right now, whose visits history leaves out until they open
    var lockedIDs: Set<UUID> { Set(BrowserCore.shared.spaces.lazy.filter(isLocked).map(\.id)) }

    /// `tab`, or nil while it is locked `space`'s own page
    func unlocked(_ tab: BrowserTab?, in space: Space?) -> BrowserTab? {
        tab.flatMap { $0.isEssential || space.map(isLocked) != true ? $0 : nil }
    }

    /// done by the person at the keyboard, so the space starts unlocked
    func requireUnlock(for space: Space) {
        space.requiresUnlock = true
        unlocked.insert(space.id)
        UserScriptWorld.reopen()
        Task { await BrowserCore.shared.profile(of: space).forgetPageText(visitedIn: [space.id]) }
    }

    /// a space locked right now keeps its lock unless the owner passes the check
    func stopRequiringUnlock(for space: Space) async {
        guard await unlock(space, to: "stop locking the \u{201C}\(space.name)\u{201D} space") else { return }
        space.requiresUnlock = false
    }

    /// applies to incognito windows already open as well as new ones. while one is locked,
    /// turning it off needs the owner, and stays on when they refuse
    func setIncognitoRequiresUnlock(_ on: Bool) async {
        if !on, let shut = incognitoSpaces.first(where: isLocked),
            !(await unlock(shut, to: "stop locking incognito windows"))
        {
            return
        }
        UserDefaults.standard.set(on, forKey: Self.incognitoRequiresUnlockKey)
        for space in incognitoSpaces {
            if on { requireUnlock(for: space) } else { space.requiresUnlock = false }
        }
        if !on { UserScriptWorld.reopen() }
    }

    /// true once `space` is open, asking the owner while it is locked, or `again` while open too
    @discardableResult
    func unlock(_ space: Space, to reason: String? = nil, again: Bool = false) async -> Bool {
        guard again || isLocked(space) else { return true }
        let isIncognito = incognitoSpaces.contains { $0 === space }
        let reason = reason ?? (isIncognito ? "open your incognito window" : "open the \u{201C}\(space.name)\u{201D} space")
        guard !OwnerUnlock.isPrompting, await OwnerUnlock.check(reason) else { return false }
        guard isLocked(space) else { return true }
        unlocked.insert(space.id)
        UserScriptWorld.reopen()
        if lockOffElsewhere.remove(space.id) != nil {
            space.requiresUnlock = false
            BrowserWindows.shared.mainManagers.first?.scheduleSave()
        }
        for manager in BrowserWindows.shared.allManagers where manager.currentSpace === space { manager.prepareCurrentSpace() }
        BrowserWindows.shared.current?.offerHandoff()
        LiveRefresh.shared.reschedule()
        return true
    }

    /// a locked space asking by itself: as it is shown in the active app's key window, then once each time
    /// that window is come back to
    func ask(for space: Space, in window: NSWindow?, arriving: Bool) {
        guard isLocked(space), NSApp.isActive, let window, window.isKeyWindow, arriving || asked !== window else { return }
        asked = window
        Task { await unlock(space) }
    }

    private var incognitoSpaces: [Space] {
        BrowserWindows.shared.allManagers.filter { $0.kind == .incognito }.map(\.currentSpace)
    }
}

/// stands in for a locked space's page until Touch ID or the account password opens it
struct LockedSpaceView: View {
    @Environment(\.chromeInk) private var ink
    @Environment(TabManager.self) private var tabManager
    let space: Space

    /// a window can turn key before its manager is registered
    private static let returns = Publishers.MergeMany(
        [NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification, BrowserWindows.didRegisterNotification]
            .map { NotificationCenter.default.publisher(for: $0) })

    var body: some View {
        VStack(spacing: 12) {
            Button { Task { await SpaceLock.shared.unlock(space) } } label: {
                Image(systemName: LockedSpaceView.glyph)
                    .font(.system(size: 48, weight: .light))
                    .frame(width: 96, height: 96)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tooltip("Unlock \(space.name)")
            .accessibilityLabel("Unlock \(space.name)")
            if SpaceLock.shared.lockOffElsewhere.contains(space.id) {
                Text("Lock turned off on another device.")
                    .font(.body)
            }
        }
        .foregroundStyle(ink.opacity(0.85))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: space.id) { ask(arriving: true) }
        .onReceive(Self.returns) { _ in ask(arriving: false) }
    }

    /// a self-test locks spaces in place under a check that always passes
    private func ask(arriving: Bool) {
        #if ARTEMIS_LAB
            if SelfTest.isRequested, !SelfTest.locksAsk { return }
        #endif
        SpaceLock.shared.ask(for: space, in: BrowserWindows.shared.window(of: tabManager), arriving: arriving)
    }

    static var glyph: String { OwnerUnlock.method == "Touch ID" ? "touchid" : "lock.fill" }
}

/// the sidebar's tab list while its space is locked
struct LockedTabsNote: View {
    @Environment(\.chromeInk) private var ink
    let space: Space

    var body: some View {
        Button {
            Task { await SpaceLock.shared.unlock(space) }
        } label: {
            Label("Click to unlock", systemImage: LockedSpaceView.glyph)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(0.55))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
