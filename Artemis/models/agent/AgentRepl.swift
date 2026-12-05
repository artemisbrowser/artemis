// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import Foundation
import JavaScriptCore
import UniformTypeIdentifiers
import WebKit

/// result of one `repl` execution: formatted text plus any images passed to `display()`
nonisolated struct AgentReplOutput: Sendable {
    let text: String
    let images: [(data: String, mimeType: String)]
    let isError: Bool
}

/// unified case-insensitive path allow/block rules shared by REPL `fs`, uploads, downloads, screenshots and PDFs
nonisolated enum AgentPathPolicy {
    private static let sensitiveSegments = [
        "/.ssh", "/.aws", "/.gnupg", "/.kube", "/library/keychains", "/library/cookies",
        "/library/mail", "/library/messages",
    ]

    static func resolve(_ raw: String, relativeTo base: URL? = nil) -> URL {
        let expanded = NSString(string: raw).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        if let base {
            return base.appendingPathComponent(expanded).standardizedFileURL
        }
        return URL(fileURLWithPath: expanded).standardizedFileURL
    }

    private static func normalizedRealPath(of url: URL) -> String {
        // resolve symlinks on the deepest existing ancestor so non-existent leaf writes can't escape
        var probe = url.standardizedFileURL
        var tail: [String] = []
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            tail.append(probe.lastPathComponent)
            probe = parent
        }
        var resolved = probe.resolvingSymlinksInPath()
        for component in tail.reversed() {
            resolved.appendPathComponent(component)
        }
        var path = resolved.standardizedFileURL.path.lowercased()
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    static func isSensitivePath(_ url: URL) -> Bool {
        let real = normalizedRealPath(of: url)
        let appDir = normalizedRealPath(of: AppStorageLocation.directory)
        if real == appDir || real.hasPrefix(appDir + "/") { return true }
        for seg in sensitiveSegments {
            if real == seg || real.hasSuffix(seg) || real.contains(seg + "/") {
                return true
            }
        }
        return false
    }

    static func safeReadURL(_ raw: String, relativeTo base: URL? = nil) -> URL? {
        let url = resolve(raw, relativeTo: base)
        guard !isSensitivePath(url) else { return nil }
        return url
    }

    static func safeWriteURL(_ raw: String, extraRoots: [URL] = [], relativeTo base: URL? = nil) -> URL? {
        let url = resolve(raw, relativeTo: base)
        guard !isSensitivePath(url) else { return nil }
        let real = normalizedRealPath(of: url)
        var roots = extraRoots.map(normalizedRealPath(of:))
        roots.append(normalizedRealPath(of: FileManager.default.temporaryDirectory))
        roots.append("/tmp")
        roots.append("/private/tmp")
        if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            roots.append(normalizedRealPath(of: downloads))
        }
        guard roots.contains(where: { real == $0 || real.hasPrefix($0 + "/") }) else { return nil }
        return url
    }
}

/// persistent in-process JavaScriptCore session backing the `repl` MCP tool and `Artemis repl` CLI
final class AgentReplSession {
    let id: String
    private(set) weak var activeSession: AgentSession?
    private var isRunning = false
    private let runtime: ReplRuntime

    init(
        id: String = UUID().uuidString,
        bridge: @escaping @Sendable (String, String) async throws -> String,
        cookieFetcher: @escaping @Sendable (URL, String?) async -> [String: String]
    ) {
        self.id = id
        self.runtime = ReplRuntime(sessionID: id, bridge: bridge, cookieFetcher: cookieFetcher)
    }

    func execute(
        title: String, code: String, for session: AgentSession, timeoutSeconds: Double = 120
    ) async -> AgentReplOutput {
        guard !isRunning else {
            return AgentReplOutput(
                text: "Another repl call is still running in this session; wait for it to finish.",
                images: [], isError: true)
        }
        isRunning = true
        activeSession = session
        defer {
            activeSession = nil
            isRunning = false
        }
        return await runtime.execute(title: title, code: code, timeoutSeconds: timeoutSeconds)
    }

    func dispose() {
        runtime.dispose()
    }
}

