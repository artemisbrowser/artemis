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
    /// the bar drawn with each kind of answer; each lands as a PNG in the temporary directory's `artemis-shots`
    static func testAnswerShots(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let stub = answersStub() else {
            return record("answer shots: the window and a loopback server are up", false)
        }
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "artemis-shots")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = "http://127.0.0.1:\(stub.port)"
        WebAnswers.stub = base
        let habits = manager.currentProfile.inputHistory
        let searches = ["liquid glass swiftui", "best ramen near shibuya", "swift 6 concurrency"]
        searches.reversed().forEach(habits.recordSearch)
        let lastPlace = UserDefaults.standard.string(forKey: "answersWeatherPlace")
        defer {
            WebAnswers.stub = nil
            CurrencyAnswer.store(day: "", fetched: Date(), perEuro: nil)
            UserDefaults.standard.set(lastPlace, forKey: "answersWeatherPlace")
            searches.forEach(habits.forgetSearch)
            manager.isCommandBarVisible = false
            stub.close()
        }
        CurrencyAnswer.store(day: "", fetched: Date(), perEuro: nil)
        NSApp.activate(ignoringOtherApps: true)
        becomeKey(window)
        manager.openNewTabBar()
        await settle(.seconds(2)) { window.firstResponder is NSTextView }
        // name, what's typed, the longest plausible form, and what VoiceOver calls the row
        let kinds = [
            ("maths", "80 + 15%", "123456789 * 987654321 + 0.123456789", "Calculation"),
            ("percent", "20% tip on 45", "percent change from 1234567.89 to 9876543.21", "Calculation"),
            ("bits", "0xff & 0x0f", "0xffffffff << 20 | 0xabcdef", "Calculation"),
            ("units", "12 km in miles", "123456.789 km in miles", "Conversion"),
            ("time", "3pm utc in tokyo", "11:30 pm new york in tokyo", "Time"),
            ("dates", "days until 25 december", "days between 1 january 1900 and 31 december 2099", "Date"),
            ("timestamp", "unix 1700000000", "unix 1700000000000", "Timestamp"),
            ("colour", "#ff8800", "hsl(210, 50%, 40%)", "Colour"),
            ("dictionary", "define serendipity", "define antidisestablishmentarianism", "Definition"),
            ("currency", "20 usd in eur", "1234567.89 usd in gbp", "Currency"),
            ("weather", "weather paris", "weather paris", "Weather"), ("sun", "sunset in paris", "sunset in paris", "Weather"),
            ("past", "weather in paris yesterday", "what was the weather like in paris on 4 july 2025", "Weather"),
            ("air", "air quality in paris", "paris aqi", "Air quality"),
            ("wikipedia", "wiki alan turing", "wiki alan turing", "Wikipedia"), ("flight", "ba117", "flight ba 117", "Flight"),
            ("callsign", "ryr61fx", "flight ryr61fx", "Flight"), ("size", "1920x1080", "1920 x 1080", "Calculation"), ("sum", "45x8", "11-2", "Calculation"),
            ("pair", "£33 €", "33 pounds dollars", "Currency"),
            ("date", "1/11/23", "how long since 1 january 2020", "Date"),
            ("clock", "how long since 6:37", "how long since 4/12/26 6:37pm", "Date"),
            ("minutes", "time since 06/05/23 5:25 in minutes", "how many hours until christmas", "Date"),
            ("holiday", "when is easter", "how long since the last easter", "Date"),
            ("held", "seconds in a year", "how many feet in a mile", "Conversion"),
            ("sky", "when is the next full moon", "when is passover", "Date"),
            ("age", "how old is someone born on 4/12/1990", "what week is it", "Date"),
            ("words", "2027 in roman numerals", "1234 in words", "Calculation"),
            ("theory", "factors of 360", "is 91 a prime number?", "Calculation"),
            ("text", "base64 \"Hello\"", "title case \"the old man and the sea\"", "Text"),
            ("span", "90 minutes after 3pm", "10 working days from today", "Time"),
            ("zones", "time difference london tokyo", "what phase is the moon", "Time"),
            ("fact", "what is the speed of light", "atomic number of gold", "Fact"),
            ("shape", "volume of sphere radius 3", "pi to 20 digits", "Calculation"),
            ("chance", "roll 2d6", "flip a coin", "Chance"),
            ("person", "how old is paul mccartney", "days since freddie mercury died", "Person"),
            ("country", "capital of france", "what languages are spoken in south africa", "Country"),
            ("event", "when did ww2 end", "when was the great fire of london", "Event"),
            ("parcel", "1Z999AA10123456784", "9400111899223197428497", "Parcel"),
            ("translate", "translate good morning to french", "translate the weather is lovely this morning to french", "Translation"),
            ("place", "map of the eiffel tower", "directions to the eiffel tower", "Place"),
        ]
        let findPlace = PlaceAnswer.find
        PlaceAnswer.find = { query in
            PlaceAnswer.Spot(
                name: query.capitalized, address: "Champ de Mars, 5 Avenue Anatole France, 75007 Paris, France", latitude: 48.8584, longitude: 2.2945)
        }
        let look = manager.currentSpace.appearance
        let appearance = NSApp.appearance
        let frame = window.frame
        // SwiftUI builds its accessibility tree only once an assistive client sets this
        let enhanced = Selector(("accessibilitySetEnhancedUserInterfaceAttribute:"))
        if NSApp.responds(to: enhanced) { NSApp.perform(enhanced, with: NSNumber(value: true)) }
        defer {
            PlaceAnswer.find = findPlace
            manager.currentSpace.appearance = look
            NSApp.appearance = appearance
            window.setFrame(frame, display: true)
            if NSApp.responds(to: enhanced) { NSApp.perform(enhanced, with: NSNumber(value: false)) }
        }
        func ax(_ element: NSObject, _ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
        /// the answer row as VoiceOver reads it: the one row whose keys are spoken
        func spoken(in element: NSObject, depth: Int = 0) -> String? {
            guard depth < 40 else { return nil }
            if let value = ax(element, "accessibilityValue") as? String, value.contains("Return"),
                let label = ax(element, "accessibilityLabel") as? String
            {
                return "\(label): \(value)"
            }
            return (ax(element, "accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { spoken(in: $0, depth: depth + 1) } }.first
        }
        func shoot(_ name: String, _ text: String) async {
            guard let field = window.firstResponder as? NSTextView else {
                return record("answer shots: the bar holds the keys (\(name))", false)
            }
            field.selectAll(nil)
            field.insertText(text, replacementRange: field.selectedRange())
            try? await Task.sleep(for: .milliseconds(name.hasSuffix("translate") ? 3000 : 1500))
            // an answer or command in row 0 is selected already
            if !name.hasSuffix("action"), (LocalAnswers.answer(for: text) ?? CurrencyAnswer.answer(for: text))?.leads != true {
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
                    isARepeat: false, keyCode: 125
                ).map { NSApp.postEvent($0, atStart: false) }
            }
            try? await Task.sleep(for: .milliseconds(400))
            let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            let written = (try? png?.write(to: folder.appending(path: "answers-\(name).png"))) != nil
            record("answer shots: the bar draws (\(name))", written && (image?.height ?? 0) > 200, "\(image?.width ?? 0)×\(image?.height ?? 0)")
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await shoot("recents", "")
        var unread: [String] = []
        for (name, text, _, kind) in kinds {
            await shoot(name, text)
            let row = spoken(in: window) ?? "nothing"
            if !row.contains(": \(kind), ") || !row.hasSuffix("Return") || row.hasPrefix(":") { unread.append("\(name) reads \(row)") }
            if name == "maths", !row.hasSuffix("Fill, Tab, Copy, Return") { unread.append("maths keys read \(row)") }
            if name == "callsign", !row.contains(", Boeing 737 MAX 8, ") || row.contains("Photo") { unread.append("a flight's plane reads \(row)") }
            if name == "wikipedia", !row.hasSuffix("Copy, Command C, Open, Return") { unread.append("wikipedia keys read \(row)") }
        }
        if NSApp.responds(to: enhanced) {
            record("answers: VoiceOver reads each answer row's value, kind and keys", unread.isEmpty, unread.joined(separator: " | "))
        } else {
            note("answers: VoiceOver record skipped, AppKit lacks the enhanced-UI switch")
        }
        await shoot("action", "toggle sidebar")
        NSApp.appearance = NSAppearance(named: .aqua)
        manager.currentSpace.appearance = SpaceAppearance(colors: [RGBA(0.95, 0.91, 0.82), RGBA(0.99, 0.96, 0.9)])
        for (name, text, _, _) in kinds + [("action", "toggle sidebar", "", "")] { await shoot("lightspace-\(name)", text) }
        window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: max(window.minSize.width, 640), height: frame.height), display: true)
        try? await Task.sleep(for: .milliseconds(600))
        for (name, _, long, _) in kinds { await shoot("narrow-light-\(name)", long) }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        manager.currentSpace.appearance = look
        for (name, _, long, _) in kinds { await shoot("narrow-\(name)", long) }
    }
}
#endif
