// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import JavaScriptCore
import Network
import os

/// places no agent file access reaches, compared lowercased after every link is followed
nonisolated enum CredentialPaths {
    private static let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path.lowercased()
    private static let stores = [
        ".ssh", ".gnupg", ".aws", ".netrc", ".config/gh", ".git-credentials", ".docker", ".kube", ".npmrc", ".pypirc",
        ".config/gcloud", ".zsh_history", ".bash_history", ".zsh_sessions", ".bash_sessions", ".history", ".local/share/fish",
        ".python_history", ".node_repl_history", ".psql_history", ".mysql_history", ".sqlite_history", ".lesshst", ".viminfo",
        "library/keychains", "library/cookies", "library/safari", "library/containers/com.apple.safari",
        "library/application support/firefox", "library/application support/google", "library/application support/chromium",
        "library/application support/bravesoftware", "library/application support/microsoft edge", "library/application support/vivaldi",
        "library/application support/arc", "library/application support/com.operasoftware.opera", "library/application support/orion",
        "library/application support/zen", "library/application support/librewolf", "library/application support/artemis",
        "library/application support/1password", "library/group containers/2bua8c4s2c.com.1password",
        "library/containers/com.1password.1password", "library/application support/bitwarden", "library/containers/com.bitwarden.desktop",
        "library/application support/keepassxc", "library/application support/dashlane", "library/application support/enpass",
        "library/containers/in.sinew.enpass-desktop",
    ].map { home + "/" + $0 } + [AppStorageLocation.directory.resolvingSymlinksInPath().path.lowercased()]
    private static let names: Set = [
        "login data", "login data for account", "logins.json", "key3.db", "key4.db", "cookies", "cookies.sqlite",
        "cookies.binarycookies", "web data", "id_rsa", "id_ecdsa", "id_ed25519", ".netrc", ".git-credentials",
    ]

    /// `url` with its links followed as far as it exists, lowercased
    private static func real(_ url: URL) -> String {
        var probe = url.standardizedFileURL, tail: [String] = []
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" {
            tail.insert(probe.lastPathComponent, at: 0)
            probe.deleteLastPathComponent()
        }
        return tail.reduce(probe.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.standardizedFileURL.path.lowercased()
    }

    static func refuses(_ url: URL) -> Bool {
        let path = real(url)
        return stores.contains { path == $0 || path.hasPrefix($0 + "/") }
            || path.split(separator: "/").contains { names.contains(String($0)) || $0.hasSuffix(".keychain-db") }
    }
}

