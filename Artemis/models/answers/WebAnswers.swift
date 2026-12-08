// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// answers that need the network. one switch; a query leaves only after a typing pause, never
/// from incognito, and through the profile's own proxy session
enum WebAnswers {
    static let enabledKey = "instantAnswersFromWeb"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// false for what must never leave the Mac as a query: incognito, an address, a path, a bang
    static func mayAsk(_ trimmed: String, incognito: Bool) -> Bool {
        !incognito && !trimmed.isEmpty && !URLInput.isPathLike(trimmed) && URLInput.directURL(trimmed) == nil
            && !(Bangs.isEnabled && (Bangs.partial(trimmed) != nil || Bangs.split(trimmed) != nil))
    }

    /// where each service is reached
    static let rates = "https://api.frankfurter.dev"
    static let wikipedia = "https://\(Locale.current.language.languageCode?.identifier ?? "en").wikipedia.org"
    static let wikidata = "https://www.wikidata.org"
    static let forecast = "https://api.open-meteo.com"
    static let geocoding = "https://geocoding-api.open-meteo.com"
    static let archive = "https://archive-api.open-meteo.com"
    static let air = "https://air-quality-api.open-meteo.com"
    static let flights = "https://api.adsb.lol"
    static let routes = "https://vrs-standing-data.adsb.lol"

    /// the self-test's loopback stub, which takes every request in place of the service's origin
    static var stub: String?

    static func data(_ address: String, _ query: KeyValuePairs<String, String> = [:], profile: Profile.ID) async -> Data? {
        guard var parts = URLComponents(string: address) else { return nil }
        if let stub, let local = URLComponents(string: stub + parts.percentEncodedPath) { parts = local }
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.setValue("Artemis (https://artemisbrowser.app)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await SearchSuggest.session(for: profile).data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return data
    }

    static func json(_ address: String, _ query: KeyValuePairs<String, String>, profile: Profile.ID) async -> [String: Any]? {
        guard let data = await data(address, query, profile: profile) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
