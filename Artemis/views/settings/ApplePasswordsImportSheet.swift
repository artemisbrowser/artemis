// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// guided sheet for importing passwords, 2FA codes, notes, passkeys, and cards from Apple Passwords
struct ApplePasswordsImportSheet: View {
    let profileID: Profile.ID
    var onComplete: (ApplePasswordsImportReport) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var isDropTargeted = false
    @State private var isImporting = false
    @State private var openNote: String?
    @State private var errorMessage: String?
    @State private var importedURL: URL?
    @State private var report: ApplePasswordsImportReport?
    @State private var trashed = false
    @State private var trashError: String?

    private var profileName: String {
        BrowserCore.shared.profile(profileID)?.name ?? "Default"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    stepOne
                    stepTwo
                    if let report {
                        stepThree(report)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: 480)

            Text(
                "macOS restricts live iCloud Keychain access to Apple's own apps. Importing from Passwords gives Artemis instant native autofill and Touch ID unlock for all imported logins."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                if report != nil {
                    Button("Import Another File…") { chooseFile() }
                        .disabled(isImporting)
                }
                Spacer()
                Button(report == nil ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(report == nil ? .cancelAction : .defaultAction)
            }
            .padding(.top, 2)
        }
        .padding(20)
        .frame(width: 460)
        .background(CaptureShield())
    }

    private var header: some View {
        HStack(spacing: 12) {
            appIcon
                .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text("Import from Apple Passwords")
                    .font(.system(size: 15, weight: .semibold))
                Text("Importing into \(profileName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var appIcon: some View {
        if let appURL = ApplePasswordsImport.passwordsAppURL {
            Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                .resizable()
                .interpolation(.high)
                .scaledToFit()
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(.primary.opacity(0.08))
                Image(systemName: "key.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var stepOne: some View {
        stepCard(number: 1, title: "Export from Apple Passwords") {
            VStack(alignment: .leading, spacing: 8) {
                Text("In Passwords, choose File > Export All Passwords to File…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Open Apple Passwords", systemImage: "arrow.up.forward.app") {
                        Task {
                            openNote = nil
                            let opened = await ApplePasswordsImport.openPasswordsApp()
                            if !opened {
                                openNote = "Passwords.app wasn't found. Open System Settings > Passwords to export."
                            }
                        }
                    }
                    .controlSize(.small)
                    if let openNote {
                        Text(openNote)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var stepTwo: some View {
        stepCard(number: 2, title: "Import exported file") {
            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 8) {
                    if isImporting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Importing credentials…")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary)
                        Text("Drop your .csv, .json (CXF), or .zip export here")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                        Button("Choose Export File…") { chooseFile() }
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .padding(.horizontal, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isDropTargeted ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? Color.accentColor : Color.primary.opacity(0.14),
                            style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1, dash: [5, 4])
                        )
                )
                .dropDestination(for: URL.self) { urls, _ in
                    guard !isImporting, let url = urls.first(where: \.isFileURL) else { return false }
                    Task { await runImport(url) }
                    return true
                } isTargeted: { targeted in
                    isDropTargeted = targeted
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func stepThree(_ report: ApplePasswordsImportReport) -> some View {
        stepCard(number: 3, title: "Import summary") {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    summaryRow("Passwords added", value: report.passwordsImported, symbol: "key")
                    if report.passwordsUpdated > 0 {
                        summaryRow("Passwords updated", value: report.passwordsUpdated, symbol: "arrow.triangle.2.circlepath")
                    }
                    if report.totpImported > 0 {
                        summaryRow("2FA verification codes", value: report.totpImported, symbol: "lock.shield")
                    }
                    if report.notesImported > 0 {
                        summaryRow("Notes saved", value: report.notesImported, symbol: "note.text")
                    }
                    if report.passkeysImported > 0 {
                        summaryRow("Passkeys imported", value: report.passkeysImported, symbol: "person.badge.key.fill")
                    }
                    if report.cardsImported > 0 {
                        summaryRow("Payment cards imported", value: report.cardsImported, symbol: "creditcard")
                    }
                    if report.skipped > 0 {
                        summaryRow("Skipped duplicates or empty rows", value: report.skipped, symbol: "minus.circle", muted: true)
                    }
                }

                ForEach(report.warnings, id: \.self) { warning in
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let file = importedURL {
                    Divider()
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(trashed ? "Exported file moved to Trash" : "Delete the unencrypted export")
                                .font(.system(size: 12, weight: .medium))
                            Text(file.lastPathComponent)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        if trashed {
                            Label("In Trash", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        } else {
                            Button("Move Exported File to Trash", role: .destructive) {
                                trashImportedFile(file)
                            }
                            .controlSize(.small)
                        }
                    }
                    if let trashError {
                        Text(trashError)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func stepCard<Content: View>(
        number: Int, title: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(number)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(.primary.opacity(0.08), in: .circle)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            content()
                .padding(.leading, 28)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 12, style: .continuous))
    }

    private func summaryRow(_ label: String, value: Int, symbol: String, muted: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(muted ? .tertiary : .secondary)
                .frame(width: 16)
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(muted ? .secondary : .primary)
            Spacer()
            Text(value.formatted())
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(muted ? .secondary : .primary)
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .json, .zip, .plainText]
        panel.message = "Choose an Apple Passwords export (.csv, .json, or .zip)."
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?
            .resolvingSymlinksInPath()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await runImport(url) }
    }

    private func runImport(_ url: URL) async {
        isImporting = true
        errorMessage = nil
        trashError = nil
        trashed = false
        defer { isImporting = false }
        do {
            let result = try await ApplePasswordsImport.importFile(url, into: profileID)
            importedURL = url
            report = result
            onComplete(result)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func trashImportedFile(_ url: URL) {
        trashError = nil
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            trashed = true
        } catch {
            trashError = "Couldn't move the file to Trash: \(error.localizedDescription)"
        }
    }
}
