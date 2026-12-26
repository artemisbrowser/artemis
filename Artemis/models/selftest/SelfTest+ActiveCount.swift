// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import SwiftUI

extension SelfTest {
    /// the daily count, sent only to a server on this Mac
    static func testActiveCount(manager: TabManager) async {
        func day(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
        func ping(_ now: String, after last: String?) -> ActiveCount.Ping? {
            ActiveCount.ping(at: day(now), lastCounted: last.map(day), version: "1.2.0", channel: "beta")
        }
        func flags(_ now: String, after last: String?) -> [Bool]? {
            ping(now, after: last).map { [$0.firstThisWeek, $0.firstThisMonth] }
        }
        record("active count: the first count is a first in both", flags("2026-12-23T10:00:00Z", after: nil) == [true, true])
        record("active count: one a day", ping("2026-12-23T23:59:59Z", after: "2026-12-23T00:00:00Z") == nil)
        record("active count: the next day is no first", flags("2026-12-24T00:00:00Z", after: "2026-12-23T00:00:00Z") == [false, false])
        record("active count: Monday starts a week", flags("2026-12-28T00:00:00Z", after: "2026-12-27T00:00:00Z") == [true, false])
        record("active count: a month can start mid-week", flags("2027-01-01T00:00:00Z", after: "2026-12-31T00:00:00Z") == [false, true])

        let suite = "selftest-activecount", defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = CountingServer()
        guard let port = await server.start() else { return record("active count: the stub server starts", false) }
        defer { server.stop() }
        let address = URL(string: "http://127.0.0.1:\(port)/")!, now = day("2026-12-23T10:00:00Z")
        func send(at date: Date = now, channel: String? = "beta", isBrowsing: Bool = true) async {
            await ActiveCount.send(to: address, channel: channel, at: date, defaults: defaults, isBrowsing: isBrowsing)
        }
        let standard = UserDefaults.standard, keys = [ActiveCount.enabledKey, ActiveCount.askedKey]
        let kept = keys.map(standard.object)
        defer {
            manager.card = nil
            for (key, value) in zip(keys, kept) { standard.set(value, forKey: key) }
        }
        let content = BrowserWindows.shared.window(of: manager)?.contentView
        // SwiftUI builds its tree only once an assistive client sets this, as VoiceOver does
        let enhanced = Selector(("accessibilitySetEnhancedUserInterfaceAttribute:"))
        guard NSApp.responds(to: enhanced) else { return record("active count: AppKit has the enhanced-UI switch", false) }
        NSApp.perform(enhanced, with: NSNumber(value: true))
        defer { NSApp.perform(enhanced, with: NSNumber(value: false)) }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func control(_ label: String, in e: NSObject?, depth: Int = 0) -> NSObject? {
            guard let e, depth < 60 else { return nil }
            // AppKit's switch has no label of its own: its title element names it
            let title = (ax(e, "accessibilityTitleUIElement") as? NSObject).flatMap { ax($0, "accessibilityValue") }
            if [ax(e, "accessibilityLabel"), title].contains(where: { $0 as? String == label }),
                e.responds(to: Selector(("accessibilityPerformPress"))),
                ["AXButton", "AXCheckBox", "AXSwitch"].contains(ax(e, "accessibilityRole") as? String)
            {
                return e
            }
            return (ax(e, "accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { control(label, in: $0 as? NSObject, depth: depth + 1) }.first
        }
        func press(_ label: String) async -> Bool {
            await settle { control(label, in: content) != nil }
            guard let found = control(label, in: content) else { return false }
            // AppKit's switch flips and answers false
            _ = found.perform(Selector(("accessibilityPerformPress")))
            return true
        }
        func ask(_ window: TabManager? = nil, channel: String? = "beta") -> Bool {
            ActiveCount.ask(in: window ?? manager, channel: channel, isReleased: true)
        }
        /// what the card left behind, as the daily send sees it
        func carry() { defaults.set(standard.object(forKey: ActiveCount.enabledKey), forKey: ActiveCount.enabledKey) }
        /// asks as if never asked before, then closes the card by its Done after flipping the switch or not
        func answer(flipping: Bool) async -> Bool {
            keys.forEach(standard.removeObject)
            guard ask() else { return false }
            if flipping, await !press(ActiveCount.title) { return false }
            guard await press("Done") else { return false }
            await settle { manager.card == nil && control("Done", in: content) == nil }
            carry()
            return manager.card == nil
        }

        manager.card = nil
        keys.forEach(standard.removeObject)
        let incognito = makeIncognito(from: manager)
        record(
            "active count: a local build, a lab and an incognito window are never asked",
            !ask(channel: nil) && !ActiveCount.ask(in: manager, channel: "beta") && !ask(incognito)
                && !standard.bool(forKey: ActiveCount.askedKey))
        incognito.windowWillClose()

        let asked = ask()
        await settle { control("Done", in: content) != nil }
        carry()
        await send()
        record(
            "active count: nothing is sent while the card waits",
            asked && control("Done", in: content) != nil && manager.card == .activeCount && server.connections == 0)
        content?.window?.makeFirstResponder(nil)
        func type(_ key: String, _ code: UInt16) {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: content?.window?.windowNumber ?? 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: code
            ).map(NSApp.sendEvent)
        }
        type("\r", 36)
        try? await Task.sleep(for: .milliseconds(300))
        record(
            "active count: a stray Return answers nothing",
            manager.card == .activeCount && standard.object(forKey: ActiveCount.enabledKey) == nil)
        type("\u{1b}", 53)
        await settle { manager.card == nil }
        record(
            "active count: Esc closes the card without an answer",
            manager.card == nil && standard.object(forKey: ActiveCount.enabledKey) == nil)
        manager.card = nil
        carry()
        await settle { control("Done", in: content) == nil }
        await send()
        record(
            "active count: a card closed without Done leaves the Mac uncounted and never asks again",
            server.connections == 0 && standard.object(forKey: ActiveCount.enabledKey) == nil && !ask() && manager.card == nil)

        let (ratio, place) = await activeCountContrast(manager: manager)
        record("active count: the card's words keep 4.5:1 over a white and a black page", ratio >= 4.5, "\(ratio) \(place)")

        let opened = await barsAfterCard(manager: manager, isShown: { control("Done", in: content) != nil })
        record(
            "active count: a closed card opens the ⌘T bar over a blank page, not over a locked space or a failed page",
            opened == ["blank": true, "locked": false, "failed": false], "\(opened)")

        // before the switch is flipped: a card asked for while the last one animates out keeps its switch
        let agreed = await answer(flipping: false)
        record(
            "active count: Done with the switch as it stands turns the count on and never asks again",
            agreed && defaults.bool(forKey: ActiveCount.enabledKey) && server.connections == 0 && !ask(),
            "Done pressed \(agreed), counts \(standard.object(forKey: ActiveCount.enabledKey) ?? "unset")")
        let turnedOff = await answer(flipping: true)
        await send()
        await send(at: now + 40 * 86400)
        record(
            "active count: Done with the switch off sends nothing, then or later, and never asks again",
            turnedOff && standard.object(forKey: ActiveCount.enabledKey) as? Bool == false && server.connections == 0 && !ask())
        defaults.set(true, forKey: ActiveCount.enabledKey)
        await send(channel: nil)
        await send(isBrowsing: false)
        record("active count: a local build and a Mac with only incognito windows send nothing", server.connections == 0)

        server.status = "503 Service Unavailable"
        await send()
        record("active count: a refused day is not counted", server.connections == 1 && defaults.object(forKey: ActiveCount.dayKey) == nil)
        server.status = "200 OK"
        await send()
        await send(at: now + 3600)
        record(
            "active count: it is tried again, then the day is done",
            server.connections == 2 && defaults.object(forKey: ActiveCount.dayKey) as? Date == day("2026-12-23T00:00:00Z"))

        // each piece but the last ends in one request's headers, after its request line
        let pieces = server.received.components(separatedBy: "\r\n\r\n")
        let headers = Set(pieces.dropLast().flatMap { $0.components(separatedBy: "\r\n").dropFirst() })
        let body = pieces.last.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        record("active count: the body is four fields", Set(body.keys) == ["version", "channel", "firstThisWeek", "firstThisMonth"], "\(body)")
        let allowed: Set = [
            "Host: 127.0.0.1:\(port)", "Content-Type: application/json", "Connection: keep-alive", "Accept: */*",
            "Accept-Encoding: gzip, deflate", "Accept-Language: *", "User-Agent: Artemis",
        ]
        record(
            "active count: both requests carry only the allowed headers and values",
            pieces.count == 3 && headers.filter { !$0.hasPrefix("Content-Length: ") } == allowed,
            headers.sorted().joined(separator: " | "))
        defaults.set(false, forKey: ActiveCount.enabledKey)
        await send(at: now + 86400)
        record("active count: switched off in Settings, it stops", server.connections == 2)
        record("active count: a lab build has no way to the real count", ActiveCount.endpoint.host() == "127.0.0.1")
    }

    /// whether the ⌘T bar opens once the count card leaves, by what the window shows; a page that couldn't be set up is left out
    private static func barsAfterCard(manager: TabManager, isShown: () -> Bool) async -> [String: Bool] {
        let home = manager.currentSpace, check = OwnerUnlock.check
        OwnerUnlock.check = { _ in false }
        let space = manager.createSpace(
            name: "SelfTest Card", icon: "lock.fill", appearance: SpacePreset.all[1].appearance, profileID: manager.currentProfile.id)
        manager.selectSpace(space, animatePosition: false)
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.card = nil
            manager.isCommandBarVisible = false
            space.requiresUnlock = false
            manager.close(tab, files: false)
            manager.selectSpace(home, animatePosition: false)
            manager.deleteSpace(space)
            OwnerUnlock.check = check
        }
        func opensBar() async -> Bool? {
            manager.isCommandBarVisible = false
            manager.card = .activeCount
            await settle { isShown() }
            guard isShown() else { return nil }
            manager.card = nil
            await settle { !isShown() }
            await settle(.seconds(1)) { manager.isCommandBarVisible }
            return manager.isCommandBarVisible
        }
        var opened: [String: Bool] = [:]
        opened["blank"] = await opensBar()
        space.requiresUnlock = true
        if SpaceLock.shared.isLocked(space) { opened["locked"] = await opensBar() }
        space.requiresUnlock = false
        tab.load(URL(string: "http://127.0.0.1:9/")!)
        await settle { tab.loadError != nil }
        if tab.loadError != nil, tab.url == nil { opened["failed"] = await opensBar() }
        return opened
    }

    /// the lowest contrast of the count card's texts as drawn, and where; 0 when a text couldn't be measured.
    /// Needs the enhanced-UI switch on
    private static func activeCountContrast(manager: TabManager) async -> (ratio: Double, place: String) {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map({ unsafeBitCast($0, to: CreateImage.self) })
        else { return (0, "no capture") }
        func texts(in e: NSObject, depth: Int = 0) -> [CGRect] {
            func ax(_ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
            if ax("accessibilityRole") as? String == "AXStaticText" { return (ax("accessibilityFrame") as? NSValue).map { [$0.rectValue] } ?? [] }
            return depth > 60 ? [] : (ax("accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { texts(in: $0, depth: depth + 1) }
        }
        let stand = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 460, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
        stand.isReleasedWhenClosed = false
        defer { stand.close() }
        var worst = (ratio: Double.infinity, place: "")
        for look in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            for page in [Color.white, .black] {
                stand.appearance = NSAppearance(named: look)
                let host = NSHostingView(rootView: ZStack { page; Color.black.opacity(0.25); ActiveCountCard(manager: manager) })
                stand.contentView = host
                stand.orderBack(nil)
                try? await Task.sleep(for: .milliseconds(500))
                let place = "\(look.rawValue) over \(page)", frames = texts(in: host)
                guard frames.count >= 3, let image = createImage(.null, 1 << 3, CGWindowID(stand.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
                else { return (0, "\(frames.count) texts, \(place)") }
                let bitmap = NSBitmapImageRep(cgImage: image), scale = Double(image.width) / stand.frame.width
                for frame in frames {
                    let xs = Int((frame.minX - stand.frame.minX) * scale)..<Int((frame.maxX - stand.frame.minX) * scale)
                    let ys = Int((stand.frame.maxY - frame.maxY) * scale)..<Int((stand.frame.maxY - frame.minY) * scale)
                    let lights = stride(from: ys.lowerBound, to: ys.upperBound, by: 2).flatMap { y in
                        xs.compactMap { x in
                            bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                                .map { RGBA($0.redComponent, $0.greenComponent, $0.blueComponent).luminance }
                        }
                    }.sorted()
                    guard !lights.isEmpty else { return (0, "nothing drawn, \(place)") }
                    // most of a text's box is ground; its ink is the 0.5 % furthest from it
                    let ground = lights[lights.count / 2] + 0.05, edge = lights.count / 200
                    let ratio = max(ground / (lights[edge] + 0.05), (lights[lights.count - 1 - edge] + 0.05) / ground)
                    if ratio < worst.ratio { worst = (ratio, place) }
                }
            }
        }
        return worst
    }
}
#endif
