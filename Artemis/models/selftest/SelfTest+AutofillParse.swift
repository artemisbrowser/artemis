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
    static func testAutofillParse(manager: TabManager) async {
        let previous = manager.selectedTabID
        let tab = manager.newTab(url: nil, select: true)
        defer {
            manager.close(tab)
            manager.selectedTabID = previous
        }
        func describe(_ f: [String: (type: String, section: Int, live: Bool)]) -> String {
            f.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.type)#\($0.value.section)" }.joined(separator: " ")
        }

        await loadAutofill(tab, """
            <html><body><form>
            <input id=n autocomplete="shipping name"><input id=a1 autocomplete="shipping address-line1">
            <input id=a2 autocomplete="shipping address-line2"><input id=c autocomplete="shipping address-level2">
            <input id=z autocomplete="shipping postal-code">
            <select id=co autocomplete="shipping country"><option value="">-</option><option value=US>United States</option></select>
            <input id=e type=email autocomplete=email>
            <input id=bn autocomplete="billing name"><input id=bz autocomplete="billing postal-code">
            <input id=u autocomplete=username><input id=x name=city autocomplete=nickname>
            </form></body></html>
            """)
        var f = await autofillFields(tab)
        record(
            "autofill: autocomplete tokens classify fields, and other tokens are left alone",
            f["n"]?.type == "name" && f["a1"]?.type == "address-line1" && f["a2"]?.type == "address-line2"
                && f["c"]?.type == "address-level2" && f["z"]?.type == "postal-code" && f["co"]?.type == "country"
                && f["e"]?.type == "email" && f["u"] == nil && f["x"] == nil,
            describe(f))
        record(
            "autofill: shipping and billing tokens make separate sections",
            f["n"]?.section == f["z"]?.section && f["e"]?.section == f["n"]?.section && f["bn"]?.section != f["n"]?.section
                && f["bn"]?.section == f["bz"]?.section,
            describe(f))
        await settle { tab.autofillFrames.values.contains { $0.frame.isMainFrame } }
        record(
            "autofill: a page's address fields are reported to native",
            tab.autofillFrames.values.contains { $0.frame.isMainFrame && $0.kinds["address"]?.contains("postal-code") == true })

        await loadAutofill(tab, """
            <html><body><form>
            <input id=no autocomplete=cc-number><input id=ex autocomplete=cc-exp>
            <input id=vc name=verification autocomplete=one-time-code><input id=sc name=securityCode autocomplete=cc-csc>
            </form></body></html>
            """)
        let typed = try? await tab.webView.callAsyncJavaScript(
            """
            for (const el of [vc, sc]) { el.focus(); document.execCommand('insertText', false, '12'); }
            await new Promise(done => setTimeout(done, 100));
            return [vc, sc].map(el => el.value + el.getAttribute('autocomplete')).join(' ');
            """, contentWorld: .page) as? String
        f = await autofillFields(tab)
        record(
            "autofill: a one-time code being typed doesn't turn into a card's security code, and a security code stays one",
            typed == "12off 12off" && f["no"]?.type == "cc-number" && f["vc"] == nil && f["sc"]?.type == "cc-csc",
            "\(typed ?? "nothing typed") \(describe(f))")

        await loadAutofill(tab, """
            <html><body><form>
            <label for=f>First name</label><input id=f name=fname>
            <label for=l>Last name</label><input id=l name=lname>
            <label>Street address <input id=s name=street></label>
            <input id=city name="billing_city" placeholder="City"><input id=zip name=zip>
            <label for=st>State</label><select id=st><option>--</option><option value=CA>California</option></select>
            <input id=ph type=tel name=tel><input id=q name=search placeholder="Search">
            </form><form>
            <label for=vn>Vorname</label><input id=vn><label for=nn>Nachname</label><input id=nn>
            <label for=str>Straße und Hausnummer</label><input id=str>
            <label for=plz>PLZ</label><input id=plz><label for=ort>Ort</label><input id=ort>
            </form><form>
            <label for=pr>Prénom</label><input id=pr><label for=cp>Code postal</label><input id=cp>
            <label for=vi>Ville</label><input id=vi><label for=ad>Adresse</label><input id=ad>
            </form></body></html>
            """)
        f = await autofillFields(tab)
        record(
            "autofill: English labels, names and placeholders classify fields without autocomplete",
            f["f"]?.type == "given-name" && f["l"]?.type == "family-name" && f["s"]?.type == "address-line1"
                && f["city"]?.type == "address-level2" && f["zip"]?.type == "postal-code" && f["st"]?.type == "address-level1"
                && f["ph"]?.type == "tel" && f["q"] == nil && f["f"]?.live == true,
            describe(f))
        record(
            "autofill: German and French labels classify fields",
            f["vn"]?.type == "given-name" && f["nn"]?.type == "family-name" && f["str"]?.type == "address-line1"
                && f["plz"]?.type == "postal-code" && f["ort"]?.type == "address-level2" && f["pr"]?.type == "given-name"
                && f["cp"]?.type == "postal-code" && f["vi"]?.type == "address-level2" && f["ad"]?.type == "address-line1",
            describe(f))
        record("autofill: each form is its own section", f["f"]?.section != f["vn"]?.section && f["vn"]?.section != f["pr"]?.section)

        await loadAutofill(tab, autofillCardForm)
        f = await autofillFields(tab)
        let boxes = ["p1", "p2", "p3", "p4"].compactMap { f[$0] }
        record(
            "autofill: a card number split over four boxes is one number",
            boxes.count == 4 && boxes.allSatisfy { $0.type == "cc-number" && $0.section == boxes[0].section && $0.live },
            describe(f))
        record(
            "autofill: expiry selects, the cardholder and the security code are recognised",
            f["em"]?.type == "cc-exp-month" && f["ey"]?.type == "cc-exp-year" && f["cn"]?.type == "cc-name"
                && f["cvc"]?.type == "cc-csc" && f["em"]?.section == f["p1"]?.section,
            describe(f))
        record("autofill: MM / YY in one box is a combined expiry", f["exp"]?.type == "cc-exp", describe(f))

        await loadAutofill(tab, """
            <html><body><p>loading</p><script>setTimeout(() => document.body.insertAdjacentHTML("beforeend",
              '<form><input id=late autocomplete="cc-number"><input id=late2 autocomplete="cc-exp"></form>'), 400);</script></body></html>
            """)
        let early = tab.autofillFrames.isEmpty
        await settle { tab.autofillFrames.values.contains { $0.kinds["card"] != nil } }
        f = await autofillFields(tab)
        record(
            "autofill: a form inserted after load is found and reported",
            early && f["late"]?.type == "cc-number" && tab.autofillFrames.values.contains { $0.kinds["card"] != nil },
            describe(f))

        await loadAutofill(tab, """
            <html><body><div id=sheet style="display:none"><form><input id=shown autocomplete="cc-number">
            <input autocomplete="cc-exp"></form></div><script>setTimeout(() => sheet.style.display = "block", 400);</script></body></html>
            """)
        let hiddenFirst = tab.autofillFrames.isEmpty
        await settle { tab.autofillFrames.values.contains { $0.kinds["card"] != nil } }
        record(
            "autofill: a form shown after load is found and reported",
            hiddenFirst && tab.autofillFrames.values.contains { $0.kinds["card"] != nil })

        await loadAutofill(tab, """
            <html><body><form><input id=holder autocomplete=cc-name></form>
            <iframe srcdoc='<form><input id=fnum autocomplete="cc-number"><input id=fexp autocomplete="cc-exp"></form>'></iframe>
            </body></html>
            """)
        await settle { tab.autofillFrames.values.contains { !$0.frame.isMainFrame } }
        let sub = tab.autofillFrames.values.first { !$0.frame.isMainFrame }
        let inner = sub == nil ? [:] : await autofillFields(tab, in: sub!.frame)
        record(
            "autofill: a form inside an iframe is classified and reported by its own frame",
            inner["fnum"]?.type == "cc-number" && sub?.kinds["card"]?.contains("cc-number") == true, describe(inner))
    }
}
#endif
