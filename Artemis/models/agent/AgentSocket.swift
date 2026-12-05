// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import Security

nonisolated struct AgentFailure: Error {
    let message: String
    /// a pause for the user's answer, reported to the agent as a result, not an error
    let waitsOnUser: Bool
    init(_ message: String, waitsOnUser: Bool = false) {
        self.message = message
        self.waitsOnUser = waitsOnUser
    }
}

/// the Unix socket the running app serves agent tool calls on, as newline-delimited
/// JSON. both ends are the same binary, so they derive the same path
nonisolated enum AgentSocket {
    static let path = AppStorageLocation.directory.appendingPathComponent("agent.sock").path

    private static func address() -> sockaddr_un? {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8)
        // sun_path is 104 bytes including the terminator
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        return addr
    }

    private static func withAddress(_ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        guard var addr = address() else { return -1 }
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    private static func makeSocket() -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var on: Int32 = 1
        if fd >= 0 { setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) }
        return fd
    }

    /// a blocking connection to the app, or nil with `errno` set when nothing is listening
    static func connect() -> Int32? {
        let fd = makeSocket()
        guard fd >= 0 else { return nil }
        guard withAddress({ Darwin.connect(fd, $0, $1) }) == 0 else {
            let failed = errno
            close(fd)
            errno = failed
            return nil
        }
        return fd
    }

    /// a nonblocking listening socket: dir 0700, socket 0600, any stale file replaced
    static func listen() throws(AgentFailure) -> Int32 {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        chmod(dir, 0o700)
        if let live = connect() {
            close(live)
            throw AgentFailure("Another copy of Artemis is already serving agents.")
        }
        unlink(path)
        guard address() != nil else { throw AgentFailure("The agent socket path is too long: \(path)") }
        let fd = makeSocket()
        guard fd >= 0, withAddress({ bind(fd, $0, $1) }) == 0, chmod(path, 0o600) == 0,
            Darwin.listen(fd, 8) == 0
        else {
            let reason = String(cString: strerror(errno))
            if fd >= 0 { close(fd) }
            throw AgentFailure("Couldn't open the agent socket (\(reason)).")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        return fd
    }

    /// same user and the same code identity as this process; anything unverifiable rejects
    static func peerIsUs(_ fd: Int32) -> Bool {
        var uid = uid_t(), gid = gid_t()
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return false }
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 else { return false }
        let attributes = [kSecGuestAttributeAudit as String: Data(bytes: &token, count: Int(length))]
        var guest: SecCode?, me: SecCode?, staticMe: SecStaticCode?, requirement: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &guest) == errSecSuccess,
            let guest, SecCodeCopySelf([], &me) == errSecSuccess, let me,
            SecCodeCopyStaticCode(me, [], &staticMe) == errSecSuccess, let staticMe,
            SecCodeCopyDesignatedRequirement(staticMe, [], &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecCodeCheckValidity(guest, [], requirement) == errSecSuccess
    }

    static func peerProcess(_ fd: Int32) -> pid_t? {
        var pid = pid_t(), length = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0 ? pid : nil
    }

    /// whether `process` is `ancestor`, or one of its descendants 8 levels down at most
    static func runs(_ process: pid_t, under ancestor: pid_t) -> Bool {
        var pid = process
        for _ in 0..<8 where pid > 1 {
            if pid == ancestor { return true }
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return false }
            pid = pid_t(info.pbi_ppid)
        }
        return false
    }

    static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return }
                offset += n
            }
        }
    }

    static func line(_ object: Any) -> Data {
        var data: Data
        if JSONSerialization.isValidJSONObject(object),
            let encoded = try? JSONSerialization.data(withJSONObject: object)
        {
            data = encoded
        } else {
            let clean = sanitizeJSON(object)
            if JSONSerialization.isValidJSONObject(clean),
                let encoded = try? JSONSerialization.data(withJSONObject: clean)
            {
                data = encoded
            } else if let dict = object as? [String: Any],
                let envelope = dict["result"] as? [String: Any],
                let id = envelope["id"] as? Int,
                let fallback = try? JSONSerialization.data(withJSONObject: [
                    "result": [
                        "id": id,
                        "result": [
                            "content": [["type": "text", "text": "Internal error: result could not be serialized as JSON."]],
                            "isError": true,
                        ],
                    ],
                ])
            {
                data = fallback
            } else {
                data = Data(#"{"error":"serialization_failed"}"#.utf8)
            }
        }
        data.append(0x0A)
        return data
    }

    private static func sanitizeJSON(_ value: Any) -> Any {
        switch value {
        case let dict as [String: Any]:
            var out: [String: Any] = [:]
            for (k, v) in dict { out[k] = sanitizeJSON(v) }
            return out
        case let array as [Any]:
            return array.map(sanitizeJSON)
        case let number as Double:
            return number.isFinite ? number : NSNull()
        case let number as Float:
            return number.isFinite ? number : NSNull()
        case let nsNumber as NSNumber:
            let d = nsNumber.doubleValue
            return d.isFinite ? nsNumber : NSNull()
        case is String, is Bool, is Int, is NSNull:
            return value
        default:
            return String(describing: value)
        }
    }
}

extension Data {
    /// removes and returns each complete newline-terminated line
    nonisolated mutating func takeLines() -> [Data] {
        var lines: [Data] = []
        while let newline = firstIndex(of: 0x0A) {
            lines.append(Data(self[startIndex..<newline]))
            removeSubrange(startIndex...newline)
        }
        return lines
    }
}
