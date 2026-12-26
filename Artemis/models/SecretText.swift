// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// WebKit keeps the text of a page's fields in its tab's page state, password and `autocomplete=off` fields aside,
/// and every form a page was sent, passwords too
nonisolated enum SecretText {
    /// how a sent form is labelled in a state. using such a state can send the form again
    private static let forms = ["application/x-www-form-urlencoded", "multipart/form-data"]
        .map { $0.data(using: .utf16LittleEndian)! }
    /// every four characters in a row in `forms`
    private static let pieces = forms.flatMap { form in
        stride(from: 0, through: form.count - 8, by: 2).map { at in
            form.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt64.self) }
        }
    }

    /// `state` fit to keep, each card number's digits starred out: WebKit takes a state back as long as its text keeps
    /// its length. nil for one with a sent form
    static func cleaned(_ state: Any?) -> Data? {
        guard var data = state as? Data, !data.withUnsafeBytes(holdsForm) else { return nil }
        // the state's text is one or two bytes a character
        let digits = data.withUnsafeBytes { bytes in
            [(1, 0), (2, 0), (2, 1)].flatMap { cardDigits(in: bytes, width: $0.0, from: $0.1) }
        }
        for place in digits { data[data.startIndex + place] = 42 }
        return data
    }

    private static func holdsForm(_ bytes: UnsafeRawBufferPointer) -> Bool {
        // the shorter label is 19 characters, so a look at four in every 16 meets it
        stride(from: 0, to: bytes.count - 8, by: 32).contains { at in
            [at, at + 1].contains { at in
                let four = bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self)
                guard four & 0xFF00_FF00_FF00_FF00 == 0, pieces.contains(four) else { return false }
                let near = Data(bytes[max(0, at - 64)..<min(bytes.count, at + 72)])
                return forms.contains { near.range(of: $0) != nil }
            }
        }
    }

    /// where the digits of card numbers are; spaces, no-break ones too, dashes, dots and pluses may stand between them
    private static func cardDigits(in bytes: UnsafeRawBufferPointer, width: Int, from: Int) -> [Int] {
        func character(_ at: Int) -> UInt8 {
            at >= 0 && at + width <= bytes.count && (width == 1 || bytes[at + 1] == 0) ? bytes[at] : 0
        }
        func isDigit(_ byte: UInt8) -> Bool { byte &- 48 < 10 }
        func isPart(_ byte: UInt8) -> Bool { isDigit(byte) || byte == 32 || byte == 43 || byte == 45 || byte == 46 || byte == 160 }
        /// maybe the length of the string that follows, which can read as a digit and must stay as it is. a field's text
        /// comes right after its size in bytes, so a digit that size takes in is the text's own
        func isLength(_ at: Int) -> Bool {
            guard at + 3 < bytes.count, bytes[at + 1] == 0, bytes[at + 2] == 0, bytes[at + 3] == 0 else { return false }
            guard width == 2 else { return true }
            for start in stride(from: at, through: max(8, at - 2048), by: -2) {
                let size = bytes.loadUnaligned(fromByteOffset: start - 8, as: UInt64.self)
                if size == UInt64(at + 2 - start) { return false }
                if size == UInt64(at - start) { return true }
            }
            return true
        }
        var found: [Int] = []
        // a number spans 12 characters or more, so one look in 12 finds it
        var at = from
        while at < bytes.count {
            defer { at += 12 * width }
            guard isPart(character(at)) else { continue }
            var low = at
            while isPart(character(low - width)) { low -= width }
            while isPart(character(at + width)) { at += width }
            guard at - low >= 11 * width else { continue }
            var digits: [Int] = [], places: [Int] = [], starts: [Int] = []
            for place in stride(from: low, through: at, by: width) where isDigit(character(place)) {
                if !isDigit(character(place - width)) { starts.append(digits.count) }
                digits.append(Int(character(place)) - 48)
                places.append(place)
                guard !isDigit(character(place + width)) else { continue }
                for end in isLength(place) ? [digits.count, digits.count - 1] : [digits.count] {
                    for start in starts.reversed().prefix(while: { end - $0 <= 19 }) where start < end {
                        let breaks = starts.filter { start < $0 && $0 < end }.map { $0 - start }
                        guard isSplit(breaks, of: end - start), isCard(digits[start..<end]) else { continue }
                        // the same between all its groups; a no-break space is a space
                        let between = breaks.map { gap in
                            Set(stride(from: places[start + gap - 1] + width, to: places[start + gap], by: width).map { character($0) == 160 ? 32 : character($0) })
                        }
                        guard Set(between).count < 2 else { continue }
                        let text = Surroundings(from: places[start], through: places[end - 1], width: width, character: character)
                        if text.isAddress || text.isBankNumber { continue }
                        found += places[start..<end].filter { !isLength($0) }
                    }
                }
            }
        }
        return found
    }

    /// how long a card's number is, by its first four digits
    private static let brands: [(first: ClosedRange<Int>, count: ClosedRange<Int>)] = [
        // Visa
        (4000...4999, 13...13), (4000...4999, 16...16), (4000...4999, 19...19),
        // Mastercard, then Mir
        (5100...5599, 16...16), (2221...2720, 16...16), (2200...2204, 16...19),
        // American Express
        (3400...3499, 15...15), (3700...3799, 15...15),
        // Diners Club, then JCB
        (3000...3059, 14...19), (3095...3095, 14...19), (3600...3699, 14...19), (3800...3999, 14...19), (3528...3589, 16...19),
        // Discover, UnionPay and RuPay
        (6000...6099, 16...19), (6200...6299, 16...19), (6440...6599, 16...19), (8100...8299, 16...19),
        // Maestro, then the prefixes its shorter numbers have
        (5000...5099, 16...19), (5600...5899, 16...19), (6300...6399, 16...19), (6700...6799, 16...19),
        (5018...5018, 12...15), (5020...5020, 12...15), (5038...5038, 12...15), (5893...5893, 12...15), (6304...6304, 12...15),
        (6759...6759, 12...15), (6761...6763, 12...15),
    ]

    /// where cards break their numbers, by length, besides after every fourth digit
    private static let splits = [13: [[4, 7, 10], [4, 8]], 14: [[4, 10]], 15: [[4, 10]], 19: [[6]]]

    /// in one piece, or with its `breaks` where a card of `count` digits has them
    private static func isSplit(_ breaks: [Int], of count: Int) -> Bool {
        breaks.isEmpty || breaks == Array(stride(from: 4, to: count, by: 4)) || splits[count]?.contains(breaks) == true
    }

    private static func isCard(_ digits: ArraySlice<Int>) -> Bool {
        guard digits.count >= 12 else { return false }
        let first = digits.prefix(4).reduce(0) { $0 * 10 + $1 }
        guard brands.contains(where: { $0.first ~= first && $0.count ~= digits.count }) else { return false }
        let sum = digits.reversed().enumerated().reduce(0) { sum, digit in
            sum + (digit.offset % 2 == 0 ? digit.element : digit.element * 2 - (digit.element > 4 ? 9 : 0))
        }
        return sum % 10 == 0
    }

    /// the text a number stands in
    private struct Surroundings {
        private let before: [UInt8], number: [UInt8], after: [UInt8]

        init(from: Int, through: Int, width: Int, character: (Int) -> UInt8) {
            func read(_ start: Int, _ step: Int, _ limit: Int) -> [UInt8] {
                var out: [UInt8] = []
                while out.count < limit, case let next = character(start + out.count * step), 32...126 ~= next || next == 160 { out.append(next) }
                return out
            }
            before = read(from - width, -width, 4096).reversed()
            number = stride(from: from, through: through, by: width).map(character)
            after = read(through + width, width, 48)
        }

        /// part of an address, but for a query item named for a card's number
        var isAddress: Bool {
            guard !number.contains(32), !number.contains(160) else { return false }
            let start = before.lastIndex { " \"'<>`".utf8.contains($0) || $0 == 160 }.map { $0 + 1 } ?? 0
            let address = String(decoding: before[start...], as: UTF8.self)
            guard address.contains("://") || address.hasPrefix("/") else { return false }
            let item = address.split(omittingEmptySubsequences: false) { "?&#;".contains($0) }.last ?? ""
            guard let equals = item.firstIndex(of: "=") else { return true }
            let name = String(item[..<equals]).removingPercentEncoding ?? ""
            let letters = name.lowercased().filter(\.isLetter)
            return letters.firstMatch(of: /(card|carte|karte|tarjeta)(num(ber|mer|ero)?|no|nr)?$|^(cc|pan)(num(ber)?|no|n)?$/) == nil
        }

        /// inside an IBAN: a country's two capitals, two digits that check the rest, and 15 to 34 characters in all
        var isBankNumber: Bool {
            func value(_ byte: UInt8) -> Int? {
                switch byte {
                case 48...57: Int(byte) - 48
                case 65...90: Int(byte) - 55
                default: nil
                }
            }
            let near = Array(before.suffix(48)), text = near + number + after, last = near.count + number.count - 1
            let values = text.map(value)
            for start in 0..<max(0, near.count - 1) where start == 0 || values[start - 1] == nil {
                let head = values[start..<min(start + 4, values.count)].compactMap(\.self)
                guard head.count == 4, head[0] > 9, head[1] > 9, head[2] < 10, head[3] < 10 else { continue }
                var count = 4, rest = 0
                for at in (start + 4)..<text.count {
                    guard let value = values[at] else {
                        if text[at] == 32 || text[at] == 160 { continue }
                        break
                    }
                    count += 1
                    guard count <= 34 else { break }
                    rest = (rest * (value > 9 ? 100 : 10) + value) % 97
                    guard at >= last, count >= 15, at + 1 == text.count || values[at + 1] == nil else { continue }
                    if (rest * 1_000_000 + head[0] * 10_000 + head[1] * 100 + head[2] * 10 + head[3]) % 97 == 1 { return true }
                }
            }
            return false
        }
    }

    /// `namesSecret(el)`: a field's attributes, or its label or title, name a password, card or code. `isBox(el)`: one of
    /// 4 to 8 one-character fields next to each other in one container
    static let naming = #"""
        const SECRET_NAME = /passw|passcode|card.?num|cc.?num|cvv|cvc|csc|security.?code|iban|routing|account.?num|ssn|social.?sec|one.?time|verification.?code|recovery|backup.?code|api.?key|secret|(^|[^a-z])(otp|pin|2fa|mfa|totp|code|pass|pwd|pw)(?![a-z])/gi;
        const PLAIN_CODE = /zip|post|promo|coupon|discount|voucher|gift|country|area|dial|referral|invite|product|colou?r/i;
        // camelCase split, so userPin and smsOtp read as words
        const joined = texts => texts.map(t => t ?? '').join(' ').replace(/([a-z])([A-Z])/g, '$1 $2');
        const ownNames = el => joined(['name', 'id', 'placeholder', 'aria-label'].map(a => el.getAttribute(a)));
        const isNamed = text => [...text.matchAll(SECRET_NAME)].some(m => !(/code$/i.test(m[2] ?? '') && PLAIN_CODE.test(text)));
        function namesSecret(el) {
          const own = ownNames(el);
          if (isNamed(own)) return true;
          // "Remember my password" names no text
          if (/^(checkbox|radio|button|submit|reset|image|file|range|color)$/.test(el.type)) return false;
          const by = (el.getAttribute('aria-labelledby') ?? '').split(/\s+/).filter(Boolean)
            .map(id => el.getRootNode().getElementById?.(id)?.textContent);
          return isNamed(joined([own, el.getAttribute('title'), ...by, ...[...(el.labels ?? [])].map(l => l.textContent)]));
        }
        function isBox(el) {
          if (el.maxLength !== 1) return false;
          for (let holder = el.parentNode; holder?.querySelectorAll; holder = holder.parentNode) {
            const fields = [...holder.querySelectorAll('input:not([type=hidden]), textarea, select')];
            let first = fields.indexOf(el), last = first;
            while (fields[first - 1]?.maxLength === 1) first--;
            while (fields[last + 1]?.maxLength === 1) last++;
            if (last - first >= 3) return last - first < 8;
          }
          return false;
        }
        """#

    /// `keepOut(el)` keeps a field's text out of the page state; `autocomplete(el)` is what the page asked for before any
    /// script, in this world or another, turned it off. `isOut(el)`: its text is kept out already
    static let page = """
        const asked = new WeakMap();
        const isOut = el => el.getAttribute("autocomplete")?.toLowerCase() === "off";
        const autocomplete = el => ((isOut(el) && asked.get(el)) || el.getAttribute("autocomplete") || "").toLowerCase();
        const keepOut = el => el.setAttribute("autocomplete", "off");
        new MutationObserver(all => all.forEach(({ target, oldValue }) => {
          if (oldValue && oldValue.toLowerCase() !== "off") asked.set(target, oldValue);
        })).observe(document, { subtree: true, attributeFilter: ["autocomplete"], attributeOldValue: true });
        """
}