/// one outside agent's JavaScript session: its globals last between runs, and nothing of it runs between them
nonisolated final class AgentRepl: @unchecked Sendable {
    /// a run's tool call, by name and JSON arguments, through the same gates as the agent's own
    typealias Call = @Sendable (String, String) async throws -> String
    /// the Cookie header for a fetch of a URL, with the `tab` it names, and the httpOnly values in it; throws where its sign-ins are off limits
    typealias Cookies = @Sendable (URL, String?) async throws -> (header: String, hidden: [String])?
    /// the proxy a fetch naming `tab`, or none, goes through: its profile's extension proxy, if one is on
    typealias Proxy = @Sendable (String?) async -> [ProxyConfiguration]

    private let scratch: URL
    private let queue = DispatchQueue(label: "Artemis.Agent.repl")
    private let call: Call
    private let cookies: Cookies
    private let proxy: Proxy
    private var context: JSContext?
    /// bumped as each run ends, so a late timer or reply of an earlier run does nothing
    private var run = 0
    private var running = false
    private var files: [URL] = []
    private var logs: [String] = []
    private var images: [(data: String, mime: String)] = []
    private var timers: [Int: DispatchWorkItem] = [:]
    private var lastTimer = 0
    private var tasks: [UUID: Task<Void, Never>] = [:]
    /// calls and fetches not yet settled, and characters logged, this run
    private var pending = 0, logged = 0
    private var finish: ((Bool, String) -> Void)?
    private let limits = Limits()

    private static let cap = 16 << 20

    /// a run's deadline and memory ceiling, checked on the JavaScript thread while it runs
    fileprivate nonisolated final class Limits {
        var deadline = Date.distantFuture, ceiling: UInt64 = .max, timeout = 0.0
        var over: String?
        let closed = OSAllocatedUnfairLock(initialState: false)

        func exceeded() -> Bool {
            if over == nil, closed.withLock({ $0 }) {
                over = "The session closed."
            } else if over == nil, Date() > deadline {
                over = "The run took over \(Int(timeout)) s, so it stopped and the session's globals were cleared."
            } else if over == nil, AgentRepl.footprint() > ceiling {
                over = "The run used over 512 MB of memory, so it stopped and the session's globals were cleared."
            }
            return over != nil
        }
    }

    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    init(call: @escaping Call, cookies: @escaping Cookies, proxy: @escaping Proxy) {
        scratch = FileManager.default.temporaryDirectory.appending(path: "artemis-repl-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        self.call = call
        self.cookies = cookies
        self.proxy = proxy
    }

    /// ends a running run within 50 ms of its script and removes scratch now, from any thread
    func close() {
        limits.closed.withLock { $0 = true }
        try? FileManager.default.removeItem(at: scratch)
        queue.async { [self] in
            end(false, "The session closed.")
            context = nil
            try? FileManager.default.removeItem(at: scratch)
        }
    }

    /// `files` are the folders beside scratch its file functions reach
    func run(_ code: String, files: [URL], timeout: Double) async -> (text: String, images: [(data: String, mime: String)], failed: Bool) {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard !running else { return continuation.resume(returning: ("Another repl call is still running.", [], true)) }
                running = true
                self.files = files
                logs = []
                logged = 0
                images = []
                let context = self.context ?? makeContext()
                self.context = context
                limits.deadline = Date(timeIntervalSinceNow: timeout)
                limits.ceiling = Self.footprint() + (512 << 20)
                limits.timeout = timeout
                limits.over = nil
                setExecutionTimeLimit(JSContextGetGroup(context.jsGlobalContextRef), 0.05, watch, Unmanaged.passUnretained(limits).toOpaque())
                finish = { [self] ok, text in
                    let output = (logs + (text.isEmpty ? [] : [text])).joined(separator: "\n")
                    continuation.resume(returning: (String(output.prefix(200_000)), images, !ok))
                }
                let ending = run
                queue.asyncAfter(deadline: .now() + timeout) { [self] in
                    guard run == ending, running else { return }
                    _ = overrun()
                }
                let done: @convention(block) (Bool, String) -> Void = { [weak self] ok, text in
                    guard let self, self.run == ending else { return }
                    self.end(ok, text)
                }
                context.setObject(done, forKeyedSubscript: "__done" as NSString)
                if code.contains(/\bawait\b/) {
                    context.setObject(code, forKeyedSubscript: "__code" as NSString)
                    context.evaluateScript("__run(__code, __done)")
                } else {
                    let value = context.evaluateScript(code)
                    if context.exception == nil, !overrun() { context.objectForKeyedSubscript("__settle").call(withArguments: [value as Any, done]) }
                }
                if !overrun(), let exception = context.exception {
                    context.exception = nil
                    end(false, exception.toString() ?? "JavaScript error")
                }
            }
        }
    }

    /// on `queue`: whether the run is past its deadline or memory ceiling, ending it and clearing the globals if so
    private func overrun() -> Bool {
        guard running, limits.exceeded() else { return false }
        context = nil
        end(false, limits.over ?? "")
        return true
    }

    /// on `queue`: the run ends, its timers and outstanding calls with it
    private func end(_ ok: Bool, _ text: String) {
        guard running else { return }
        running = false
        pending = 0
        run += 1
        for timer in timers.values { timer.cancel() }
        timers = [:]
        for task in tasks.values { task.cancel() }
        tasks = [:]
        finish?(ok, text)
        finish = nil
    }

    private func makeContext() -> JSContext {
        let context = JSContext()!
        let log: @convention(block) (String, String) -> Void = { [weak self] level, line in
            guard let self, logged < 100_000 else { return }
            logged += line.count
            logs.append((level == "log" || level == "info" ? "" : "[\(level)] ") + line + (logged < 100_000 ? "" : "\n[later logs dropped]"))
        }
        let timer: @convention(block) (JSValue, Double) -> Int = { [weak self] callback, ms in
            guard let self, timers.count < 1000 else { return 0 }
            lastTimer += 1
            let id = lastTimer, current = run
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.run == current, self.timers.removeValue(forKey: id) != nil, !self.overrun() else { return }
                callback.call(withArguments: [])
                _ = self.overrun()
            }
            timers[id] = work
            queue.asyncAfter(deadline: .now() + max(0, ms) / 1000, execute: work)
            return id
        }
        let clear: @convention(block) (Int) -> Void = { [weak self] id in self?.timers.removeValue(forKey: id)?.cancel() }
        let tool: @convention(block) (String, String, JSValue, JSValue) -> Void = { [weak self] name, json, resolve, reject in
            guard let self else { return }
            answer(resolve, reject) { [call] in try await call(name, json) }
        }
        let fetch: @convention(block) (String, String, JSValue, JSValue) -> Void = { [weak self] url, json, resolve, reject in
            guard let self else { return }
            answer(resolve, reject) { [cookies, proxy] in try await Self.fetch(url, json, cookies, proxy) }
        }
        let fs: @convention(block) (String, String) -> String = { [weak self] op, json in
            let arguments = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
            do { return try self?.file(op, arguments) ?? "{}" } catch { return Self.json(["error": "\(error)"]) }
        }
        let display: @convention(block) (String, String) -> String = { [weak self] image, mime in
            guard let self, images.count < 5 else { return "display shows at most 5 images a run." }
            do {
                let looksLikePath = image.hasPrefix("/") || image.hasPrefix("~") || image.hasPrefix(".")
                let data = looksLikePath ? try read(image) : Data(base64Encoded: image.split(separator: ",").last.map(String.init) ?? "")
                guard let data, data.count <= 10 << 20 else { return "display takes base64 image data or a file path, up to 10 MB." }
                let type = looksLikePath ? (image.lowercased().hasSuffix(".jpg") || image.lowercased().hasSuffix(".jpeg") ? "image/jpeg" : "image/png") : mime
                images.append((data.base64EncodedString(), type))
                return ""
            } catch { return "\(error)" }
        }
        for (name, value) in [
            ("__log", log as Any), ("__timer", timer), ("__clear", clear), ("__tool", tool), ("__fetch", fetch), ("__fs", fs),
            ("__display", display), ("scratch", scratch.path),
        ] {
            context.setObject(value, forKeyedSubscript: name as NSString)
        }
        context.evaluateScript(Self.prelude)
        return context
    }

    /// runs `work` off the queue and settles the promise with its result, unless the run has ended meanwhile
    private func answer(_ resolve: JSValue, _ reject: JSValue, _ work: @escaping @Sendable () async throws -> String) {
        guard pending < 8 else {
            reject.call(withArguments: ["A run has at most 8 calls and fetches waiting at once."])
            return
        }
        pending += 1
        let current = run
        let taskID = UUID()
        tasks[taskID] = Task { [weak self] in
            let result: Result<String, Error>
            do { result = .success(try await work()) } catch { result = .failure(error) }
            self?.queue.async {
                guard let self, self.run == current else { return }
                self.tasks.removeValue(forKey: taskID)
                guard !self.overrun() else { return }
                self.pending -= 1
                switch result {
                case .success(let value): resolve.call(withArguments: [value])
                case .failure(let error): reject.call(withArguments: [(error as? AgentFailure)?.message ?? "\(error)"])
                }
            }
        }
    }

    // MARK: - fetch

    private static func fetch(_ raw: String, _ json: String, _ cookies: @escaping Cookies, _ proxy: Proxy) async throws -> String {
        let url = try webURL(raw)
        let options = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        let tab = options["tab"] as? String, signedIn = options["credentials"] as? String != "omit"
        var request = URLRequest(url: url, timeoutInterval: 30)
        let method = (options["method"] as? String ?? "GET").uppercased()
        guard ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"].contains(method) else {
            throw AgentFailure("fetch sends GET, HEAD, POST, PUT, PATCH or DELETE.")
        }
        request.httpMethod = method
        for (key, value) in options["headers"] as? [String: String] ?? [:] { request.setValue(value, forHTTPHeaderField: key) }
        let hops = Hops(signedIn ? tab : nil, signedIn, cookies)
        if signedIn, let signed = try await cookies(url, tab) {
            request.setValue(signed.header, forHTTPHeaderField: "Cookie")
            hops.hidden.withLock { $0 += signed.hidden }
        }
        if let body = options["body"] as? String { request.httpBody = Data(body.utf8) }
        if let body = options["bodyBase64"] as? String {
            guard let decoded = Data(base64Encoded: body) else {
                throw AgentFailure("bodyBase64 isn't valid base64.")
            }
            request.httpBody = decoded
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.proxyConfigurations = await proxy(tab)
        let session = URLSession(configuration: configuration, delegate: hops, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var (data, response) = try await hops.fetch(request, via: session, cap: cap)
        let http = response as? HTTPURLResponse
        // an httpOnly value sent is never handed back, wherever the reply echoes it
        let hidden = hops.hidden.withLock { $0 }.filter { $0.count >= 4 }
        for value in hidden { data = data.replacing(Data(value.utf8), with: Data("[httpOnly]".utf8)) }
        var headers: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] where !["set-cookie", "set-cookie2", "cookie"].contains("\(key)".lowercased()) {
            headers["\(key)".lowercased()] = hidden.reduce("\(value)") { $0.replacingOccurrences(of: $1, with: "[httpOnly]") }
        }
        var reply: [String: Any] = ["status": http?.statusCode ?? 0, "url": response.url?.absoluteString ?? raw, "headers": headers]
        if options["binary"] as? Bool == true { reply["base64"] = data.base64EncodedString() } else {
            reply["text"] = String(decoding: data, as: UTF8.self)
        }
        return Self.json(reply)
    }

    private static func webURL(_ raw: String?) throws -> URL {
        guard let raw, let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil
        else { throw AgentFailure("fetch only reaches http and https addresses.") }
        return url
    }

    /// each redirect: a web address again, the Cookie header worked out anew, Authorization dropped on leaving the origin;
    /// reads the body in chunks so multi-megabyte responses avoid byte-by-byte AsyncBytes overhead while enforcing `cap`
    private nonisolated final class Hops: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let tab: String?, signedIn: Bool, cookies: Cookies
        /// the httpOnly cookie values sent on any hop
        let hidden = OSAllocatedUnfairLock(initialState: [String]())

        private struct Transfer {
            var cap = AgentRepl.cap
            var task: URLSessionDataTask?
            var response: URLResponse?
            var data = Data()
            var failure: Error?
            var continuation: CheckedContinuation<(Data, URLResponse), Error>?
        }
        private let transfer = OSAllocatedUnfairLock(initialState: Transfer())

        init(_ tab: String?, _ signedIn: Bool, _ cookies: @escaping Cookies) {
            self.tab = tab
            self.signedIn = signedIn
            self.cookies = cookies
        }

        func fetch(_ request: URLRequest, via session: URLSession, cap: Int) async throws -> (Data, URLResponse) {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let task = session.dataTask(with: request)
                    let cancelNow = transfer.withLock { state -> Bool in
                        state.cap = cap
                        state.task = task
                        if let failure = state.failure {
                            continuation.resume(throwing: failure)
                            state.task = nil
                            return true
                        }
                        state.continuation = continuation
                        return false
                    }
                    if cancelNow {
                        task.cancel()
                    } else {
                        task.resume()
                    }
                }
            } onCancel: {
                let toCancel = transfer.withLock { state -> URLSessionDataTask? in
                    if state.failure == nil { state.failure = CancellationError() }
                    let task = state.task
                    state.task = nil
                    return task
                }
                toCancel?.cancel()
            }
        }

        private func finish(error: Error? = nil) {
            let outcome = transfer.withLock { state -> (CheckedContinuation<(Data, URLResponse), Error>?, Result<(Data, URLResponse), Error>) in
                let continuation = state.continuation
                state.continuation = nil
                state.task = nil
                if let failure = state.failure ?? error {
                    state.data.removeAll(keepingCapacity: false)
                    return (continuation, .failure(failure))
                }
                guard let response = state.response else {
                    return (continuation, .failure(URLError(.badServerResponse)))
                }
                let data = state.data
                state.data.removeAll(keepingCapacity: false)
                return (continuation, .success((data, response)))
            }
            outcome.0?.resume(with: outcome.1)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            let allow = transfer.withLock { state -> Bool in
                guard state.failure == nil else { return false }
                if response.expectedContentLength > Int64(state.cap) {
                    state.failure = AgentFailure("The response is over 16 MB.")
                    return false
                }
                if response.expectedContentLength > 0 {
                    state.data.reserveCapacity(min(Int(response.expectedContentLength), 1 << 20))
                }
                state.response = response
                return true
            }
            if allow {
                completionHandler(.allow)
            } else {
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            let ok = transfer.withLock { state -> Bool in
                guard state.failure == nil else { return false }
                guard state.data.count + chunk.count <= state.cap else {
                    state.failure = AgentFailure("The response is over 16 MB.")
                    state.data.removeAll(keepingCapacity: false)
                    return false
                }
                state.data.append(chunk)
                return true
            }
            if !ok { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            finish(error: error)
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let next = try? AgentRepl.webURL(request.url?.absoluteString) else { return completionHandler(nil) }
            var hop = request
            hop.setValue(nil, forHTTPHeaderField: "Cookie")
            let origin = { (url: URL?) in [url?.scheme, url?.host(), url?.port.map(String.init)].map { $0 ?? "" } }
            if origin(response.url) != origin(next) {
                hop.setValue(nil, forHTTPHeaderField: "Authorization")
                hop.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
            }
            guard signedIn else { return completionHandler(hop) }
            Task { [cookies, tab, hop, hidden] in
                var signed = hop
                guard let cookie = try? await cookies(next, tab) else { return completionHandler(signed) }
                signed.setValue(cookie.header, forHTTPHeaderField: "Cookie")
                hidden.withLock { $0 += cookie.hidden }
                completionHandler(signed)
            }
        }
    }

    // MARK: - files

    /// `raw` as a folder's real path and plain names below it: relative paths are in scratch, and no name is empty or starts with "."
    private func place(_ raw: String, in roots: [URL]? = nil) throws -> (root: String, parts: [String]) {
        let expanded = NSString(string: raw).expandingTildeInPath
        for root in roots ?? [scratch] + files {
            guard let real = realpath(root.path, nil) else { continue }
            let base = String(cString: real)
            free(real)
            let rest = expanded.hasPrefix("/") ? [root.path, base].first { expanded == $0 || expanded.hasPrefix($0 + "/") }.map { expanded.dropFirst($0.count) } : Substring(expanded)
            guard let rest else { continue }
            let parts = rest.split(separator: "/").map(String.init)
            guard !parts.contains(where: { $0.hasPrefix(".") }), !CredentialPaths.refuses(Self.url(base, parts))
            else { break }
            return (base, parts)
        }
        throw AgentFailure("Files are only reachable by plain names in scratch (\(scratch.path)) and the folders the user gave agents, never a name starting with “.”, and never a store of passwords, keys or sign-ins.")
    }

    /// `parts` below `root`, opened with no link followed anywhere below the root; -1 and errno on failure
    private static func open(_ root: String, _ parts: some Collection<String>, _ flags: Int32, _ mode: mode_t = 0) -> Int32 {
        let top = Darwin.open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard top >= 0, !parts.isEmpty else { return top }
        defer { Darwin.close(top) }
        return openat(top, parts.joined(separator: "/"), flags | O_NOFOLLOW_ANY | O_CLOEXEC, mode)
    }

    private static func url(_ root: String, _ parts: [String]) -> URL {
        parts.reduce(URL(fileURLWithPath: root)) { $0.appending(component: $1) }
    }

    private static func failure(_ raw: String) -> AgentFailure {
        AgentFailure("Can't reach \(raw): \(String(cString: strerror(errno))).")
    }

    private func read(_ raw: String) throws -> Data {
        let (root, parts) = try place(raw)
        let fd = Self.open(root, parts, O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { throw Self.failure(raw) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw AgentFailure("\(raw) isn't a plain file with a single name.")
        }
        guard let data = try handle.read(upToCount: Self.cap + 1), data.count <= Self.cap else {
            throw AgentFailure("\(raw) is empty or over 16 MB.")
        }
        return data
    }

    private func file(_ op: String, _ arguments: [String: Any]) throws -> String {
        let raw = arguments["path"] as? String ?? ""
        switch op {
        case "read":
            let data = try read(raw)
            return Self.json(["data": arguments["encoding"] as? String == "base64" ? data.base64EncodedString() : String(decoding: data, as: UTF8.self)])
        case "write":
            let (root, parts) = try place(raw), text = arguments["data"] as? String ?? ""
            guard let data = arguments["encoding"] as? String == "base64" ? Data(base64Encoded: text) : Data(text.utf8), data.count <= Self.cap
            else { throw AgentFailure("writeFile takes up to 16 MB of text, or of base64 with encoding 'base64'.") }
            let fd = parts.isEmpty ? -1 : Self.open(root, parts, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            guard fd >= 0 else {
                throw errno == EEXIST ? AgentFailure("\(raw) exists already; agents never replace a file.") : Self.failure(raw)
            }
            try FileHandle(fileDescriptor: fd, closeOnDealloc: true).write(contentsOf: data)
            let url = Self.url(root, parts)
            DownloadItem.quarantine(url, from: nil)
            return Self.json(["path": url.path])
        case "list":
            let (root, parts) = try place(raw)
            let fd = Self.open(root, parts, O_RDONLY | O_DIRECTORY)
            guard fd >= 0, let dir = fdopendir(fd) else {
                if fd >= 0 { Darwin.close(fd) }
                throw Self.failure(raw)
            }
            defer { closedir(dir) }
            let url = Self.url(root, parts)
            var names: [String] = []
            while let entry = readdir(dir) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
                if !name.hasPrefix("."), !CredentialPaths.refuses(url.appending(component: name)) { names.append(name) }
            }
            return Self.json(["entries": names.sorted()])
        case "exists":
            guard let (root, parts) = try? place(raw) else { return Self.json(["exists": false]) }
            let fd = Self.open(root, parts, O_RDONLY | O_NONBLOCK)
            if fd >= 0 { Darwin.close(fd) }
            return Self.json(["exists": fd >= 0])
        case "mkdir":
            let (root, parts) = try place(raw)
            var dir = Self.open(root, [String](), O_RDONLY)
            for part in parts where dir >= 0 {
                let made = mkdirat(dir, part, 0o755) == 0 || errno == EEXIST
                let next = made ? openat(dir, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1
                Darwin.close(dir)
                dir = next
            }
            guard dir >= 0 else { throw Self.failure(raw) }
            Darwin.close(dir)
            return Self.json(["path": Self.url(root, parts).path])
        case "unlink":
            guard let (root, parts) = try? place(raw, in: [scratch]), let name = parts.last else {
                throw AgentFailure("Agents only delete files in scratch.")
            }
            let dir = Self.open(root, parts.dropLast(), O_RDONLY | O_DIRECTORY)
            guard dir >= 0 else { throw Self.failure(raw) }
            defer { Darwin.close(dir) }
            var info = stat()
            guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                unlinkat(dir, name, info.st_mode & S_IFMT == S_IFDIR ? AT_REMOVEDIR : 0) == 0
            else { throw Self.failure(raw) }
            return "{}"
        default:
            throw AgentFailure("Unknown fs operation \(op).")
        }
    }

    private static func json(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private static let prelude = #"""
        (() => {
          const show = v => { try { return typeof v === 'string' ? v : JSON.stringify(v, null, 2) ?? String(v); } catch { return String(v); } };
          const failure = e => String(e?.stack ? `${e}\n${e.stack}` : e);
          const ask = (fn, ...a) => new Promise((resolve, reject) => fn(...a, resolve, e => reject(new Error(e))));
          const fsCall = (op, args) => { const r = JSON.parse(__fs(op, JSON.stringify(args))); if (r.error) throw new Error(r.error); return r; };
          globalThis.console = Object.fromEntries(['log', 'info', 'warn', 'error', 'debug'].map(l => [l, (...a) => __log(l, a.map(show).join(' '))]));
          globalThis.setTimeout = (fn, ms = 0, ...a) => {
            const id = __timer(() => fn(...a), ms);
            if (!id) throw new Error('A run keeps at most 1000 timers.');
            return id;
          };
          globalThis.clearTimeout = id => __clear(id);
          globalThis.sleep = ms => new Promise(r => setTimeout(r, ms));
          globalThis.call = async (tool, args = {}) => ask(__tool, String(tool), JSON.stringify(args));
          globalThis.fetch = async (url, init = {}) => {
            const r = JSON.parse(await ask(__fetch, String(url), JSON.stringify(init)));
            const { text, ...rest } = r;
            return { ...rest, ok: r.status >= 200 && r.status < 300, json: async () => JSON.parse(text), text: async () => text };
          };
          globalThis.fs = {
            readFile: (path, encoding = 'utf8') => fsCall('read', { path, encoding }).data,
            writeFile: (path, data, encoding = 'utf8') => fsCall('write', { path, data: String(data), encoding }).path,
            readdir: path => fsCall('list', { path }).entries,
            exists: path => fsCall('exists', { path }).exists,
            mkdir: path => fsCall('mkdir', { path }).path,
            unlink: path => { fsCall('unlink', { path }); },
          };
          globalThis.display = (image, mimeType = 'image/png') => { const e = __display(String(image), mimeType); if (e) throw new Error(e); };
          globalThis.__settle = (value, done) => Promise.resolve(value).then(v => done(true, v === undefined ? '' : show(v)), e => done(false, failure(e)));
          const AsyncFunction = (async () => {}).constructor;
          globalThis.__run = (code, done) => {
            let fn;
            try { fn = new AsyncFunction(code); } catch (e) { return done(false, failure(e)); }
            __settle(fn(), done);
          };
        })();
        """#
}

/// after each 0.05 s of running script: true stops it, false checks again 0.05 s on
private nonisolated func watch(_ context: JSContextRef?, _ info: UnsafeMutableRawPointer?) -> Bool {
    guard let context, let info, !Unmanaged<AgentRepl.Limits>.fromOpaque(info).takeUnretainedValue().exceeded() else { return true }
    setExecutionTimeLimit(JSContextGetGroup(context), 0.05, watch, info)
    return false
}

@_silgen_name("JSContextGroupSetExecutionTimeLimit")
private nonisolated func setExecutionTimeLimit(
    _ group: JSContextGroupRef, _ limit: Double, _ callback: (@convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool)?,
    _ info: UnsafeMutableRawPointer?)
