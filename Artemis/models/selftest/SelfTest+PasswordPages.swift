// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    static func testPasswordPages(manager: TabManager) async {
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        func read(_ js: String, world: WKContentWorld = .page) async -> String {
            let value = try? await tab.webView.callAsyncJavaScript(js, contentWorld: world)
            if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return String(number.boolValue) }
            return value.map { "\($0)" } ?? "nil"
        }
        let recorder = """
            <script>window.seen = [];
            for (const t of ["input", "change"]) document.addEventListener(t, e =>
              seen.push(t + ":" + e.target.id + "=" + e.target.value + (e.inputType ? "/" + e.inputType : "")), true);
            </script>
            """
        await load(tab, html: """
            <html><body><form>
            <input id=decoy type=password style="opacity:0">
            <input id=u name=user autocomplete=username><input id=p type=password>
            <button>Sign in</button></form>\(recorder)</body></html>
            """)
        await settle { tab.loginTarget != nil }
        record("passwords: a login form is reported from the page", tab.loginTarget?.frame?.isMainFrame == true)
        guard let target = PasswordAutofill.shared.target(in: tab) else { return }
        let other = PasswordStore.shared.save(
            origin: "https://other.selftest.example", username: "selftest-other", password: "nope", in: Profile.defaultID)
        let crossed = await PasswordAutofill.shared.fill(other, into: target, in: tab)
        PasswordStore.shared.delete(other)
        let untouched = await read("return seen.length")
        record("passwords: a login saved for another origin is never filled", !crossed && untouched == "0")
        let filled = await PasswordAutofill.shared.fill(username: "fin", password: "hunter2", into: target, in: tab)
        let seen = await read("return seen.join(' ')")
        record(
            "passwords: filling reaches input and change listeners, skipping hidden fields",
            filled && seen.contains("input:u=fin/insertReplacementText") && seen.contains("input:p=hunter2/insertReplacementText")
                && seen.contains("change:p=hunter2") && !seen.contains("decoy"),
            seen)
        record("passwords: the page world can't see the fill hook", await read("return typeof __artemisPasswords") == "undefined")
        let foreign = await read(
            "__artemisPasswords.expectFill('m', origin); return __artemisPasswords.fill('m', Date.now() + 9e3, 'https://evil.example', 'a', 'b', false, 0)", world: PasswordPage.world)
        record("passwords: a frame on another origin is never filled", foreign == "false", foreign)

        for (label, page) in [
            ("inserted", """
                <p>loading</p><script>setTimeout(() => document.body.insertAdjacentHTML("beforeend",
                  '<form><input autocomplete=username><input type=password></form>'), 400);</script>
                """),
            ("shown", """
                <div id=sheet style="display:none"><form><input autocomplete=username><input type=password></form></div>
                <script>setTimeout(() => sheet.style.display = "block", 400);</script>
                """),
            ("retyped", """
                <form><input autocomplete=username><input id=pw></form>
                <script>setTimeout(() => pw.type = "password", 400);</script>
                """),
        ] {
            await load(tab, html: "<html><body>\(page)</body></html>")
            let early = tab.loginTarget == nil
            await settle { tab.loginTarget != nil }
            record("passwords: a login form \(label) after load is reported", early && tab.loginTarget != nil)
        }

        await load(tab, html: """
            <html><body><form id=step><input autocomplete=username><button>Next</button></form>\(recorder)</body></html>
            """)
        try? await Task.sleep(for: .milliseconds(600))
        let usernameOnly = tab.loginTarget == nil
        let swapped = ContinuousClock.now
        _ = await read("""
            step.outerHTML = '<form id=step><input id=pass type=password autocomplete=current-password><button>Sign in</button></form>'
            """)
        await settle { tab.loginTarget != nil }
        let reportedAfter = ContinuousClock.now - swapped
        _ = await read("step.outerHTML = '<form id=step><input id=again type=password autocomplete=current-password></form>'")
        var refilled = false
        if let target = PasswordAutofill.shared.target(in: tab) {
            refilled = await PasswordAutofill.shared.fill(username: "fin", password: "hunter2", into: target, in: tab)
        }
        let value = await read("return document.querySelector('input[type=password]').id + '=' + document.querySelector('input[type=password]').value")
        record(
            "passwords: a password step that replaces the username step is reported within 700 ms",
            usernameOnly && tab.loginTarget != nil && reportedAfter <= .milliseconds(700), "\(reportedAfter)")
        record("passwords: a login form re-rendered after it was reported still fills", refilled && value == "again=hunter2", value)

        await load(tab, html: """
            <html><body><form><input id=u2 autocomplete=username>
            <input id=tiny type=password style="width:4px;height:4px;padding:0;border:0"></form>
            <iframe srcdoc="<form><input type=password></form>"></iframe>\(recorder)</body></html>
            """)
        await settle { tab.loginTarget != nil }
        try? await Task.sleep(for: .milliseconds(800))
        record(
            "passwords: a subframe's form never displaces the main frame's",
            tab.loginTarget?.frame?.isMainFrame == true)
        if let target = PasswordAutofill.shared.target(in: tab) {
            let tiny = await PasswordAutofill.shared.fill(username: "fin", password: "x", into: target, in: tab)
            let quiet = await read("return seen.length")
            record("passwords: a field too small to see is never filled", !tiny && quiet == "0")
        }

        await load(tab, html: """
            <html><body><p>host</p>
            <iframe srcdoc="<form onsubmit='return false'><input id=e type=email><input id=p type=password><button>Go</button></form>"></iframe>
            </body></html>
            """)
        await settle { tab.loginTarget != nil }
        let loginFrame = tab.loginTarget?.frame
        record("passwords: a login form only inside an iframe is reported from that frame", loginFrame?.isMainFrame == false)
        if let loginFrame {
            _ = try? await tab.webView.callAsyncJavaScript(
                "e.value = 'fin@example.com'; p.value = 'hunter2'; document.forms[0].requestSubmit()", in: loginFrame, contentWorld: .page)
        }
        await settle { tab.loginCandidate != nil }
        record(
            "passwords: a login submitted inside an iframe is staged for saving",
            tab.loginCandidate?.username == "fin@example.com" && tab.loginCandidate?.password == "hunter2",
            tab.loginCandidate?.username ?? "nil")
        tab.loginCandidate = nil

        // a login frame fills only where every iframe between it and the top shows, nested cross-origin or not
        let loginPage = "<html><body><form><input autocomplete=username><input type=password></form></body></html>"
        if let login = serveLoopback(loginPage) {
            let loginURL = "http://127.0.0.1:\(login.port)/login"
            let servers = [
                serveLoopback(#"<html><body style="margin:0"><iframe src="\#(loginURL)" width=300 height=160></iframe></body></html>"#),
                serveLoopback("", status: "302 Found\r\nLocation: \(loginURL)"),
                serveLoopback(#"""
                    <html><body style="margin:0"><iframe src="\#(loginURL)" width=300 height=160 style="opacity:0"></iframe>
                    <script>addEventListener("message", e => /^artemis-pw-frame:/.test(e.data) && parent.postMessage(e.data, "*"))</script>
                    </body></html>
                    """#),
            ]
            defer {
                for server in servers.compactMap({ $0 }) + [login] {
                    shutdown(server.socket, SHUT_RDWR)
                    close(server.socket)
                }
            }
            let middle = servers[0].map { "http://127.0.0.1:\($0.port)/" } ?? "about:blank"
            let bounce = servers[1].map { "http://127.0.0.1:\($0.port)/go" } ?? "about:blank"
            func fills(_ body: String, at base: String = "http://127.0.0.1:1/", spoof: Bool = false) async -> Bool {
                await load(tab, html: "<html><body>\(body)</body></html>", at: base)
                var found: WKFrameInfo?
                await settle(.seconds(5)) {
                    for frame in await PageTranslation.allFrames(in: tab.webView) ?? []
                    where !frame.isMainFrame && frame.securityOrigin.port == Int(login.port) {
                        let ready = try? await tab.webView.callAsyncJavaScript(
                            "return !!document.querySelector('input[type=password]')", in: frame, contentWorld: PasswordPage.world)
                        if ready as? Bool == true { found = frame }
                    }
                    return found != nil
                }
                guard let found else { return false }
                // the page floods junk nonces, then re-posts each real one from a frame it shows
                if spoof {
                    _ = await read("""
                        const shown = document.getElementById("shown").contentWindow;
                        for (let i = 0; i < 80; i++) shown.eval("parent.postMessage('artemis-pw-frame:' + crypto.randomUUID(), '*')");
                        addEventListener("message", e => {
                          if (String(e.data).startsWith("artemis-pw-frame:")) shown.eval("parent.postMessage(" + JSON.stringify(e.data) + ", '*')");
                        });
                        return 1
                        """)
                }
                let origin = "http://127.0.0.1:\(login.port)"
                return await PasswordAutofill.shared.fill(
                    username: "fin", password: "hunter2", into: LoginTarget(frame: found, origin: origin, focused: false), in: tab)
            }
            let shownFrame = await fills(#"<iframe src="\#(loginURL)" width=300 height=160></iframe>"#)
            let nested = await fills(#"<iframe src="\#(middle)" width=320 height=180></iframe>"#)
            record("passwords: a shown login frame fills, nested in a cross-origin frame or not", shownFrame && nested,
                "direct \(shownFrame), nested \(nested)")
            let elsewhere = await fills(#"<iframe src="\#(loginURL)" width=300 height=160></iframe>"#, at: "http://localhost:1/")
            record("passwords: a shown login frame fills inside a page of another site too", elsewhere)
            var hidden: [String: Bool] = [:]
            for (label, body) in [
                ("transparent", #"<iframe src="\#(loginURL)" width=300 height=160 style="opacity:0"></iframe>"#),
                ("zero", #"<iframe src="\#(loginURL)" width=0 height=0 style="border:0"></iframe>"#),
                ("redirected", #"<iframe src="\#(bounce)" width=300 height=160 style="opacity:0"></iframe>"#),
                ("clipped", #"<div style="width:300px;height:2px;overflow:hidden"><iframe src="\#(loginURL)" width=300 height=160></iframe></div>"#),
                ("nested", #"<div style="opacity:0.01"><iframe src="\#(middle)" width=320 height=180></iframe></div>"#),
            ] {
                hidden[label] = await fills(body)
            }
            record("passwords: a login frame hidden by any frame above it is never filled", !hidden.values.contains(true),
                "\(hidden.sorted { $0.key < $1.key })")
            let spoofed = await fills(#"""
                <iframe src="\#(loginURL)" width=300 height=160 style="opacity:0"></iframe>
                <iframe id=shown srcdoc="<p>shown</p>" width=300 height=160></iframe>
                """#, spoof: true)
            record("passwords: a page that sees the frame nonce can't vouch for a hidden frame with a shown one", !spoofed)
            let relay = servers[2].map { "http://127.0.0.1:\($0.port)/" } ?? "about:blank"
            let relayed = await fills(#"<iframe src="\#(relay)" width=320 height=180></iframe>"#)
            record("passwords: a shown frame's own script can't pass on the nonce of a hidden login frame inside it", !relayed)

            let origin = "http://127.0.0.1:\(login.port)"
            let kept = PasswordStore.shared.save(origin: origin, username: "selftest-redirect", password: "r3d", in: tab.loginProfile)
            defer { PasswordStore.shared.delete(kept) }
            func offered() -> Bool { tab.topOrigin == origin && PasswordAutofill.shared.logins(in: tab).contains { $0.id == kept.id } }
            tab.webView.load(URLRequest(url: URL(string: bounce)!))
            await settle(.seconds(5)) { tab.committedURL?.port == Int(login.port) }
            let atCommit = offered()
            await settle { tab.loginTarget?.frame?.isMainFrame == true }
            record(
                "passwords: a sign-in page reached through a redirect is offered its saved login from its commit on",
                atCommit && offered(), "at commit \(atCommit), top \(tab.topOrigin ?? "nil")")
            _ = await read("history.pushState({}, '', '/account/sign-in'); return 1")
            await settle { tab.committedURL?.path == "/account/sign-in" }
            record(
                "passwords: an in-page address change keeps the offer",
                tab.committedURL?.path == "/account/sign-in" && offered(), tab.committedURL?.absoluteString ?? "nil")
        } else {
            record("passwords: the login-frame server starts", false)
        }

        await load(tab, html: """
            <html><body><form><input id=e type=email>
            <input id=n1 type=password autocomplete=new-password><input id=n2 type=password autocomplete=new-password>
            </form>\(recorder)</body></html>
            """)
        await settle { tab.loginTarget != nil }
        let generated = PasswordPage.strongPassword()
        var made = false
        if let target = PasswordAutofill.shared.target(in: tab) {
            made = await PasswordAutofill.shared.fill(
                username: "", password: generated, generated: true, into: target, in: tab)
        }
        let values = await read("return [n1.value, n2.value, e.value].join(',')")
        record(
            "passwords: a strong password fills every new-password field",
            made && values == "\(generated),\(generated),", values)

        let suggesting = UserDefaults.standard.object(forKey: PasswordStore.fillFromSuggestionsKey)
        UserDefaults.standard.set(true, forKey: PasswordStore.fillFromSuggestionsKey)
        defer { UserDefaults.standard.set(suggesting, forKey: PasswordStore.fillFromSuggestionsKey) }
        func keys() -> [NSButton] { LoginKeys.on(tab.webView)?.subviews.compactMap { $0 as? NSButton } ?? [] }
        let keyed = """
            <html><body><form><input id=ku autocomplete=username>
            <input id=kp type=password style="width:240px"><button>Sign in</button></form><script>
            window.changes = 0;
            new MutationObserver(m => changes += m.length)
              .observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
            </script></body></html>
            """
        let site = "https://selftest.example"
        if PasswordStore.shared.matches(for: site, in: tab.loginProfile).isEmpty {
            await load(tab, html: keyed)
            await settle(.seconds(1.5)) { !keys().isEmpty }
            record("passwords: a login form with nothing saved for it gets no key", keys().isEmpty)
        } else {
            note("passwords: \(site) already has saved logins, skipping the no-key check")
        }
        let saved = PasswordStore.shared.save(origin: site, username: "selftest-key", password: "k3y", in: tab.loginProfile)
        // a fill asks the owner; on a real install that sheet would wait for someone at the Mac
        let (check, unlockedAt) = (OwnerUnlock.check, OwnerUnlock.unlockedAt)
        OwnerUnlock.check = { _ in true }
        defer {
            PasswordStore.shared.delete(saved)
            (OwnerUnlock.check, OwnerUnlock.unlockedAt) = (check, unlockedAt)
        }
        await load(tab, html: keyed)
        await settle { keys().count == 2 }
        // a hidden page measures no fields, so it shows no keys
        let visibility = await read("return document.visibilityState")
        if keys().isEmpty, visibility != "visible" {
            note("passwords: skipped the key checks — the page was \(visibility)")
        } else {
            let box = await read("const b = kp.getBoundingClientRect(); return [b.left, b.top, b.right, b.bottom].join(',')")
                .split(separator: ",").compactMap { Double($0) }
            let scale = tab.webView.pageZoom * tab.webView.magnification
            let key =
                box.count == 4
                ? keys().first {
                    $0.frame.midX > box[0] * scale && $0.frame.midX < box[2] * scale
                        && $0.frame.midY > box[1] * scale && $0.frame.midY < box[3] * scale
                } : nil
            record(
                "passwords: a saved login puts a key inside the password field's right edge",
                key.map { $0.frame.midX < box[2] * scale && $0.frame.midX > (box[2] - 40) * scale } == true,
                "\(key?.frame ?? .null) in \(box)")
            key?.performClick(nil)
            var list: LoginSuggestions?
            await settle {
                list = tab.webView.window?.childWindows?.lazy
                    .compactMap { ($0.contentView as? NSHostingView<LoginSuggestions>)?.rootView }.first
                return list != nil
            }
            list?.pick(saved)
            var signedIn = ""
            await settle {
                signedIn = await read("return [ku.value, kp.value].join(',')")
                return signedIn == "selftest-key,k3y"
            }
            record(
                "passwords: a key opens the suggestion list, and a pick fills its form",
                list != nil && signedIn == "selftest-key,k3y", signedIn)
        }
        let changes = await read("return changes")
        record("passwords: keys, their list and its fill leave the page's DOM untouched", changes == "0", changes)
        await load(tab, html: "<html><body>signed in</body></html>")
        record("passwords: keys are gone after navigation", keys().isEmpty)

        let recipe = PasswordRecipe(name: "Selftest Recipe", root: "selftest-root-", profileID: PasswordStore.stored(tab.loginProfile))
        PasswordStore.shared.save(recipe)
        await load(tab, html: """
            <html><body><form><input id=np type=password autocomplete=new-password pattern="[a-z-]+" style="width:240px">
            </form></body></html>
            """)
        await settle { !keys().isEmpty }
        if keys().isEmpty {
            note("passwords: skipped the recipe pattern check, the new-password field got no key")
        } else {
            keys().first?.performClick(nil)
            var offered: LoginSuggestions?
            await settle {
                offered = tab.webView.window?.childWindows?.lazy
                    .compactMap { ($0.contentView as? NSHostingView<LoginSuggestions>)?.rootView }.first
                return offered != nil
            }
            let listed = await read("return typeof globalThis.__artemisPatterns", world: PasswordPage.world)
            var asked = 0
            OwnerUnlock.unlockedAt = nil
            OwnerUnlock.check = { _ in asked += 1; return false }
            offered?.rows.first { $0.title == recipe.name }?.action()
            await settle { asked > 0 }
            try? await Task.sleep(for: .milliseconds(300))
            let refused = await read("return np.value")
            record(
                "passwords: a recipe's password fills only after the owner check a saved login takes",
                asked == 1 && refused.isEmpty, "asked \(asked), field \(refused.isEmpty ? "empty" : "filled")")
            OwnerUnlock.check = { _ in true }
            offered?.rows.first { $0.title == recipe.name }?.action()
            var picked = ""
            await settle {
                picked = await read("return np.value")
                return !picked.isEmpty
            }
            let filled = await read("return typeof globalThis.__artemisPatterns", world: PasswordPage.world)
            record(
                "passwords: the page's pattern never tests a recipe's password, before or after the pick",
                offered != nil && listed == "undefined" && filled == "undefined"
                    && picked == recipe.password(for: "selftest.example"),
                "\(listed) \(filled) \(picked)")
        }
        func offered(at base: String) async -> LoginSuggestions? {
            await load(tab, html: #"<html><body><form><input type=password autocomplete=new-password style="width:240px"></form></body></html>"#, at: base)
            await settle { !keys().isEmpty }
            keys().first?.performClick(nil)
            var list: LoginSuggestions?
            await settle {
                list = tab.webView.window?.childWindows?.lazy
                    .compactMap { ($0.contentView as? NSHostingView<LoginSuggestions>)?.rootView }.first
                return list != nil
            }
            return list
        }
        let plain = await offered(at: "http://recipe.selftest.example/")
        record(
            "passwords: an http page's new-password list offers no recipe",
            plain != nil && !(plain?.rows.contains { $0.title == recipe.name } ?? true),
            plain?.rows.map(\.title).joined(separator: ", ") ?? "no list")
        let bank = PasswordStore.shared.save(
            origin: "https://selftestbank.test", username: "selftest-lookalike", password: "x", in: tab.loginProfile)
        let fake = await offered(at: "https://selftest-bank.example/")
        PasswordStore.shared.delete(bank)
        record(
            "passwords: a lookalike of a saved site is named and offered no recipe",
            fake?.lookalike == "selftestbank.test" && fake?.rows.contains { $0.title == recipe.name } == false,
            fake.map { "\($0.lookalike ?? "nil"): \($0.rows.map(\.title))" } ?? "no list")
        PasswordStore.shared.delete(recipe)

        await load(tab, html: """
            <html><body><script>
            PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable().then(v => window.__uvpa = String(v));
            navigator.credentials.create({ publicKey: { challenge: new Uint8Array(32), rp: { name: "x" },
              user: { id: new Uint8Array(8), name: "fin", displayName: "Fin" }, pubKeyCredParams: [{ type: "public-key", alg: -7 }] } })
              .then(() => window.__unasked = "created", e => window.__unasked = e.name);
            </script></body></html>
            """)
        var uvpa = "nil", unasked = "nil"
        await settle(.seconds(10)) {
            uvpa = await read("return window.__uvpa ?? 'nil'")
            unasked = await read("return window.__unasked ?? 'nil'")
            return uvpa != "nil" && unasked != "nil"
        }
        record("passkeys: the page sees a platform authenticator", uvpa == "true", uvpa)
        record("passkeys: a ceremony without a click Artemis saw is refused", unasked == "NotAllowedError", unasked)

        let origin = "https://selftest.example"
        let waiting = SavedPasskey(
            id: "selftest-conditional", rpID: "selftest.example", userHandle: Data("selftest".utf8).base64URL,
            userName: "selftest", displayName: "", created: Date(), enclave: false,
            profileID: PasswordStore.stored(tab.loginProfile))
        _ = PasswordStore.shared.add(waiting, key: P256.Signing.PrivateKey().rawRepresentation)
        await load(tab, html: """
            <html><body><script>
            PublicKeyCredential.isConditionalMediationAvailable().then(v => window.__cma = String(v));
            (PublicKeyCredential.getClientCapabilities?.() ?? Promise.resolve({}))
              .then(c => window.__caps = c.conditionalGet + "|" + c.passkeyPlatformAuthenticator);
            window.__abort = new AbortController();
            navigator.credentials.get({ mediation: "conditional", signal: __abort.signal,
              publicKey: { challenge: new Uint8Array(32) } }).then(() => window.__waited = "resolved", e => window.__waited = e.name);
            </script></body></html>
            """)
        var offered: [String] = []
        await settle(.seconds(5)) {
            offered = PasskeyBridge.shared.offered(to: origin, in: tab).map(\.id)
            return !offered.isEmpty
        }
        let claims = await read("return window.__cma + ' ' + window.__caps")
        record("passkeys: the page is told its fields can offer passkeys", claims == "true true|true", claims)
        record("passkeys: a waiting conditional request offers the site's passkey", offered == [waiting.id], "\(offered)")
        var waited = "nil"
        _ = await read("__abort.abort(); return 1")
        await settle(.seconds(5)) {
            waited = await read("return window.__waited ?? 'nil'")
            return waited != "nil" && PasskeyBridge.shared.offered(to: origin, in: tab).isEmpty
        }
        record(
            "passkeys: a page that gives its conditional request up is offered nothing",
            waited == "AbortError" && PasskeyBridge.shared.offered(to: origin, in: tab).isEmpty, waited)

        _ = await read("""
            navigator.credentials.get({ mediation: "conditional", publicKey: { challenge: new Uint8Array(32) } }).then(
              c => window.__flags = String(new Uint8Array(c.response.authenticatorData)[32]), e => window.__flags = e.name);
            return 1
            """)
        await settle(.seconds(5)) { !PasskeyBridge.shared.offered(to: origin, in: tab).isEmpty }
        var asked = 0, flags = "nil"
        OwnerUnlock.unlockedAt = Date()
        OwnerUnlock.check = { _ in asked += 1; return true }
        PasskeyBridge.shared.answer(waiting, for: tab.id)
        await settle(.seconds(5)) {
            flags = await read("return window.__flags ?? 'nil'")
            return flags != "nil"
        }
        record(
            "passkeys: a sign-in that reports user verification asked the owner itself, inside an open unlock",
            asked == 1 && flags == "5", "asked \(asked), flags \(flags)")
        PasswordStore.shared.delete(waiting)
    }
}
#endif
