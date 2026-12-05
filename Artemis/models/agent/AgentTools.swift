// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// one frame discovered during a snapshot, with its viewport offset relative to the main frame
struct AgentFrameEntry {
    let prefix: String
    let frame: WKFrameInfo
    let offset: CGPoint
    let url: String
}

extension AgentBridge {
    private static let secretError =
        "That field takes a password, a card detail, a code or a key. Agents never type those in Artemis; ask the user to do it themselves."

    // MARK: - Frame Registry & Multi-Frame Snapshots

    func frameTarget(for uid: String?, in tab: BrowserTab) -> (frame: WKFrameInfo?, offset: CGPoint) {
        guard let uid, let match = uid.firstMatch(of: /^(f\d+)e\d+$/) else {
            return (nil, .zero)
        }
        let prefix = String(match.1)
        if let entry = frameRegistries[tab.id]?[prefix] {
            return (entry.frame, entry.offset)
        }
        return (nil, .zero)
    }

    func takeSnapshot(on tab: BrowserTab, arguments: [String: Any], returnPair: Bool = false) async throws -> (text: String, tree: String, diff: String) {
        let interactive = arguments["interactive"] as? Bool ?? false
        let showHidden = arguments["showHidden"] as? Bool ?? false
        let ref = arguments["ref"] as? String
        let selector = arguments["selector"] as? String
        let wantsDiff = arguments["diff"] as? Bool ?? false
        let defaultMax = (wantsDiff || returnPair) ? 16_384 : 60_000
        let rawMax = (arguments["maxBytes"] as? NSNumber)?.intValue ?? defaultMax
        let maxBytes = max(1024, min(rawMax, 200_000))

        let full: String
        if let ref, ref.firstMatch(of: /^(f\d+)e\d+$/) != nil {
            let target = frameTarget(for: ref, in: tab)
            let opts: [String: Any] = [
                "prefix": String(ref.prefix { $0 != "e" }),
                "interactive": interactive,
                "showHidden": showHidden,
                "ref": ref,
                "maxBytes": maxBytes,
                "includeHeader": true,
            ]
            full = try await Self.page(tab, "return A.snapshot(opts);", ["opts": opts], frame: target.frame)
        } else {
            full = try await snapshotAllFrames(
                on: tab, interactive: interactive, showHidden: showHidden,
                ref: ref, selector: selector, maxBytes: maxBytes)
        }

        let scopeKey = "\(tab.id.uuidString)|\(interactive)|\(showHidden)|\(ref ?? "")|\(selector ?? "")"
        let previous = lastSnapshots[scopeKey]
        lastSnapshots[scopeKey] = full

        if wantsDiff || returnPair {
            let computed = AgentPage.diffSnapshots(previous: previous, current: full, maxBytes: maxBytes)
            let output = wantsDiff ? computed.text : AgentPage.truncate(full, maxBytes: maxBytes)
            return (output, AgentPage.truncate(full, maxBytes: maxBytes), computed.text)
        }
        let truncated = AgentPage.truncate(full, maxBytes: maxBytes)
        return (truncated, truncated, truncated)
    }

    private func snapshotAllFrames(
        on tab: BrowserTab, interactive: Bool, showHidden: Bool,
        ref: String?, selector: String?, maxBytes: Int
    ) async throws -> String {
        let mainOpts: [String: Any] = [
            "prefix": "",
            "interactive": interactive,
            "showHidden": showHidden,
            "ref": ref ?? NSNull(),
            "selector": selector ?? NSNull(),
            "maxBytes": maxBytes,
            "includeHeader": true,
        ]
        // when scoped to a ref/selector, snapshot main frame directly
        if ref != nil || selector != nil {
            return try await Self.page(tab, "return A.snapshot(opts);", ["opts": mainOpts])
        }

        let allFrames = await PageTranslation.allFrames(in: tab.webView) ?? []
        let childFrames = allFrames.filter { !$0.isMainFrame }
        if childFrames.isEmpty {
            frameRegistries[tab.id] = [:]
            return try await Self.page(tab, "return A.snapshot(opts);", ["opts": mainOpts])
        }

        // gather iframe viewport offsets from main frame (and any nested parent frames)
        let parentRects = await Self.iframeRects(in: tab, frame: nil)
        var registry: [String: AgentFrameEntry] = [:]
        var usedRectIndices = Set<Int>()
        for (idx, frame) in childFrames.enumerated() {
            let prefix = "f\(idx + 1)"
            let frameURL = frame.request.url?.absoluteString ?? ""
            var offset = CGPoint.zero
            if let matchedIndex = Self.matchIframeRect(url: frameURL, rects: parentRects, used: usedRectIndices) {
                usedRectIndices.insert(matchedIndex)
                offset = CGPoint(x: parentRects[matchedIndex].left, y: parentRects[matchedIndex].top)
            }
            registry[prefix] = AgentFrameEntry(prefix: prefix, frame: frame, offset: offset, url: frameURL)
        }
        frameRegistries[tab.id] = registry

        // snapshot main frame and child frames concurrently
        let childBudget = max(2048, maxBytes / max(2, childFrames.count + 1))
        let mainText = try await Self.page(tab, "return A.snapshot(opts);", ["opts": mainOpts])

        var childOutputs: [(Int, String, String, String)] = []
        await withTaskGroup(of: (Int, String, String, String)?.self) { group in
            for (idx, frame) in childFrames.enumerated() {
                let prefix = "f\(idx + 1)"
                let frameURL = frame.request.url?.absoluteString ?? ""
                group.addTask { @MainActor in
                    let opts: [String: Any] = [
                        "prefix": prefix,
                        "interactive": interactive,
                        "showHidden": showHidden,
                        "maxBytes": childBudget,
                        "includeHeader": false,
                    ]
                    guard let body = try? await Self.page(tab, "return A.snapshot(opts);", ["opts": opts], frame: frame) else {
                        return nil
                    }
                    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return nil }
                    return (idx, prefix, frameURL, trimmed)
                }
            }
            for await item in group {
                if let item { childOutputs.append(item) }
            }
        }

