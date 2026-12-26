// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import WebKit

/// the scripts an extension registers through the `userScripts` shim. they run in the page's world when they
/// ask for it, else in one of the extension's own, where `chrome` is only the messaging `configureWorld`
/// allows, and that messaging is carried from here: to the extension pages listening on `onUserScriptMessage`, and
/// the extension's `tabs.sendMessage` back to the scripts
@MainActor
final class UserScriptWorld: NSObject, WKScriptMessageHandlerWithReply {
    /// one per running extension instance, keyed as `ExtensionAPIBridge.key`
    private static var running: [String: UserScriptWorld] = [:]
    private static let handlerName = "artemisUserScript"
    /// a port's end, either side's, while its page was locked away: told once its tab opens or is gone, its world
    /// stopped or not
    private static var untold: [Untold] = []
    private struct Untold {
        weak var page: WKWebView?
        weak var tab: BrowserTab?
        let tell: (WKWebView?) -> Void
    }
    private static let remove = NSSelectorFromString("_removeUserScript:")
    /// names a document the same in every world of its frame; compat.js's `frameKey` returns this expression
    static let frameKey =
        #"[performance.timeOrigin, (performance.getEntriesByType("navigation")[0] || {}).name, document.referrer].join("|")"#

    /// a script that opens with "use strict", after any comments. possessive, or a header of URLs backtracks for ever
    private static let strictDirective = #"^(?:\s|//.*+|/\*[\s\S]*?\*/)*+(['"])use strict\1"#

    private let key: String
    private let world: WKContentWorld
    private weak var context: WKWebExtensionContext?
    private var installed: [(controller: WKUserContentController, scripts: [WKUserScript])] = []
    /// the controllers carrying the message handler: each one the world installs to while messaging is on, kept
    /// with no script left so running pages still reach the extension, until `stop`
    private var handled: [WKUserContentController] = []
    /// `contentScripts.register` scripts, in the order they were registered and run; `install` leaves them be
    private var registered: [Registered] = []
    private struct Registered {
        let id: String, code: String, message: [String: Any]
        var placed: [(controller: WKUserContentController, script: WKUserScript)] = []
    }
    /// the sites every script here was built for, as `sites(of:)`
    private var granted: [String]
    /// the push ports of each instance's pages that have a user-script listener. a page says so once, whether a
    /// world is running or not
    private static var listening: [String: [WKWebExtension.MessagePort]] = [:]
    private var listeners: [WKWebExtension.MessagePort] { Self.listening[key] ?? [] }
    /// `silent`: the listening pages that have answered a message with nothing
    private var replies: [String: (reply: (String?) -> Void, silent: Int, page: WKWebView)] = [:]
    private var ports: [String: (webView: WKWebView, frame: WKFrameInfo)] = [:]
    /// ports their pages opened while locked away, by name, reaching the extension once `reopen` finds them open
    private var held: [String: String] = [:]
    /// ports whose connect is queued or under way; `close` takes them out, so the extension never keeps a port we ended
    private var connecting: Set<String> = []
    /// the documents with a script listening on `runtime.onMessage`, by frame key
    private var hearing: [String: WKFrameInfo] = [:]
    private var outbox = Task<Void, Never> {}

    private init(context: WKWebExtensionContext, key: String) {
        self.context = context
        self.key = key
        granted = Self.sites(of: context)
        world = .world(name: "Artemis.UserScripts." + context.uniqueIdentifier)
    }

    // MARK: - Lifecycle

    /// rebuild a running extension's world from its registry: when it loads, and after every change to either or to
    /// what it may do. without the permission only its `contentScripts.register` scripts run
    static func sync(_ context: WKWebExtensionContext, in profile: UUID) {
        let key = ExtensionAPIBridge.key(of: context, in: profile)
        if let world = running[key] {
            world.granted = sites(of: context)
            for index in world.registered.indices { world.place(index, for: context, in: profile) }
        }
        let allowed = ExtensionData.declares("userScripts", context)
        guard context.isLoaded, let world = running[key] ?? (allowed ? UserScriptWorld(context: context, key: key) : nil)
        else { return }
        running[key] = world
        world.install(context, from: allowed ? ExtensionData.userScriptFolder(of: context, in: profile)?.folder : nil, in: profile)
    }

