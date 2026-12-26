// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ImageIO
import Network
import Observation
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
    /// the icons a page declared while its key's fetch was in flight; they replace that fetch
    private var next: [String: PageIcons] = [:]
    /// per partition, host → the page icons last asked for this session. whether a site is asked depends
    /// on its own partition alone, so a request it sees or misses tells it nothing of another profile or incognito
    private var asked: [String: [String: PageIcons]] = [:]
    /// hosts already missed on disk, so a render never repeats a failing
    /// synchronous file read; cleared when the host's icon lands
    private var knownMissing: Set<String> = []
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
    /// the files that couldn't be deleted
    @discardableResult
    func removeIcons(since: Date) -> [URL] {
        asked = [:]
        let dir = dir
        // after any icon write already queued, so none lands once the clear returns
        return Self.diskQueue.sync {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            return files.filter { file in
                let written = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                return (written ?? .now) >= since && (try? FileManager.default.removeItem(at: file)) == nil
            }
        }
    }

    // the cached entry for a key, warming memory from disk; nil when there's no icon
    private func entry(for key: String) -> Entry? {
        if let entry = cache.object(forKey: key as NSString) { return entry }
        if knownMissing.contains(key) { return nil }
        #if ARTEMIS_LAB
            Bench.markOnce("favicon: first disk read"); defer { Bench.markOnce("favicon: first disk read done") }
        #endif
        if let image = NSImage(contentsOf: fileURL(for: key)) {
            let entry = Entry(image: image)
            cache.setObject(entry, forKey: key as NSString)
            return entry
        }
        knownMissing.insert(key)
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
        guard let host, !host.isEmpty, isPrivate || icon(for: host) == nil else { return }
        let key = Self.key(for: host)
        let partition = Self.partition(profile, isPrivate: isPrivate)
        if inFlight.contains(partition + "|" + key) || asked[partition]?[key] != nil { return }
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
    /// unsized ones after sized, a size below 1 counting as none; a vector or maskable icon is never picked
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
                .compactMap { $0.split(separator: "x").first.flatMap { Int($0) } }.filter { $0 > 0 }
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
        if inFlight.contains(partition + "|" + key) {
            if !page.isEmpty { next[partition + "|" + key] = page }
            return
        }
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
        next = next.filter { !$0.key.hasPrefix("private:") }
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
                if let later = next.removeValue(forKey: partition + "|" + key) {
                    update(host: key, declared: later, profile: profile, isPrivate: isPrivate)
                }
            }
            for source in urls {
                let url = source == page.manifest ? await Self.manifestIcon(source, via: session) : source
                let png = if let url { await Self.download(url, via: session) } else { Data?.none }
                if let later = next[partition + "|" + key], later != page { return }
                guard let png, let image = NSImage(data: png) else { continue }
                // a fresh entry resamples the ring colour and tone from the new icon
                cache.setObject(Entry(image: image), forKey: key as NSString)
                knownMissing.remove(key)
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

    /// the body at `url`; nil unless served, or past `maxBytes` or the session's deadline
    @concurrent
    private nonisolated static func body(_ url: URL, via session: URLSession) async -> Data? {
        var request = URLRequest(url: url)
        // some servers serve a degraded response (or 403) to an unknown agent
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent")
        return try? await session.data(for: request, cap: maxBytes, accepts: isServed).0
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

    /// the icon's strongest hue, weighted by saturation × brightness and clamped to
    /// a legible ring tint; a monochrome icon gets its own average tone instead
    static func dominantColor(of image: NSImage) -> Color {
        let dim = 24
        guard let rep = bitmap(of: image, width: dim, height: dim), let data = rep.bitmapData
        else { return Color(white: 0.85) }

        let bins = 12
        var weight = [Double](repeating: 0, count: bins)
        var rSum = [Double](repeating: 0, count: bins)
        var gSum = [Double](repeating: 0, count: bins)
        var bSum = [Double](repeating: 0, count: bins)
        // average of every opaque pixel, grey and black included
        var allW = 0.0, allR = 0.0, allG = 0.0, allB = 0.0

        for y in 0..<dim {
            for x in 0..<dim {
                let p = y * rep.bytesPerRow + x * 4
                let a = Double(data[p + 3])
                guard a > 127 else { continue }
                // premultiplied bytes
                let (r, g, b) = (Double(data[p]) / a, Double(data[p + 1]) / a, Double(data[p + 2]) / a)
                allW += 1
                allR += r
                allG += g
                allB += b
                let high = max(r, g, b), spread = high - min(r, g, b)
                guard spread > 0.18 * high, high > 0.12 else { continue }  // skip grey/near-black
                let sixth = high == r ? (g - b) / spread : high == g ? (b - r) / spread + 2 : (r - g) / spread + 4
                let i = min(bins - 1, Int((sixth < 0 ? sixth + 6 : sixth) / 6 * Double(bins)))
                // saturation × brightness: favour vivid, bright pixels
                weight[i] += spread
                rSum[i] += r * spread
                gSum[i] += g * spread
                bSum[i] += b * spread
            }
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
        guard let rep = bitmap(of: image, width: dim, height: dim), let data = rep.bitmapData else { return false }
        var opaque = 0, ink = 0
        for y in 0..<dim {
            for x in 0..<dim {
                let i = y * rep.bytesPerRow + x * 4
                let (r, g, b, a) = (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]), Int(data[i + 3]))
                guard a > 127 else { continue }
                opaque += 1
                let (hi, lo) = (max(r, g, b), min(r, g, b))
                // premultiplied bytes: brightness hi/a under 0.75, or saturation (hi − lo)/hi over 0.25
                if 4 * hi < 3 * a || 4 * (hi - lo) > hi { ink += 1 }
            }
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
        guard let rep = bitmap(of: image, width: dim, height: dim), let data = rep.bitmapData else { return false }
        let edge = (dim / 4..<dim - dim / 4).flatMap { i in [(i, 0), (i, dim - 1), (0, i), (dim - 1, i)] }
        let opaque = edge.filter { data[$0.1 * rep.bytesPerRow + $0.0 * 4 + 3] > 127 }
        return opaque.count * 10 >= edge.count * 9
    }

    /// the average colour round a favicon's edge when its own background reaches the edge, else nil
    static func edgeColour(_ image: NSImage) -> NSColor? {
        let dim = 24
        guard let rep = bitmap(of: image, width: dim, height: dim) else { return nil }
        let ring = (0..<dim).flatMap { i in [(i, 0), (i, dim - 1), (0, i), (dim - 1, i)] }
        let opaque = ring.compactMap { rep.colorAt(x: $0.0, y: $0.1) }.filter { $0.alphaComponent > 0.5 }
            .compactMap { $0.usingColorSpace(.sRGB) }
        // a rounded tile's corners may be clear; a round or free-standing logo touches the edge far less
        guard opaque.count * 10 >= ring.count * 7 else { return nil }
        let mean = { (part: KeyPath<NSColor, CGFloat>) in opaque.map { $0[keyPath: part] }.reduce(0, +) / CGFloat(opaque.count) }
        return NSColor(srgbRed: mean(\.redComponent), green: mean(\.greenComponent), blue: mean(\.blueComponent), alpha: 1)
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
