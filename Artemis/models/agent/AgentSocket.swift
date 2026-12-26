// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import Security

nonisolated struct AgentFailure: Error, Equatable {
    let message: String
    /// a pause for the user's answer, reported to the agent as a result, not an error
    let waitsOnUser: Bool
    init(_ message: String, waitsOnUser: Bool = false) {
        self.message = message
        self.waitsOnUser = waitsOnUser
    }

    static let stuck = AgentFailure(
        "The page isn't responding. If this was an action, it may still happen once the page recovers, so check with take_snapshot before trying again.")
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
            guard let parent = parent(of: pid) else { return false }
            pid = parent
        }
        return false
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
        return pid_t(info.pbi_ppid)
    }

    /// the signer of the program that started the peer, which must still be its parent once read
    static func launcherSigner(_ fd: Int32) -> String? {
        guard let peer = peerProcess(fd), let launcher = parent(of: peer), launcher > 1 else { return nil }
        let signer = signer(of: launcher)
        return parent(of: peer) == launcher ? signer : nil
    }

    /// "identifier (team)" of a process signed with an Apple-issued developer certificate;
    /// nil when it is unsigned, ad hoc, Apple's own or gone
    static func signer(of pid: pid_t) -> String? {
        var code: SecCode?, staticCode: SecStaticCode?, signing: CFDictionary?, requirement: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess,
            let code, SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
            SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signing) == errSecSuccess,
            let info = signing as? [String: Any],
            let team = info[kSecCodeInfoTeamIdentifier as String] as? String, team.wholeMatch(of: /[A-Z0-9]{10}/) != nil,
            let identifier = info[kSecCodeInfoIdentifier as String] as? String, identifier.wholeMatch(of: /[\w.+-]+/) != nil,
            SecRequirementCreateWithString(
                "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\"" as CFString,
                [], &requirement) == errSecSuccess, let requirement,
            SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        else { return nil }
        return AgentBridge.identity("\(identifier) (\(team))")
    }

    /// false when the rest of `data` can't be written
    @discardableResult
    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }

    /// NaN and infinity become null: JSONSerialization raises on them rather than throwing
    static func line(_ object: Any) -> Data {
        let clean = JSONSerialization.isValidJSONObject(object) ? object : finite(object)
        var data = JSONSerialization.isValidJSONObject(clean)
            ? (try? JSONSerialization.data(withJSONObject: clean)) ?? Data() : Data()
        data.append(0x0A)
        return data
    }

    private static func finite(_ value: Any) -> Any {
        switch value {
        case let dict as [String: Any]: dict.mapValues(finite)
        case let array as [Any]: array.map(finite)
        case let number as NSNumber: number.doubleValue.isFinite ? number : NSNull()
        default: value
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
