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
}
#endif
