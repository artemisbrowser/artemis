// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import CryptoKit
import Foundation

/// counts and non-fatal notices from an Apple Passwords CSV, CXF JSON, or ZIP import
nonisolated struct ApplePasswordsImportReport: Sendable, Equatable {
    var passwordsImported = 0
    var passwordsUpdated = 0
    var totpImported = 0
    var notesImported = 0
    var passkeysImported = 0
    var cardsImported = 0
    var skipped = 0
    var warnings: [String] = []

    var totalImported: Int {
        passwordsImported + passwordsUpdated + passkeysImported + cardsImported
    }

    mutating func merge(_ other: ApplePasswordsImportReport) {
        passwordsImported += other.passwordsImported
        passwordsUpdated += other.passwordsUpdated
        totpImported += other.totpImported
        notesImported += other.notesImported
        passkeysImported += other.passkeysImported
        cardsImported += other.cardsImported
        skipped += other.skipped
        for warning in other.warnings where !warnings.contains(warning) {
            warnings.append(warning)
        }
    }

    /// compact single-line summary for status bars and settings feedback
    var summaryLine: String {
        var parts: [String] = []
        if passwordsImported > 0 { parts.append(Self.count(passwordsImported, "password")) }
        if passwordsUpdated > 0 { parts.append("\(Self.count(passwordsUpdated, "password")) updated") }
        if totpImported > 0 { parts.append(Self.count(totpImported, "verification code")) }
        if notesImported > 0 { parts.append(Self.count(notesImported, "note")) }
        if passkeysImported > 0 { parts.append(Self.count(passkeysImported, "passkey")) }
        if cardsImported > 0 { parts.append(Self.count(cardsImported, "card")) }
        if parts.isEmpty {
            return skipped > 0
                ? "Nothing new to import (\(Self.count(skipped, "duplicate or unusable item")) skipped)."
                : "No importable items were found in that file."
        }
        var line = "Imported " + parts.joined(separator: ", ")
        if skipped > 0 { line += " (\(skipped) skipped)" }
        return line + "."
    }

    private static func count(_ n: Int, _ noun: String) -> String {
        "\(n.formatted(.number.grouping(.automatic))) \(noun)\(n == 1 ? "" : "s")"
    }
}

nonisolated enum ApplePasswordsImportError: Error, LocalizedError, Equatable, Sendable {
    case fileTooLarge(maxMB: Int)
    case unrecognizedFormat
    case permissionDenied
    case unreadable(String)
    case storeUnavailable

    var errorDescription: String? {
        switch self {
        case .fileTooLarge(let maxMB):
            "That file is larger than the \(maxMB) MB import limit."
        case .unrecognizedFormat:
            "Artemis couldn't recognise that export. Choose a CSV, FIDO CXF JSON, or ZIP exported from Apple Passwords."
        case .permissionDenied:
            "macOS won't let Artemis read files in that folder. Move the export into Downloads and import it from there."
        case .unreadable(let detail):
            "That file couldn't be read: \(detail)"
        case .storeUnavailable:
            "Artemis couldn't open its keychain items, so nothing was imported. Quit and reopen Artemis, then try again."
        }
    }
}

/// imports logins, TOTP verification codes, notes, P-256 passkeys, and payment cards from
/// Apple Passwords CSV, FIDO Credential Exchange Format (CXF 1.0) JSON, or Safari/Passwords ZIP archives
enum ApplePasswordsImport {
    nonisolated static let maxFileBytes = 50 * 1024 * 1024

    /// temporary unpack root for zip imports; emptied on launch if a crash left anything behind
    nonisolated static var exports: URL {
        FileManager.default.temporaryDirectory.appending(path: "\(AppStorageLocation.folderName) Passwords Exports")
    }

    private nonisolated struct ParsedPasskey: Sendable {
        let passkey: SavedPasskey
        let rawKey: Data
    }

    private nonisolated struct ParsedCard: Sendable {
        let number: String
        let holder: String
        let month: Int
        let year: Int
    }

    private nonisolated struct ParsedCXF: Sendable {
        var logins: [PasswordStore.ImportEntry?] = []
        var passkeys: [ParsedPasskey] = []
        var cards: [ParsedCard] = []
        var skipped = 0
        var warnings: [String] = []
    }

    // MARK: - App Launch

    static var passwordsAppURL: URL? {
        let standard = URL(fileURLWithPath: "/System/Applications/Passwords.app")
        if FileManager.default.fileExists(atPath: standard.path) { return standard }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords")
    }

