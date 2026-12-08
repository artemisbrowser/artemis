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
    /// the engine popover's effort slider: each stop taken by a click on it, then by stepping
    static func testAgentEffort(manager: TabManager) async {
        let name = "agent panel: the effort slider"
        let program = AgentTask.program, defaults = UserDefaults.standard
        AgentTask.program = nil
        defaults.removeObject(forKey: AgentEffort.storageKey)
        manager.showAgent(fresh: true)
        defer {
            AgentTask.program = program
            defaults.removeObject(forKey: AgentEffort.storageKey)
            manager.endAgent()
        }
        guard let window = BrowserWindows.shared.window(of: manager), let content = window.contentView else {
            return record("\(name): the window is up", false)
        }
        func ax(_ e: NSObject, _ key: String) -> Any? { e.responds(to: Selector(key)) ? e.value(forKey: key) : nil }
        func labelled(_ label: String, in e: NSObject, depth: Int = 0) -> NSObject? {
            if ax(e, "accessibilityLabel") as? String == label { return e }
            guard depth < 60 else { return nil }
            return (ax(e, "accessibilityChildren") as? [Any] ?? []).lazy
                .compactMap { ($0 as? NSObject).flatMap { labelled(label, in: $0, depth: depth + 1) } }.first
        }
        func popover() -> NSWindow? {
            NSApp.windows.first { $0 !== window && $0.contentView.flatMap { labelled("Effort", in: $0) } != nil }
        }
        func slider() -> NSObject? { popover()?.contentView.flatMap { labelled("Effort", in: $0) } }
        func stored() -> String { defaults.string(forKey: AgentEffort.storageKey) ?? "unset" }
        /// the header's effort, and the slider's own value
        func shown() -> [String] {
            let header = labelled("Model and effort", in: content).flatMap { ax($0, "accessibilityValue") as? String } ?? ""
            let value = slider().flatMap { ax($0, "accessibilityValueDescription") as? String ?? ax($0, "accessibilityValue") as? String }
            return [header.split(separator: " · ").last.map(String.init) ?? "", value ?? ""]
        }
        // the panel a fresh task replaces is still leaving, and takes its popover with it
        try? await Task.sleep(for: .milliseconds(700))
        await settle { labelled("Model and effort", in: content) != nil }
        _ = labelled("Model and effort", in: content)?.perform(Selector(("accessibilityPerformPress")))
        await settle { slider() != nil }
        func track() -> NSRect? { slider().flatMap { ax($0, "accessibilityFrame") as? NSValue }?.rectValue }
        // the popover and its track at rest: ten reads 40 ms apart agree
        var held = 0, last: [NSRect] = []
        for _ in 0..<100 where held < 10 {
            let now = [popover()?.frame, track()].compactMap { $0 }
            held = now.count == 2 && now == last ? held + 1 : 0
            last = now
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard let popover = popover(), let frame = track(), held == 10 else {
            return record("\(name): it is in the popover the header opens, and comes to rest", false, "\(held) \(last) \(NSApp.windows.map { "\(type(of: $0))" })")
        }

        /// a click or key reaches the popover only while the app is active and the popover key
        func focus() async {
            NSApp.activate(ignoringOtherApps: true)
            popover.makeKey()
            await settle { NSApp.isActive && popover.isKeyWindow }
        }
        let stops = AgentEffort.allCases
        var clicked: [String] = [], followed = true
        for (index, stop) in stops.enumerated().reversed() {
            await focus()
            let spot = popover.convertPoint(fromScreen: NSPoint(x: frame.minX + AgentEffortSlider.x(of: index, in: frame.width), y: frame.midY))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSEvent.mouseEvent(
                    with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: popover.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
                ).map { NSApp.sendEvent($0) }
            }
            await settle { stored() == stop.rawValue && shown() == [stop.label, stop.label] }
            clicked.append(stored())
            followed = followed && shown() == [stop.label, stop.label]
        }
        record(
            "\(name): a click on each of its five stops stores that effort, the header and the slider's value name it, and the track stays where it was",
            clicked == stops.reversed().map(\.rawValue) && followed && track() == frame,
            "\(clicked) \(shown()) \(frame) \(track() ?? .zero)")

        var stepped: [String] = []
        followed = true
        for action in ["accessibilityPerformDecrement"] + Array(repeating: "accessibilityPerformIncrement", count: stops.count)
            + ["accessibilityPerformDecrement"]
        {
            _ = slider()?.perform(Selector(action))
            try? await Task.sleep(for: .milliseconds(150))
            stepped.append(stored())
            followed = followed && shown() == [AgentEffort.stored.label, AgentEffort.stored.label]
        }
        record(
            "\(name): stepping it moves one stop at a time, stops at either end, and the header and its value follow",
            stepped == ["low", "medium", "high", "xhigh", "max", "max", "xhigh"] && followed, "\(stepped) \(shown())")

        var keyed: [String] = []
        for code in [UInt16(123), 123, 124] {
            await focus()
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let arrow = String(UnicodeScalar(code == 123 ? NSLeftArrowFunctionKey : NSRightArrowFunctionKey)!)
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: popover.windowNumber, context: nil, characters: arrow, charactersIgnoringModifiers: arrow,
                    isARepeat: false, keyCode: code
                ).map { NSApp.sendEvent($0) }
            }
            try? await Task.sleep(for: .milliseconds(150))
            keyed.append(stored())
        }
        record("\(name): the left and right arrow keys step it", keyed == ["high", "medium", "high"], "\(keyed)")

        _ = labelled("Model and effort", in: content)?.perform(Selector(("accessibilityPerformPress")))
        await settle { popover.isVisible == false }
    }
}
#endif
