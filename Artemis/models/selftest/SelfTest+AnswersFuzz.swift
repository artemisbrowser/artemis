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
    /// no string crashes the answers path or holds a keystroke; a slow search is timed again, so load isn't blamed on it
    static func testAnswersFuzz() {
        var fuzz = AnswerFuzz(seed: 1)
        var slow: [String] = []
        var worst = 0.0
        var answered = 0
        for _ in 0..<100_000 {
            let query = fuzz.string()
            var cost = Double.infinity
            for _ in 0..<3 where cost > 4 {
                let start = CACurrentMediaTime()
                if (LocalAnswers.answer(for: query) ?? CurrencyAnswer.answer(for: query)) != nil { answered += 1 }
                _ = LateAnswer(query, web: true, unasked: true)?.held(in: Profile.defaultID)
                cost = min(cost, (CACurrentMediaTime() - start) * 1000)
            }
            worst = max(worst, cost)
            if cost > 4 { slow.append(String(String.UnicodeScalarView(query.unicodeScalars.prefix(40))).debugDescription) }
        }
        record(
            "answers fuzz: 100,000 hostile strings cross the answers path, none over 4 ms",
            slow.isEmpty, "worst \(String(format: "%.2f", worst)) ms, \(answered) answered" + slow.prefix(5).map { " | " + $0 }.joined())
        func titles(_ inputs: [String]) -> [String] { inputs.map { LocalAnswers.answer(for: $0)?.title ?? "nil" } }
        let chosen = titles(["64 choose 32", "66 choose 33", "-5 choose 2", "10 choose 3"])
        record(
            "answers fuzz: `n choose k` whose middle steps pass Int is still exact, and a negative n declines",
            chosen == ["1.83262E18", "7.21943E18", "nil", "120"], chosen.joined(separator: " | "))
        let unbounded = titles(["sum nan nan", "average nan 1", "sum inf -inf", "sum 1e308 1e308"]) + [Answer.number(.nan)]
        record(
            "answers fuzz: NaN or infinity typed into a sum or average declines, and one reached by overflow is shown, not trapped on",
            unbounded == ["nil", "nil", "nil", "∞", "NaN"], unbounded.joined(separator: " | "))
        let multiples = titles(["lcm 999999999999 999999999998", "lcm 999999999998 9999999", "lcm 4 6 10"])
        record("answers fuzz: an lcm past the largest whole declines mid-typing instead of overflowing", multiples == ["nil", "nil", "60"], multiples.joined(separator: " | "))
        let extremes = titles([
            "9999999999999999h + 1h", "-9223372036854775808 in words", "element -9223372036854775808",
            "a hundred hundred hundred hundred hundred hundred hundred hundred hundred hundred in numbers", "3h 20m + 45m", "element 79",
        ])
        record(
            "answers fuzz: spans, words and elements past Int's range decline instead of trapping",
            extremes == ["nil", "nil", "nil", "nil", "4 hours 5 minutes", "Gold"], extremes.joined(separator: " | "))
    }
}
#endif