    /// a running extension's scripts follow the sites it may reach
    static func regrant(_ context: WKWebExtensionContext, in profile: UUID) {
        guard let world = running[ExtensionAPIBridge.key(of: context, in: profile)],
            world.granted != sites(of: context)
        else { return }
        sync(context, in: profile)
    }

    private static func sites(of context: WKWebExtensionContext) -> [String] {
        context.currentPermissionMatchPatterns.map(\.string).sorted()
    }

    static func stop(_ key: String) {
        listening[key] = nil
        guard let world = running.removeValue(forKey: key) else { return }
        world.uninstall()
        for controller in world.handled { controller.removeScriptMessageHandler(forName: handlerName, contentWorld: world.world) }
        world.handled = []
        for (controller, script) in world.registered.flatMap(\.placed) { controller.perform(remove, with: script) }
        world.held = [:]
        world.drop()
    }

    private func install(_ context: WKWebExtensionContext, from folder: URL?, in profile: UUID) {
        uninstall()
        let registry = folder.flatMap { try? Data(contentsOf: $0.appendingPathComponent("registry.json")) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        let controllers = Self.controllers(for: context, in: profile)
        let messaging = (registry["world"] as? [String: Any])?["messaging"] as? Bool == true
        let handles = messaging ? controllers : []
        for controller in handled where !handles.contains(where: { $0 === controller }) {
            controller.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: world)
            cut(controller)
        }
        for controller in handles where !handled.contains(where: { $0 === controller }) {
            controller.addScriptMessageHandler(self, contentWorld: world, name: Self.handlerName)
        }
        handled = handles
        guard let folder, let entries = registry["scripts"] as? [String: [String: Any]] else { return }
        var scripts: [WKUserScript] = []
        for script in (registry["order"] as? [String] ?? entries.keys.sorted()).compactMap({ entries[$0] }) {
            for path in script["files"] as? [String] ?? [] {
                // only this profile's own files, whatever path the registry gives
                let file = folder.appendingPathComponent((path as NSString).lastPathComponent)
                guard let code = try? String(contentsOf: file, encoding: .utf8),
                    let made = Self.script(
                        code, script, granted: granted, in: script["world"] as? String == "MAIN" ? .page : world)
                else { continue }
                scripts.append(made)
            }
        }
        guard !scripts.isEmpty else { return }
        if messaging, let runtime = Self.script(
            Self.runtime(id: context.baseURL.host() ?? ""), ["runAt": "document_start", "allFrames": true],
            granted: granted, in: world)
        {
            scripts.insert(runtime, at: 0)
        }
        for controller in controllers {
            scripts.forEach(controller.addUserScript)
            installed.append((controller, scripts))
        }
    }

    /// Firefox's `contentScripts.register`: code behind the extension's host access, in the page's
    /// world or the extension's own, until unregistered or the extension stops
    static func contentScript(
        _ type: String, _ message: [String: Any], for context: WKWebExtensionContext, in profile: UUID
    ) -> [String: Any] {
        guard context.isLoaded, let id = message["id"] as? String else { return ["ok": false] }
        let key = ExtensionAPIBridge.key(of: context, in: profile)
        let world = running[key] ?? UserScriptWorld(context: context, key: key)
        running[key] = world
        if let old = world.registered.firstIndex(where: { $0.id == id }) {
            for (controller, script) in world.registered.remove(at: old).placed { controller.perform(remove, with: script) }
        }
        guard type == "contentScripts.register", let code = message["code"] as? String else { return ["ok": true] }
        regrant(context, in: profile)
        world.registered.append(Registered(id: id, code: code, message: message))
        guard world.place(world.registered.endIndex - 1, for: context, in: profile) else {
            world.registered.removeLast()
            return ["ok": false]
        }
        return ["ok": true]
    }

