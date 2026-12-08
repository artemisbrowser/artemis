// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// the area, perimeter and volume of a named shape from its named sizes: `area of a circle radius 5`, `hypotenuse 3 4`
nonisolated enum ShapeAnswer {
    private static let measures = ["surface area", "area", "circumference", "perimeter", "volume", "diagonal", "hypotenuse"]
    private static let sizes: [Substring: String] = [
        "radius": "r", "r": "r", "diameter": "d", "d": "d", "side": "s", "sides": "s", "edge": "s", "base": "b", "b": "b", "height": "h", "h": "h",
        "length": "l", "l": "l", "width": "w", "w": "w",
    ]
    private static let fillers: Set<Substring> = ["with", "and", "of", "by", "x", "a", "an", "the", "=", "is"]

    static func answer(_ text: String) -> Answer? {
        var asked = text.replacing(",", with: " ").replacing("=", with: " ")[...]
        for opener in ["what is the ", "what's the ", "calculate the ", "calculate ", "find the ", "the "] where asked.hasPrefix(opener) {
            asked = asked.dropFirst(opener.count)
            break
        }
        guard let measure = measures.first(where: { asked.hasPrefix($0 + " ") }) else { return nil }
        var words = asked.dropFirst(measure.count).split(separator: " ")[...]
        while let first = words.first, fillers.contains(first) { words = words.dropFirst() }
        var shape = "triangle"
        if measure != "hypotenuse" {
            guard let first = words.first else { return nil }
            (shape, words) = (String(first), words.dropFirst())
        }
        var (named, loose, name) = ([String: Double](), [Double](), String?.none)
        for word in words {
            if let value = Double(word), value > 0, value < 1e9 {
                if let key = name { named[key] = value } else { loose.append(value) }
                name = nil
            } else if let key = sizes[word] {
                name = key
            } else if !fillers.contains(word) {
                return nil
            }
        }
        if let d = named["d"] { named["r"] = d / 2 }
        let one = loose.count == 1 && named.isEmpty ? loose[0] : nil
        let two = loose.count == 2 && named.isEmpty ? (loose[0], loose[1]) : nil
        let (r, s, h) = (named["r"] ?? one, named["s"] ?? one, named["h"])
        let sides = named["l"].flatMap { l in named["w"].map { (l, $0) } } ?? two
        var found: (value: Double, formula: String)?
        switch (shape, measure) {
        case ("circle", "area"): found = r.map { (.pi * $0 * $0, "π r²") }
        case ("circle", "circumference"), ("circle", "perimeter"): found = r.map { (2 * .pi * $0, "2 π r") }
        case ("sphere", "volume"): found = r.map { (4 / 3 * .pi * $0 * $0 * $0, "4⁄3 π r³") }
        case ("sphere", "surface area"), ("sphere", "area"): found = r.map { (4 * .pi * $0 * $0, "4 π r²") }
        case ("square", "area"): found = s.map { ($0 * $0, "s²") }
        case ("square", "perimeter"): found = s.map { (4 * $0, "4 s") }
        case ("square", "diagonal"): found = s.map { ($0 * 2.0.squareRoot(), "s √2") }
        case ("cube", "volume"): found = s.map { ($0 * $0 * $0, "s³") }
        case ("cube", "surface area"), ("cube", "area"): found = s.map { (6 * $0 * $0, "6 s²") }
        case ("cube", "diagonal"): found = s.map { ($0 * 3.0.squareRoot(), "s √3") }
        case ("rectangle", "area"): found = sides.map { ($0 * $1, "l × w") }
        case ("rectangle", "perimeter"): found = sides.map { (2 * ($0 + $1), "2 (l + w)") }
        case ("rectangle", "diagonal"): found = sides.map { (($0 * $0 + $1 * $1).squareRoot(), "√(l² + w²)") }
        case ("triangle", "area"): found = named["b"].flatMap { b in h.map { (b * $0 / 2, "½ b h") } }
        case ("triangle", "hypotenuse"): found = two.map { (($0 * $0 + $1 * $1).squareRoot(), "√(a² + b²)") }
        case ("cylinder", "volume"): found = named["r"].flatMap { r in h.map { (.pi * r * r * $0, "π r² h") } }
        case ("cylinder", "surface area"), ("cylinder", "area"): found = named["r"].flatMap { r in h.map { (2 * .pi * r * (r + $0), "2 π r (r + h)") } }
        case ("cone", "volume"): found = named["r"].flatMap { r in h.map { (.pi * r * r * $0 / 3, "⅓ π r² h") } }
        default: return nil
        }
        guard let found else { return nil }
        let title = Answer.number(found.value, digits: 4)
        var answer = Answer(id: "maths", title: title, caption: found.formula, art: .symbol("equal"), action: .copy(Answer.number(found.value, digits: 4, grouped: false)), leads: true)
        answer.parts = [Answer.Part(value: found.formula)]
        return answer
    }
}
