// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import CoreImage.CIFilterBuiltins
import WebKit

/// developer mode: on a local dev server's page, or a site it was turned on for, the toolbar row shows with
/// developer items. the console scripts are matched by host inside WebKit: no other host's page runs them
@Observable
final class DevMode: NSObject, WKScriptMessageHandler {
    static let enabledKey = "developerBar"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    private static let logLimit = 500
    private static let onKey = "developerBarHosts", offKey = "developerBarHostsOff"
    /// hosts it was turned on for, and local hosts it was turned off for
    private var onHosts = Set(UserDefaults.standard.stringArray(forKey: DevMode.onKey) ?? [])
    private var offHosts = Set(UserDefaults.standard.stringArray(forKey: DevMode.offKey) ?? [])

    private static let shared = DevMode()
    private static let world = WKContentWorld.world(name: "Artemis.DevMode")
    private static let messageName = "artemisDevConsole"
    /// the page-world script's event to the relay; a fresh name each launch
    private static let relayEvent = "artemis-dev-\(UUID().uuidString)"
    /// the scripts each host's pages start with
    private static var armed: [String: [WKUserScript]] = [:]
    /// controllers made later get the handler and every armed host's scripts
    private static let installs: Void = SharedWebContent.everywhere { controller in
        controller.add(shared, contentWorld: world, name: messageName)
        armed.values.joined().forEach(controller.addUserScript)
    }

    struct Entry: Identifiable, Equatable {
        let id: Int
        let isError: Bool
        /// a fetch, XHR or element load that failed; always an error
        let isRequest: Bool
        let text: String
        /// `file:line`, or the tag of an element whose resource failed
        let source: String
        var count = 1
    }

    static let viewportRange: ClosedRange<CGFloat> = 120...3840
    /// the viewport last set on any tab, which ⌃⌘R goes back to
    static var lastViewport = CGSize(width: 390, height: 844)

    static func toggleViewport(for tab: BrowserTab) {
        tab.devViewport = tab.devViewport == nil ? lastViewport : nil
    }

    enum Panel { case console, size, scheme, phone }

