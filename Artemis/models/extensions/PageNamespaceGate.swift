// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import WebKit

/// WebKit gives every web page a `browser.runtime`. Chrome shows one only where an extension is
/// externally connectable and Firefox never does, and pages pick their messaging path by it
/// (Proton's sign-in hand-off), so while an extension runs `browser` is emptied on every other page
@MainActor
enum PageNamespaceGate {
    private static let scripts = NSMapTable<WKUserContentController, WKUserScript>.weakToStrongObjects()
    private static let remove = NSSelectorFromString("_removeUserScript:")

    /// `patterns`: the `externally_connectable.matches` of the extensions running behind `controller`,
    /// nil when none runs: pages then keep WebKit's namespace, as in Safari
    static func apply(_ patterns: [String]?, to controller: WKUserContentController) {
        guard controller.responds(to: remove) else { return }
        if let old = scripts.object(forKey: controller) { controller.perform(remove, with: old) }
        scripts.removeObject(forKey: controller)
        guard let patterns else { return }
        // an empty object, not a delete: WebKit puts its namespace back wherever `browser` isn't an object.
        // an extension's own page framed in a site (uBOL's zapper) keeps its full namespace
        let script = WKUserScript(
            source: """
                if (!(\(ExtensionCompat.anyGlob))(["*-extension:"], location.protocol) && !\(anyMatch(patterns)))
                  this.browser = {};
                """,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
        controller.addUserScript(script)
        scripts.setObject(script, forKey: controller)
    }

    /// a JS expression for the page's world: whether the document's URL, less its fragment, matches any
    /// of the match patterns. it reads `location`'s attributes alone, which a page cannot redefine
    static func anyMatch(_ patterns: [String]) -> String {
        let list = (try? JSONSerialization.data(withJSONObject: patterns.flatMap(globs)))
            .map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return "(\(ExtensionCompat.anyGlob))(\(list), "
            + #"location.protocol + "//" + location.host + "\n" + location.pathname + location.search)"#
    }

    /// a match pattern as globs over `scheme://host[:port]`, a newline, `path?query`: the newline keeps
    /// a host's `*` out of the path. none for one that isn't `scheme://host/path`
    private static func globs(of pattern: String) -> [String] {
        if pattern == "<all_urls>" { return ["http", "https", "file", "ftp"].map { $0 + "://*" } }
        let halves = pattern.components(separatedBy: "://")
        guard halves.count == 2, let slash = halves[1].firstIndex(of: "/") else { return [] }
        let host = String(halves[1][..<slash]), path = "\n" + String(halves[1][slash...])
        let hosts = host.hasPrefix("*.") ? [String(host.dropFirst(2)), host] : [host]
        return (halves[0] == "*" ? ["http", "https"] : [halves[0]]).flatMap { scheme in
            hosts.flatMap { name in ["", ":*"].map { port in scheme + "://" + name + port + path } }
        }
    }
}
