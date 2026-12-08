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
    static func testPasskeyFormat() {
        func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
        let cbor = CBOR.map([
            (.int(1), .int(2)), (.int(-7), .text("a")), (.int(24), .int(500)), (.text("k"), .bytes(Data([1, 2]))),
        ]).encoded
        record("passkeys: CBOR encodes maps, ints, text and bytes", hex(cbor) == "a4010226616118181901f4616b420102", hex(cbor))

        let key = P256.Signing.PrivateKey()
        let id = Data((0..<16).map { UInt8($0) })
        let raw = key.publicKey.rawRepresentation
        let made = Passkeys.authenticatorData(rpID: "example.com", verified: true, credential: (id, raw))
        let cose = Passkeys.coseKey(raw)
        record(
            "passkeys: the COSE key is EC2 / ES256 / P-256 with x and y",
            cose.count == 77 && hex(cose.prefix(10)) == "a5010203262001215820"
                && cose[10..<42] == raw.prefix(32) && hex(cose[42..<45]) == "225820" && cose.suffix(32) == raw.suffix(32),
            hex(cose.prefix(10)))
        record(
            "passkeys: registration authData is rpIdHash, UP|UV|AT, zero count, AAGUID, id, key",
            made.count == 148 && made.prefix(32) == Data(SHA256.hash(data: Data("example.com".utf8)))
                && made[32] == 0x45 && made[33..<37] == Data(count: 4) && made[37..<53] == Passkeys.aaguid
                && hex(made[53..<55]) == "0010" && made[55..<71] == id && made.suffix(77) == cose,
            "\(made.count) bytes, flags \(made.count > 32 ? String(format: "%02x", made[32]) : "?")")
        let attestation = Passkeys.attestationObject(made)
        record(
            "passkeys: attestationObject is {fmt: none, attStmt: {}, authData}",
            hex(attestation.prefix(30)) == "a363666d74646e6f6e656761747453746d74a06861757468446174615894"
                && attestation.suffix(148) == made,
            hex(attestation.prefix(30)))

        let clientData = Passkeys.clientDataJSON(
            type: "webauthn.get", challenge: "c2VsZnRlc3Q", origin: "https://login.example.com")
        let expected = #"{"type":"webauthn.get","challenge":"c2VsZnRlc3Q","origin":"https://login.example.com","crossOrigin":false}"#
        record("passkeys: clientDataJSON keeps the spec's field order", String(decoding: clientData, as: UTF8.self) == expected,
               String(decoding: clientData, as: UTF8.self))

        let assertion = Passkeys.authenticatorData(rpID: "example.com", verified: true)
        record("passkeys: assertion authData is 37 bytes with UP|UV", assertion.count == 37 && assertion[32] == 0x05)
        let unverified = Passkeys.authenticatorData(rpID: "example.com", verified: false)
        record("passkeys: with no owner check the assertion claims UP alone", unverified[32] == 0x01)
        let message = assertion + Data(SHA256.hash(data: clientData))
        let software = (try? Passkeys.sign(authData: assertion, clientData: clientData, blob: key.rawRepresentation, enclave: false))
            .flatMap { try? P256.Signing.ECDSASignature(derRepresentation: $0) }
        record(
            "passkeys: a software assertion verifies over authData || SHA256(clientDataJSON)",
            software.map { key.publicKey.isValidSignature($0, for: message) } == true)
        let fresh = Passkeys.makeKey()
        let signed = (try? Passkeys.sign(authData: assertion, clientData: clientData, blob: fresh.blob, enclave: fresh.enclave))
            .flatMap { try? P256.Signing.ECDSASignature(derRepresentation: $0) }
        let reloaded = try? Passkeys.publicKey(blob: fresh.blob, enclave: fresh.enclave)
        record(
            "passkeys: a new key signs and verifies from its stored blob",
            signed.map { fresh.publicKey.isValidSignature($0, for: message) } == true
                && reloaded?.rawRepresentation == fresh.publicKey.rawRepresentation,
            fresh.enclave ? "Secure Enclave" : "software key")

        record("passkeys: a subdomain may claim its registrable domain", Passkeys.isValid(rpID: "example.com", for: "login.example.com"))
        record("passkeys: a site may claim itself", Passkeys.isValid(rpID: "login.example.com", for: "login.example.com"))
        record("passkeys: another site's rpId is refused", !Passkeys.isValid(rpID: "evil.com", for: "example.com"))
        record("passkeys: a bare TLD is refused", !Passkeys.isValid(rpID: "com", for: "example.com"))
        record("passkeys: a multi-label public suffix is refused", !Passkeys.isValid(rpID: "co.uk", for: "bbc.co.uk")
            && Passkeys.isValid(rpID: "bbc.co.uk", for: "www.bbc.co.uk"))
        record("passkeys: a lookalike suffix is refused", !Passkeys.isValid(rpID: "ample.com", for: "example.com"))
        record("passkeys: an IP address is never an rpId", !Passkeys.isValid(rpID: "0.0.1", for: "10.0.0.1")
            && !Passkeys.isValid(rpID: "10.0.0.1", for: "10.0.0.1") && Passkeys.isValid(rpID: "localhost", for: "localhost"))
        record("passkeys: a private suffix is a public suffix", !Passkeys.isValid(rpID: "duckdns.org", for: "alice.duckdns.org")
            && !Passkeys.isValid(rpID: "myshopify.com", for: "shop.myshopify.com"))
        let shown = PasskeyPage.clean("fin\n\u{202E}moc.evil\u{0007}  \t" + String(repeating: "x", count: 80))
        record(
            "passkeys: page-supplied names lose control characters and stop at 64",
            shown.count == 64 && shown.hasPrefix("finmoc.evil x") && shown.hasSuffix("…")
                && !shown.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) },
            shown)
        record("passkeys: base64url round-trips", Data(base64URL: Data([0xfb, 0xff, 0x01]).base64URL) == Data([0xfb, 0xff, 0x01])
            && Data([0xfb, 0xff]).base64URL == "-_8")
    }
}
#endif
