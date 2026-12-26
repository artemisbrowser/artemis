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
    static func testAutofillFill(manager: TabManager) async {
        let (store, restore) = scratchAutofill()
        defer { restore() }
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        func read(_ js: String, in frame: WKFrameInfo? = nil) async -> String {
            let value = try? await tab.webView.callAsyncJavaScript(js, in: frame, contentWorld: .page)
            return value.map { "\($0)" } ?? "nil"
        }
        func target() -> AutofillTarget? {
            tab.autofillFrames.values.first { $0.frame.isMainFrame }.map { AutofillTarget(frame: $0.frame, origin: $0.origin) }
        }
        func show(_ html: String, at base: String = "https://shop.autofill.example/") async {
            await loadAutofill(tab, html, at: base)
            await settle { target() != nil }
        }
        let profile = PasswordStore.stored(tab.loginProfile)
        let address = SavedAddress(
            givenName: "Ada", familyName: "Lovelace", street: "12 Byron Road\nFlat 3", city: "Cupertino", region: "CA",
            postalCode: "95014", country: "US", email: "ada@autofill.example", profileID: profile)
        store.save(address)
        let card = SavedCard(holder: "Ada Lovelace", expiryMonth: 4, expiryYear: 2029, brand: .other, last4: "", profileID: profile)
        store.save(card, number: "4242 4242 4242 4242", code: "737")

        await show(autofillAddressForm)
        _ = await read("city.value = 'Kept'")
        var filled = false
        UserDefaults.standard.set(UnlockPolicy.everyTime.rawValue, forKey: OwnerUnlock.Kind.addresses.key)
        OwnerUnlock.check = { _ in false }
        if let target = target() { filled = await Autofill.shared.fill(.address(address), into: target, in: tab) }
        let locked = await read("return given.value")
        record("autofill: an address set to ask fills nothing when the owner check is refused", !filled && locked == "", locked)
        UserDefaults.standard.set(UnlockPolicy.never.rawValue, forKey: OwnerUnlock.Kind.addresses.key)
        if let target = target() { filled = await Autofill.shared.fill(.address(address), into: target, in: tab) }
        let values = await read(
            "return [given, family, line1, line2, city, region, postal, country, tel, email, trap].map(e => e.value).join('|')")
        record(
            "autofill: an address fills its section, selects included, and skips hidden and typed fields",
            filled && values == "Ada|Lovelace|12 Byron Road|Flat 3|Kept|CA|95014|US||ada@autofill.example|",
            values)
        let seen = await read("return seen.join(' ')")
        record(
            "autofill: filling fires input and change the way frameworks listen for them",
            seen.contains("input:given=Ada/insertReplacementText") && seen.contains("change:given=Ada")
                && seen.contains("change:region=CA") && !seen.contains("city="),
            seen)
        record("autofill: the page world can't see the fill hook", await read("return typeof __artemisAutofill") == "undefined")

        await show("""
            <html><body><form>
            <input id=hg autocomplete=given-name><input id=hl autocomplete=address-line1>
            <input id=hc autocomplete=address-level2><input id=hz autocomplete=postal-code><input id=hlate autocomplete=name>
            <div style="opacity:0.01"><input id=hn autocomplete=family-name></div>
            <input id=ht autocomplete=tel style="position:absolute;left:-9999px">
            <div aria-hidden=true><input id=he autocomplete=email></div>
            <input id=ho autocomplete=organization style="clip-path:inset(50%)">
            <div style="overflow:hidden;height:0"><input id=hcn autocomplete=country></div>
            <input id=hh autocomplete=address-line2 hidden><div inert><input id=hi autocomplete=address-level1></div>
            </form></body></html>
            """)
        _ = await read("hlate.style.opacity = '0'")
        if let target = target() { filled = await Autofill.shared.fill(.address(address), into: target, in: tab) }
        let shown = await read("return [hg, hl, hc, hz].map(e => e.value).join('|')")
        let hidden = await read("return [hlate, hn, ht, he, ho, hcn, hh, hi].map(e => e.value).join('')")
        record(
            "autofill: only visible fields fill, never one hidden by opacity, position, aria-hidden, clip, overflow, hidden, inert or just before the fill",
            filled && shown == "Ada|12 Byron Road, Flat 3|Cupertino|95014" && hidden.isEmpty, "\(shown) / \(hidden)")


        await show(autofillCardForm)
        var asked = 0
        OwnerUnlock.check = { _ in
            asked += 1
            return false
        }
        if let target = target() { filled = await Autofill.shared.fill(.card(card), into: target, in: tab) }
        let refused = await read("return [p1.value, cn.value].join('|')")
        record("autofill: a refused owner check fills no card", !filled && asked == 1 && refused == "|", refused)

        OwnerUnlock.check = { _ in
            asked += 1
            return true
        }
        if let target = target() { filled = await Autofill.shared.fill(.card(card), into: target, in: tab) }
        let cardValues = await read("return [cn, p1, p2, p3, p4, em, ey, cvc].map(e => e.value).join('|')")
        record(
            "autofill: a card fills split number boxes and expiry selects, never the security code",
            filled && cardValues == "Ada Lovelace|4242|4242|4242|4242|04|2029|", cardValues)
        let combined = await read("return [num2.value, exp.value].join('|')")
        record("autofill: other card sections are left for their own pick", combined == "|", combined)
        if let target = target() { filled = await Autofill.shared.fill(.card(card), into: target, in: tab) && filled }
        record("autofill: cards set to ask every time ask on every fill", filled && asked == 3, "\(asked)")

        await show(autofillCardForm)
        let vaultPick = await Autofill.shared.cardTarget(in: tab)
        if let vaultPick { filled = await Autofill.shared.fill(.card(card), into: vaultPick, in: tab, by: .popover) }
        let withCode = await read("return [cn, p1, em, ey, cvc].map(e => e.value).join('|')")
        record(
            "autofill: the card popover's fill adds the saved security code",
            filled && vaultPick?.frame.isMainFrame == true && withCode == "Ada Lovelace|4242|04|2029|737", withCode)
        await show(autofillCardForm.replacingOccurrences(of: "<input id=cvc maxlength=4>", with: "<input id=cvc maxlength=6>"))
        if let vaultPick = await Autofill.shared.cardTarget(in: tab) {
            filled = await Autofill.shared.fill(.card(card), into: vaultPick, in: tab, by: .popover)
        }
        let longField = await read("return [p1.value, cvc.value].join('|')")
        record("autofill: a security code never fills a field longer than a code", filled && longField == "4242|", longField)

        await show(autofillCardForm, at: "http://shop.autofill.example/")
        if let target = target() {
            let offered = Autofill.shared.choices("card", for: target, in: tab)
            filled = await Autofill.shared.fill(.card(card), into: target, in: tab)
            let plain = await read("return p1.value")
            record("autofill: an http page is never offered or filled a card", offered.isEmpty && !filled && plain == "", plain)
            let vaultPick = await Autofill.shared.cardTarget(in: tab)
            filled = await Autofill.shared.fill(.card(card), into: target, in: tab, by: .popover)
            let code = await read("return [p1.value, cvc.value].join('|')")
            record(
                "autofill: the card popover finds no form on an http page and fills nothing there",
                vaultPick == nil && !filled && code == "|", code)
        } else {
            record("autofill: an http page is never offered or filled a card", false, "no fields reported")
        }

        await loadAutofill(tab, """
            <html><body><form><input id=holder autocomplete=cc-name></form>
            <iframe srcdoc='<form><input id=fnum autocomplete="cc-number"><input id=fexp autocomplete="cc-exp" placeholder="MM/YY"></form>'></iframe>
            </body></html>
            """)
        await settle { tab.autofillFrames.count == 2 }
        let frame = tab.autofillFrames.values.first { !$0.frame.isMainFrame }?.frame
        if let target = target() { filled = await Autofill.shared.fill(.card(card), into: target, in: tab) }
        let inner = frame == nil ? "no frame" : await read("return [fnum.value, fexp.value].join('|')", in: frame)
        let holder = await read("return holder.value")
        record(
            "autofill: one pick fills the card's fields in each frame of the page",
            filled && holder == "Ada Lovelace" && inner == "4242424242424242|04/29", "\(holder) / \(inner)")
        await loadAutofill(tab, """
            <html><body><form><input id=holder autocomplete=cc-name><input id=topexp autocomplete=cc-exp placeholder="MM/YY"></form>
            <form><input id=given autocomplete=given-name><input id=family autocomplete=family-name><input id=town autocomplete=address-level2></form>
            <iframe id=veiled style="opacity:0" srcdoc='<form><input id=fnum autocomplete="cc-number"></form>'></iframe>
            <iframe srcdoc='<form><input id=fpostal autocomplete="postal-code"><input id=ftel autocomplete="tel"><input id=fmail autocomplete="email"></form>'></iframe>
            </body></html>
            """)
        await settle { tab.autofillFrames.count == 3 }
        let veiled = tab.autofillFrames.values.first { !$0.frame.isMainFrame && $0.kinds["card"] != nil }?.frame
        let addressed = tab.autofillFrames.values.first { !$0.frame.isMainFrame && $0.kinds["address"] != nil }?.frame
        if let target = target() {
            filled = await Autofill.shared.fill(.card(card), into: target, in: tab)
            filled = await Autofill.shared.fill(.address(address), into: target, in: tab) && filled
        }
        let kept = veiled == nil ? "no frame" : await read("return fnum.value", in: veiled)
        let apart = addressed == nil ? "no frame" : await read("return [fpostal.value, ftel.value, fmail.value].join('')", in: addressed)
        let picked = await read("return [holder.value, given.value].join('|')")
        record(
            "autofill: a pick fills no frame the page hides, and an address never leaves the frame it was picked in",
            filled && picked == "Ada Lovelace|Ada" && kept == "" && apart == "", "\(picked) / \(kept) / \(apart)")
        _ = await read("veiled.style.opacity = '1'")
        if let target = target() { filled = await Autofill.shared.fill(.card(card), into: target, in: tab) }
        let unveiled = veiled == nil ? "no frame" : await read("return fnum.value", in: veiled)
        record("autofill: the same frame, shown, takes the card's number", filled && unveiled == "4242424242424242", unveiled)
        let paying = """
            <html><body><form><input id=fnum autocomplete="cc-number"><input id=fexp autocomplete="cc-exp" placeholder="MM/YY"></form></body></html>
            """
        // a load of `/hold` stays unanswered long enough to be checked while it is pending
        if let served = serveLoopback(paying, seen: { if $0.contains(" /hold ") { Thread.sleep(forTimeInterval: 20) } }) {
            defer {
                shutdown(served.socket, SHUT_RDWR)
                close(served.socket)
            }
            let shop = """
                <html><body><form><input id=holder autocomplete=cc-name><input id=topnum autocomplete=cc-number></form>
                <iframe src="http://127.0.0.1:\(served.port)/pay" width=420 height=160></iframe></body></html>
                """
            func payFrame() -> AutofillFrame? { tab.autofillFrames.values.first { !$0.frame.isMainFrame } }
            await loadAutofill(tab, shop, at: "http://127.0.0.1:1/")
            await settle(.seconds(5)) { payFrame() != nil && target() != nil }
            var outside = "no frame"
            if let target = target(), let pay = payFrame() {
                filled = await Autofill.shared.fill(.card(card), into: target, in: tab)
                outside = await read("return [fnum.value, fexp.value].join('|')", in: pay.frame)
            }
            let topValues = await read("return [holder.value, topnum.value].join('|')")
            record(
                "autofill: a card picked in the top page never fills a cross-origin frame",
                filled && topValues == "Ada Lovelace|4242424242424242" && outside == "|", "\(topValues) / \(outside)")

            await loadAutofill(tab, shop, at: "http://127.0.0.1:1/")
            await settle(.seconds(5)) { payFrame() != nil && target() != nil }
            var inside = "no frame"
            if let pay = payFrame() {
                filled = await Autofill.shared.fill(.card(card), into: AutofillTarget(frame: pay.frame, origin: pay.origin), in: tab)
                inside = await read("return [fnum.value, fexp.value].join('|')", in: pay.frame)
            }
            let topAfter = await read("return [holder.value, topnum.value].join('|')")
            record(
                "autofill: a card picked inside a cross-origin frame fills only that frame",
                filled && inside == "4242424242424242|04/29" && topAfter == "|", "\(inside) / \(topAfter)")

            // split card fields: one frame per field, all on the payment provider's origin
            let split = """
                <html><body><iframe id=a src="http://127.0.0.1:\(served.port)/number" width=300 height=60></iframe>
                <iframe id=b src="http://127.0.0.1:\(served.port)/expiry" width=300 height=60 style="margin:30px"></iframe></body></html>
                """
            await loadAutofill(tab, split, at: "http://127.0.0.1:1/")
            await settle(.seconds(5)) { tab.autofillFrames.values.filter { !$0.frame.isMainFrame }.count == 2 }
            let provider = "http://127.0.0.1:\(served.port)"
            let unfocused = await PasswordAutofill.shared.frameOffset(of: provider, in: tab)
            let box = await read("b.focus(); const r = b.getBoundingClientRect(); return [Math.round(r.left + b.clientLeft), Math.round(r.top + b.clientTop)].join(',')")
            let focused = await PasswordAutofill.shared.frameOffset(of: provider, in: tab)
            let at = focused.map { "\(Int($0.x.rounded())),\(Int($0.y.rounded()))" } ?? "nil"
            record(
                "autofill: of several card frames on one origin, the list goes under the focused one",
                unfocused == nil && at == box, "\(at) for \(box)")

            func splitFrame(_ path: String) async -> WKFrameInfo? {
                for each in tab.autofillFrames.values where !each.frame.isMainFrame {
                    if await read("return location.pathname", in: each.frame) == path { return each.frame }
                }
                return nil
            }
            func spread(_ html: String) async -> String {
                await loadAutofill(tab, html, at: "http://127.0.0.1:1/")
                await settle(.seconds(5)) { tab.autofillFrames.values.filter { !$0.frame.isMainFrame }.count == 2 }
                guard let number = await splitFrame("/number"), let expiry = await splitFrame("/expiry") else { return "no frame" }
                filled = await Autofill.shared.fill(.card(card), into: AutofillTarget(frame: number, origin: provider), in: tab)
                return await read("return fnum.value", in: expiry)
            }
            let shownSplit = await spread(split)
            record(
                "autofill: a card picked in one split frame fills the provider's other shown frame",
                filled && shownSplit == "4242424242424242", shownSplit)
            let hiddenSplit = await spread(split.replacingOccurrences(of: "margin:30px", with: "margin:30px;opacity:0"))
            record("autofill: a split frame the page hides takes no card", filled && hiddenSplit == "", hiddenSplit)

            // the card popover: the card form last focused, else the main frame's, else one origin's shown frames
            await loadAutofill(tab, shop, at: "http://127.0.0.1:1/")
            await settle(.seconds(5)) { payFrame() != nil && target() != nil }
            let mainPick = await Autofill.shared.cardTarget(in: tab)
            record(
                "autofill: the card popover fills the main frame's form when no card field had focus",
                mainPick?.frame.isMainFrame == true, mainPick?.origin ?? "nil")
            var reasons: [String] = []
            OwnerUnlock.check = { reason in
                reasons.append(reason)
                return true
            }
            UserDefaults.standard.set(UnlockPolicy.fiveMinutes.rawValue, forKey: OwnerUnlock.Kind.cards.key)
            OwnerUnlock.unlockedAt = Date()
            if let mainPick { filled = await Autofill.shared.fill(.card(card), into: mainPick, in: tab, by: .popover) }
            record("autofill: a popover fill into the page's own form keeps the unlock window", filled && reasons.isEmpty, "\(reasons)")
            await loadAutofill(tab, shop, at: "http://127.0.0.1:1/")
            await settle(.seconds(5)) { payFrame() != nil && target() != nil }
            var framed = "no frame"
            if let pay = payFrame() {
                tab.cardFocus = LoginKeys.key(pay.frame)
                if let pick = await Autofill.shared.cardTarget(in: tab) {
                    filled = await Autofill.shared.fill(.card(card), into: pick, in: tab, by: .popover)
                    framed = await read("return fnum.value", in: pay.frame) + "|" + (await read("return topnum.value"))
                }
            }
            record(
                "autofill: the card popover fills a focused cross-origin frame only after a check naming its site",
                filled && framed == "4242424242424242|" && reasons.count == 1
                    && reasons.first?.contains("on 127.0.0.1, inside a page of 127.0.0.1") == true,
                "\(framed) / \(reasons)")

            // the page on top is the committed one, whatever address the tab is loading
            let held = URLRequest(url: URL(string: "http://127.0.0.1:\(served.port)/hold")!)
            await loadAutofill(tab, shop, at: "http://127.0.0.1:1/")
            await settle(.seconds(5)) { payFrame() != nil && target() != nil }
            let inFrame = payFrame().map { AutofillTarget(frame: $0.frame, origin: $0.origin) }
            OwnerUnlock.unlockedAt = Date()
            tab.webView.load(held)
            if let inFrame { _ = await Autofill.shared.fill(.card(card), into: inFrame, in: tab, by: .popover) }
            record(
                "autofill: another site's frame keeps its check while the tab loads that site",
                reasons.count == 2 && reasons.last?.contains("inside a page of") == true, "\(reasons)")
            tab.webView.stopLoading()
            func offered() -> Int { inFrame.map { Autofill.shared.choices("card", for: $0, in: tab).count } ?? -1 }
            await loadAutofill(tab, "<html></html>", at: "http://plain.autofill.example/")
            let plain = offered()
            tab.webView.load(held)
            record(
                "autofill: a frame in a page that isn't secure is offered no card, nor while the tab loads a secure address",
                plain == 0 && offered() == 0, "\(plain) then \(offered())")
            tab.webView.stopLoading()
            await loadAutofill(tab, "<html></html>", at: "about:blank")
            record("autofill: a frame in a page with no address of its own is offered no card", offered() == 0, "\(offered())")
            UserDefaults.standard.set(UnlockPolicy.everyTime.rawValue, forKey: OwnerUnlock.Kind.cards.key)

            await loadAutofill(tab, split, at: "http://127.0.0.1:1/")
            await settle(.seconds(5)) { tab.autofillFrames.values.filter { !$0.frame.isMainFrame }.count == 2 }
            let splitPick = await Autofill.shared.cardTarget(in: tab)
            record(
                "autofill: with no form of its own, the page's shown card frames on one origin are the popover's pick",
                splitPick?.origin == provider, splitPick?.origin ?? "nil")
            if let other = serveLoopback(paying) {
                defer {
                    shutdown(other.socket, SHUT_RDWR)
                    close(other.socket)
                }
                await loadAutofill(
                    tab, split.replacingOccurrences(of: "\(served.port)/expiry", with: "\(other.port)/expiry"), at: "http://127.0.0.1:1/")
                await settle(.seconds(5)) { tab.autofillFrames.values.filter { !$0.frame.isMainFrame }.count == 2 }
                let mixed = await Autofill.shared.cardTarget(in: tab)
                record("autofill: card frames on two origins, none focused, give the popover no pick", mixed == nil, mixed?.origin ?? "nil")
            }
        } else {
            record("autofill: a loopback page serves the cross-origin frame", false)
        }

        // the list and its keys, as the person drives them
        guard let window = mainWindow() else { return note("autofill: skipped the keyboard checks, no main window") }
        manager.focus(tab)
        becomeKey(window)
        await show(autofillAddressForm)
        await settle { tab.webView.window === window }
        guard tab.webView.window === window else { return note("autofill: skipped the keyboard checks, the tab isn't shown") }
        window.makeFirstResponder(tab.webView)
        // straight to the web view, which WebKit treats as the person's keys whether or not the window is key
        func press(_ code: UInt16, _ key: Int) {
            let characters = String(Character(UnicodeScalar(key)!))
            let arrow: NSEvent.ModifierFlags = key > 0xF000 ? [.function, .numericPad] : []
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: arrow, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
                else { continue }
                if type == .keyDown { tab.webView.keyDown(with: event) } else { tab.webView.keyUp(with: event) }
            }
        }
        func panel() -> NSWindow? { window.childWindows?.first { $0.contentView is NSHostingView<AutofillSuggestions> } }
        store.save(
            SavedAddress(
                givenName: "Grace", familyName: "Hopper", street: "1 Navy Way", city: "Arlington", postalCode: "22201",
                country: "US", profileID: profile))
        _ = await read("given.focus()")
        press(125, NSDownArrowFunctionKey)
        var list: AutofillSuggestions?
        await settle {
            list = (panel()?.contentView as? NSHostingView<AutofillSuggestions>)?.rootView
            return list != nil
        }
        record("autofill: ↓ in an address field opens the native list", list?.list.choices.count == 2)
        let tall = panel()?.frame.height ?? 0
        press(0, Int(("a" as Character).asciiValue!))
        await settle { list?.list.choices.count == 1 && (panel()?.frame.height ?? 0) < tall }
        record(
            "autofill: typing narrows the list by the field's own value, and the panel shrinks to fit",
            list?.list.choices.count == 1 && (panel()?.frame.height ?? 0) < tall, "\(tall) → \(panel()?.frame.height ?? 0)")
        press(125, NSDownArrowFunctionKey)
        await settle { list?.list.highlighted == 0 }
        press(36, 0x0D)
        var given = ""
        await settle {
            given = await read("return [given.value, city.value].join('|')")
            return given == "Ada|Cupertino"
        }
        record(
            "autofill: ↓ then Return picks a row and fills its section over what was typed to find it",
            list?.list.highlighted == 0 && given == "Ada|Cupertino" && panel() == nil, given)
        let changes = await read("return changes")
        record("autofill: the list and its fill leave the page's DOM untouched", changes == "0", changes)

        _ = await read("city.focus()")
        press(125, NSDownArrowFunctionKey)
        await settle { panel() != nil }
        let narrowed = (panel()?.contentView as? NSHostingView<AutofillSuggestions>)?.rootView.list.choices.count
        press(7, Int(("x" as Character).asciiValue!))
        await settle { panel() == nil }
        record("autofill: a field's value opens the list narrowed, and a query nothing matches closes it", narrowed == 1 && panel() == nil)

        _ = await read("city.value = 'Palo Alto'")
        tab.autofillOffer = nil
        press(36, 0x0D)
        await settle { tab.autofillOffer != nil }
        let offer = tab.autofillOffer
        record(
            "autofill: submitting a changed address offers to update it",
            offer?.updatesAddress == true && offer?.address?.city == "Palo Alto" && offer?.address?.id == address.id
                && offer?.card == nil)
        await Autofill.shared.accept(in: tab)
        record(
            "autofill: accepting the offer saves it",
            store.addresses(in: tab.loginProfile).count == 2
                && store.addresses(in: tab.loginProfile).first { $0.id == address.id }?.city == "Palo Alto")

        let suggesting = UserDefaults.standard.object(forKey: PasswordStore.fillFromSuggestionsKey)
        UserDefaults.standard.set(true, forKey: PasswordStore.fillFromSuggestionsKey)
        let signIn = """
            <html><body><form><input id=mail type=email autocomplete=email><input id=again type=email autocomplete=email>
            <input type=password autocomplete=current-password></form></body></html>
            """
        func listsAddresses(in field: String, within wait: Duration = .seconds(3)) async -> Bool {
            await show(signIn)
            _ = await read("\(field).focus()")
            press(125, NSDownArrowFunctionKey)
            await settle(wait) { panel() != nil }
            return panel() != nil
        }
        func listsLogins() -> Bool { window.childWindows?.contains { $0.contentView is NSHostingView<LoginSuggestions> } == true }
        let beforeLogins = await listsAddresses(in: "mail")
        let login = PasswordStore.shared.save(
            origin: "https://shop.autofill.example", username: "selftest-mail", password: "x", in: tab.loginProfile)
        let withLogins = await listsAddresses(in: "mail", within: .seconds(1))
        await settle { listsLogins() }
        let loginList = listsLogins()
        let confirming = await listsAddresses(in: "again")
        PasswordStore.shared.delete(login)
        UserDefaults.standard.set(suggesting, forKey: PasswordStore.fillFromSuggestionsKey)
        record(
            "autofill: a login form's email field leaves its list to the site's saved logins",
            beforeLogins && !withLogins && loginList, "\(beforeLogins) \(withLogins) \(loginList)")
        record("autofill: an email field the login list doesn't serve keeps the address list", confirming)

        // only a real submission offers: never a type=button control, always a submit, and an SPA's removal
        let fields = """
            <input id=g autocomplete=given-name value=Alan><input id=a autocomplete=address-line1 value="2 Bletchley Park">
            <input id=c autocomplete=address-level2 value="Milton Keynes"><input id=z autocomplete=postal-code value="MK3 6EB">
            """
        await show("""
            <html><body><form onsubmit="event.preventDefault()">\(fields)
            <button type=button id=coupon>Apply coupon</button><button id=pay>Pay</button></form></body></html>
            """)
        tab.autofillOffer = nil
        _ = await read("coupon.focus()")
        press(36, 0x0D)
        try? await Task.sleep(for: .milliseconds(2500))
        let couponClicked = await read("return document.activeElement?.id")
        record("autofill: a type=button control never offers to save", tab.autofillOffer == nil && couponClicked == "coupon")
        _ = await read("pay.focus()")
        press(36, 0x0D)
        await settle { tab.autofillOffer != nil }
        record(
            "autofill: a submit button's submit offers to save",
            tab.autofillOffer?.address?.givenName == "Alan" && tab.autofillOffer?.updatesAddress == false)

        await show("""
            <html><body><form id=spa>\(fields.replacingOccurrences(of: "Alan", with: "Joan"))<button id=go>Continue</button></form>
            <script>go.addEventListener("click", e => {
              e.preventDefault(); spa.remove(); history.pushState({}, "", "/thanks"); });</script></body></html>
            """)
        tab.autofillOffer = nil
        _ = await read("go.focus()")
        press(36, 0x0D)
        await settle { tab.autofillOffer != nil }
        let gone = await read("return String(!!document.getElementById('spa'))")
        record(
            "autofill: an SPA that removes its form after a submit click offers what the form held",
            tab.autofillOffer?.address?.givenName == "Joan" && gone == "false", gone)
        tab.autofillOffer = nil
    }
}
#endif
