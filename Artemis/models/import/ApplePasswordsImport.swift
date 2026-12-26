// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CryptoKit
import Foundation
import Observation

/// Apple Passwords' CSV, a FIDO Credential Exchange (CXF 1.0) JSON file, or a ZIP of them: logins with
/// codes, notes and titles, P-256 passkeys, and payment cards
nonisolated enum ApplePasswordsImport {
    static let maxBytes = 50 << 20
    /// the most files and folders a ZIP may unpack to
    static let maxMembers = 5000
    static let maxCards = 100

    enum Failure: Error, Equatable {
        case tooLarge, noColumns, unrecognised, encrypted, denied, storeUnavailable
        case unreadable(String)

        var message: String {
            switch self {
            case .tooLarge: "That file is over the 50 MB import limit, so nothing was imported."
            case .noColumns: "That file has no url and password columns, so nothing was imported."
            case .unrecognised: "That file isn't a password or credential export, so nothing was imported."
            case .encrypted: "That export is encrypted. Export it again without a password, as .json or .csv."
            case .denied:
                "macOS won't let Artemis read files in that folder. Move the export into Downloads and import it from there."
            case .storeUnavailable: "Artemis couldn't open its keychain items, so nothing was imported."
            case .unreadable(let reason): "That file couldn't be read: \(reason)"
            }
        }
    }

    struct Card: Sendable, CustomStringConvertible {
        let number: String
        let holder: String
        let month: Int
        let year: Int
        var description: String { "card ending \(number.suffix(4))" }
    }

    struct Parsed: Sendable {
        var logins: [PasswordStore.ImportEntry] = []
        /// rows and credentials skipped or for apps, before anything is written
        var counted = PasswordStore.ImportSummary()
        var passkeys: [PasswordStore.ImportedPasskey] = []
        var cards: [Card] = []
        /// passkeys whose rpId isn't their item's website
        var wrongSite = 0

        mutating func merge(_ other: Parsed) {
            logins += other.logins
            counted.skipped += other.counted.skipped
            counted.appOnly += other.counted.appOnly
            passkeys += other.passkeys
            cards += other.cards
            wrongSite += other.wrongSite
        }
    }

    struct Report: Sendable {
        var counts = PasswordStore.ImportSummary()
        var passkeys: [SavedPasskey] = []
        var keptPasskeys: [PasswordStore.ImportedPasskey] = []
        var cards: [SavedCard] = []
        var wrongSite = 0

        var text: String {
            func n(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }
            func clause(_ lead: String, _ rest: [(Int, String)]) -> String {
                ([lead] + rest.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }).joined(separator: ", ")
            }
            var clauses: [String] = []
            if counts.added + counts.updated + counts.kept.count > 0 {
                clauses.append(
                    clause(n(counts.added, "password") + " imported", [(counts.updated, "updated"), (counts.kept.count, "kept as is")]))
            }
            if passkeys.count + keptPasskeys.count > 0 {
                clauses.append(clause(n(passkeys.count, "passkey") + " imported", [(keptPasskeys.count, "kept as is")]))
            }
            if !cards.isEmpty { clauses.append(n(cards.count, "card") + " imported") }
            let left = [
                counts.skipped > 0 ? "\(counts.skipped) skipped" : nil,
                counts.appOnly > 0 ? n(counts.appOnly, "app login") + " left out" : nil,
                wrongSite > 0 ? n(wrongSite, "passkey") + " for the wrong website left out" : nil,
            ].compactMap { $0 }
            guard !clauses.isEmpty else {
                return left.isEmpty ? "Nothing to import." : "Nothing new to import: " + left.joined(separator: ", ") + "."
            }
            let line = (clauses + left).joined(separator: "; ") + "."
            return line.prefix(1).uppercased() + line.dropFirst()
        }
    }

    // MARK: - Reading

    /// Reads and parses `file` off the main actor. A ZIP unpacks into a private folder that is gone
    /// before this returns, whatever it returns.
    @concurrent static func read(_ file: URL, into profile: UUID) async throws -> Parsed {
        if ["zip", "1pux"].contains(file.pathExtension.lowercased()) { return try await unzip(file, into: profile) }
        return try parse(load(file), into: profile)
    }

    static func parse(_ data: Data, into profile: UUID) throws -> Parsed {
        guard data.count <= maxBytes else { throw Failure.tooLarge }
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        if body.first(where: { !" \t\r\n".utf8.contains($0) }) == UInt8(ascii: "{") { return try cxf(Data(body), into: profile) }
        // without a byte-order mark almost any even-length bytes decode as UTF-16
        let unicode = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let text = (unicode ? [.utf16] : [String.Encoding.utf8, .windowsCP1252]).lazy.compactMap { String(data: data, encoding: $0) }.first
        guard let text, let csv = PasswordStore.entries(text) else { throw Failure.noColumns }
        return Parsed(logins: csv.entries, counted: csv.counted)
    }

    /// coordinated, so a file iCloud has offloaded is downloaded first
    private static func load(_ file: URL) throws -> Data {
        func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        guard size(file) <= maxBytes else { throw Failure.tooLarge }
        var refused: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &refused) { readable in
            result = Result {
                guard size(readable) <= maxBytes else { throw Failure.tooLarge }
                return try Data(contentsOf: readable)
            }
        }
        do {
            if let refused { throw refused }
            return try result.get()
        } catch let failure as Failure {
            throw failure
        } catch {
            let posix = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError ?? error as NSError
            if posix.domain == NSPOSIXErrorDomain, posix.code == Int(EPERM) { throw Failure.denied }
            throw Failure.unreadable(error.localizedDescription)
        }
    }

    /// Every .csv and .json inside, each read as `parse` reads a file; ones it refuses are passed over.
    /// The caps count what landed on disk, not what the archive declares.
    @concurrent private static func unzip(_ zip: URL, into profile: UUID) async throws -> Parsed {
        guard ((try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) <= maxBytes else { throw Failure.tooLarge }
        let folder = SafariImport.exports.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw Failure.unreadable(error.localizedDescription)
        }
        switch await ZipArchive.extract(zip, to: folder, maxBytes: maxBytes, maxEntries: maxMembers) {
        case .unpacked: break
        case .tooBig: throw Failure.tooLarge
        case .tooMany, .failed: throw Failure.unrecognised
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)
        var members = 0
        var bytes = 0
        var found: [URL] = []
        while let url = walker?.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: Set(keys))
            members += 1
            bytes += values?.fileSize ?? 0
            guard members <= maxMembers else { throw Failure.unrecognised }
            guard bytes <= maxBytes else { throw Failure.tooLarge }
            let name = url.lastPathComponent
            if values?.isRegularFile == true, !name.hasPrefix("._"), !url.path.contains("/__MACOSX/"),
                ["csv", "json"].contains(url.pathExtension.lowercased()) || name == "export.data"
            {
                found.append(url)
            }
        }
        var parsed = Parsed()
        var any = false
        var encrypted = false
        for url in found.sorted(by: { $0.path < $1.path }) {
            guard let data = try? Data(contentsOf: url) else { continue }
            do {
                parsed.merge(try parse(data, into: profile))
                any = true
            } catch Failure.encrypted {
                encrypted = true
            } catch {}
        }
        guard any else { throw encrypted ? Failure.encrypted : Failure.unrecognised }
        return parsed
    }

    // MARK: - CXF

    private static func cxf(_ data: Data, into profile: UUID) throws -> Parsed {
        guard var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw Failure.unrecognised }
        if root["encrypted"] as? Bool == true { throw Failure.encrypted }
        guard ["accounts", "items", "collections"].contains(where: { root[$0] is [Any] }) else { throw Failure.unrecognised }
        if let items = foreign(root) { root = ["items": items] }
        var items: [[String: Any]] = []
        var ids = Set<String>()
        func gather(_ holder: [String: Any], depth: Int) {
            guard depth < 8 else { return }
            for item in holder["items"] as? [[String: Any]] ?? [] where items.count < PasswordStore.importLimit {
                if let id = item["id"] as? String, !ids.insert(id).inserted { continue }
                items.append(item)
            }
            for key in ["accounts", "collections", "subCollections"] {
                for child in holder[key] as? [[String: Any]] ?? [] { gather(child, depth: depth + 1) }
            }
        }
        gather(root, depth: 0)

        var parsed = Parsed()
        for item in items {
            let title = string(item["title"])
            let modified = date(item["modifiedAt"])
            let credentials = item["credentials"] as? [[String: Any]] ?? []
            let scope = item["scope"] as? [String: Any] ?? [:]
            let addresses = ((scope["urls"] as? [Any]) ?? []).compactMap(string)
            var seen = Set<String>()
            let origins = Array(addresses.compactMap(PasswordStore.importOrigin).filter { seen.insert($0).inserted }.prefix(16))
            let forApps =
                (scope["androidApps"] as? [Any])?.isEmpty == false
                || addresses.contains { $0.contains("://") && !$0.lowercased().hasPrefix("http") }
            var notes = [string(item["notes"])].compactMap { $0 }
            var code: OneTimeCode?
            for credential in credentials {
                switch kind(credential) {
                case "note": if let text = string(credential["content"]), !notes.contains(text) { notes.append(text) }
                case "totp": code = code ?? totp(credential, label: title)
                default: break
                }
            }
            let note = notes.joined(separator: "\n\n").replacingOccurrences(of: "\r\n", with: "\n")
            var used = false
            for credential in credentials {
                switch kind(credential) {
                case "basic-auth":
                    used = true
                    guard let password = string(credential["password"]) else {
                        parsed.counted.skipped += 1
                        continue
                    }
                    guard !origins.isEmpty else {
                        if forApps { parsed.counted.appOnly += 1 } else { parsed.counted.skipped += 1 }
                        continue
                    }
                    let username = string(credential["username"] ?? credential["userName"]) ?? ""
                    for origin in origins {
                        parsed.logins.append(
                            PasswordStore.ImportEntry(
                                origin: origin, username: username, password: password,
                                code: code.map { Data($0.setup.utf8) }, title: title, notes: note, modified: modified))
                    }
                case "passkey":
                    used = true
                    guard let passkey = Self.passkey(credential, created: date(item["creationAt"]) ?? Date(), profile: profile) else {
                        parsed.counted.skipped += 1
                        continue
                    }
                    let site = PasswordStore.registrableDomain(passkey.passkey.rpID)
                    if origins.isEmpty || origins.contains(where: { URL(string: $0)?.host().flatMap(PasswordStore.registrableDomain) == site }) {
                        parsed.passkeys.append(passkey)
                    } else {
                        parsed.wrongSite += 1
                    }
                case "credit-card":
                    used = true
                    if parsed.cards.count < maxCards, let card = Self.card(credential) {
                        parsed.cards.append(card)
                    } else {
                        parsed.counted.skipped += 1
                    }
                case "totp", "note": break
                default: parsed.counted.skipped += 1
                }
            }
            if !used { parsed.counted.skipped += 1 }
        }
        return parsed
    }

    /// Bitwarden, Enpass and 1Password (1PUX) items as CXF items; nil for CXF itself
    private static func foreign(_ root: [String: Any]) -> [[String: Any]]? {
        func link(_ uri: Any?) -> [String: Any] { ["uri": uri as Any] }
        func login(_ username: Any?, _ password: Any?) -> [String: Any] {
            ["type": "basic-auth", "username": username as Any, "password": password as Any]
        }
        func code(_ text: String?) -> [[String: Any]] {
            guard let text else { return [] }
            guard let link = URLComponents(string: text), link.scheme == "otpauth" else { return [["type": "totp", "secret": text]] }
            return [(link.queryItems ?? []).reduce(into: ["type": "totp"]) { $0[$1.name.lowercased()] = $1.value }]
        }
        let items = root["items"] as? [[String: Any]] ?? []
        if root["encrypted"] is Bool {
            return items.map { item in
                var credentials: [[String: Any]] = []
                var urls: [Any] = []
                if let entry = item["login"] as? [String: Any] {
                    urls = (entry["uris"] as? [[String: Any]] ?? []).compactMap { $0["uri"] }
                    credentials.append(login(entry["username"], entry["password"]))
                    credentials += code(string(entry["totp"]))
                    for passkey in entry["fido2Credentials"] as? [[String: Any]] ?? [] {
                        var id = string(passkey["credentialId"]) ?? ""
                        let hex = Array(id.filter(\.isHexDigit))
                        // Bitwarden keeps ids it made as a GUID, any other as "b64." and base64url
                        if id.count == 36, hex.count == 32 {
                            id = Data(stride(from: 0, to: 32, by: 2).compactMap { UInt8(String(hex[$0...$0 + 1]), radix: 16) })
                                .base64EncodedString()
                        } else if id.hasPrefix("b64.") {
                            id.removeFirst(4)
                        }
                        credentials.append(
                            passkey.merging(["type": "passkey", "credentialId": id, "key": passkey["keyValue"] as Any]) { $1 })
                    }
                }
                if let card = item["card"] as? [String: Any], let month = int(card["expMonth"]), let year = int(card["expYear"]) {
                    let expiry = String(format: "%04d-%02d", year < 100 ? 2000 + year : year, month)
                    credentials.append(
                        ["type": "credit-card", "number": card["number"] as Any, "fullName": card["cardholderName"] as Any,
                         "expiryDate": expiry])
                }
                return ["id": item["id"] as Any, "title": item["name"] as Any, "notes": item["notes"] as Any,
                        "scope": ["urls": urls], "credentials": credentials]
            }
        }
        if items.contains(where: { $0["fields"] is [Any] && $0["credentials"] == nil }) {
            return items.filter { $0["trashed"] as? Int != 1 }.map { item in
                let fields = (item["fields"] as? [[String: Any]] ?? []).filter { $0["deleted"] as? Int != 1 }
                func value(_ type: String) -> String? { fields.lazy.filter { $0["type"] as? String == type }.compactMap { string($0["value"]) }.first }
                let urls = fields.filter { $0["type"] as? String == "url" }.compactMap { string($0["value"]) }
                return ["id": item["uuid"] as Any, "title": item["title"] as Any, "notes": item["note"] as Any,
                        "scope": ["urls": urls],
                        "credentials": [login(value("username") ?? value("email"), value("password"))] + code(value("totp"))]
            }
        }
        let accounts = root["accounts"] as? [[String: Any]] ?? []
        guard accounts.contains(where: { $0["vaults"] != nil }) else { return nil }
        let entries = accounts.flatMap { ($0["vaults"] as? [[String: Any]] ?? []).flatMap { $0["items"] as? [[String: Any]] ?? [] } }
        return entries.filter { $0["state"] as? String != "archived" }.map { item in
            let overview = item["overview"] as? [String: Any] ?? [:]
            let details = item["details"] as? [String: Any] ?? [:]
            let fields = details["loginFields"] as? [[String: Any]] ?? []
            func designated(_ name: String) -> Any? { fields.first { $0["designation"] as? String == name }?["value"] }
            let sections = (details["sections"] as? [[String: Any]] ?? []).flatMap { $0["fields"] as? [[String: Any]] ?? [] }
            let totp = sections.lazy.compactMap { ($0["value"] as? [String: Any])?["totp"] as? String }.first
            let urls = [overview["url"]].compactMap { $0 } + (overview["urls"] as? [[String: Any]] ?? []).compactMap { $0["url"] }
            return ["id": item["uuid"] as Any, "title": overview["title"] as Any, "notes": details["notesPlain"] as Any,
                    "scope": ["urls": urls],
                    "credentials": [login(designated("username"), designated("password") ?? details["password"])] + code(totp)]
        }
    }

    private static func kind(_ credential: [String: Any]) -> String {
        (credential["type"] as? String ?? "").lowercased()
    }

    /// a string, or a CXF EditableField's `value`; nil when empty or over 64 KB
    private static func string(_ raw: Any?) -> String? {
        let text = raw as? String ?? (raw as? [String: Any])?["value"] as? String
        guard let text, !text.isEmpty, text.utf8.count <= 65_536 else { return nil }
        return text
    }

    /// exact integers only: a fraction, a boolean or a number past `Int` is nil
    private static func int(_ raw: Any?) -> Int? {
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return Int(exactly: number.doubleValue)
        }
        return string(raw).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// seconds since 1970, up to 2100
    private static func date(_ raw: Any?) -> Date? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            (0...4_102_444_800).contains(number.doubleValue)
        else { return nil }
        return Date(timeIntervalSince1970: number.doubleValue)
    }

    private static func totp(_ credential: [String: Any], label: String?) -> OneTimeCode? {
        guard let secret = string(credential["secret"]), OneTimeCode.base32(secret) != nil else { return nil }
        let algorithm = (string(credential["algorithm"]) ?? "sha1").lowercased().replacingOccurrences(of: "-", with: "")
        guard ["sha1", "sha256", "sha512"].contains(algorithm) else { return nil }
        let issuer = string(credential["issuer"])
        var link = URLComponents()
        (link.scheme, link.host) = ("otpauth", "totp")
        link.path = "/" + ([issuer, string(credential["username"]) ?? label].compactMap { $0 }.joined(separator: ":"))
        link.queryItems = [
            URLQueryItem(name: "secret", value: secret.filter { !" -".contains($0) }),
            URLQueryItem(name: "digits", value: String(credential["digits"].map { int($0) ?? 0 } ?? 6)),
            URLQueryItem(name: "period", value: String(credential["period"].map { int($0) ?? 0 } ?? 30)),
            URLQueryItem(name: "algorithm", value: algorithm.uppercased()),
        ] + (issuer.map { [URLQueryItem(name: "issuer", value: $0)] } ?? [])
        return link.string.flatMap(OneTimeCode.init)
    }

    /// A WebAuthn credential within the spec's bounds: an ID of 1 to 1023 bytes, a user handle of 1 to
    /// 64, an rpId that is a registrable domain or under one, and a P-256 key.
    private static func passkey(_ credential: [String: Any], created: Date, profile: UUID) -> PasswordStore.ImportedPasskey? {
        guard let id = string(credential["credentialId"]).flatMap(base64), (1...1023).contains(id.count),
            let handle = string(credential["userHandle"]).flatMap(base64), (1...64).contains(handle.count),
            let rp = string(credential["rpId"]), rp.count <= 253, !rp.contains(where: { "/?#@:[]".contains($0) }),
            let origin = PasswordStore.importOrigin(rp), let rpID = URL(string: origin)?.host(),
            PasswordStore.registrableDomain(rpID) != nil,
            let text = string(credential["key"]), text.utf8.count <= 8192, let key = base64(text).flatMap(p256)
        else { return nil }
        let userName = string(credential["username"] ?? credential["userName"]) ?? ""
        let displayName = string(credential["userDisplayName"]) ?? userName
        guard userName.count <= 256, displayName.count <= 256 else { return nil }
        return PasswordStore.ImportedPasskey(
            passkey: SavedPasskey(
                id: id.base64URL, rpID: rpID, userHandle: handle.base64URL, userName: userName, displayName: displayName,
                created: created, enclave: false, profileID: PasswordStore.stored(profile)),
            key: key.rawRepresentation)
    }

    /// PKCS#8 or SEC1 DER, a raw 32-byte scalar, or X9.63
    private static func p256(_ data: Data) -> P256.Signing.PrivateKey? {
        (try? P256.Signing.PrivateKey(derRepresentation: data))
            ?? (data.count == 32 ? try? P256.Signing.PrivateKey(rawRepresentation: data) : nil)
            ?? (data.count == 97 ? try? P256.Signing.PrivateKey(x963Representation: data) : nil)
    }

    /// base64url or standard base64, padded or not
    private static func base64(_ text: String) -> Data? {
        let body = String(text.filter { $0 != "=" && !$0.isWhitespace }.map { $0 == "-" ? "+" : $0 == "_" ? "/" : $0 })
        return Data(base64Encoded: body + String(repeating: "=", count: (4 - body.count % 4) % 4))
    }

    /// CXF's `number` and `expiryDate` (YYYY-MM)
    private static func card(_ credential: [String: Any]) -> Card? {
        guard let number = string(credential["number"])?.filter({ $0.isASCII && $0.isNumber }), CardBrand.isValid(number),
            let parts = string(credential["expiryDate"])?.split(separator: "-").compactMap({ Int($0) }), parts.count == 2,
            (2000...2199).contains(parts[0]), (1...12).contains(parts[1])
        else { return nil }
        return Card(number: number, holder: string(credential["fullName"]) ?? "", month: parts[1], year: parts[0])
    }

    // MARK: - Writing

    /// writes what `read` found into `profile`; a passkey or login that differs from ours is kept
    /// aside in the report, never written over ours
    @MainActor static func apply(
        _ parsed: Parsed, into profile: UUID, autofill: AutofillStore? = nil, progress: ((Double) -> Void)? = nil
    ) async throws -> Report {
        let passwords = PasswordStore.shared, autofill = autofill ?? .shared
        guard !passwords.isUnreadable else { throw Failure.storeUnavailable }
        let total = Double(max(1, parsed.logins.count + parsed.passkeys.count))
        let share = Double(parsed.logins.count) / total
        guard
            let counts = await passwords.importEntries(
                parsed.logins, into: profile, counted: parsed.counted, progress: { progress?($0 * share) })
        else { throw Failure.storeUnavailable }
        var report = Report(counts: counts, wrongSite: parsed.wrongSite)
        if let keys = await passwords.importPasskeys(parsed.passkeys) {
            report.passkeys = keys.added
            report.keptPasskeys = keys.kept
            report.counts.skipped += keys.skipped
        }
        progress?(1)
        for card in parsed.cards {
            let saved = SavedCard(
                holder: card.holder, expiryMonth: card.month, expiryYear: card.year,
                brand: CardBrand(number: card.number), last4: String(card.number.suffix(4)),
                profileID: PasswordStore.stored(profile))
            if !autofill.isUnreadable, autofill.card(numbered: card.number, in: profile) == nil, autofill.save(saved, number: card.number) {
                report.cards.append(saved)
            } else {
                report.counts.skipped += 1
            }
            await Task.yield()
        }
        debugLog("apple passwords import: \(report.text)")
        return report
    }
}

