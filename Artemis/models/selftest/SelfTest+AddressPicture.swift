// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI
import WebKit

private final class PillCounter: NSHostingView<AnyView> {
    var layouts = 0

    override func layout() {
        layouts += 1
        super.layout()
    }
}

extension SelfTest {
    /// the sidebar pill's address is a picture that names the page in the turn it changes, dissolves in the render
    /// server, looks as SwiftUI draws it, and goes with its page
    static func testAddressPicture(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let root = window.contentView else {
            return record("address picture: the window is up", false)
        }
        func canvas(in view: NSView?) -> AddressLayer.Canvas? {
            guard let view else { return nil }
            return view as? AddressLayer.Canvas ?? view.subviews.lazy.compactMap { canvas(in: $0) }.first
        }
        func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

        let defaults = UserDefaults.standard, toolbar = defaults.object(forKey: BrowserToolbar.shownKey)
        let origin = manager.currentSpace, wasCollapsed = manager.isSidebarCollapsed
        defaults.set(false, forKey: BrowserToolbar.shownKey)
        manager.isSidebarCollapsed = false
        var made: [Space] = [], tabs: [BrowserTab] = []
        defer {
            for space in made.reversed() { manager.deleteSpace(space) }
            manager.selectSpace(origin)
            manager.isSidebarCollapsed = wasCollapsed
            defaults.set(toolbar, forKey: BrowserToolbar.shownKey)
        }
        for address in ["https://one.selftest.example/", "http://two.selftest.example/", "https://a.very.long.name.of.a.host.selftest.example/"] {
            let space = manager.createSpace(
                name: "Address \(made.count + 1)", icon: "link", appearance: origin.appearance, profileID: origin.profileID)
            let tab = manager.newTab(url: nil, select: true, in: space, opensBar: false), url = URL(string: address)!
            tab.webView.loadHTMLString("<html><body>\(address)</body></html>", baseURL: url)
            await settle { tab.url == url && !tab.isLoading }
            made.append(space)
            tabs.append(tab)
        }
        manager.isCommandBarVisible = false
        manager.selectSpace(made[0])
        becomeKey(window)
        await pause(900)

        // the pill in a host of its own, so only its own layouts count
        let frame = manager.urlPillFrame
        let pill = PillCounter(rootView: AnyView(UrlField().environment(manager).environment(ExtensionManager.shared)))
        pill.frame = NSRect(x: 0, y: 0, width: 240, height: 36)
        let holder = NSWindow(contentRect: pill.frame, styleMask: .borderless, backing: .buffered, defer: false)
        holder.isReleasedWhenClosed = false
        holder.contentView = pill
        holder.displayIfNeeded()
        await pause(600)
        let drawn = pill.layouts
        manager.selectSpace(made[2])
        await pause(800)
        let layouts = pill.layouts - drawn
        manager.selectSpace(made[0])
        await pause(600)
        /// the picture on show once the pill is `width` wide
        func picture(at width: CGFloat) async -> ObjectIdentifier? {
            holder.setContentSize(NSSize(width: width, height: 36))
            holder.displayIfNeeded()
            await pause(60)
            return (canvas(in: pill)?.layer?.sublayers?.first?.contents as AnyObject?).map(ObjectIdentifier.init)
        }
        var seen: [ObjectIdentifier?] = []
        for width in [300.0, 320, 340, 280, 240] { seen.append(await picture(at: width)) }
        let cut = await picture(at: 120)
        pill.rootView = AnyView(EmptyView())
        await pause(100)
        manager.urlPillFrame = frame
        record("address picture: a switch lays the pill out for the change, not for each frame",
               drawn > 0 && (1..<8).contains(layouts), "\(layouts) layouts, \(drawn) before it")

        record("address picture: a new width draws no new picture while the words fit",
               seen[0] != nil && Set(seen).count == 1 && cut != nil && cut != seen[0], "\(Set(seen).count) pictures for \(seen.count) widths")

        guard let live = canvas(in: root) else {
            return record("address picture: the sidebar's pill shows one", false, "none in the window")
        }
        func names(_ tab: BrowserTab?) -> Bool {
            live.face?.address == UrlField.displayText(for: tab) && live.face?.warns == UrlField.warnsNotSecure(tab)
        }
        /// when the running dissolve begins and ends, once Core Animation has taken it
        func dissolve() -> (begin: CFTimeInterval, end: CFTimeInterval)? {
            live.layer?.sublayers?.first?.animation(forKey: kCATransition).flatMap {
                $0.beginTime > 0 ? ($0.beginTime, $0.beginTime + $0.duration) : nil
            }
        }
        var first = false, inside = false, atOnce = false
        // a busy Mac can take longer over the second switch than the dissolve has left
        for _ in 0..<8 where !inside {
            manager.selectSpace(made[0])
            await pause(600)
            manager.selectSpace(made[1])
            await settle(.seconds(1)) { dissolve() != nil }
            first = names(tabs[1]) && live.isDissolving
            let end = dissolve()?.end ?? 0
            manager.selectSpace(made[2])
            await settle(.milliseconds(100)) { names(tabs[2]) }
            inside = first && CACurrentMediaTime() < end
            atOnce = names(tabs[2]) && !live.isDissolving
        }
        record("address picture: a switch dissolves into the new address, its mark with it", first)
        record("address picture: a second switch inside that shows the last address at once", inside && atOnce,
               "\(live.face?.address ?? "none"), inside \(inside), dissolving \(live.isDissolving)")

        manager.selectSpace(made[0])
        await pause(600)
        var worked: CFTimeInterval = 0
        withObservationTracking { _ = manager.selectedSpaceID } onChange: {
            usleep(60_000)
            worked = CACurrentMediaTime()
        }
        manager.selectSpace(made[1])
        await settle(.seconds(1)) { dissolve() != nil }
        let begin = dissolve()?.begin ?? .infinity
        record("address picture: its dissolve counts from before the switch's work was done", begin < worked,
               String(format: "%.0f ms after that work", (begin - worked) * 1000))
        await pause(500)
        manager.selectSpace(made[0])
        await settle(.seconds(1)) { live.isDissolving }
        await pause(500)
        record("address picture: a dissolve ends, and lets go of the old picture", names(tabs[0]) && !live.isDissolving)

        // a locked space in the key window asks for the owner by itself
        let check = OwnerUnlock.check
        OwnerUnlock.check = { _ in false }
        made[0].requiresUnlock = true
        await settle(.seconds(1)) { names(nil) }
        record("address picture: a locked space's address goes at once", names(nil) && !live.isDissolving,
               "\(live.face?.address ?? "none"), dissolving \(live.isDissolving)")
        made[0].requiresUnlock = false
        OwnerUnlock.check = check
        await settle(.seconds(1)) { names(tabs[0]) }

        manager.editAddress()
        await settle { manager.addressBarOrigin != nil }
        let moved = URL(string: "https://three.selftest.example/")!
        tabs[0].webView.loadHTMLString("<html><body>three</body></html>", baseURL: moved)
        await settle { tabs[0].url == moved && names(tabs[0]) }
        record("address picture: an address that changes while it is edited doesn't dissolve", names(tabs[0]) && !live.isDissolving)
        manager.isCommandBarVisible = false
        await settle { manager.addressBarOrigin == nil }

        await looksAsSwiftUIDrawsIt(tabs, scale: window.backingScaleFactor)

        if let incognito = await Scripting.openWindow(incognito: true) {
            let hidden = URL(string: "https://hidden.selftest.example/")!
            let tab = incognito.newTab(url: nil, select: true, opensBar: false)
            incognito.isCommandBarVisible = false
            tab.webView.loadHTMLString("<html><body>hidden</body></html>", baseURL: hidden)
            weak var picture: AddressLayer.Canvas?
            await settle {
                picture = canvas(in: BrowserWindows.shared.window(of: incognito)?.contentView)
                return picture?.face?.address == hidden.host()
            }
            let shown = picture?.face?.address == hidden.host()
            incognito.close(tab)
            await settle { picture?.face?.address != hidden.host() }
            await pause(500)
            record("address picture: an incognito address leaves with its page",
                   shown && picture?.face?.address != hidden.host() && picture?.isDissolving != true,
                   "shown \(shown), then \(picture?.face?.address ?? "no pill")")
            BrowserWindows.shared.window(of: incognito)?.close()
            becomeKey(window)
        } else {
            record("address picture: an incognito window opens", false)
        }
    }

