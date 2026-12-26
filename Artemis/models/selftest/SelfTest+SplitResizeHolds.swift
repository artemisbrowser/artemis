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
    /// A divider drag moves the panes without rewriting the tree that says which
    /// panes a split has, and its ratios land on that tree when it ends.
    static func testSplitResizeHolds(manager: TabManager) {
        let previous = manager.selectedTabID
        let panes = (0..<2).map { _ in manager.newTab(url: nil, select: false) }
        defer {
            for pane in panes { manager.close(pane) }
            manager.selectedTabID = previous
        }
        guard let group = manager.createSplit(panes) else {
            record("split resize: split created", false)
            return
        }
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let widths = { (root: SplitNode) in root.paneFrames(in: area, gap: splitPaneGap).map(\.rect.width) }
        let before = widths(group.root)
        let divider = group.root.dividers(in: area, gap: splitPaneGap)[0]
        group.resize(path: divider.path, boundary: divider.boundary, by: 0.1)
        record("split resize: the drag moves the panes", widths(group.layoutRoot) != before)
        record("split resize: the tree holds still mid-drag", widths(group.root) == before)
        manager.commitSplitLayout(group)
        record(
            "split resize: the drag's ratios land when it ends",
            group.resizingRoot == nil && widths(group.root) != before,
            "\(widths(group.root))")
    }

    /// the card's padding animates in full screen, so a card can resize while a switch plays
    static func testSplitGapsKeepOnResize() {
        let card = SplitCardView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800)), resized = CGSize(width: 1010, height: 760)
        let halves = (0..<2).map { _ in SplitNode.Child(node: .leaf(id: UUID(), tab: UUID()), ratio: 0.5) }
        card.play(
            SplitSwitch(serial: 1, from: 0, morphs: true, edges: [:]), .split(id: UUID(), axis: .columns, children: halves),
            incoming: true, overPage: true, fades: true, toward: nil, base: .white)
        func drawn() -> CGSize? {
            guard let panes = card.subviews.last?.layer, let gaps = panes.sublayers?.first(where: { $0.zPosition == 1 }), let one = gaps.sublayers?.first
            else { return nil }
            return gaps.convert(one.frame, to: panes).size
        }
        let before = drawn()
        card.setFrameSize(resized)
        let after = drawn()
        record(
            "split: a card resized mid-switch keeps its gaps opening, at its new size",
            before != nil && after.map { abs($0.width - resized.width) < 0.1 && abs($0.height - resized.height) < 0.1 } == true,
            "\(before.map { "\($0)" } ?? "none") then \(after.map { "\($0)" } ?? "none")")
    }

    static func testSplitDividerLetsGo() async {
        weak var freed: NSWindow?
        do {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled],
                backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(SplitDivider.Handle())
            freed = window
        }
        await settle { freed == nil }
        record("split: a divider's cursor watch lets its window go", freed == nil)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let handle = SplitDivider.Handle()
        var moved: [CGFloat] = [], commits = 0
        handle.onDrag = { moved.append($0) }
        handle.onCommit = { commits += 1 }
        window.contentView?.addSubview(handle)
        func send(_ type: NSEvent.EventType, x: CGFloat) {
            guard let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: 0), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { return }
            switch type {
            case .leftMouseDown: handle.mouseDown(with: event)
            case .leftMouseDragged: handle.mouseDragged(with: event)
            default:
                handle.mouseUp(with: event)
                // the held cursor is let go by a monitor
                NSApp.sendEvent(event)
            }
        }
        send(.leftMouseDown, x: 10)
        send(.leftMouseDragged, x: 30)
        handle.removeFromSuperview()
        await settle(.seconds(1)) { commits > 0 }
        let atRemoval = commits
        send(.leftMouseDragged, x: 50)
        send(.leftMouseUp, x: 50)
        try? await Task.sleep(for: .milliseconds(50))
        record(
            "split: a divider that goes away mid-drag keeps the size it had, once",
            moved == [20] && atRemoval == 1 && commits == 1, "moved \(moved), committed \(atRemoval) at removal, \(commits) in all")
    }
}
#endif
