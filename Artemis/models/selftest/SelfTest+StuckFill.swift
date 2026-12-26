// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import WebKit

extension SelfTest {
    /// the user's own fills where the page stops answering, or moves on, between the pick and the fill
    static func testStuckFill(manager: TabManager) async {
        let (cards, restore) = scratchAutofill()
        let policy = UserDefaults.standard.object(forKey: OwnerUnlock.Kind.passwords.key)
        UserDefaults.standard.set(UnlockPolicy.never.rawValue, forKey: OwnerUnlock.Kind.passwords.key)
        OwnerUnlock.check = { _ in true }
        let previous = manager.selectedTabID
        defer {
            restore()
            UserDefaults.standard.set(policy, forKey: OwnerUnlock.Kind.passwords.key)
            manager.selectedTabID = previous
        }
        let page = """
            <html><body><form method=post action=/done><input name=user autocomplete=username>
            <input type=password autocomplete=current-password><button>Sign in</button></form></body></html>
            """
        guard let site = serveLoopback(page) else { return record("stuck fill: the page is served", false) }
        let origin = "http://127.0.0.1:\(site.port)", secret = "Fake-Stuck-Fill-1"
        let tab = manager.newTab(url: URL(string: origin + "/a")!, select: true)
        let login = PasswordStore.shared.save(origin: origin, username: "selftest-stuck", password: secret, in: tab.loginProfile)
        defer {
            PasswordStore.shared.delete(login)
            manager.close(tab)
            shutdown(site.socket, SHUT_RDWR)
            close(site.socket)
        }
        func arrive(_ path: String) async {
            await settle(.seconds(10)) { tab.webView.url?.path == path && !tab.webView.isLoading && tab.loginTarget != nil }
        }
        func typed() async -> String { await holdCall(tab, "return document.querySelector('[type=password]').value;") }
        func fill(before send: () async -> Void = {}) async -> (filled: Bool, seconds: Double) {
            let start = ContinuousClock.now
            let filled = await PasswordAutofill.shared.fill(login, into: LoginTarget(frame: nil, origin: origin, focused: true), in: tab) {
                await send()
                return true
            }
            return (filled, start.duration(to: .now) / .seconds(1))
        }
        await tab.settle()
        await arrive("/a")

        stick(tab, for: 13)
        let stuck = await fill(), bare = tab.isBare, empty = await typed()
        record(
            "stuck fill: a page that doesn't answer gets no login, and its tab isn't marked as filled",
            !stuck.filled && stuck.seconds < 12 && !bare && empty.isEmpty, "\(stuck) bare \(bare) '\(empty)'")

        let late = await fill { stick(tab, for: 14) }
        let landed = await typed()
        record(
            "stuck fill: a login that reaches the page after Artemis gave up isn't filled",
            !late.filled && late.seconds < 13 && tab.isBare && landed.isEmpty, "\(late) bare \(tab.isBare) '\(landed)'")

        let moved = await fill {
            tab.loginTarget = nil
            tab.load(URL(string: origin + "/b")!)
            await arrive("/b")
        }
        let next = await typed()
        record(
            "stuck fill: a login picked on one page isn't filled into the next page of the same site",
            !moved.filled && tab.webView.url?.path == "/b" && next.isEmpty, "\(moved) \(tab.webView.url?.path ?? "") '\(next)'")

        let fine = await fill(), written = await typed()
        let elsewhere = await PasswordAutofill.shared.fill(
            username: "x", password: "y", into: LoginTarget(frame: nil, origin: "http://127.0.0.1:1", focused: true), in: tab)
        let kept = await typed()
        record(
            "stuck fill: a page that answers fills, and a later fill that sends nothing leaves it marked",
            fine.filled && written == secret && !elsewhere && tab.isBare && kept == secret, "\(fine) \(elsewhere) bare \(tab.isBare)")

        let card = SavedCard(
            holder: "Ada Lovelace", expiryMonth: 4, expiryYear: 2029, brand: .other, last4: "", profileID: PasswordStore.stored(tab.loginProfile))
        cards.save(card, number: "4242 4242 4242 4242", code: "737")
        await loadAutofill(tab, autofillCardForm)
        func target() -> AutofillTarget? {
            tab.autofillFrames.values.first { $0.frame.isMainFrame }.map { AutofillTarget(frame: $0.frame, origin: $0.origin) }
        }
        await settle { target() != nil }
        guard let target = target() else { return record("stuck fill: the card form is found", false) }
        func number() async -> String { await holdCall(tab, "return [p1, p2, p3, p4].map(e => e.value).join('');") }
        var asked = 0
        let paid = await Autofill.shared.fill(.card(card), into: target, in: tab) {
            asked += 1
            // the first ask is before the page is, the second just before the card is sent
            if asked == 2 { stick(tab, for: 14) }
            return true
        }
        let lateNumber = await number()
        let again = await Autofill.shared.fill(.card(card), into: target, in: tab), paidNumber = await number()
        record(
            "stuck fill: a card that reaches the page after Artemis gave up isn't filled, and the next pick is",
            !paid && lateNumber.isEmpty && again && paidNumber.filter(\.isNumber) == "4242424242424242",
            "\(paid) '\(lateNumber)' then \(again), \(paidNumber.count) characters")
    }