    /// two windows, one with the picture and one with SwiftUI's own words, compared as the window server shows them
    private static func looksAsSwiftUIDrawsIt(_ tabs: [BrowserTab], scale: CGFloat) async {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        func pixels(_ view: some View, contrast: Bool) async -> [UInt8] {
            let window = NSWindow(
                contentRect: NSRect(x: 40, y: 40, width: 240, height: 36), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: contrast ? .accessibilityHighContrastDarkAqua : .darkAqua)
            window.contentView = NSHostingView(rootView: view)
            window.orderBack(nil)
            defer { window.close() }
            try? await Task.sleep(for: .milliseconds(250))
            guard let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue() else { return [] }
            var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
            CGContext(
                data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return data
        }
        // the mark is drawn within a tenth of a pixel of its place, which shows in its edges only
        var close = true, seen: [String] = []
        for contrast in [false, true] {
            for (ink, fill) in [(Color.white, Color(red: 0.16, green: 0.14, blue: 0.3)), (SpaceAppearance.darkInk, Color(red: 0.85, green: 0.9, blue: 0.8))] {
                for tab in tabs {
                    func pill(_ words: some View) -> some View {
                        words.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 14).padding(.trailing, 7)
                            .frame(width: 240, height: 36).background(fill)
                    }
                    let today = await pixels(
                        pill(AddressText(tab: tab).font(.body).foregroundStyle(ink.opacity(0.9))), contrast: contrast)
                    let picture = await pixels(
                        pill(AddressPicture(tab: tab, ink: ink.opacity(0.9), dissolves: true)), contrast: contrast)
                    let same = !today.isEmpty && today.count == picture.count && Set(today).count > 8
                    let most = same ? zip(today, picture).map { abs(Int($0) - Int($1)) }.max() ?? 255 : 255
                    close = close && most <= (UrlField.warnsNotSecure(tab) ? 40 : 3)
                    seen.append("\(most)")
                }
            }
        }
        record("address picture: on screen it matches SwiftUI's own words", close,
               "largest differences of 255: \(seen.joined(separator: " ")), scale \(scale)")
    }
}
#endif
