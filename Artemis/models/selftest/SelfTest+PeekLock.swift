// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// a Peek goes with the space it was opened in: locked with it, in its jar, wherever the window has moved to since
    static func testPeekLock(manager: TabManager) async {
        let home = manager.currentSpace
        let profile = manager.createProfile(name: "SelfTest Peek Lock", icon: "lock.fill")
        let vault = Space(name: "SelfTest Peek Lock", icon: "lock.fill", profileID: profile.id)
        manager.spaces.append(vault)
        let page = URL(string: "about:blank")!, link = URL(string: "https://peek-lock.selftest.example/")!
        defer {
            manager.closePeek()
            manager.selectSpace(home, animatePosition: false)
            manager.spaces.removeAll { $0 === vault }
            manager.deleteProfile(profile)
        }
        func peek(in space: Space) -> BrowserTab? {
            manager.closePeek()
            manager.selectSpace(space, animatePosition: false)
            manager.peek(page)
            return manager.peekTab
        }
        func leaveApp() { NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp) }

        SpaceLock.shared.requireUnlock(for: vault)
        let mine = peek(in: vault)
        manager.selectSpace(home, animatePosition: false)
        let kept = mine != nil && manager.peekTab === mine
        leaveApp()
        record(
            "peek lock: leaving Artemis closes a locking space's Peek, though the window shows another space",
            kept && manager.peekTab == nil, "open after the switch \(kept), after leaving \(manager.peekTab != nil)")

        let free = peek(in: home)
        leaveApp()
        record("peek lock: a Peek of a space that never locks stays open", free != nil && manager.peekTab === free)

        let player = manager.miniPlayer
        /// whether a Peek's video, popped out, is let go once `leave` takes the Peek down
        func letsGo(of space: Space, _ leave: () -> Void) -> (popped: Bool, gone: Bool) {
            let shown = peek(in: space)
            if let shown { player.toggle(shown) }
            let popped = shown != nil && player.tab === shown
            leave()
            defer { player.dismiss() }
            return (popped, manager.peekTab == nil && !player.isActive && shown?.isMiniPlayerActive == false)
        }
        let closed = letsGo(of: home) { manager.closePeek() }
        record("peek lock: closing a Peek closes its video's mini-player", closed.popped && closed.gone, "\(closed)")
        SpaceLock.shared.requireUnlock(for: vault)
        let left = letsGo(of: vault, leaveApp)
        record("peek lock: a locking space's Peek takes its video's mini-player with it", left.popped && left.gone, "\(left)")

        SpaceLock.shared.requireUnlock(for: vault)
        let first = peek(in: home)
        manager.openLink(link, as: .peek, from: first)
        let reused = first != nil && manager.peekTab === first
        manager.selectSpace(vault, animatePosition: false)
        let opener = manager.newTab(url: nil, select: true, opensBar: false)
        manager.openLink(link, as: .peek, from: opener)
        let jar = manager.peekTab?.dataStore === profile.dataStore
        manager.selectSpace(home, animatePosition: false)
        leaveApp()
        record(
            "peek lock: a link peeked at from another space opens in that space's jar and locks with it",
            reused && jar && manager.peekTab == nil,
            "same space reuses \(reused), jar \(jar), open after leaving \(manager.peekTab != nil)")
        manager.close(opener, files: false)

        SpaceLock.shared.requireUnlock(for: vault)
        let moved = peek(in: vault)
        await settle(.seconds(2)) { moved?.url != nil }
        let tab = manager.promotePeek()
        SpaceLock.shared.relock()
        record(
            "peek lock: a Peek made a tab is locked away with the space it joined",
            tab != nil && tab === moved && tab?.isLockedAway == true && manager.unlockedContentTab == nil,
            "same page \(tab === moved), locked away \(tab?.isLockedAway == true)")
        if let tab { manager.close(tab, files: false) }
    }
}
#endif
