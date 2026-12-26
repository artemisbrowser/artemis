// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import WebKit

/// a capability a site must ask for, answered once per site and remembered
nonisolated enum SitePermission: String, Codable, CaseIterable, Identifiable, Sendable {
    case camera
    case microphone
    case location
    case notifications
    case downloads

    var id: String { rawValue }

    var label: String {
        switch self {
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .location: "Location"
        case .notifications: "Notifications"
        case .downloads: "Downloads"
        }
    }

    var icon: String {
        switch self {
        case .camera: "video"
        case .microphone: "mic"
        case .location: "location"
        case .notifications: "bell"
        case .downloads: "arrow.down.circle"
        }
    }

    /// `icon` for a site that was refused
    var blockedIcon: String {
        self == .downloads ? "xmark.circle" : "\(icon).slash"
    }

    /// what the prompt says the site is asking for
    var request: String {
        switch self {
        case .camera: "use your camera"
        case .microphone: "use your microphone"
        case .location: "know your location"
        case .notifications: "send you notifications"
        case .downloads: "download files"
        }
    }
}

nonisolated enum PermissionDecision: String, Codable, Sendable {
    case allow
    case deny
}

/// one site's remembered answers
nonisolated struct SitePermissionRecord: Codable, Identifiable, Sendable {
    /// scheme + host + non-default port, e.g. `https://meet.google.com`
    var origin: String
    var decisions: [SitePermission: PermissionDecision]
    var updated: Date

    var id: String { origin }
}