        if childOutputs.isEmpty { return mainText }
        var combined = mainText
        for (_, prefix, url, body) in childOutputs.sorted(by: { $0.0 < $1.0 }) {
            let header = url.isEmpty ? "\n\n--- Frame \(prefix) ---\n" : "\n\n--- Frame \(prefix) (\(url)) ---\n"
            combined += header + body
        }
        return AgentPage.truncate(combined, maxBytes: maxBytes)
    }

    private struct IframeRect {
        let src: String
        let left: Double
        let top: Double
    }

    private static func iframeRects(in tab: BrowserTab, frame: WKFrameInfo?) async -> [IframeRect] {
        guard let raw = try? await page(tab, "return A.iframeList();", frame: frame),
            let items = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [[String: Any]]
        else { return [] }
        return items.map {
            IframeRect(
                src: $0["src"] as? String ?? "",
                left: ($0["left"] as? NSNumber)?.doubleValue ?? 0,
                top: ($0["top"] as? NSNumber)?.doubleValue ?? 0)
        }
    }

    private static func matchIframeRect(url: String, rects: [IframeRect], used: Set<Int>) -> Int? {
        if !url.isEmpty {
            if let exact = rects.indices.first(where: { !used.contains($0) && rects[$0].src == url }) {
                return exact
            }
            let host = URL(string: url)?.host() ?? ""
            if !host.isEmpty,
                let hostMatch = rects.indices.first(where: { !used.contains($0) && rects[$0].src.contains(host) })
            {
                return hostMatch
            }
        }
        return rects.indices.first(where: { !used.contains($0) })
    }

    // MARK: - Trusted Native Input & DOM Fallback

    func performClick(
        on tab: BrowserTab, arguments: [String: Any], preferNative: Bool
    ) async throws -> String {
        let uid = try Self.required(arguments["uid"] as? String, "uid")
        let target = frameTarget(for: uid, in: tab)
        let mode = (arguments["mode"] as? String)?.lowercased() ?? (preferNative ? "native" : "dom")
        if mode == "native", let info = try await targetInfo(uid, in: tab, frame: target.frame),
            info.width > 0, info.height > 0
        {
            let button = Self.parseMouseButton(arguments["button"] as? String)
            let clickCount = max(1, min((arguments["clickCount"] as? NSNumber)?.intValue ?? 1, 3))
            let mods = AgentInput.modifierFlags(from: arguments["modifiers"] as? [String] ?? [])
            let pt = CGPoint(x: info.x + target.offset.x, y: info.y + target.offset.y)
            do {
                try await AgentInput.shared.click(at: pt, in: tab.webView, button: button, clickCount: clickCount, modifiers: mods)
                await tab.settle { Self.waiting(on: tab) != nil }
                return "Clicked \(info.desc)."
            } catch AgentInput.DispatchError.unavailable {
                // fall back to synthetic DOM click below
            }
        }
        let text = try await Self.page(tab, "return A.click(uid);", ["uid": uid], frame: target.frame)
        await tab.settle { Self.waiting(on: tab) != nil }
        return text
    }

    func performHover(
        on tab: BrowserTab, arguments: [String: Any], preferNative: Bool
    ) async throws -> String {
        let uid = try Self.required(arguments["uid"] as? String, "uid")
        let target = frameTarget(for: uid, in: tab)
        let mode = (arguments["mode"] as? String)?.lowercased() ?? (preferNative ? "native" : "dom")
        if mode == "native", let info = try await targetInfo(uid, in: tab, frame: target.frame),
            info.width > 0, info.height > 0
        {
            let pt = CGPoint(x: info.x + target.offset.x, y: info.y + target.offset.y)
            do {
                try await AgentInput.shared.move(to: pt, in: tab.webView)
                return "Hovered \(info.desc)."
            } catch AgentInput.DispatchError.unavailable {
                // fall back below
            }
        }
        return try await Self.page(tab, "return A.hover(uid);", ["uid": uid], frame: target.frame)
    }

    func performFill(
        on tab: BrowserTab, arguments: [String: Any], preferNative: Bool
    ) async throws -> String {
        let uid = try Self.required(arguments["uid"] as? String, "uid")
        let value = try Self.required(arguments["value"] as? String, "value")
        let target = frameTarget(for: uid, in: tab)
        let mode = (arguments["mode"] as? String)?.lowercased() ?? (preferNative ? "native" : "dom")
        if mode == "native", let info = try await targetInfo(uid, in: tab, frame: target.frame) {
            if info.secret { throw AgentFailure(Self.secretError) }
            if info.isCheckboxOrRadio {
                let want = !["false", "0", "off", "no", "unchecked"].contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                if info.checked != want, info.width > 0, info.height > 0 {
                    let pt = CGPoint(x: info.x + target.offset.x, y: info.y + target.offset.y)
                    do {
                        try await AgentInput.shared.click(at: pt, in: tab.webView)
                        return "\(want ? "Checked" : "Unchecked") \(info.desc)."
                    } catch AgentInput.DispatchError.unavailable {}
                } else {
                    return "\(want ? "Checked" : "Unchecked") \(info.desc)."
                }
            } else if !info.isSelect, info.isField || info.isContentEditable, info.width > 0, info.height > 0 {
                let pt = CGPoint(x: info.x + target.offset.x, y: info.y + target.offset.y)
                do {
                    try await AgentInput.shared.click(at: pt, in: tab.webView)
                    _ = try await Self.page(tab, "return A.focusTarget(uid, true);", ["uid": uid], frame: target.frame)
                    try await AgentInput.shared.selectAllAndClear(in: tab.webView)
                    if !value.isEmpty {
                        try await AgentInput.shared.insertText(value, in: tab.webView)
                    }
                    let actual = try? await Self.page(tab, "return A.readValue(uid);", ["uid": uid], frame: target.frame)
                    if actual == value || (info.isContentEditable && (actual ?? "").contains(value)) {
                        return "Filled \(info.desc)."
                    }
                } catch AgentInput.DispatchError.unavailable {
                    // fall back to DOM fill below
                }
            }
        }
        return try await Self.page(tab, "return A.fill(uid, value);", ["uid": uid, "value": value], frame: target.frame)
    }

    func performTypeText(
        on tab: BrowserTab, arguments: [String: Any], preferNative: Bool
    ) async throws -> String {
        let text = try Self.required(arguments["text"] as? String, "text")
        let mode = (arguments["mode"] as? String)?.lowercased() ?? (preferNative ? "native" : "dom")
        if mode == "native", let info = try await activeElementInfo(in: tab) {
            if info.secret { throw AgentFailure(Self.secretError) }
            guard info.isField || info.isContentEditable else {
                throw AgentFailure("No text field is focused; click or fill one first.")
            }
            do {
                try await AgentInput.shared.insertText(text, in: tab.webView)
                return "Typed \(text.count) characters into \(info.desc)."
            } catch AgentInput.DispatchError.unavailable {}
        }
        return try await Self.page(tab, "return A.typeText(text);", ["text": text])
    }

    func performPressKey(
        on tab: BrowserTab, arguments: [String: Any], preferNative: Bool
    ) async throws -> String {
        let rawKey = try Self.required(arguments["key"] as? String, "key")
        let rawMods = arguments["modifiers"] as? [String] ?? []
        let mode = (arguments["mode"] as? String)?.lowercased() ?? (preferNative ? "native" : "dom")
        if mode == "native", preferNative {
            let parsed = AgentInput.parseChord(rawKey, extraModifiers: rawMods)
            if let info = try await activeElementInfo(in: tab) {
                let isEditing = parsed.key.count == 1 || parsed.key == "Backspace" || parsed.key == "Delete"
                if isEditing && info.secret { throw AgentFailure(Self.secretError) }
                do {
                    try await AgentInput.shared.pressKey(parsed.key, modifiers: parsed.modifiers, in: tab.webView)
                    await tab.settle { Self.waiting(on: tab) != nil }
                    let label = (parsed.modifiers + [parsed.key]).joined(separator: "+")
                    return "Pressed \(label) on \(info.desc)."
                } catch AgentInput.DispatchError.unavailable {}
            }
        }
        let text = try await Self.page(tab, "return A.pressKey(key, modifiers);", ["key": rawKey, "modifiers": rawMods])
        await tab.settle { Self.waiting(on: tab) != nil }
        return text
    }

    func performScroll(
        on tab: BrowserTab, arguments: [String: Any], preferNative: Bool
    ) async throws -> String {
        let uid = arguments["uid"] as? String
        let dy = (arguments["dy"] as? NSNumber)?.doubleValue
        let dx = (arguments["dx"] as? NSNumber)?.doubleValue ?? 0
        let target = frameTarget(for: uid, in: tab)
        if uid != nil && dy == nil && dx == 0 {
            return try await Self.page(tab, "return A.scroll(uid, null);", ["uid": uid ?? NSNull()], frame: target.frame)
        }
        let mode = (arguments["mode"] as? String)?.lowercased() ?? (preferNative ? "native" : "dom")
        if mode == "native", preferNative {
            let before = try? await scrollPosition(uid: uid, in: tab, frame: target.frame)
            let scrollDY = dy ?? ((before?.height ?? 800) * 0.8)
            var pt = CGPoint(x: tab.webView.bounds.width / 2, y: tab.webView.bounds.height / 2)
            if let uid, let info = try? await targetInfo(uid, in: tab, frame: target.frame), info.width > 0 {
                pt = CGPoint(x: info.x + target.offset.x, y: info.y + target.offset.y)
            }
            if (try? await AgentInput.shared.scrollWheel(at: pt, deltaX: dx, deltaY: scrollDY, in: tab.webView)) != nil,
                let before, let after = try? await scrollPosition(uid: uid, in: tab, frame: target.frame),
                after.top != before.top || scrollDY == 0
            {
                return "Scrolled \(after.top - before.top)px; now at \(after.top) of \(after.maxTop)."
            }
        }
        return try await Self.page(
            tab, "return A.scroll(uid, dy);",
            ["uid": uid ?? NSNull(), "dy": dy.map(NSNumber.init) ?? NSNull()],
            frame: target.frame)
    }

    private struct TargetInfo {
        let x, y, left, top, width, height: Double
        let desc: String
        let secret, isField, isContentEditable, isFileInput, isSelect, isCheckboxOrRadio, checked: Bool
        let labelX, labelY: Double
        let hasVisibleLabel: Bool
    }

    private func targetInfo(_ uid: String, in tab: BrowserTab, frame: WKFrameInfo?) async throws -> TargetInfo? {
        let raw = try await Self.page(tab, "return A.targetInfo(uid);", ["uid": uid], frame: frame)
        guard let d = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { return nil }
        return TargetInfo(
            x: (d["x"] as? NSNumber)?.doubleValue ?? 0,
            y: (d["y"] as? NSNumber)?.doubleValue ?? 0,
            left: (d["left"] as? NSNumber)?.doubleValue ?? 0,
            top: (d["top"] as? NSNumber)?.doubleValue ?? 0,
            width: (d["width"] as? NSNumber)?.doubleValue ?? 0,
            height: (d["height"] as? NSNumber)?.doubleValue ?? 0,
            desc: d["desc"] as? String ?? uid,
            secret: d["secret"] as? Bool ?? false,
            isField: d["isField"] as? Bool ?? false,
            isContentEditable: d["isContentEditable"] as? Bool ?? false,
            isFileInput: d["isFileInput"] as? Bool ?? false,
            isSelect: d["isSelect"] as? Bool ?? false,
            isCheckboxOrRadio: d["isCheckboxOrRadio"] as? Bool ?? false,
            checked: d["checked"] as? Bool ?? false,
            labelX: (d["labelX"] as? NSNumber)?.doubleValue ?? 0,
            labelY: (d["labelY"] as? NSNumber)?.doubleValue ?? 0,
            hasVisibleLabel: d["hasVisibleLabel"] as? Bool ?? false)
    }

    private func activeElementInfo(in tab: BrowserTab) async throws -> (desc: String, secret: Bool, isField: Bool, isContentEditable: Bool)? {
        let raw = try await Self.page(tab, "return A.activeInfo();")
        guard let d = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { return nil }
        let tag = (d["tag"] as? String ?? "").lowercased()
        if tag == "iframe" {
            return try await activeIframeElementInfo(in: tab)
        }
        return (
            d["desc"] as? String ?? "page",
            d["secret"] as? Bool ?? false,
            d["isField"] as? Bool ?? false,
            d["isContentEditable"] as? Bool ?? false)
    }

    /// resolves focus inside child iframes; fails closed as secret if the focused iframe element cannot be verified
    private func activeIframeElementInfo(in tab: BrowserTab) async throws -> (desc: String, secret: Bool, isField: Bool, isContentEditable: Bool) {
        var candidates: [WKFrameInfo] = []
        var seen = Set<ObjectIdentifier>()
        for entry in (frameRegistries[tab.id] ?? [:]).values {
            if seen.insert(ObjectIdentifier(entry.frame)).inserted { candidates.append(entry.frame) }
        }
        for frame in (await PageTranslation.allFrames(in: tab.webView) ?? []) where !frame.isMainFrame {
            if seen.insert(ObjectIdentifier(frame)).inserted { candidates.append(frame) }
        }
        for frame in candidates {
            guard let raw = try? await Self.page(
                tab,
                "return JSON.stringify({ hasFocus: document.hasFocus(), info: JSON.parse(A.activeInfo()) });",
                frame: frame),
                let payload = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any],
                payload["hasFocus"] as? Bool == true,
                let info = payload["info"] as? [String: Any]
            else { continue }
            let innerTag = (info["tag"] as? String ?? "").lowercased()
            if innerTag == "iframe" { continue }
            if info["secret"] as? Bool == true {
                throw AgentFailure(Self.secretError)
            }
            return (
                info["desc"] as? String ?? "iframe element",
                false,
                info["isField"] as? Bool ?? false,
                info["isContentEditable"] as? Bool ?? false)
        }
        throw AgentFailure(Self.secretError)
    }

    private func scrollPosition(uid: String?, in tab: BrowserTab, frame: WKFrameInfo?) async throws -> (top: Int, maxTop: Int, height: Double)? {
        let raw = try await Self.page(tab, "return A.scrollPos(uid);", ["uid": uid ?? NSNull()], frame: frame)
        guard let d = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { return nil }
        return (
            (d["top"] as? NSNumber)?.intValue ?? 0,
            (d["maxTop"] as? NSNumber)?.intValue ?? 0,
            (d["height"] as? NSNumber)?.doubleValue ?? 800)
    }

    private static func parseMouseButton(_ raw: String?) -> AgentInput.MouseButton {
        switch raw?.lowercased() {
        case "right": .right
        case "middle": .middle
        default: .left
        }
    }

    // MARK: - Uploads

    func performUploadFiles(on tab: BrowserTab, arguments: [String: Any]) async throws -> [String: Any] {
        let rawPaths = (arguments["paths"] as? [String]) ?? (arguments["path"] as? String).map { [$0] } ?? []
        guard !rawPaths.isEmpty else { throw AgentFailure("upload_files requires non-empty `paths`.") }
        let fm = FileManager.default
        var urls: [URL] = []
        for raw in rawPaths {
            guard let url = AgentPathPolicy.safeReadURL(raw) else {
                throw AgentFailure("Path is not allowed for upload: \(raw)")
            }
            guard fm.fileExists(atPath: url.path), fm.isReadableFile(atPath: url.path) else {
                throw AgentFailure("File not found or not readable: \(raw)")
            }
            urls.append(url)
        }
        var uid = arguments["uid"] as? String
        if uid == nil, let selector = arguments["selector"] as? String {
            uid = try await Self.page(
                tab,
                "return A.locatorQuery([{kind:'css', value: sel}], 'uid', null, '');",
                ["sel": selector])
        }
        guard let targetUID = uid else { throw AgentFailure("upload_files requires `uid` or `selector`.") }
        let target = frameTarget(for: targetUID, in: tab)
        guard let info = try await targetInfo(targetUID, in: tab, frame: target.frame) else {
            throw AgentFailure("Element \(targetUID) could not be resolved.")
        }

        let uploaded = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[URL], Error>) in
            let latch = UploadLatch()
            @MainActor func finish(_ result: Result<[URL], Error>) {
                guard !latch.done else { return }
                latch.done = true
                if tab.agentArmedUpload != nil { tab.agentArmedUpload = nil }
                cont.resume(with: result)
            }
            tab.agentArmedUpload = BrowserTab.AgentArmedUpload(urls: urls) { result in
                switch result {
                case .success(let accepted): finish(.success(accepted))
                case .failure(let err): finish(.failure(err))
                }
            }
            Task { @MainActor in
                if info.width > 0, info.height > 0 {
                    let pt = CGPoint(x: info.x + target.offset.x, y: info.y + target.offset.y)
                    _ = try? await AgentInput.shared.click(at: pt, in: tab.webView)
                } else if info.hasVisibleLabel {
                    let pt = CGPoint(x: info.labelX + target.offset.x, y: info.labelY + target.offset.y)
                    _ = try? await AgentInput.shared.click(at: pt, in: tab.webView)
                }
                try? await Task.sleep(for: .milliseconds(250))
                if !latch.done {
                    _ = try? await Self.page(tab, "return A.triggerFileInput(uid);", ["uid": targetUID], frame: target.frame)
                }
                try? await Task.sleep(for: .seconds(5))
                if !latch.done {
                    finish(.failure(AgentFailure("Timed out waiting for file input \(targetUID) to open the file picker.")))
                }
            }
        }
        return Self.text(Self.json([
            "uploaded": uploaded.map(\.path),
            "count": uploaded.count,
        ]))
    }

    // MARK: - Downloads

    func performDownloadURL(on tab: BrowserTab, arguments: [String: Any]) async throws -> [String: Any] {
        let url = try Self.webURL(arguments["url"])
        let timeoutMs = max(1000, min((arguments["timeout_ms"] as? NSNumber)?.doubleValue ?? 60_000, 120_000))
        let destURL = try Self.downloadDestination(from: arguments["path"] as? String)
        let download = await tab.webView.startDownload(using: URLRequest(url: url))
        let item = try await awaitDownloadItem(download: download, destination: destURL, timeoutMs: timeoutMs)
        return Self.text(Self.json(item.agentSummary))
    }

    func performWaitForDownload(on tab: BrowserTab, arguments: [String: Any]) async throws -> [String: Any] {
        let timeoutMs = max(500, min((arguments["timeout_ms"] as? NSNumber)?.doubleValue ?? 30_000, 120_000))
        let destURL = try Self.downloadDestination(from: arguments["path"] as? String)
        let item = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<DownloadItem, Error>) in
            let latch = UploadLatch()
            @MainActor func finish(_ result: Result<DownloadItem, Error>) {
                guard !latch.done else { return }
                latch.done = true
                DownloadManager.shared.cancelAgentWaiter(for: tab.id)
                cont.resume(with: result)
            }
            DownloadManager.shared.armAgentWaiter(for: tab.id, destination: destURL) { item in
                if item.state != .downloading {
                    finish(.success(item))
                } else {
                    item.onSettled = { settled in finish(.success(settled)) }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int(timeoutMs)))
                finish(.failure(AgentFailure("Timed out after \(Int(timeoutMs))ms waiting for a download.")))
            }
        }
        return Self.text(Self.json(item.agentSummary))
    }

    func performListDownloads(tab: BrowserTab?) -> [String: Any] {
        let items = DownloadManager.shared.items.filter { item in
            guard !item.isPrivate else { return false }
            if let tab { return item.isFrom(tab.webView) }
            return true
        }
        return Self.text(Self.json(items.prefix(50).map(\.agentSummary)))
    }

    private func awaitDownloadItem(download: WKDownload, destination: URL, timeoutMs: Double) async throws -> DownloadItem {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<DownloadItem, Error>) in
            let latch = UploadLatch()
            @MainActor func finish(_ result: Result<DownloadItem, Error>) {
                guard !latch.done else { return }
                latch.done = true
                cont.resume(with: result)
            }
            let item = DownloadManager.shared.register(download, destination: destination) { settled in
                finish(.success(settled))
            }
            if item.state != .downloading {
                Task { @MainActor in finish(.success(item)) }
                return
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int(timeoutMs)))
                finish(.failure(AgentFailure("Timed out after \(Int(timeoutMs))ms waiting for download to finish.")))
            }
        }
    }

    private static func downloadDestination(from rawPath: String?) throws -> URL {
        guard let rawPath, !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return DownloadManager.agentDownloadsFolder
        }
        guard let url = AgentPathPolicy.safeWriteURL(rawPath, extraRoots: [DownloadManager.agentDownloadsFolder]) else {
            throw AgentFailure("Writes are limited to /tmp, temporary directory, or ~/Downloads: \(rawPath)")
        }
        return url
    }

    // MARK: - Screenshots, Annotated Screenshots & PDF

    func performScreenshot(
        on tab: BrowserTab, arguments: [String: Any], allowDiskWrite: Bool
    ) async throws -> [String: Any] {
        let fullPage = arguments["fullPage"] as? Bool ?? false
        let format = ((arguments["format"] as? String) ?? "png").lowercased() == "jpeg" ? "jpeg" : "png"
        let quality = max(0.1, min((arguments["quality"] as? NSNumber)?.doubleValue ?? 0.85, 1.0))
        let maxWidth = max(100, min((arguments["maxWidth"] as? NSNumber)?.intValue ?? 1600, 4096))
        let uid = arguments["uid"] as? String
        let selector = arguments["selector"] as? String
        let outPath = allowDiskWrite ? (arguments["path"] as? String) : nil

        let nsImage: NSImage
        if let uid {
            let target = frameTarget(for: uid, in: tab)
            guard let info = try await targetInfo(uid, in: tab, frame: target.frame),
                info.width > 0, info.height > 0
            else { throw AgentFailure("Element \(uid) is not visible for screenshot.") }
            let config = WKSnapshotConfiguration()
            config.rect = CGRect(
                x: max(0, info.left + target.offset.x),
                y: max(0, info.top + target.offset.y),
                width: info.width, height: info.height)
            config.afterScreenUpdates = true
            nsImage = try await tab.webView.takeSnapshot(configuration: config)
        } else if let selector {
            let resolvedUID = try await Self.page(
                tab, "return A.locatorQuery([{kind:'css', value: sel}], 'uid', null, '');", ["sel": selector])
            guard let info = try await targetInfo(resolvedUID, in: tab, frame: nil),
                info.width > 0, info.height > 0
            else { throw AgentFailure("Selector \(selector) is not visible for screenshot.") }
            let config = WKSnapshotConfiguration()
            config.rect = CGRect(x: max(0, info.left), y: max(0, info.top), width: info.width, height: info.height)
            config.afterScreenUpdates = true
            nsImage = try await tab.webView.takeSnapshot(configuration: config)
        } else if fullPage {
            guard let img = await tab.fullPageSnapshot(maxWidth: Double(maxWidth)) else {
                throw AgentFailure("The full page couldn't be captured.")
            }
            nsImage = img
        } else {
            nsImage = try await tab.webView.takeSnapshot(configuration: nil)
        }

        guard let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let encoded = await Self.encodeImage(cgImage, format: format, quality: quality, maxWidth: maxWidth)
        else { throw AgentFailure("The tab couldn't be captured.") }

        let mimeType = format == "jpeg" ? "image/jpeg" : "image/png"
        if let outPath, !outPath.isEmpty {
            guard let url = AgentPathPolicy.safeWriteURL(outPath) else {
                throw AgentFailure("Screenshot writes are limited to /tmp, temporary directory, or ~/Downloads: \(outPath)")
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoded.data.write(to: url, options: .atomic)
            return Self.text(Self.json([
                "path": url.path,
                "bytes": encoded.data.count,
                "width": encoded.width,
                "height": encoded.height,
                "format": format,
                "mimeType": mimeType,
            ]))
        }
        return ["content": [["type": "image", "data": encoded.data.base64EncodedString(), "mimeType": mimeType]]]
    }

    func performAnnotatedScreenshot(on tab: BrowserTab, arguments: [String: Any]) async throws -> [String: Any] {
        _ = try? await Self.page(tab, "return A.showAnnotations('');")
        let childEntries = Array((frameRegistries[tab.id] ?? [:]).values)
        for entry in childEntries {
            _ = try? await Self.page(tab, "return A.showAnnotations(p);", ["p": entry.prefix], frame: entry.frame)
        }
        do {
            let result = try await performScreenshot(on: tab, arguments: arguments, allowDiskWrite: true)
            await clearAllAnnotations(on: tab, children: childEntries)
            return result
        } catch {
            await clearAllAnnotations(on: tab, children: childEntries)
            throw error
        }
    }

    private func clearAllAnnotations(on tab: BrowserTab, children: [AgentFrameEntry]) async {
        _ = try? await Self.page(tab, "return A.clearAnnotations();")
        for entry in children {
            _ = try? await Self.page(tab, "return A.clearAnnotations();", frame: entry.frame)
        }
    }

    func performPDF(on tab: BrowserTab, arguments: [String: Any]) async throws -> [String: Any] {
        let config = WKPDFConfiguration()
        config.allowTransparentBackground = arguments["transparent"] as? Bool ?? false
        let data = try await tab.webView.pdf(configuration: config)
        if let rawPath = arguments["path"] as? String, !rawPath.isEmpty {
            guard let url = AgentPathPolicy.safeWriteURL(rawPath) else {
                throw AgentFailure("PDF writes are limited to /tmp, temporary directory, or ~/Downloads: \(rawPath)")
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return Self.text(Self.json(["path": url.path, "bytes": data.count]))
        }
        return Self.text(Self.json([
            "bytes": data.count,
            "mimeType": "application/pdf",
            "data": data.base64EncodedString(),
        ]))
    }

    @concurrent nonisolated static func encodeImage(
        _ source: CGImage, format: String, quality: Double, maxWidth: Int
    ) async -> (data: Data, width: Int, height: Int)? {
        var image = source
        if image.width > maxWidth,
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: maxWidth, height: max(1, image.height * maxWidth / image.width),
                bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
            image = context.makeImage() ?? image
        }
        let data = NSMutableData()
        let typeID = (format == "jpeg" ? UTType.jpeg.identifier : UTType.png.identifier) as CFString
        guard let destination = CGImageDestinationCreateWithData(data, typeID, 1, nil) else { return nil }
        let props: CFDictionary? = format == "jpeg"
            ? [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary : nil
        CGImageDestinationAddImage(destination, image, props)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (data as Data, image.width, image.height)
    }

    // MARK: - Dialogs

    func performHandleDialog(on tab: BrowserTab, arguments: [String: Any]) throws -> [String: Any] {
        let action = (arguments["action"] as? String)?.lowercased()
        let promptText = arguments["promptText"] as? String ?? ""
        let persist = arguments["persist"] as? Bool ?? false

        func dialogStatus() -> [String: Any] {
            var pendingObj: Any = NSNull()
            if let d = tab.pendingDialog {
                let kindName = switch d.kind {
                case .alert: "alert"
                case .confirm: "confirm"
                case .prompt: "prompt"
                case .leaveConfirm: "beforeunload"
                case .openExternal: "openExternal"
                case .httpAuth: "httpAuth"
                }
                pendingObj = ["kind": kindName, "message": d.message, "host": d.host]
            }
            let recent = tab.recentAgentDialogs.suffix(20).map { rec -> [String: Any] in
                var entry: [String: Any] = [
                    "kind": rec.kind, "message": rec.message, "host": rec.host,
                    "handled": rec.handled, "timestamp": Int(rec.timestamp.timeIntervalSince1970 * 1000),
                ]
                if let accepted = rec.accepted { entry["accepted"] = accepted }
                return entry
            }
            var policyObj: Any = NSNull()
            if let p = tab.agentDialogPolicy {
                policyObj = ["accept": p.accept, "promptText": p.promptText, "once": p.once]
            }
            return ["pending": pendingObj, "policy": policyObj, "recent": recent]
        }

        if action == "status" {
            return Self.text(Self.json(dialogStatus()))
        }
        if action == "clear" {
            tab.agentDialogPolicy = nil
            return Self.text(Self.json(dialogStatus()))
        }

        let accept: Bool
        if let explicit = arguments["accept"] as? Bool {
            accept = explicit
        } else if action == "dismiss" || action == "cancel" {
            accept = false
        } else {
            accept = true
        }

        var answeredNow = false
        if let pending = tab.pendingDialog {
            switch pending.kind {
            case .alert, .confirm, .prompt, .leaveConfirm:
                tab.answerDialog(accept, text: promptText)
                answeredNow = true
            case .openExternal, .httpAuth:
                throw AgentFailure("Only the user can answer sign-in or external-app prompts.")
            }
        }
        if persist || !answeredNow {
            tab.agentDialogPolicy = BrowserTab.AgentDialogPolicy(accept: accept, promptText: promptText, once: !persist)
        }
        var out = dialogStatus()
        out["answered"] = answeredNow
        return Self.text(Self.json(out))
    }

    // MARK: - Cookies

    func cookiesForURL(_ url: URL?, in store: WKHTTPCookieStore) async -> [HTTPCookie] {
        guard let url else { return await store.allCookies() }
        if #available(macOS 27.0, *) {
            return await store.cookies(for: url)
        }
        let all = await store.allCookies()
        let host = (url.host() ?? "").lowercased()
        let path = url.path.isEmpty ? "/" : url.path
        let isHTTPS = url.scheme?.lowercased() == "https"
        return all.filter { cookie in
            if cookie.isSecure && !isHTTPS { return false }
            let domain = cookie.domain.lowercased()
            let domainMatches = domain.hasPrefix(".")
                ? (host == String(domain.dropFirst()) || host.hasSuffix(domain))
                : (host == domain || host.hasSuffix("." + domain))
            guard domainMatches else { return false }
            return path == cookie.path || path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/")
        }
    }

    func performGetCookies(on tab: BrowserTab, arguments: [String: Any]) async throws -> [String: Any] {
        guard !tab.isPrivate else { throw AgentFailure("Incognito cookies are never accessible to agents.") }
        let store = tab.dataStore.httpCookieStore
        let allFlag = arguments["all"] as? Bool ?? false
        let targetURL: URL?
        if allFlag {
            targetURL = nil
        } else if let raw = arguments["url"] as? String {
            targetURL = try Self.webURL(raw)
        } else {
            targetURL = tab.url ?? tab.lastAttemptedURL
        }
        let cookies = await cookiesForURL(targetURL, in: store)
        let rows: [[String: Any]] = cookies.map { c in
            var row: [String: Any] = [
                "name": c.name,
                "value": c.value,
                "domain": c.domain,
                "path": c.path,
                "secure": c.isSecure,
                "httpOnly": c.isHTTPOnly,
                "session": c.isSessionOnly,
            ]
            if let exp = c.expiresDate { row["expires"] = exp.timeIntervalSince1970 }
            if let sameSite = c.sameSitePolicy?.rawValue { row["sameSite"] = sameSite }
            return row
        }
        return Self.text(Self.json(rows))
    }

    func performSetCookies(on tab: BrowserTab, arguments: [String: Any]) async throws -> [String: Any] {
        guard !tab.isPrivate else { throw AgentFailure("Incognito cookies are never accessible to agents.") }
        guard let rawList = arguments["cookies"] as? [[String: Any]], !rawList.isEmpty else {
            throw AgentFailure("set_cookies requires a non-empty `cookies` array.")
        }
        var built: [HTTPCookie] = []
        let fallbackURL = tab.url ?? tab.lastAttemptedURL
        for item in rawList {
            guard let name = item["name"] as? String, !name.isEmpty,
                let value = item["value"] as? String
            else { throw AgentFailure("Each cookie requires `name` and `value`.") }
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .path: item["path"] as? String ?? "/",
            ]
            if let rawURL = item["url"] as? String, let parsed = URL(string: rawURL) {
                props[.originURL] = parsed
                if let host = parsed.host() { props[.domain] = item["domain"] as? String ?? host }
            } else if let domain = item["domain"] as? String, !domain.isEmpty {
                props[.domain] = domain
            } else if let host = fallbackURL?.host() {
                props[.domain] = host
            } else {
                throw AgentFailure("Cookie `\(name)` requires `domain` or `url`.")
            }
            if item["secure"] as? Bool == true { props[.secure] = "TRUE" }
            if item["httpOnly"] as? Bool == true { props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let expires = (item["expires"] as? NSNumber)?.doubleValue {
                props[.expires] = Date(timeIntervalSince1970: expires)
            }
            if let sameSite = (item["sameSite"] as? String)?.lowercased() {
                switch sameSite {
                case "strict": props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict
                case "lax": props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax
                default: break
                }
            }
            guard let cookie = HTTPCookie(properties: props) else {
                throw AgentFailure("Invalid cookie specification for `\(name)`.")
            }
            built.append(cookie)
        }
        await tab.dataStore.httpCookieStore.setCookies(built)
        return Self.text(Self.json(["count": built.count]))
    }

    func performDeleteCookies(on tab: BrowserTab, arguments: [String: Any]) async throws -> [String: Any] {
        guard !tab.isPrivate else { throw AgentFailure("Incognito cookies are never accessible to agents.") }
        let store = tab.dataStore.httpCookieStore
        let nameFilter = arguments["name"] as? String
        let domainFilter = (arguments["domain"] as? String)?.lowercased()
        let pathFilter = arguments["path"] as? String
        let targetURL = (arguments["url"] as? String).flatMap(URL.init(string:))
        let candidates = await cookiesForURL(targetURL, in: store)
        let matching = candidates.filter { c in
            if let nameFilter, c.name != nameFilter { return false }
            if let domainFilter, !c.domain.lowercased().contains(domainFilter) { return false }
            if let pathFilter, c.path != pathFilter { return false }
            return true
        }
        for cookie in matching {
            await store.deleteCookie(cookie)
        }
        return Self.text(Self.json(["deleted": matching.count]))
    }

    // MARK: - Local Page Text Search

    func performSearchPageText(arguments: [String: Any], task: AgentTask?) async throws -> [String: Any] {
        let query = try Self.required(arguments["query"] as? String, "query")
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentFailure("search_page_text requires a non-empty query.")
        }
        let limit = max(1, min((arguments["limit"] as? NSNumber)?.intValue ?? 10, 50))
        let allowedSpaces = try task != nil || arguments["space"] == nil ? spaces(for: task) : [space(arguments)]
        var seenProfiles = Set<Profile.ID>()
        var hits: [PageTextHit] = []
        for sp in allowedSpaces where seenProfiles.insert(sp.profileID).inserted {
            let profile = BrowserCore.shared.profile(of: sp)
            let found = await profile.pageIndex.search(query, limit: limit)
            hits.append(contentsOf: found)
        }
        let sorted = hits.sorted { $0.visited > $1.visited }.prefix(limit)
        let rows: [[String: Any]] = sorted.map { hit in
            [
                "url": hit.url.absoluteString,
                "title": hit.title,
                "visited": ISO8601DateFormatter().string(from: hit.visited),
                "snippet": hit.snippet,
            ]
        }
        return Self.text(Self.json(rows))
    }

    // MARK: - Console & Network Observers

    private func ensurePageObserver(on tab: BrowserTab) async {
        _ = try? await tab.webView.callAsyncJavaScript(
            AgentPage.observerInstallScript, arguments: [:], in: nil, contentWorld: .page)
    }

    func performConsoleMessages(on tab: BrowserTab, arguments: [String: Any]) async throws -> [String: Any] {
        await ensurePageObserver(on: tab)
        let clear = arguments["clear"] as? Bool ?? false
        let levelFilter = (arguments["level"] as? String)?.lowercased()
        let limit = max(1, min((arguments["limit"] as? NSNumber)?.intValue ?? 100, 200))
        let script = """
            const list = (window.__artemisAgentObs?.console ?? []).slice();
            if (clear && window.__artemisAgentObs) window.__artemisAgentObs.console = [];
            return JSON.stringify(list);
            """
        let raw = try await Self.page(tab, script, ["clear": clear], world: .page)
        var items = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [[String: Any]] ?? []
        if let levelFilter, !levelFilter.isEmpty {
            items = items.filter { ($0["level"] as? String)?.lowercased() == levelFilter }
        }
        return Self.text(Self.json(Array(items.suffix(limit))))
    }

    func performNetworkRequests(on tab: BrowserTab, arguments: [String: Any]) async throws -> [String: Any] {
        await ensurePageObserver(on: tab)
        let clear = arguments["clear"] as? Bool ?? false
        let urlFilter = (arguments["urlFilter"] as? String)?.lowercased()
        let statusFilter = (arguments["status"] as? NSNumber)?.intValue
        let limit = max(1, min((arguments["limit"] as? NSNumber)?.intValue ?? 100, 200))
        let script = """
            const list = (window.__artemisAgentObs?.network ?? []).slice();
            if (clear && window.__artemisAgentObs) window.__artemisAgentObs.network = [];
            return JSON.stringify(list);
            """
        let raw = (try? await Self.page(tab, script, ["clear": clear], world: .page)) ?? "[]"
        let pageEntries = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [[String: Any]] ?? []
        var merged = tab.agentNetworkLog + pageEntries
        if clear { tab.clearAgentNetworkLog() }
        merged.sort { (($0["timestamp"] as? NSNumber)?.int64Value ?? 0) < (($1["timestamp"] as? NSNumber)?.int64Value ?? 0) }
        if let urlFilter, !urlFilter.isEmpty {
            merged = merged.filter { ($0["url"] as? String ?? "").lowercased().contains(urlFilter) }
        }
        if let statusFilter {
            merged = merged.filter { ($0["status"] as? NSNumber)?.intValue == statusFilter }
        }
        return Self.text(Self.json(Array(merged.suffix(limit))))
    }

    // MARK: - Event-Driven Wait

    func performWaitFor(on tab: BrowserTab, arguments: [String: Any]) async throws -> String {
        let text = arguments["text"] as? String
        let selector = arguments["selector"] as? String
        let loadState = (arguments["loadState"] as? String)?.lowercased()
        let milliseconds = max(0, min((arguments["timeout_ms"] as? NSNumber)?.doubleValue ?? 10_000, 60_000))
        let deadline = Date(timeIntervalSinceNow: milliseconds / 1000.0)
        var asked = false

        while Date() < deadline {
            if Self.waiting(on: tab) != nil {
                asked = true
                try await Task.sleep(for: .milliseconds(200))
                continue
            }
            if tab.webView.isLoading {
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            let remainingMs = max(100, deadline.timeIntervalSinceNow * 1000.0)
            if text != nil || selector != nil {
                let sliceMs = min(remainingMs, 1500)
                let matched = (try? await Self.page(
                    tab, "return await A.waitForCondition(text, sel, ms);",
                    ["text": text ?? NSNull(), "sel": selector ?? NSNull(), "ms": sliceMs])) == "true"
                if matched {
                    let found = text.map { "Found “\($0)”." }
                        ?? selector.map { "Found selector “\($0)”." }
                        ?? "The page has finished loading."
                    return asked ? "The user has answered Artemis's prompt. " + found : found
                }
            } else {
                let stateCheck: String = loadState == "domcontentloaded"
                    ? "return String(document.readyState === 'interactive' || document.readyState === 'complete');"
                    : "return String(document.readyState === 'complete');"
                if (try? await Self.page(tab, stateCheck)) == "true" {
                    let found = "The page has finished loading."
                    return asked ? "The user has answered Artemis's prompt. " + found : found
                }
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        if let wait = Self.waiting(on: tab) {
            throw AgentFailure("Still waiting after \(Int(milliseconds))ms. " + wait.message, waitsOnUser: true)
        }
        let target = text.map { "“\($0)”" } ?? selector.map { "selector “\($0)”" } ?? "the page to load"
        throw AgentFailure("Timed out after \(Int(milliseconds))ms waiting for \(target).")
    }

    // MARK: - Persistent In-Process REPL

    func performRepl(arguments: [String: Any], for session: AgentSession) async throws -> [String: Any] {
        let title = try Self.required(arguments["title"] as? String, "title")
        let code = try Self.required(arguments["code"] as? String, "code")
        let timeoutSeconds = max(5, min((arguments["timeout_ms"] as? NSNumber)?.doubleValue ?? 120_000, 300_000) / 1000.0)
        let repl = replSession(for: session)
        let output = await repl.execute(title: title, code: code, for: session, timeoutSeconds: timeoutSeconds)
        var content: [[String: Any]] = []
        if !output.text.isEmpty || output.images.isEmpty {
            content.append(["type": "text", "text": output.text])
        }
        for img in output.images {
            content.append(["type": "image", "data": img.data, "mimeType": img.mimeType])
        }
        var result: [String: Any] = ["content": content]
        if output.isError { result["isError"] = true }
        return result
    }

    private func replSession(for session: AgentSession) -> AgentReplSession {
        if let key = session.replSessionKey, !key.isEmpty {
            if let existing = namedReplSessions[key] { return existing }
            let created = makeReplSession(id: key)
            namedReplSessions[key] = created
            return created
        }
        if let existing = session.replSession { return existing }
        let created = makeReplSession(id: session.id.uuidString)
        session.replSession = created
        return created
    }

    private func makeReplSession(id: String) -> AgentReplSession {
        AgentReplSession(
            id: id,
            bridge: { [weak self] op, argsJSON in
                try await self?.performReplOpJSON(op, argsJSON: argsJSON, replID: id) ?? "null"
            },
            cookieFetcher: { [weak self] url, tabID in
                await self?.replCookieHeaders(for: url, tabID: tabID, replID: id) ?? [:]
            }
        )
    }

    private func activeSession(forReplID replID: String) -> AgentSession? {
        if let named = namedReplSessions[replID]?.activeSession, !named.isClosed { return named }
        return sessions.first { $0.replSession?.id == replID && $0.replSession?.activeSession === $0 && !$0.isClosed }
    }

    private func performReplOpJSON(_ op: String, argsJSON: String, replID: String) async throws -> String {
        guard isEnabled, let session = activeSession(forReplID: replID) else {
            throw AgentFailure("Agent session is closed.")
        }
        let args = (try? JSONSerialization.jsonObject(with: Data(argsJSON.utf8))) as? [String: Any] ?? [:]
        let result = try await performReplOp(op, args, for: session)
        let obj: Any = JSONSerialization.isValidJSONObject(result) ? result : ["value": result]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed]) else {
            return "null"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func replCookieHeaders(for url: URL, tabID: String?, replID: String) async -> [String: String] {
        guard isEnabled, let session = activeSession(forReplID: replID) else { return [:] }
        let store: WKHTTPCookieStore?
        if let tabID, let (tab, _) = try? resolveTab(["tab": tabID], for: session), !tab.isPrivate {
            store = tab.dataStore.httpCookieStore
        } else if let firstSpace = reachableSpaces.first {
            store = ProfileStore.dataStore(for: firstSpace.profileID).httpCookieStore
        } else {
            return [:]
        }
        guard let store else { return [:] }
        let cookies = await cookiesForURL(url, in: store)
        return HTTPCookie.requestHeaderFields(with: cookies)
    }

    private func performReplOp(_ op: String, _ arguments: [String: Any], for session: AgentSession) async throws -> Any {
        guard let manager = BrowserWindows.shared.browserScope else {
            throw AgentFailure("Artemis has no browser window open.")
        }
        switch op {
        case "list_spaces":
            return reachableSpaces.map { ["id": $0.id.uuidString, "name": $0.name, "tabCount": $0.tabs.count] }
        case "list_tabs":
            let listed = try arguments["space"] == nil ? spaces(for: nil) : [space(arguments)]
            let tabs = listed.flatMap { sp in sp.tabs.map { (tab: $0, space: sp) } }
            return tabs.map { info($0.tab, in: $0.space, manager: manager) }
        case "open_tab":
            let targetSpace = try resolveDefaultSpace(arguments, manager: manager)
            let url = try Self.webURL(arguments["url"])
            guard !SpaceLock.shared.isLocked(targetSpace) else { throw AgentFailure("That space is locked.") }
            let show = arguments["show"] as? Bool ?? false
            if show { manager.selectSpace(targetSpace) }
            let tab = manager.newTab(url: url, select: show, in: targetSpace)
            touch(tab, by: session)
            await tab.settle { Self.waiting(on: tab) != nil }
            return info(tab, in: targetSpace, manager: manager)
        case "tab_info":
            let (tab, sp) = try resolveTab(arguments, for: session)
            touch(tab, by: session)
            return info(tab, in: sp, manager: manager)
        case "page_content":
            let (tab, _) = try resolveTab(arguments, for: session)
            touch(tab, by: session)
            await tab.wake()
            let html = try await Self.page(tab, "return document.documentElement?.outerHTML ?? '';")
            return ["html": html]
        case "snapshot_pair":
            let (tab, _) = try resolveTab(arguments, for: session)
            touch(tab, by: session)
            await tab.wake()
            let snap = try await takeSnapshot(on: tab, arguments: arguments, returnPair: true)
            return ["tree": snap.tree, "diff": snap.diff]
        case "set_viewport":
            let (tab, _) = try resolveTab(arguments, for: session)
            let w = (arguments["width"] as? NSNumber)?.doubleValue ?? 1280
            let h = (arguments["height"] as? NSNumber)?.doubleValue ?? 800
            AgentInput.shared.setViewportSize(CGSize(width: w, height: h), on: tab.webView)
            return ["width": w, "height": h]
        case "locator":
            let (tab, _) = try resolveTab(arguments, for: session)
            touch(tab, by: session)
            await tab.wake()
            let steps = arguments["steps"] as? [[String: Any]] ?? []
            let subOp = try Self.required(arguments["op"] as? String, "op")
            let arg = arguments["arg"] ?? NSNull()
            // check if a ref step targets a child frame
            var targetFrame: WKFrameInfo?
            var framePrefix = ""
            if let firstStep = steps.first,
                let val = firstStep["value"] as? String
            {
                let clean = val.hasPrefix("ref=") ? String(val.dropFirst(4)) : val
                if let match = clean.firstMatch(of: /^(f\d+)e\d+$/) {
                    framePrefix = String(match.1)
                    targetFrame = frameRegistries[tab.id]?[framePrefix]?.frame
                }
            }
            let raw = try await Self.page(
                tab, "return A.locatorQuery(steps, op, arg, prefix);",
                ["steps": steps, "op": subOp, "arg": arg, "prefix": framePrefix],
                frame: targetFrame)
            if raw == "__ARTEMIS_NULL__" { return ["value": NSNull()] }
            if subOp == "count" { return ["value": Int(raw) ?? 0] }
            if subOp == "isVisible" { return ["value": raw == "true"] }
            if subOp == "boundingBox", let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) {
                return ["value": obj]
            }
            return ["value": raw]
        case "keyboard_action":
            let (tab, _) = try resolveTab(arguments, for: session)
            touch(tab, by: session)
            let action = arguments["action"] as? String ?? "press"
            let rawKey = try Self.required(arguments["key"] as? String, "key")
            let parsed = AgentInput.parseChord(rawKey)
            if let info = try await activeElementInfo(in: tab), info.secret {
                throw AgentFailure(Self.secretError)
            }
            if action == "down" {
                try await AgentInput.shared.keyDown(parsed.key, modifiers: parsed.modifiers, in: tab.webView)
            } else if action == "up" {
                try await AgentInput.shared.keyUp(parsed.key, modifiers: parsed.modifiers, in: tab.webView)
            } else {
                try await AgentInput.shared.pressKey(parsed.key, modifiers: parsed.modifiers, in: tab.webView)
            }
            return ["ok": true]
        case "mouse_action":
            let (tab, _) = try resolveTab(arguments, for: session)
            touch(tab, by: session)
            let action = arguments["action"] as? String ?? "move"
            let x = (arguments["x"] as? NSNumber)?.doubleValue ?? 0
            let y = (arguments["y"] as? NSNumber)?.doubleValue ?? 0
            let button = Self.parseMouseButton(arguments["button"] as? String)
            let count = max(1, (arguments["clickCount"] as? NSNumber)?.intValue ?? 1)
            switch action {
            case "move": try await AgentInput.shared.move(to: CGPoint(x: x, y: y), in: tab.webView)
            case "click": try await AgentInput.shared.click(at: CGPoint(x: x, y: y), in: tab.webView, button: button, clickCount: count)
            case "down": try await AgentInput.shared.mouseDown(at: CGPoint(x: x, y: y), in: tab.webView, button: button, clickCount: count)
            case "up": try await AgentInput.shared.mouseUp(at: CGPoint(x: x, y: y), in: tab.webView, button: button, clickCount: count)
            case "wheel":
                let dx = (arguments["dx"] as? NSNumber)?.doubleValue ?? 0
                let dy = (arguments["dy"] as? NSNumber)?.doubleValue ?? 0
                try await AgentInput.shared.scrollWheel(
                    at: CGPoint(x: tab.webView.bounds.width / 2, y: tab.webView.bounds.height / 2),
                    deltaX: dx, deltaY: dy, in: tab.webView)
            default: throw AgentFailure("Unknown mouse action: \(action)")
            }
            return ["ok": true]
        default:
            // delegate directly through the standard MCP tool pipeline
            let mcpResult = try await perform(op, arguments, for: session, 0)
            if mcpResult["isError"] as? Bool == true {
                let msg = ((mcpResult["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "Tool \(op) failed."
                throw AgentFailure(msg)
            }
            let content = mcpResult["content"] as? [[String: Any]] ?? []
            if let image = content.first(where: { $0["type"] as? String == "image" }) {
                return [
                    "data": image["data"] as? String ?? "",
                    "mimeType": image["mimeType"] as? String ?? "image/png",
                ]
            }
            let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
            if let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
                return parsed
            }
            return ["text": text]
        }
    }

    func resolveDefaultSpace(_ arguments: [String: Any], manager: TabManager) throws -> Space {
        if arguments["space"] != nil { return try space(arguments) }
        let reachable = reachableSpaces
        guard !reachable.isEmpty else {
            throw AgentFailure("No spaces are shared with agents. The user can choose some in Artemis › Settings › Intelligence.")
        }
        if let active = reachable.first(where: { $0.id == manager.currentSpace.id }) { return active }
        return reachable[0]
    }
}

private final class UploadLatch {
    var done = false
}
