// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// a UPS, USPS or Royal Mail tracking number, as a row that opens the carrier's tracker
nonisolated enum ParcelAnswer {
    private static let usps = "https://tools.usps.com/go/TrackConfirmAction?tLabels="

    static func answer(_ text: String) -> Answer? {
        guard text.utf8.count >= 13 else { return nil }
        let number = text.uppercased().filter { $0 != " " }
        guard number.count >= 13, number.count <= 22, number.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { return nil }
        let digits = number.compactMap(\.wholeNumberValue)
        let carrier: String, tracker: String
        if number.hasPrefix("1Z"), number.count == 18 {
            (carrier, tracker) = ("UPS", "https://www.ups.com/track?tracknum=")
        } else if number.count == 22, digits.count == 22, digits[0] == 9, mod10(digits) {
            (carrier, tracker) = ("USPS", usps)
        } else if number.count == 13, digits.count == 9, number.prefix(2).allSatisfy(\.isLetter), s10(digits) {
            switch number.suffix(2) {
            case "GB": (carrier, tracker) = ("Royal Mail", "https://www.royalmail.com/track-your-item#/tracking-results/")
            case "US": (carrier, tracker) = ("USPS", usps)
            default: return nil
            }
        } else {
            return nil
        }
        guard let url = URL(string: tracker + number) else { return nil }
        return Answer(
            id: "parcel", title: "\(carrier) parcel", caption: number, art: .symbol("shippingbox"), action: .open(url),
            label: "Track", leads: true)
    }

    /// GS1: the last digit makes the 3-1 weighted sum a multiple of ten
    private static func mod10(_ digits: [Int]) -> Bool {
        let sum = digits.dropLast().reversed().enumerated().reduce(0) { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 3 : 1) }
        return (10 - sum % 10) % 10 == digits.last
    }

    /// UPU S10: eight serial digits and their check digit
    private static func s10(_ digits: [Int]) -> Bool {
        let sum = zip(digits, [8, 6, 4, 2, 3, 5, 9, 7]).reduce(0) { $0 + $1.0 * $1.1 }
        let check = 11 - sum % 11
        return (check == 10 ? 0 : check == 11 ? 5 : check) == digits[8]
    }
}
