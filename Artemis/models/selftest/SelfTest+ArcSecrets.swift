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
    /// what Arc sealed, and the picker that decides how much of it moves. the key is
    /// supplied, so the unsealing is tested without touching the keychain
    static func testArcSecrets(manager: TabManager) {
        // Chromium's shape: PBKDF2("saltysalt", 1003) of a keychain passphrase,
        // AES-128-CBC under an all-spaces IV, behind a "v10" marker
        let key = Data((0..<16).map { UInt8($0 &* 7 &+ 3) })
        func seal(_ plain: Data) -> Data {
            var out = [UInt8](repeating: 0, count: plain.count + kCCBlockSizeAES128)
            var written = 0
            let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
            _ = plain.withUnsafeBytes { input in
                key.withUnsafeBytes { keyBytes in
                    CCCrypt(
                        CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES128),
                        CCOptions(kCCOptionPKCS7Padding), keyBytes.baseAddress, kCCKeySizeAES128,
                        iv, input.baseAddress, plain.count, &out, out.count, &written)
                }
            }
            return Data("v10".utf8) + Data(out.prefix(written))
        }

        let secret = "session=abc123; ünicode ✓"
        let unsealed = try? BrowserKeychain.decrypt(seal(Data(secret.utf8)), key: key)
        record("arc: a sealed value comes back", unsealed == secret, unsealed ?? "nothing")

        // current Chromium puts a SHA-256 of the cookie's domain in front of the
        // value; it is not part of the value
        let host = "www.example.com"
        let prefixed = Data(SHA256.hash(data: Data(host.utf8))) + Data(secret.utf8)
        let stripped = try? BrowserKeychain.decrypt(seal(prefixed), key: key, host: host)
        record("arc: the domain hash in front of a cookie is dropped", stripped == secret,
            stripped ?? "nothing")
        let keptForLogins = try? BrowserKeychain.decrypt(seal(Data(secret.utf8)), key: key, host: host)
        record("arc: a value with no hash in front survives whole", keptForLogins == secret)

        // a cookie stored as `name=` decrypts to the host hash and nothing else
        let empty = try? BrowserKeychain.decrypt(
            seal(Data(SHA256.hash(data: Data(host.utf8)))), key: key, host: host)
        record("arc: a cookie with an empty value still comes across", empty == "", empty ?? "nil")

        record(
            "arc: the wrong key unseals nothing",
            (try? BrowserKeychain.decrypt(seal(Data(secret.utf8)), key: Data(repeating: 9, count: 16)))
                == nil)
        record(
            "arc: an unsealed value is taken as it is",
            (try? BrowserKeychain.decrypt(Data("plain".utf8), key: key)) == "plain")

        // the password file: Chrome's export shape, which every manager reads
        let csv = PasswordStore.csv([
            (name: "ex,ample", url: "https://ex.example/", username: "fin", password: "a\"b,c", code: "")
        ])
        record(
            "arc: the password file quotes what would break it",
            csv.contains("\"ex,ample\"") && csv.contains("\"a\"\"b,c\"")
                && csv.hasPrefix("name,url,username,password"),
            csv.split(separator: "\n").last.map(String.init) ?? "")

        // the picker itself: what it offers, and that it takes nothing on its own
        func arc(history: Int, cookies: Int, logins: Int, locked: Set<Locked> = []) -> ImportModel {
            let folder = URL(fileURLWithPath: "/tmp")
            let browser = ImportedBrowser(
                name: "Arc", bundleID: ArcImport.bundleID, family: .arc, root: folder,
                profiles: [
                    ImportedProfile(
                        id: UUID(), key: "Default", name: "Default", isDefault: true, folder: folder,
                        history: .chromium(folder), cookies: [.chromium(folder)], logins: .chromium([folder]),
                        historyCount: history, cookieCount: cookies, loginCount: logins, locked: locked)
                ], keychain: ArcImport.keychain)
            let model = ImportModel(browsers: [browser])
            model.choose(browser)
            return model
        }
        let model = arc(history: 10, cookies: 20, logins: 3)
        record("arc: passwords are never taken unasked", !model.selection.contains(.passwords))
        // a row the sheet hides must not stay ticked underneath it
        let nothing = arc(history: 0, cookies: 0, logins: 2)
        record(
            "arc: an empty category is never silently selected",
            nothing.taking.isDisjoint(with: [.cookies, .history]) && !nothing.needsKey)
        record("arc: cookies and history are offered by default", model.taking.isSuperset(of: [.cookies, .history]))
        record("arc: the keychain is only needed for what it protects", model.needsKey)
        let sealed = arc(history: 0, cookies: 0, logins: 0, locked: [.spaces])
        record(
            "arc: a part sealed with the key is offered, and asks for the key",
            sealed.taking == [.spaces] && sealed.needsKey, "\(sealed.taking)")
        model.selection = []
        record("arc: nothing selected, nothing to do", !model.canImport && !model.needsKey)

        let hosting = NSHostingView(
            rootView: ImportSheet(model: arc(history: 10, cookies: 20, logins: 3))
                .environment(manager)
                .environment(TooltipState()))
        hosting.frame = NSRect(x: 0, y: 0, width: 420, height: 620)
        hosting.layoutSubtreeIfNeeded()
        record(
            "arc: the picker builds and lays out",
            hosting.fittingSize.width > 0 && hosting.fittingSize.height > 0,
            "\(Int(hosting.fittingSize.height)) pt")
    }
}
#endif
