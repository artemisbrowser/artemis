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
    /// a stage for recording the bar: a furnished space in Top, with the bar's targets in window points
    /// (top-left origin) rewritten to demo/layout.json until demo/done appears
    static func demoTabBar(manager: TabManager) async {
        WindowChrome.offersTop = true
        defer { WindowChrome.offersTop = false }
        let files = FileManager.default
        guard files.fileExists(atPath: demoDir.path), let window = BrowserWindows.shared.window(of: manager) else { return }
        let defaults = UserDefaults.standard
        let home = manager.currentSpace
        let profile = manager.currentProfile.id
        func page(_ host: String, pinned: Bool = false) -> BrowserTab {
            BrowserTab(restoring: URL(string: "https://\(host)/")!, pinned: pinned)
        }
        let studio = manager.createSpace(
            name: "Studio", icon: "paintpalette.fill", appearance: SpacePreset.all[2].appearance, profileID: profile)
        let work = manager.createSpace(
            name: "Work", icon: "briefcase.fill", appearance: SpacePreset.all[1].appearance, profileID: profile)
        let personal = manager.createSpace(
            name: "Personal", icon: "house.fill", appearance: SpacePreset.all[5].appearance, profileID: profile)
        for space in [studio, work, personal] { space.tabs.removeAll() }
        let pins = ["linear.app", "figma.com", "notion.so"].map { page($0, pinned: true) }
        let today = ["apple.com", "en.wikipedia.org", "news.ycombinator.com", "developer.apple.com", "theverge.com"]
            .map { page($0) }
        let reading = ["arstechnica.com", "nytimes.com"].map { page($0) }
        let papers = ["arxiv.org", "nature.com"].map { page($0) }
        let favourites = ["github.com", "youtube.com", "calendar.google.com"].map { page($0) }
        studio.tabs += pins + reading + papers + today + favourites
        studio.normalizeTree()
        let readingFolder = manager.newFolder(named: "Reading", at: 0, space: studio)!
        for tab in reading { studio.moveEntry(.tab(tab.id), to: .folder(readingFolder.id), at: readingFolder.children.count) }
        let papersFolder = manager.newFolder(named: "Papers", in: .folder(readingFolder.id), space: studio)!
        for tab in papers { studio.moveEntry(.tab(tab.id), to: .folder(papersFolder.id), at: papersFolder.children.count) }
        studio.normalizeTree()
        manager.setExpanded(papersFolder, false)
        manager.setExpanded(readingFolder, false)
        work.tabs += [page("mail.google.com", pinned: true), page("slack.com"), page("docs.google.com"), page("trello.com")]
        work.normalizeTree()
        personal.tabs += [page("open.spotify.com", pinned: true), page("reddit.com"), page("bbc.co.uk")]
        personal.normalizeTree()
        manager.selectSpace(studio, animatePosition: false)
        let earlier = Set(manager.essentials.map(\.id))
        for tab in favourites { manager.toggleEssential(tab) }
        defer {
            manager.selectSpace(studio, animatePosition: false)
            for tab in manager.essentials where !earlier.contains(tab.id) { manager.toggleEssential(tab) }
            defaults.set(false, forKey: WindowChrome.tabsOnTopKey)
            manager.selectSpace(home, animatePosition: false)
            for space in [studio, work, personal] { manager.deleteSpace(space) }
        }
        defaults.set(true, forKey: WindowChrome.tabsOnTopKey)
        window.setFrame(NSRect(x: 160, y: 120, width: 1280, height: 780), display: true)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        for space in [work, personal, studio] {
            manager.selectSpace(space, animatePosition: false)
            for tab in space.tabs + (space.id == studio.id ? favourites : []) {
                manager.selectedTabID = tab.id
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
        manager.selectedTabID = today[0].id
        manager.isCommandBarVisible = false
        try? await Task.sleep(for: .seconds(2))

        func strip() -> StripView? {
            func find(_ view: NSView) -> StripView? { view as? StripView ?? view.subviews.lazy.compactMap(find).first }
            return window.contentView.flatMap(find)
        }
        func host(_ tab: BrowserTab) -> String {
            (tab.url ?? tab.pendingURL ?? tab.lastAttemptedURL)?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "?"
        }
        let height = window.frame.height
        let done = demoDir.appending(path: "done")
        let layout = demoDir.appending(path: "layout.json")
        try? files.removeItem(at: done)
        let deadline = ContinuousClock.now + .seconds(240)
        var tick = 0
        while !files.fileExists(atPath: done.path), ContinuousClock.now < deadline {
            tick += 1
            if tick % 15 == 0, let bar = strip(), let drop = bar.drop {
                let rowY = height - bar.convert(NSPoint(x: 0, y: bar.bounds.midY), to: nil).y
                var points: [String: [CGFloat]] = [:]
                let (rows, _) = StripView.drilled(manager.currentSpace.rows(in: .today))
                for index in bar.placement.visible(at: bar.offset) where rows.indices.contains(index) {
                    let frame = bar.placement.frames[index]
                    let x = bar.convert(NSPoint(x: frame.x + frame.width / 2 - bar.offset, y: 0), to: nil).x
                    let name = switch rows[index].kind {
                    case .tab(let tab): host(tab)
                    case .folder(let folder): folder.name
                    case .group: "split"
                    }
                    points["strip:" + name] = [x, rowY]
                }
                points["ball"] = [(drop.spaceBall.lowerBound + drop.spaceBall.upperBound) / 2, rowY]
                for (index, space) in manager.spaces.enumerated() {
                    points["space:" + space.name] = [
                        drop.spaceBall.lowerBound + (SpaceBall.side - SpaceBall.pitch) / 2 + SpaceBall.pitch * (CGFloat(index) + 0.5), rowY,
                    ]
                }
                let pinned = manager.currentSpace.rows(in: .pinned).filter { $0.depth == 0 }
                for row in pinned { if let x = drop.pinMids[row.id], let tab = row.tabs.first { points["pin:" + host(tab)] = [x, rowY] } }
                points["pinGap"] = [(drop.spaceBall.upperBound + (pinned.first.flatMap { drop.pinMids[$0.id] } ?? drop.spaceBall.upperBound + 40)) / 2, rowY]
                points["favZone"] = [drop.spaceBall.lowerBound - 24, rowY]
                if let data = try? JSONEncoder().encode(points) { try? data.write(to: layout, options: .atomic) }
            }
            try? await Task.sleep(for: .milliseconds(16))
        }
        try? files.removeItem(at: layout)
    }
}
#endif
