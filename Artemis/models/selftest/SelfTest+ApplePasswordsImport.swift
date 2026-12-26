// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import CryptoKit
import SwiftUI

extension SelfTest {
    /// a CXF 1.0 file of `items` under one account
    private static func cxfFile(_ items: [[String: Any]]) -> Data {
        let root: [String: Any] = ["version": ["major": 1, "minor": 0], "accounts": [["id": "acct", "items": items]]]
        return (try? JSONSerialization.data(withJSONObject: root)) ?? Data()
    }

    private static func cxfPasskey(_ id: String, rp: String, handle: String, key: P256.Signing.PrivateKey) -> [String: Any] {
        [
            "type": "passkey", "credentialId": Data(id.utf8).base64URL, "rpId": rp, "username": "octocat",
            "userHandle": Data(handle.utf8).base64URL, "key": key.derRepresentation.base64URL,
        ]
    }

    /// a ZIP of `files` made with `ditto` in `work`; nil when `ditto` fails
    static func zipped(_ files: [String: Data], in work: URL, name: String) -> URL? {
        let source = work.appending(path: name + "-src")
        try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for (path, data) in files { try? data.write(to: source.appending(path: path)) }
        let zip = work.appending(path: name + ".zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--norsrc", source.path, zip.path]
        guard (try? ditto.run()) != nil else { return nil }
        ditto.waitUntilExit()
        try? FileManager.default.removeItem(at: source)
        return ditto.terminationStatus == 0 ? zip : nil
    }

