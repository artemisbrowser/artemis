// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import WebKit

/// Capture to Easel…: the page, the part picked, which easel and whether it stays live
@Observable
final class EaselCaptureDraft {
    let tab: BrowserTab
    let space: Space
    /// newest edit first, none from a locked space
    let easels: [EaselInfo]
    var pick: ZapPick?
    var isPicking = false
    var live = false
    /// seconds between refreshes; 0 refreshes only on ⌘R
    var every: TimeInterval = 3600
    /// nil makes a new easel
    var easel: String?

    init(tab: BrowserTab, space: Space) {
        self.tab = tab
        self.space = space
        let locked = EaselPages.locked()
        easels = (Addons.easels?.easels(in: EaselPages.folder(of: BrowserCore.shared.profile(of: space))) ?? [])
            .filter { !locked.contains($0.id) }
        easel = easels.first?.id
    }
}

extension TabManager {
    /// whether Capture to Easel… may run on `tab`: never incognito, a locked space or a non-web page
    func canCaptureToEasel(_ tab: BrowserTab?) -> Bool {
        Addons.ID.offered.contains(.easels) && watchableSpace(for: tab) != nil
    }

    /// the picker first, then the panel; offers the add-on when it isn't added
    func captureToEasel() {
        guard kind == .main, Addons.ID.offered.contains(.easels) else { return }
        guard Addons.shared.installed.contains(.easels) else { return card = .addon(.easels) }
        guard easelCaptureDraft == nil, watchDraft == nil, let tab = unlockedContentTab, let space = watchableSpace(for: tab) else { return }
        easelCaptureDraft = EaselCaptureDraft(tab: tab, space: space)
        pickEaselPart()
    }

    /// the Zap picker, once, in the draft's page; Esc with nothing picked ends the capture
    func pickEaselPart() {
        guard let draft = easelCaptureDraft, !draft.isPicking else { return }
        if let pick = draft.pick { BoostZap.peek(pick.selector, on: false, in: draft.tab) }
        draft.isPicking = true
        draft.tab.webHost?.focusHostedWebView()
        Task {
            let picked =
                try? await draft.tab.webView.callAsyncJavaScript(
                    BoostZap.source, arguments: ["keep": true], in: nil, contentWorld: PageWatcher.world)
                as? [String: Any]
            guard easelCaptureDraft === draft else { return }
            if let selector = picked?["selector"] as? String {
                draft.pick = ZapPick(selector: selector, name: picked?["name"] as? String ?? Boost.zapName(selector))
            }
            draft.isPicking = false
            guard let pick = draft.pick else { return endEaselCapture() }
            BoostZap.peek(pick.selector, on: true, in: draft.tab)
        }
    }

    func endEaselCapture() {
        guard let draft = easelCaptureDraft else { return }
        easelCaptureDraft = nil
        if draft.isPicking {
            draft.tab.webView.evaluateJavaScript("window.zapStop?.()", in: nil, in: PageWatcher.world)
        }
        if let pick = draft.pick { BoostZap.peek(pick.selector, on: false, in: draft.tab) }
    }

    /// pictures the picked part into the chosen easel; the page stays in front
    func addToEasel() async {
        guard let draft = easelCaptureDraft, let pick = draft.pick, let url = draft.tab.url, Addons.easels != nil,
            watchableSpace(for: draft.tab) === draft.space, !EaselPages.locked().contains(draft.easel ?? "")
        else { return endEaselCapture() }
        endEaselCapture()
        let tab = draft.tab
        let read =
            try? await tab.webView.callAsyncJavaScript(
                """
                let el = null
                try { el = document.querySelector(selector) } catch {}
                if (!el) return null
                const r = el.getBoundingClientRect()
                return [r.left, r.top, r.width, r.height, scrollX, scrollY, innerWidth]
                """, arguments: ["selector": pick.selector], in: nil, contentWorld: BrowserTab.captureWorld) as? [Double]
        guard let n = read, n.count == 7, n[2] >= 1, n[3] >= 1, let geometry = await tab.pageGeometry() else { return Self.say(Self.notAdded) }
        let client = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        let image = await tab.capture(.rect(geometry.viewRect(css: client)))
        var png: Data?
        if let image { png = await BrowserTab.png(image, side: EaselPages.maxSide, pixels: EaselPages.maxPixels) }
        guard watchableSpace(for: tab) === draft.space else { return }
        guard let png else { return Self.say(Self.notAdded) }
        let live = EaselLiveSource(
            selector: pick.selector, crop: CGRect(origin: .zero, size: client.size), width: n[6],
            fallback: client.offsetBy(dx: n[4], dy: n[5]))
        let problem = Self.keep(
            png, from: url, title: LiveRow.plain(tab.displayTitle), live: draft.live ? live : nil, every: draft.every, on: draft.easel, of: draft.space,
            in: EaselPages.folder(of: BrowserCore.shared.profile(of: draft.space)))
        if let problem { Self.say(problem) }
    }

    static let notAdded = "The capture couldn't be added to the easel."

    /// adds a capture to `easel`, or to a new one of `space`'s that goes again if it can't; what to say when it wasn't added
    static func keep(
        _ png: Data, from url: URL, title: String, live: EaselLiveSource?, every: TimeInterval, on easel: String?, of space: Space, in folder: URL
    ) -> String? {
        guard let service = Addons.easels, let id = easel ?? service.create(in: folder)?.id else { return notAdded }
        if service.addCapture(png, from: url, title: title, live: live, every: every, to: id, in: folder) {
            if easel == nil { EaselPages.place(id, in: space.id) }
            return nil
        }
        guard easel != nil else {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(id, isDirectory: true))
            service.delete(id, in: folder)
            return notAdded
        }
        service.flushAll()
        let file = (try? Data(contentsOf: folder.appendingPathComponent("\(id)/easel.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        let items = (file as? [String: Any])?["items"] as? [[String: Any]] ?? []
        guard items.count >= 500 || (live != nil && items.count { $0["live"] != nil } >= 12) else { return notAdded }
        return live != nil ? "This easel is full, or already has 12 live captures." : "This easel is full."
    }

    private static func say(_ problem: String) {
        let alert = NSAlert()
        alert.messageText = problem
        alert.runModal()
    }
}
