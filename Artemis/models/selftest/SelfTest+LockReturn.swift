// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

extension SelfTest {
    /// a locked space asks by itself only while this is on; other groups lock spaces in place
    static var locksAsk = false

    /// a locked window asks for its owner as it is come back to, once, and never as it is left
    static func testLockReturn(manager: TabManager) async {
        guard let main = BrowserWindows.shared.window(of: manager) else { return record("lock return: the window is up", false) }
        let defaults = UserDefaults.standard, key = SpaceLock.incognitoRequiresUnlockKey
        let wasOn = defaults.object(forKey: key), check = OwnerUnlock.check, home = manager.currentSpace
        let vault = Space(name: "SelfTest Return", icon: "lock.fill", profileID: manager.currentProfile.id)
        let center = NotificationCenter.default
        var asks: [String] = [], passes = false, held = false, incognito: [NSWindow] = []
        // as Touch ID's sheet does, takes the app's focus while it is up: the lobby holds key until it has answered
        OwnerUnlock.check = { reason in
            asks.append(reason)
            let window = Lobby.keyWindow, lobby = NSApp.windows.first(where: Lobby.isLobby)
            let passed = await OwnerUnlock.prompting {
                lobby?.orderFront(nil)
                lobby?.makeKey()
                center.post(name: NSApplication.didResignActiveNotification, object: NSApp)
                repeat { try? await Task.sleep(for: .milliseconds(100)) } while held
                return passes
            }
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                guard NSApp.isActive else { return }
                if lobby?.isKeyWindow == true { window?.makeKey() }
                center.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            }
            return passed
        }
        defaults.set(true, forKey: key)
        locksAsk = true
        defer {
            locksAsk = false
            OwnerUnlock.check = check
            if let wasOn { defaults.set(wasOn, forKey: key) } else { defaults.removeObject(forKey: key) }
            incognito.forEach { $0.close() }
            manager.selectSpace(home, animatePosition: false)
            manager.spaces.removeAll { $0 === vault }
        }
        func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        /// how many times it was asked by the end of `act` and a second more
        func count(_ act: () async -> Void) async -> Int {
            asks = []
            await act()
            await pause(1)
            return asks.count
        }
        func front(_ window: NSWindow) async {
            window.makeKeyAndOrderFront(nil)
            await settle { window.isKeyWindow }
        }
        // another app takes the front, its window beside ours, and gives it back
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lock-return-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("helper.js")
        try? standIn.write(to: script, atomically: true, encoding: .utf8)
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        other.arguments = ["-l", "JavaScript", script.path, "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath, dir.path]
        try? other.run()
        defer { other.terminate() }
        await settle(.seconds(15)) {
            NSRunningApplication(processIdentifier: other.processIdentifier)?.activationPolicy == .regular
        }
        var step = 0
        func send(_ command: String) async {
            step += 1
            let file = dir.appendingPathComponent("\(step)")
            try? command.write(to: file, atomically: true, encoding: .utf8)
            await settle(.seconds(15)) { FileManager.default.fileExists(atPath: file.path + ".done") }
        }
        func leave() async {
            if let app = NSRunningApplication(processIdentifier: other.processIdentifier) { NSApp.yieldActivation(to: app) }
            await send("front")
            await settle(.seconds(5)) { !NSApp.isActive }
        }
        func comeBack(to window: NSWindow) async {
            await send("plain")
            await settle(.seconds(5)) { NSApp.isActive }
            if !window.isKeyWindow, asks.isEmpty { await front(window) }
        }

        for _ in 0..<2 {
            let known = Set(BrowserWindows.shared.allManagers.map(ObjectIdentifier.init))
            IncognitoWindow.open()
            var window: NSWindow?
            await settle(.seconds(10)) {
                window = BrowserWindows.shared.allManagers.first { $0.kind == .incognito && !known.contains(ObjectIdentifier($0)) }
                    .flatMap(BrowserWindows.shared.window(of:))
                return window != nil
            }
            if let window { incognito.append(window) }
        }
        guard incognito.count == 2 else { return record("lock return: two incognito windows open", false, "\(incognito.count)") }
        let spaces = incognito.compactMap { BrowserWindows.shared.manager(for: $0)?.currentSpace }
        func locked(_ index: Int) -> Bool { SpaceLock.shared.isLocked(spaces[index]) }
        await front(incognito[0])
        let ready = NSApp.isActive && incognito[0].isKeyWindow && !locked(0) && !locked(1)

        let leaving = await count { await leave() }
        record(
            "lock return: leaving locks an incognito window and asks nothing", ready && !NSApp.isActive && locked(0) && leaving == 0,
            "ready \(ready), away \(!NSApp.isActive), locked \(locked(0)), asked \(leaving)")
        let returning = await count { await comeBack(to: incognito[0]) }
        record(
            "lock return: coming back to it asks once, and a cancel is not asked again as the sheet goes",
            returning == 1 && locked(0), "asked \(returning), locked \(locked(0))")
        passes = true
        let leavingAgain = await count { await leave() }
        let opening = await count { await comeBack(to: incognito[0]) }
        record(
            "lock return: the next return asks again, and a pass opens it",
            leavingAgain == 0 && opening == 1 && !locked(0), "leaving \(leavingAgain), back \(opening), locked \(locked(0))")

        passes = false
        await leave()
        held = true
        let both = await count {
            await comeBack(to: incognito[0])
            await pause(0.5)
            await front(incognito[1])
            await pause(0.5)
            held = false
        }
        record(
            "lock return: a second locked window raises no second sheet, with the first up or as it goes",
            both == 1 && locked(0) && locked(1), "asked \(both)")
        let first = await count { await front(incognito[0]) }, second = await count { await front(incognito[1]) }
        record(
            "lock return: moving between two locked windows asks for each as it turns key", first == 1 && second == 1,
            "\(first), \(second)")

        manager.spaces.append(vault)
        vault.requiresUnlock = true
        await front(main)
        let arriving = await count { manager.selectSpace(vault, animatePosition: false) }
        manager.selectSpace(home, animatePosition: false)
        await pause(1)
        let again = await count { manager.selectSpace(vault, animatePosition: false) }
        record(
            "lock return: arriving on a locked space in the key window asks at once, each time",
            arriving == 1 && again == 1 && asks.first?.contains(vault.name) == true, "\(arriving), \(again)")
        let left = await count { await leave() }
        passes = true
        let back = await count { await comeBack(to: main) }
        record(
            "lock return: a locked space asks on the return too, not on leaving",
            left == 0 && back == 1 && !SpaceLock.shared.isLocked(vault), "leaving \(left), back \(back)")
    }
}
#endif