/// off-main-actor JavaScriptCore worker; bridges async Swift calls as native JS Promises
private nonisolated final class ReplRuntime: @unchecked Sendable {
    private let queue: DispatchQueue
    private let workDir: URL
    private let bridge: @Sendable (String, String) async throws -> String
    private let cookieFetcher: @Sendable (URL, String?) async -> [String: String]

    private var vm: JSVirtualMachine?
    private var context: JSContext?
    private var timers: [Int: (work: DispatchWorkItem, callback: JSValue)] = [:]
    private var pendingCallbacks: [Int: (resolve: JSValue, reject: JSValue)] = [:]
    private var nextTimerID = 0
    private var nextCallbackID = 0
    private var logs: [String] = []
    private var images: [(data: String, mimeType: String)] = []
    private var isDisposed = false
    private var isBusy = false
    private var activeCancel: (() -> Void)?

    init(
        sessionID: String,
        bridge: @escaping @Sendable (String, String) async throws -> String,
        cookieFetcher: @escaping @Sendable (URL, String?) async -> [String: String]
    ) {
        self.queue = DispatchQueue(label: "Artemis.Agent.repl.\(sessionID.prefix(8))", qos: .userInitiated)
        let safeID = sessionID.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        self.workDir = FileManager.default.temporaryDirectory
            .appending(path: "artemis-repl-\(safeID)", directoryHint: .isDirectory)
        self.bridge = bridge
        self.cookieFetcher = cookieFetcher
        try? FileManager.default.createDirectory(
            at: workDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func dispose() {
        queue.async { [self] in
            isDisposed = true
            let cancel = activeCancel
            activeCancel = nil
            for entry in timers.values { entry.work.cancel() }
            timers.removeAll()
            pendingCallbacks.removeAll()
            context = nil
            vm = nil
            cancel?()
        }
    }

    func execute(title: String, code: String, timeoutSeconds: Double) async -> AgentReplOutput {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard !isDisposed else {
                    continuation.resume(returning: AgentReplOutput(text: "REPL session has been closed.", images: [], isError: true))
                    return
                }
                guard !isBusy else {
                    continuation.resume(returning: AgentReplOutput(
                        text: "Another repl call is still running in this session; wait for it to finish.",
                        images: [], isError: true))
                    return
                }
                isBusy = true
                logs = []
                images = []
                ensureContext()
                guard let ctx = context else {
                    isBusy = false
                    continuation.resume(returning: AgentReplOutput(text: "Failed to initialize JavaScriptCore context.", images: [], isError: true))
                    return
                }

                let finishLock = NSLock()
                var finished = false
                let timeoutItem = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    finishLock.lock()
                    let already = finished
                    finished = true
                    finishLock.unlock()
                    guard !already else { return }
                    self.activeCancel = nil
                    self.resetContextLocked()
                    self.isBusy = false
                    continuation.resume(returning: AgentReplOutput(
                        text: "REPL timed out after \(Int(timeoutSeconds))s (\(title)). Session was reset.",
                        images: self.images, isError: true))
                }
                self.activeCancel = { [weak self] in
                    finishLock.lock()
                    let already = finished
                    finished = true
                    finishLock.unlock()
                    guard !already else { return }
                    timeoutItem.cancel()
                    self?.isBusy = false
                    continuation.resume(returning: AgentReplOutput(
                        text: "REPL session has been closed.", images: [], isError: true))
                }
                queue.asyncAfter(deadline: .now() + max(1, min(timeoutSeconds, 300)), execute: timeoutItem)

                let doneBlock: @convention(block) (Bool, String, String) -> Void = { [weak self] ok, valueText, errorText in
                    guard let self else { return }
                    finishLock.lock()
                    let already = finished
                    finished = true
                    finishLock.unlock()
                    guard !already else { return }
                    timeoutItem.cancel()
                    self.activeCancel = nil
                    let capturedLogs = self.logs
                    let capturedImages = self.images
                    self.isBusy = false
                    var parts = capturedLogs
                    if !ok {
                        parts.append(errorText.isEmpty ? "JavaScript error" : errorText)
                        continuation.resume(returning: AgentReplOutput(
                            text: parts.joined(separator: "\n"), images: capturedImages, isError: true))
                    } else {
                        if !valueText.isEmpty { parts.append(valueText) }
                        let finalText = parts.isEmpty && capturedImages.isEmpty ? "undefined" : parts.joined(separator: "\n")
                        continuation.resume(returning: AgentReplOutput(
                            text: finalText, images: capturedImages, isError: false))
                    }
                }

                ctx.setObject(doneBlock, forKeyedSubscript: "__artemisReplDone" as NSString)
                ctx.setObject(code, forKeyedSubscript: "__artemisReplCode" as NSString)
                _ = ctx.evaluateScript("__artemisRunRepl(__artemisReplCode, __artemisReplDone);")
                if let exception = ctx.exception {
                    ctx.exception = nil
                    doneBlock(false, "", exception.toString() ?? "JavaScript evaluation error")
                }
            }
        }
    }

    private func resetContextLocked() {
        for entry in timers.values { entry.work.cancel() }
        timers.removeAll()
        pendingCallbacks.removeAll()
        context = nil
        vm = nil
    }

    private func ensureContext() {
        if context != nil { return }
        guard let virtualMachine = JSVirtualMachine(),
            let ctx = JSContext(virtualMachine: virtualMachine)
        else { return }
        ctx.exceptionHandler = { _, exception in
            if let text = exception?.toString() {
                debugLog("agent repl exception: \(text)")
            }
        }

        // console output sink
        let logFn: @convention(block) (String, String) -> Void = { [weak self] level, line in
            guard let self else { return }
            let prefix = level == "log" || level == "info" ? "" : "[\(level)] "
            self.logs.append(prefix + line)
        }
        ctx.setObject(logFn, forKeyedSubscript: "__artemisLog" as NSString)

        // image display sink
        let displayFn: @convention(block) (String, String) -> String = { [weak self] data, mimeType in
            guard let self else { return "Session disposed." }
            let resolved = self.resolveDisplayPayload(data, mimeType: mimeType)
            guard let resolved else { return "Could not decode image passed to display()." }
            self.images.append(resolved)
            return ""
        }
        ctx.setObject(displayFn, forKeyedSubscript: "__artemisDisplay" as NSString)

        // timers
        let setTimerFn: @convention(block) (JSValue, Double) -> Int = { [weak self] callback, delayMs in
            guard let self, !self.isDisposed else { return 0 }
            self.nextTimerID += 1
            let id = self.nextTimerID
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.isDisposed, let entry = self.timers.removeValue(forKey: id) else { return }
                entry.callback.call(withArguments: [])
            }
            self.timers[id] = (work, callback)
            self.queue.asyncAfter(deadline: .now() + max(0, delayMs) / 1000.0, execute: work)
            return id
        }
        let clearTimerFn: @convention(block) (Int) -> Void = { [weak self] id in
            self?.timers.removeValue(forKey: id)?.work.cancel()
        }
        ctx.setObject(setTimerFn, forKeyedSubscript: "__artemisSetTimeout" as NSString)
        ctx.setObject(clearTimerFn, forKeyedSubscript: "__artemisClearTimeout" as NSString)

        // async bridge into AgentBridge on MainActor
        let bridgeFn: @convention(block) (String, String, JSValue, JSValue) -> Void = { [weak self] op, argsJSON, resolve, reject in
            guard let self else { return }
            self.nextCallbackID += 1
            let cbID = self.nextCallbackID
            self.pendingCallbacks[cbID] = (resolve, reject)
            let bridge = self.bridge
            Task {
                do {
                    let payload = try await bridge(op, argsJSON)
                    self.queue.async {
                        guard !self.isDisposed, let cb = self.pendingCallbacks.removeValue(forKey: cbID) else { return }
                        cb.resolve.call(withArguments: [payload])
                    }
                } catch let failure as AgentFailure {
                    let msg = failure.message
                    self.queue.async {
                        guard !self.isDisposed, let cb = self.pendingCallbacks.removeValue(forKey: cbID) else { return }
                        cb.reject.call(withArguments: [msg])
                    }
                } catch {
                    let msg = error.localizedDescription
                    self.queue.async {
                        guard !self.isDisposed, let cb = self.pendingCallbacks.removeValue(forKey: cbID) else { return }
                        cb.reject.call(withArguments: [msg])
                    }
                }
            }
        }
        ctx.setObject(bridgeFn, forKeyedSubscript: "__artemisBridge" as NSString)

        // cookie-backed fetch
        let fetchFn: @convention(block) (String, String, JSValue, JSValue) -> Void = { [weak self] urlString, initJSON, resolve, reject in
            guard let self else { return }
            self.nextCallbackID += 1
            let cbID = self.nextCallbackID
            self.pendingCallbacks[cbID] = (resolve, reject)
            let fetcher = self.cookieFetcher
            Task {
                do {
                    let payload = try await Self.performFetch(urlString: urlString, initJSON: initJSON, cookieFetcher: fetcher)
                    self.queue.async {
                        guard !self.isDisposed, let cb = self.pendingCallbacks.removeValue(forKey: cbID) else { return }
                        cb.resolve.call(withArguments: [payload])
                    }
                } catch {
                    let msg = error.localizedDescription
                    self.queue.async {
                        guard !self.isDisposed, let cb = self.pendingCallbacks.removeValue(forKey: cbID) else { return }
                        cb.reject.call(withArguments: [msg])
                    }
                }
            }
        }
        ctx.setObject(fetchFn, forKeyedSubscript: "__artemisFetch" as NSString)

        // sandboxed filesystem
        let fsFn: @convention(block) (String, String) -> String = { [weak self] op, argsJSON in
            guard let self else { return #"{"error":"Session closed"}"# }
            return self.performFS(op: op, argsJSON: argsJSON)
        }
        ctx.setObject(fsFn, forKeyedSubscript: "__artemisFS" as NSString)
        ctx.setObject(workDir.path, forKeyedSubscript: "pwd" as NSString)

        ctx.evaluateScript(Self.bootstrapJS)
        self.vm = virtualMachine
        self.context = ctx
    }

    // MARK: - Display Helper

    private func resolveDisplayPayload(_ raw: String, mimeType: String) -> (data: String, mimeType: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("data:") {
            guard let comma = trimmed.firstIndex(of: ",") else { return nil }
            let header = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)..<comma])
            let body = String(trimmed[trimmed.index(after: comma)...])
            let detectedMime = header.split(separator: ";").first.map(String.init) ?? "image/png"
            return (body, detectedMime)
        }
        // treat existing file path as an image file on disk
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            let expanded = NSString(string: trimmed).expandingTildeInPath
            if let resolved = safeReadURL(expanded), let data = try? Data(contentsOf: resolved) {
                let ext = resolved.pathExtension.lowercased()
                let mime = ext == "jpg" || ext == "jpeg" ? "image/jpeg"
                    : ext == "webp" ? "image/webp"
                    : ext == "gif" ? "image/gif" : "image/png"
                return (data.base64EncodedString(), mime)
            }
        }
        guard !trimmed.isEmpty else { return nil }
        return (trimmed, mimeType.isEmpty ? "image/png" : mimeType)
    }

    // MARK: - Cookie-Backed Fetch

    private static func performFetch(
        urlString: String, initJSON: String,
        cookieFetcher: @escaping @Sendable (URL, String?) async -> [String: String]
    ) async throws -> String {
        guard let url = URL(string: urlString),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else {
            throw AgentFailure("fetch only supports http and https URLs.")
        }
        let opts = (try? JSONSerialization.jsonObject(with: Data(initJSON.utf8))) as? [String: Any] ?? [:]
        var request = URLRequest(url: url)
        request.httpMethod = (opts["method"] as? String ?? "GET").uppercased()
        if let timeout = opts["timeoutMs"] as? Double, timeout > 0 {
            request.timeoutInterval = min(timeout / 1000.0, 120)
        } else {
            request.timeoutInterval = 30
        }
        let credentials = (opts["credentials"] as? String ?? "include").lowercased()
        let tabID = opts["tabId"] as? String
        if credentials != "omit" {
            let cookieHeaders = await cookieFetcher(url, tabID)
            for (k, v) in cookieHeaders { request.setValue(v, forHTTPHeaderField: k) }
        }
        if let headers = opts["headers"] as? [String: String] {
            for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        }
        if let bodyBase64 = opts["bodyBase64"] as? String, let data = Data(base64Encoded: bodyBase64) {
            request.httpBody = data
        } else if let bodyText = opts["body"] as? String {
            request.httpBody = Data(bodyText.utf8)
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        let redirectDelegate = FetchRedirectDelegate(
            credentials: credentials, tabID: tabID, cookieFetcher: cookieFetcher)
        let session = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        var outHeaders: [String: String] = [:]
        if let all = http?.allHeaderFields {
            for (k, v) in all { outHeaders[String(describing: k).lowercased()] = String(describing: v) }
        }
        let status = http?.statusCode ?? 200
        let payload: [String: Any] = [
            "ok": status >= 200 && status < 300,
            "status": status,
            "statusText": HTTPURLResponse.localizedString(forStatusCode: status),
            "url": response.url?.absoluteString ?? urlString,
            "headers": outHeaders,
            "bodyBase64": data.base64EncodedString(),
        ]
        return encodeJSON(payload)
    }

    // MARK: - Sandboxed Filesystem

    private func safeReadURL(_ raw: String) -> URL? {
        AgentPathPolicy.safeReadURL(raw, relativeTo: workDir)
    }

    private func safeWriteURL(_ raw: String) -> URL? {
        AgentPathPolicy.safeWriteURL(raw, extraRoots: [workDir], relativeTo: workDir)
    }

    private func performFS(op: String, argsJSON: String) -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data(argsJSON.utf8))) as? [String: Any] ?? [:]
        let fm = FileManager.default
        do {
            switch op {
            case "readFile":
                guard let raw = args["path"] as? String, let url = safeReadURL(raw) else {
                    return Self.encodeJSON(["error": "Path is not readable in REPL sandbox."])
                }
                let data = try Data(contentsOf: url)
                return Self.encodeJSON(["base64": data.base64EncodedString()])
            case "writeFile":
                guard let raw = args["path"] as? String, let url = safeWriteURL(raw) else {
                    return Self.encodeJSON(["error": "Writes are limited to pwd, /tmp, temporary directory, or ~/Downloads."])
                }
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data: Data
                if let b64 = args["base64"] as? String, let decoded = Data(base64Encoded: b64) {
                    data = decoded
                } else {
                    data = Data((args["text"] as? String ?? "").utf8)
                }
                try data.write(to: url, options: .atomic)
                return Self.encodeJSON(["path": url.path, "bytes": data.count])
            case "mkdir":
                guard let raw = args["path"] as? String, let url = safeWriteURL(raw) else {
                    return Self.encodeJSON(["error": "Directory creation is limited to pwd, /tmp, or ~/Downloads."])
                }
                let recursive = args["recursive"] as? Bool ?? true
                try fm.createDirectory(at: url, withIntermediateDirectories: recursive)
                return Self.encodeJSON(["path": url.path])
            case "stat":
                guard let raw = args["path"] as? String, let url = safeReadURL(raw) else {
                    return Self.encodeJSON(["error": "Path is not accessible in REPL sandbox."])
                }
                let attrs = try fm.attributesOfItem(atPath: url.path)
                let fileType = attrs[.type] as? FileAttributeType
                return Self.encodeJSON([
                    "size": (attrs[.size] as? NSNumber)?.int64Value ?? 0,
                    "isDirectory": fileType == .typeDirectory,
                    "isFile": fileType == .typeRegular,
                    "mtimeMs": Int(((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000),
                ])
            case "readdir":
                guard let raw = args["path"] as? String, let url = safeReadURL(raw) else {
                    return Self.encodeJSON(["error": "Path is not accessible in REPL sandbox."])
                }
                let entries = try fm.contentsOfDirectory(atPath: url.path)
                return Self.encodeJSON(["entries": entries.sorted()])
            case "unlink":
                guard let raw = args["path"] as? String, let url = safeWriteURL(raw) else {
                    return Self.encodeJSON(["error": "Delete is limited to pwd, /tmp, or ~/Downloads."])
                }
                try fm.removeItem(at: url)
                return Self.encodeJSON(["ok": true])
            case "exists":
                guard let raw = args["path"] as? String, let url = safeReadURL(raw) else {
                    return Self.encodeJSON(["exists": false])
                }
                return Self.encodeJSON(["exists": fm.fileExists(atPath: url.path)])
            default:
                return Self.encodeJSON(["error": "Unknown fs operation: \(op)"])
            }
        } catch {
            return Self.encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func encodeJSON(_ value: Any) -> String {
        let obj: Any = JSONSerialization.isValidJSONObject(value) ? value : ["value": value]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed]) else {
            return "null"
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - JS Runtime Bootstrap (Playwright-style Page/Locator + Aside Globals)

    private static let bootstrapJS = #"""
        (function() {
          // --- Base64 & UTF-8 helpers ---
          const B64_CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
          const B64_LUT = new Uint8Array(256);
          B64_LUT.fill(255);
          for (let i = 0; i < B64_CHARS.length; i++) B64_LUT[B64_CHARS.charCodeAt(i)] = i;

          function bytesToBase64(bytes) {
            let out = '';
            const len = bytes.length;
            for (let i = 0; i < len; i += 3) {
              const a = bytes[i], b = i + 1 < len ? bytes[i + 1] : 0, c = i + 2 < len ? bytes[i + 2] : 0;
              out += B64_CHARS[a >> 2] + B64_CHARS[((a & 3) << 4) | (b >> 4)]
                + (i + 1 < len ? B64_CHARS[((b & 15) << 2) | (c >> 6)] : '=')
                + (i + 2 < len ? B64_CHARS[c & 63] : '=');
            }
            return out;
          }

          function base64ToBytes(str) {
            const clean = String(str).replace(/[^A-Za-z0-9+/=]/g, '');
            let pad = clean.endsWith('==') ? 2 : clean.endsWith('=') ? 1 : 0;
            const out = new Uint8Array((clean.length * 3 / 4) - pad);
            let p = 0;
            for (let i = 0; i < clean.length; i += 4) {
              const a = B64_LUT[clean.charCodeAt(i)], b = B64_LUT[clean.charCodeAt(i + 1)];
              const c = B64_LUT[clean.charCodeAt(i + 2)], d = B64_LUT[clean.charCodeAt(i + 3)];
              out[p++] = (a << 2) | (b >> 4);
              if (c !== 255 && p < out.length) out[p++] = ((b & 15) << 4) | (c >> 2);
              if (d !== 255 && p < out.length) out[p++] = ((c & 3) << 6) | d;
            }
            return out;
          }

          function utf8Encode(str) {
            const out = [];
            for (let i = 0; i < str.length; i++) {
              let cp = str.charCodeAt(i);
              if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < str.length) {
                const lo = str.charCodeAt(++i);
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
              }
              if (cp < 0x80) out.push(cp);
              else if (cp < 0x800) out.push(0xC0 | (cp >> 6), 0x80 | (cp & 0x3F));
              else if (cp < 0x10000) out.push(0xE0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F));
              else out.push(0xF0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3F), 0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F));
            }
            return new Uint8Array(out);
          }

          function utf8Decode(bytes) {
            let out = '';
            for (let i = 0; i < bytes.length;) {
              const b0 = bytes[i++];
              if (b0 < 0x80) out += String.fromCharCode(b0);
              else if ((b0 & 0xE0) === 0xC0) out += String.fromCharCode(((b0 & 0x1F) << 6) | (bytes[i++] & 0x3F));
              else if ((b0 & 0xF0) === 0xE0) out += String.fromCharCode(((b0 & 0x0F) << 12) | ((bytes[i++] & 0x3F) << 6) | (bytes[i++] & 0x3F));
              else {
                const cp = (((b0 & 0x07) << 18) | ((bytes[i++] & 0x3F) << 12) | ((bytes[i++] & 0x3F) << 6) | (bytes[i++] & 0x3F)) - 0x10000;
                out += String.fromCharCode(0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF));
              }
            }
            return out;
          }

          class Buffer extends Uint8Array {
            static from(input, encoding = 'utf8') {
              if (input instanceof Uint8Array) return new Buffer(input);
              if (input instanceof ArrayBuffer) return new Buffer(new Uint8Array(input));
              if (Array.isArray(input)) return new Buffer(input);
              const str = String(input);
              if (encoding === 'base64') return new Buffer(base64ToBytes(str));
              if (encoding === 'hex') {
                const clean = str.replace(/[^0-9a-f]/gi, '');
                const out = new Buffer(clean.length >> 1);
                for (let i = 0; i < out.length; i++) out[i] = parseInt(clean.substr(i * 2, 2), 16);
                return out;
              }
              return new Buffer(utf8Encode(str));
            }
            static alloc(size, fill = 0) {
              const b = new Buffer(size);
              if (fill) b.fill(fill);
              return b;
            }
            static concat(list) {
              const total = list.reduce((a, b) => a + b.length, 0);
              const out = new Buffer(total);
              let off = 0;
              for (const b of list) { out.set(b, off); off += b.length; }
              return out;
            }
            static isBuffer(x) { return x instanceof Buffer || x instanceof Uint8Array; }
            toString(encoding = 'utf8') {
              if (encoding === 'base64') return bytesToBase64(this);
              if (encoding === 'hex') return Array.from(this, b => b.toString(16).padStart(2, '0')).join('');
              return utf8Decode(this);
            }
          }
          globalThis.Buffer = Buffer;

          // --- Console & Timers ---
          function formatValue(v) {
            if (typeof v === 'string') return v;
            if (v === undefined) return 'undefined';
            if (v === null) return 'null';
            if (v instanceof Error) return v.stack || v.message || String(v);
            if (v && typeof v === 'object' && typeof v.toString === 'function' && v.toString !== Object.prototype.toString) {
              const s = v.toString();
              if (s !== '[object Object]') return s;
            }
            try { return JSON.stringify(v, null, 2); } catch { return String(v); }
          }

          globalThis.console = {
            log: (...a) => __artemisLog('log', a.map(formatValue).join(' ')),
            info: (...a) => __artemisLog('info', a.map(formatValue).join(' ')),
            warn: (...a) => __artemisLog('warn', a.map(formatValue).join(' ')),
            error: (...a) => __artemisLog('error', a.map(formatValue).join(' ')),
            dir: (v) => __artemisLog('log', formatValue(v)),
          };
          globalThis.setTimeout = (fn, ms = 0, ...args) => __artemisSetTimeout(() => fn(...args), ms);
          globalThis.clearTimeout = (id) => __artemisClearTimeout(id);
          globalThis.sleep = (ms) => new Promise(r => setTimeout(r, ms));

          // --- Bridge Promise helper ---
          function callBridge(op, args = {}) {
            return new Promise((resolve, reject) => {
              __artemisBridge(op, JSON.stringify(args), (raw) => {
                try { resolve(JSON.parse(raw)); } catch { resolve(raw); }
              }, (err) => reject(new Error(String(err))));
            });
          }

          // --- Display ---
          globalThis.display = (input, mimeType = 'image/png') => {
            let payload = '';
            let mime = mimeType;
            if (typeof input === 'string') {
              payload = input;
            } else if (input instanceof Uint8Array) {
              payload = bytesToBase64(input);
            } else if (input instanceof ArrayBuffer) {
              payload = bytesToBase64(new Uint8Array(input));
            } else if (input && typeof input === 'object') {
              if (typeof input.dataUrl === 'string') payload = input.dataUrl;
              else if (typeof input.base64 === 'string') { payload = input.base64; mime = input.mimeType || mime; }
              else if (typeof input.data === 'string') { payload = input.data; mime = input.mimeType || mime; }
              else if (input.bytes instanceof Uint8Array) { payload = bytesToBase64(input.bytes); mime = input.mimeType || mime; }
            }
            const err = __artemisDisplay(payload, mime);
            if (err) throw new Error(err);
          };

          // --- Path ---
          const path = {
            isAbsolute: (p) => String(p).startsWith('/'),
            normalize: (p) => {
              const abs = String(p).startsWith('/');
              const parts = String(p).split('/').filter(Boolean);
              const out = [];
              for (const part of parts) {
                if (part === '.') continue;
                if (part === '..') { if (out.length && out[out.length - 1] !== '..') out.pop(); else if (!abs) out.push('..'); }
                else out.push(part);
              }
              return (abs ? '/' : '') + out.join('/') || (abs ? '/' : '.');
            },
            join: (...parts) => path.normalize(parts.filter(Boolean).join('/')),
            resolve: (...parts) => {
              let acc = globalThis.pwd;
              for (const p of parts) {
                if (!p) continue;
                acc = String(p).startsWith('/') ? String(p) : acc + '/' + String(p);
              }
              return path.normalize(acc);
            },
            dirname: (p) => {
              const n = path.normalize(p);
              const idx = n.lastIndexOf('/');
              return idx <= 0 ? (n.startsWith('/') ? '/' : '.') : n.slice(0, idx);
            },
            basename: (p, ext) => {
              const n = path.normalize(p).replace(/\/+$/, '');
              const base = n.slice(n.lastIndexOf('/') + 1);
              return ext && base.endsWith(ext) ? base.slice(0, -ext.length) : base;
            },
            extname: (p) => {
              const b = path.basename(p);
              const idx = b.lastIndexOf('.');
              return idx > 0 ? b.slice(idx) : '';
            },
          };
          globalThis.path = path;

          // --- Sandboxed fs ---
          function fsCall(op, args) {
            const res = JSON.parse(__artemisFS(op, JSON.stringify(args)));
            if (res.error) throw new Error(res.error);
            return res;
          }
          const fs = {
            readFileSync: (p, enc) => {
              const buf = Buffer.from(fsCall('readFile', { path: p }).base64, 'base64');
              return enc ? buf.toString(typeof enc === 'string' ? enc : enc.encoding || 'utf8') : buf;
            },
            readFile: async (p, enc) => fs.readFileSync(p, enc),
            writeFileSync: (p, data) => {
              if (data instanceof Uint8Array || data instanceof ArrayBuffer) {
                const buf = data instanceof Uint8Array ? data : new Uint8Array(data);
                return fsCall('writeFile', { path: p, base64: bytesToBase64(buf) });
              }
              return fsCall('writeFile', { path: p, text: String(data) });
            },
            writeFile: async (p, data) => fs.writeFileSync(p, data),
            mkdirSync: (p, opts) => fsCall('mkdir', { path: p, recursive: opts?.recursive ?? true }),
            mkdir: async (p, opts) => fs.mkdirSync(p, opts),
            statSync: (p) => fsCall('stat', { path: p }),
            stat: async (p) => fs.statSync(p),
            readdirSync: (p) => fsCall('readdir', { path: p }).entries,
            readdir: async (p) => fs.readdirSync(p),
            unlinkSync: (p) => fsCall('unlink', { path: p }),
            unlink: async (p) => fs.unlinkSync(p),
            existsSync: (p) => !!fsCall('exists', { path: p }).exists,
          };
          globalThis.fs = fs;

          // --- Cookie-backed fetch ---
          globalThis.fetch = (url, init = {}) => {
            const opts = {
              method: init.method || 'GET',
              headers: init.headers || {},
              credentials: init.credentials || 'include',
              timeoutMs: init.timeoutMs || 30000,
              tabId: globalThis.page?.id || null,
            };
            if (init.body !== undefined && init.body !== null) {
              if (init.body instanceof Uint8Array) opts.bodyBase64 = bytesToBase64(init.body);
              else if (init.body instanceof ArrayBuffer) opts.bodyBase64 = bytesToBase64(new Uint8Array(init.body));
              else opts.body = String(init.body);
            }
            return new Promise((resolve, reject) => {
              __artemisFetch(String(url), JSON.stringify(opts), (raw) => {
                const res = JSON.parse(raw);
                const bytes = Buffer.from(res.bodyBase64 || '', 'base64');
                const hdrs = res.headers || {};
                resolve({
                  ok: !!res.ok,
                  status: res.status,
                  statusText: res.statusText || '',
                  url: res.url || String(url),
                  headers: {
                    get: (k) => hdrs[String(k).toLowerCase()] ?? null,
                    has: (k) => String(k).toLowerCase() in hdrs,
                    entries: () => Object.entries(hdrs),
                    toObject: () => ({ ...hdrs }),
                  },
                  text: async () => bytes.toString('utf8'),
                  json: async () => JSON.parse(bytes.toString('utf8')),
                  arrayBuffer: async () => bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength),
                  bytes: async () => bytes,
                });
              }, (err) => reject(new Error(String(err))));
            });
          };

          // --- Playwright-style Locator & Page ---
          class Locator {
            constructor(page, steps) {
              this._page = page;
              this._steps = steps;
            }
            locator(selector) { return new Locator(this._page, [...this._steps, { kind: 'css', value: selector }]); }
            first() { return new Locator(this._page, [...this._steps, { kind: 'first' }]); }
            last() { return new Locator(this._page, [...this._steps, { kind: 'last' }]); }
            nth(index) { return new Locator(this._page, [...this._steps, { kind: 'nth', index }]); }

            async _uid() {
              const res = await callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'uid' });
              return res.value;
            }
            async click(opts = {}) {
              const uid = await this._uid();
              return callBridge('click', { tab: this._page.id, uid, button: opts.button, clickCount: opts.clickCount, modifiers: opts.modifiers, mode: opts.mode });
            }
            async dblclick(opts = {}) {
              return this.click({ ...opts, clickCount: 2 });
            }
            async hover(opts = {}) {
              const uid = await this._uid();
              return callBridge('hover', { tab: this._page.id, uid, mode: opts.mode });
            }
            async fill(value, opts = {}) {
              const uid = await this._uid();
              return callBridge('fill', { tab: this._page.id, uid, value: String(value), mode: opts.mode });
            }
            async clear() {
              return callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'clear' });
            }
            async type(text, opts = {}) {
              await this.focus();
              return callBridge('type_text', { tab: this._page.id, text: String(text), mode: opts.mode });
            }
            async pressSequentially(text, opts = {}) { return this.type(text, opts); }
            async press(key, opts = {}) {
              await this.focus();
              return callBridge('press_key', { tab: this._page.id, key: String(key), modifiers: opts.modifiers || [], mode: opts.mode });
            }
            async selectOption(value) {
              const v = Array.isArray(value) ? value[0] : (typeof value === 'object' && value ? (value.value ?? value.label ?? '') : value);
              return callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'selectOption', arg: String(v ?? '') });
            }
            async check() { return callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'check' }); }
            async uncheck() { return callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'uncheck' }); }
            async setChecked(checked) { return checked ? this.check() : this.uncheck(); }
            async focus() { return callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'focus' }); }
            async blur() { return callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'blur' }); }
            async scrollIntoViewIfNeeded() { return callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'scrollIntoView' }); }
            async setInputFiles(files) {
              const paths = (Array.isArray(files) ? files : [files]).map(p => path.resolve(String(p)));
              const uid = await this._uid();
              return callBridge('upload_files', { tab: this._page.id, uid, paths });
            }
            async innerText() { return (await callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'innerText' })).value; }
            async textContent() { return (await callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'textContent' })).value; }
            async inputValue() { return (await callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'inputValue' })).value; }
            async getAttribute(name) { return (await callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'getAttribute', arg: String(name) })).value; }
            async boundingBox() { return (await callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'boundingBox' })).value; }
            async screenshot(opts = {}) {
              const uid = await this._uid();
              return this._page.screenshot({ ...opts, uid });
            }
            async count() { return Number((await callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'count' })).value); }
            async isVisible() { return !!(await callBridge('locator', { tab: this._page.id, steps: this._steps, op: 'isVisible' })).value; }
            async waitFor(opts = {}) {
              const timeoutMs = opts.timeout ?? 10000;
              const deadline = Date.now() + timeoutMs;
              while (Date.now() < deadline) {
                if (await this.isVisible()) return;
                await sleep(150);
              }
              throw new Error('Timed out waiting for locator.');
            }
          }

          class Page {
            constructor(id, owned = false) {
              this.id = id;
              this.owned = owned;
              this.keyboard = {
                type: (text, opts = {}) => callBridge('type_text', { tab: this.id, text: String(text), mode: opts.mode }),
                insertText: (text) => callBridge('type_text', { tab: this.id, text: String(text), mode: 'native' }),
                press: (key, opts = {}) => callBridge('press_key', { tab: this.id, key: String(key), modifiers: opts.modifiers || [], mode: opts.mode }),
                down: (key) => callBridge('keyboard_action', { tab: this.id, action: 'down', key: String(key) }),
                up: (key) => callBridge('keyboard_action', { tab: this.id, action: 'up', key: String(key) }),
              };
              this.mouse = {
                move: (x, y) => callBridge('mouse_action', { tab: this.id, action: 'move', x, y }),
                click: (x, y, opts = {}) => callBridge('mouse_action', { tab: this.id, action: 'click', x, y, button: opts.button, clickCount: opts.clickCount }),
                dblclick: (x, y, opts = {}) => callBridge('mouse_action', { tab: this.id, action: 'click', x, y, button: opts.button, clickCount: 2 }),
                down: (opts = {}) => callBridge('mouse_action', { tab: this.id, action: 'down', x: opts.x, y: opts.y, button: opts.button }),
                up: (opts = {}) => callBridge('mouse_action', { tab: this.id, action: 'up', x: opts.x, y: opts.y, button: opts.button }),
                wheel: (dx, dy) => callBridge('mouse_action', { tab: this.id, action: 'wheel', dx, dy }),
              };
            }
            async goto(url, opts = {}) { return callBridge('navigate', { tab: this.id, url: String(url) }); }
            async reload() { return callBridge('navigate', { tab: this.id, action: 'reload' }); }
            async goBack() { return callBridge('navigate', { tab: this.id, action: 'back' }); }
            async goForward() { return callBridge('navigate', { tab: this.id, action: 'forward' }); }
            async title() { return (await callBridge('tab_info', { tab: this.id })).title; }
            async url() { return (await callBridge('tab_info', { tab: this.id })).url; }
            async content() { return (await callBridge('page_content', { tab: this.id })).html; }
            async bringToFront() { return callBridge('show_tab', { tab: this.id }); }
            locator(selector) { return new Locator(this, [{ kind: 'css', value: String(selector) }]); }
            getByText(text, opts = {}) { return new Locator(this, [{ kind: 'text', value: String(text), exact: !!opts.exact }]); }
            getByRole(role, opts = {}) { return new Locator(this, [{ kind: 'role', value: String(role), name: opts.name, exact: !!opts.exact }]); }
            getByLabel(text) { return new Locator(this, [{ kind: 'label', value: String(text) }]); }
            getByPlaceholder(text) { return new Locator(this, [{ kind: 'placeholder', value: String(text) }]); }
            getByTestId(id) { return new Locator(this, [{ kind: 'testid', value: String(id) }]); }
            async evaluate(fn, arg) {
              const src = typeof fn === 'function'
                ? (arg === undefined ? `(${fn.toString()})` : `() => (${fn.toString()})(${JSON.stringify(arg)})`)
                : `() => (${String(fn)})`;
              const res = await callBridge('evaluate_script', { tab: this.id, function: src });
              try { return JSON.parse(res.text); } catch { return res.text; }
            }
            async screenshot(opts = {}) {
              const res = await callBridge('screenshot', {
                tab: this.id,
                fullPage: !!opts.fullPage,
                uid: opts.uid,
                selector: opts.selector,
                format: opts.type || opts.format || 'png',
                quality: opts.quality,
                maxWidth: opts.maxWidth,
                path: opts.path ? path.resolve(opts.path) : undefined,
              });
              if (res.data) {
                const buf = Buffer.from(res.data, 'base64');
                buf.base64 = res.data;
                buf.mimeType = res.mimeType || 'image/png';
                buf.dataUrl = `data:${buf.mimeType};base64,${res.data}`;
                return buf;
              }
              return res;
            }
            async pdf(opts = {}) {
              const res = await callBridge('pdf', {
                tab: this.id,
                path: opts.path ? path.resolve(opts.path) : undefined,
                transparent: !!opts.transparent,
              });
              if (res.data) return Buffer.from(res.data, 'base64');
              return res;
            }
            async setViewportSize(size) {
              return callBridge('set_viewport', { tab: this.id, width: size.width, height: size.height });
            }
            async waitForLoadState(state = 'load', opts = {}) {
              return callBridge('wait_for', { tab: this.id, loadState: state, timeout_ms: opts.timeout ?? 15000 });
            }
            async waitForURL(pattern, opts = {}) {
              const timeoutMs = opts.timeout ?? 15000;
              const deadline = Date.now() + timeoutMs;
              while (Date.now() < deadline) {
                const cur = await this.url();
                const ok = pattern instanceof RegExp ? pattern.test(cur) : (typeof pattern === 'function' ? !!pattern(cur) : String(cur).includes(String(pattern)));
                if (ok) return cur;
                await sleep(150);
              }
              throw new Error(`Timed out waiting for URL matching ${pattern}`);
            }
            async waitForSelector(selector, opts = {}) {
              return callBridge('wait_for', { tab: this.id, selector: String(selector), timeout_ms: opts.timeout ?? 10000 });
            }
            async waitForText(text, opts = {}) {
              return callBridge('wait_for', { tab: this.id, text: String(text), timeout_ms: opts.timeout ?? 10000 });
            }
            async waitForEvent(event, opts = {}) {
              if (event === 'download') {
                return callBridge('wait_for_download', {
                  tab: this.id,
                  path: opts.path ? path.resolve(opts.path) : undefined,
                  timeout_ms: opts.timeout ?? 30000,
                });
              }
              if (event === 'dialog') {
                const deadline = Date.now() + (opts.timeout ?? 10000);
                while (Date.now() < deadline) {
                  const st = await callBridge('handle_dialog', { tab: this.id, action: 'status' });
                  if (st.pending) return st.pending;
                  await sleep(100);
                }
                throw new Error('Timed out waiting for dialog event.');
              }
              throw new Error(`Unsupported page event: ${event}`);
            }
          }

          // --- Session tab registry & Aside-compatible globals ---
          globalThis.tabs = [];
          globalThis.page = null;

          function registerPage(id, owned) {
            let existing = globalThis.tabs.find(t => t.id === id);
            if (!existing) {
              existing = new Page(id, owned);
              globalThis.tabs.push(existing);
            }
            globalThis.page = existing;
            return existing;
          }

          globalThis.listSpaces = () => callBridge('list_spaces', {});
          globalThis.listBrowserTabs = (space) => callBridge('list_tabs', space ? { space } : {});
          globalThis.attachBrowserTab = async (id) => {
            const info = await callBridge('tab_info', { tab: String(id) });
            return registerPage(info.id, false);
          };
          globalThis.attachActiveBrowserTab = async () => {
            const list = await callBridge('list_tabs', {});
            const active = list.find(t => t.selected) || list[0];
            if (!active) throw new Error('No tabs are available in shared spaces.');
            return registerPage(active.id, false);
          };
          globalThis.getTabByTargetId = async (id) => {
            const existing = globalThis.tabs.find(t => t.id === id);
            return existing || globalThis.attachBrowserTab(id);
          };
          globalThis.openTab = async (url, opts = {}) => {
            const res = await callBridge('open_tab', {
              url: String(url),
              space: opts.space,
              show: !!opts.show,
            });
            return registerPage(res.id, true);
          };
          globalThis.closeTab = async (target) => {
            const id = typeof target === 'string' ? target : target?.id;
            if (!id) throw new Error('closeTab requires a Page or tab id.');
            const idx = globalThis.tabs.findIndex(t => t.id === id);
            const entry = idx >= 0 ? globalThis.tabs[idx] : null;
            if (idx >= 0) globalThis.tabs.splice(idx, 1);
            if (globalThis.page?.id === id) globalThis.page = globalThis.tabs[globalThis.tabs.length - 1] || null;
            if (entry && !entry.owned) {
              return { detached: true, closed: false, id };
            }
            await callBridge('close_tab', { tab: id });
            return { detached: true, closed: true, id };
          };
          globalThis.snapshot = async (p = globalThis.page, opts = {}) => {
            if (!p) throw new Error('No active page; call openTab() or attachActiveBrowserTab() first.');
            const res = await callBridge('snapshot_pair', {
              tab: p.id,
              interactive: opts.interactive,
              showHidden: opts.showHidden,
              ref: opts.ref,
              selector: opts.selector,
              maxBytes: opts.maxBytes ?? 16384,
            });
            return {
              tree: res.tree,
              diff: res.diff,
              toString() { return this.diff; },
            };
          };
          globalThis.annotatedScreenshot = async (p = globalThis.page, opts = {}) => {
            if (!p) throw new Error('No active page; call openTab() or attachActiveBrowserTab() first.');
            const res = await callBridge('annotated_screenshot', {
              tab: p.id,
              fullPage: !!opts.fullPage,
              format: opts.type || opts.format || 'png',
              quality: opts.quality,
              maxWidth: opts.maxWidth,
              path: opts.path ? path.resolve(opts.path) : undefined,
            });
            if (res.data) {
              const buf = Buffer.from(res.data, 'base64');
              buf.base64 = res.data;
              buf.mimeType = res.mimeType || 'image/png';
              buf.dataUrl = `data:${buf.mimeType};base64,${res.data}`;
              return buf;
            }
            return res;
          };

          // --- Top-level binding persistence & last-expression return ---
          const RESERVED = new Set([
            'var', 'let', 'const', 'function', 'async', 'class', 'if', 'for', 'while', 'do',
            'switch', 'try', 'throw', 'return', 'break', 'continue', 'debugger', 'import', 'export'
          ]);

          function scanTopLevel(code) {
            const decls = new Set();
            const statements = [];
            let i = 0, n = code.length, depth = 0, stmtStart = 0;
            const isIdStart = c => /[A-Za-z_$]/.test(c);
            const isIdPart = c => /[A-Za-z0-9_$]/.test(c);

            function skipWSAndComments() {
              while (i < n) {
                const c = code[i];
                if (/\s/.test(c)) { i++; continue; }
                if (c === '/' && code[i + 1] === '/') { while (i < n && code[i] !== '\n') i++; continue; }
                if (c === '/' && code[i + 1] === '*') { i += 2; while (i + 1 < n && !(code[i] === '*' && code[i + 1] === '/')) i++; i += 2; continue; }
                break;
              }
            }

            function readWord() {
              const start = i;
              if (i < n && isIdStart(code[i])) {
                i++;
                while (i < n && isIdPart(code[i])) i++;
              }
              return code.slice(start, i);
            }

            function skipString(q) {
              i++;
              while (i < n) {
                if (code[i] === '\\') { i += 2; continue; }
                if (code[i] === q) { i++; return; }
                i++;
              }
            }

            function skipTemplate() {
              i++;
              while (i < n) {
                if (code[i] === '\\') { i += 2; continue; }
                if (code[i] === '`') { i++; return; }
                if (code[i] === '$' && code[i + 1] === '{') {
                  i += 2;
                  let td = 1;
                  while (i < n && td > 0) {
                    const ch = code[i];
                    if (ch === "'" || ch === '"') { skipString(ch); continue; }
                    if (ch === '`') { skipTemplate(); continue; }
                    if (ch === '{') td++;
                    else if (ch === '}') td--;
                    i++;
                  }
                  continue;
                }
                i++;
              }
            }

            function collectPatternNames(src) {
              const names = [];
              let p = 0;
              const len = src.length;
              const skipW = () => { while (p < len && /\s/.test(src[p])) p++; };
              const readW = () => {
                skipW();
                const s = p;
                if (p < len && isIdStart(src[p])) { p++; while (p < len && isIdPart(src[p])) p++; }
                return src.slice(s, p);
              };
              function parsePat() {
                skipW();
                if (p >= len) return;
                const ch = src[p];
                if (ch === '{') {
                  p++;
                  while (p < len) {
                    skipW();
                    if (src[p] === '}') { p++; break; }
                    if (src[p] === '.' && src.slice(p, p + 3) === '...') { p += 3; const w = readW(); if (w) names.push(w); }
                    else {
                      const key = readW();
                      skipW();
                      if (src[p] === ':') { p++; parsePat(); }
                      else if (key) names.push(key);
                    }
                    skipW();
                    if (src[p] === '=') {
                      p++;
                      let d = 0;
                      while (p < len && !(d === 0 && (src[p] === ',' || src[p] === '}'))) {
                        if ('([{'.includes(src[p])) d++;
                        else if (')]}'.includes(src[p])) d--;
                        p++;
                      }
                    }
                    skipW();
                    if (src[p] === ',') p++;
                  }
                } else if (ch === '[') {
                  p++;
                  while (p < len) {
                    skipW();
                    if (src[p] === ']') { p++; break; }
                    if (src[p] === ',') { p++; continue; }
                    if (src[p] === '.' && src.slice(p, p + 3) === '...') { p += 3; }
                    parsePat();
                    skipW();
                    if (src[p] === '=') {
                      p++;
                      let d = 0;
                      while (p < len && !(d === 0 && (src[p] === ',' || src[p] === ']'))) {
                        if ('([{'.includes(src[p])) d++;
                        else if (')]}'.includes(src[p])) d--;
                        p++;
                      }
                    }
                    skipW();
                    if (src[p] === ',') p++;
                  }
                } else {
                  const w = readW();
                  if (w) names.push(w);
                }
              }
              parsePat();
              return names;
            }

            let transformed = '';
            let lastCopy = 0;

            while (i < n) {
              const ch = code[i];
              if (ch === "'" || ch === '"') { skipString(ch); continue; }
              if (ch === '`') { skipTemplate(); continue; }
              if (ch === '/' && code[i + 1] === '/') { while (i < n && code[i] !== '\n') i++; continue; }
              if (ch === '/' && code[i + 1] === '*') { i += 2; while (i + 1 < n && !(code[i] === '*' && code[i + 1] === '/')) i++; i += 2; continue; }

              if (depth === 0 && (ch === ';' || ch === '\n')) {
                const slice = code.slice(stmtStart, i).trim();
                if (slice) statements.push({ start: stmtStart, end: i, text: slice });
                i++;
                stmtStart = i;
                continue;
              }
              if (ch === '{' || ch === '(' || ch === '[') { depth++; i++; continue; }
              if (ch === '}' || ch === ')' || ch === ']') { depth = Math.max(0, depth - 1); i++; continue; }

              if (depth === 0 && isIdStart(ch)) {
                const prevNonWS = code.slice(stmtStart, i).trim();
                const wordStart = i;
                const word = readWord();
                if (!prevNonWS && (word === 'const' || word === 'let' || word === 'var')) {
                  // preserve exact character length so statement offsets remain valid
                  const replacement = word === 'const' ? 'var  ' : 'var';
                  transformed += code.slice(lastCopy, wordStart) + replacement;
                  lastCopy = i;
                  const saved = i;
                  // collect all declarator names in `let a = 1, b = 2`
                  while (i < n) {
                    skipWSAndComments();
                    const patStart = i;
                    let pd = 0;
                    while (i < n) {
                      const c2 = code[i];
                      if (pd === 0 && (c2 === '=' || c2 === ',' || c2 === ';' || c2 === '\n')) break;
                      if ('([{'.includes(c2)) pd++;
                      else if (')]}'.includes(c2)) pd = Math.max(0, pd - 1);
                      i++;
                    }
                    const pat = code.slice(patStart, i).trim();
                    for (const nm of collectPatternNames(pat)) decls.add(nm);
                    if (i < n && code[i] === '=') {
                      i++;
                      let vd = 0;
                      while (i < n) {
                        const c3 = code[i];
                        if (c3 === "'" || c3 === '"') { skipString(c3); continue; }
                        if (c3 === '`') { skipTemplate(); continue; }
                        if (vd === 0 && (c3 === ',' || c3 === ';' || c3 === '\n')) break;
                        if ('([{'.includes(c3)) vd++;
                        else if (')]}'.includes(c3)) vd = Math.max(0, vd - 1);
                        i++;
                      }
                    }
                    if (i < n && code[i] === ',') { i++; continue; }
                    break;
                  }
                  i = saved;
                  continue;
                }
                if (!prevNonWS && word === 'class') {
                  const saved = i;
                  skipWSAndComments();
                  const nm = readWord();
                  if (nm) {
                    decls.add(nm);
                    // turn top-level class declaration into function-scoped var binding
                    transformed += code.slice(lastCopy, wordStart) + `var ${nm} = class`;
                    lastCopy = wordStart + 5;
                  }
                  i = saved;
                  continue;
                }
                if (!prevNonWS && word === 'function') {
                  const saved = i;
                  skipWSAndComments();
                  if (code[i] === '*') { i++; skipWSAndComments(); }
                  const nm = readWord();
                  if (nm) decls.add(nm);
                  i = saved;
                  continue;
                }
                if (!prevNonWS && word === 'async') {
                  const saved = i;
                  skipWSAndComments();
                  const next = readWord();
                  if (next === 'function') {
                    skipWSAndComments();
                    const nm = readWord();
                    if (nm) decls.add(nm);
                  }
                  i = saved;
                  continue;
                }
                continue;
              }
              i++;
            }
            const tail = code.slice(stmtStart).trim();
            if (tail) statements.push({ start: stmtStart, end: n, text: tail });
            transformed += code.slice(lastCopy);
            return { transformed, decls: [...decls], statements };
          }

          const AsyncFunction = Object.getPrototypeOf(async function(){}).constructor;

          globalThis.__artemisRunRepl = function(code, done) {
            const { transformed, decls } = scanTopLevel(code);
            // rescan transformed statements so offsets match even after class rewriting
            const { statements } = scanTopLevel(transformed);
            const exportsCode = decls.map(nm => `try { if (typeof ${nm} !== 'undefined') globalThis[${JSON.stringify(nm)}] = ${nm}; } catch {}`).join('\n');
            let body = transformed;
            const last = statements[statements.length - 1];
            if (last) {
              const firstWord = (last.text.match(/^([A-Za-z_$][A-Za-z0-9_$]*)/) || [])[1] || '';
              const looksLikeExpr = !RESERVED.has(firstWord) && !last.text.startsWith('{');
              if (looksLikeExpr) {
                const candidate = transformed.slice(0, last.start) + '\nreturn (' + transformed.slice(last.start, last.end) + ');\n' + transformed.slice(last.end);
                try {
                  new AsyncFunction(`try {\n${candidate}\n} finally {\n${exportsCode}\n}`);
                  body = candidate;
                } catch {}
              }
            }
            let fn;
            try {
              fn = new AsyncFunction(`try {\n${body}\n} finally {\n${exportsCode}\n}`);
            } catch {
              try {
                fn = new AsyncFunction(code);
              } catch (syntaxErr) {
                done(false, '', String(syntaxErr.stack || syntaxErr.message || syntaxErr));
                return;
              }
            }
            Promise.resolve().then(() => fn()).then(
              (val) => {
                const text = val === undefined ? '' : formatValue(val);
                done(true, text, '');
              },
              (err) => {
                done(false, '', String(err?.stack || err?.message || err));
              }
            );
          };
        })();
        """#
}

/// strips Cookie/Authorization headers across HTTP redirects and re-fetches cookies for the target URL
private nonisolated final class FetchRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let credentials: String
    private let tabID: String?
    private let cookieFetcher: @Sendable (URL, String?) async -> [String: String]

    init(
        credentials: String,
        tabID: String?,
        cookieFetcher: @escaping @Sendable (URL, String?) async -> [String: String]
    ) {
        self.credentials = credentials
        self.tabID = tabID
        self.cookieFetcher = cookieFetcher
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
            let scheme = nextURL.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else {
            completionHandler(nil)
            return
        }
        var updated = request
        updated.setValue(nil, forHTTPHeaderField: "Cookie")
        if Self.origin(of: response.url) != Self.origin(of: nextURL) {
            updated.setValue(nil, forHTTPHeaderField: "Authorization")
            updated.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
        }
        guard credentials != "omit" else {
            completionHandler(updated)
            return
        }
        let fetcher = cookieFetcher
        let tabID = self.tabID
        let baseRequest = updated
        Task {
            var redirected = baseRequest
            let cookieHeaders = await fetcher(nextURL, tabID)
            for (k, v) in cookieHeaders { redirected.setValue(v, forHTTPHeaderField: k) }
            completionHandler(redirected)
        }
    }

    private static func origin(of url: URL?) -> String {
        guard let url else { return "" }
        let scheme = (url.scheme ?? "").lowercased()
        let host = (url.host() ?? "").lowercased()
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }
}
