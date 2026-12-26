// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import ArtemisKit
import Foundation
import Network

extension SelfTest {
    /// the per-feature switches and an added engine, against a loopback stand-in for the server
    static func testEngines() async {
        let defaults = UserDefaults.standard
        let master = "intelligenceEnabled"
        let ask = Intelligence.askPageKey
        let keys = Intelligence.featureKeys + Intelligence.featureKeys.map(Intelligence.engineKey)
            + [IntelligenceEngine.storageKey, master]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        keys.forEach(defaults.removeObject)
        let anyOn = { Intelligence.featureKeys.contains(where: Intelligence.isOn) }

        record(
            "engines: only naming sorted folders is on in a fresh profile",
            Intelligence.featureKeys.filter(Intelligence.isOn) == [Intelligence.sortTabsKey])
        record("engines: and nothing else can run", !Intelligence.featureKeys.contains { $0 != Intelligence.sortTabsKey && Intelligence.canRun($0) })

        defaults.set(true, forKey: master)
        defaults.set(false, forKey: ask)
        Intelligence.adoptSwitches()
        record(
            "engines: the master switch on carries over to the two features it had, each as stored; newer ones start as in a fresh profile",
            Intelligence.featureKeys.filter(Intelligence.isOn) == [Intelligence.tidyTitlesKey, Intelligence.sortTabsKey]
                && defaults.object(forKey: master) == nil)
        Intelligence.featureKeys.forEach(defaults.removeObject)
        defaults.set(false, forKey: master)
        Intelligence.adoptSwitches()
        record("engines: with the master switch off, everything stays off", !anyOn())

        let stub = EngineStub()
        guard let port = await stub.start() else { return record("engines: the stand-in server starts", false) }
        defer { stub.stop() }
        let local = IntelligenceEngine(
            name: "Stub", baseURL: URL(string: "http://127.0.0.1:\(port)/v1")!, model: "stub-model", wordBudget: 1500)
        let remote = IntelligenceEngine(
            name: "Far", baseURL: URL(string: "https://api.selftest.example/v1")!, model: "far", wordBudget: 6000)
        local.key = "sk-selftest-secret"
        defer { local.key = "" }
        IntelligenceEngine.all = [local, remote]
        let stored = defaults.data(forKey: IntelligenceEngine.storageKey).map { String(decoding: $0, as: UTF8.self) } ?? ""
        record(
            "engines: the key is in the Keychain and not in defaults",
            local.key == "sk-selftest-secret" && stored.contains("stub-model") && !stored.contains("sk-selftest"))
        record(
            "engines: a loopback engine is on this Mac and another names its host",
            local.isOnThisMac && !remote.isOnThisMac && remote.host == "api.selftest.example")
        let listed = try? await local.models(key: local.key)
        record("engines: the server's models are listed", listed == ["stub-model"], "\(listed ?? [])")

        defaults.set(true, forKey: ask)
        defaults.set(UUID().uuidString, forKey: Intelligence.engineKey(ask))
        record("engines: a feature whose engine is gone runs on Apple's model", Intelligence.engine(for: ask) == nil)
        defaults.set(local.id.uuidString, forKey: Intelligence.engineKey(ask))
        record("engines: a feature pointed at an engine can run", Intelligence.canRun(ask))
        record("engines: in a private tab too, on this Mac", Intelligence.canRun(ask, inPrivate: true))

        let page = (0..<1000).map { "w\($0)" }.joined(separator: " ")
        stub.replies = [#"{"answer": "forty-two"}"#]
        var answer = await Intelligence.shared.answer(question: "how many?", pageText: page)
        var asked = stub.requests.last ?? ""
        record("engines: the answer comes from the engine", answer == "forty-two", answer ?? "nil")
        record(
            "engines: the request carries the model, the key and the reply's schema",
            asked.contains("stub-model") && asked.localizedCaseInsensitiveContains("authorization: Bearer sk-selftest-secret")
                && asked.contains("json_schema") && asked.contains("not stated"))
        record(
            "engines: the page is cut to the engine's budget, past the on-device one",
            asked.contains("w999") && Intelligence.fit(page).contains("w699") && !Intelligence.fit(page).contains("w700"))

        stub.replies = ["<think>{\"answer\": \"a guess\"}</think>Here you go:\n```json\n{\"answer\": \"fenced\"}\n```"]
        answer = await Intelligence.shared.answer(question: "how many?", pageText: page)
        record("engines: an object after thoughts and inside a fence is read", answer == "fenced", answer ?? "nil")

        stub.replies = ["I can't answer in JSON."]
        answer = await Intelligence.shared.answer(question: "how many?", pageText: page)
        record("engines: a reply with no object is no answer", answer == nil, answer ?? "nil")

        var misnamed = IntelligenceEngine(name: "Typo", baseURL: local.baseURL, model: "missing", wordBudget: 1500)
        IntelligenceEngine.all = [local, remote, misnamed]
        defaults.set(misnamed.id.uuidString, forKey: Intelligence.engineKey(ask))
        stub.replies = [#"{"answer": "named"}"#]
        let refused = await Intelligence.shared.answer(question: "how many?", pageText: page)
        misnamed.model = "stub-model"
        IntelligenceEngine.all = [local, remote, misnamed]
        answer = await Intelligence.shared.answer(question: "how many?", pageText: page)
        record(
            "engines: a refusal for another reason leaves the format fields in",
            refused == nil && answer == "named" && (stub.requests.last ?? "").contains("response_format"),
            "\(refused ?? "nil") then \(answer ?? "nil")")
        defaults.set(local.id.uuidString, forKey: Intelligence.engineKey(ask))

        stub.refuses = "reasoning_effort"
        stub.replies = [#"{"answer": "shaped"}"#]
        answer = await Intelligence.shared.answer(question: "how many?", pageText: page)
        asked = stub.requests.last ?? ""
        record(
            "engines: a server that refuses the reasoning field is still sent the rest",
            answer == "shaped" && asked.contains("response_format") && asked.contains("temperature"), answer ?? "nil")

        stub.refuses = "response_format"
        stub.replies = [#"{"answer": "plain"}"#]
        answer = await Intelligence.shared.answer(question: "how many?", pageText: page)
        asked = stub.requests.last ?? ""
        record(
            "engines: a server that refuses the format too is asked without it",
            answer == "plain" && !asked.contains("response_format") && !asked.contains("temperature"), answer ?? "nil")

        defaults.set(remote.id.uuidString, forKey: Intelligence.engineKey(ask))
        record(
            "engines: a private tab never asks an engine off this Mac",
            !Intelligence.canRun(ask, inPrivate: true) && Intelligence.canRun(ask))
    }
}

/// a loopback stand-in for an OpenAI-compatible server
final class EngineStub {
    var listener: NWListener?
    /// message contents handed out in order; the last one repeats
    var replies: [String] = []
    /// a field whose presence in a request is answered 400
    var refuses: String?
    private(set) var requests: [String] = []

    func start() async -> UInt16? {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        self.listener = listener
        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated {
                connection.start(queue: .main)
                self.read(connection, Data())
            }
        }
        return await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.resume(returning: listener.port?.rawValue)
                case .failed, .cancelled: continuation.resume(returning: nil)
                default: return
                }
                listener.stateUpdateHandler = nil
            }
            listener.start(queue: .main)
        }
    }

