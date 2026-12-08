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
    /// the gift button sits in the Library's bottom row and opens the card, which shares one line and the site's link
    /// the updater's states, posed through its driver calls: no feed, no download, no install
    static func testUpdateFlow() async {
        let updates = Updates.shared
        UserDefaults.standard.set("ready", forKey: "previewUpdate")
        record(
            "update flow: a preview saved in the defaults is no preview, so it cannot keep the updater from starting",
            Updates.preview == nil, "\(Updates.preview ?? "nil")")
        UserDefaults.standard.removeObject(forKey: "previewUpdate")
        var installs = 0, acknowledged = 0
        let reply: (SPUUserUpdateChoice) -> Void = { if $0 == .install { installs += 1 } }
        updates.showUserInitiatedUpdateCheck {}
        record("update flow: a check shows as checking", updates.flow == .checking && updates.flow.isBusy)
        record(
            "update flow: the bar takes the update's channel colour: Release or none Rigel blue, Beta Betelgeuse orange, Nightly Nebula purple",
            [nil, "release", "beta", "nightly"].map { Updates.tint(for: $0) } == [.rigel, .rigel, .betelgeuse, .nebula])
        updates.offer("9.9.9", channel: "beta", downloaded: false, reply: reply)
        record(
            "update flow: a found version waits to be asked for",
            updates.flow == .available("9.9.9") && updates.flow.offer?.title == "Download" && installs == 0)
        updates.act()
        updates.act()
        record("update flow: one press asks for the download, once", installs == 1, "\(installs)")
        updates.showDownloadInitiated {}
        // the bar's fraction after each of the driver's calls, from the download's start to ready
        var shown = [updates.flow.progress]
        let status = NSHostingView(rootView: UpdateStatus().environment(TooltipState()))
        status.frame = NSRect(origin: .zero, size: status.fittingSize)
        let item = NSWindow(contentRect: status.frame, styleMask: .borderless, backing: .buffered, defer: false)
        item.isReleasedWhenClosed = false
        item.contentView = status
        item.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        item.orderFront(nil)
        // the sidebar's pill, as wide as a narrow sidebar's
        let pill = NSHostingView(rootView: UpdatePill().environment(TooltipState()))
        pill.frame = NSRect(x: 0, y: 0, width: 220, height: pill.fittingSize.height)
        let footer = NSWindow(contentRect: pill.frame, styleMask: .borderless, backing: .buffered, defer: false)
        footer.isReleasedWhenClosed = false
        footer.contentView = pill
        footer.setFrameOrigin(NSPoint(x: -12000, y: -11000))
        footer.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        func glass(in view: NSView) -> UpdateBar.Layers? {
            view as? UpdateBar.Layers ?? view.subviews.lazy.compactMap(glass).first
        }
        /// the item as drawn, and whether a pixel of it holds anything
        func drawing() -> (NSBitmapImageRep, (Int, Int) -> Bool)? {
            guard let picture = status.bitmapImageRepForCachingDisplay(in: status.bounds) else { return nil }
            status.cacheDisplay(in: status.bounds, to: picture)
            return (picture, { picture.colorAt(x: $0, y: $1) != picture.colorAt(x: 0, y: 0) })
        }
        // points clear of the bar at the item's leading, trailing, top and bottom edges
        var gaps: [CGFloat] = []
        if let (picture, drawn) = drawing() {
            let scale = CGFloat(picture.pixelsWide) / status.bounds.width
            // still empty, so no glow lies in the gaps, and the edge's dust is well short of this column
            let column = (0..<picture.pixelsHigh).filter { drawn(Int(100 * scale), $0) }
            let row = (0..<picture.pixelsWide).filter { drawn($0, picture.pixelsHigh / 2) }
            if let top = column.first, let bottom = column.last, let left = row.first, let right = row.last {
                gaps = [left, picture.pixelsWide - 1 - right, top, picture.pixelsHigh - 1 - bottom].map { CGFloat($0) / scale }
            }
        }
        // 36pt is the toolbar capsule's height, which the item must fill for its gaps to be the capsule's
        record(
            "update flow: the download's bar is half its capsule's height, a quarter of it clear on all four sides",
            status.bounds.height == 36 && gaps.count == 4 && gaps.allSatisfy { abs($0 - 9) <= 1 },
            "item \(status.bounds.size), gaps \(gaps)")
        updates.showDownloadDidReceiveExpectedContentLength(200)
        updates.showDownloadDidReceiveData(ofLength: 50)
        shown.append(updates.flow.progress)
        record("update flow: the download says how far it is", updates.flow == .downloading(0.25), "\(updates.flow)")
        try? await Task.sleep(for: .milliseconds(100))
        let falling = glass(in: pill)?.dust.birthRate
        try? await Task.sleep(for: .milliseconds(800))
        let settled = glass(in: pill)?.dust.birthRate
        record(
            "update flow: the bar's dust falls while its front moves and stops once it is still, so a stalled download draws nothing",
            Motion.reduceMotion ? falling == 0 && settled == 0 : falling == 1 && settled == 0,
            "moving \(falling as Any), still \(settled as Any)")
        updates.showDownloadDidReceiveData(ofLength: 400)
        record("update flow: more data than promised stays a full download", updates.flow == .downloading(1), "\(updates.flow)")
        shown.append(updates.flow.progress)
        updates.showDownloadDidStartExtractingUpdate()
        shown.append(updates.flow.progress)
        updates.showExtractionReceivedProgress(0.5)
        shown.append(updates.flow.progress)
        record("update flow: unpacking has its own progress", updates.flow == .preparing(0.5) && updates.flow.offer == nil)
        // how often something watching the flow is told, over 1000 reports across the unpacking's second half
        @MainActor final class Told { var times = 0, armed = false }
        let told = Told()
        for report in 1...1000 {
            if !told.armed {
                told.armed = true
                withObservationTracking { _ = updates.flow } onChange: {
                    MainActor.assumeIsolated { (told.times, told.armed) = (told.times + 1, false) }
                }
            }
            updates.showExtractionReceivedProgress(0.5 + Double(report) / 2000)
        }
        record(
            "update flow: unpacking changes what its views see once per whole percent, however often it reports",
            told.times == 50 && updates.flow == .preparing(1), "\(told.times) changes for 1000 reports")
        updates.showExtractionReceivedProgress(1)
        shown.append(updates.flow.progress)
        record(
            "update flow: download and unpacking fill one bar from empty to full, which never moves back",
            shown.first == 0 && shown.last == 1 && shown == shown.sorted { ($0 ?? -1) < ($1 ?? -1) } && Set(shown).count >= 5,
            "\(shown.map { $0.map { "\($0)" } ?? "none" })")
        let early = updates.finishing != nil
        updates.showReady(toInstallAndRelaunch: reply)
        let finished = updates.finishing != nil && !early
        try? await Task.sleep(for: .milliseconds(200))
        /// whether the bar's layers clip to the glass capsule it sits in, and the finish's 80 dots all rest inside it
        func contained(in host: NSView) -> (Bool, String) {
            let layers = glass(in: host), dots = layers?.sparks.sublayers ?? []
            // a dot is inside the capsule when its far edge is within the capsule's radius of the capsule's spine
            let strays = dots.filter { dot in
                guard let item = layers?.bounds else { return true }
                let radius = item.height / 2, along = min(max(dot.position.x, radius), item.width - radius)
                return hypot(dot.position.x - along, dot.position.y - radius) + dot.bounds.width / 2 > radius
            }
            return (
                Motion.reduceMotion
                    || (layers?.glassClip.masksToBounds == true && layers?.glassClip.frame == layers?.bounds
                        && layers?.glassClip.cornerRadius == (layers?.bounds.height ?? 0) / 2
                        && dots.count == 80 && strays.isEmpty),
                "size \(layers?.bounds.size as Any), clips \(layers?.glassClip.masksToBounds as Any), radius \(layers?.glassClip.cornerRadius as Any), dots \(dots.count), outside \(strays.count)"
            )
        }
        /// a layer's colour in sRGB to two places, alpha last
        func rgba(_ color: CGColor?) -> [Double] {
            guard let c = color.flatMap({ NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }) else { return [] }
            return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map { (Double($0) * 100).rounded() / 100 }
        }
        let orange = rgba(NSColor(AppIconChoice.betelgeuse.glyph.base).cgColor)
        let itemFill = rgba(glass(in: status)?.flood.backgroundColor), pillFill = rgba(glass(in: pill)?.flood.backgroundColor)
        record(
            "update flow: a Beta update's finished bar is Betelgeuse orange, solid in Settings and see-through under the pill's words",
            orange.count == 4 && itemFill == orange && pillFill.prefix(3) == orange.prefix(3) && (pillFill.last ?? 1) < 1,
            "orange \(orange), item \(itemFill), pill \(pillFill)")
        let (inItem, itemDetail) = contained(in: status), (inPill, pillDetail) = contained(in: pill)
        record(
            "update flow: the finish's dots all rest inside the item's glass capsule, and the bar's layers clip to that capsule so no dust passes it",
            inItem, itemDetail)
        record("update flow: the sidebar pill's bar finishes the same way, its dust and dots never past the pill's glass", inPill, pillDetail)
        /// how far past its outline a finished bar sits on each side, left, top, right and bottom, and whether it is still a capsule
        func outset(in host: NSView) -> ([CGFloat], Bool) {
            guard let layers = glass(in: host) else { return ([], false) }
            let grown = layers.capsule.bounds, item = layers.bounds, gap = (item.height - grown.height) / 2 - grown.minY
            let sides = [-grown.minX, -grown.minY, grown.maxX - (item.width - 2 * gap), grown.maxY - (item.height - 2 * gap)]
            return (sides, layers.capsule.cornerRadius == grown.height / 2)
        }
        let (itemSides, itemRound) = outset(in: status), (pillSides, pillRound) = outset(in: pill)
        record(
            "update flow: the finish leaves each bar its own size, a capsule, in Settings and in the pill",
            itemSides == Array(repeating: 0, count: 4) && pillSides == Array(repeating: 0, count: 4) && itemRound && pillRound,
            "item \(itemSides) round \(itemRound), pill \(pillSides) round \(pillRound)")
        record(
            "update flow: a downloaded update waits for a second press before it relaunches",
            updates.flow == .ready("9.9.9") && updates.flow.offer?.title == "Relaunch" && installs == 1)
        updates.act()
        record("update flow: that press relaunches into it", installs == 2, "\(installs)")
        updates.showInstallingUpdate(withApplicationTerminated: false) {}
        record("update flow: installing shows in the sidebar pill too", updates.flow == .installing && updates.flow.showsPill)
        updates.showUpdaterError(NSError(domain: "selftest", code: 1, userInfo: [NSLocalizedDescriptionKey: "No route."])) {
            acknowledged += 1
        }
        updates.dismissUpdateInstallation()
        record(
            "update flow: a failure outlasts its session and offers another try",
            updates.flow == .failed("No route.") && updates.flow.offer?.title == "Try Again" && acknowledged == 1,
            "\(updates.flow)")
        updates.showUpdateNotFoundWithError(NSError(domain: "selftest", code: 2)) { acknowledged += 1 }
        updates.dismissUpdateInstallation()
        record(
            "update flow: nothing newer reads as up to date",
            updates.flow == .upToDate && !updates.flow.showsPill && acknowledged == 2, "\(updates.flow)")
        try? await Task.sleep(for: .seconds(Updates.finish + 0.3))
        item.setContentSize(status.fittingSize)
        try? await Task.sleep(for: .milliseconds(300))
        // the mark's height, then the points clear of the row at the item's leading and trailing edges
        var row: [CGFloat] = []
        if let (picture, drawn) = drawing() {
            let scale = CGFloat(picture.pixelsWide) / status.bounds.width
            let columns = (0..<picture.pixelsWide).filter { x in (0..<picture.pixelsHigh).contains { drawn(x, $0) } }
            // the mark is the first unbroken run of drawn columns, the words the rest
            if let first = columns.first, let last = columns.last,
                let end = zip(columns, columns.dropFirst()).first(where: { $1 != $0 + 1 })?.0
            {
                let height = (0..<picture.pixelsHigh).count { y in (first...end).contains { drawn($0, y) } }
                row = [height, first, picture.pixelsWide - 1 - last].map { CGFloat($0) / scale }
            }
        }
        item.close()
        footer.close()
        let words = NSFont.systemFont(ofSize: 12, weight: .medium)
        record(
            "update flow: the status mark stands at least as tall as a line of its words, as far from its end of the item as they are from theirs",
            row.count == 3 && row[0] >= words.ascender - words.descender && abs(row[1] - row[2]) <= 0.5,
            "mark, leading, trailing \(row), line \(words.ascender - words.descender)")
        let ended = updates.finishing == nil
        updates.offer("9.9.9", channel: nil, downloaded: true, reply: reply)
        record("update flow: an update already downloaded goes straight to relaunch", updates.flow == .ready("9.9.9"))
        record("update flow: a Release update takes Rigel blue in place of the last one's colour", 
            rgba(NSColor(updates.tint).cgColor) == rgba(NSColor(AppIconChoice.rigel.glyph.base).cgColor))
        record(
            "update flow: a download that was showing gets its finish once, on turning ready; it ends by itself, and one that arrives downloaded has none",
            finished && ended && updates.finishing == nil, "\(finished) \(ended) \(updates.finishing as Any)")
        updates.dismissUpdateInstallation()
        record("update flow: a session that ends takes its offer with it", updates.flow == .idle, "\(updates.flow)")
    }
}
#endif
