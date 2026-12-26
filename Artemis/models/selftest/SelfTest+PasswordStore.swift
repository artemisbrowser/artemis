// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreImage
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
    static func testPasswordStore(manager: TabManager) async {
        let link = "otpauth://totp/Lab:ada?secret=JBSWY3DPEHPK3PXP"
        let qr = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(link.utf8)])?.outputImage?
            .transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let picture = qr.flatMap { qr in
            let frame = qr.extent.insetBy(dx: -40, dy: -40)
            return CIContext().createCGImage(qr.composited(over: CIImage(color: .white).cropped(to: frame)), from: frame)
        }
        if let picture {
            record("passwords: a verification-code QR code scans to its link", (try? PasswordsSettings.oneTimeCodeQR(in: picture)) == link)
            PasswordsSettings.tabReadFailure = CocoaError(.featureUnsupported)
            var scanned = "threw"
            do { scanned = "\(try await PasswordsSettings.oneTimeCodeQR(in: WKWebView()) as Any)" } catch {}
            PasswordsSettings.tabReadFailure = nil
            record("passwords: a tab the QR scan can't capture says so, not that no page or code is showing", scanned == "threw", scanned)
        } else {
            record("passwords: a drawn QR code", false)
        }
        let strong = PasswordPage.strongPassword()
        record(
            "passwords: a strong password is 20 characters of four classes",
            strong.count == 20 && strong.contains(where: \.isLowercase) && strong.contains(where: \.isUppercase)
                && strong.contains(where: \.isNumber) && strong.contains(where: { "-_.!@#$%".contains($0) }))
        record("passwords: registrable domains", PasswordStore.registrableDomain("a.b.example.co.uk") == "example.co.uk"
            && PasswordStore.registrableDomain("www.example.com") == "example.com"
            && PasswordStore.registrableDomain("co.uk") == nil && PasswordStore.registrableDomain("localhost") == nil)
        record(
            "passwords: a country's unlisted second level is a suffix, so its sites stay apart, and .com isn't split",
            PasswordStore.registrableDomain("www.mercadolibre.com.co") == "mercadolibre.com.co"
                && PasswordStore.registrableDomain("evil.com.co") == "evil.com.co"
                && PasswordStore.registrableDomain("com.co") == nil && PasswordStore.registrableDomain("abc.go.com") == "go.com"
                && PasswordStore.registrableDomain("shop.example.internal") == "example.internal",
            PasswordStore.registrableDomain("evil.com.co") ?? "nil")
        let recipe = PasswordRecipe(root: "greentea-", sitePart: .firstLetters, letters: 5)
        let rules = PasswordRules("minlength: 8; required: upper, digit; allowed: ascii-printable")
        record(
            "passwords: a recipe joins its root to the site's name, and site rules catch what it lacks",
            recipe.password(for: "www.instagram.com") == "greentea-insta"
                && PasswordRecipe(root: "Tea!", sitePart: .name, letterCase: .upper, siteFirst: true).password(for: "accounts.google.co.uk")
                    == "GOOGLETea!"
                && rules.problem(with: "greentea-insta") != nil && rules.problem(with: "greentea-Insta1") == nil)
        let sparse = try? JSONDecoder().decode(
            [PasswordRecipe].self, from: Data(#"[{"root":"tea","sitePart":"fromTheFuture","extra":1}]"#.utf8))
        record(
            "passwords: a recipe item with missing or unknown fields still opens",
            sparse?.first.map { $0.root == "tea" && $0.sitePart == .name && $0.letters == 5 } == true)
        let fresh = PasswordRecipe(root: "greentea-")
        let stored = (try? JSONEncoder().encode(PasswordRecipe(root: "greentea-", sitePart: .name)))
            .flatMap { try? JSONDecoder().decode(PasswordRecipe.self, from: $0) }
        record(
            "passwords: a new recipe takes a site's first three letters; a stored one keeps its part",
            fresh.sitePart == .firstLetters && fresh.letters == 3 && fresh.password(for: "instagram.com") == "greentea-ins"
                && stored?.password(for: "instagram.com") == "greentea-instagram"
                && sparse?.first?.password(for: "www.instagram.com") == "teainstagram",
            fresh.masked(for: "instagram.com") ?? "nil")
        func titles(strong: Bool, _ recipes: [PasswordRecipe]) -> [String] {
            LoginSuggestions(
                logins: [], origin: "https://instagram.com", offersStrongPassword: strong, fillsCodes: false,
                recipes: recipes, rules: PasswordRules(), pick: { _ in }, generate: { _, _ in }, manage: {}
            ).rows.map(\.title)
        }
        let pair = [PasswordRecipe(name: "First", root: "a-"), PasswordRecipe(name: "Second", root: "b-", sitePart: .name)]
        record(
            "passwords: a new password's list leads with the random ones, then each recipe in order; recipes alone where none is offered",
            titles(strong: true, pair) == ["Use Strong Password", "Strong Password Without Symbols", "First", "Second"]
                && titles(strong: false, pair) == ["First", "Second"] && titles(strong: true, []).first == "Use Strong Password",
            titles(strong: true, pair).joined(separator: ", "))
        let scrambled = PasswordRecipe(root: "tea-", sitePart: .scrambled, letters: 6, key: Data(repeating: 7, count: 32))
        let insta = scrambled.site(for: "www.instagram.com") ?? ""
        let keyless = try? JSONDecoder().decode(
            [PasswordRecipe].self, from: Data(#"[{"root":"tea","sitePart":"scrambled"}]"#.utf8))
        record(
            "passwords: a scrambled site part is stable per key, mixes classes, and is unusable without its key",
            insta.count == 6 && insta == scrambled.site(for: "instagram.com") && insta != scrambled.site(for: "x.com")
                && insta.contains(where: \.isLowercase) && insta.contains(where: \.isUppercase)
                && insta.contains(where: \.isNumber) && keyless?.first?.isUsable == false
                && keyless?.first?.password(for: "x.com") == nil,
            insta)
        // literals from the shipped derivation: accounts already use these passwords
        let pinned = Data((0..<32).map { UInt8($0) })
        let vectors = [
            PasswordRecipe(root: "Tea!", sitePart: .scrambled, letters: 12, key: pinned).password(for: "accounts.google.co.uk"),
            PasswordRecipe(root: "Tea!", sitePart: .scrambled, letters: 8, siteFirst: true, key: pinned).password(for: "www.my-bank.com"),
            PasswordRecipe(root: "Tea!", sitePart: .firstLetters, letters: 4, letterCase: .capitalized).password(for: "login.paypal.com"),
            PasswordRecipe(root: "Tea!", sitePart: .initial, letterCase: .upper).password(for: "www.my-bank.com"),
            PasswordRecipe(root: "Tea!", sitePart: .name).password(for: "accounts.google.co.uk"),
        ].map { $0 ?? "nil" }
        record(
            "passwords: recipe passwords derive byte for byte as they always have",
            vectors == ["Tea!rS98EEzq6inc", "qU3oCR63Tea!", "Tea!Payp", "Tea!M", "Tea!google"],
            vectors.joined(separator: " "))
        let odd = PasswordRules(##"minlength: 8; required: digit; required: [- !"#$&'()*+,.:;<=>?@[^_`{|}~]]; allowed: lower, upper;"##)
        let airFrance = PasswordRules(field: ["min": -1, "max": -1, "rules": ""], host: "www.airfrance.com")
        let fitted = PasswordPage.strongPassword(airFrance)
        record(
            "passwords: Apple's site rules parse, apply to subdomains, and shape the strong password",
            odd.required.count == 2 && odd.problem(with: "abcdefg1;") == nil && odd.problem(with: "abcdefg1é") != nil
                && PasswordRules(field: [:], host: "www.163.com").maxLength == 16
                && fitted.count == 12 && airFrance.problem(with: fitted) == nil,
            fitted)
        let marks = strong.filter { "!#$@".contains($0) }
        let plain = PasswordPage.strongPassword(symbols: false)
        record(
            "passwords: a strong password has one widely accepted symbol inside, or none when asked",
            marks.count == 1 && !"!#$@".contains(strong.first!) && !"!#$@".contains(strong.last!)
                && plain.count == 20 && plain.allSatisfy { $0.isLetter || $0.isNumber },
            strong + " " + plain)
        let wide = String((0..<300).compactMap { UnicodeScalar(0x4E00 + $0).map(Character.init) })
        let typed = PasswordPage.strongPassword(
            PasswordRules("required: lower; required: upper; required: digit; allowed: [\(wide)]"))
        record(
            "passwords: a site naming hundreds of characters still gets a strong password a keyboard types",
            typed.count == 20 && typed.allSatisfy(\.isASCII) && PasswordRules(String(repeating: "minlength: 9;", count: 100)).minLength == 0,
            typed)
        let shaped = PasswordRules(field: ["pattern": "(a|aa)*(a|aa)*b"], host: "x.invalid")
        record(
            "passwords: a field's pattern is kept for the page to test, never run in Artemis",
            shaped.pattern == "(a|aa)*(a|aa)*b" && shaped.namesCharacters
                && shaped.problem(with: String(repeating: "a", count: 40)) == nil)
        record(
            "passwords: a leak lookup reads its count from the range reply, and padding counts 0",
            PwnedPasswords.count(of: "ABC12", in: "0018A45C4D1DEF81644B54AB7F969B88D65:0\r\nABC12:42\r\n") == 42
                && PwnedPasswords.count(of: "0018A45C4D1DEF81644B54AB7F969B88D65", in: "0018A45C4D1DEF81644B54AB7F969B88D65:0") == 0
                && PwnedPasswords.count(of: "FFF", in: "ABC12:42") == 0)
        let unparsed = [
            PwnedPasswords.count(of: "ABC12", in: "<html><body>Sign in to the Wi-Fi</body></html>"),
            PwnedPasswords.count(of: "ABC12", in: "0018A45C4D1DEF81644B54AB7F969B88D65:0\r\nABC12:lots\r\n"),
            PwnedPasswords.count(of: "ABC12", in: ""),
        ]
        record(
            "passwords: a leak-check reply that doesn't parse is a failed check, not 0 leaks",
            unparsed.allSatisfy { $0 == nil }, "\(unparsed)")
        record(
            "passwords: strength rates words and runs below random characters",
            PasswordStrength("greentea-") == .weak && PasswordStrength("password1234") == .weak
                && PasswordStrength(strong) == .strong,
            "\(PasswordStrength.bits("greentea-")) \(PasswordStrength.bits(strong))")
        let rows = PasswordStore.parseCSV("a,\"b,\"\"c\"\"\nd\",e\r\nf,,g\n")
        record("passwords: CSV keeps quoted commas, quotes and line breaks",
               rows.count == 2 && rows[0] == ["a", "b,\"c\"\nd", "e"] && rows[1] == ["f", "", "g"], "\(rows)")
        let board = NSPasteboard(name: .init("Artemis.SelfTest"))
        board.copySecret("hunter2")
        record(
            "passwords: a copied secret is marked concealed and transient for clipboard histories",
            board.string(forType: .string) == "hunter2" && board.types?.contains(.concealed) == true
                && board.types?.contains(.transient) == true,
            "\(board.types ?? [])")

        let store = PasswordStore.shared
        record("passwords: the Keychain index opens", !store.isUnreadable)
        let origin = "https://store.selftest.example"
        let name = "selftest-\(UUID().uuidString.prefix(8))"
        let saved = store.save(origin: origin, username: name, password: "first", in: Profile.defaultID)
        record(
            "passwords: the Keychain keeps a login and its password",
            store.logins.contains { $0.id == saved.id } && store.password(for: saved) == "first",
            store.logins.contains { $0.id == saved.id } ? "" : "not listed after save — Keychain refused the item")
        store.save(origin: origin, username: name, password: "second", in: Profile.defaultID)
        record(
            "passwords: saving the same account replaces its password",
            store.logins.filter { $0.origin == origin && $0.username == name }.count == 1
                && store.password(for: saved) == "second")
        let sibling = store.save(origin: "https://other.selftest.example", username: name, password: "x", in: Profile.defaultID)
        let twin = store.save(origin: "https://www.store.selftest.example", username: name, password: "y", in: Profile.defaultID)
        let ranked = store.matches(for: origin, in: Profile.defaultID)
        record(
            "passwords: exact origin first, then its www. twin, never a sibling subdomain",
            ranked.map(\.id) == [saved.id, twin.id] && !ranked.contains { $0.id == sibling.id },
            ranked.map(\.origin).joined(separator: " "))
        _ = store.password(for: twin)  // reads queue behind the pending writes
        record(
            "passwords: Keychain attributes name no site or user, and an index lists every login",
            Keychain.legacy(Keychain.passwords).isEmpty
                && Keychain.secret(Keychain.passwords, Keychain.index).flatMap {
                    try? JSONDecoder().decode([SavedLogin].self, from: $0)
                }?.contains { $0.id == twin.id } == true)
        record("passwords: another scheme isn't offered", !store.matches(for: "http://store.selftest.example", in: Profile.defaultID).contains { $0.id == saved.id })
        // an index write cut off between its delete and its add leaves only the staged copy
        let service = "\(Keychain.owner) SelfTest", staged = Keychain.index + ".next"
        Keychain.put(service, staged, (try? JSONEncoder().encode([saved])) ?? Data())
        let reopened = PasswordStore.index(service, SavedLogin.self)
        Keychain.put(service, Keychain.index, Data("[]".utf8))
        record(
            "passwords: an index cut off mid-write reopens from its staged copy, which the next save removes",
            reopened?.map(\.id) == [saved.id] && PasswordStore.index(service, SavedLogin.self)?.isEmpty == true
                && Keychain.secret(service, staged) == nil,
            "\(reopened?.count ?? -1) logins")
        Keychain.delete(service, Keychain.index)
        Keychain.put(service, staged, Data("torn".utf8))
        let torn = PasswordStore.index(service, SavedLogin.self)
        Keychain.delete(service, Keychain.index)
        record(
            "passwords: an unreadable copy keeps the store unreadable; with neither, it is a first run",
            torn == nil && PasswordStore.index(service, SavedLogin.self)?.isEmpty == true)
        record("passwords: a save leaves no copy behind", Keychain.secret(Keychain.passwords, staged) == nil)
        store.edit(saved, username: name, password: nil, notes: "fresh")
        store.markUsed(saved)
        store.delete(sibling)
        store.markUsed(sibling)
        store.edit(sibling, username: name, password: nil)
        record(
            "passwords: an older copy of a login reverts no edit and brings back no deleted login",
            store.logins.first { $0.id == saved.id }?.notes == "fresh" && !store.logins.contains { $0.id == sibling.id })

        let csv = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n"
            + ",,login,Import,,,0,https://import.selftest.example/login,\(name),secret,\n"
            + ",,login,Empty,,,0,https://import.selftest.example/,nobody,,\n"
        let first = await store.importCSV(csv, into: Profile.defaultID)
        let again = await store.importCSV(csv, into: Profile.defaultID)
        record(
            "passwords: a Bitwarden export imports by header names",
            first?.added == 1 && first?.skipped == 1 && again?.added == 0 && again?.skipped == 2,
            "first \(String(describing: first)), again \(String(describing: again))")
        record("passwords: an unrecognised CSV is refused", await store.importCSV("a,b\n1,2\n", into: Profile.defaultID) == nil)

        let twice = await store.importCSV(
            "name,url,username,password\nA,https://twice.selftest.example/,\(name),old\nA,https://twice.selftest.example/,\(name),new\n",
            into: Profile.defaultID)
        let stays = store.logins.first { $0.origin == "https://twice.selftest.example" && $0.username == name }
        record(
            "passwords: a second row for a login the same file added is skipped, not kept as one of yours",
            twice?.added == 1 && twice?.kept.isEmpty == true && twice?.skipped == 1 && stays.flatMap { store.password(for: $0) } == "old",
            String(describing: twice))
        if let stays { store.delete(stays) }

        // the person saves, then deletes, a login while an import is writing
        let midOrigin = "https://midway.selftest.example"
        let importing = { (origin: String) in
            PasswordStore.ImportEntry(origin: origin, username: name, password: "imported", code: nil, title: nil, notes: nil, modified: nil)
        }
        let racing = await store.importEntries([importing(midOrigin)], into: Profile.defaultID) { at in
            if at == 0 { Task { store.save(origin: midOrigin, username: name, password: "typed", in: Profile.defaultID) } }
        }
        let twins = store.logins.filter { $0.origin == midOrigin && $0.username == name }.count
        // the first is deleted during its own write, the second before its write
        let deleted = [8443, 7443].map { store.save(origin: "\(midOrigin):\($0)", username: name, password: "typed", in: Profile.defaultID) }
        _ = await store.importEntries(deleted.map { importing($0.origin) }, into: Profile.defaultID) { at in
            if at == 0 { Task { for login in deleted { store.delete(login) } } }
        }
        let orphaned = deleted.contains { Keychain.secret(Keychain.passwords, $0.id.uuidString) != nil }
        let readded = deleted.filter { gone in store.logins.contains { $0.origin == gone.origin && $0.username == name } }.count
        for login in store.logins where login.origin.hasPrefix(midOrigin) && login.username == name { store.delete(login) }
        record(
            "passwords: a login saved during an import isn't doubled, and one deleted is added again, not written back under its old id",
            twins == 1 && racing?.kept.count == 1 && racing?.added == 0 && !orphaned && readded == 2,
            "\(twins) logins, \(String(describing: racing)), orphaned \(orphaned), re-added \(readded)")

        // the person renames the login an import is writing over
        let renameOrigin = "https://renamed.selftest.example"
        let renamed = store.save(origin: renameOrigin, username: name, password: "typed", in: Profile.defaultID)
        let renaming = await store.importEntries([importing(renameOrigin)], into: Profile.defaultID, replacing: true) { at in
            if at == 0 { Task { store.edit(renamed, username: "\(name)-renamed", password: nil) } }
        }
        let afterRename = store.logins.filter { $0.origin == renameOrigin }
        let renamedSecret = Keychain.secret(Keychain.passwords, renamed.id.uuidString).map { String(decoding: $0, as: UTF8.self) }
        for login in afterRename { store.delete(login) }
        record(
            "passwords: a login renamed while an import writes over it takes the write as an update, with no second login",
            afterRename.map(\.id) == [renamed.id] && afterRename.first?.username == "\(name)-renamed"
                && renamedSecret == "imported" && renaming?.updated == 1 && renaming?.added == 0,
            "\(afterRename.map { "\($0.username)" }), secret \(renamedSecret ?? "none"), \(String(describing: renaming))")

        // RFC 6238 appendix B, and the shapes a setup key arrives in
        let rfc = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        let at59 = Date(timeIntervalSince1970: 59)
        record(
            "codes: RFC 6238 vectors for SHA-1 and SHA-256",
            OneTimeCode("otpauth://totp/Ex:fin?secret=\(rfc)&digits=8")?.code(at: at59) == "94287082"
                && OneTimeCode("otpauth://totp/x?secret=\(rfc)&digits=8")?.code(at: Date(timeIntervalSince1970: 1_111_111_109))
                    == "07081804"
                && OneTimeCode("otpauth://totp/x?secret=\(rfc)GEZDGNBVGY3TQOJQGEZA&digits=8&algorithm=sha256")?
                    .code(at: at59) == "46119246")
        record(
            "codes: a bare key in any case and spacing; hotp links and junk are refused",
            OneTimeCode("gezd gnbv gy3t qojq gezd gnbv gy3t qojq")?.code(at: at59) == "287082"
                && OneTimeCode("gezd gnbv gy3t qojq gezd gnbv gy3t qojq")?.secondsLeft(at: at59) == 1
                && OneTimeCode("otpauth://hotp/x?secret=\(rfc)") == nil && OneTimeCode("not a key!") == nil
                && OneTimeCode("") == nil)

        if let login = store.logins.first(where: { $0.username == name && $0.origin.hasPrefix("https://import.") }) {
            store.setOneTimeCode(OneTimeCode(rfc), for: login)
            store.edit(login, username: name, password: nil, notes: "kept")
            let offered = store.codeMatches(for: "https://auth.selftest.example", in: Profile.defaultID).contains { $0.id == login.id }
            record(
                "codes: kept beside the password, survive an edit, offered across the site's subdomains",
                store.oneTimeCode(for: login)?.setup == rfc && offered
                    && store.codeMatches(for: "https://elsewhere.example", in: Profile.defaultID).isEmpty
                    && store.codeMatches(for: "http://auth.selftest.example", in: Profile.defaultID).isEmpty)
            store.setOneTimeCode(nil, for: login)
            _ = store.password(for: login)
            record(
                "codes: removing one deletes its item",
                store.oneTimeCode(for: login) == nil && Keychain.secret(Keychain.passwords, Keychain.code(login.id)) == nil)
        } else {
            record("codes: kept beside the password, survive an edit, offered across the site's subdomains", false, "no imported login")
        }
        let apple = "Title,URL,Username,Password,Notes,OTPAuth\n"
            + "Codes,https://codes.selftest.example/,\(name),pw,,otpauth://totp/Codes:\(name)?secret=\(rfc)&issuer=Codes\n"
        let fromApple = await store.importCSV(apple, into: Profile.defaultID)
        let coded = store.logins.first { $0.origin == "https://codes.selftest.example" && $0.username == name }
        record(
            "codes: an Apple Passwords export brings its verification codes",
            fromApple?.added == 1 && coded.flatMap(store.oneTimeCode(for:))?.code(at: at59) == "287082",
            "\(String(describing: fromApple))")
        if let coded {
            let codeAccount = Keychain.code(coded.id)
            store.delete(coded)
            _ = store.password(for: coded)
            record("codes: deleting a login deletes its code", Keychain.secret(Keychain.passwords, codeAccount) == nil)
        }
        for login in store.logins where login.username == name { store.delete(login) }
        record(
            "passwords: deleting removes the item",
            !store.logins.contains { $0.username == name } && store.password(for: saved) == nil)

        let rp = "passkey.selftest.example"
        let handle = Data(name.utf8).base64URL
        func passkey(_ id: String) -> SavedPasskey {
            SavedPasskey(
                id: id, rpID: rp, userHandle: handle, userName: name, displayName: "", created: Date(), enclave: false)
        }
        let older = passkey("selftest-a-\(name)"), newer = passkey("selftest-b-\(name)")
        let addedOlder = store.add(older, key: Data([1]))
        let addedNewer = store.add(newer, key: Data([2]))
        record(
            "passkeys: a new credential for the same account replaces the old once it is kept",
            addedOlder && addedNewer && store.passkeys.filter { $0.rpID == rp }.map(\.id) == [newer.id]
                && store.passkeyKey(newer) == Data([2]) && store.passkeyKey(older) == nil)
        store.delete(newer)
        record("passkeys: deleting removes the key", store.passkeyKey(newer) == nil && !store.passkeys.contains { $0.rpID == rp })

        let scratch = Profile(name: "SelfTest Passwords", icon: "key.fill")
        BrowserCore.shared.profiles.append(scratch)
        defer { BrowserCore.shared.profiles.removeAll { $0.id == scratch.id } }
        let elsewhere = scratch.id
        let orphan = store.save(origin: origin, username: name + "-orphan", password: "o", in: UUID())
        record(
            "passwords: a login tagged with a profile that's gone shows in the default one",
            store.logins(in: Profile.defaultID).contains { $0.id == orphan.id })
        store.delete(orphan)
        let work = store.save(origin: origin, username: name, password: "work", in: elsewhere)
        let workKey = passkey("selftest-w-\(name)")
        var tagged = workKey
        tagged.profileID = elsewhere
        let keptWorkKey = store.add(tagged, key: Data([3]))
        record(
            "passwords: each profile keeps its own logins and passkeys",
            store.matches(for: origin, in: elsewhere).map(\.id) == [work.id]
                && !store.matches(for: origin, in: Profile.defaultID).contains { $0.id == work.id }
                && keptWorkKey && store.passkeys(in: elsewhere).map(\.id) == [workKey.id]
                && !store.passkeys(in: Profile.defaultID).contains { $0.id == workKey.id })
        let warnsOfBoth = ProfileDeletion.detail(scratch, in: manager)
        store.deleteAll(in: elsewhere)
        record(
            "passwords: deleting a profile deletes its logins and passkeys",
            store.logins(in: elsewhere).isEmpty && store.password(for: work) == nil
                && store.passkeys(in: elsewhere).isEmpty && store.passkeyKey(tagged) == nil)
        _ = store.add(tagged, key: Data([3]))
        let warnsOfKey = ProfileDeletion.detail(scratch, in: manager)
        store.delete(tagged)
        record(
            "passwords: the delete-profile warning counts saved passwords and passkeys apart",
            warnsOfBoth.contains(" So are 1 saved password and 1 passkey.") && warnsOfKey.contains(" So is 1 passkey."),
            "\(warnsOfBoth) | \(warnsOfKey)")

        let spare = PasswordRecipe(name: "Selftest Spare", root: "spare-")
        let partly = [[], [elsewhere]].map { unread in
            PasswordStore(loaded: ([], [], ([spare], Set(unread))), profileExists: { _ in true }).hasUnreadableRecipes
        }
        record("passwords: one profile's unreadable recipes keep every recipe from being exported", partly == [false, true], "\(partly)")

        let gated = PasswordRecipe(name: "Selftest Gate", root: "gate-")
        store.save(gated)
        func gets(_ origin: String, under top: String? = nil) -> Bool {
            store.recipes(for: origin, under: top ?? origin, in: Profile.defaultID).contains { $0.id == gated.id }
        }
        record(
            "passwords: recipes reach https and loopback http only, and only under a secure top document",
            gets("https://shop.selftest.example") && gets("http://localhost:8080") && gets("http://127.0.0.1")
                && !gets("http://shop.selftest.example") && !gets("http://localhost.selftest.example")
                && !gets("https://shop.selftest.example", under: "http://shop.selftest.example"),
            "https \(gets("https://shop.selftest.example")) http \(gets("http://shop.selftest.example"))")
        store.recipeFilled(on: "www.paypal.com", in: Profile.defaultID)
        let aped = ["pay-pal.com", "paypal.ws", "login.paypal.co.ve"]
        let named = aped.map { store.offer([gated], on: $0, in: Profile.defaultID) }
        let own = store.offer([gated], on: "www.paypal.com", in: Profile.defaultID)
        let unrelated = store.offer([gated], on: "selftest.example", in: Profile.defaultID)
        record(
            "passwords: a site imitating one a recipe was filled on is named and offered no recipe; the site itself keeps it",
            named.allSatisfy { $0.recipes.isEmpty && $0.lookalike == "paypal.com" }
                && own.recipes.count == 1 && own.lookalike == nil && unrelated.recipes.count == 1 && unrelated.lookalike == nil,
            zip(aped, named).map { "\($0)=\($1.lookalike ?? "nil")/\($1.recipes.count)" }.joined(separator: " "))
        UserDefaults.standard.removeObject(forKey: "passwordRecipeSites." + Profile.defaultID.uuidString)
        store.delete(gated)
        let bank = store.save(origin: "https://artemisbank.com", username: "selftest-lookalike", password: "x", in: Profile.defaultID)
        let fakes = [
            "artemisbank.co.uk", "login.artemis-bank.com", "artemlsbank.com", "artemisbank5.com", "artemisbnk.com",
            "artemisbank.com.evil.example", "artemisbank-com-login.example",
        ]
        let warned = fakes.map { store.lookalike(of: $0, in: Profile.defaultID) ?? "nil" }
        let genuine = ["www.artemisbank.com", "login.artemisbank.com", "artemis.com", "example.org", "localhost"]
        record(
            "passwords: a site imitating a saved login's is named as a lookalike; the site itself and others aren't",
            warned.allSatisfy { $0 == "artemisbank.com" }
                && genuine.allSatisfy { store.lookalike(of: $0, in: Profile.defaultID) == nil }
                && store.lookalike(of: "artemis-bank.com", in: UUID()) == nil,
            zip(fakes, warned).map { "\($0)=\($1)" }.joined(separator: " "))
        store.delete(bank)
    }

    // MARK: - Autofill

    /// a store on a scratch file whose card numbers live in memory, standing in for the shared one and its
    /// owner check until `restore`
    static func scratchAutofill() -> (store: AutofillStore, restore: () -> Void) {
        final class Numbers: @unchecked Sendable { var items: [String: Data] = [:] }
        let numbers = Numbers()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("autofill-selftest-\(UUID().uuidString).json")
        let store = AutofillStore(
            file: file,
            vault: CardVault(
                put: { numbers.items[$0] = $1; return true }, read: { numbers.items[$0] },
                delete: { numbers.items[$0] = nil }))
        let (real, check, unlockedAt) = (AutofillStore.shared, OwnerUnlock.check, OwnerUnlock.unlockedAt)
        let keys = [AutofillStore.fillAddressesKey, AutofillStore.fillCardsKey, AutofillStore.offerToSaveKey]
        let policies = [OwnerUnlock.Kind.cards.key, OwnerUnlock.Kind.addresses.key]
        let flags = (keys + policies).map { UserDefaults.standard.object(forKey: $0) }
        for key in keys { UserDefaults.standard.set(true, forKey: key) }
        UserDefaults.standard.set(UnlockPolicy.everyTime.rawValue, forKey: OwnerUnlock.Kind.cards.key)
        UserDefaults.standard.set(UnlockPolicy.never.rawValue, forKey: OwnerUnlock.Kind.addresses.key)
        AutofillStore.shared = store
        return (store, {
            AutofillStore.shared = real
            (OwnerUnlock.check, OwnerUnlock.unlockedAt) = (check, unlockedAt)
            for (key, flag) in zip(keys + policies, flags) { UserDefaults.standard.set(flag, forKey: key) }
            // drains the writes still queued, so none lands after the removal
            store.saveNow(keepsBackup: false)
            try? FileManager.default.removeItem(at: file)
        })
    }

    static func loadAutofill(_ tab: BrowserTab, _ html: String, at base: String = "https://shop.autofill.example/") async {
        tab.webView.loadHTMLString(html, baseURL: URL(string: base))
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            if !tab.webView.isLoading { break }
        }
    }

    /// each classified field by id: its type, section and whether the section is offered
    static func autofillFields(_ tab: BrowserTab, in frame: WKFrameInfo? = nil) async
        -> [String: (type: String, section: Int, live: Bool)]
    {
        let list = try? await tab.webView.callAsyncJavaScript(
            "return __artemisAutofill.fields()", in: frame, contentWorld: AutofillPage.world) as? [[String: Any]]
        var out: [String: (type: String, section: Int, live: Bool)] = [:]
        for f in list ?? [] {
            guard let key = f["key"] as? String, let type = f["type"] as? String else { continue }
            out[key] = (type, f["section"] as? Int ?? -1, f["live"] as? Bool == true)
        }
        return out
    }

    static let autofillCardForm: String = {
        let months = (1...12).map { String(format: "<option value=%02d>%d</option>", $0, $0) }.joined()
        let years = (2026...2040).map { "<option>\($0)</option>" }.joined()
        return """
            <html><body><form onsubmit="event.preventDefault()">
            <label>Name on card <input id=cn></label>
            <label for=p1>Card number</label><input id=p1 maxlength=4><input id=p2 maxlength=4><input id=p3 type=tel maxlength=4><input id=p4 maxlength=4>
            <label for=em>Expiry</label><select id=em><option value="">Month</option>\(months)</select><select id=ey><option value="">Year</option>\(years)</select>
            <label for=cvc>CVC</label><input id=cvc maxlength=4>
            </form>
            <form><input id=num2 autocomplete=cc-number><input id=exp placeholder="MM / YY"></form>
            </body></html>
            """
    }()

    static let autofillAddressForm = """
        <html><body><form onsubmit="event.preventDefault()">
        <input id=given autocomplete=given-name><input id=family autocomplete=family-name>
        <input id=line1 autocomplete=address-line1><input id=line2 autocomplete=address-line2>
        <input id=city autocomplete=address-level2>
        <select id=region autocomplete=address-level1><option value="">State</option><option value=CA>California</option><option value=NY>New York</option></select>
        <input id=postal autocomplete=postal-code>
        <select id=country autocomplete=country><option value="">Country</option><option value=DE>Germany</option><option value=US>United States</option></select>
        <input id=tel autocomplete=tel><input id=email autocomplete=email>
        <input id=trap autocomplete=email style="position:absolute;left:-9999px">
        <button id=send>Send</button></form><script>window.seen = [];
        window.changes = 0;
        new MutationObserver(m => changes += m.length)
          .observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
        for (const t of ["input", "change"]) document.addEventListener(t, e =>
          seen.push(t + ":" + e.target.id + "=" + e.target.value + (e.inputType ? "/" + e.inputType : "")), true);
        </script></body></html>
        """

    /// serves `html` for every request on 127.0.0.1, which needs no Local Network access, until its socket closes;
    /// `status` is the status line's end, and any header lines after it
    nonisolated static func serveLoopback(
        _ html: String, type: String = "text/html; charset=utf-8", status: String = "200 OK",
        seen: (@Sendable (String) -> Void)? = nil, trickle: TimeInterval? = nil
    ) -> (socket: Int32, port: UInt16)? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        // on the listener, so each accepted socket has it from birth: a cancelled load must not end the app with SIGPIPE
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard bound, listen(fd, 8) == 0 else {
            close(fd)
            return nil
        }
        let reply = Data(
            ("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(html.utf8.count)\r\n"
                + "Connection: close\r\n\r\n" + html).utf8)
        // a client per thread: WebKit's preconnected sockets may never send, and would hold up the rest
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                Thread.detachNewThread {
                    var request = [UInt8](repeating: 0, count: 4096)
                    let n = read(client, &request, request.count)
                    if n > 0 {
                        seen?(String(decoding: request.prefix(n).prefix { $0 != 13 }, as: UTF8.self))
                        // `trickle` holds back the second half of the body that long
                        let first = trickle == nil ? reply.count : reply.count - html.utf8.count / 2
                        _ = reply.withUnsafeBytes { write(client, $0.baseAddress, first) }
                        if let trickle {
                            Thread.sleep(forTimeInterval: trickle)
                            _ = reply.withUnsafeBytes { write(client, $0.baseAddress! + first, reply.count - first) }
                        }
                    }
                    close(client)
                }
            }
        }
        return (fd, UInt16(bigEndian: address.sin_port))
    }
}
#endif
