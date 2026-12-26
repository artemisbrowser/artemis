// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import Foundation
import Observation
import Security
import SwiftUI
import WebKit

/// native add-ons: bundles signed by this app's own team, loaded only after their seal,
/// team and pinned cdhash check out; library validation stays on
@MainActor @Observable
final class AddonPlugins {
    static let shared = AddonPlugins()

    struct Command: Identifiable {
        let owner: Addons.ID
        let command: PageCommand
        var id: String { "\(owner.rawValue).\(command.id)" }
    }

    private(set) var commands: [Command] = []
    @ObservationIgnored private var running: [Addons.ID: ArtemisAddon] = [:]
    /// loaded code can't be unloaded: a new cdhash for an id loaded this run waits for a relaunch
    @ObservationIgnored private var classes: [Addons.ID: (cdhash: String, type: ArtemisAddon.Type)] = [:]
    #if ARTEMIS_LAB
        /// each loaded plug-in's `artemisCoverageWrite`
        @ObservationIgnored fileprivate var coverageWriters: [@convention(c) (UnsafePointer<CChar>) -> Void] = []
    #endif

    private final class Host: AddonHost {
        let id: Addons.ID
        init(_ id: Addons.ID) { self.id = id }
        func add(_ command: PageCommand) { AddonPlugins.shared.commands.append(Command(owner: id, command: command)) }
        var design: AddonDesign { AddonHosting.shared }
        var capture: CaptureHost { AddonHosting.shared }
        var intelligence: IntelligenceHost { IntelligenceHosting(id) }
        var easels: EaselHost { EaselPages.shared }
    }

    /// the signing team of this running app; nil when ad-hoc, which loads no plug-in
    nonisolated static let team: String? = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
            SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// a Developer ID build asks the same of its plug-ins; any other build takes any certificate of its team
    nonisolated static let issuer: String = {
        let developerID =
            " and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]"
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString("anchor apple generic\(developerID)" as CFString, [], &requirement)
                == errSecSuccess, SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        else { return "" }
        return developerID
    }()

    /// the bundle's whole seal is intact, it is signed by `team`, and its code directory is `cdhash`.
    /// `revocation` also asks Apple whether the certificate was revoked, over the network
    nonisolated static func valid(
        _ bundle: URL, cdhash: String, team: String? = team, issuer: String = issuer, revocation: Bool = false
    ) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard let team, cdhash.count == 40, cdhash.allSatisfy({ $0.isASCII && $0.isHexDigit }),
            SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(
                "anchor apple generic\(issuer) and certificate leaf[subject.OU] = \"\(team)\" and cdhash H\"\(cdhash)\""
                    as CFString, [], &requirement) == errSecSuccess
        else { return false }
        let flags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode
                | kSecCSRestrictSymlinks | (revocation ? SecCSFlags.enforceRevocationChecks.rawValue : 0))
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    /// the cdhash `valid` pins, as tools/addons prints it
    nonisolated static func cdhash(_ bundle: URL) -> String? {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
            SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
            let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
        else { return nil }
        return unique.map { String(format: "%02x", $0) }.joined()
    }

    /// false once another build of `id` is loaded this run
    func loadable(_ id: Addons.ID, cdhash: String) -> Bool {
        classes[id].map { $0.cdhash == cdhash } ?? true
    }

    /// a mapped plug-in's entry, and in a lab build its coverage writer; none of its code has run
    nonisolated struct Code: @unchecked Sendable {
        let entry: UnsafeMutableRawPointer
        #if ARTEMIS_LAB
            var coverage: UnsafeMutableRawPointer? = nil
        #endif
    }

    /// `bundle`'s code mapped, off the main thread; `bundle` must have passed `valid` just before, and be `loadable`
    nonisolated static func map(_ bundle: URL) -> Code? {
        // built against a newer kit, it names symbols this one lacks and dlopen refuses it
        guard let loaded = CFBundleCreate(nil, bundle as CFURL), CFBundleLoadExecutableAndReturnError(loaded, nil),
            let entry = CFBundleGetFunctionPointerForName(loaded, "artemisAddon" as CFString)
        else { return nil }
        #if ARTEMIS_LAB
            return Code(entry: entry, coverage: CFBundleGetFunctionPointerForName(loaded, "artemisCoverageWrite" as CFString))
        #else
            return Code(entry: entry)
        #endif
    }

    /// `code` is what `map` found in a bundle that had just passed `valid` for `cdhash`
    func load(_ id: Addons.ID, _ code: Code, cdhash: String) -> Bool {
        guard running[id] == nil else { return true }
        if classes[id] == nil {
            guard let type = unsafeBitCast(code.entry, to: (@convention(c) () -> AnyClass).self)() as? ArtemisAddon.Type
            else { return false }
            classes[id] = (cdhash, type)
            #if ARTEMIS_LAB
                if let write = code.coverage {
                    coverageWriters.append(unsafeBitCast(write, to: (@convention(c) (UnsafePointer<CChar>) -> Void).self))
                }
            #endif
        }
        guard let loaded = classes[id], loaded.cdhash == cdhash else { return false }
        let addon = loaded.type.init()
        running[id] = addon
        addon.start(Host(id))
        if id == .easels { EaselPages.shared.reloadAll() }
        return true
    }

    func stop(_ id: Addons.ID) {
        running.removeValue(forKey: id)?.stop()
        commands.removeAll { $0.owner == id }
        if id == .easels { EaselPages.shared.reloadAll() }
    }

    /// what a running plug-in offers the app beyond `ArtemisAddon`
    func service<T>(_ id: Addons.ID) -> T? { running[id] as? T }

    func holds(_ page: WKWebView) -> Bool { running.values.contains { $0.holds(page) } }

    func locked(_ page: WKWebView) {
        EaselPages.shared.locked(page)
        for addon in running.values { addon.locked(page) }
    }
}

extension EventModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.shift) { insert(.shift) }
    }
}

#if ARTEMIS_LAB
    extension Coverage {
        /// one slice for the app and one for each plug-in loaded this run
        @discardableResult static func mark(_ slice: String) -> Bool {
            for write in AddonPlugins.shared.coverageWriters { slice.withCString { write($0) } }
            return write(slice)
        }
    }
#endif
