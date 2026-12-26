// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import SQLite3

/// A Chromium profile's history, cookies and saved logins. Arc, Dia and every
/// Chromium browser keep them in the same tables.
nonisolated enum ChromiumData {
    /// the live jar: the newer of `Cookies` and `Network/Cookies`
    static func cookieFile(in profile: URL) -> URL? {
        [profile.appending(path: "Cookies"), profile.appending(path: "Network/Cookies")]
            .compactMap { file in modified(file).map { (file, $0) } }
            .max { $0.1 < $1.1 }?.0
    }

    static func loginFiles(in profile: URL) -> [URL] {
        ["Login Data", "Login Data For Account"].map { profile.appending(path: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func modified(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    // MARK: - Counts, without the key

    static func historyCount(_ file: URL) -> Int {
        SQLiteCopy.count(file, "SELECT count(*) FROM urls WHERE hidden = 0 AND last_visit_time > 0;")
    }

    /// the unpartitioned cookies `cookies` brings, or those a site set while embedded in another
    static func cookieCount(_ file: URL, partitioned: Bool = false) -> Int {
        SQLiteCopy.reading(file) { db in
            SQLiteCopy.scalar(db, "SELECT count(*) FROM cookies WHERE \(kept(SQLiteCopy.columns(db, "cookies"))) = \(partitioned ? 0 : 1);")
        } ?? 0
    }

    /// true for a row `cookies` brings: unpartitioned, or partitioned under its own site with no cross-site frame above it
    private static func kept(_ columns: Set<String>) -> String {
        let key = "COALESCE(\(SQLiteCopy.column("top_frame_site_key", columns)), '')"
        let site = "substr(\(key), instr(\(key), '://') + 3)", host = "ltrim(host_key, '.')"
        let ancestor = "COALESCE(\(SQLiteCopy.column("has_cross_site_ancestor", columns)), 0)"
        return "(\(key) = '' OR (\(ancestor) = 0 AND (\(host) = \(site) OR \(host) LIKE '%.' || \(site))))"
    }

    static func loginCount(_ files: [URL]) -> Int {
        files.reduce(0) { $0 + SQLiteCopy.count($1, "SELECT count(*) FROM logins WHERE blacklisted_by_user = 0;") }
    }

    // MARK: - Web Data

    /// the site searches the user made, and saved addresses from the token tables
    static func webData(_ file: URL) -> (searches: [ImportedSearch], addresses: [SavedAddress], cards: Int) {
        SQLiteCopy.reading(file) { db in
            var searches: [ImportedSearch] = []
            // 2 is a search the user turned off
            let active = SQLiteCopy.columns(db, "keywords").contains("is_active") ? "AND is_active != 2" : ""
            SQLiteCopy.rows(
                db,
                """
                SELECT short_name, keyword, url FROM keywords
                WHERE prepopulate_id = 0 AND created_by_policy = 0 AND safe_for_autoreplace = 0 \(active) ORDER BY id;
                """
            ) { row in
                guard let name = SQLiteCopy.text(row, 0), let keyword = SQLiteCopy.text(row, 1),
                    let template = SQLiteCopy.text(row, 2)?.replacingOccurrences(of: "{searchTerms}", with: "{q}"),
                    template.contains("{q}"), !template.replacingOccurrences(of: "{q}", with: "").contains("{")
                else { return }
                searches.append(ImportedSearch(name: name, keyword: keyword, template: template))
            }
            var tokens: [String: [Int32: String]] = [:]
            for table in ["address_type_tokens", "local_addresses_type_tokens"] {
                SQLiteCopy.rows(db, "SELECT guid, type, value FROM \(table) WHERE value != '';") { row in
                    guard let guid = SQLiteCopy.text(row, 0), let value = SQLiteCopy.text(row, 2) else { return }
                    tokens[guid, default: [:]][sqlite3_column_int(row, 1)] = value
                }
            }
            let cards = SQLiteCopy.scalar(db, "SELECT count(*) FROM credit_cards WHERE length(card_number_encrypted) > 0;")
            return (searches, tokens.sorted { $0.key < $1.key }.compactMap { address($0.value) }, cards)
        } ?? ([], [], 0)
    }

    /// payment cards with their numbers and any saved security code; a value that doesn't open is left out
    static func cards(_ file: URL, key: Data) -> [(card: SavedCard, number: String, code: String?)] {
        func open(_ sealed: Data) -> String? {
            (try? BrowserKeychain.decrypt(sealed, key: key)).flatMap { $0.allSatisfy(\.isNumber) && !$0.isEmpty ? $0 : nil }
        }
        return SQLiteCopy.withDatabase(at: file) { db in
            var codes: [String: String] = [:]
            SQLiteCopy.rows(db, "SELECT guid, value_encrypted FROM local_stored_cvc;") { row in
                if let guid = SQLiteCopy.text(row, 0), let code = open(SQLiteCopy.blob(row, 1)) { codes[guid] = code }
            }
            let nickname = SQLiteCopy.columns(db, "credit_cards").contains("nickname") ? "nickname" : "''"
            var out: [(card: SavedCard, number: String, code: String?)] = []
            SQLiteCopy.rows(
                db,
                "SELECT guid, name_on_card, expiration_month, expiration_year, card_number_encrypted, \(nickname) FROM credit_cards;"
            ) { row in
                guard let number = open(SQLiteCopy.blob(row, 4)), (12...19).contains(number.count) else { return }
                var card = SavedCard(
                    expiryMonth: Int(sqlite3_column_int(row, 2)), expiryYear: Int(sqlite3_column_int(row, 3)),
                    brand: CardBrand(number: number), last4: String(number.suffix(4)))
                card.holder = SQLiteCopy.text(row, 1) ?? ""
                card.nickname = SQLiteCopy.text(row, 5) ?? ""
                out.append((card, number, SQLiteCopy.text(row, 0).flatMap { codes[$0] }))
            }
            return out
        } ?? []
    }

    /// the profile's extensions that update from the Chrome Web Store, named as the store names them
    static func storeExtensions(in profile: URL) -> [ImportedTab] {
        let files = FileManager.default
        let root = profile.appending(path: "Extensions")
        let ids = (try? files.contentsOfDirectory(atPath: root.path)) ?? []
        return ids.sorted().compactMap { id in
            guard id.range(of: "^[a-p]{32}$", options: .regularExpression) != nil,
                let version = try? files.contentsOfDirectory(at: root.appending(path: id), includingPropertiesForKeys: nil)
                    .first(where: { files.fileExists(atPath: $0.appending(path: "manifest.json").path) }),
                let manifest = json(version.appending(path: "manifest.json")),
                (manifest["update_url"] as? String)?.contains("clients2.google.com/service/update2/crx") == true,
                var name = manifest["name"] as? String
            else { return nil }
            if name.hasPrefix("__MSG_"), name.hasSuffix("__") {
                let key = name.dropFirst(6).dropLast(2).lowercased()
                let locale = manifest["default_locale"] as? String ?? "en"
                let messages = json(version.appending(path: "_locales/\(locale)/messages.json")) ?? [:]
                guard let message = messages.first(where: { $0.key.lowercased() == key })?.value as? [String: Any],
                    let text = message["message"] as? String
                else { return nil }
                name = text
            }
            return ImportedTab(url: "https://chromewebstore.google.com/detail/\(id)", title: name)
        }
    }

    private static func json(_ file: URL) -> [String: Any]? {
        (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// keyed by Chromium's `FieldType` numbers
    private static func address(_ field: [Int32: String]) -> SavedAddress? {
        var out = SavedAddress()
        out.givenName = [field[3], field[4]].compactMap { $0 }.joined(separator: " ")
        out.familyName = field[5] ?? ""
        if out.givenName.isEmpty, out.familyName.isEmpty { out.givenName = field[7] ?? "" }
        out.organization = field[60] ?? ""
        out.street = field[77] ?? [field[30], field[31]].compactMap { $0 }.joined(separator: "\n")
        out.city = field[33] ?? ""
        out.region = field[34] ?? ""
        out.postalCode = field[35] ?? ""
        out.country = (field[36] ?? "").uppercased()
        out.phone = field[14] ?? ""
        out.email = field[9] ?? ""
        return [out.givenName, out.familyName, out.organization, out.street, out.phone, out.email].allSatisfy(\.isEmpty)
            ? nil : out
    }

    // MARK: - History

    /// a profile's `History`, newest first
    static func history(_ file: URL) -> [ImportedVisit] {
        SQLiteCopy.withDatabase(at: file) { db in
            var out: [ImportedVisit] = []
            SQLiteCopy.rows(
                db,
                """
                SELECT url, title, last_visit_time, visit_count, typed_count FROM urls
                WHERE hidden = 0 AND last_visit_time > 0 ORDER BY last_visit_time DESC
                LIMIT \(Importers.historyLimit);
                """
            ) { row in
                guard let url = SQLiteCopy.text(row, 0) else { return }
                out.append(
                    ImportedVisit(
                        url: url, title: SQLiteCopy.text(row, 1) ?? "",
                        lastVisited: date(sqlite3_column_int64(row, 2)),
                        visitCount: Int(sqlite3_column_int(row, 3)), typedCount: Int(sqlite3_column_int(row, 4))))
            }
            return out
        } ?? []
    }

    // MARK: - Cookies

    /// One jar's cookies, shaped for a `WKHTTPCookieStore`. Without `key` only
    /// plaintext values come back; a value that won't unseal is dropped.
    static func cookies(_ file: URL, key: Data?, now: Date = Date()) -> ImportedCookies { jar(file, key: key, now: now).read }

    /// several jars as one: for each host, name and path the most recently used cookie wins, then the earlier jar
    static func cookies(_ files: [URL], key: Data?) -> ImportedCookies {
        var out = ImportedCookies(), best: [String: (used: Int64, cookie: HTTPCookie)] = [:], order: [String] = []
        for file in files {
            let (read, used) = jar(file, key: key, now: Date())
            out.rows += read.rows
            out.sealed += read.sealed
            out.unsealed += read.unsealed
            for (cookie, time) in zip(read.cookies, used) {
                let id = "\(cookie.domain)\u{1}\(cookie.name)\u{1}\(cookie.path)"
                if let old = best[id], old.used >= time { continue }
                if best[id] == nil { order.append(id) }
                best[id] = (time, cookie)
            }
        }
        out.cookies = order.compactMap { best[$0]?.cookie }
        return out
    }

    /// each cookie with its last_access_utc
    private static func jar(_ file: URL, key: Data?, now: Date) -> (read: ImportedCookies, used: [Int64]) {
        SQLiteCopy.withDatabase(at: file) { db in
            var read = ImportedCookies(), used: [Int64] = []
            var seen: Set<String> = []
            // unpartitioned rows first, then https: a site's cookie can exist several
            // times over, split by partition, scheme and port, and Artemis stores one
            let columns = SQLiteCopy.columns(db, "cookies")
            let sql = """
                SELECT host_key, name, encrypted_value, value, path, expires_utc, is_secure,
                       is_httponly, has_expires, \(SQLiteCopy.column("samesite", columns)),
                       \(SQLiteCopy.column("last_access_utc", columns))
                FROM cookies
                WHERE \(kept(columns))
                ORDER BY (COALESCE(\(SQLiteCopy.column("top_frame_site_key", columns)), '') = '') DESC,
                         \(SQLiteCopy.column("source_scheme", columns)) DESC;
                """
            SQLiteCopy.rows(db, sql) { row in
                read.rows += 1
                guard let host = SQLiteCopy.text(row, 0), !host.isEmpty, let name = SQLiteCopy.text(row, 1),
                    seen.insert("\(host)\u{1}\(name)\u{1}\(SQLiteCopy.text(row, 4) ?? "")").inserted
                else { return }
                let sealed = SQLiteCopy.blob(row, 2)
                if !sealed.isEmpty { read.sealed += 1 }
                let value: String
                if sealed.isEmpty {
                    value = SQLiteCopy.text(row, 3) ?? ""
                } else if let key, let unsealed = try? BrowserKeychain.decrypt(sealed, key: key, host: host) {
                    value = unsealed
                    read.unsealed += 1
                } else {
                    return
                }

                var properties: [HTTPCookiePropertyKey: Any] = [
                    .name: name, .value: value, .domain: host, .path: SQLiteCopy.text(row, 4) ?? "/",
                ]
                if sqlite3_column_int(row, 6) != 0 { properties[.secure] = "TRUE" }
                if sqlite3_column_int(row, 7) != 0 { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
                if sqlite3_column_int(row, 8) != 0 {
                    let expiry = date(sqlite3_column_int64(row, 5))
                    guard expiry > now else { return }
                    properties[.expires] = expiry
                }
                switch sqlite3_column_int(row, 9) {
                case 1: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax.rawValue
                case 2: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict.rawValue
                default: break
                }
                if let cookie = HTTPCookie(properties: properties) {
                    read.cookies.append(cookie)
                    used.append(sqlite3_column_int64(row, 10))
                }
            }
            return (read, used)
        } ?? (ImportedCookies(), [])
    }

    // MARK: - Saved passwords

    /// every file's logins, deduped on realm, user and password, and how many more `key` didn't open
    static func logins(_ files: [URL], key: Data) -> (logins: [ImportedLogin], unopened: Int) {
        var seen: Set<String> = []
        var unopened: Set<String> = []
        var out: [ImportedLogin] = []
        for file in files {
            SQLiteCopy.withDatabase(at: file) { db in
                let notes = SQLiteCopy.columns(db, "password_notes").contains("value")
                    ? "(SELECT value FROM password_notes WHERE parent_id = logins.id AND key = '')" : "NULL"
                SQLiteCopy.rows(
                    db,
                    """
                    SELECT origin_url, username_value, password_value, signon_realm, \(notes) FROM logins
                    WHERE blacklisted_by_user = 0;
                    """
                ) { row in
                    let sealed = SQLiteCopy.blob(row, 2)
                    guard !sealed.isEmpty else { return }
                    let origin = SQLiteCopy.text(row, 0) ?? ""
                    let realm = SQLiteCopy.text(row, 3) ?? ""
                    let username = SQLiteCopy.text(row, 1) ?? ""
                    guard let password = try? BrowserKeychain.decrypt(sealed, key: key) else {
                        unopened.insert("\(realm)\u{1}\(username)\u{1}\(sealed.base64EncodedString())")
                        return
                    }
                    guard !password.isEmpty, seen.insert("\(realm)\u{1}\(username)\u{1}\(password)").inserted else { return }
                    let address = origin.isEmpty ? realm : origin
                    out.append(
                        ImportedLogin(
                            title: URL(string: address)?.host() ?? address, url: address, username: username,
                            password: password,
                            notes: (try? BrowserKeychain.decrypt(SQLiteCopy.blob(row, 4), key: key)) ?? ""))
                }
            }
        }
        return (out, unopened.count)
    }

    /// Chromium counts microseconds from 1601-01-01
    static func date(_ raw: Int64) -> Date {
        Date(timeIntervalSince1970: Double(raw) / 1_000_000 - 11_644_473_600)
    }
}