    /// puts a registered script on the pages the extension reaches now; false when it reaches none
    @discardableResult
    private func place(_ index: Int, for context: WKWebExtensionContext, in profile: UUID) -> Bool {
        let entry = registered[index]
        for (controller, script) in entry.placed { controller.perform(Self.remove, with: script) }
        registered[index].placed = []
        guard let script = Self.script(
            entry.code, entry.message, granted: granted, in: entry.message["world"] as? String == "MAIN" ? .page : world)
        else { return false }
        for controller in Self.controllers(for: context, in: profile) {
            controller.addUserScript(script)
            registered[index].placed.append((controller, script))
        }
        return true
    }

    /// the profile's page controllers the extension may add scripts to, incognito's only where it is allowed
    private static func controllers(for context: WKWebExtensionContext, in profile: UUID) -> [WKUserContentController] {
        [false, true].filter { !$0 || context.hasAccessToPrivateData }
            .map { SharedWebContent.userContentController(for: profile, isPrivate: $0) }.filter { $0.responds(to: remove) }
    }

    private func uninstall() {
        for (controller, scripts) in installed {
            for script in scripts { controller.perform(Self.remove, with: script) }
        }
        installed = []
    }

    /// `code` only on pages the extension's host access reaches, as WebKit's own include list, which no
    /// text in `code` can widen; the script's matches gate it inside that. nil without host access, as
    /// an empty include list is every page, and never a file page. WebKit's list has no `<all_urls>`
    static func script(_ code: String, _ script: [String: Any], granted: [String], in world: WKContentWorld)
        -> WKUserScript?
    {
        let include = granted.flatMap { $0 == "<all_urls>" ? ["*://*/*"] : [$0] }.filter { !$0.hasPrefix("file:") }
        guard !include.isEmpty else { return nil }
        var conditions: [String] = []
        if let matches = script["matches"] as? [String], !matches.isEmpty { conditions.append(PageNamespaceGate.anyMatch(matches)) }
        if let excluded = script["excludeMatches"] as? [String], !excluded.isEmpty {
            conditions.append("!" + PageNamespaceGate.anyMatch(excluded))
        }
        return unsafeBitCast(WKUserScript.self, to: UserScriptSPI.Type.self).init(
            source: conditions.isEmpty ? code : "if (\(conditions.joined(separator: " && "))) {\n\(code)\n}",
            injectionTime: script["runAt"] as? String == "document_start" ? .atDocumentStart : .atDocumentEnd,
            forMainFrameOnly: script["allFrames"] as? Bool != true, includeMatchPatternStrings: include,
            excludeMatchPatternStrings: nil, associatedURL: nil, contentWorld: world) as? WKUserScript
    }

