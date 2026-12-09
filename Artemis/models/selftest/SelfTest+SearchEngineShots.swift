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
    /// the Custom Search Engines sheet as the window server composites it: empty, listing, and its form.
    /// each lands as a PNG in the temporary directory's `artemis-shots`
    static func testSearchEngineShots(manager: TabManager) async {
        guard let window = BrowserWindows.shared.window(of: manager), let presenter = window.contentViewController else {
            record("search engine shots: a window to present on", false)
            return
        }
        let previous = Bangs.custom
        let chosen = manager.currentProfile.searchEngine
        defer {
            Bangs.setCustom(previous)
            manager.currentProfile.searchEngine = chosen
        }
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let createImage = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage").map { unsafeBitCast($0, to: CreateImage.self) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "artemis-shots")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let engines = [
            Bang(trigger: "sx", name: "SearXNG", template: "http://localhost:8080/search?q={q}",
                suggest: "http://localhost:8080/autocompleter?q={q}"),
            Bang(trigger: "docs", name: "Swift Docs", template: "https://developer.apple.com/search/?q={q}"),
            Bang(trigger: "mdn", name: "MDN", template: "https://developer.mozilla.org/en-US/search?q={q}"),
        ]
        let stages: [(String, [Bang], SearchEnginesEditor.Form?)] = [
            ("empty", [], nil), ("list", engines, nil), ("add", engines, .new), ("edit", engines, .edit(engines[0])),
        ]
        // an inactive window draws its buttons dimmed
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        for (name, bangs, form) in stages {
            Bangs.setCustom(bangs)
            manager.currentProfile.searchEngine = bangs.first.map { .bang($0.trigger) } ?? chosen
            let sheet = NSHostingController(rootView: SearchEnginesEditor(tabManager: manager, form: form))
            presenter.presentAsSheet(sheet)
            try? await Task.sleep(for: .seconds(2))
            let image = (sheet.view.window?.windowNumber).flatMap {
                createImage?(.null, 1 << 3, CGWindowID($0), 1 | 1 << 3)?.takeRetainedValue()
            }
            let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
            let written = (try? png?.write(to: folder.appending(path: "search-engines-\(name).png"))) != nil
            record(
                "search engine shots: the sheet draws (\(name))", written && (image?.height ?? 0) > 200,
                "\(image?.width ?? 0)×\(image?.height ?? 0)")
            presenter.dismiss(sheet)
            try? await Task.sleep(for: .milliseconds(700))
        }
    }
}
#endif
