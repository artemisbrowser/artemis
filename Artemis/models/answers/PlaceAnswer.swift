// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import MapKit

/// `map of x`, `where is x`, `directions to x`, `x near me`: the place Apple Maps finds, as a card that opens there
enum PlaceAnswer {
    private nonisolated static let leads = ["map of ", "where is ", "directions to ", "navigate to "]

    nonisolated static func request(in text: String) -> (query: String, directions: Bool)? {
        var query: Substring
        var directions = false
        if let lead = leads.first(where: text.hasPrefix) {
            query = text.dropFirst(lead.count)
            directions = lead.hasSuffix("to ")
        } else if text.hasSuffix(" near me") {
            query = text.dropLast(8)
        } else {
            return nil
        }
        if query.hasPrefix("the ") { query = query.dropFirst(4) }
        let trimmed = query.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        return trimmed.count >= 2 && !trimmed.hasPrefix("my ") ? (trimmed, directions) : nil
    }

    struct Spot {
        let name: String
        let address: String
        let latitude: Double
        let longitude: Double
        var picture: CGImage?
    }

    /// Apple Maps' first match and a picture of its streets; the self-test swaps in a fixed place
    static var find: (String) async -> Spot? = { query in
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first, let name = item.name else { return nil }
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: item.location.coordinate, latitudinalMeters: 900, longitudinalMeters: 900)
        options.size = CGSize(width: 58, height: 58)
        return Spot(
            name: name, address: item.address?.fullAddress.replacingOccurrences(of: "\n", with: ", ") ?? "",
            latitude: item.location.coordinate.latitude, longitude: item.location.coordinate.longitude,
            picture: try? await MKMapSnapshotter(options: options).start().image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    /// MapKit can't take the profile's proxy, so a profile behind one asks it nothing
    static func lookup(_ query: String, directions: Bool, profile: Profile.ID) async -> Answer? {
        guard ExtensionProxyBridge.shared.activeProxy(in: profile) == nil, let spot = await find(query) else { return nil }
        var link = URLComponents()
        link.scheme = "maps"
        link.host = ""
        link.queryItems =
            directions
            ? [URLQueryItem(name: "daddr", value: "\(spot.latitude),\(spot.longitude)")]
            : [URLQueryItem(name: "q", value: spot.name), URLQueryItem(name: "ll", value: "\(spot.latitude),\(spot.longitude)")]
        guard let url = link.url else { return nil }
        return Answer(
            id: "place", title: spot.name, caption: "Apple Maps", body: spot.address, art: .symbol("mappin.and.ellipse"),
            action: .open(url), label: directions ? "Directions" : "Open in Maps", thumbnail: spot.picture)
    }
}
