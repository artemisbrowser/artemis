// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// one anonymous "a Mac used Artemis today" a day: no ID, and nothing that ties two days together.
/// Apart from `Reports`, whose reports carry an install ID
nonisolated enum ActiveCount {
    #if ARTEMIS_LAB
        /// a port nothing listens on, so no lab build can reach the real count
        static let endpoint = URL(string: "http://127.0.0.1:9/")!
    #else
        static let endpoint = URL(string: "https://active.artemisbrowser.app/v1/active")!
    #endif

    /// unset until the card's Done or the switch in Settings sets it; only true counts
    static let enabledKey = "countsThisMac"
    static let askedKey = "askedToCountThisMac"
    /// the UTC day last counted, the only thing kept
    static let dayKey = "activeCountDay"
    static let title = "Count this Mac"
    static let disclosure =
        "Once a day, adds one to the number of Macs using Artemis. Sends the version, the channel and whether it’s the first time this week or month. No ID, and nothing about your browsing. We don’t store your IP address."

    struct Ping: Codable, Equatable {
        var version: String
        var channel: String
        var firstThisWeek: Bool
        var firstThisMonth: Bool
    }

    /// puts the card over `manager`'s window the first time a released build can, and says whether it did;
    /// onboarding and What's New go first
    @MainActor static func ask(
        in manager: TabManager, channel: String? = Updates.buildChannel, isReleased: Bool = AppStorageLocation.reportsAndUpdates(),
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard channel != nil, isReleased, manager.kind == .main, manager.card == nil, !Onboarding.isDue, !WhatsNew.isDue,
            !defaults.bool(forKey: askedKey), defaults.object(forKey: enabledKey) == nil
        else { return false }
        defaults.set(true, forKey: askedKey)
        manager.card = .activeCount
        return true
    }

    /// weeks start on Monday, and days, weeks and months are UTC's, as the server counts them
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// nil when `now` is on the day last counted
    static func ping(at now: Date, lastCounted last: Date?, version: String, channel: String) -> Ping? {
        guard let last else { return Ping(version: version, channel: channel, firstThisWeek: true, firstThisMonth: true) }
        guard !calendar.isDate(now, inSameDayAs: last) else { return nil }
        return Ping(
            version: version, channel: channel,
            firstThisWeek: !calendar.isDate(now, equalTo: last, toGranularity: .weekOfYear),
            firstThisMonth: !calendar.isDate(now, equalTo: last, toGranularity: .month))
    }

    /// counts today once; a day the server didn't take is tried again at the next call
    @concurrent static func send(
        to endpoint: URL = endpoint, channel: String? = Updates.buildChannel, at now: Date = .now, defaults: UserDefaults = .standard,
        isBrowsing: Bool
    ) async {
        guard let channel, isBrowsing, defaults.bool(forKey: enabledKey),
            let ping = ping(
                at: now, lastCounted: defaults.object(forKey: dayKey) as? Date, version: Reports.App.current.version, channel: channel),
            let body = try? JSONEncoder().encode(ping)
        else { return }
        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        // URLSession's own values name the macOS version and the user's languages, and `upload(for:from:)` adds the
        // resumable-upload draft that the system speaks
        request.setValue("Artemis", forHTTPHeaderField: "User-Agent")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request),
            let status = (response as? HTTPURLResponse)?.statusCode, 200..<300 ~= status
        else { return }
        defaults.set(calendar.startOfDay(for: now), forKey: dayKey)
    }
}
