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

private final class LayoutCount: NSObject, NSLayoutManagerDelegate {
    var done = 0
    func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?, atEnd: Bool) {
        if atEnd { done += 1 }
    }
}

extension SelfTest {
    /// agent answers as markdown: what is shown, what is never loaded, and where a link may lead
    static func testAgentMarkdown(manager: TabManager) async {
        let name = "agent markdown"
        let sample = """
            ## Top picks

            **Espresso** is *strong* and `hot`.

            - one
              - two **b**
            1. num

            > quoted

            ---

            | Bean | Roast |
            |---|--:|
            | Kenya | Light |

            ```
            let x = 1
            ```
            """
        let shown = MarkdownRender(sample)
        let string = shown.text.string as NSString
        func attribute<T>(_ key: NSAttributedString.Key, of word: String, in render: MarkdownRender = shown) -> T? {
            let at = (render.text.string as NSString).range(of: word)
            return at.location == NSNotFound ? nil : render.text.attribute(key, at: at.location, effectiveRange: nil) as? T
        }
        func traits(_ word: String) -> NSFontDescriptor.SymbolicTraits { (attribute(.font, of: word) as NSFont?)?.fontDescriptor.symbolicTraits ?? [] }
        func blocks(_ word: String) -> [NSTextBlock] { (attribute(.paragraphStyle, of: word) as NSParagraphStyle?)?.textBlocks ?? [] }
        let cells = ["Bean", "Roast", "Kenya", "Light"].compactMap { blocks($0).last as? NSTextTableBlock }
        // AppKit raises on drawing a table that sits inside a plain block
        let quoted = (attribute(.paragraphStyle, of: "c1", in: MarkdownRender("> | a1 | b1 |\n> |---|---|\n> | c1 | d1 |")) as NSParagraphStyle?)?
            .textBlocks ?? []
        record(
            "\(name): bold, italic, code, headings, nested lists, quotes, rules, tables and code blocks are shown as such, their marks gone",
            traits("Espresso").contains(.bold) && traits("strong").contains(.italic) && traits("hot").contains(.monoSpace)
                && traits("Top picks").contains(.bold) && (attribute(.font, of: "Top picks") as NSFont?)?.pointSize == 15
                && string.contains("•\tone\n•\ttwo b\n1.\tnum")
                && (attribute(.paragraphStyle, of: "two") as NSParagraphStyle?)?.headIndent == 40
                && blocks("quoted").count == 1 && cells.count == 4 && Set(cells.map { ObjectIdentifier($0.table) }).count == 1
                && cells.map(\.startingRow) == [0, 0, 1, 1] && cells.map(\.startingColumn) == [0, 1, 0, 1]
                && shown.code.map(string.substring) == ["let x = 1"] && traits("let x").contains(.monoSpace) && blocks("let x").count == 2
                && quoted.count == 1 && quoted.first is NSTextTableBlock
                && !["**", "`", "#", "|", "---", "> "].contains(where: string.contains),
            string.debugDescription)

        var lost: [Int] = []
        for length in 0...sample.count {
            let source = String(sample.prefix(length))
            func words(_ text: String) -> String { text.filter(\.isLetter) }
            if words(MarkdownRender(source).text.string) != words(source) { lost.append(length) }
        }
        let open = MarkdownRender("**bold not closed\n\n```\ncode not closed")
        record(
            "\(name): cut short anywhere, an answer still shows every word written so far, and an open code block is already a code block",
            lost.isEmpty && open.text.string == "**bold not closed\ncode not closed" && open.code.count == 1,
            "\(lost) \(open.text.string.debugDescription)")

        let remote = MarkdownRender(
            "![pixel](https://example.com/p.png) <img src=\"https://example.com/x.png\" onerror=\"x()\">\n\n<script>fetch('https://example.com')</script>")
        var attachments = 0
        remote.text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: remote.text.length)) { value, _, _ in
            if value != nil { attachments += 1 }
        }
        record(
            "\(name): an image is its words and no picture, and HTML is shown as the text it is",
            attachments == 0 && !remote.text.string.contains("\u{FFFC}") && remote.text.string.hasPrefix("pixel <img src=\"https://example.com/x.png\"")
                && remote.text.string.contains("<script>fetch('https://example.com')</script>"),
            remote.text.string.debugDescription)

        func link(_ destination: String) -> URL? {
            MarkdownRender("[label](\(destination))").text.attribute(.link, at: 0, effectiveRange: nil) as? URL
        }
        let refused = [
            "javascript:alert(1)", "JaVaScRiPt:alert(1)", "file:///etc/passwd", "data:text/html,x", "artemis://settings",
            "webkit-extension://abc/page.html", "safari-web-extension://abc/page.html", "mailto:a@b.c", "x-apple.systempreferences:", "/relative",
            "http:", "ftp://example.com/",
        ].filter { link($0) != nil }
        let allowed = ["http://example.com/a", "https://example.com/b?c=d", "HTTPS://EXAMPLE.COM/"].filter { link($0)?.absoluteString != $0 }
        record(
            "\(name): a link is live only when it leads to an http or https address; any other is plain text",
            refused.isEmpty && allowed.isEmpty, "live \(refused), dead \(allowed)")

        let resized = MarkdownTextView.make(), layouts = LayoutCount()
        resized.show((0..<20).map { "Paragraph \($0) of an answer long enough to wrap in a narrow panel.\n\n```\nlet x = \($0)\n```\n" }.joined())
        resized.layoutManager?.delegate = layouts
        var heights: [CGFloat] = [], drawn: [CGFloat] = [], stray = 0
        for width in [380, 200, 300, 560, 200] as [CGFloat] {
            heights.append(resized.height(width: width))
            resized.setFrameSize(NSSize(width: width, height: heights.last ?? 0))
            resized.layoutSubtreeIfNeeded()
            if let container = resized.textContainer { drawn.append(ceil(resized.layoutManager?.usedRect(for: container).height ?? 0)) }
            if resized.subviews.count != 20 || resized.subviews.contains(where: { $0.frame.minX != width - 25 }) { stray += 1 }
        }
        let laidOut = layouts.done
        let long = resized.height(width: 200)
        resized.show("One short line.")
        let short = resized.height(width: 200)
        resized.setFrameSize(NSSize(width: 200, height: short))
        resized.layoutSubtreeIfNeeded()
        let shortDrawn = resized.textContainer.map { ceil(resized.layoutManager?.usedRect(for: $0).height ?? 0) }
        _ = resized.height(width: 480)
        resized.layoutSubtreeIfNeeded()
        record(
            "\(name): a new width lays the text out once, at the height it is then drawn at, and a probe leaves the drawn width alone",
            laidOut == 5 && heights == drawn && Set(heights).count > 1 && stray == 0 && resized.textContainer?.size.width == 200,
            "\(laidOut) layouts for 5 widths, heights \(heights), drawn \(drawn), \(stray) with stray buttons, \(resized.textContainer?.size.width ?? 0)")

        record(
            "\(name): other text at the same width gets its own height, and the code blocks that left take their copy buttons",
            short == shortDrawn && short > 0 && short < long && resized.subviews.isEmpty,
            "\(long) then \(short), drawn \(shortDrawn ?? 0), \(resized.subviews.count) buttons")

        let script = fakeClaude(first: "claude-fable-5-2", later: "claude-fable-5-2", saying: "See [the guide](http://127.0.0.1:1/guide) **now**")
        let program = AgentTask.program
        AgentTask.program = script
        manager.showAgent(fresh: true)
        defer {
            AgentTask.program = program
            manager.endAgent()
            try? FileManager.default.removeItem(at: script)
        }
        guard let task = manager.agentTask, let window = BrowserWindows.shared.window(of: manager) else {
            return record("\(name): a task starts in the panel", false)
        }
        task.send("first")
        await agentSettled(task)
        func answer(in view: NSView) -> MarkdownTextView? {
            (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap { answer(in: $0) }.first
        }
        var view: MarkdownTextView?
        await settle {
            view = window.contentView.flatMap { answer(in: $0) }
            return view?.textStorage?.length ?? 0 > 0 && view?.frame.height ?? 0 > 0
        }
        /// the answer at rest in the window: ten reads 40 ms apart agree
        func rest() async {
            var held = 0, last: [NSRect] = []
            for _ in 0..<100 where held < 10 {
                let now = [window.frame, view.map { $0.convert($0.bounds, to: nil) } ?? .zero]
                held = now == last ? held + 1 : 0
                last = now
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        await rest()
        guard let view, let layout = view.layoutManager, let container = view.textContainer else {
            return record("\(name): the panel shows an answer as markdown", false, "\(task.entries.map(\.text))")
        }
        let label = (view.string as NSString).range(of: "the guide")
        let spot = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: label, actualCharacterRange: nil), in: container)
        let point = NSPoint(x: spot.midX, y: spot.midY)

        view.point(at: point)
        try? await Task.sleep(for: .milliseconds(800))
        let named = view.tooltips?.active?.text
        view.point(at: nil)
        record(
            "\(name): resting on a link names the address it leads to, whatever its words say",
            view.string == "See the guide now" && named == "http://127.0.0.1:1/guide", "\(view.string.debugDescription) \(named ?? "nothing")")

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle { NSApp.isActive && window.isKeyWindow }
        await rest()
        let tabs = Set(manager.tabs.map(\.id)), asked = task.questions.count, mine = task.tabs
        let events = [NSEvent.EventType.leftMouseDown, .leftMouseUp].compactMap {
            NSEvent.mouseEvent(
                with: $0, location: view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: $0 == .leftMouseUp ? 0 : 1)
        }
        // a text view holds a press until its release, which must already be waiting
        if events.count == 2 {
            NSApp.postEvent(events[1], atStart: false)
            NSApp.sendEvent(events[0])
        }
        var opened: [BrowserTab] = []
        await settle {
            opened = manager.tabs.filter { !tabs.contains($0.id) }
            return !opened.isEmpty
        }
        record(
            "\(name): a click on a link opens it in a tab of the user's own: no tab of the task, nothing asked, and the answer as it was written",
            opened.count == 1 && opened.first?.lastAttemptedURL?.absoluteString == "http://127.0.0.1:1/guide" && task.tabs == mine
                && opened.allSatisfy { !task.tabs.contains($0.id) } && task.questions.count == asked
                && task.entries.last?.text == "See [the guide](http://127.0.0.1:1/guide) **now**",
            "\(opened.map { $0.lastAttemptedURL?.absoluteString ?? "nil" }) \(task.tabs.count) \(task.questions.count) \(task.entries.last?.text ?? "")")
        opened.forEach { manager.close($0) }

        let board = NSPasteboard(name: NSPasteboard.Name("artemis-selftest-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        view.setSelectedRange(NSRange(location: 0, length: view.textStorage?.length ?? 0))
        _ = view.writeSelection(to: board, types: [.string])
        let all = board.string(forType: .string)
        view.setSelectedRange((view.string as NSString).range(of: "guide now"))
        _ = view.writeSelection(to: board, types: [.string])
        let part = board.string(forType: .string)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        record(
            "\(name): copying from an answer gives the markdown it was written in",
            all == "See [the guide](http://127.0.0.1:1/guide) **now**" && part == "guide](http://127.0.0.1:1/guide) **now", "\(all ?? "nil") | \(part ?? "nil")")
    }
}
#endif
