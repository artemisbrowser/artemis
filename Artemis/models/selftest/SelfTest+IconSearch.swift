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
    /// the error log's promises, checked on values of its own: nothing here is
    /// recorded into the real log
    static func testIconSearch() async {
        let search = IconSearch.shared
        let home = await search.search("home", emoji: false), homeEmoji = await search.search("home", emoji: true)
        record("icon search: home finds the house first", home.first == "house.fill" && homeEmoji.prefix(3).contains("🏠"),
               "\(home.prefix(3)) \(homeEmoji.prefix(3))")
        let work = await search.search("work", emoji: false)
        record("icon search: work means a briefcase", work.first == "briefcase.fill", "\(work.prefix(3))")
        let typing = await search.search("hou", emoji: false)
        record("icon search: an unfinished word matches as a prefix", typing.first == "house.fill", "\(typing.prefix(3))")
        let cooking = await search.search("cooking", emoji: true)
        record("icon search: flags match only literally", !cooking.contains("🇨🇰"), "\(cooking.prefix(8))")
        let uni = await search.suggestions(for: "Uni")
        record("icon search: a space called Uni suggests the graduation cap", uni.first == "graduationcap.fill", "\(uni.prefix(4))")
        let rude = ["💦", "🍆", "🍑", "🖕"], names = ["Uni work", "Sweat", "Gym", "Eggplant", "Peach", "Middle finger", "Water", "Fruit"]
        var leaked: [String] = []
        for name in names {
            leaked += await search.suggestions(for: name, ideas: rude + ["water", "fruit", "hand"]).filter { rude.contains($0) }.map { "\(name) \($0)" }
        }
        record("icon search: emoji with a rude meaning are never suggested", leaked.isEmpty, leaked.joined(separator: ", "))
        let peach = await search.search("peach", emoji: true), eggplant = await search.search("eggplant", emoji: true)
        record("icon search: they are still found by name", peach.contains("🍑") && eggplant.contains("🍆"), "\(peach.prefix(3)) \(eggplant.prefix(3))")
        testIconPickerGroups()
        guard (Addons.intelligence?.isReady ?? false) else { return note("icon ideas skipped: the on-device model isn't ready") }
        let phrase = "I'm running late for work"
        let ideas = await Addons.intelligence?.iconIdeas(for: phrase) ?? []
        let late = await search.search(phrase, emoji: true, ideas: ideas)
        record("icon search: the model reads a phrase for its meaning", !ideas.isEmpty && late.prefix(12).contains { "🏃⏰⏱️🕐💼".contains($0) },
               "\(ideas) → \(late.prefix(12).joined())")
    }

    /// the picker's groups hold the whole catalogue, and its bar reads over any colour
    private static func testIconPickerGroups() {
        let symbols = Set(SFSymbols.categories.flatMap(\.symbols)), emoji = Set(Emojis.categories.flatMap(\.emoji).map(\.glyph))
        let missing = symbols.symmetricDifference(IconGroup.symbols.flatMap(\.icons)).union(emoji.symmetricDifference(IconGroup.emoji.flatMap(\.icons)))
        record("icon picker: every icon and emoji is in a group", missing.isEmpty, "\(missing.sorted().prefix(8))")
        let unknown = (IconGroup.symbols + IconGroup.emoji).map(\.symbol).filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
        record("icon picker: every group has a symbol", unknown.isEmpty, "\(unknown)")

        // the corners of the colour cube bound every colour a space can put behind the bar
        let corners = (0..<8).map { [Double($0 & 1), Double($0 >> 1 & 1), Double($0 >> 2 & 1)] }
        var worst = (ratio: Double.infinity, place: "")
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: look)?.performAsCurrentDrawingAppearance {
                func over(_ color: Color, _ under: [Double], _ opacity: Double = 1) -> [Double] {
                    guard let top = NSColor(color).usingColorSpace(.sRGB) else { return under }
                    let alpha = top.alphaComponent * opacity
                    return zip([top.redComponent, top.greenComponent, top.blueComponent], under).map { $0 * alpha + $1 * (1 - alpha) }
                }
                for corner in corners {
                    let bar = over(IconPicker.barBacking, corner), symbol = over(Color(nsColor: .labelColor), bar, IconPicker.barSymbolOpacity)
                    let lights = [bar, symbol].map { RGBA($0[0], $0[1], $0[2]).luminance }.sorted()
                    let ratio = (lights[1] + 0.05) / (lights[0] + 0.05)
                    if ratio < worst.ratio { worst = (ratio, "\(look.rawValue) over \(corner)") }
                }
            }
        }
        record("icon picker: the bar's symbols keep 3:1 over any colour", worst.ratio >= 3, "\(worst.ratio) in \(worst.place)")
    }

    /// a space's suggested icons are only at the top of its icon picker, not under its name
    static func testIconSuggestPlace(manager: TabManager, shot: Bool = false) async {
        let home = manager.currentSpace, wasCollapsed = manager.isSidebarCollapsed
        let space = manager.createSpace(name: "Uni", icon: "star", appearance: SpaceAppearance(), profileID: manager.currentProfile.id)
        manager.isSidebarCollapsed = false
        func control(_ label: String, in element: NSObject, depth: Int = 0) -> NSObject? {
            func ax(_ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
            if ax("accessibilityLabel") as? String == label { return element }
            guard depth < 60 else { return nil }
            return (ax("accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { control(label, in: $0, depth: depth + 1) } }.first
        }
        func anywhere(_ label: String) -> NSObject? { NSApp.windows.lazy.compactMap { $0.contentView.flatMap { control(label, in: $0) } }.first }
        func top(_ label: String) -> CGFloat? { (anywhere(label)?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue.maxY }
        manager.editSpacePending = space.id
        await settle { anywhere("Discard changes") != nil }
        // the strip searches 250 ms after the name settles
        try? await Task.sleep(for: .seconds(1))
        let strip = anywhere("Suggested icons") != nil
        if shot, let window = NSApp.windows.first(where: { $0.contentView.flatMap { control("Discard changes", in: $0) } != nil }) {
            typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
            let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ARTEMIS_BENCH_DIR"] ?? "/private/tmp/artemis-perf")
                .appending(path: "iconsuggestshots")
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let image = createImage?(.null, 1 << 3, CGWindowID(window.windowNumber), 1 | 1 << 3)?.takeRetainedValue()
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            record("icon suggestions shot: the space editor is imaged", (try? png?.write(to: out.appending(path: "editor.png"))) != nil)
        }
        _ = anywhere("Choose Icon")?.perform(Selector(("accessibilityPerformPress")))
        await settle { anywhere("Suggested") != nil }
        let first = SFSymbols.categories.first?.name ?? ""
        let above = top("Suggested").flatMap { suggested in top(first).map { suggested > $0 } }
        record(
            "icon suggestions: a space's suggested icons are only at the top of its icon picker",
            !strip && above == true,
            "strip under the name \(strip), picker's Suggested above \(first) \(above.map { "\($0)" } ?? "nil")")
        // a group's name is on its heading, once drawn, and on its button in the bar
        func frames(_ label: String) -> [CGRect] {
            func all(_ element: NSObject, depth: Int = 0) -> [CGRect] {
                func ax(_ key: String) -> Any? { element.responds(to: Selector(key)) ? element.value(forKey: key) : nil }
                let mine = ax("accessibilityLabel") as? String == label ? (ax("accessibilityFrame") as? NSValue)?.rectValue : nil
                guard depth < 60 else { return [] }
                return [mine].compactMap(\.self) + (ax("accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }.flatMap { all($0, depth: depth + 1) }
            }
            return NSApp.windows.compactMap(\.contentView).flatMap { all($0) }
        }
        let far = "Health & Sport", undrawn = frames(far).count
        _ = anywhere(far)?.perform(Selector(("accessibilityPerformPress")))
        func rise() -> CGFloat? { frames(far).count == 2 ? frames(far).map(\.midY).max().map { $0 - frames(far).map(\.midY).min()! } : nil }
        await settle { rise().map { (260...340).contains($0) } == true }
        record(
            "icon picker: a button in the bar brings its group to the top", undrawn == 1 && rise().map { (260...340).contains($0) } == true,
            "\(undrawn) before, then \(frames(far))")
        let picker = NSApp.windows.first { $0.contentView.flatMap { control(far, in: $0) } != nil }
        func fields(_ view: NSView) -> [NSTextField] { [view as? NSTextField].compactMap(\.self) + view.subviews.flatMap(fields) }
        /// how far each drawn heading sits above its button in the bar; the one at the top of the list is 260 to 340 above
        func headings() -> [String: Int] {
            IconGroup.symbols.reduce(into: [:]) { found, group in
                let ys = frames(group.name).map(\.midY)
                if ys.count == 2 { found[group.name] = Int(ys.max()! - ys.min()!) }
            }
        }
        for group in ["Food", far] {
            picker?.makeFirstResponder(picker?.contentView.flatMap { fields($0).first(where: \.isEditable) })
            (picker?.firstResponder as? NSTextView)?.insertText("home", replacementRange: NSRange(location: NSNotFound, length: 0))
            await settle { headings().isEmpty && anywhere("house fill") != nil }
            let searched = headings().isEmpty && anywhere("house fill") != nil
            _ = anywhere(group)?.perform(Selector(("accessibilityPerformPress")))
            await settle { headings()[group].map { (260...340).contains($0) } == true }
            let landed = headings().filter { (260...340).contains($0.value) }.map(\.key)
            record(
                "icon picker: \(group)'s button pressed during a search brings its group to the top", searched && landed == [group],
                "searched \(searched), at the top \(landed), headings \(headings())")
        }
        for _ in 0..<2 {
            NSApp.keyWindow?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
            try? await Task.sleep(for: .milliseconds(300))
        }
        await settle { anywhere("Discard changes") == nil }
        manager.deleteSpace(space)
        manager.selectSpace(home)
        manager.isSidebarCollapsed = wasCollapsed
        manager.undo.removeAllActions()
    }
}
#endif