    func stop() { listener?.cancel() }

    func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, _, _ in
            MainActor.assumeIsolated {
                guard let data else { return connection.cancel() }
                let buffer = buffer + data
                let text = String(decoding: buffer, as: UTF8.self)
                guard let head = text.range(of: "\r\n\r\n") else { return self.read(connection, buffer) }
                let length = text[..<head.lowerBound].split(separator: "\r\n")
                    .first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                guard text[head.upperBound...].utf8.count >= length else { return self.read(connection, buffer) }
                self.requests.append(text)
                let (status, body) = self.response(to: text)
                let reply =
                    "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n"
                    + "Connection: close\r\n\r\n\(body)"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    func response(to request: String) -> (status: String, body: String) {
        if request.hasPrefix("GET") { return ("200 OK", #"{"data":[{"id":"stub-model"}]}"#) }
        if !request.contains("stub-model") { return ("400 Bad Request", #"{"error":"no such model"}"#) }
        if let refuses, request.contains(refuses) { return ("400 Bad Request", #"{"error":"unsupported"}"#) }
        let content = replies.count > 1 ? replies.removeFirst() : replies.first ?? ""
        let body = try! JSONSerialization.data(
            withJSONObject: ["choices": [["message": ["role": "assistant", "content": content]]]])
        return ("200 OK", String(decoding: body, as: UTF8.self))
    }
}
#endif
