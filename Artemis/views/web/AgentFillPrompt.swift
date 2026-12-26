// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// an outside agent's ask that Artemis fill a saved login, code or card, over the page it is for, with only
/// OK when nothing saved fits. Only these buttons answer it; OK, Escape, a page change and
/// `AgentFillRequest.patience` are Don't Fill. Give it the request's id, or the next ask inherits its pick and live Fill
struct AgentFillPrompt: View {
    let request: AgentFillRequest

    @State private var pick = 0
    @State private var armed = false

    private var icon: String {
        switch request.kind {
        case "card": "creditcard.fill"
        case "code": "number"
        default: "key.fill"
        }
    }

    private var title: String {
        request.labels.isEmpty
            ? "\(request.agent) wants to fill a \(request.thing) on \(request.site)"
            : "Fill your saved \(request.thing) on \(request.site)?"
    }

    private var note: String {
        request.labels.isEmpty ? "You have nothing saved for this page." : "\(request.agent) is asking."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title3.weight(.medium))
                    .frame(width: 26, height: 26)
                    .background(.contrast.opacity(0.1), in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.semibold))
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if request.labels.count > 1 {
                Picker("Fill", selection: $pick) {
                    ForEach(request.labels.indices, id: \.self) { Text(request.labels[$0]).tag($0) }
                }
                .labelsHidden()
            } else if let only = request.labels.first {
                Label(only, systemImage: "person.crop.circle")
                    .font(.subheadline)
            }

            if !request.labels.isEmpty {
                Text("The agent isn't told what goes in.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(request.labels.isEmpty ? "OK" : "Don't Fill") { request.answer(nil) }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
                if !request.labels.isEmpty {
                    Button("Fill") { request.answer(pick) }
                        .buttonStyle(.glassProminent)
                        .disabled(!armed)
                }
            }
            .buttonBorderShape(.capsule)
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 6)
        .accessibilityElement(children: .contain)
        .task {
            try? await Task.sleep(for: PermissionPrompt.armDelay)
            armed = !Task.isCancelled
        }
        .onAppear {
            AccessibilityNotification.Announcement("\(title)\n\(note)").post()
        }
    }
}