/// one profile's remembered answers behind `PermissionPrompt`; `TabManager` queues the
/// live requests. its incognito windows' answers stay in memory
@MainActor
@Observable
final class SitePermissionStore {
    private(set) var records: [String: SitePermissionRecord] = [:]
    /// answers given in incognito, never written
    private var ephemeral: [String: SitePermissionRecord] = [:]
    @ObservationIgnored let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
        records = AppStorageLocation.loadRows([String: SitePermissionRecord].self, from: fileURL) ?? [:]
    }

    /// the remembered answer, or nil if the site has never been asked. incognito
    /// answers take precedence over the saved ones, of which only a refusal carries over
    func decision(for origin: String, _ permission: SitePermission, ephemeral isEphemeral: Bool)
        -> PermissionDecision?
    {
        guard isEphemeral else { return records[origin]?.decisions[permission] }
        return ephemeral[origin]?.decisions[permission] ?? records[origin]?.decisions[permission].flatMap { $0 == .deny ? $0 : nil }
    }

    func set(
        _ decision: PermissionDecision, for origin: String, _ permission: SitePermission,
        ephemeral isEphemeral: Bool
    ) {
        if isEphemeral {
            var record = ephemeral[origin] ?? SitePermissionRecord(
                origin: origin, decisions: [:], updated: Date())
            record.decisions[permission] = decision
            record.updated = Date()
            ephemeral[origin] = record
            return
        }
        var record = records[origin] ?? SitePermissionRecord(
            origin: origin, decisions: [:], updated: Date())
        record.decisions[permission] = decision
        record.updated = Date()
        records[origin] = record
        save()
    }

    static let blocksSeededKey = "sitePermissions.blocksSeeded", blocksOwedKey = "sitePermissions.blocksOwed"

    /// every profile existing when answers became per profile gets the app-wide blocks once, never the grants.
    /// Each is owed them until its copy is on disk, one a lost session left out while that session may come back.
    /// Call before anyone can answer or forget a site in `profiles`
    static func copyOwedBlocks(into profiles: [Profile]) {
        let defaults = UserDefaults.standard, isWhole = !SessionStore.awaitsRecovery()
        guard !defaults.bool(forKey: blocksSeededKey), let home = profiles.first(where: \.isDefault) else { return }
        let others = profiles.filter { !$0.isDefault }, ids = others.map(\.id.uuidString)
        if defaults.stringArray(forKey: blocksOwedKey) == nil {
            defaults.set(ids + (isWhole ? [] : Profile.folderIDs().map(\.uuidString)), forKey: blocksOwedKey)
            // without the list on disk a later launch would copy again, over what was forgotten since
            guard defaults.synchronize() else { return defaults.removeObject(forKey: blocksOwedKey) }
        }
        var owed = Set(defaults.stringArray(forKey: blocksOwedKey) ?? [])
        for profile in others where owed.contains(profile.id.uuidString) {
            if profile.sitePermissions.takeBlocks(of: home.sitePermissions.records) { owed.remove(profile.id.uuidString) }
        }
        if isWhole { owed.formIntersection(ids) }
        defaults.set(Array(owed), forKey: blocksOwedKey)
        guard owed.isEmpty else { return }
        defaults.set(true, forKey: blocksSeededKey)
        defaults.removeObject(forKey: blocksOwedKey)
    }

    /// a deleted profile is owed nothing, should its id come back
    static func forgetOwedBlocks(of profile: UUID) {
        guard let owed = UserDefaults.standard.stringArray(forKey: blocksOwedKey) else { return }
        UserDefaults.standard.set(owed.filter { $0 != profile.uuidString }, forKey: blocksOwedKey)
    }

    /// adds the refusals in `answers` this store has no answer of its own for; none when the write fails, which is false
    private func takeBlocks(of answers: [String: SitePermissionRecord]) -> Bool {
        let own = records
        var changed = false
        for (origin, answer) in answers {
            var record = records[origin] ?? SitePermissionRecord(origin: origin, decisions: [:], updated: answer.updated)
            for (permission, decision) in answer.decisions where decision == .deny && record.decisions[permission] == nil {
                record.decisions[permission] = .deny
                records[origin] = record
                changed = true
            }
        }
        guard changed, !saveNow() else { return true }
        records = own
        return false
    }

    func forget(_ origin: String) {
        records[origin] = nil
        ephemeral[origin] = nil
        save()
    }

    func forget(_ origin: String, _ permission: SitePermission, ephemeral isEphemeral: Bool = false) {
        if isEphemeral {
            ephemeral[origin]?.decisions[permission] = nil
            return
        }
        records[origin]?.decisions[permission] = nil
        if records[origin]?.decisions.isEmpty == true { records[origin] = nil }
        save()
    }

    /// the last incognito window closed: its answers go with it
    func forgetEphemeral() {
        ephemeral = [:]
    }

    func forgetAll() {
        records = [:]
        ephemeral = [:]
        AppStorageLocation.discardUnreadable(of: fileURL)
        saveNow(keepsBackup: false)
    }

    /// every site with a remembered answer, most recently decided first
    var sorted: [SitePermissionRecord] {
        records.values.sorted { $0.updated > $1.updated }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        AppStorageLocation.writeDurable(data, to: fileURL)
    }

    /// write synchronously, for app termination, where a queued write dies
    /// with the process. false when the write failed
    @discardableResult
    func saveNow(keepsBackup: Bool = true) -> Bool {
        guard let data = try? JSONEncoder().encode(records) else { return false }
        return AppStorageLocation.writeDurableNow(data, to: fileURL, keepsBackup: keepsBackup)
    }

    /// `scheme://host[:port]`, the key a decision is stored under; a default port
    /// (or WebKit's 0 for none) is left off
    nonisolated static func originString(_ origin: WKSecurityOrigin) -> String {
        var text = "\(origin.protocol)://\(origin.host)"
        let isDefaultPort =
            origin.port == 0 || (origin.protocol == "https" && origin.port == 443)
            || (origin.protocol == "http" && origin.port == 80)
        if !isDefaultPort { text += ":\(origin.port)" }
        return text
    }

    /// who a question or record of `origin` is shown as from: an extension by its name, a site by its host
    @MainActor static func asker(_ origin: String) -> String {
        let site = origin.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        guard site == origin, let url = URL(string: origin) else { return site }
        let context = WebExtensionRuntime.controllers.values.lazy
            .compactMap { $0.extensionContexts.first { $0.baseURL.scheme == url.scheme && $0.baseURL.host() == url.host() } }.first
        return context.flatMap { $0.webExtension.displayName ?? $0.webExtension.displayShortName } ?? site
    }

    nonisolated static func originString(_ url: URL?) -> String? {
        guard let url, let scheme = url.scheme, let host = url.host() else { return nil }
        var text = "\(scheme)://\(host)"
        if let port = url.port,
            !(scheme == "https" && port == 443), !(scheme == "http" && port == 80)
        {
            text += ":\(port)"
        }
        return text
    }
}

/// the UI delegate of a web view no person looks at as a page: its camera and microphone requests are refused,
/// where WebKit would otherwise ask in the app's own name
final class MediaRefusal: NSObject, WKUIDelegate {
    static let shared = MediaRefusal()

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }
}
