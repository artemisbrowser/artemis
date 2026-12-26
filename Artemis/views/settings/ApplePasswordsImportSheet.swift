// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Apple Passwords' export into one profile: open Passwords, pick or drop the file, then settle
/// what the import kept aside
struct ApplePasswordsImportSheet: View {
    @State var run: ApplePasswordsImportRun
    var onDone: (String) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent {
                        Button("Open Passwords") { openPasswords() }.tooltip("Opens Apple's Passwords app")
                    } label: {
                        InfoLabel(
                            "Export from Passwords",
                            info: "In Passwords, choose File > Export All Passwords to File. That brings passwords and codes, but not passkeys. A Bitwarden or FIDO export (.json) brings passkeys and cards too.")
                    }
                    LabeledContent {
                        Button("Choose File…") { choose() }.disabled(run.isBusy)
                    } label: {
                        InfoLabel("Import the File", info: "A .csv, .json or .zip up to 50 MB. You can also drop it here.")
                    }
                }
                if run.phase != .idle { result }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") {
                    if run.phase == .done { onDone(run.report.text) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(run.isBusy)
            }
            .padding()
        }
        .frame(width: 460, height: 480)
        .overlay {
            if dropping { RoundedRectangle(cornerRadius: Radius.inner(Radius.window, padding: 4)).strokeBorder(.tint, lineWidth: 3).padding(4) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, !run.isBusy else { return false }
            Task { await run.start(url) }
            return true
        } isTargeted: { dropping = $0 }
        .background(CaptureShield())
    }

    @ViewBuilder private var result: some View {
        switch run.phase {
        case .reading:
            Section { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
        case .writing(let done):
            Section { ProgressView(value: done) }
        case .failed(let message):
            Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
        default:
            Section {
                Text(run.report.text)
                if let file = run.file {
                    LabeledContent {
                        Button(run.trashed ? "Moved to Trash" : "Move to Trash") { run.trash() }.disabled(run.trashed)
                    } label: {
                        InfoLabel(
                            file.lastPathComponent,
                            info: "The export holds your passwords in plain text. The Trash keeps it until you empty it.")
                    }
                }
            }
            kept
        }
    }

    @ViewBuilder private var kept: some View {
        let logins = run.report.counts.kept, passkeys = run.report.keptPasskeys
        if !logins.isEmpty || !passkeys.isEmpty {
            Section {
                ForEach(logins.indices, id: \.self) { i in
                    row(logins[i].username, logins[i].origin, kind: "key") { await run.replace(login: i) }
                }
                // row IDs share one space with the logins'
                ForEach(passkeys.indices.map { $0 + logins.count }, id: \.self) { id in
                    let i = id - logins.count
                    row(passkeys[i].passkey.userName, passkeys[i].passkey.rpID, kind: "person.badge.key") {
                        await run.replace(passkey: i)
                    }
                }
            } header: {
                HStack {
                    InfoLabel(
                        "Kept As Is",
                        info: "These differ from what's saved, which is as new or newer. Replace writes the file's copy over it.")
                    Spacer()
                    Button("Replace All") { Task { await run.replace() } }.disabled(run.isBusy)
                }
            }
        }
    }

    private func row(_ user: String, _ site: String, kind: String, replace: @escaping () async -> Void) -> some View {
        LabeledContent {
            Button("Replace") { Task { await replace() } }.disabled(run.isBusy)
        } label: {
            Label(user.isEmpty ? site : "\(user) · \(site)", systemImage: kind).lineLimit(1).truncationMode(.middle)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes =
            [.commaSeparatedText, .json, .zip, .plainText] + [UTType(filenameExtension: "1pux")].compactMap { $0 }
        // a picked file in iCloud-synced Documents can be refused (EPERM); Downloads is reliably readable
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await run.start(url) }
    }

    private func openPasswords() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }
}
