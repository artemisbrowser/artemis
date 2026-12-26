// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// a page offered for a question about the past
nonisolated struct RecallHit: Identifiable, Sendable, Equatable {
    var url: URL
    var title: String
    var visited: Date
    /// why it matched: the model's line, else the words the page holds around a match
    var why: String

    var id: String { url.absoluteString }
}

/// "the github issue about tab sleep I read yesterday" read as words to look for and when
nonisolated struct RecallQuery: Equatable, Sendable {
    var terms: [String]
    /// half-open, in absolute time; nil when the question names no time
    var range: Range<Date>?
    /// what was typed, for the model
    var question: String

    /// nil unless the text asks about the past: it names a time, or says "I read" and the like.
    /// `needsTerms` false lets a bare time phrase through, for the library's list
    static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current, needsTerms: Bool = true) -> RecallQuery? {
        var words = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard words.count <= 16 else { return nil }
        let cued = zip(words, words.dropFirst()).contains { $0 == "i" && recallVerbs.contains($1) }
        let range = takeTime(&words, now: now, calendar: calendar)
        guard range != nil || cued else { return nil }
        let terms = words.filter { $0.count > 1 && !filler.contains($0) }
        guard !needsTerms || !terms.isEmpty else { return nil }
        return RecallQuery(terms: Array(terms.prefix(8)), range: range, question: text)
    }

    private static let recallVerbs: Set<String> = [
        "read", "saw", "visited", "opened", "found", "watched", "looked", "was", "had", "bookmarked", "checked",
    ]

    /// words that carry how the question is put, not what the page was about
    private static let filler: Set<String> = [
        "the", "a", "an", "that", "this", "those", "these", "some", "any", "one", "i", "me", "my", "we", "you",
        "was", "were", "is", "it", "its", "be", "been", "had", "have", "has", "did", "do", "from", "with", "about",
        "on", "in", "at", "of", "for", "to", "and", "or", "by", "into", "where", "which", "what", "who", "there",
        "read", "saw", "seen", "visited", "looked", "looking", "reading", "opened", "found", "watched", "checked",
        "bookmarked", "site", "page", "website", "webpage", "link", "thing", "stuff", "ago", "earlier", "around",
        "sometime", "back", "when", "time", "again", "find", "show", "open", "remember", "like",
    ]

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let months = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november",
        "december",
    ]
    private static let spans: [String: Calendar.Component] = [
        "day": .day, "days": .day, "week": .weekOfYear, "weeks": .weekOfYear, "month": .month, "months": .month,
    ]
    private static let counts = ["a": 1, "an": 1, "one": 1, "two": 2, "couple": 2, "three": 3, "few": 3, "four": 4, "five": 5]

    /// finds and removes the first time phrase in `words`
    private static func takeTime(_ words: inout [String], now: Date, calendar: Calendar) -> Range<Date>? {
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today)! }
        func unit(_ component: Calendar.Component, back: Int) -> Range<Date>? {
            guard let span = calendar.dateInterval(of: component, for: now),
                let start = calendar.date(byAdding: component, value: -back, to: span.start),
                let end = calendar.date(byAdding: component, value: 1, to: start)
            else { return nil }
            return start..<min(end, now.addingTimeInterval(1))
        }
        /// `length` words from `index`, answered by `range`
        func take(_ index: Int, _ length: Int, _ range: Range<Date>?) -> Range<Date>? {
            guard let range else { return nil }
            words.removeSubrange(index..<min(words.count, index + length))
            return range
        }
        let end = now.addingTimeInterval(1)
        for (i, word) in words.enumerated() {
            let next = i + 1 < words.count ? words[i + 1] : ""
            let after = i + 2 < words.count ? words[i + 2] : ""
            switch word {
            case "today", "tonight": return take(i, 1, today..<end)
            case "yesterday": return take(i, 1, day(-1)..<today)
            case "recently", "lately": return take(i, 1, day(-14)..<end)
            case "this" where ["morning", "afternoon", "evening"].contains(next): return take(i, 2, today..<end)
            case "this" where next == "week": return take(i, 2, unit(.weekOfYear, back: 0))
            case "this" where next == "month": return take(i, 2, unit(.month, back: 0))
            case "this" where next == "year": return take(i, 2, unit(.year, back: 0))
            case "last" where next == "night": return take(i, 2, day(-1).addingTimeInterval(12 * 3600)..<today.addingTimeInterval(6 * 3600))
            // a week is fuzzy in memory: a couple of days either side
            case "last" where next == "week":
                return take(i, 2, unit(.weekOfYear, back: 1).map { $0.lowerBound.addingTimeInterval(-2 * 86400)..<$0.upperBound.addingTimeInterval(2 * 86400) })
            case "last" where next == "month": return take(i, 2, unit(.month, back: 1))
            case "last" where next == "year": return take(i, 2, unit(.year, back: 1))
            case "last" where next == "weekend", "the" where next == "weekend", "this" where next == "weekend":
                let saturday = (1...7).map { day(-$0) }.first { calendar.component(.weekday, from: $0) == 7 }!
                return take(i, 2, saturday..<calendar.date(byAdding: .day, value: 2, to: saturday)!)
            case "the" where next == "other" && after == "day": return take(i, 3, day(-6)..<day(-1))
            default: break
            }
            // "black friday", "cyber monday" and "good friday" name a day, not a date
            if let weekday = weekdays.firstIndex(of: word), !(i > 0 && ["black", "cyber", "good"].contains(words[i - 1])) {
                let lead = i > 0 && ["on", "last", "this"].contains(words[i - 1]) ? 1 : 0
                let found = (1...7).map { day(-$0) }.first { calendar.component(.weekday, from: $0) == weekday + 1 }!
                return take(i - lead, lead + 1, found..<calendar.date(byAdding: .day, value: 1, to: found)!)
            }
            if let month = months.firstIndex(of: word) {
                let lead = i > 0 && ["in", "last", "during", "early", "late"].contains(words[i - 1]) ? 1 : 0
                // "may" and "march" are verbs more often than months
                guard lead == 1 || !["may", "march"].contains(word) else { continue }
                var start = calendar.date(from: DateComponents(year: calendar.component(.year, from: now), month: month + 1, day: 1))!
                if start > now { start = calendar.date(byAdding: .year, value: -1, to: start)! }
                return take(i - lead, lead + 1, start..<calendar.date(byAdding: .month, value: 1, to: start)!)
            }
            // "3 days ago", "a few weeks ago", "a couple of days ago": the span it names, widened by half again
            if let component = spans[word], words.dropFirst(i + 1).prefix(1) == ["ago"] {
                var first = i - 1
                if first >= 0, words[first] == "of" { first -= 1 }
                let count = first >= 0 ? (Int(words[first]) ?? counts[words[first]]) : nil
                let n = count ?? 1
                if count != nil, first > 0, words[first - 1] == "a" { first -= 1 }
                guard let center = calendar.date(byAdding: component, value: -n, to: today),
                    let width = calendar.date(byAdding: component, value: 1, to: today)?.timeIntervalSince(today)
                else { continue }
                let slack = width * max(1, Double(n)) / 2
                let start = max(count == nil ? i : first, 0)
                return take(start, i + 2 - start, center.addingTimeInterval(-slack)..<min(end, center.addingTimeInterval(slack + 86400)))
            }
        }
        return nil
    }
}

