// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation

/// the unfinished files of running downloads, listed in the data folder so the next launch can delete what a crash
/// left. A private download's is never listed
enum UnfinishedDownloads {
    nonisolated struct Entry: Codable, Equatable, Sendable {
        let path: String
        /// the volume's UUID: a device number changes when a disk is mounted again
        let volume: String
        let file: UInt64

        /// nil unless `path` holds a plain file named as Artemis names unfinished ones, on a volume with a UUID
        init?(_ path: String) {
            var info = stat()
            guard path.contains(/\.[0-9A-F]{8}\.download$/), lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                let volume = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
            else { return nil }
            self.path = path
            self.volume = volume
            file = UInt64(info.st_ino)
        }
    }

    /// no `.bak` beside it, which would keep the names of downloads long finished
    nonisolated static let list = AppStorageLocation.file("Unfinished downloads.json")

    private static var entries: [Entry] = [] {
        didSet {
            guard entries != oldValue else { return }
            let entries = entries
            AppStorageLocation.enqueueDurable {
                if entries.isEmpty { try? FileManager.default.removeItem(at: list) } else { try? JSONEncoder().encode(entries).write(to: list, options: .atomic) }
            }
        }
    }

    static func add(_ entry: Entry) { entries.append(entry) }

    static func forget(_ file: URL) { entries.removeAll { $0.path == file.path } }

    /// deletes what the last run left; must run before this one starts a download
    static func clear() {
        let picked = UserDefaults.standard.string(forKey: AgentBridge.filesKey)
        AppStorageLocation.enqueueDurable {
            let left = (try? Data(contentsOf: list)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
            try? FileManager.default.removeItem(at: list)
            empty(DownloadItem.agentPartials, unless: picked)
            // a network disk that has gone away must not hold up the write queue
            if !left.isEmpty { DispatchQueue.global(qos: .utility).async { delete(left) } }
        }
    }

    /// deletes each file still the very one listed
    nonisolated static func delete(_ left: [Entry]) {
        for entry in left where Entry(entry.path) == entry { unlink(entry.path) }
    }

    /// deletes the plain files in `folder` named as agents' unfinished ones are, unless it is a link or `picked`
    nonisolated static func empty(_ folder: URL, unless picked: String?) {
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { return }
        defer { close(directory) }
        var own = stat(), other = stat(), info = stat()
        guard fstat(directory, &own) == 0 else { return }
        if let picked, stat(picked, &other) == 0, other.st_dev == own.st_dev, other.st_ino == own.st_ino { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasSuffix(".download") && UUID(uuidString: String(name.dropLast(9))) != nil {
            if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG { unlinkat(directory, name, 0) }
        }
    }
}
