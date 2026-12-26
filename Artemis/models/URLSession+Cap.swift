// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import os

nonisolated extension URLSession {
    struct OverCap: Error {}

    /// `request`'s body, taken a chunk at a time as it arrives, and its response; throws `OverCap` once
    /// the stated or received length passes `cap` bytes, and before any body if `accepts` turns the response down
    func data(
        for request: URLRequest, cap: Int, accepts: @escaping @Sendable (URLResponse) -> Bool = { _ in true }
    ) async throws -> (Data, URLResponse) {
        let reader = CappedReader(cap: cap, accepts: accepts)
        let task = dataTask(with: request)
        task.delegate = reader
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reader.start(task, $0) }
        } onCancel: {
            task.cancel()
        }
    }
}

/// a task delegate: the session's own delegate still decides redirects and challenges
private nonisolated final class CappedReader: NSObject, URLSessionDataDelegate, Sendable {
    typealias Outcome = Result<(Data, URLResponse), Error>

    private struct State {
        var body = Data()
        var response: URLResponse?
        var refusal: Error?
        var waiting: CheckedContinuation<(Data, URLResponse), Error>?
        var outcome: Outcome?
    }

    private let cap: Int
    private let accepts: @Sendable (URLResponse) -> Bool
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(cap: Int, accepts: @escaping @Sendable (URLResponse) -> Bool) {
        self.cap = cap
        self.accepts = accepts
    }

    /// `continuation` resumes on completion, at once if a cancel already ended the task
    func start(_ task: URLSessionDataTask, _ continuation: CheckedContinuation<(Data, URLResponse), Error>) {
        let ended = state.withLock { state in
            if state.outcome == nil { state.waiting = continuation }
            return state.outcome
        }
        if let ended { continuation.resume(with: ended) } else { task.resume() }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let stated = response.expectedContentLength
        let refusal: Error? = if !accepts(response) { URLError(.badServerResponse) } else if stated > cap { URLSession.OverCap() } else { nil }
        state.withLock { state in
            state.response = response
            state.refusal = refusal
            if refusal == nil, stated > 0 { state.body.reserveCapacity(Int(stated)) }
        }
        completionHandler(refusal == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let fits = state.withLock { state in
            if state.refusal == nil, state.body.count + data.count > cap { state.refusal = URLSession.OverCap() }
            if state.refusal == nil { state.body.append(data) }
            return state.refusal == nil
        }
        if !fits { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (waiting, outcome) = state.withLock { state in
            let outcome: Outcome =
                if let error = state.refusal ?? error { .failure(error) }
                else if let response = state.response { .success((state.body, response)) }
                else { .failure(URLError(.badServerResponse)) }
            state.outcome = outcome
            defer { state.waiting = nil }
            return (state.waiting, outcome)
        }
        waiting?.resume(with: outcome)
    }
}