/// finding a page from a description of it, all on this Mac: the dates and words narrow
/// history and the page-text index to candidates, and the model, when on, only reorders them
nonisolated enum HistoryRecall {
    /// candidates the model weighs
    static let shortlist = 20

    /// what `manager`'s window may recall for `text`, best first: nothing in incognito,
    /// and nothing only a locked space visited
    @MainActor static func find(
        _ text: String, for manager: TabManager, needsTerms: Bool = true, limit: Int = shortlist
    ) async -> (query: RecallQuery, hits: [RecallHit])? {
        guard manager.kind != .incognito, let query = RecallQuery.parse(text, needsTerms: needsTerms) else { return nil }
        let index = UserDefaults.standard.bool(forKey: FullTextIndex.enabledKey) ? manager.currentProfile.pageIndex : nil
        return (
            query,
            await find(query, entries: manager.history.entries, hiding: SpaceLock.shared.lockedIDs, index: index, limit: limit)
        )
    }

    /// best first, leaving out pages only `locked` spaces visited, page text included
    @concurrent static func find(
        _ query: RecallQuery, entries: [HistoryEntry], hiding locked: Set<UUID>, index: FullTextIndex?, limit: Int = shortlist
    ) async -> [RecallHit] {
        let stems = query.terms.map(stem)
        let needles = stems.map { Array($0.utf8) }
        let masks = needles.map { CommandMatcher.mask($0) }
        let isPlain = needles.joined().allSatisfy { $0 < 0x80 }
        var scored: [URL: (hit: RecallHit, score: Double)] = [:]
        func isOffered(_ entry: HistoryEntry) -> Bool {
            (query.range?.contains(entry.lastVisited) ?? true) && !entry.isHidden(by: locked)
        }
        for entry in entries where isOffered(entry) {
            guard needles.isEmpty || masks.contains(where: { $0 & ~entry.searchMask == 0 }) else { continue }
            guard isPlain || needles.contains(where: { CommandMatcher.contains($0, entry.searchKey) }) else { continue }
            let title = entry.searchTitle + " " + entry.searchHost, path = entry.url.path().lowercased()
            let inTitle = needles.count { startsWord($0, in: title) }
            let inPath = needles.count { startsWord($0, in: path) }
            guard stems.isEmpty || inTitle + inPath > 0 else { continue }
            scored[entry.url] = (
                RecallHit(url: entry.url, title: entry.title.isEmpty ? (entry.url.host() ?? "") : entry.title, visited: entry.lastVisited, why: ""),
                3 * Double(inTitle) + Double(inPath) + min(1, Double(entry.visitCount) / 10)
            )
        }
        if let index, !Task.isCancelled {
            let range = query.range ?? Date.distantPast..<Date.distantFuture
            let texts = await index.search(anyOf: query.terms, from: range.lowerBound, to: range.upperBound, limit: 40)
            // the index carries no space, so a page's text follows its history entry
            let hidden = Set(entries.lazy.filter { $0.isHidden(by: locked) }.map(\.url))
            // hashing an address reads all of it, so only one as long as a text's is hashed
            let lengths = Set(texts.map { $0.url.absoluteString.utf8.count })
            var visits: [URL: Date] = [:]
            for entry in entries where isOffered(entry) && lengths.contains(entry.url.absoluteString.utf8.count) {
                visits[entry.url] = entry.lastVisited
            }
            for (rank, text) in texts.enumerated() where !hidden.contains(text.url) {
                let bonus = 2.5 * (1 - Double(rank) / 40)
                if var known = scored[text.url] {
                    known.score += bonus
                    known.hit.why = text.snippet
                    scored[text.url] = known
                } else {
                    let visited = visits[text.url] ?? text.visited
                    scored[text.url] = (RecallHit(url: text.url, title: text.title, visited: visited, why: text.snippet), bonus)
                }
            }
        }
        let found = Array(scored.values)
        return found.indices
            .sorted { found[$0].score != found[$1].score ? found[$0].score > found[$1].score : found[$0].hit.visited > found[$1].hit.visited }
            .prefix(limit)
            .map { found[$0].hit }
    }

    /// stands in for the model in self-tests
    nonisolated(unsafe) static var reranker: ((String, [RecallHit]) async -> [RecallHit]?)?

    /// the model's order and reasons over `hits`; nil when it can't run or gives nothing usable
    static func rerank(_ question: String, _ hits: [RecallHit]) async -> [RecallHit]? {
        if let reranker { return await reranker(question, hits) }
        let picks = await Addons.intelligence?.recallPicks(question: question, hits: hits.map { ($0.title, $0.url, $0.visited, $0.why) })
        return picks?.map { pick in
            var hit = hits[pick.index]
            hit.why = pick.why
            return hit
        }
    }

    /// whether a word of `text`, which is lowercased, begins with `stem`
    private static func startsWord(_ stem: [UInt8], in text: String) -> Bool {
        var text = text
        let plain: Bool? = text.withUTF8 { bytes in
            guard stem.allSatisfy({ $0 < 0x80 }) else { return nil }
            var from = 0
            while let at = stem.withUnsafeBufferPointer({ CommandMatcher.offset(of: $0, in: bytes, from: from) }) {
                let before = at > 0 ? bytes[at - 1] : 0x20, end = at + stem.count
                // an accent joins the character before it and a few signs the one after, so those take whole characters
                guard bytes[max(0, at - 2)..<at].allSatisfy({ $0 < 0x80 }), end == bytes.count || bytes[end] < 0x80 else { return nil }
                if !(0x30...0x39 ~= before || 0x61...0x7A ~= before) { return true }
                from = at + 1
            }
            return false
        }
        return plain ?? text.split { !$0.isLetter && !$0.isNumber }.contains { $0.hasPrefix(String(decoding: stem, as: UTF8.self)) }
    }

    /// enough of a word that "recipes" finds "recipe"
    private static func stem(_ word: String) -> String {
        word.count > 4 && word.hasSuffix("s") ? String(word.dropLast()) : word
    }
}