    static func testApplePasswordsImport() async {
        let store = PasswordStore.shared
        let (autofill, restoreAutofill) = scratchAutofill()
        defer { restoreAutofill() }
        let scratch = Profile(name: "SelfTest Apple Passwords", icon: "key.fill")
        BrowserCore.shared.profiles.append(scratch)
        defer {
            store.deleteAll(in: scratch.id)
            BrowserCore.shared.profiles.removeAll { $0.id == scratch.id }
        }
        let work = FileManager.default.temporaryDirectory.appending(path: "apple-pw-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let profile = scratch.id
        func run(_ data: Data) async -> ApplePasswordsImport.Report? {
            guard let parsed = try? ApplePasswordsImport.parse(data, into: profile) else { return nil }
            return try? await ApplePasswordsImport.apply(parsed, into: profile, autofill: autofill)
        }
        func failure(_ data: Data) -> ApplePasswordsImport.Failure? {
            do {
                _ = try ApplePasswordsImport.parse(data, into: profile)
                return nil
            } catch {
                return error as? ApplePasswordsImport.Failure
            }
        }
        func login(_ origin: String) -> SavedLogin? { store.logins(in: profile).first { $0.origin == origin } }
        let rfc = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        let at59 = Date(timeIntervalSince1970: 59)

        let expectedNote = "Line 1, with comma\nLine 2 \"quoted\"\nRecovery: 1234"
        let csv = "\u{FEFF}\"Title\",\"URL\",\"Username\",\"Password\",\"Notes\",\"OTPAuth\"\r\n"
            + "\"Apple Test Vault\",\"https://primary.applecsv.example/login, https://alt.applecsv.example/signin\","
            + "\"alice@example.com\",\"s3cr3t!\",\"Line 1, with comma\r\nLine 2 \"\"quoted\"\"\r\nRecovery: 1234\","
            + "\"otpauth://totp/Vault:alice?secret=\(rfc)&digits=6&period=30\"\r\n"
        let csvFirst = await run(Data(csv.utf8))
        let csvAgain = await run(Data(csv.utf8))
        let primary = login("https://primary.applecsv.example"), secondary = login("https://alt.applecsv.example")
        record(
            "apple passwords csv: BOM, title, multi-line quoted notes, multiple URLs and codes; a re-import changes nothing",
            csvFirst?.counts.added == 2 && csvFirst?.counts.skipped == 0
                && csvAgain?.counts.added == 0 && csvAgain?.counts.updated == 0 && csvAgain?.counts.skipped == 2
                && csvAgain?.counts.kept.isEmpty == true
                && primary?.title == "Apple Test Vault" && secondary?.title == "Apple Test Vault"
                && primary?.notes == expectedNote && secondary?.notes == expectedNote
                && primary.flatMap(store.oneTimeCode(for:))?.code(at: at59) == "287082"
                && secondary.flatMap(store.oneTimeCode(for:))?.code(at: at59) == "287082",
            "first=\(String(describing: csvFirst)) again=\(String(describing: csvAgain))")

        let pk = P256.Signing.PrivateKey()
        let credID = Data("selftest-cxf-cred-id".utf8).base64URL
        let cxf = cxfFile([
            [
                "id": "item-login", "title": "Code Host", "scope": ["urls": ["https://git.cxf.example/login"]],
                "credentials": [
                    [
                        "type": "basic-auth", "username": ["fieldType": "string", "value": "octocat"],
                        "password": ["fieldType": "concealed-string", "value": "gh-secret"],
                    ],
                    ["type": "totp", "secret": rfc, "period": 30, "digits": 6, "algorithm": "sha1", "issuer": "Code Host"],
                    ["type": "note", "content": ["fieldType": "string", "value": "Backup note line 1\nLine 2"]],
                ],
            ],
            [
                "id": "item-passkey", "title": "Passkey Site",
                "credentials": [cxfPasskey("selftest-cxf-cred-id", rp: "passkey.cxf.example", handle: "selftest-cxf-user", key: pk)],
            ],
            [
                "id": "item-bad-passkey",
                "credentials": [
                    [
                        "type": "passkey", "credentialId": Data("bad-key-cred".utf8).base64URL, "rpId": "badkey.cxf.example",
                        "userHandle": Data("u".utf8).base64URL, "key": Data("not-a-p256-key".utf8).base64URL,
                    ]
                ],
            ],
            [
                "id": "item-card", "title": "Personal Visa",
                "credentials": [
                    [
                        "type": "credit-card", "number": "4111 1111 1111 1111", "fullName": "Ada Lovelace",
                        "expiryDate": "2029-12", "verificationNumber": "123",
                    ]
                ],
            ],
            ["id": "item-note-only", "credentials": [["type": "note", "content": ["value": "Door code 4242"]]]],
        ])
        let cxfFirst = await run(cxf)
        let cxfAgain = await run(cxf)
        let cxfLogin = login("https://git.cxf.example")
        let imported = store.passkeys(in: profile).first { $0.id == credID }
        let signs: Bool = {
            guard let imported, let blob = store.passkeyKey(imported) else { return false }
            let auth = Passkeys.authenticatorData(rpID: imported.rpID, verified: true)
            let client = Passkeys.clientDataJSON(type: "webauthn.get", challenge: "abc", origin: "https://passkey.cxf.example")
            guard let sig = try? Passkeys.sign(authData: auth, clientData: client, blob: blob, enclave: imported.enclave),
                let parsed = try? P256.Signing.ECDSASignature(derRepresentation: sig)
            else { return false }
            return pk.publicKey.isValidSignature(parsed, for: auth + Data(SHA256.hash(data: client)))
        }()
        let card = autofill.cards(in: profile).first { $0.last4 == "1111" }
        record(
            "apple passwords cxf: a login with its code and note, a passkey that signs, and a card; a re-import changes nothing",
            cxfFirst?.counts.added == 1 && cxfFirst?.passkeys.count == 1 && cxfFirst?.cards.count == 1 && cxfFirst?.counts.skipped == 2
                && cxfAgain?.counts.added == 0 && cxfAgain?.counts.updated == 0 && cxfAgain?.passkeys.count == 0
                && cxfAgain?.cards.count == 0 && cxfAgain?.counts.skipped == 5 && cxfAgain?.keptPasskeys.isEmpty == true
                && cxfLogin?.title == "Code Host" && cxfLogin?.notes == "Backup note line 1\nLine 2"
                && cxfLogin.flatMap(store.oneTimeCode(for:))?.code(at: at59) == "287082" && signs
                && card?.holder == "Ada Lovelace" && card?.expiryMonth == 12 && card?.expiryYear == 2029
                && card.flatMap(autofill.number(for:)) == "4111111111111111",
            "first=\(String(describing: cxfFirst)) again=\(String(describing: cxfAgain)) signs=\(signs)")

        record(
            "apple passwords: malformed JSON, JSON that isn't CXF, a CSV without columns and an oversized file are refused",
            failure(Data("{not json".utf8)) == .unrecognised && failure(Data("{\"history\":[]}".utf8)) == .unrecognised
                && failure(Data("a,b\n1,2\n".utf8)) == .noColumns
                && failure(Data(count: ApplePasswordsImport.maxBytes + 1)) == .tooLarge)

        let exports = { Set((try? FileManager.default.contentsOfDirectory(atPath: SafariImport.exports.path)) ?? []) }
        let unpackedBefore = exports()
        let zipCSV = "Title,URL,Username,Password,Notes,OTPAuth\nZipSite,https://zip.apple.example/,zipuser,zippw,From zip,\n"
        let zip = zipped(
            ["Passwords.csv": Data(zipCSV.utf8), "History.json": Data("{\"history\":[]}".utf8)], in: work, name: "export")
        let zipReport: ApplePasswordsImport.Report? = await {
            guard let zip, let parsed = try? await ApplePasswordsImport.read(zip, into: profile) else { return nil }
            return try? await ApplePasswordsImport.apply(parsed, into: profile, autofill: autofill)
        }()
        let zipLogin = login("https://zip.apple.example")
        record(
            "apple passwords zip: Passwords.csv imports, the history JSON beside it is passed over",
            zipReport?.counts.added == 1 && zipLogin?.title == "ZipSite" && zipLogin?.notes == "From zip",
            "report=\(String(describing: zipReport))")

        // a ZIP whose directory understates what it unpacks to, and one with too many members
        var bomb = zipped(["Passwords.csv": Data(count: ApplePasswordsImport.maxBytes + 1024)], in: work, name: "bomb")
            .flatMap { try? Data(contentsOf: $0) }
        if var data = bomb {
            var at = data.startIndex
            while let found = data[at...].firstRange(of: Data([0x50, 0x4B, 0x01, 0x02])) {
                data.replaceSubrange(found.lowerBound + 24..<found.lowerBound + 28, with: [10, 0, 0, 0])
                at = found.upperBound
            }
            bomb = data
        }
        let lying = work.appending(path: "lying.zip")
        let wrote = (try? bomb?.write(to: lying)) != nil
        let crowd = zipped(
            Dictionary(uniqueKeysWithValues: (0...ApplePasswordsImport.maxMembers).map { ("\($0).txt", Data("x".utf8)) }), in: work,
            name: "crowd")
        func refusal(_ zip: URL?) async -> ApplePasswordsImport.Failure? {
            guard let zip else { return nil }
            do {
                _ = try await ApplePasswordsImport.read(zip, into: profile)
                return nil
            } catch {
                return error as? ApplePasswordsImport.Failure
            }
        }
        let lyingRefused = wrote ? await refusal(lying) : nil
        let crowdRefused = await refusal(crowd)
        let leftBehind = exports().subtracting(unpackedBefore)
        record(
            "apple passwords zip: caps count the bytes and members on disk, and the unpacked folder goes on success and failure",
            lyingRefused == .tooLarge && crowdRefused == .unrecognised && leftBehind.isEmpty,
            "lying=\(String(describing: lyingRefused)) crowd=\(String(describing: crowdRefused)) left=\(leftBehind.count)")

        var attachments = [String: Data](uniqueKeysWithValues: (0..<300).map { ("\($0).bin", Data([0])) })
        attachments["Passwords.csv"] = Data(zipCSV.utf8)
        let attached = zipped(attachments, in: work, name: "attached")
        let brought: Int? = await {
            guard let attached else { return nil }
            return (try? await ApplePasswordsImport.read(attached, into: profile))?.logins.count
        }()
        record("apple passwords zip: an export with hundreds of small files beside its logins still reads", brought == 1, "\(String(describing: brought))")

        // hostile numbers, depth, sizes and bounds
        let deep = Data(("{\"items\":" + String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000) + "}").utf8)
        var nested: [String: Any] = ["items": [["id": "deep-item", "credentials": [["type": "note"]]]]]
        for _ in 0..<64 { nested = ["subCollections": [nested]] }
        let deepCollections = (try? JSONSerialization.data(withJSONObject: ["collections": [nested]])) ?? Data()
        let hostile = cxfFile([
            [
                "id": "huge-numbers", "creationAt": 1e300, "modifiedAt": -1e300,
                "scope": ["urls": ["https://numbers.hostile.example"]],
                "credentials": [
                    ["type": "basic-auth", "username": "n", "password": "pw"],
                    ["type": "totp", "secret": rfc, "digits": 1e300, "period": true],
                ],
            ],
            [
                "id": "cards",
                "credentials": [
                    ["type": "credit-card", "number": "4111111111111111", "expiryDate": "1e300-12"],
                    ["type": "credit-card", "number": "٤١١١١١١١١١١١١١١١", "expiryDate": "2030-01"],
                    ["type": "credit-card", "number": "4111111111111111", "expiryMonth": 1e300, "expiryYear": 2030],
                ],
            ],
            [
                "id": "passkeys",
                "credentials": [
                    cxfPasskey(String(repeating: "i", count: 1024), rp: "long-id.hostile.example", handle: "h", key: pk),
                    cxfPasskey("long-handle", rp: "handle.hostile.example", handle: String(repeating: "h", count: 65), key: pk),
                    cxfPasskey("localhost", rp: "localhost", handle: "h", key: pk),
                    cxfPasskey("ip", rp: "192.168.0.1", handle: "h", key: pk),
                    cxfPasskey("suffix", rp: "co.uk", handle: "h", key: pk),
                    cxfPasskey("path", rp: "evil.example/login", handle: "h", key: pk),
                ],
            ],
        ])
        let hostileReport = await run(hostile)
        let numbers = login("https://numbers.hostile.example")
        let bigField = "url,password\nhttps://big.hostile.example,\(String(repeating: "x", count: 70_000))\n"
            + "https://small.hostile.example,pw\n"
        let bigReport = await run(Data(bigField.utf8))
        let unterminated = await run(Data(("url,password\nhttps://open.hostile.example,\"pw\n" + String(repeating: "a,b\n", count: 20_000)).utf8))
        record(
            "apple passwords: a hostile file imports what is sound and nothing else, without crashing",
            (try? ApplePasswordsImport.parse(deep, into: profile))?.logins.isEmpty != false
                && (try? ApplePasswordsImport.parse(deepCollections, into: profile))?.counted.skipped == 0
                && hostileReport?.counts.added == 1 && numbers.map { store.oneTimeCode(for: $0) == nil } == true
                && hostileReport?.cards.count == 0 && hostileReport?.passkeys.count == 0 && hostileReport?.counts.skipped == 9
                && bigReport?.counts.added == 1 && bigReport?.counts.skipped == 1
                && unterminated?.counts.added == 0 && unterminated?.counts.skipped == 1,
            "hostile=\(String(describing: hostileReport)) big=\(String(describing: bigReport)) open=\(String(describing: unterminated))")

        // a passkey that differs from ours is kept aside until replaced
        let theirs = P256.Signing.PrivateKey()
        let ours = SavedPasskey(
            id: "selftest-ours", rpID: "conflict.selftest.example", userHandle: Data("same-user".utf8).base64URL, userName: "octocat",
            displayName: "", created: Date(), enclave: false, profileID: scratch.id)
        let oursAdded = store.add(ours, key: Data([7]))
        let conflict = work.appending(path: "conflict.json")
        try? cxfFile([
            [
                "id": "conflict",
                "credentials": [cxfPasskey("selftest-theirs", rp: "conflict.selftest.example", handle: "same-user", key: theirs)],
            ]
        ]).write(to: conflict)
        let importRun = ApplePasswordsImportRun(profile: profile)
        await importRun.start(conflict)
        let keptLine = importRun.report.text
        let keptOurs = store.passkeyKey(ours) == Data([7]) && importRun.report.keptPasskeys.count == 1
        await importRun.replace(passkey: 0)
        let replacedID = Data("selftest-theirs".utf8).base64URL
        record(
            "apple passwords: a differing passkey is kept as is and said so, until Replace writes it over ours",
            oursAdded && keptOurs && keptLine.contains("0 passkeys imported, 1 kept as is")
                && importRun.report.passkeys.count == 1 && importRun.report.keptPasskeys.isEmpty
                && store.passkeys(in: profile).contains { $0.id == replacedID } && store.passkeyKey(ours) == nil,
            keptLine)

        // a differing password, note or title is kept unless the file's copy is newer
        let saved = store.save(origin: "https://newer.selftest.example", username: "fin", password: "ours", in: profile)
        store.edit(saved, username: "fin", password: nil, notes: "mine")
        let older = await run(Data("url,username,password,notes\nhttps://newer.selftest.example,fin,theirs,file\n".utf8))
        let keptPassword = store.password(for: saved) == "ours" && login(saved.origin)?.notes == "mine"
        let firefox = "url,username,password,httpRealm,formActionOrigin,guid,timeCreated,timeLastUsed,timePasswordChanged\n"
        let stale = await run(Data((firefox + "https://newer.selftest.example,fin,stale,,,,,,1000000000000\n").utf8))
        let later = Int((Date().timeIntervalSince1970 + 3600) * 1000)
        let newer = await run(Data((firefox + "https://newer.selftest.example,fin,fresh,,,,,,\(later)\n").utf8))
        let filled = await run(Data("title,url,username,password\nNamed,https://newer.selftest.example,fin,fresh\n".utf8))
        record(
            "apple passwords: a newer saved login is kept and reported; a newer file's copy replaces it; a missing title fills in",
            older?.counts.kept.count == 1 && older?.counts.updated == 0 && keptPassword
                && stale?.counts.kept.count == 1 && newer?.counts.updated == 1 && newer?.counts.kept.isEmpty == true
                && filled?.counts.updated == 1 && filled?.counts.kept.isEmpty == true
                && store.password(for: saved) == "fresh" && login(saved.origin)?.title == "Named"
                && login(saved.origin)?.notes == "mine" && older?.text.contains("1 kept as is") == true,
            "older=\(String(describing: older)) stale=\(String(describing: stale)) newer=\(String(describing: newer))")
        let leaks = [older, stale, newer, hostileReport, cxfFirst].map { String(describing: $0) }.joined()
            + String(describing: try? ApplePasswordsImport.parse(cxf, into: profile))
        record(
            "apple passwords: reports describe logins, passkeys and cards without their secrets",
            !["theirs", "stale", "gh-secret", "4111111111111111", pk.derRepresentation.base64URL].contains { leaks.contains($0) })

        // websites: a passkey for another site, app-only logins, commas in a path, IDN and case
        let sites = cxfFile([
            [
                "id": "wrong-site", "scope": ["urls": ["https://bank.selftest.example"]],
                "credentials": [cxfPasskey("wrong-site", rp: "evil.example", handle: "w", key: pk)],
            ],
            [
                "id": "right-site", "scope": ["urls": ["https://login.match.example"]],
                "credentials": [cxfPasskey("right-site", rp: "match.example", handle: "r", key: pk)],
            ],
            [
                "id": "app", "scope": ["androidApps": [["bundleId": "com.example.app"]]],
                "credentials": [["type": "basic-auth", "username": "a", "password": "pw"]],
            ],
        ])
        let siteReport = await run(sites)
        let pathCSV = "url,username,password\n\"https://comma.selftest.example/a,b\",c@d,pw\nandroid://hash@com.example.app/,a,pw\n"
        let pathReport = await run(Data(pathCSV.utf8))
        let origin = PasswordStore.importOrigin
        record(
            "apple passwords: hosts are normalised; passkeys for another site, app logins and comma tails are left out",
            siteReport?.wrongSite == 1 && siteReport?.passkeys.count == 1 && siteReport?.counts.appOnly == 1
                && siteReport?.text.contains("1 passkey for the wrong website left out") == true
                && pathReport?.counts.added == 1 && pathReport?.counts.appOnly == 1
                && login("https://comma.selftest.example") != nil && login("https://b") == nil
                && origin("HTTPS://Bücher.Selftest.Example./login") == "https://xn--bcher-kva.selftest.example"
                && origin("https://site.example:443/") == "https://site.example" && origin("https://site.example:99999") == nil
                && origin("http://site.example:8080") == "http://site.example:8080" && origin("ftp://site.example") == nil
                && origin("https://[::1]:8443/") == "https://[::1]:8443" && origin("site.example") == "https://site.example",
            "sites=\(String(describing: siteReport)) path=\(String(describing: pathReport))")

        // other managers' files
        func json(_ object: Any) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }
        let bitwarden = json([
            "encrypted": false,
            "items": [
                [
                    "id": "b1", "type": 1, "name": "Bank", "notes": "pin in drawer",
                    "login": [
                        "username": "fin", "password": "bw-one", "totp": rfc,
                        "uris": [["uri": "https://bank.bitwarden.example"], ["uri": "https://bank2.bitwarden.example"]],
                        "fido2Credentials": [
                            [
                                "credentialId": "b64." + Data("bw-cred".utf8).base64URL, "keyValue": pk.derRepresentation.base64URL,
                                "rpId": "bitwarden.example", "userHandle": Data("u".utf8).base64URL, "userName": "fin",
                            ]
                        ],
                    ],
                ],
                ["id": "b2", "type": 2, "name": "A note", "notes": "just text"],
            ],
        ])
        let enpass = json([
            "folders": [],
            "items": [
                [
                    "uuid": "e1", "title": "Mail", "trashed": 0,
                    "fields": [
                        ["type": "url", "value": "https://mail.enpass.example", "deleted": 0],
                        ["type": "email", "value": "fin@enpass.example", "deleted": 0],
                        ["type": "password", "value": "en-pw", "deleted": 0],
                    ],
                ],
                ["uuid": "e2", "title": "Gone", "trashed": 1, "fields": [["type": "password", "value": "x"]]],
            ],
        ])
        let pux = json([
            "accounts": [
                [
                    "vaults": [
                        [
                            "items": [
                                [
                                    "uuid": "p1", "state": "active", "overview": ["title": "Shop", "url": "https://shop.pux.example"],
                                    "details": [
                                        "loginFields": [
                                            ["designation": "username", "value": "fin"], ["designation": "password", "value": "op-pw"],
                                        ],
                                        "sections": [["fields": [["value": ["totp": "otpauth://totp/Shop?secret=\(rfc)"]]]]],
                                    ],
                                ],
                                ["uuid": "p2", "state": "archived", "overview": ["url": "https://old.pux.example"]],
                            ]
                        ]
                    ]
                ]
            ]
        ])
        let foreign = [bitwarden, enpass].compactMap { try? ApplePasswordsImport.parse($0, into: profile) }
        var puxParsed: ApplePasswordsImport.Parsed?
        if let zip = zipped(["export.data": pux, "export.attributes": json(["version": 3])], in: work, name: "lab") {
            let file = zip.deletingPathExtension().appendingPathExtension("1pux")
            try? FileManager.default.moveItem(at: zip, to: file)
            puxParsed = try? await ApplePasswordsImport.read(file, into: profile)
        }
        let sealed = [json(["encrypted": true, "passwordProtected": true, "data": "2.x|y|z"]), json(["encrypted": true, "items": []])]
        let csvs = "type,name,url,email,username,password,otpUrl,additional_urls\n"
            + "login,Proton,https://proton.csv.example,fin@proton.example,,pp,otpauth://totp/P?secret=\(rfc),\"[\"\"https://more.csv.example\"\"]\"\n"
        let more = PasswordStore.entries(csvs)?.entries ?? []
        record(
            "import flow: Bitwarden, Enpass and 1Password files bring their logins, codes and passkeys; an encrypted one says so",
            foreign.count == 2 && foreign[0].logins.map(\.origin) == ["https://bank.bitwarden.example", "https://bank2.bitwarden.example"]
                && foreign[0].logins.allSatisfy { $0.code != nil && $0.notes == "pin in drawer" } && foreign[0].passkeys.count == 1
                && foreign[0].passkeys.first?.passkey.id == Data("bw-cred".utf8).base64URL && foreign[0].counted.skipped == 1
                && foreign[1].logins.map { "\($0.username) \($0.password)" } == ["fin@enpass.example en-pw"]
                && puxParsed?.logins.map { "\($0.origin) \($0.username) \($0.code != nil)" } == ["https://shop.pux.example fin true"]
                && sealed.allSatisfy { failure($0) == .encrypted }
                && more.map { "\($0.origin) \($0.username) \($0.code != nil)" }
                    == ["https://proton.csv.example fin@proton.example true", "https://more.csv.example fin@proton.example true"],
            "\(foreign.map { ($0.logins.count, $0.passkeys.count, $0.counted.skipped) }) pux=\(puxParsed?.logins.count ?? -1) "
                + "sealed=\(sealed.map { String(describing: failure($0)) }) csv=\(more.map(\.origin))")
    }

    /// `applepasswordsshots`: the import sheet before a file and after one with conflicts, into
    /// `ARTEMIS_BENCH_DIR/applepasswordsshots`
    static func stageApplePasswordsShots(manager: TabManager) async {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? NSTemporaryDirectory())
            .appending(path: "applepasswordsshots")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        let store = PasswordStore.shared
        let scratch = Profile(name: "SelfTest Apple Shots", icon: "key.fill")
        BrowserCore.shared.profiles.append(scratch)
        let file = FileManager.default.temporaryDirectory.appending(path: "Passwords-\(UUID().uuidString).json")
        defer {
            store.deleteAll(in: scratch.id)
            BrowserCore.shared.profiles.removeAll { $0.id == scratch.id }
            try? FileManager.default.removeItem(at: file)
        }
        _ = store.save(origin: "https://mail.shots.example", username: "fin@shots.example", password: "ours", in: scratch.id)
        _ = store.add(
            SavedPasskey(
                id: "shots-ours", rpID: "shots.example", userHandle: Data("fin".utf8).base64URL, userName: "fin",
                displayName: "", created: Date(), enclave: false, profileID: scratch.id),
            key: Data([1]))
        try? cxfFile([
            [
                "id": "mail", "scope": ["urls": ["https://mail.shots.example"]],
                "credentials": [["type": "basic-auth", "username": "fin@shots.example", "password": "theirs"]],
            ],
            [
                "id": "news", "scope": ["urls": ["https://news.shots.example"]],
                "credentials": [["type": "basic-auth", "username": "fin", "password": "new"]],
            ],
            [
                "id": "key", "scope": ["urls": ["https://shots.example"]],
                "credentials": [cxfPasskey("shots-theirs", rp: "shots.example", handle: "fin", key: P256.Signing.PrivateKey())],
            ],
        ]).write(to: file)
        let conflicted = ApplePasswordsImportRun(profile: scratch.id)
        await conflicted.start(file)
        await yieldScreen(emit)
        var written: [Data] = []
        for (name, run) in [("ApplePasswords-sheet", ApplePasswordsImportRun(profile: scratch.id)), ("ApplePasswords-conflicts", conflicted)] {
            let host = NSHostingView(rootView: ApplePasswordsImportSheet(run: run).environment(manager).environment(TooltipState()))
            let stand = NSWindow(
                contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
            stand.contentView = host
            stand.center()
            NSApp.activate(ignoringOtherApps: true)
            stand.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1))
            // the sheet hides itself from capture; the flip shows only from the next frame on
            stand.sharingType = .readOnly
            stand.setContentSize(NSSize(width: host.fittingSize.width, height: host.fittingSize.height + 1))
            try? await Task.sleep(for: .milliseconds(600))
            let image = createImage?(.null, 1 << 3, CGWindowID(stand.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            if let png, (try? png.write(to: out.appending(path: name + ".png"))) != nil { written.append(png) }
            stand.orderOut(nil)
        }
        record(
            "apple passwords shots: the import sheet, before a file and with conflicts kept",
            Set(written).count == 2 && conflicted.report.counts.kept.count == 1 && conflicted.report.keptPasskeys.count == 1,
            "\(written.map(\.count)) bytes; \(conflicted.report.text)")
    }
}
#endif
