// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ImageIO
import Network
import Observation
import os
import SwiftUI
import UniformTypeIdentifiers

/// persistent favicon cache keyed by host, shared by every tab. a view that
// reads icon(for:) or accent(for:) repaints when that host's fetch lands,
// and no other host's
final class FaviconStore {
    static let shared = FaviconStore()

    // one host's icon and what's sampled from it, so they're evicted together
    private final class Entry {
        let image: NSImage
        // vivid colour sampled from the icon, computed lazily on first ask
        var accent: Color?
        // whether the icon is light throughout, computed lazily on first ask
        var light: Bool?
        // the icon cut to its visible pixels, and whether its own background then reaches the edge;
        // computed lazily on first ask
        var cropped: (image: NSImage, isTile: Bool)?
        init(image: NSImage) { self.image = image }
    }

    // bumped when its host's icon lands; the observed stand-in for that host's entry
    @Observable
    fileprivate final class Version {
        var value = 0
    }

    // how many hosts' icons stay in memory; an evicted one reloads from disk
    private static let memoryLimit = 300
    private nonisolated static let diskQueue = DispatchQueue(label: "com.artemis.favicon-disk", qos: .utility)

    // host → icon; bounded, and emptied by the system under memory pressure
    private let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = memoryLimit
        return cache
    }()
    /// "partition|host" keys with a fetch in flight
    private(set) var inFlight: Set<String> = []
    /// per partition, host → the page icons last asked for this session. whether a site is asked depends
    /// on its own partition alone, so a request it sees or misses tells it nothing of another profile or incognito
    private var asked: [String: [String: PageIcons]] = [:]
    /// hosts already missed on disk, so a render never repeats a failing disk read;
    /// cleared when the host's icon lands
    private var knownMissing: Set<String> = []
    /// hosts currently being read from disk on `diskQueue`, mapped to their `diskGeneration`
    private var loadingFromDisk: [String: Int] = [:]
    /// speculative prefetches waiting for an in-flight disk check to confirm a miss first
    private var pendingPrefetches: [String: (profile: UUID, isPrivate: Bool)] = [:]
    /// bumped by `removeIcons(since:)` so earlier disk reads never re-insert deleted icons
    private var diskGeneration = 0
    // host → its observed version. never evicted: a row may still be watching it
    private var versions: [String: Version] = [:]

    // ties the caller into observation of one host only
    private func observe(_ key: String) {
        let version = versions[key] ?? {
            let made = Version()
            versions[key] = made
            return made
        }()
        _ = version.value
    }

    private let dir: URL

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(AppStorageLocation.folderName)/Favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        dir = base
    }

    /// strip a leading "www." so "www.site.com" and "site.com" share one icon
    private static func key(for host: String) -> String {
        let h = host.lowercased()
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    private func fileURL(for key: String) -> URL {
        // host can't contain '/'; ':' (ports) → '_' keeps it a safe filename
        let safe = key.replacingOccurrences(of: ":", with: "_")
        return dir.appendingPathComponent(safe).appendingPathExtension("png")
    }

    /// delete the icons written since `since`, each named for a site visited; icons
    /// already in memory stay, so open tabs keep theirs
    func removeIcons(since: Date) {
        asked = [:]
        diskGeneration &+= 1
        loadingFromDisk = [:]
        pendingPrefetches = [:]
        let dir = dir
        // after any icon write already queued, so none lands once the clear returns
        Self.diskQueue.sync {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files {
                let written = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                if (written ?? .now) >= since { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    // the cached entry for a key; misses warm memory off-main and notify only this host when ready
    private func entry(for key: String) -> Entry? {
        if let entry = cache.object(forKey: key as NSString) { return entry }
        if knownMissing.contains(key) || loadingFromDisk[key] != nil { return nil }
        let generation = diskGeneration
        let url = fileURL(for: key)
        loadingFromDisk[key] = generation
        Self.diskQueue.async { [weak self] in
            let image = NSImage(contentsOf: url)
            Task { @MainActor [weak self] in
                guard let self, self.loadingFromDisk[key] == generation else { return }
                self.loadingFromDisk.removeValue(forKey: key)
                guard self.diskGeneration == generation else { return }
                if self.cache.object(forKey: key as NSString) != nil {
                    self.pendingPrefetches.removeValue(forKey: key)
                    return
                }
                if let image {
                    self.cache.setObject(Entry(image: image), forKey: key as NSString)
                    self.knownMissing.remove(key)
                    self.pendingPrefetches.removeValue(forKey: key)
                    self.versions[key]?.value &+= 1
                } else {
                    self.knownMissing.insert(key)
                    if let pending = self.pendingPrefetches.removeValue(forKey: key) {
                        let partition = Self.partition(pending.profile, isPrivate: pending.isPrivate)
                        if !self.inFlight.contains(partition + "|" + key), self.asked[partition]?[key] == nil {
                            self.fetch(key: key, page: PageIcons(), profile: pending.profile, isPrivate: pending.isPrivate)
                        }
                    }
                }
            }
        }
        return nil
    }

    // the icon for a host, or nil; the caller observes this host alone
    func icon(for host: String?) -> NSImage? {
        guard let host, !host.isEmpty else { return nil }
        let key = Self.key(for: host)
        observe(key)
        return entry(for: key)?.image
    }

    // a vivid colour from the host's favicon, for tinting a selection ring to match
    // the icon rather than the space; nil until the icon resolves
    func accent(for host: String?) -> Color? {
        guard let host, !host.isEmpty else { return nil }
        let key = Self.key(for: host)
        observe(key)
        guard let entry = entry(for: key) else { return nil }
        if let cached = entry.accent { return cached }
        let color = Self.dominantColor(of: entry.image)
        entry.accent = color
        return color
    }

    /// the host's icon cut to its visible pixels (see `cropped`), and whether that is a tile (see `isTile`)
    /// rather than a glyph; nil until the icon resolves
    func croppedIcon(for host: String?) -> (image: NSImage, isTile: Bool)? {
        guard let host, !host.isEmpty else { return nil }
        let key = Self.key(for: host)
        observe(key)
        guard let entry = entry(for: key) else { return nil }
        if let cached = entry.cropped { return cached }
        let image = Self.cropped(entry.image)
        let cropped = (image: image, isTile: Self.isTile(image))
        entry.cropped = cropped
        return cropped
    }

    /// whether the host's icon reads as light (see `isLight`); false until the icon resolves
    func isLightIcon(for host: String?) -> Bool {
        guard let host, !host.isEmpty else { return false }
        let key = Self.key(for: host)
        observe(key)
        guard let entry = entry(for: key) else { return false }
        if let cached = entry.light { return cached }
        let light = Self.isLight(entry.image)
        entry.light = light
        return light
    }

    /// kick off a fetch for a host if we don't already have its icon. cheap to
    /// call repeatedly — it no-ops when cached, asked for this session, or loading.
    func prefetch(host: String?, profile: UUID, isPrivate: Bool) {
        guard let host, !host.isEmpty else { return }
        let key = Self.key(for: host)
        let partition = Self.partition(profile, isPrivate: isPrivate)
        if inFlight.contains(partition + "|" + key) || asked[partition]?[key] != nil { return }
        if !isPrivate {
            if icon(for: host) != nil { return }
            if loadingFromDisk[key] != nil {
                pendingPrefetches[key] = (profile: profile, isPrivate: isPrivate)
                return
            }
        }
        fetch(key: key, page: PageIcons(), profile: profile, isPrivate: isPrivate)
    }

    /// the icons a page declares, each the best of its kind for the size an icon is kept at
    struct PageIcons: Equatable {
        var icon: URL?
        var touchIcon: URL?
        var manifest: URL?
        var isEmpty: Bool { self == PageIcons() }
    }

    /// one `<link>` or manifest icon entry; `src` is absolute or relative to the manifest
    nonisolated struct IconLink: Decodable {
        let src: String
        var sizes: String?
        var type: String?
        var purpose: String?
    }

    /// the raster link on the web or inline whose largest declared size is nearest `maxPixels`,
    /// unsized ones after sized; a vector or maskable icon is never picked
    nonisolated static func best(_ links: [IconLink], relativeTo base: URL?) -> URL? {
        let usable = links.compactMap { link -> (link: IconLink, url: URL)? in
            guard !(link.type ?? "").lowercased().contains("svg"), !link.src.lowercased().hasSuffix(".svg"),
                link.purpose.map({ $0.lowercased().split(separator: " ").contains("any") }) ?? true,
                let url = URL(string: link.src, relativeTo: base)?.absoluteURL,
                ["http", "https", "data"].contains(url.scheme?.lowercased())
            else { return nil }
            return (link, url)
        }
        func distance(_ link: IconLink) -> Int {
            let sides = (link.sizes ?? "").lowercased().split(separator: " ")
                .compactMap { $0.split(separator: "x").first.flatMap { Int($0) } }
            return sides.max().map { abs($0 - maxPixels) } ?? Int.max
        }
        return usable.min { distance($0.link) < distance($1.link) }?.url
    }

    /// record the icons a page declares and fetch them; the same set is asked for once a session.
    /// a private (incognito) icon is memory-only and never asks the remote service
    func update(host: String?, declared page: PageIcons, profile: UUID, isPrivate: Bool) {
        guard let host, !host.isEmpty else { return }
        let key = Self.key(for: host)
        let partition = Self.partition(profile, isPrivate: isPrivate)
        if inFlight.contains(partition + "|" + key) { return }
        if let last = asked[partition]?[key], page.isEmpty || last == page { return }
        fetch(key: key, page: page, profile: profile, isPrivate: isPrivate)
    }


    /// a profile's, or its incognito windows'
    private static func partition(_ profile: UUID, isPrivate: Bool) -> String {
        (isPrivate ? "private:" : "") + profile.uuidString
    }

    /// the last incognito window closed
    func forgetPrivate() {
        asked = asked.filter { !$0.key.hasPrefix("private:") }
    }

    // MARK: - Fetch pipeline

    static let duckDuckGoFallbackKey = "faviconsFromDuckDuckGo"
    static var usesDuckDuckGoFallback: Bool {
        UserDefaults.standard.object(forKey: duckDuckGoFallbackKey) as? Bool ?? true
    }

    /// the Google fallback's switch carries over to DuckDuckGo's
    static func adoptGoogleSwitch() {
        let defaults = UserDefaults.standard
        guard let wasOn = defaults.object(forKey: "faviconsFromGoogle") as? Bool else { return }
        defaults.removeObject(forKey: "faviconsFromGoogle")
        defaults.set(wasOn, forKey: duckDuckGoFallbackKey)
    }

    /// in order, of those on the web or inline: the page's icon, the site's /favicon.ico, its touch icon,
    /// its manifest (whose best icon is fetched in its place) and /apple-touch-icon.png; then DuckDuckGo's
    /// icon service, which learns the host: outside incognito, for public names, while switched on
    static func sources(for key: String, declared page: PageIcons, isPrivate: Bool) -> [URL] {
        let web = { (url: URL?) in url.flatMap { ["http", "https", "data"].contains($0.scheme?.lowercased()) ? $0 : nil } }
        return [
            web(page.icon),
            URL(string: "https://\(key)/favicon.ico"),
            web(page.touchIcon),
            web(page.manifest),
            page.touchIcon == nil ? URL(string: "https://\(key)/apple-touch-icon.png") : nil,
            isPrivate || !isPublicName(key) || !usesDuckDuckGoFallback
                ? nil : URL(string: "https://icons.duckduckgo.com/ip3/\(key.prefix { $0 != ":" }).ico"),
        ].compactMap { $0 }
    }

    /// a name under a listed top-level domain with a registrable part: never an IP literal,
    /// a single label, localhost, a reverse-DNS or .onion name, or a private suffix like .local
    static func isPublicName(_ key: String) -> Bool {
        let host = String(key.prefix { $0 != ":" })
        let labels = host.split(separator: ".")
        guard labels.count > 1, let tld = labels.last.map(String.init), !["arpa", "onion"].contains(tld),
            !PasswordStore.isIPAddress(host), PasswordStore.isPublicSuffix?(tld as CFString).boolValue == true
        else { return false }
        return PasswordStore.registrableDomain(host) != nil
    }

    /// the first decodable image wins and is cached, and saved unless private. each fetch has a
    /// session of its own through the profile's extension proxy: no connection, cookie or cache
    /// shared with another, and no request alive past 15 seconds
    private func fetch(key: String, page: PageIcons, profile: UUID, isPrivate: Bool) {
        let partition = Self.partition(profile, isPrivate: isPrivate)
        inFlight.insert(partition + "|" + key)
        asked[partition, default: [:]][key] = page
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 15
        if let proxy = ExtensionProxyBridge.shared.activeProxy(in: profile, isPrivate: isPrivate) {
            config.proxyConfigurations = [proxy.config]
        }
        let session = URLSession(configuration: config)
        let urls = Self.sources(for: key, declared: page, isPrivate: isPrivate)
        Task {
            defer {
                inFlight.remove(partition + "|" + key)
                session.finishTasksAndInvalidate()
            }
            for source in urls {
                let url = source == page.manifest ? await Self.manifestIcon(source, via: session) : source
                guard let url, let png = await Self.download(url, via: session), let image = NSImage(data: png)
                else { continue }
                // a fresh entry resamples the ring colour and tone from the new icon
                cache.setObject(Entry(image: image), forKey: key as NSString)
                knownMissing.remove(key)
                pendingPrefetches.removeValue(forKey: key)
                versions[key]?.value &+= 1
                if !isPrivate {
                    let destination = fileURL(for: key)
                    Self.diskQueue.async { try? png.write(to: destination, options: .atomic) }
                }
                return
            }
        }
    }

    nonisolated private static let maxBytes = 1 << 20
    /// the long side an icon is kept at, in pixels; the 64pt passwords tile draws it at about 82
    nonisolated private static let maxPixels = 128
    /// the longest side an icon may declare, in pixels: drawing it down decodes it whole first
    nonisolated private static let maxSourcePixels = 4096
    /// the only formats a site's icon is decoded from, in the app's own process
    nonisolated private static let rasterTypes = Set([UTType.png, .ico, .jpeg, .gif, .webP, .bmp].map(\.identifier))

    /// whether a response is a success; DuckDuckGo's placeholder for an unknown site comes with a 404
    nonisolated static func isServed(_ response: URLResponse) -> Bool {
        (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? true
    }

    /// collects a response body in chunks via `URLSessionTask.delegate` while enforcing `maxBytes`
    private nonisolated final class BodyCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct State {
            var task: URLSessionDataTask?
            var data = Data()
            var rejected = false
            var continuation: CheckedContinuation<Data?, Never>?
        }
        private let state = OSAllocatedUnfairLock(initialState: State())

        func collect(_ request: URLRequest, via session: URLSession) async -> Data? {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let task = session.dataTask(with: request)
                    task.delegate = self
                    let cancelNow = state.withLock { s -> Bool in
                        s.task = task
                        if s.rejected {
                            s.task = nil
                            continuation.resume(returning: nil)
                            return true
                        }
                        s.continuation = continuation
                        return false
                    }
                    if cancelNow {
                        task.cancel()
                    } else {
                        task.resume()
                    }
                }
            } onCancel: {
                let toCancel = state.withLock { s -> URLSessionDataTask? in
                    s.rejected = true
                    let task = s.task
                    s.task = nil
                    return task
                }
                toCancel?.cancel()
            }
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            let allow = state.withLock { s -> Bool in
                guard !s.rejected, FaviconStore.isServed(response), response.expectedContentLength <= maxBytes else {
                    s.rejected = true
                    return false
                }
                if response.expectedContentLength > 0 {
                    s.data.reserveCapacity(min(Int(response.expectedContentLength), maxBytes))
                }
                return true
            }
            completionHandler(allow ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            let ok = state.withLock { s -> Bool in
                guard !s.rejected, chunk.count <= maxBytes - s.data.count else {
                    s.rejected = true
                    s.data.removeAll(keepingCapacity: false)
                    return false
                }
                s.data.append(chunk)
                return true
            }
            if !ok { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let outcome = state.withLock { s -> (CheckedContinuation<Data?, Never>?, Data?) in
                let continuation = s.continuation
                s.continuation = nil
                s.task = nil
                if s.rejected || error != nil {
                    s.data.removeAll(keepingCapacity: false)
                    return (continuation, nil)
                }
                let data = s.data
                s.data.removeAll(keepingCapacity: false)
                return (continuation, data)
            }
            outcome.0?.resume(returning: outcome.1)
        }
    }

    /// the body at `url`; nil unless served, or past `maxBytes` or the session's deadline
    @concurrent
    private nonisolated static func body(_ url: URL, via session: URLSession) async -> Data? {
        var request = URLRequest(url: url)
        // some servers serve a degraded response (or 403) to an unknown agent
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent")
        return await BodyCollector().collect(request, via: session)
    }

    /// the best icon a web app manifest lists, resolved against the manifest's own URL
    @concurrent
    private nonisolated static func manifestIcon(_ url: URL, via session: URLSession) async -> URL? {
        struct Manifest: Decodable { let icons: [IconLink] }
        guard let data = await body(url, via: session),
            let manifest = try? JSONDecoder().decode(Manifest.self, from: data)
        else { return nil }
        return best(manifest.icons, relativeTo: url)
    }

    /// the icon at `url` as a PNG of at most `maxPixels` a side; nil when it isn't one of `rasterTypes`,
    /// declares more than `maxSourcePixels` a side, or `body` fails
    @concurrent
    private nonisolated static func download(_ url: URL, via session: URLSession) async -> Data? {
        guard let data = await body(url, via: session), let source = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(source) as String?, rasterTypes.contains(type),
            let image = NSImage(data: data), image.size.width > 0, image.size.height > 0
        else { return nil }
        let pixels = image.representations.map { max($0.pixelsWide, $0.pixelsHigh) }.max() ?? 0
        guard pixels <= maxSourcePixels else { return nil }
        let scale = CGFloat(pixels > 0 ? min(pixels, maxPixels) : maxPixels)
            / max(image.size.width, image.size.height)
        let rep = bitmap(
            of: image, width: max(1, Int(image.size.width * scale)), height: max(1, Int(image.size.height * scale)))
        return rep?.representation(using: .png, properties: [:])
    }

    // MARK: - Sampling

    /// premultiplied sRGB RGBA bytes of `image` at `dim x dim`, avoiding per-pixel `NSColor` allocations
    private static func sRGBPixels(of image: NSImage, dim: Int) -> [UInt8]? {
        let bytesPerRow = dim * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * dim)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                let space = CGColorSpace(name: CGColorSpace.sRGB),
                let ctx = CGContext(
                    data: base, width: dim, height: dim, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            image.draw(in: NSRect(x: 0, y: 0, width: dim, height: dim))
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        return ok ? pixels : nil
    }

    /// the icon's strongest hue, weighted by saturation × brightness and clamped to
    /// a legible ring tint; a monochrome icon gets its own average tone instead
    private static func dominantColor(of image: NSImage) -> Color {
        let dim = 24
        guard let pixels = sRGBPixels(of: image, dim: dim) else { return Color(white: 0.85) }

        let bins = 12
        var weight = [Double](repeating: 0, count: bins)
        var rSum = [Double](repeating: 0, count: bins)
        var gSum = [Double](repeating: 0, count: bins)
        var bSum = [Double](repeating: 0, count: bins)
        // average of every opaque pixel, grey and black included
        var allW = 0.0, allR = 0.0, allG = 0.0, allB = 0.0

        for idx in stride(from: 0, to: pixels.count, by: 4) {
            let a = pixels[idx + 3]
            guard a > 127 else { continue }
            let inv = 1.0 / Double(a)
            let r = min(1.0, Double(pixels[idx]) * inv)
            let g = min(1.0, Double(pixels[idx + 1]) * inv)
            let b = min(1.0, Double(pixels[idx + 2]) * inv)
            allW += 1
            allR += r
            allG += g
            allB += b
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let brightness = maxC
            let saturation = maxC > 0 ? delta / maxC : 0
            guard saturation > 0.18, brightness > 0.12 else { continue }  // skip grey/near-black
            var hue: Double
            if maxC == r {
                hue = (g - b) / delta
                if hue < 0 { hue += 6 }
            } else if maxC == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue /= 6
            let w = saturation * brightness  // favour vivid, bright pixels
            let i = max(0, min(bins - 1, Int(hue * Double(bins))))
            weight[i] += w
            rSum[i] += r * w
            gSum[i] += g * w
            bSum[i] += b * w
        }

        guard let i = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[i] > 0 else {
            // monochrome: its own tone, floored to stay visible
            guard allW > 0 else { return Color(white: 0.85) }  // fully transparent
            let mono = NSColor(srgbRed: allR / allW, green: allG / allW, blue: allB / allW, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            mono.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            return Color(hue: Double(h), saturation: Double(s), brightness: Double(max(b, 0.35)))
        }
        let w = weight[i]
        let base = NSColor(srgbRed: rSum[i] / w, green: gSum[i] / w, blue: bSum[i] / w, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(
            hue: Double(h),
            saturation: Double(min(max(s, 0.55), 0.9)),
            brightness: Double(max(b, 0.85)))
    }

    /// true when under one in twenty of the icon's opaque pixels would show on white,
    /// being neither dark nor coloured
    static func isLight(_ image: NSImage) -> Bool {
        let dim = 24
        guard let pixels = sRGBPixels(of: image, dim: dim) else { return false }
        var opaque = 0, ink = 0
        for idx in stride(from: 0, to: pixels.count, by: 4) {
            let a = pixels[idx + 3]
            guard a > 127 else { continue }
            let inv = 1.0 / Double(a)
            let r = min(1.0, Double(pixels[idx]) * inv)
            let g = min(1.0, Double(pixels[idx + 1]) * inv)
            let b = min(1.0, Double(pixels[idx + 2]) * inv)
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
            opaque += 1
            if maxC < 0.75 || saturation > 0.25 { ink += 1 }
        }
        return opaque > 0 && ink * 20 < opaque
    }

    /// the icon without its clear margin, so a tile drawn inside one can fill a frame; whole when fully clear
    static func cropped(_ image: NSImage) -> NSImage {
        let scale = CGFloat(maxPixels) / max(image.size.width, image.size.height, 1)
        let (width, height) = (max(1, Int(image.size.width * scale)), max(1, Int(image.size.height * scale)))
        guard let rep = bitmap(of: image, width: width, height: height), let data = rep.bitmapData,
            let whole = rep.cgImage
        else { return image }
        var (minX, minY, maxX, maxY) = (width, height, -1, -1)
        for y in 0..<height {
            for x in 0..<width where data[y * rep.bytesPerRow + x * 4 + 3] > 25 {
                (minX, minY, maxX, maxY) = (min(minX, x), min(minY, y), max(maxX, x), max(maxY, y))
            }
        }
        guard maxX >= minX, let cut = whole.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
        else { return image }
        return NSImage(cgImage: cut, size: NSSize(width: cut.width, height: cut.height))
    }

    /// whether the icon's own background spans the middle half of every edge, as a tile's does
    /// whatever its corner radius, and a glyph's doesn't
    static func isTile(_ image: NSImage) -> Bool {
        let dim = 24
        guard let pixels = sRGBPixels(of: image, dim: dim) else { return false }
        let edge = (dim / 4..<dim - dim / 4).flatMap { i in [(i, 0), (i, dim - 1), (0, i), (dim - 1, i)] }
        let opaque = edge.filter { pixels[($0.1 * dim + $0.0) * 4 + 3] > 127 }
        return opaque.count * 10 >= edge.count * 9
    }

    /// the average colour round a favicon's edge when its own background reaches the edge, else nil
    static func edgeColour(_ image: NSImage) -> NSColor? {
        let dim = 24
        guard let pixels = sRGBPixels(of: image, dim: dim) else { return nil }
        let ring = (0..<dim).flatMap { i in [(i, 0), (i, dim - 1), (0, i), (dim - 1, i)] }
        var count = 0, rSum = 0.0, gSum = 0.0, bSum = 0.0
        for (x, y) in ring {
            let idx = (y * dim + x) * 4
            let a = pixels[idx + 3]
            guard a > 127 else { continue }
            let inv = 1.0 / Double(a)
            count += 1
            rSum += min(1.0, Double(pixels[idx]) * inv)
            gSum += min(1.0, Double(pixels[idx + 1]) * inv)
            bSum += min(1.0, Double(pixels[idx + 2]) * inv)
        }
        // a rounded tile's corners may be clear; a round or free-standing logo touches the edge far less
        guard count * 10 >= ring.count * 7 else { return nil }
        let denom = Double(count)
        return NSColor(srgbRed: rSum / denom, green: gSum / denom, blue: bSum / denom, alpha: 1)
    }

    /// render an icon into an RGBA bitmap of the given pixel size
    private nonisolated static func bitmap(of image: NSImage, width: Int, height: Int) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}
