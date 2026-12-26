// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// a site's camera, microphone or location question, over the page that asked. no dismiss:
/// WebKit's handler is answered by a button, or refused when the tab closes. input already
/// on its way as it appears must not grant: no key allows, and Allow is dead for `armDelay`.
/// give it the request's id, or the next question inherits its checkbox and live Allow
struct PermissionPrompt: View {
    static let armDelay = Duration.milliseconds(600)

    @Environment(TabManager.self) private var tabManager
    let request: PermissionRequest

    @State private var remember = false
    @State private var armed = false

    private var host: String { SitePermissionStore.asker(request.origin) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ForEach(request.permissions) { permission in
                    Image(systemName: permission.icon)
                        .font(.title3.weight(.medium))
                        .frame(width: 26, height: 26)
                        .background(.contrast.opacity(0.1), in: .circle)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(host)
                        .font(.body.weight(.semibold))
                    Text("wants to \(request.summary).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle("Remember this for \(host)", isOn: $remember)
                .toggleStyle(.checkbox)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Don't Allow") {
                    tabManager.answer(request, .deny, remember: remember)
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glass)
                Button("Allow") {
                    tabManager.answer(request, .allow, remember: remember)
                }
                .buttonStyle(.glassProminent)
                .disabled(!armed)
            }
            .buttonBorderShape(.capsule)
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 6)
        .accessibilityElement(children: .contain)
        // the page stays live under it, so VoiceOver is told rather than moved
        .task {
            try? await Task.sleep(for: Self.armDelay)
            armed = !Task.isCancelled
        }
        .onAppear { AccessibilityNotification.Announcement("\(host) wants to \(request.summary).").post() }
    }
}

extension View {
    /// a page's waiting question at the top left of the page that asked, a permission before an agent's fill.
    /// `panes` is the split on show here, if any
    func pageQuestions(permission: PermissionRequest?, fill: AgentFillRequest?, panes: SplitNode? = nil) -> some View {
        overlay {
            OverAskingPane(panes: panes) {
                if let permission {
                    PermissionPrompt(request: permission).asked(by: permission.tabID).id(permission.id)
                } else if let fill {
                    AgentFillPrompt(request: fill).asked(by: fill.tabID).id(fill.id)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .animation(Motion.panel, value: permission?.id)
        .animation(Motion.panel, value: fill?.id)
    }

    /// on the question itself, so one sliding out stays over its own pane
    fileprivate func asked(by tab: BrowserTab.ID?) -> some View {
        padding(14)
            .transition(Motion.slide(.top))
            .layoutValue(key: AskingTab.self, value: tab)
    }
}

private struct AskingTab: LayoutValueKey {
    static let defaultValue: BrowserTab.ID? = nil
}

/// puts a question at the top left of its tab's pane, moved in as far as it takes to fit the card
private struct OverAskingPane: Layout {
    let panes: SplitNode?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = panes?.paneFrames(in: bounds, gap: splitPaneGap) ?? []
        for question in subviews {
            let pane = frames.first { $0.tab == question[AskingTab.self] }?.rect ?? bounds
            let size = question.sizeThatFits(.unspecified)
            question.place(
                at: CGPoint(
                    x: max(min(pane.minX, bounds.maxX - size.width), bounds.minX),
                    y: max(min(pane.minY, bounds.maxY - size.height), bounds.minY)),
                proposal: .unspecified)
        }
    }
}
