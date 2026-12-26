// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// films three extension jobs in the lab's own windows: Bitwarden fills a saved login, uBlock Origin Lite
    /// blocks a listed script, Dark Reader darkens a light page and back. frames and stills land in
    /// ARTEMIS_BENCH_DIR's `parityshots`; Bitwarden needs the local vault tools/parity-vault/vault.sh serves
    static func stageParityShots(manager: TabManager) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "parityshots")
        try? FileManager.default.removeItem(at: out)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let em = ExtensionManager.shared
        em.isMasterEnabled = true
        for _ in 0..<100 where !em.hasRehydrated { try? await Task.sleep(for: .milliseconds(100)) }
        _ = WebExtensionRuntime.controller(for: Profile.defaultID)
        guard let window = BrowserWindows.shared.window(of: manager) else { return record("parity shots: a window", false) }
        guard let server = LiveLoopback(reply: { path, _ in
            let body = Data((path.hasPrefix("/plain.js") ? "mark('plain')" : path.hasPrefix("/pogoadkit.js") ? "mark('listed')"
                : parityPage(path)).utf8)
            let type = path.contains(".js") ? "javascript" : "html"
            return Data("HTTP/1.1 200 OK\r\nContent-Type: text/\(type); charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
        }) else { return record("parity shots: a local page server", false) }
        defer { server.close() }
        let page = { (path: String) in URL(string: "http://127.0.0.1:\(server.port)\(path)")! }

        let (frame, collapsed) = (window.frame, manager.isSidebarCollapsed)
        let kept = Set(manager.allTabs.map(\.id))
        let tab = manager.newTab(url: nil, select: true)
        defer {
            for other in manager.allTabs where !kept.contains(other.id) { manager.close(other) }
            manager.isSidebarCollapsed = collapsed
            window.setFrame(frame, display: true)
            NSApp.appearance = nil
            UserDefaults.standard.removeObject(forKey: DevMode.enabledKey)
            DevMode.enabledChanged()
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        // the proof pages are on loopback, which would otherwise dress them as a developer's tabs
        UserDefaults.standard.set(false, forKey: DevMode.enabledKey)
        DevMode.enabledChanged()
        manager.isSidebarCollapsed = false
        manager.isCommandBarVisible = false
        let area = (window.screen ?? NSScreen.screens[0]).visibleFrame
        window.setFrame(NSRect(x: (area.midX - 600).rounded(), y: (area.midY - 380).rounded(), width: 1200, height: 760), display: true)
        let load = { (path: String) async in
            tab.load(page(path))
            await settle(.seconds(10)) { tab.url?.path() == path.split(separator: "?").first.map(String.init) && !tab.webView.isLoading }
            try? await Task.sleep(for: .milliseconds(400))
        }
        let film = Film(window: window, folder: out)
        let front = {
            becomeKey(window)
            manager.selectedTabID = tab.id
            window.makeFirstResponder(tab.webView)
        }
        /// the welcome tab an extension opens on install, which would sit in every later frame
        func closeWelcome() async {
            await settle(.seconds(8)) { manager.currentSpace.tabs.count > 1 }
            try? await Task.sleep(for: .seconds(1))
            manager.currentSpace.tabs.filter { $0.id != tab.id }.forEach { manager.close($0) }
            front()
        }
        /// the action popup of `ext`, opened as a click on its toolbar button would
        func popup(_ ext: InstalledExtension) async -> WKWebView? {
            front()
            em.action(for: ext)?.closePopup()
            em.performAction(for: ext)
            var view: WKWebView?
            await settle(.seconds(10)) {
                view = em.action(for: ext)?.loadedPopupWebView
                return view?.window?.isVisible == true
            }
            if view?.window?.isVisible != true {
                note("parity shots: no popover for \(ext.name): action \(em.action(for: ext) != nil), presents \(em.action(for: ext)?.presentsPopup == true), view \(view != nil), window \(view?.window != nil), pending \(em.pendingPopup != nil), shown \(em.shownPopups.contains(ext.id))")
            }
            return view?.window?.isVisible == true ? view : nil
        }
        /// through the popup's own `window.close()`, as a user's extension closes it
        func closePopup(_ ext: InstalledExtension) async {
            _ = try? await em.action(for: ext)?.loadedPopupWebView?.evaluateJavaScript("setTimeout(() => window.close(), 0); 0")
            await settle(.seconds(3)) { !em.shownPopups.contains(ext.id) }
            if em.shownPopups.contains(ext.id) { note("parity shots: \(ext.name)'s popup stayed open") }
        }
        /// `js` (a function body) in `view` until it returns true
        func until(_ view: WKWebView?, _ js: String, _ timeout: Duration = .seconds(20)) async -> Bool {
            var done = false
            await settle(timeout) {
                done = (try? await view?.callAsyncJavaScript(js, contentWorld: .page)) as? Bool == true
                return done
            }
            return done
        }
        await yieldScreen(emit)

        // 1. Bitwarden: its popup over a login page, then the saved login filled in
        let vault = "https://127.0.0.1:8222"
        if let leaf = await labVaultCertificate(URL(string: vault + "/alive")!) {
            do {
                let bitwarden = try await em.installFromStore(
                    pageURL: URL(string: "https://addons.mozilla.org/firefox/addon/bitwarden-password-manager/")!)
                em.setEnabled(bitwarden, true, in: Profile.defaultID)
                defer { em.remove(bitwarden) }
                await closeWelcome()
                let context = bitwarden.context(in: Profile.defaultID)
                await settle(.seconds(10)) { context.value(forKey: "_backgroundWebView") != nil }
                VaultTrust.install(on: context.value(forKey: "_backgroundWebView") as? WKWebView, leaf: leaf)
                let open = { () async -> WKWebView? in
                    let view = await popup(bitwarden)
                    VaultTrust.install(on: view, leaf: leaf)
                    return view
                }
                await load("/login")
                let signIn = await open()
                _ = try? await signIn?.evaluateJavaScript(
                    "window.errors = []; const log = console.error; console.error = (...a) => { try { errors.push(a.map(String).join(' ')) } catch {} log(...a) }; 0")
                let signedIn = await until(signIn, bitwardenSignIn, .seconds(90))
                let stuck = signedIn ? "" : (try? await signIn?.evaluateJavaScript(
                    "location.hash + ' ' + JSON.stringify(window.errors || []) + ' ' + document.body.innerText.slice(0, 200)") as? String) ?? "no popup"
                await closePopup(bitwarden)
                record("parity shots: Bitwarden signs in to the lab vault", signedIn,
                    "\(bitwarden.version ?? "") \(stuck.replacingOccurrences(of: "\n", with: " / "))")
                await load("/login")
                film.start("bitwarden", "Bitwarden \(bitwarden.version ?? ""): a saved login, filled from its popup")
                try? await Task.sleep(for: .seconds(1.5))
                let shown = await open()
                let listed = await until(shown, "return [...document.querySelectorAll('button')].some(b => b.innerText.trim() == 'Fill')")
                try? await Task.sleep(for: .seconds(2))
                film.still("bitwarden-popup")
                let clicked = (try? await shown?.callAsyncJavaScript(bitwardenFill, contentWorld: .page)) as? Bool == true
                let filled = await until(tab.webView, """
                    return document.querySelector('#user').value == 'lab-user' && document.querySelector('#pass').value == 'lab-password-42'
                    """, .seconds(10))
                var closed = false
                await settle(.seconds(5)) {
                    closed = !em.shownPopups.contains(bitwarden.id)
                    return closed
                }
                try? await Task.sleep(for: .seconds(1.5))
                film.still("bitwarden-filled")
                await film.stop()
                if !closed { await closePopup(bitwarden) }
                record("parity shots: Bitwarden's popup lists the saved login and fills it into the page", listed && clicked && filled,
                    "listed \(listed), clicked \(clicked), filled \(filled)")
                record("parity shots: Bitwarden's popup closes itself after filling", closed)
            } catch { record("parity shots: Bitwarden installs from AMO", false, error.localizedDescription) }
        } else {
            note("parity shots: Bitwarden skipped, no lab vault at \(vault) (tools/parity-vault/vault.sh up)")
        }

        // 2. uBlock Origin Lite: a listed script stops loading, the plain one beside it runs; then its popup
        let native = ContentBlocker.shared
        let wasEnabled = native.isEnabled, wereOn = ContentBlocker.catalog.filter(native.isOn)
        native.isEnabled = false
        for list in wereOn { native.setList(list, enabled: false) }
        try? await Task.sleep(for: .milliseconds(100))
        await native.waitForIdle()
        let marks = { () async -> String in (try? await tab.webView.evaluateJavaScript("document.body.dataset.ran || ''") as? String) ?? "" }
        do {
            defer {
                native.isEnabled = wasEnabled
                for list in wereOn { native.setList(list, enabled: true) }
            }
            await load("/ads?run=0")
            film.start("ublock", "No ad blocker: both scripts run")
            try? await Task.sleep(for: .seconds(2.5))
            await film.stop()
            let open = await marks()
            let key = "blockerProfilesV1", previous = UserDefaults.standard.object(forKey: key)
            defer { UserDefaults.standard.set(previous, forKey: key) }
            UserDefaults.standard.removeObject(forKey: key)
            await em.preinstallBlocker()
            await closeWelcome()
            if let blocker = em.installed.first(where: { $0.id == ExtensionManager.blockerID }) {
                defer { em.remove(blocker) }
                var seen = open
                for n in 1...120 {
                    await load("/ads?run=\(n)")
                    seen = await marks()
                    if seen == "plain" { break }
                    try? await Task.sleep(for: .seconds(1))
                }
                film.start("ublock", "uBlock Origin Lite \(blocker.version ?? ""): the listed script is blocked")
                try? await Task.sleep(for: .seconds(2))
                let shown = await popup(blocker)
                try? await Task.sleep(for: .seconds(3))
                film.still("ublock-popup")
                await film.stop()
                await closePopup(blocker)
                record("parity shots: uBlock Origin Lite blocks the listed script, the plain one runs, and its popup opens",
                    open == "plain listed" && seen == "plain" && shown != nil && !native.isActive, "\(open) then \(seen)")
            } else { record("parity shots: uBlock Origin Lite installs from the store", false) }
        }

        // 3. Dark Reader: a light page it has darkened, then off and on again from its popup's switch
        let darkness = { () async -> Bool in
            (try? await tab.webView.evaluateJavaScript(
                "getComputedStyle(document.body).backgroundColor.match(/[\\d.]+/g).slice(0, 3).reduce((a, b) => a + +b, 0) < 150") as? Bool) == true
        }
        do {
            let reader = try await em.installFromStore(
                pageURL: URL(string: "https://chromewebstore.google.com/detail/eimadpbcbfnmbkopoojfekhnkhdbieeh")!)
            defer { em.remove(reader) }
            em.setEnabled(reader, true, in: Profile.defaultID)
            await closeWelcome()
            var dark = false
            await settle(.seconds(30)) {
                await load("/article")
                dark = await darkness()
                return dark
            }
            film.start("darkreader", "Dark Reader \(reader.version ?? ""): off and on from its popup")
            try? await Task.sleep(for: .seconds(1.5))
            let shown = await popup(reader)
            try? await Task.sleep(for: .seconds(1.5))
            _ = try? await shown?.callAsyncJavaScript(darkReaderSwitch(false), contentWorld: .page)
            var off = false
            await settle(.seconds(10)) {
                off = !(await darkness())
                return off
            }
            try? await Task.sleep(for: .seconds(1.5))
            film.still("darkreader-off")
            _ = try? await shown?.callAsyncJavaScript(darkReaderSwitch(true), contentWorld: .page)
            var on = false
            await settle(.seconds(10)) {
                on = await darkness()
                return on
            }
            try? await Task.sleep(for: .seconds(1.5))
            film.still("darkreader-on")
            await film.stop()
            await closePopup(reader)
            record("parity shots: Dark Reader darkens a light page, and its popup turns it off and on",
                dark && shown != nil && off && on, "dark \(dark), popup \(shown != nil), off \(off), on \(on)")
        } catch { record("parity shots: Dark Reader installs from the store", false, error.localizedDescription) }
        record("parity shots: every frame written", film.failures == 0, "\(film.count) frames, \(film.failures) failed")
    }

    /// the certificate the lab vault presents on loopback, nil when it isn't serving
    static func labVaultCertificate(_ url: URL) async -> SecCertificate? {
        final class Catch: NSObject, URLSessionDelegate {
            var leaf: SecCertificate?
            func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
                -> (URLSession.AuthChallengeDisposition, URLCredential?) {
                guard let trust = challenge.protectionSpace.serverTrust, challenge.protectionSpace.host == "127.0.0.1"
                else { return (.performDefaultHandling, nil) }
                leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
                return (.useCredential, URLCredential(trust: trust))
            }
        }
        let caught = Catch()
        let session = URLSession(configuration: .ephemeral, delegate: caught, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let (_, response) = try? await session.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return caught.leaf
    }

    /// past Bitwarden's first screens to its vault, signed in to the lab vault; true once the saved login shows
    static let bitwardenSignIn = """
        const wait = ms => new Promise(r => setTimeout(r, ms));
        const button = re => [...document.querySelectorAll('button')].find(b => re.test(b.innerText.trim()));
        const type = (el, v) => { el.focus(); el.value = v; el.dispatchEvent(new Event('input', { bubbles: true })); };
        const field = name => document.querySelector(`input[formcontrolname=${name}]`);
        for (let i = 0; i < 120; i++) {
          await wait(500);
          if (/Proof page/.test(document.body.innerText)) return true;
          if (button(/^skip$/i)) { button(/^skip$/i).click(); continue; }
          if (field('baseUrl')) { type(field('baseUrl'), 'https://127.0.0.1:8222'); await wait(200); button(/^save$/i)?.click(); continue; }
          if (button(/^bitwarden\\.(com|eu)$/)) { button(/^bitwarden\\.(com|eu)$/).click(); await wait(400); button(/^self-hosted$/)?.click(); continue; }
          if (field('masterPassword')?.offsetParent && !field('masterPassword').value) {
            type(field('masterPassword'), 'parity-lab-vault-1'); await wait(200); button(/^log in( with master password)?$/i)?.click(); continue; }
          if (field('email')?.offsetParent && !field('email').value) { type(field('email'), 'lab@parity.example'); await wait(200); button(/^continue$/i)?.click(); continue; }
          if (!field('email') && button(/^log in$/i)) { button(/^log in$/i).click(); continue; }
        }
        return false
        """

    /// the Fill button Bitwarden shows beside a login saved for the current page
    private static let bitwardenFill = """
        const fill = [...document.querySelectorAll('button')].find(b => b.innerText.trim() == 'Fill');
        fill?.click();
        return !!fill
        """

    /// one half of Dark Reader's main On/Off switch
    private static func darkReaderSwitch(_ on: Bool) -> String {
        "document.querySelector('.header__app-toggle .toggle__\(on ? "on" : "off")')?.click()"
    }

    /// the proof pages: a login form, a page loading a plain and a listed script, and a light article
    nonisolated static func parityPage(_ path: String) -> String {
        let style = """
            <meta charset="utf-8"><meta name="viewport" content="width=device-width">
            <style>body{font:17px/1.5 -apple-system,sans-serif;background:#fff;color:#1d1d1f;margin:0;padding:56px 72px}
            h1{font-size:30px;margin:0 0 20px}label{display:block;margin:16px 0 6px;color:#555}
            input{font:inherit;padding:9px 12px;border:1px solid #c9c9cf;border-radius:8px;width:320px}
            button{font:inherit;margin-top:22px;padding:9px 22px;border:0;border-radius:8px;background:#2a62d9;color:#fff}
            .row{display:flex;gap:16px;padding:14px 0;border-bottom:1px solid #e5e5ea;max-width:620px}.row b{width:160px}
            .ran{color:#1a7f37}.blocked{color:#c62828}</style>
            """
        if path.hasPrefix("/login") {
            return style + """
                <title>Sign in</title><h1>Sign in to the proof page</h1><form onsubmit="return false">
                <label for="user">Username</label><input id="user" name="username" autocomplete="username">
                <label for="pass">Password</label><input id="pass" name="password" type="password" autocomplete="current-password">
                <br><button>Sign in</button></form>
                """
        }
        if path.hasPrefix("/ads") {
            let run = path.split(separator: "=").last.map(String.init) ?? ""
            return style + """
                <title>Ad blocking proof</title><h1>Two scripts on one page</h1>
                <p>pogoadkit.js is on uBlock Origin Lite's default lists. plain.js is on none.</p>
                <div class="row"><b>plain.js</b><span id="plain" class="blocked">did not run</span></div>
                <div class="row"><b>pogoadkit.js</b><span id="listed" class="blocked">did not run</span></div>
                <script>function mark(id) { const e = document.getElementById(id); e.textContent = 'ran'; e.className = 'ran';
                  document.body.dataset.ran = ['plain', 'listed'].filter(n => document.getElementById(n).className == 'ran').join(' ') }</script>
                <script src="/plain.js?run=\(run)"></script><script src="/pogoadkit.js?run=\(run)"></script>
                """
        }
        return style + """
            <title>A light page</title><h1>A light page</h1>
            <p>This page sets a white background and dark text. Dark Reader recolours it without the page's help.</p>
            <p>Winter storms reached the coast overnight. Forecasters expect strong winds through the weekend,
            with rail services running a reduced timetable and ferries held in port.</p>
            <p>Councils have opened warm spaces in libraries and community centres.</p>
            """
    }
}

/// stands in as an extension web view's navigation delegate, forwarding all to the one it replaces, to accept
/// the lab vault's self-signed certificate on 127.0.0.1. Bitwarden talks only to https servers
final class VaultTrust: NSObject, WKNavigationDelegate {
    private let inner: NSObject?
    private let leaf: SecCertificate
    private static var kept: [VaultTrust] = []

    private init(_ inner: NSObject?, leaf: SecCertificate) {
        self.inner = inner
        self.leaf = leaf
    }

    static func install(on view: WKWebView?, leaf: SecCertificate) {
        guard let view, !(view.navigationDelegate is VaultTrust) else { return }
        let trust = VaultTrust(view.navigationDelegate as? NSObject, leaf: leaf)
        kept.append(trust)
        view.navigationDelegate = trust
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || inner?.responds(to: aSelector) == true
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? { inner }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.host == "127.0.0.1", let trust = space.serverTrust,
            let presented = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first, CFEqual(presented, leaf) {
            return completionHandler(.useCredential, URLCredential(trust: trust))
        }
        guard let inner = inner as? WKNavigationDelegate, inner.responds(to: #selector(WKNavigationDelegate.webView(_:didReceive:completionHandler:)))
        else { return completionHandler(.performDefaultHandling, nil) }
        inner.webView?(webView, didReceive: challenge, completionHandler: completionHandler)
    }
}

/// frames of one window, with any popover over it, four a second, each with a caption strip below
@MainActor
private final class Film {
    let window: NSWindow
    let folder: URL
    private(set) var count = 0
    private(set) var failures = 0
    private var job: Task<Void, Never>?
    private var caption = ""
    private var name = ""
    private var latest: CGImage?
    private let writes = DispatchGroup()

    init(window: NSWindow, folder: URL) {
        self.window = window
        self.folder = folder
    }

    func start(_ name: String, _ caption: String) {
        (self.name, self.caption) = (name, caption)
        try? FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
        job = Task { @MainActor in
            while !Task.isCancelled {
                grab()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func stop() async {
        job?.cancel()
        job = nil
        grab()
        await withCheckedContinuation { done in writes.notify(queue: .main) { done.resume() } }
    }

    func still(_ name: String) {
        grab()
        latest.map { write($0, to: folder.appending(path: "\(name).png")) }
    }

    private func grab() {
        typealias CreateFromArray = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let create = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImageFromArray").map({ unsafeBitCast($0, to: CreateFromArray.self) })
        else { return failures += 1 }
        // front to back: popovers over the browser window
        let popovers = NSApp.windows.filter { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
        var ids = (popovers + [window]).map { UnsafeRawPointer(bitPattern: $0.windowNumber) }
        let top = (NSScreen.screens.first?.frame.maxY ?? 0) - window.frame.maxY
        let bounds = CGRect(x: window.frame.minX, y: top, width: window.frame.width, height: window.frame.height)
        guard let shot = CFArrayCreate(nil, &ids, ids.count, nil).flatMap({ create(bounds, $0, 1 << 3)?.takeRetainedValue() }),
            let captioned = Film.caption(shot, caption)
        else { return failures += 1 }
        latest = captioned
        count += 1
        write(captioned, to: folder.appending(path: name).appending(path: String(format: "%05d.png", count)))
    }

    private func write(_ image: CGImage, to url: URL) {
        writes.enter()
        DispatchQueue.global(qos: .userInitiated).async { [writes] in
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            if (try? png?.write(to: url)) == nil { DispatchQueue.main.async { self.failures += 1 } }
            writes.leave()
        }
    }

    /// `image` over a dark strip holding `text`, in pixels of the image's own scale
    private static func caption(_ image: CGImage, _ text: String) -> CGImage? {
        let scale = CGFloat(image.width) / 1200, strip = (56 * scale).rounded()
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: image.width, pixelsHigh: image.height + Int(strip), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let rep, let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(white: 0.1, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh).fill()
        context.cgContext.draw(image, in: CGRect(x: 0, y: strip, width: CGFloat(image.width), height: CGFloat(image.height)))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22 * scale, weight: .medium), .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: 24 * scale, y: (strip - size.height) / 2), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}
#endif