    /// this Mac's IPv4 address on its first wired or Wi-Fi interface that is up
    static var lanAddress: String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap(\.?.pointee) {
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), String(cString: entry.ifa_name).hasPrefix("en"),
                Int32(entry.ifa_flags) & IFF_UP != 0
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }

    /// `url` as another device on the network reaches it: a loopback host becomes `address`
    static func lanURL(for url: URL?, address: String?) -> URL? {
        guard let url, let host = url.host()?.lowercased(), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        guard isLoopback(host) else { return url }
        guard let address else { return nil }
        parts.host = address
        return parts.url
    }

    static func code(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }

    /// "390 × 844", and the scale once it is drawn smaller
    static func readout(_ viewport: CGSize, scale: CGFloat) -> String {
        "\(Int(viewport.width)) × \(Int(viewport.height))" + (scale < 0.995 ? " · \(Int((scale * 100).rounded()))%" : "")
    }

    /// `_WKInspector`: answers `isVisible`, `showConsole`, `showResources`, `toggleElementSelection`
    static func inspector(of webView: WKWebView) -> NSObject? {
        webView.responds(to: NSSelectorFromString("_inspector")) ? webView.value(forKey: "_inspector") as? NSObject : nil
    }

    /// loopback, `*.localhost`, `*.local`, or a private-network address that names a port
    static func isLocal(_ url: URL?) -> Bool {
        guard let url, url.scheme == "http" || url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        if isLoopback(host) || host.hasSuffix(".local") { return true }
        guard url.port != nil, let ip = ipv4(host) else { return false }
        return ip[0] == 10 || ip[0] == 172 && (16...31).contains(ip[1]) || ip[0] == 192 && ip[1] == 168
    }

    private static func isLoopback(_ host: String) -> Bool {
        host == "localhost" || host == "::1" || host == "[::1]" || host.hasSuffix(".localhost") || ipv4(host)?.first == 127
    }

    private static func ipv4(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        return parts.count == 4 && host.count(where: { $0 == "." }) == 3 ? parts : nil
    }

    static func isOn(_ url: URL?) -> Bool {
        guard isEnabled, let url, url.scheme == "http" || url.scheme == "https", let host = url.host()?.lowercased()
        else { return false }
        return isLocal(url) ? !shared.offHosts.contains(host) : shared.onHosts.contains(host)
    }

    /// keeps `isDevPage` true to the tab's address, written only when it changes
    static func mark(_ tab: BrowserTab) {
        let on = tab.loadError == nil && isOn(tab.url)
        if tab.isDevPage != on { tab.isDevPage = on }
        if !on, tab.devOpen != nil { tab.devOpen = nil }
    }

    private static func markAll() { BrowserWindows.shared.allManagers.flatMap(\.allTabs).forEach(mark) }

    /// flips developer mode for the page's host and reloads it, since a document keeps the scripts it started with
    static func toggle(for tab: BrowserTab) {
        // incognito keeps no list of sites
        guard isEnabled, !tab.isPrivate, let url = tab.url, let host = url.host()?.lowercased() else { return }
        let on = !isOn(url)
        if isLocal(url) {
            if on { shared.offHosts.remove(host) } else { shared.offHosts.insert(host) }
            UserDefaults.standard.set(shared.offHosts.sorted(), forKey: offKey)
        } else {
            if on { shared.onHosts.insert(host) } else { shared.onHosts.remove(host) }
            UserDefaults.standard.set(shared.onHosts.sorted(), forKey: onKey)
        }
        if !on { disarm(host) }
        tab.endDeveloperState()
        markAll()
        tab.reload()
    }

    /// call before a main-frame navigation to `url` is allowed, so its document starts with the scripts
    static func arm(_ url: URL) {
        guard isOn(url), let host = url.host()?.lowercased(), armed[host] == nil else { return }
        _ = installs
        // a match pattern has no port: every port of the host matches
        let include = ["*://\(host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host)/*"]
        let scripts = [(pageSource, WKContentWorld.page), (relaySource, world)].map { source, world in
            unsafeBitCast(WKUserScript.self, to: UserScriptSPI.Type.self).init(
                source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true,
                includeMatchPatternStrings: include, excludeMatchPatternStrings: nil, associatedURL: nil,
                contentWorld: world) as! WKUserScript
        }
        armed[host] = scripts
        for controller in SharedWebContent.all { scripts.forEach(controller.addUserScript) }
    }

    /// the Settings switch moved; off, no host keeps its scripts and no page its width or log
    static func enabledChanged() {
        if !isEnabled {
            armed.keys.forEach(disarm)
            BrowserWindows.shared.allManagers.flatMap(\.allTabs).forEach { $0.endDeveloperState() }
        }
        markAll()
    }

    private static func disarm(_ host: String) {
        for script in armed.removeValue(forKey: host) ?? [] {
            for controller in SharedWebContent.all { controller.perform(NSSelectorFromString("_removeUserScript:"), with: script) }
        }
    }

    /// the body is a JSON batch of `[level, text, source]`, level `error`, `warn` or `request`, or a number when a document starts
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let tab = (message.webView as? ArtemisWebView)?.owningTab else { return }
        guard let batch = message.body as? String else {
            if !tab.devKeepsLog { tab.devLog = [] }
            return tab.devToast = nil
        }
        guard Self.isOn(tab.url), let rows = try? JSONSerialization.jsonObject(with: Data(batch.utf8)) as? [[String]] else { return }
        var log = tab.devLog
        for row in rows where row.count == 3 {
            let isError = row[0] != "warn", isRequest = row[0] == "request"
            if let last = log.last, last.isError == isError, last.isRequest == isRequest, last.text == row[1], last.source == row[2] {
                log[log.count - 1].count += 1
            } else {
                log.append(Entry(id: (log.last?.id ?? 0) + 1, isError: isError, isRequest: isRequest, text: row[1], source: row[2]))
            }
        }
        log.removeFirst(max(0, log.count - Self.logLimit))
        tab.devLog = log
        if tab.devOpen != .console, rows.contains(where: { $0.first != "warn" }) { tab.devToast = log.last(where: \.isError) }
    }

    /// the eight widths the page's own media queries name most, in css px, ascending; em counts as 16 px
    static func breakpoints(of tab: BrowserTab) async -> [Int] {
        (try? await tab.webView.evaluateJavaScript(breakpointSource, contentWorld: world)) as? [Int] ?? []
    }

    private static let breakpointSource = """
        (function(){
          var found = {}, length = /(?:(?:min|max)-width\\s*:|width\\s*[<>]=?)\\s*([\\d.]+)(px|r?em)|([\\d.]+)(px|r?em)\\s*[<>]=?\\s*(?=width)/g;
          function walk(rules){
            for (var i = 0; i < rules.length; i++) {
              var rule = rules[i], media = rule.media && rule.media.mediaText, m;
              length.lastIndex = 0;
              while (media && (m = length.exec(media))) {
                var w = Math.round((m[1] || m[3]) * ((m[2] || m[4]) === 'px' ? 1 : 16));
                found[w] = (found[w] || 0) + 1;
              }
              try { walk(rule.cssRules || (rule.styleSheet && rule.styleSheet.cssRules) || []); } catch (e) {}
            }
          }
          for (var i = 0; i < document.styleSheets.length; i++) { try { walk(document.styleSheets[i].cssRules); } catch (e) {} }
          var widths = Object.keys(found).map(Number)
            .filter(function(w){ return w >= \(Int(viewportRange.lowerBound)) && w <= \(Int(viewportRange.upperBound)); })
            .sort(function(a, b){ return a - b; });
          // max-width: 639px and min-width: 640px are one breakpoint
          widths = widths.filter(function(w){ if (!found[w + 1]) return true; found[w + 1] += found[w]; return false; });
          return widths.sort(function(a, b){ return found[b] - found[a] || a - b; }).slice(0, 8).sort(function(a, b){ return a - b; });
        })()
        """

    /// what the console panel copies
    static func transcript(_ log: [Entry]) -> String {
        log.map { entry in
            let head = (entry.isError ? "error" : "warning") + (entry.count > 1 ? " ×\(entry.count)" : "")
            return "[\(head)] \(entry.text)" + (entry.source.isEmpty ? "" : " (\(entry.source))")
        }.joined(separator: "\n")
    }

    enum Filter: Hashable { case all, errors, warnings, requests }

    static func rows(_ log: [Entry], _ filter: Filter, matching query: String) -> [Entry] {
        log.filter { entry in
            let kind = switch filter {
            case .all: true
            case .errors: entry.isError && !entry.isRequest
            case .warnings: !entry.isError
            case .requests: entry.isRequest
            }
            return kind && (query.isEmpty || entry.text.localizedCaseInsensitiveContains(query) || entry.source.localizedCaseInsensitiveContains(query))
        }
    }

    private static let relaySource = """
        (function(){
          var handler = window.webkit.messageHandlers.\(messageName);
          handler.postMessage(0);
          document.addEventListener('\(relayEvent)', function(e){ handler.postMessage(e.detail); });
          addEventListener('pageshow', function(e){ if (e.persisted) handler.postMessage(0); });
        })();
        """

    private static let pageSource = """
        (function(){
          var queue = [], timer = 0, full = 0, doc = document, send = doc.dispatchEvent, Ev = CustomEvent,
              json = JSON.stringify, later = setTimeout;
          function flush(){
            timer = 0;
            var batch = queue;
            queue = [];
            send.call(doc, new Ev('\(relayEvent)', { detail: json(batch) }));
          }
          function add(level, text, source){
            if (queue.length >= 100) return void (full = 1);
            queue.push([level, String(text).slice(0, 4000), source || '']);
            // a batch that overflowed holds the next one back 250 ms
            if (!timer) timer = later(flush, full ? 250 : 50), full = 0;
          }
          function show(v){
            if (typeof v === 'string') return v;
            if (v instanceof Error) return v.name + ': ' + v.message;
            try { var s = json(v); if (typeof s === 'string') return s; } catch (e) {}
            try { return String(v); } catch (e) { return '[object]'; }
          }
          function place(url, line){
            if (!url) return '';
            var name = String(url).split(/[?#]/)[0].split('/').pop() || location.host;
            return line ? name + ':' + line : name;
          }
          function caller(){
            var m = /(?:^|@)([^@]*):(\\d+):\\d+$/.exec((new Error().stack || '').split('\\n')[2] || '');
            return m ? place(m[1], m[2]) : '';
          }
          ['error', 'warn'].forEach(function(level){
            var real = console[level];
            console[level] = function(){
              if (queue.length < 100) try { add(level, [].map.call(arguments, show).join(' '), caller()); } catch (e) {} else full = 1;
              return real.apply(this, arguments);
            };
          });
          addEventListener('error', function(e){
            var t = e.target;
            if (t && t !== window && t.nodeType === 1) {
              var url = t.src || t.href;
              if (url) add('request', 'Failed to load ' + url, t.localName);
            } else {
              add('error', e.message || 'Script error', place(e.filename, e.lineno));
            }
          }, true);
          var realFetch = window.fetch, open = XMLHttpRequest.prototype.open;
          if (realFetch) window.fetch = function(input, init){
            var url = (input && input.url) || String(input), method = (init && init.method) || (input && input.method) || 'GET';
            var reply = realFetch.apply(this, arguments);
            reply.then(function(r){
              if (r.status >= 400) add('request', method + ' ' + url + ' ' + r.status, 'fetch');
            }, function(e){
              if (!e || e.name !== 'AbortError') add('request', method + ' ' + url + ' failed', 'fetch');
            });
            return reply;
          };
          XMLHttpRequest.prototype.open = function(method, url){
            var xhr = this;
            xhr.addEventListener('error', function(){ add('request', method + ' ' + url + ' failed', 'xhr'); });
            xhr.addEventListener('load', function(){ if (xhr.status >= 400) add('request', method + ' ' + url + ' ' + xhr.status, 'xhr'); });
            return open.apply(xhr, arguments);
          };
          addEventListener('unhandledrejection', function(e){
            add('error', 'Unhandled rejection: ' + show(e.reason), '');
          });
        })();
        //# sourceURL=artemis-developer-bar.js
        """
}
