// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import os

/// a coin, dice, a number in a range, one of a list, a UUID: one draw per text, kept until the text changes or the bar reopens
nonisolated enum ChanceAnswer {
    nonisolated(unsafe) private static let dice = /(?:roll|throw) (?:(\d+)d(\d+)|d(\d+)|(?:(a|\d+) )?(?:dice|die))|dice roll/
    nonisolated(unsafe) private static let range = /(?:pick a |generate a |give me a )?random number(?: (?:between |from )?(-?\d+)(?: to | and | ?- ?)(-?\d+))?/
    private static let coins: Set<String> = ["flip a coin", "coin flip", "toss a coin", "coin toss", "heads or tails", "flip coin"]
    private static let ids: Set<String> = ["uuid", "new uuid", "random uuid", "generate uuid", "generate a uuid", "uuid generator", "guid", "new guid"]

    private static let held = OSAllocatedUnfairLock(initialState: (text: "", answer: Answer?.none))

    static func forget() { held.withLock { $0 = ("", nil) } }

    static func answer(_ text: String) -> Answer? {
        held.withLock { last in
            if last.text != text { last = (text, draw(text)) }
            return last.answer
        }
    }

    private static func draw(_ text: String) -> Answer? {
        func row(_ title: String, _ caption: String, art: String, leads: Bool = true, parts: [String] = []) -> Answer {
            var answer = Answer(id: "chance", title: title, caption: caption, art: .symbol(art), action: .copy(title), leads: leads)
            answer.parts = (parts.isEmpty ? [caption] : parts).map { Answer.Part(value: $0) }
            return answer
        }
        if coins.contains(text) { return row(Bool.random() ? "Heads" : "Tails", "Coin flip", art: "circle.lefthalf.filled") }
        if ids.contains(text) { return row(UUID().uuidString, "Random UUID", art: "number", leads: text.contains(" ") && !text.hasSuffix("generator")) }
        if let match = text.wholeMatch(of: dice) {
            let count = Int(match.1 ?? "") ?? Int(match.4 ?? "") ?? 1
            let sides = Int(match.2 ?? match.3 ?? "") ?? 6
            guard 1...20 ~= count, 2...1000 ~= sides else { return nil }
            let rolls = (0..<count).map { _ in Int.random(in: 1...sides) }
            let name = "\(count == 1 ? "" : String(count))d\(sides)"
            return row(String(rolls.reduce(0, +)), name, art: "dice", parts: count == 1 ? [] : [name, rolls.map { String($0) }.joined(separator: " + ")])
        }
        if let match = text.wholeMatch(of: range) {
            let (low, high) = (Int(match.1 ?? "1") ?? 1, Int(match.2 ?? "100") ?? 100)
            guard low < high, abs(low) <= 1_000_000_000_000, abs(high) <= 1_000_000_000_000 else { return nil }
            return row(String(Int.random(in: low...high)), "\(low) to \(high)", art: "dice", leads: match.1 != nil)
        }
        for opener in ["pick one: ", "choose one: ", "pick one of ", "choose one of ", "pick between ", "choose between "] where text.hasPrefix(opener) {
            let options = text.dropFirst(opener.count).replacing(" or ", with: ",").replacing(" and ", with: ",").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard options.count > 1, let pick = options.randomElement() else { return nil }
            return row(pick, "One of \(options.count)", art: "dice")
        }
        return nil
    }
}
