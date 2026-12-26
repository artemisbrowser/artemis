// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import WebKit

/// links copied as they are by ⌘C and Copy Link, and without tracking when ⇧ is held; the switch swaps the two
enum LinkCopy {
    static let swappedKey = "copiesLinksClean"
    static var isSwapped: Bool { UserDefaults.standard.bool(forKey: swappedKey) }

    /// reading the selection of a page blocks the app for longer the more there is
    static let longest = 10_000

    static func title(shift: Bool, swapped: Bool = isSwapped) -> String { shift == swapped ? "Copy Link" : "Copy Clean Link" }

    static func write(_ url: URL, shift: Bool) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            (shift == isSwapped ? url : URLInput.withoutTrackingParameters(url)).absoluteString, forType: .string)
    }

    /// ⇧⌘C: the one link that is highlighted, or `tab`'s own
    static func copyHighlighted(or tab: BrowserTab?) async {
        let own = tab?.url ?? tab?.pendingURL
        let selection = await highlighted(in: NSApp.keyWindow?.firstResponder as? NSTextView, or: tab?.madeWebView as? ArtemisWebView)
        let link = selection.flatMap { link(in: $0.rich) }
        guard let url = link ?? own else { return NSSound.beep() }
        write(url, shift: true)
        (tab?.madeWebView?.window ?? NSApp.keyWindow).map { CopyNotice.show(link == nil ? "Page link copied" : "Link copied", over: $0) }
    }

    /// ⌘C with the switch on: an address that is all of what the coming copy takes turns clean. A page that
    /// copies something of its own keeps it
    static func cleanNextCopy() {
        let focus = NSApp.keyWindow?.firstResponder, field = focus as? NSTextView, page = focus as? ArtemisWebView
        guard isSwapped, field != nil || page != nil else { return }
        let board = NSPasteboard.general, before = board.changeCount
        Task {
            for _ in 0..<50 where board.changeCount == before { try? await Task.sleep(for: .milliseconds(20)) }
            let copied = board.changeCount
            guard copied != before, let (text, selection) = await highlighted(in: field, or: page),
                let url = address(text), board.changeCount == copied, board.string(forType: .string) == text,
                !isPagesOwn(board.types ?? [])
            else { return }
            let clean = URLInput.withoutTrackingParameters(url)
            guard clean != url else { return }
            // WebKit's rich copy can come without the links its selection has
            var isLink = false, leadsElsewhere = false
            selection.enumerateAttribute(.link, in: NSRange(location: 0, length: selection.length)) { link, _, _ in
                guard let link else { return }
                isLink = true
                leadsElsewhere = leadsElsewhere || target(link).map(URLInput.withoutTrackingParameters) != clean
            }
            guard !leadsElsewhere else { return }
            let rich = board.data(forType: .rtf).flatMap { NSMutableAttributedString(rtf: $0, documentAttributes: nil) }
            let marks = [NSPasteboard.PasteboardType.concealed, .transient].filter { board.types?.contains($0) == true }
            let hasScheme = text.contains("://")
            let written = hasScheme ? clean.absoluteString : String(clean.absoluteString.trimmingPrefix("\(clean.scheme ?? "")://"))
            board.clearContents()
            board.setString(written, forType: .string)
            if let rich {
                rich.replaceCharacters(in: NSRange(location: 0, length: rich.length), with: written)
                if isLink { rich.addAttribute(.link, value: clean, range: NSRange(location: 0, length: rich.length)) }
                board.setData(rich.rtf(from: NSRange(location: 0, length: rich.length)), forType: .rtf)
            }
            marks.forEach { board.setString("", forType: $0) }
        }
    }

    /// WebKit marks every copy out of a page, but archives only a selection it copied itself
    private static func isPagesOwn(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        types.contains(.init("com.apple.WebKit.custom-pasteboard-data")) && !types.contains(.init("com.apple.webarchive"))
    }

    private static func highlighted(in field: NSTextView?, or page: ArtemisWebView?) async -> (text: String, rich: NSAttributedString)? {
        guard let field else { return await page?.highlighted() }
        guard !(field.delegate is NSSecureTextField), (1...longest).contains(field.selectedRange().length),
            let rich = field.attributedSubstring(forProposedRange: field.selectedRange(), actualRange: nil)
        else { return nil }
        return (rich.string, rich)
    }

    private static func target(_ link: Any) -> URL? { link as? URL ?? (link as? String).flatMap(URL.init(string:)) }

    /// the only web link in `text`, behind its words or written out in them
    static func link(in text: NSAttributedString) -> URL? {
        var found: Set<URL> = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let value {
                found.formUnion([target(value)].compactMap(\.self).filter(isWeb))
                return
            }
            let words = text.attributedSubstring(from: range).string
            if let whole = address(words) {
                found.insert(whole)
            } else {
                found.formUnion(matches(in: words).filter { isWritten($0) }.compactMap(URLInput.directURL))
            }
        }
        return found.count == 1 ? found.first : nil
    }

    /// `text` when it is one web address and nothing else, its scheme written or not
    static func address(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace), isWritten(text) || matches(in: text) == [text] && !isFileName(text) else { return nil }
        return URLInput.directURL(text).flatMap { isWeb($0) ? $0 : nil }
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func matches(in text: String) -> [String] {
        (detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [])
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    /// top-level domains better known as a file's ending
    private static let fileEndings: Set<String> = ["cc", "md", "mov", "pl", "ps", "py", "rs", "sh", "zip"]

    /// `main.rs` or `main.rs:12`, with nothing that makes it an address
    private static func isFileName(_ text: String) -> Bool {
        let name = text.lowercased().prefix { $0 != ":" }
        return !name.hasPrefix("www.") && !text.contains(where: "/?#".contains)
            && fileEndings.contains(String(name.split(separator: ".").last ?? ""))
    }

    private static func isWritten(_ text: String) -> Bool {
        ["http://", "https://"].contains { text.lowercased().hasPrefix($0) }
    }

    private static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased()) }
}
