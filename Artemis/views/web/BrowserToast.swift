// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import SwiftUI

/// floats at the top-right of the web card for transient feedback
/// (background tab opened, clean URL copied)
struct BrowserToast: View {
    @Environment(TabManager.self) private var tabManager

    var body: some View {
        Group {
            if let toast = tabManager.currentToast {
                capsule(for: toast)
                    .transition(Motion.slide(.top))
            }
        }
        .animation(Motion.pop, value: tabManager.currentToast?.id)
        .padding(14)
        .allowsHitTesting(false)
    }

    private func capsule(for toast: TabManager.ToastInfo) -> some View {
        let appearance = tabManager.currentSpace.appearance
        let accent = appearance.accent

        return HStack(spacing: 8) {
            if toast.isRunning {
                if let progress = toast.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(width: 72)
                        .animation(.linear(duration: 0.15), value: progress)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 16)
                }
            } else {
                Image(systemName: toast.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accent)
            }

            if let detail = toast.detail, !detail.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    Text(toast.message)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)

                    Text(verbatim: detail)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text(toast.message)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular.tint(accent.opacity(0.12)), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(accent.opacity(0.35), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.12), radius: 6, x: 0, y: 2)
        .fixedSize()
    }
}
