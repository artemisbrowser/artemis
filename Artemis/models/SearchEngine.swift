// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// the search engines a query from the url field can run against. DuckDuckGo is the default.
enum SearchEngine: Hashable, CaseIterable, Identifiable, RawRepresentable {
    case duckduckgo
    case google
    case bing
    case brave
    case yahoo
    case ecosia
    case startpage
    case kagi
    case qwant
    case perplexity
    case wikipedia
    /// a bang as the engine, by its trigger: how a custom engine is chosen. DuckDuckGo while no bang has it
    case bang(String)

    /// the built-in engines
    static let allCases: [SearchEngine] = [
        .duckduckgo, .google, .bing, .brave, .yahoo, .ecosia, .startpage, .kagi, .qwant, .perplexity, .wikipedia,
    ]

    private static let bangPrefix = "bang:"

    init?(rawValue: String) {
        if rawValue.hasPrefix(Self.bangPrefix) {
            self = .bang(String(rawValue.dropFirst(Self.bangPrefix.count)))
        } else if let builtIn = Self.allCases.first(where: { $0.rawValue == rawValue }) {
            self = builtIn
        } else {
            return nil
        }
    }

    /// the stored name; sessions, sync and backups hold it
    var rawValue: String {
        switch self {
        case .duckduckgo: "duckduckgo"
        case .google: "google"
        case .bing: "bing"
        case .brave: "brave"
        case .yahoo: "yahoo"
        case .ecosia: "ecosia"
        case .startpage: "startpage"
        case .kagi: "kagi"
        case .qwant: "qwant"
        case .perplexity: "perplexity"
        case .wikipedia: "wikipedia"
        case .bang(let trigger): Self.bangPrefix + trigger
        }
    }

    var id: String { rawValue }

    /// app-wide key the default profile mirrors its engine into
    static let storageKey = "searchEngine"

    /// the app-wide choice, which is the default profile's; DuckDuckGo until one is made
    static var stored: SearchEngine {
        let raw = UserDefaults.standard.string(forKey: storageKey)
        return raw.flatMap(SearchEngine.init) ?? .duckduckgo
    }

    var label: String {
        switch self {
        case .duckduckgo: "DuckDuckGo"
        case .google: "Google"
        case .bing: "Bing"
        case .brave: "Brave"
        case .yahoo: "Yahoo"
        case .ecosia: "Ecosia"
        case .startpage: "Startpage"
        case .kagi: "Kagi"
        case .qwant: "Qwant"
        case .perplexity: "Perplexity"
        case .wikipedia: "Wikipedia"
        case .bang(let trigger): Bangs.lookup(trigger)?.name ?? trigger
        }
    }

    /// the query is appended as `q`, or `search` on Wikipedia
    private var endpoint: String {
        switch self {
        case .duckduckgo, .bang: "https://duckduckgo.com/"
        case .google: "https://www.google.com/search"
        case .bing: "https://www.bing.com/search"
        case .brave: "https://search.brave.com/search"
        case .yahoo: "https://search.yahoo.com/search"
        case .ecosia: "https://www.ecosia.org/search"
        case .startpage: "https://www.startpage.com/sp/search"
        case .kagi: "https://kagi.com/search"
        case .qwant: "https://www.qwant.com/"
        case .perplexity: "https://www.perplexity.ai/search"
        case .wikipedia: "https://en.wikipedia.org/w/index.php"
        }
    }

    func searchURL(for query: String) -> URL? {
        if case .bang(let trigger) = self, let bang = Bangs.lookup(trigger) { return bang.url(for: query) }
        guard var components = URLComponents(string: endpoint) else { return nil }
        let name = self == .wikipedia ? "search" : "q"
        // queryItems leaves `+` bare, which every engine reads as a space
        components.percentEncodedQueryItems = [
            URLQueryItem(name: name, value: query.addingPercentEncoding(withAllowedCharacters: Bangs.queryAllowed))
        ]
        return components.url
    }
}