    /// the world's whole `chrome`: `runtime.id` and the four messaging members Chrome gives a user script,
    /// messages sent as JSON text through the message handler. `onMessage` hears the extension's
    /// `tabs.sendMessage`; `onConnect` never fires
    private static func runtime(id: String) -> String {
        """
        (() => {
          const send = (body) => webkit.messageHandlers.\(handlerName).postMessage(body);
          const text = (message) => JSON.stringify(message === undefined ? null : message);
          const event = () => {
            const fns = new Set();
            return { addListener: (fn) => fns.add(fn), removeListener: (fn) => fns.delete(fn),
              hasListener: (fn) => fns.has(fn),
              fire: (...args) => [...fns].map((fn) => { try { return fn(...args); } catch (e) { console.error(e); } }) };
          };
          const ports = new Map();
          // ports a page going into the back-forward cache ended; they end in the page when it comes back
          const ended = [];
          const runtime = {
            id: "\(id)", onMessage: event(), onConnect: event(),
            sendMessage: (...args) => {
              const cb = typeof args[args.length - 1] === "function" ? args.pop() : null;
              const message = args.length > 1 && typeof args[0] === "string" ? args[1] : args[0];
              const sent = send({ type: "message", message: text(message) })
                .then((reply) => (typeof reply === "string" ? JSON.parse(reply) : undefined));
              if (!cb) return sent;
              sent.then(cb, () => cb());
            },
            connect: (...args) => {
              const info = args.find((arg) => arg && typeof arg === "object") || {};
              const id = Array.from(crypto.getRandomValues(new Uint32Array(4)), (n) => n.toString(36)).join("");
              const port = { name: info.name || "", onMessage: event(), onDisconnect: event(),
                postMessage: (message) => {
                  if (!ports.has(id)) throw new Error("Attempting to use a disconnected port object");
                  send({ type: "post", port: id, message: text(message) });
                },
                disconnect: () => { if (ports.delete(id)) send({ type: "disconnect", port: id }); } };
              ports.set(id, port);
              send({ type: "connect", port: id, name: port.name });
              return port;
            },
          };
          let listening = false;
          const hear = runtime.onMessage.addListener;
          runtime.onMessage.addListener = (fn) => {
            hear(fn);
            if (!listening) { listening = true; send({ type: "listen" }); }
          };
          if (window === window.top) send({ type: "start" });
          addEventListener("pageshow", (event) => {
            if (!event.persisted) return;
            for (const port of ended.splice(0)) port.onDisconnect.fire(port);
            if (listening) send({ type: "listen" });
          });
          Object.defineProperty(globalThis, "__artemisUserMessage", { value: (message) => new Promise((resolve) => {
            const respond = (reply) => resolve(text(reply));
            const waiting = runtime.onMessage.fire(JSON.parse(message), { id: runtime.id }, respond).filter((result) => {
              const later = !!result && typeof result.then === "function";
              if (later) result.then(respond, () => resolve(null));
              return later || result === true;
            });
            if (!waiting.length) resolve(null);
          }) });
          Object.defineProperty(globalThis, "__artemisUserPort", { value: (id, message, closed) => {
            const port = ports.get(id);
            if (!port) return;
            if (!closed) return port.onMessage.fire(JSON.parse(message), port);
            ports.delete(id);
            port.onDisconnect.fire(port);
          } });
          addEventListener("pagehide", (event) => {
            const gone = [...ports];
            ports.clear();
            if (event.persisted) ended.push(...gone.map(([, port]) => port));
            for (const [id] of gone) send({ type: "disconnect", port: id });
          });
          globalThis.chrome = globalThis.browser = { runtime };
        })();
        """
    }

    // MARK: - From the page