/// one import into a profile, from reading the file to replacing what it kept aside
@MainActor @Observable final class ApplePasswordsImportRun {
    enum Phase: Equatable {
        case idle, reading, done
        case writing(Double)
        case failed(String)
    }

    private(set) var phase = Phase.idle
    private(set) var report = ApplePasswordsImport.Report()
    private(set) var file: URL?
    private(set) var trashed = false
    let profile: UUID

    init(profile: UUID) { self.profile = profile }

    var isBusy: Bool {
        switch phase {
        case .reading, .writing: true
        default: false
        }
    }

    func start(_ url: URL) async {
        guard !isBusy else { return }
        (file, trashed, report, phase) = (url, false, ApplePasswordsImport.Report(), .reading)
        do {
            let parsed = try await ApplePasswordsImport.read(url, into: profile)
            phase = .writing(0)
            report = try await ApplePasswordsImport.apply(parsed, into: profile) { [weak self] in self?.phase = .writing($0) }
            phase = .done
        } catch {
            phase = .failed((error as? ApplePasswordsImport.Failure)?.message ?? "That file couldn't be read.")
        }
    }

    /// writes the kept login or passkey at an index over ours, or every kept one when both are nil
    func replace(login: Int? = nil, passkey: Int? = nil) async {
        guard !isBusy else { return }
        let logins = login.map { [report.counts.kept[$0]] } ?? (passkey == nil ? report.counts.kept : [])
        let keys = passkey.map { [report.keptPasskeys[$0]] } ?? (login == nil ? report.keptPasskeys : [])
        if let login { report.counts.kept.remove(at: login) } else if passkey == nil { report.counts.kept = [] }
        if let passkey { report.keptPasskeys.remove(at: passkey) } else if login == nil { report.keptPasskeys = [] }
        phase = .writing(0)
        let store = PasswordStore.shared
        if !logins.isEmpty, let written = await store.importEntries(logins, into: profile, replacing: true) {
            report.counts.updated += written.updated + written.added
        }
        if !keys.isEmpty, let written = await store.importPasskeys(keys, replacing: true) { report.passkeys += written.added }
        phase = .done
    }

    /// the export is plain text; the Trash keeps it until emptied
    func trash() {
        guard let file, (try? FileManager.default.trashItem(at: file, resultingItemURL: nil)) != nil else { return }
        trashed = true
    }
}
