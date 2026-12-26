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
    /// the intro stays off the suite's windows, its swoosh draws the icon's comet, and its score swells and ends
    static func testOnboarding(manager: TabManager) async {
        record("onboarding: never due under the self-test", !Onboarding.isDue && !Onboarding.claims(manager))
        record(
            "onboarding: due only on a fresh Mac or after a quit part-way, never once finished",
            Onboarding.due(done: nil, hasSession: false) && !Onboarding.due(done: nil, hasSession: true)
                && Onboarding.due(done: false, hasSession: true) && !Onboarding.due(done: true, hasSession: false))

        // another app came forward before the window registered, so the intro ended with the window still unseen
        let show = IntroShow(), unseen = NSWindow(contentRect: .init(x: 0, y: 0, width: 80, height: 60), styleMask: .borderless, backing: .buffered, defer: true)
        unseen.isReleasedWhenClosed = false
        unseen.alphaValue = 0
        show.begin(quietly: true)
        try? await show.play(over: unseen, reduceMotion: false)
        record(
            "onboarding: a window hidden for the intro shows when the intro ended before it could play",
            unseen.alphaValue == 1 && show.cover == nil, "alpha \(unseen.alphaValue)")

        await testOnboardingProgress(manager: manager)
        func refusal(_ status: Int) -> NSError {
            NSError(
                domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: status)])
        }
        record(
            "onboarding: keeping the other browser is no error, and any other refusal is",
            DefaultBrowser.isDeclined(refusal(-128)) && DefaultBrowser.isDeclined(CocoaError(.userCancelled))
                && !DefaultBrowser.isDeclined(refusal(-54)) && !DefaultBrowser.isDeclined(CocoaError(.fileReadUnknown)))
        let had: Set<Addons.ID> = [.boosts, .easels]
        record(
            "onboarding: a starting point on a replay adds to the add-ons already here and removes none",
            Addons.Persona.allCases.allSatisfy { $0.start(from: had, adding: true) == had.union($0.picks) }
                && Addons.Persona.minimalist.start(from: had, adding: false).isEmpty,
            "\(Addons.Persona.allCases.map { "\($0): \($0.start(from: had, adding: true).map(\.rawValue).sorted())" })")

        let square = CGRect(x: 0, y: 0, width: 1024, height: 1024)
        func comet(_ sweep: Double) -> CGRect { MarkPart(isComet: true, sweep: sweep).path(in: square).boundingRect }
        let whole = comet(1), nearly = comet(0.999)
        record(
            "onboarding: the swoosh starts bare and ends on the icon's whole comet",
            comet(0).isEmpty
                && abs(nearly.minX - whole.minX) + abs(nearly.maxX - whole.maxX) + abs(nearly.minY - whole.minY) + abs(nearly.maxY - whole.maxY) < 1,
            "\(nearly) of \(whole)")

        guard let url = IntroSound.url, let file = try? AVAudioFile(forReading: url),
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
            (try? file.read(into: buffer)) != nil, let samples = buffer.floatChannelData?[0]
        else { return record("onboarding: the score is bundled", false) }
        let rate = file.processingFormat.sampleRate, count = Int(buffer.frameLength)
        func rms(_ from: Double, _ to: Double) -> Double {
            let end = min(count, Int(to * rate)), span = min(end, Int(from * rate))..<end
            return (span.reduce(0) { $0 + Double(samples[$1] * samples[$1]) } / Double(max(1, span.count))).squareRoot()
        }
        let opening = rms(0.5, 1.5), climax = rms(IntroBeat.reveal, IntroBeat.reveal + 0.6)
        let close = rms(Double(count) / rate - 0.3, Double(count) / rate)
        record(
            "onboarding: the score outlasts the shrink, peaks on the swoosh and ends silent",
            Double(count) / rate > IntroBeat.shrink + 3 && climax > 4 * opening && close < 0.002,
            String(format: "%.1f s, rms opening %.4f climax %.4f close %.5f", Double(count) / rate, opening, climax, close))
    }

    /// a quit part-way through leaves its card and picks for the next launch, and a replay touches neither
    private static func testOnboardingProgress(manager: TabManager) async {
        let (profile, drop) = scratch(manager, "Onboarding Self-Test")
        let before = OnboardingCards.Progress.saved
        // the cards fetch what is added when they go
        let (manifest, base, added, card, bar) = (Addons.manifest, Addons.base, Addons.added, manager.card, manager.isCommandBarVisible)
        Addons.added = []
        defer {
            OnboardingCards.Progress.saved = before
            Addons.shared.uninstall(.boosts)
            (Addons.manifest, Addons.base, Addons.added, manager.card, manager.isCommandBarVisible) = (manifest, base, added, card, bar)
            drop()
        }
        /// the cards in a window off screen for a moment, then gone, as at the end of setup
        func show(isReplay: Bool) async {
            let window = NSWindow(contentRect: .init(x: -12000, y: -12000, width: 760, height: 520), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(
                rootView: OnboardingCards(profile: profile, isReplay: isReplay) {}.environment(manager).environment(TooltipState()))
            window.orderFront(nil)
            try? await Task.sleep(for: .milliseconds(600))
            window.contentView = nil
            window.close()
            try? await Task.sleep(for: .milliseconds(200))
        }
        let left = OnboardingCards.Progress(
            step: 3, sites: [.init(name: "Lab", host: "setup.example"), .init(name: "Other", host: "other.example")], visitedCount: 1,
            picked: ["setup.example"], starters: ["School"], wanted: [], hasPickedEngine: true)
        func favourites() -> [String?] { profile.essentials.map { $0.pinnedURL?.host() } }
        func spaces() -> [String] { manager.spaces.filter { $0.profileID == profile.id }.map(\.name) }

        OnboardingCards.Progress.saved = left
        await show(isReplay: true)
        record(
            "onboarding: a replay neither takes up an unfinished setup nor changes it",
            OnboardingCards.Progress.saved == left && favourites().isEmpty && spaces() == ["Shelf"], "\(favourites()) \(spaces())")
        await show(isReplay: false)
        record(
            "onboarding: after a quit the cards go on from the one it was on, with the picks made before it",
            OnboardingCards.Progress.saved == left && favourites() == ["setup.example"] && spaces() == ["Shelf", "School"],
            "\(String(describing: OnboardingCards.Progress.saved)), \(favourites()) \(spaces())")
        OnboardingCards.Progress.saved = left
        OnboardingCards.Progress.saved?.starters = ["Work"]
        await show(isReplay: false)
        record("onboarding: a starter picked before the profile had spaces of its own isn't added once it has", spaces() == ["Shelf", "School"], "\(spaces())")
        Addons.shared.uninstall(.boosts)
        Addons.manifest[.boosts] = ["editor.js": .init(sha256: String(repeating: "0", count: 64), size: 1)]
        // port 9 on this Mac answers nothing
        Addons.base = URL(string: "http://127.0.0.1:9/")!
        manager.card = nil
        OnboardingCards.Progress.saved = left
        OnboardingCards.Progress.saved?.wanted = [.boosts]
        await show(isReplay: false)
        for _ in 0..<100 where manager.card == nil { try? await Task.sleep(for: .milliseconds(100)) }
        record(
            "onboarding: an add-on picked in setup that can't be fetched opens the notice that says why",
            manager.card == .addon(.boosts) && Addons.shared.failure(.boosts) != nil,
            "\(String(describing: manager.card)), \(Addons.shared.failure(.boosts) ?? "no failure")")
        Addons.shared.forgive(.boosts)
        manager.card = .activeCount
        OnboardingCards.Progress.saved = left
        OnboardingCards.Progress.saved?.wanted = [.boosts]
        await show(isReplay: false)
        await settle(.seconds(10)) { Addons.shared.failure(.boosts) != nil }
        try? await Task.sleep(for: .milliseconds(300))
        let under = manager.card
        manager.card = nil
        await settle(.seconds(5)) { manager.card == .addon(.boosts) }
        record(
            "onboarding: the notice of an add-on that can't be fetched waits under the count question and shows once it is answered",
            under == .activeCount && manager.card == .addon(.boosts), "under \(String(describing: under)), then \(String(describing: manager.card))")
        Addons.added = []

        OnboardingCards.Progress.saved = nil
        await show(isReplay: false)
        record(
            "onboarding: a quit on the first card is remembered too", OnboardingCards.Progress.saved?.step == 0,
            "\(String(describing: OnboardingCards.Progress.saved))")
        record(
            "onboarding: the intro doesn't play again after a quit part-way through",
            IntroShow(resuming: left).phase == .cards && IntroShow().phase == .intro)
    }
}
#endif