    /// opens Apple Passwords via public Launch Services APIs; false if the app isn't present
    @discardableResult
    static func openPasswordsApp() async -> Bool {
        guard let appURL = passwordsAppURL else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            return true
        } catch {
            debugLog("apple passwords: failed to open Passwords.app: \(error)")
            return false
        }
    }

    // MARK: - File Dispatch

    /// imports a `.csv`, `.json` (FIDO CXF), or `.zip` export from Apple Passwords into `profile`
    static func importFile(
        _ url: URL, into profile: UUID, passwordStore: PasswordStore? = nil,
        autofillStore: AutofillStore? = nil
    ) async throws -> ApplePasswordsImportReport {
        let passwordStore = passwordStore ?? .shared
        let autofillStore = autofillStore ?? .shared
        guard !passwordStore.isUnreadable else { throw ApplePasswordsImportError.storeUnavailable }
        let ext = url.pathExtension.lowercased()
        if ext == "zip" {
            return try await importZip(url, into: profile, passwordStore: passwordStore, autofillStore: autofillStore)
        }
        let data = try await Task.detached(priority: .userInitiated) { try Self.readData(at: url) }.value
        if ext == "json" || Self.looksLikeJSON(data) {
            do {
                return try await importCXF(
                    data, into: profile, passwordStore: passwordStore, autofillStore: autofillStore)
            } catch ApplePasswordsImportError.unrecognizedFormat where ext != "json" {
                // fall through to CSV if a non-.json file merely started with '{'
            }
        }
        let text = try Self.decodeText(data)
        return try await importCSV(text, into: profile, passwordStore: passwordStore)
    }

    /// imports a CSV string through `PasswordStore` and maps its counts to a report
    static func importCSV(
        _ text: String, into profile: UUID, passwordStore: PasswordStore? = nil
    ) async throws -> ApplePasswordsImportReport {
        let passwordStore = passwordStore ?? .shared
        guard !passwordStore.isUnreadable else { throw ApplePasswordsImportError.storeUnavailable }
        guard text.utf8.count <= maxFileBytes else {
            throw ApplePasswordsImportError.fileTooLarge(maxMB: maxFileBytes / (1024 * 1024))
        }
        guard let summary = await passwordStore.importCSV(text, into: profile) else {
            throw ApplePasswordsImportError.unrecognizedFormat
        }
        return ApplePasswordsImportReport(
            passwordsImported: summary.added,
            passwordsUpdated: summary.updated,
            totpImported: summary.totpImported,
            notesImported: summary.notesImported,
            skipped: summary.skipped)
    }

    /// parses and imports FIDO Credential Exchange Format (CXF 1.0) JSON data into `profile`
    static func importCXF(
        _ data: Data, into profile: UUID, passwordStore: PasswordStore? = nil,
        autofillStore: AutofillStore? = nil
    ) async throws -> ApplePasswordsImportReport {
        let passwordStore = passwordStore ?? .shared
        let autofillStore = autofillStore ?? .shared
        guard !passwordStore.isUnreadable else { throw ApplePasswordsImportError.storeUnavailable }
        guard data.count <= maxFileBytes else {
            throw ApplePasswordsImportError.fileTooLarge(maxMB: maxFileBytes / (1024 * 1024))
        }
        let parsed = try await Task.detached(priority: .userInitiated) {
            try Self.parseCXF(data, profile: profile)
        }.value

        var report = ApplePasswordsImportReport(skipped: parsed.skipped, warnings: parsed.warnings)
        if !parsed.logins.isEmpty {
            guard let summary = await passwordStore.importEntries(parsed.logins, into: profile) else {
                throw ApplePasswordsImportError.storeUnavailable
            }
            report.passwordsImported += summary.added
            report.passwordsUpdated += summary.updated
            report.totpImported += summary.totpImported
            report.notesImported += summary.notesImported
            report.skipped += summary.skipped
        }

        var conflictingPasskeys = 0
        for entry in parsed.passkeys {
            let owned = passwordStore.passkeys(in: profile)
            if let collision = passwordStore.passkeys.first(where: { $0.id == entry.passkey.id }) {
                let belongsHere = owned.contains { $0.id == collision.id }
                if !belongsHere
                    || collision.rpID != entry.passkey.rpID
                    || collision.userHandle != entry.passkey.userHandle
                {
                    conflictingPasskeys += 1
                    report.skipped += 1
                    continue
                }
            }
            let existing = owned.first {
                $0.id == entry.passkey.id
                    || ($0.rpID == entry.passkey.rpID && $0.userHandle == entry.passkey.userHandle)
            }
            if let existing, passwordStore.passkeyKey(existing) == entry.rawKey {
                report.skipped += 1
                continue
            }
            if passwordStore.add(entry.passkey, key: entry.rawKey) {
                report.passkeysImported += 1
            } else {
                report.skipped += 1
            }
        }
        if conflictingPasskeys > 0 {
            report.warnings.append(
                "Skipped \(Self.plural(conflictingPasskeys, "passkey")) whose credential ID already belongs to another profile or account."
            )
        }

        if !parsed.cards.isEmpty {
            if autofillStore.isUnreadable {
                report.skipped += parsed.cards.count
                report.warnings.append("Payment cards were skipped because Artemis couldn't open its autofill store.")
            } else {
                for card in parsed.cards {
                    if let existing = autofillStore.card(numbered: card.number, in: profile) {
                        let sameHolder = card.holder.isEmpty || existing.holder == card.holder
                        let sameExpiry = existing.expiryMonth == card.month && existing.expiryYear == card.year
                        if sameHolder && sameExpiry {
                            report.skipped += 1
                            continue
                        }
                        var updated = existing
                        if !card.holder.isEmpty { updated.holder = card.holder }
                        updated.expiryMonth = card.month
                        updated.expiryYear = card.year
                        if autofillStore.save(updated, number: nil) {
                            report.cardsImported += 1
                        } else {
                            report.skipped += 1
                        }
                    } else {
                        let record = SavedCard(
                            holder: card.holder, expiryMonth: card.month, expiryYear: card.year,
                            brand: CardBrand(number: card.number), last4: String(card.number.suffix(4)),
                            profileID: PasswordStore.stored(profile))
                        if autofillStore.save(record, number: card.number) {
                            report.cardsImported += 1
                        } else {
                            report.skipped += 1
                        }
                    }
                }
            }
        }

        debugLog(
            "apple passwords: cxf imported \(report.passwordsImported) logins, \(report.totpImported) codes, \(report.passkeysImported) passkeys, \(report.cardsImported) cards, \(report.skipped) skipped"
        )
        return report
    }

    // MARK: - Zip Archives

    private static func importZip(
        _ url: URL, into profile: UUID, passwordStore: PasswordStore, autofillStore: AutofillStore
    ) async throws -> ApplePasswordsImportReport {
        try await Task.detached(priority: .userInitiated) {
            let archiveData = try Self.readData(at: url)
            try Self.verifyZipUncompressedSize(archiveData)
        }.value
        let destination = exports.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }

        let extracted = try await Task.detached(priority: .userInitiated) { () async throws -> [URL] in
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            guard await ZipArchive.extract(url, to: destination) else {
                throw ApplePasswordsImportError.unrecognizedFormat
            }
            let rootPath = destination.resolvingSymlinksInPath().path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            let enumerator = FileManager.default.enumerator(
                at: destination, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            var files: [URL] = []
            while let item = enumerator?.nextObject() as? URL {
                let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
                let resolved = item.resolvingSymlinksInPath()
                guard resolved.path.hasPrefix(prefix) else { continue }
                let name = item.lastPathComponent.lowercased()
                guard !name.hasPrefix("._"), !item.path.lowercased().contains("/__macosx/") else { continue }
                if name.hasSuffix(".json") || name.hasSuffix(".csv") {
                    files.append(resolved)
                }
            }
            return files.sorted { lhs, rhs in
                let lName = lhs.lastPathComponent.lowercased()
                let rName = rhs.lastPathComponent.lowercased()
                let lPref = lName.hasSuffix("passwords.csv") ? 0 : (lName.hasSuffix(".json") ? 1 : 2)
                let rPref = rName.hasSuffix("passwords.csv") ? 0 : (rName.hasSuffix(".json") ? 1 : 2)
                return lPref != rPref ? lPref < rPref : lhs.path < rhs.path
            }
        }.value

        var combined = ApplePasswordsImportReport()
        var totalBytes = 0
        var recognized = 0

        for file in extracted {
            let data: Data
            do {
                data = try await Task.detached(priority: .userInitiated) { try Self.readData(at: file) }.value
            } catch let error as ApplePasswordsImportError {
                if case .fileTooLarge = error { throw error }
                continue
            } catch {
                continue
            }
            totalBytes += data.count
            guard totalBytes <= maxFileBytes else {
                throw ApplePasswordsImportError.fileTooLarge(maxMB: maxFileBytes / (1024 * 1024))
            }
            let ext = file.pathExtension.lowercased()
            if ext == "json" {
                do {
                    let part = try await importCXF(
                        data, into: profile, passwordStore: passwordStore, autofillStore: autofillStore)
                    combined.merge(part)
                    recognized += 1
                } catch ApplePasswordsImportError.unrecognizedFormat {
                    continue
                }
            } else if ext == "csv" {
                let text: String
                do {
                    text = try Self.decodeText(data)
                } catch {
                    continue
                }
                do {
                    let part = try await importCSV(text, into: profile, passwordStore: passwordStore)
                    combined.merge(part)
                    recognized += 1
                } catch ApplePasswordsImportError.unrecognizedFormat {
                    continue
                }
            }
        }

        guard recognized > 0 else { throw ApplePasswordsImportError.unrecognizedFormat }
        return combined
    }

    /// sums central-directory uncompressed entry sizes and rejects archives exceeding `maxFileBytes`
    nonisolated private static func verifyZipUncompressedSize(_ data: Data) throws {
        let bytes = [UInt8](data)
        let count = bytes.count
        guard count >= 22 else { throw ApplePasswordsImportError.unrecognizedFormat }

        func u16(_ offset: Int) -> UInt16 {
            UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
        }
        func u64(_ offset: Int) -> UInt64 {
            UInt64(u32(offset)) | (UInt64(u32(offset + 4)) << 32)
        }

        let minStart = max(0, count - 65_557)
        var eocdOffset: Int?
        for i in stride(from: count - 22, through: minStart, by: -1) {
            if u32(i) == 0x0605_4b50 {
                let commentLen = Int(u16(i + 20))
                if i + 22 + commentLen == count {
                    eocdOffset = i
                    break
                }
            }
        }
        guard let eocd = eocdOffset else { throw ApplePasswordsImportError.unrecognizedFormat }

        var cdSize = UInt64(u32(eocd + 12))
        var cdOffset = UInt64(u32(eocd + 16))
        if cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            guard eocd >= 20, u32(eocd - 20) == 0x0706_4b50 else {
                throw ApplePasswordsImportError.unrecognizedFormat
            }
            guard let z64Offset = Int(exactly: u64(eocd - 12)),
                z64Offset >= 0, z64Offset + 56 <= count, u32(z64Offset) == 0x0606_4b50
            else {
                throw ApplePasswordsImportError.unrecognizedFormat
            }
            cdSize = u64(z64Offset + 40)
            cdOffset = u64(z64Offset + 48)
        }

        let (cdEnd, endOverflow) = cdOffset.addingReportingOverflow(cdSize)
        guard !endOverflow, let start = Int(exactly: cdOffset), let end = Int(exactly: cdEnd),
            start <= end, end <= count
        else {
            throw ApplePasswordsImportError.unrecognizedFormat
        }

        var cursor = start
        var totalUncompressed: UInt64 = 0
        let limit = UInt64(maxFileBytes)

        while cursor < end {
            guard cursor + 46 <= end, u32(cursor) == 0x0201_4b50 else {
                throw ApplePasswordsImportError.unrecognizedFormat
            }
            let uncompressed32 = u32(cursor + 24)
            let nameLen = Int(u16(cursor + 28))
            let extraLen = Int(u16(cursor + 30))
            let commentLen = Int(u16(cursor + 32))
            let extraStart = cursor + 46 + nameLen
            let next = extraStart + extraLen + commentLen
            guard next <= end else { throw ApplePasswordsImportError.unrecognizedFormat }

            var entrySize = UInt64(uncompressed32)
            if uncompressed32 == 0xFFFF_FFFF {
                var extraCursor = extraStart
                let extraEnd = extraStart + extraLen
                var foundSize: UInt64?
                while extraCursor + 4 <= extraEnd {
                    let headerID = u16(extraCursor)
                    let dataLen = Int(u16(extraCursor + 2))
                    let payloadStart = extraCursor + 4
                    guard payloadStart + dataLen <= extraEnd else { break }
                    if headerID == 0x0001, dataLen >= 8 {
                        foundSize = u64(payloadStart)
                        break
                    }
                    extraCursor = payloadStart + dataLen
                }
                guard let foundSize else {
                    throw ApplePasswordsImportError.fileTooLarge(maxMB: maxFileBytes / (1024 * 1024))
                }
                entrySize = foundSize
            }

            let (sum, sumOverflow) = totalUncompressed.addingReportingOverflow(entrySize)
            if sumOverflow || sum > limit {
                throw ApplePasswordsImportError.fileTooLarge(maxMB: maxFileBytes / (1024 * 1024))
            }
            totalUncompressed = sum
            cursor = next
        }
    }

    // MARK: - FIDO CXF 1.0 Parser

    /// parses FIDO Credential Exchange Format 1.0 JSON and Apple Passwords JSON export variants
    nonisolated private static func parseCXF(_ data: Data, profile: UUID) throws -> ParsedCXF {
        let stripped = Self.stripUTF8BOM(data)
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: stripped)
        } catch {
            throw ApplePasswordsImportError.unrecognizedFormat
        }
        guard let root = jsonObject as? [String: Any] else {
            throw ApplePasswordsImportError.unrecognizedFormat
        }

        var rawItems: [[String: Any]] = []
        var seenItemIDs: Set<String> = []
        var recognizedContainer = false

        func appendItem(_ item: [String: Any]) {
            if let id = item["id"] as? String, !id.isEmpty {
                guard seenItemIDs.insert(id).inserted else { return }
            }
            rawItems.append(item)
        }

        func collectFromCollections(_ collections: [[String: Any]], depth: Int) {
            guard depth < 16 else { return }
            for collection in collections {
                if let nestedItems = collection["items"] as? [[String: Any]] {
                    nestedItems.forEach(appendItem)
                }
                if let sub = collection["subCollections"] as? [[String: Any]] {
                    collectFromCollections(sub, depth: depth + 1)
                }
            }
        }

        if let accounts = root["accounts"] as? [[String: Any]] {
            recognizedContainer = true
            for account in accounts {
                if let items = account["items"] as? [[String: Any]] {
                    items.forEach(appendItem)
                }
                if let collections = account["collections"] as? [[String: Any]] {
                    collectFromCollections(collections, depth: 0)
                }
            }
        }
        if let topItems = root["items"] as? [[String: Any]] {
            recognizedContainer = true
            topItems.forEach(appendItem)
        }
        if let topCollections = root["collections"] as? [[String: Any]] {
            recognizedContainer = true
            collectFromCollections(topCollections, depth: 0)
        }
        guard recognizedContainer else { throw ApplePasswordsImportError.unrecognizedFormat }

        var parsed = ParsedCXF()
        var unsupportedPasskeys = 0
        var standaloneNotes = 0
        var standaloneTOTP = 0
        var invalidCards = 0

        for item in rawItems {
            let title = Self.fieldString(item["title"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            let created = Self.timestamp(item["creationAt"] ?? item["createdAt"]) ?? Date()
            let credentials = item["credentials"] as? [[String: Any]] ?? []

            var noteParts: [String] = []
            for key in ["notes", "note"] {
                if let text = Self.normalizedNote(Self.fieldString(item[key])) { noteParts.append(text) }
            }
            var itemTOTP: OneTimeCode?
            var fallbackRPID: String?

            for cred in credentials {
                let kind = Self.credentialKind(cred)
                switch kind {
                case "note", "secure-note", "securenote":
                    let body = Self.fieldString(cred["content"])
                        ?? Self.fieldString(cred["note"])
                        ?? Self.fieldString(cred["text"])
                        ?? Self.fieldString(cred["value"])
                    if let text = Self.normalizedNote(body), !noteParts.contains(text) {
                        noteParts.append(text)
                    }
                case "totp", "otp", "one-time-password":
                    if itemTOTP == nil {
                        itemTOTP = Self.totp(from: cred, fallbackLabel: title)
                    }
                case "passkey", "webauthn", "fido2":
                    if fallbackRPID == nil,
                        let rp = (cred["rpId"] as? String ?? cred["rpID"] as? String)?
                            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                        !rp.isEmpty
                    {
                        fallbackRPID = rp
                    }
                default:
                    break
                }
            }

            let combinedNotes = noteParts.isEmpty ? nil : noteParts.joined(separator: "\n\n")
            let itemURLs = Self.urls(from: item)
            var handled = false

            for cred in credentials {
                let kind = Self.credentialKind(cred)
                switch kind {
                case "basic-auth", "basicauth", "basic_auth", "password", "login":
                    handled = true
                    let username = (Self.fieldString(cred["userName"])
                        ?? Self.fieldString(cred["username"])
                        ?? Self.fieldString(cred["user"])
                        ?? Self.fieldString(cred["login"])
                        ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let password = Self.fieldString(cred["password"]) ?? ""
                    var rawURLs = Self.urls(from: cred) + itemURLs
                    if rawURLs.isEmpty, let rp = fallbackRPID { rawURLs = ["https://\(rp)"] }
                    let origins = PasswordStore.origins(from: rawURLs.joined(separator: "\n"))
                    guard !password.isEmpty, !origins.isEmpty else {
                        parsed.skipped += 1
                        continue
                    }
                    let codeData = itemTOTP.map { Data($0.setup.utf8) }
                    for origin in origins {
                        parsed.logins.append(
                            PasswordStore.ImportEntry(
                                origin: origin, username: username, password: password,
                                code: codeData, title: title, notes: combinedNotes))
                    }

                case "passkey", "webauthn", "fido2":
                    handled = true
                    if let entry = Self.parsePasskey(cred, created: created, profile: profile) {
                        parsed.passkeys.append(entry)
                    } else {
                        unsupportedPasskeys += 1
                        parsed.skipped += 1
                    }

                case "credit-card", "creditcard", "credit_card", "card", "payment-card":
                    handled = true
                    if let card = Self.parseCard(cred) {
                        parsed.cards.append(card)
                    } else {
                        invalidCards += 1
                        parsed.skipped += 1
                    }

                case "totp", "otp", "one-time-password", "note", "secure-note", "securenote":
                    break

                default:
                    parsed.skipped += 1
                }
            }

            if !handled {
                if combinedNotes != nil {
                    standaloneNotes += 1
                    parsed.skipped += 1
                } else if itemTOTP != nil {
                    standaloneTOTP += 1
                    parsed.skipped += 1
                } else if credentials.isEmpty {
                    parsed.skipped += 1
                }
            }
        }

        if unsupportedPasskeys > 0 {
            parsed.warnings.append(
                "Skipped \(Self.plural(unsupportedPasskeys, "passkey")) with an unsupported key format.")
        }
        if standaloneNotes > 0 {
            parsed.warnings.append(
                "Skipped \(Self.plural(standaloneNotes, "standalone note")) without a website login.")
        }
        if standaloneTOTP > 0 {
            parsed.warnings.append(
                "Skipped \(Self.plural(standaloneTOTP, "verification code")) without a website login.")
        }
        if invalidCards > 0 {
            parsed.warnings.append(
                "Skipped \(Self.plural(invalidCards, "card")) with an invalid number or expiry date.")
        }
        return parsed
    }

    // MARK: - CXF Field Helpers

    nonisolated private static func credentialKind(_ cred: [String: Any]) -> String {
        (cred["type"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// reads either a plain string or a FIDO CXF EditableField object (`{"value": "..."}`)
    nonisolated private static func fieldString(_ raw: Any?) -> String? {
        if let text = raw as? String { return text }
        if let dict = raw as? [String: Any], let value = dict["value"] as? String { return value }
        return nil
    }

    nonisolated private static func intValue(_ raw: Any?) -> Int? {
        if let n = raw as? Int { return n }
        if let n = raw as? Double { return Int(n) }
        if let text = fieldString(raw)?.trimmingCharacters(in: .whitespacesAndNewlines) { return Int(text) }
        return nil
    }

    nonisolated private static func timestamp(_ raw: Any?) -> Date? {
        if let seconds = raw as? Double { return Date(timeIntervalSince1970: seconds) }
        if let seconds = raw as? Int { return Date(timeIntervalSince1970: TimeInterval(seconds)) }
        return nil
    }

    nonisolated private static func normalizedNote(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    nonisolated private static func urls(from dict: [String: Any]) -> [String] {
        var out: [String] = []
        func collect(_ value: Any?) {
            if let text = fieldString(value), !text.isEmpty {
                out.append(text)
            } else if let array = value as? [Any] {
                for element in array {
                    if let text = fieldString(element), !text.isEmpty {
                        out.append(text)
                    } else if let nested = element as? [String: Any],
                        let url = fieldString(nested["url"] ?? nested["uri"] ?? nested["value"]),
                        !url.isEmpty
                    {
                        out.append(url)
                    }
                }
            }
        }
        collect(dict["urls"])
        collect(dict["url"])
        if let scope = dict["scope"] as? [String: Any] {
            collect(scope["urls"])
            collect(scope["url"])
        }
        return out
    }

    nonisolated private static func totp(from dict: [String: Any], fallbackLabel: String?) -> OneTimeCode? {
        for key in ["uri", "otpauth", "url"] {
            if let raw = fieldString(dict[key]), let code = OneTimeCode(raw) { return code }
        }
        guard let rawSecret = fieldString(dict["secret"]) else { return nil }
        let secret = rawSecret.filter { !" -\t\n\r".contains($0) }.uppercased()
        guard !secret.isEmpty else { return nil }
        let digits = intValue(dict["digits"]) ?? 6
        let period = intValue(dict["period"]) ?? 30
        let rawAlg = fieldString(dict["algorithm"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let algorithm: String
        if rawAlg.isEmpty {
            algorithm = OneTimeCode.Algorithm.sha1.rawValue
        } else {
            let normalized = rawAlg.uppercased().replacingOccurrences(of: "-", with: "")
            guard let parsedAlg = OneTimeCode.Algorithm(rawValue: normalized) else { return nil }
            algorithm = parsedAlg.rawValue
        }
        var components = URLComponents()
        components.scheme = "otpauth"
        components.host = "totp"
        let issuer = fieldString(dict["issuer"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let account = (fieldString(dict["username"])
            ?? fieldString(dict["userName"])
            ?? fieldString(dict["accountName"])
            ?? fallbackLabel
            ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let label = [issuer, account].filter { !$0.isEmpty }.joined(separator: ":")
        components.path = "/" + (label.isEmpty ? "Account" : label)
        var query = [
            URLQueryItem(name: "secret", value: secret),
            URLQueryItem(name: "digits", value: String(digits)),
            URLQueryItem(name: "period", value: String(period)),
            URLQueryItem(name: "algorithm", value: algorithm),
        ]
        if !issuer.isEmpty { query.append(URLQueryItem(name: "issuer", value: issuer)) }
        components.queryItems = query
        return components.string.flatMap(OneTimeCode.init)
    }

    /// accepts P-256 private keys in PKCS#8 DER, SEC1 DER, 32-byte raw, or 97-byte X9.63 format
    nonisolated private static func parsePasskey(
        _ cred: [String: Any], created: Date, profile: UUID
    ) -> ParsedPasskey? {
        guard let rawID = fieldString(cred["credentialId"]) ?? fieldString(cred["id"]),
            let idData = decodeBase64(rawID), !idData.isEmpty,
            let rawRP = (fieldString(cred["rpId"]) ?? fieldString(cred["rpID"]) ?? fieldString(cred["relyingParty"]))?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            !rawRP.isEmpty, !PasswordStore.isIPAddress(rawRP),
            rawRP == "localhost" || PasswordStore.registrableDomain(rawRP) != nil,
            let rawHandle = fieldString(cred["userHandle"]),
            let handleData = decodeBase64(rawHandle), !handleData.isEmpty,
            let rawKeyText = fieldString(cred["key"]) ?? fieldString(cred["privateKey"]),
            let keyData = decodeBase64(rawKeyText),
            let privateKey = parseP256Key(keyData)
        else { return nil }

        let userName = (fieldString(cred["userName"]) ?? fieldString(cred["username"]) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (fieldString(cred["userDisplayName"]) ?? fieldString(cred["displayName"]) ?? userName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let passkey = SavedPasskey(
            id: idData.base64URL, rpID: rawRP, userHandle: handleData.base64URL,
            userName: userName, displayName: displayName, created: created, enclave: false,
            profileID: PasswordStore.stored(profile))
        return ParsedPasskey(passkey: passkey, rawKey: privateKey.rawRepresentation)
    }

    nonisolated private static func parseP256Key(_ data: Data) -> P256.Signing.PrivateKey? {
        if let key = try? P256.Signing.PrivateKey(derRepresentation: data) { return key }
        if data.count == 32, let key = try? P256.Signing.PrivateKey(rawRepresentation: data) { return key }
        if data.count == 97, let key = try? P256.Signing.PrivateKey(x963Representation: data) { return key }
        return nil
    }

    nonisolated private static func parseCard(_ cred: [String: Any]) -> ParsedCard? {
        guard let rawNumber = fieldString(cred["number"]) ?? fieldString(cred["cardNumber"]) else { return nil }
        let digits = rawNumber.filter(\.isNumber)
        guard CardBrand.isValid(digits), let expiry = parseExpiry(cred) else { return nil }
        let holder = (fieldString(cred["fullName"])
            ?? fieldString(cred["cardholderName"])
            ?? fieldString(cred["holder"])
            ?? fieldString(cred["name"])
            ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedCard(number: digits, holder: holder, month: expiry.month, year: expiry.year)
    }

    nonisolated private static func parseExpiry(_ cred: [String: Any]) -> (month: Int, year: Int)? {
        if let m = intValue(cred["expiryMonth"] ?? cred["expirationMonth"] ?? cred["month"]),
            let y = intValue(cred["expiryYear"] ?? cred["expirationYear"] ?? cred["year"])
        {
            return normalizedExpiry(month: m, year: y)
        }
        guard let raw = fieldString(cred["expiryDate"] ?? cred["expirationDate"] ?? cred["expiry"])?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty
        else { return nil }

        let parts = raw.split(whereSeparator: { $0 == "-" || $0 == "/" }).map(String.init)
        if parts.count >= 2, let first = Int(parts[0]), let second = Int(parts[1]) {
            if parts[0].count == 4 {
                return normalizedExpiry(month: second, year: first)
            }
            return normalizedExpiry(month: first, year: second)
        }
        let digits = raw.filter(\.isNumber)
        if digits.count == 6, let y = Int(digits.prefix(4)), let m = Int(digits.suffix(2)) {
            return normalizedExpiry(month: m, year: y)
        }
        return nil
    }

    nonisolated private static func normalizedExpiry(month: Int, year: Int) -> (month: Int, year: Int)? {
        let fullYear = (0...99).contains(year) ? 2000 + year : year
        guard (1...12).contains(month), (2000...2199).contains(fullYear) else { return nil }
        return (month, fullYear)
    }

    /// decodes base64url, standard base64, or PEM-wrapped base64 bodies
    nonisolated private static func decodeBase64(_ text: String) -> Data? {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("-----") }
        let stripped = lines.joined()
            .filter { !$0.isWhitespace && $0 != "=" }
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard !stripped.isEmpty else { return nil }
        let padded = stripped + String(repeating: "=", count: (4 - stripped.count % 4) % 4)
        return Data(base64Encoded: padded)
    }

    // MARK: - File I/O Helpers

    nonisolated private static func checkFileSize(at url: URL) throws {
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > maxFileBytes {
            throw ApplePasswordsImportError.fileTooLarge(maxMB: maxFileBytes / (1024 * 1024))
        }
    }

    /// coordinated read so iCloud-offloaded files download first, enforcing the 50 MB size cap
    nonisolated private static func readData(at url: URL) throws -> Data {
        try checkFileSize(at: url)
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readable in
            result = Result {
                try Self.checkFileSize(at: readable)
                return try Data(contentsOf: readable)
            }
        }
        if let coordinationError { throw Self.mapReadError(coordinationError) }
        let data: Data
        do {
            data = try result.get()
        } catch let error as ApplePasswordsImportError {
            throw error
        } catch {
            throw Self.mapReadError(error)
        }
        guard data.count <= maxFileBytes else {
            throw ApplePasswordsImportError.fileTooLarge(maxMB: maxFileBytes / (1024 * 1024))
        }
        return data
    }

    nonisolated private static func mapReadError(_ error: Error) -> ApplePasswordsImportError {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        if (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EPERM))
            || (underlying?.domain == NSPOSIXErrorDomain && underlying?.code == Int(EPERM))
        {
            return .permissionDenied
        }
        return .unreadable(error.localizedDescription)
    }

    nonisolated private static func stripUTF8BOM(_ data: Data) -> Data {
        data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
    }

    nonisolated private static func looksLikeJSON(_ data: Data) -> Bool {
        let body = stripUTF8BOM(data)
        for byte in body {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D: continue
            case UInt8(ascii: "{"): return true
            default: return false
            }
        }
        return false
    }

    /// UTF-8, UTF-16 (with BOM), or Windows-1252
    nonisolated private static func decodeText(_ data: Data) throws -> String {
        let unicode = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        for encoding: String.Encoding in unicode ? [.utf16] : [.utf8, .windowsCP1252] {
            if let text = String(data: data, encoding: encoding) { return text }
        }
        throw ApplePasswordsImportError.unreadable("Unsupported text encoding.")
    }

    nonisolated private static func plural(_ n: Int, _ noun: String) -> String {
        "\(n) \(noun)\(n == 1 ? "" : "s")"
    }
}
