// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// `+ - * / ^ % ! mod` and parentheses over decimals, `0x`/`0b` literals, constants and one-argument
/// functions; `×`, `÷`, `x` between numbers and `% of` multiply, `**` is `^`, and `a + b%` adds b percent of a.
/// nil unless the whole input (≤200 chars, bounding recursion) parses and is more than a number
nonisolated struct Arithmetic {
    private let chars: [Character]
    private var at = 0
    /// the term just read was a lone percentage
    private var percent = false

    static func evaluate(_ input: String) -> Double? {
        let lowered = input.lowercased()
        guard lowered.utf8.count <= 200,
            lowered.unicodeScalars.allSatisfy({ allowed.contains($0) }),
            lowered.contains(where: { $0.isNumber || $0 == "(" }) || ["pi", "tau", "π"].contains(lowered)
        else { return nil }
        let text = lowered.replacingOccurrences(of: "% of ", with: "%*").replacingOccurrences(of: " x ", with: "*")
            .replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: " mod ", with: "#").replacingOccurrences(of: "**", with: "^")
            .filter { $0 != " " && $0 != "," }
        guard Double(text) == nil || text.hasPrefix("0x") else { return nil }
        var chars = Array(text)
        // `45x8` multiplies; `0x8` is a hex literal
        for at in chars.indices.dropFirst().dropLast()
        where chars[at] == "x" && chars[at - 1].isNumber && chars[at + 1].isNumber
            && !(chars[at - 1] == "0" && (at == 1 || !(chars[at - 2].isNumber || chars[at - 2] == "."))) {
            chars[at] = "*"
        }
        var parser = Arithmetic(chars: chars)
        guard let value = parser.sum(), parser.at == parser.chars.count, value.isFinite else { return nil }
        return value
    }

    private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789 .,+-*/^%()!×÷π")

    private init(chars: [Character]) { self.chars = chars }

    private func peek(_ c: Character) -> Bool { at < chars.count && chars[at] == c }

    private mutating func sum() -> Double? {
        guard var value = product() else { return nil }
        while peek("+") || peek("-") {
            let plus = peek("+")
            at += 1
            guard var rhs = product() else { return nil }
            if percent { rhs *= value }
            value = plus ? value + rhs : value - rhs
        }
        percent = false
        return value
    }

    /// a name or `(` straight after a value multiplies: `2pi`, `3(4)`
    private mutating func product() -> Double? {
        guard var value = power() else { return nil }
        while at < chars.count, peek("*") || peek("/") || peek("#") || peek("(") || chars[at].isLetter {
            let sign = chars[at]
            if sign == "*" || sign == "/" || sign == "#" { at += 1 }
            guard let rhs = power() else { return nil }
            value = sign == "/" ? value / rhs : sign == "#" ? fmod(value, rhs) : value * rhs
            percent = false
        }
        return value
    }

    /// right-associative: 2^3^2 is 2^9
    private mutating func power() -> Double? {
        guard let base = unary() else { return nil }
        guard peek("^") else { return base }
        at += 1
        defer { percent = false }
        return power().map { pow(base, $0) }
    }

    private mutating func unary() -> Double? {
        if peek("-") {
            at += 1
            return unary().map { -$0 }
        }
        guard var value = atom() else { return nil }
        percent = false
        while peek("%") || peek("!") {
            if peek("%") {
                value /= 100
                percent = true
            } else {
                guard value >= 0, value <= 170, value == value.rounded() else { return nil }
                value = tgamma(value + 1).rounded()
            }
            at += 1
        }
        return value
    }

    private mutating func atom() -> Double? {
        if peek("(") {
            at += 1
            guard let value = sum(), peek(")") else { return nil }
            at += 1
            return value
        }
        let start = at
        if at < chars.count, chars[at].isLetter || chars[at] == "π" {
            while at < chars.count, chars[at].isLetter || chars[at] == "π" || (at > start && "012".contains(chars[at])) {
                at += 1
            }
            let name = String(chars[start..<at])
            if let constant = Self.constants[name] { return constant }
            guard let function = Self.functions[name], peek("(") else { return nil }
            return atom().map(function)
        }
        for (prefix, radix) in [("0x", 16), ("0b", 2)] where chars[at...].starts(with: prefix) {
            at += 2
            let digits = chars[at...].prefix { $0.isHexDigit }
            at += digits.count
            return Int(String(digits), radix: radix).map(Double.init)
        }
        while at < chars.count, chars[at].isNumber || chars[at] == "." { at += 1 }
        return Double(String(chars[start..<at]))
    }

    private static let constants: [String: Double] = [
        "pi": .pi, "π": .pi, "tau": 2 * .pi, "e": M_E, "phi": (1 + 5.0.squareRoot()) / 2,
    ]

    /// trigonometry is in radians
    private static let functions: [String: @Sendable (Double) -> Double] = [
        "sqrt": { $0.squareRoot() }, "cbrt": cbrt, "abs": abs, "exp": exp,
        "ln": log, "log": log10, "log10": log10, "log2": log2,
        "sin": sin, "cos": cos, "tan": tan, "asin": asin, "acos": acos, "atan": atan,
        "round": { $0.rounded() }, "floor": floor, "ceil": ceil,
    ]
}