    /// called in the order the page posted, which a port's `connect` and its first `post` rely on
    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard let body = message.body as? [String: Any], let webView = message.webView else { return replyHandler(nil, nil) }
        let frame = message.frameInfo
        let port = body["port"] as? String ?? ""
        let text = body["message"] as? String
        switch body["type"] as? String {
        case "message":
            guard !Self.lockedAway(webView) else { break }
            let id = UUID().uuidString
            replies[id] = ({ replyHandler($0, nil) }, 0, webView)
            enqueue {
                guard let text, let sender = await self.describe(frame, in: webView),
                    await self.deliver(["event": "userScripts.message", "id": id, "message": text, "frame": sender], from: webView)
                else { return self.answer(id, nil) }
            }
            return
        case "connect":
            ports[port] = (webView, frame)
            let name = body["name"] as? String ?? ""
            if Self.lockedAway(webView) { held[port] = name } else { connect(port, name: name) }
        case "post":
            guard ports[port] != nil, held[port] == nil, let text, !Self.lockedAway(webView) else { break }
            enqueue { _ = await self.deliver(["event": "userScripts.port", "port": port, "message": text], from: webView) }
        case "start" where frame.isMainFrame:
            // a new main document ends every document its web view held
            for (id, open) in ports where open.webView === webView { ended(id) }
            enqueue { self.hearing = self.hearing.filter { $0.value.webView != nil && $0.value.webView !== webView } }
        case "listen":
            enqueue {
                guard let key = await self.describe(frame, in: webView)?["key"] as? String else { return }
                self.hearing[key] = frame
            }
        case "disconnect":
            ended(port)
        default:
            break
        }
        replyHandler(nil, nil)
    }

    /// events reach the extension in the order their pages sent them
    private func enqueue(_ work: @escaping () async -> Void) {
        let earlier = outbox
        outbox = Task {
            await earlier.value
            await work()
        }
    }

    /// what the shim finds the sender by, read in a world no page or user script can reach
    private func describe(_ frame: WKFrameInfo, in webView: WKWebView) async -> [String: Any]? {
        guard
            let found = try? await webView.evaluateJavaScript(
                "[\(Self.frameKey), location.href]", in: frame, contentWorld: .defaultClient) as? [String],
            found.count == 2
        else { return nil }
        return ["key": found[0], "url": found[1], "page": webView.url?.absoluteString ?? ""]
    }

    /// a page in a locked space and its extension's scripts reach each other in neither direction
    private static func lockedAway(_ webView: WKWebView) -> Bool { tab(of: webView)?.isLockedAway == true }

    /// a page put to sleep or closed stays its tab's until it is gone
    private static func tab(of page: WKWebView) -> BrowserTab? {
        BrowserWindows.shared.allManagers.lazy.compactMap { $0.tab(hosting: page) }.first ?? BrowserTab.tab(retiring: page)
    }

    /// false when no page is listening or `page` is locked away, the background having been started to listen if `waking`
    private func deliver(_ event: [String: Any], from page: WKWebView? = nil, waking: Bool = true) async -> Bool {
        let away = { page.map(Self.lockedAway) == true }
        if listeners.isEmpty, waking, !away() {
            context?.loadBackgroundContent { _ in }
            for _ in 0..<100 where listeners.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
        }
        guard !away() else { return false }
        for port in listeners { port.sendMessage(event, completionHandler: nil) }
        return !listeners.isEmpty
    }

    private func answer(_ id: String, _ reply: String?) {
        guard let waiting = replies.removeValue(forKey: id) else { return }
        waiting.reply(Self.lockedAway(waiting.page) ? nil : reply)
    }

    private func connect(_ port: String, name: String) {
        guard let (webView, frame) = ports[port] else { return }
        connecting.insert(port)
        enqueue {
            guard self.connecting.contains(port) else { return }
            if let sender = await self.describe(frame, in: webView),
                await self.deliver(["event": "userScripts.connect", "port": port, "name": name, "frame": sender], from: webView)
            {
                if self.connecting.remove(port) == nil {
                    _ = await self.deliver(["event": "userScripts.port", "port": port, "closed": true], waking: false)
                }
                return
            }
            self.connecting.remove(port)
            if Self.lockedAway(webView), self.ports[port] != nil { self.held[port] = name } else { self.close(port) }
        }
    }

    /// after an unlock: the held ports of pages no longer locked away reach their extension
    static func reopen() {
        for world in running.values {
            for (port, name) in world.held where world.ports[port].map({ !lockedAway($0.webView) }) == true {
                world.held[port] = nil
                world.connect(port, name: name)
            }
        }
        let ends = untold
        untold = ends.filter { $0.tab?.isLockedAway == true }
        for end in ends where end.tab?.isLockedAway != true { end.tell(end.page) }
    }

    private static func tellWhenOpen(_ page: WKWebView, _ tell: @escaping (WKWebView?) -> Void) {
        if let owner = tab(of: page), owner.isLockedAway {
            untold.append(Untold(page: page, tab: owner, tell: tell))
        } else {
            tell(page)
        }
    }

    /// the page's side of a port ended: its extension hears so once, when the page is open
    private func ended(_ id: String) {
        guard let page = ports.removeValue(forKey: id)?.webView, held.removeValue(forKey: id) == nil else { return }
        tellEnded(id, from: page)
    }

    private func tellEnded(_ id: String, from page: WKWebView) {
        Self.tellWhenOpen(page) { [weak self] _ in
            self?.enqueue { _ = await self?.deliver(["event": "userScripts.port", "port": id, "closed": true], waking: false) }
        }
    }

    /// `controller`'s pages lost messaging: their ports end both ways, and their waiting replies end
    private func cut(_ controller: WKUserContentController) {
        let on = { (page: WKWebView?) in page?.configuration.userContentController === controller }
        for (id, waiting) in replies where on(waiting.page) { answer(id, nil) }
        for (id, open) in ports where on(open.webView) {
            // one still connecting is told by its own connect, or never heard of
            if held[id] == nil, !connecting.contains(id) { tellEnded(id, from: open.webView) }
            close(id)
        }
    }

    /// `page`'s web content process ended, and with it every port of its documents
    static func processEnded(_ page: WKWebView) {
        for world in running.values {
            for (id, port) in world.ports where port.webView === page { world.ended(id) }
        }
    }

    #if ARTEMIS_LAB
    static func holdsPorts(of page: WKWebView) -> Bool { running.values.contains { $0.ports.values.contains { $0.webView === page } } }
    #endif

    private func close(_ id: String) {
        held.removeValue(forKey: id)
        connecting.remove(id)
        guard let port = ports.removeValue(forKey: id) else { return }
        Self.tellWhenOpen(port.webView) { [world, frame = port.frame] page in
            page?.callAsyncJavaScript("__artemisUserPort(id, null, true)", arguments: ["id": id], in: frame, in: world)
        }
    }

    // MARK: - From the extension

    /// a page of the extension with a user-script listener, heard on its push port
    static func listen(on port: WKWebExtension.MessagePort, for key: String) {
        guard listening[key]?.contains(where: { $0 === port }) != true else { return }
        listening[key, default: []].append(port)
    }

    static func stopped(_ port: WKWebExtension.MessagePort, for key: String) {
        listening[key]?.removeAll { $0 === port }
        if let world = running[key], world.listeners.isEmpty { world.drop() }
    }

    /// nothing is listening: every waiting reply is empty and every port closes
    private func drop() {
        for id in Array(replies.keys) { answer(id, nil) }
        for id in Array(ports.keys) where held[id] == nil { close(id) }
    }

    /// the shim's replies, port traffic, `tabs.sendMessage` and `userScripts.execute`
    static func handle(
        _ type: String, _ message: [String: Any], for context: WKWebExtensionContext, in profile: UUID
    ) async -> [String: Any] {
        guard let world = running[ExtensionAPIBridge.key(of: context, in: profile)] else { return ["ok": false] }
        let id = message["port"] as? String ?? message["id"] as? String ?? ""
        switch type {
        case "userScripts.reply":
            if let text = message["message"] as? String {
                world.answer(id, text)
            } else if let silent = world.replies[id]?.silent {
                world.replies[id]?.silent = silent + 1
                if silent + 1 >= world.listeners.count { world.answer(id, nil) }
            }
        case "userScripts.port" where message["closed"] as? Bool == true:
            world.close(id)
        case "userScripts.port":
            guard let port = world.ports[id], let text = message["message"] as? String, !lockedAway(port.webView) else { break }
            port.webView.callAsyncJavaScript(
                "__artemisUserPort(id, message, false)", arguments: ["id": id, "message": text], in: port.frame,
                in: world.world)
        case "userScripts.tabMessage":
            return await world.tell(message)
        default:
            return await world.run(message, for: context, in: profile)
        }
        return ["ok": true]
    }

    private func messages(_ page: WKWebView) -> Bool { handled.contains { $0 === page.configuration.userContentController } }

    /// `tabs.sendMessage` for the scripts of the documents `keys` names: whether any listens there, and the
    /// first answer. with no keys, whether any listens anywhere
    private func tell(_ message: [String: Any]) async -> [String: Any] {
        guard let keys = message["keys"] as? [String], let text = message["message"] as? String else {
            return ["ok": true, "heard": hearing.values.contains { $0.webView.map(messages) == true }]
        }
        let frames: [(WKWebView, WKFrameInfo)] = keys.compactMap { key in
            hearing[key].flatMap { frame in frame.webView.flatMap { Self.lockedAway($0) || !messages($0) ? nil : ($0, frame) } }
        }
        guard !frames.isEmpty else { return ["ok": true, "heard": false] }
        let replies = AsyncStream<(Int, String?)> { replies in
            for (index, (webView, frame)) in frames.enumerated() {
                webView.callAsyncJavaScript(
                    "return typeof __artemisUserMessage === 'function' ? __artemisUserMessage(message) : null",
                    arguments: ["message": text], in: frame, in: world
                ) { replies.yield((index, (try? $0.get()) as? String)) }
            }
        }
        var left = frames.count
        for await (index, reply) in replies {
            left -= 1
            // a page locked away since it was asked keeps its answer
            if let reply, !Self.lockedAway(frames[index].0) { return ["ok": true, "heard": true, "reply": reply] }
            if left == 0 { break }
        }
        return ["ok": true, "heard": true]
    }

    /// `userScripts.execute`: the code runs in the main frame of the tab showing a document `keys` names, and
    /// stops with an error once the tab shows another document or is out of the extension's reach
    private func run(
        _ message: [String: Any], for context: WKWebExtensionContext, in profile: UUID
    ) async -> [String: Any] {
        guard let keys = message["keys"] as? [String], let code = message["code"] as? [String] else { return ["ok": false] }
        let reachable = { (tab: BrowserTab) in
            !tab.isHibernated && !tab.isLockedAway && (!tab.isPrivate || context.hasAccessToPrivateData)
                && tab.url.map { context.hasAccess(to: $0, in: tab) } == true
        }
        let tabs = BrowserWindows.shared.allManagers.flatMap(\.allTabs).filter {
            ProfileStore.proxyProfile(of: $0.dataStore) == profile
        }
        for tab in tabs where reachable(tab) {
            guard let key = try? await tab.webView.evaluateJavaScript(Self.frameKey, contentWorld: .defaultClient) as? String,
                keys.contains(key), let quoted = try? JSONEncoder().encode(key)
            else { continue }
            // part of each source's own evaluation: the page can change between any two
            let moved = "artemis-document-changed"
            let check = "if (\(Self.frameKey) !== \(String(decoding: quoted, as: UTF8.self))) throw '\(moved)'; "
            var result: Any = NSNull()
            for source in code {
                guard reachable(tab) else { return ["ok": false] }
                let strict = source.range(of: Self.strictDirective, options: .regularExpression) != nil
                do {
                    let value = try await tab.webView.evaluateJavaScript(
                        (strict ? "'use strict'; " : "") + check + source, contentWorld: world)
                    result = value.flatMap { JSONSerialization.isValidJSONObject([$0]) ? $0 : nil } ?? NSNull()
                } catch let error as WKError
                    where error.code == .javaScriptResultTypeIsUnsupported || error.code == .javaScriptExceptionOccurred
                    && error.userInfo["WKJavaScriptExceptionMessage"] as? String != moved
                {
                    result = NSNull()
                } catch {
                    return ["ok": false]
                }
            }
            return tab.isLockedAway ? ["ok": false] : ["ok": true, "result": result]
        }
        return ["ok": false]
    }
}