    /// a card fill whose page, tab, space or card changes while the owner is asked, or while the Keychain is read
    static func testFillMeanwhile(manager: TabManager) async {
        for isReading in [false, true] {
            await fillMeanwhile(manager: manager, isReading: isReading, "fill meanwhile, \(isReading ? "reading" : "asking"):")
        }
    }

    private static func fillMeanwhile(manager: TabManager, isReading: Bool, _ name: String) async {
        let (_, restore) = scratchAutofill()
        let vault = SlowVault()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("fill-meanwhile-\(UUID().uuidString).json")
        let cards = AutofillStore(file: file, vault: vault.vault)
        AutofillStore.shared = cards
        let tab = manager.newTab(url: nil, select: false)
        defer {
            vault.isHeld = false
            manager.close(tab)
            restore()
            cards.saveNow(keepsBackup: false)
            for suffix in ["", ".bak"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
        }
        let card = SavedCard(
            holder: "Ada Lovelace", expiryMonth: 4, expiryYear: 2029, brand: .visa, last4: "4242", profileID: PasswordStore.stored(tab.loginProfile))
        let other = SavedCard(
            holder: "Grace Hopper", expiryMonth: 7, expiryYear: 2030, brand: .mastercard, last4: "4444", profileID: card.profileID)
        cards.save(other, number: "5555 5555 5555 4444", code: "111")

        func target() -> AutofillTarget? {
            tab.autofillFrames.values.first { $0.frame.isMainFrame }.map { AutofillTarget(frame: $0.frame, origin: $0.origin) }
        }
        func show() async {
            tab.autofillFrames = [:]
            await loadAutofill(tab, autofillCardForm)
            await settle { target() != nil }
        }
        /// a second pick `change` made, awaited before the page is read
        var second: Task<Bool, Never>?
        /// what every number and code box on the page holds after a fill during which `change` ran
        func fill(_ change: @escaping () async -> Void) async -> (filled: Bool, held: String) {
            cards.save(card, number: "4242 4242 4242 4242", code: "737")
            await show()
            guard let target = target() else { return (true, "no card form") }
            let view = tab.webView
            var isFirst = true
            OwnerUnlock.check = { _ in
                guard isFirst else { return true }
                isFirst = false
                if !isReading { await change() }
                return true
            }
            // before the fill starts: `started` counts from here
            if isReading { vault.isHeld = true }
            let filling = Task { await Autofill.shared.fill(.card(card), into: target, in: tab, by: .popover) }
            if isReading {
                await settle { vault.started > 0 }
                await change()
                vault.isHeld = false
            }
            let filled = await filling.value
            _ = await second?.value
            let held = try? await view.evaluateJavaScript(
                "[...document.querySelectorAll('input')].filter(e => ['p1','p2','p3','p4','num2','cvc'].includes(e.id)).map(e => e.value).join('')")
            return (filled, held as? String ?? "no answer")
        }

        let plain = await fill {}
        record("\(name) with nothing changed, the card and its code fill", plain == (true, "4242424242424242737"), "\(plain)")

        let reloaded = await fill { await show() }
        record("\(name) the same address loaded again gets no card", reloaded == (false, ""), "\(reloaded)")

        let removed = await fill { _ = try? await tab.webView.evaluateJavaScript("document.forms[0].remove(); 0") }
        record("\(name) once the picked form is gone, the page's other card form gets nothing", removed == (false, ""), "\(removed)")

        let space = manager.space(of: tab)
        let locked = await fill { space?.requiresUnlock = true }
        let wasLocked = space.map(SpaceLock.shared.isLocked) == true
        space?.requiresUnlock = false
        record("\(name) a space that locks gets no card", wasLocked && locked == (false, ""), "\(wasLocked) \(locked)")

        // while the vault is held a save can only queue behind the read
        if !isReading {
            let replaced = await fill { cards.save(card, number: "4000 0566 5566 5556") }
            record("\(name) a number saved over the one named to the owner isn't filled", replaced == (false, ""), "\(replaced)")
        }

        let deleted = await fill { cards.delete(card) }
        record("\(name) a deleted card isn't filled", deleted == (false, ""), "\(deleted)")

        let first = await fill {
            guard let target = target() else { return }
            second = Task { await Autofill.shared.fill(.card(other), into: target, in: tab, by: .popover) }
            // long enough for the second pick to take the page's mark
            try? await Task.sleep(for: .milliseconds(300))
        }
        let secondFilled = await second?.value == true
        second = nil
        record(
            "\(name) a second pick wins over the one it interrupts", secondFilled && first == (false, "5555555555554444111"), "\(secondFilled) \(first)")

        let closed = await fill { manager.close(tab) }
        record("\(name) a closed tab's page gets no card", closed == (false, ""), "\(closed)")
    }
}
#endif
