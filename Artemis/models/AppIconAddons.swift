// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Foundation
import Observation

/// the alternate icons' full-size renders, fetched from artemisbrowser.app when picked; the app
/// carries only their previews, but for a choice that `shipsWhole`
@MainActor @Observable
final class AppIconAddons {
    static let shared = AppIconAddons()

    /// "<choice>-<light|dark>" to its render; tools/icon-addons/add.sh prints these lines
    static var manifest: [String: AddonDownload.Entry] = [
        "aurora-dark": .init(sha256: "fb023290388c9aec1bc5feb4c296f7ea1c05e83af9c5264741e5d612486ea696", size: 443787),
        "aurora-light": .init(sha256: "ce8dd013475b17b44fa25f1d98dc1f670244eb91bc44acae7b04f8199d6afdf9", size: 468681),
        "betelgeuse-dark": .init(sha256: "6efb05ceb628543b8594e5f310839f81f92295998311b531f25595d222be6dbc", size: 449844),
        "betelgeuse-light": .init(sha256: "d0a9da3e5f277d82903611c7a8f0c2f43a183131fe772c39f6588f9571f0290e", size: 468562),
        "cosmicLatte-dark": .init(sha256: "93c73302562766c7e68e567476af64fef887cbd06d5ab010405d6a4cf55b23f4", size: 451103),
        "cosmicLatte-light": .init(sha256: "e83da74533ca792b38fade2c995c2eb97f3eaebb16507e36acc39eb571077d4c", size: 461894),
        "home-dark": .init(sha256: "14b76cc5ad1dc3ea3229265adc596271a01bfd47f220fc2a8deaf450583ba1bb", size: 450190),
        "home-light": .init(sha256: "b08796d342e080c9527d22295158d6d03a3c46cd35920dd933cc7974ca6e3de3", size: 468198),
        "hydrogenAlpha-dark": .init(sha256: "63f2f46e53577cdbf20770f642c7a025d4234148f59df9e196404a43a0dfdfd3", size: 449477),
        "hydrogenAlpha-light": .init(sha256: "35368fb889cb224fb95d0a889960527349ddf623f599ede314595d3a28b551bb", size: 473823),
        "io-dark": .init(sha256: "d55fe8b0e3f88d4780933fa985e5e2311f03d5d56b5805039780971b9fd7a67f", size: 443154),
        "io-light": .init(sha256: "0d33f72b4f091148d2e97bf7432dcddb0d20211510c86026e4bdd44b89eb0087", size: 468931),
        "mars-dark": .init(sha256: "7d90dd5674fe295698b06f9d9df1187616d00f90135e0fada3db75dd7db2789d", size: 445812),
        "mars-light": .init(sha256: "79f0b949e461062d97963a11d06c21dfab20bdf23d792441813800085a644cd2", size: 472735),
        "moon-dark": .init(sha256: "5551e8ccfb4f70990f8df51c3233830d8df197f8aa6d55f282d270b00feae2b0", size: 445201),
        "moon-light": .init(sha256: "ddabc1082ec977fdc8fe4a14962f69a93b40c2ec171e7b0100d6ac609c702cda", size: 459500),
        "nebula-dark": .init(sha256: "175deb44e3ef56af8ebe26104d7f22ea767325d1281f26d0981fbca04225670c", size: 450420),
        "nebula-light": .init(sha256: "71cac8ae3f39e39803cfeda810ee793f85c428562062e69ce2b213e69041b404", size: 472535),
        "neptune-dark": .init(sha256: "bd905fe201bd67dbaab130b6dfc59fdee665fe9b323b88899dc7c83b2f70f923", size: 448614),
        "neptune-light": .init(sha256: "6daa5fcf54493ed845e1fb94caec833d2996fbcd883c2a074cf21665e95cb8f7", size: 471379),
        "oxygenIII-dark": .init(sha256: "19560976f8c14af5fa22aa9daccee4b00ab4c17b99eac42a965411845fb30a83", size: 444582),
        "oxygenIII-light": .init(sha256: "83f8087d83694747a9e5e1a49d72d12e28118b5b9a352817648c44311a59e724", size: 469582),
    ]
    /// each render is served at "<key>-<first 8 of its sha256>.png"
    static var base = URL(string: "https://artemisbrowser.app/icons/")!

    private(set) var fetching: Set<AppIconChoice> = []
    /// the last pick that couldn't be fetched
    private(set) var failed: AppIconChoice?
    private var picked: AppIconChoice?
    private var running: [AppIconChoice: Task<Bool, Never>] = [:]

    private static var folder: URL { AppStorageLocation.directory.appending(path: "AppIcons", directoryHint: .isDirectory) }

    private static func key(_ choice: AppIconChoice, dark: Bool) -> String { "\(choice.rawValue)-\(dark ? "dark" : "light")" }

    /// the full-size render's bytes, only while they match the manifest
    static func data(_ choice: AppIconChoice, dark: Bool) -> Data? {
        let key = key(choice, dark: dark)
        guard let entry = manifest[key], let data = try? Data(contentsOf: folder.appending(path: key + ".png")),
            entry.matches(data)
        else { return nil }
        return data
    }

    /// runs `commit` once the choice's renders are on disk, unless another pick came after it
    func pick(_ choice: AppIconChoice, commit: @escaping () -> Void) {
        picked = choice
        failed = nil
        Task {
            let ok = await fetch(choice)
            guard picked == choice else { return }
            if ok { commit() } else { failed = choice }
        }
    }

    /// true once both renders are verified on disk; a choice the app carries needs none
    func fetch(_ choice: AppIconChoice) async -> Bool {
        guard choice != .bundled, !choice.shipsWhole else { return true }
        if let task = running[choice] { return await task.value }
        let jobs = [false, true].filter { Self.data(choice, dark: $0) == nil }.map { Self.key(choice, dark: $0) }
        guard jobs.allSatisfy({ Self.manifest[$0] != nil }) else { return false }
        guard !jobs.isEmpty else { return true }
        let task = Task {
            for key in jobs {
                let entry = Self.manifest[key]!
                let url = Self.base.appending(path: "\(key)-\(entry.sha256.prefix(8)).png")
                guard await AddonDownload.fetch(url, entry, to: Self.folder.appending(path: key + ".png")) == nil else { return false }
            }
            return true
        }
        running[choice] = task
        fetching.insert(choice)
        let ok = await task.value
        running[choice] = nil
        fetching.remove(choice)
        return ok
    }
}
