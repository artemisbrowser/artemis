// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import ImageIO

/// the opening of a Wikipedia article, as a card that opens it
enum WikipediaAnswer {
    private nonisolated static let asks = ["wikipedia ", "wiki ", "who is ", "who was ", "what is ", "what was ", "what are "]

    /// the subject of `wiki x`, `x wiki`, `who is x` or `what is x`
    nonisolated static func topic(in text: String) -> String? {
        var topic: Substring
        if let ask = asks.first(where: text.hasPrefix) {
            topic = text.dropFirst(ask.count)
        } else if let tail = [" wikipedia", " wiki"].first(where: text.hasSuffix) {
            topic = text.dropLast(tail.count)
        } else {
            return nil
        }
        for article in ["a ", "an ", "the "] where topic.hasPrefix(article) { topic = topic.dropFirst(article.count) }
        let trimmed = topic.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        return trimmed.count >= 2 && !trimmed.hasPrefix("my ") ? trimmed : nil
    }

    /// one to five words with a letter in them: what an article title looks like
    nonisolated static func couldBeTopic(_ text: String) -> Bool {
        text.count >= 3 && text.utf8.count <= 60 && text.split(separator: " ").count <= 5
            && text.contains(where: \.isLetter) && !text.contains(where: { "/:@?=#".contains($0) })
    }

    /// an answer nobody asked for is given only when the article is named exactly what was typed
    static func lookup(_ topic: String, asked: Bool, profile: Profile.ID) async -> Answer? {
        let reply = await WebAnswers.json(
            WebAnswers.wikipedia + "/w/api.php",
            [
                "action": "query", "format": "json", "formatversion": "2", "generator": "search", "gsrsearch": topic,
                "gsrlimit": "1", "prop": "extracts|pageimages|description|info|pageprops", "exintro": "1",
                "explaintext": "1", "exsentences": "3", "piprop": "thumbnail", "pithumbsize": "160", "inprop": "url",
                "ppprop": "disambiguation",
            ], profile: profile)
        guard let page = ((reply?["query"] as? [String: Any])?["pages"] as? [[String: Any]])?.first,
            let title = page["title"] as? String, let extract = page["extract"] as? String, !extract.isEmpty,
            (page["pageprops"] as? [String: Any])?["disambiguation"] == nil,
            let url = (page["fullurl"] as? String).flatMap(URL.init), url.scheme == "https"
        else { return nil }
        if !asked {
            guard title.compare(topic, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame else { return nil }
        }
        var answer = Answer(
            id: "wikipedia", title: title, caption: page["description"] as? String ?? "Wikipedia",
            body: extract.replacingOccurrences(of: "\n", with: " "), art: .symbol("book.closed"), action: .open(url))
        answer.trails = !asked
        if let source = (page["thumbnail"] as? [String: Any])?["source"] as? String,
            let data = await WebAnswers.data(source, profile: profile),
            let image = CGImageSourceCreateWithData(data as CFData, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) })
        {
            answer.thumbnail = image
        }
        return answer
    }
}
