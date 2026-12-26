// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AVFoundation
import SwiftUI

extension Addons.ID {
    nonisolated var title: String {
        switch self {
        case .boosts: "Boosts"
        case .devTools: "Developer Tools"
        case .webApps: "Web Apps"
        case .intelligence: "Intelligence"
        case .agent: "Agent"
        case .capture: "Capture"
        case .easels: "Easels"
        }
    }
    nonisolated var symbol: String {
        switch self {
        case .boosts: "bolt.fill"
        case .devTools: "curlybraces"
        case .webApps: "app.badge.fill"
        case .intelligence: "sparkles"
        case .agent: "cursorarrow.rays"
        case .capture: "camera.viewfinder"
        case .easels: "rectangle.3.group"
        }
    }
    var detail: String {
        switch self {
        case .boosts: "Restyle any site, hide what you don't want, and run your own scripts."
        case .devTools: "The Web Inspector, on ⌥⌘I and F12."
        case .webApps: "Give a site its own window and Dock icon, from File › Install as App."
        case .intelligence: "Ask about the page you're on, tidy tab names and more, on Apple's model or your own."
        case .agent: "An agent that works in your tabs when you ask, and lets Claude Code or Codex drive Artemis."
        case .capture: "Screenshot a page, an element or an area, then mark it up, redact it and export it."
        case .easels: "A board in your sidebar for links, pictures, notes and drawings."
        }
    }
    /// what the store's detail view lists it adding
    @MainActor var points: [String] {
        switch self {
        case .boosts: ["Restyle any site with your own CSS.", "Hide the parts of a page you don't want.", "Run your own scripts on a site."]
        case .devTools: ["The Web Inspector, on ⌥⌘I and F12.", "Elements, console, network and more."]
        case .webApps: ["File › Install as App gives a site its own window.", "Each one gets a Dock icon, with its unread badge."]
        case .intelligence: ["Ask about the page you're on.", "Tidy long tab names.", "Runs on Apple's on-device model, or a model you add."]
        case .agent: ["Ask it to do something in your tabs and watch it work.", "Lets Claude Code or Codex drive Artemis."]
        case .capture:
            [
                "Capture an element, an area or the full page, on ⇧⌘2.", "Arrows, text, counters, blur, spotlight and crop, each on one key.",
                "Finds emails, cards and keys on this Mac and covers them.", "Export as PNG, JPEG, HEIC or PDF, to a size limit.",
            ]
        case .easels:
            [
                "New Easel in the sidebar's menu and ⌘T. Each easel is a pinned tab.", "Drag in links, pictures and text from any page, or paste them.",
                "Draw with a pen, boxes, ovals, lines and arrows.",
            ] + (Addons.shared.arcEaselImport ? ["Bring your easels over from Arc's Export All Easels."] : [])
        }
    }
    /// "Included", or what adding it downloads
    var footnote: String {
        let size = (Addons.manifest[self] ?? [:]).values.reduce(0) { $0 + $1.size }
        return size == 0 ? "Included" : "\(size.formatted(.byteCount(style: .file))) download"
    }
    fileprivate var setting: SettingID {
        switch self {
        case .boosts: .boostsAddon
        case .devTools: .devToolsAddon
        case .webApps: .webAppsAddon
        case .intelligence: .intelligenceAddon
        case .agent: .agentAddon
        case .capture: .captureAddon
        case .easels: .easelsAddon
        }
    }
}

extension Addons.Persona {
    var title: String {
        switch self {
        case .developer: "Developer"
        case .automator: "Automator"
        case .assisted: "AI Enthusiast"
        case .minimalist: "Minimalist"
        }
    }
    var symbol: String {
        switch self {
        case .developer: "hammer.fill"
        case .automator: "gearshape.2.fill"
        case .assisted: "sparkles"
        case .minimalist: "leaf.fill"
        }
    }
}

/// features added when wanted, as a store: a card each, and a detail sheet. those with files download them when
/// added and delete them when removed
struct AddonsSettings: View {
    @State private var addons = Addons.shared
    @State private var showing: Addons.ID?

    var body: some View {
        SettingsPage {
            SettingsHero(
                symbol: SettingsPane.addons.symbol, title: "Add-on Store",
                sentence: "Add what you want. Downloads come from artemisbrowser.app and are checked before they're used.")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], spacing: 14) {
                ForEach(Addons.ID.offered, id: \.self) { id in
                    AddonTile(id: id) { showing = id }.settingsAnchor(id.setting)
                }
            }
            if addons.stale {
                Text("Couldn't check for add-on updates lately. The add-ons you have keep working.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: Binding(get: { showing != nil }, set: { if !$0 { showing = nil } })) {
            if let showing { AddonDetail(id: showing) }
        }
        .task { await addons.refreshStore() }
    }
}

/// the add-on in use, else its symbol on a tint
struct AddonScreenshot: View {
    let id: Addons.ID
    var radius: CGFloat = Radius.row

    var body: some View {
        Color.clear
            .aspectRatio(16 / 10, contentMode: .fit)
            .overlay {
                if let image = Addons.shared.screenshot(id) {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(.tint.opacity(0.12))
                        .overlay { Image(systemName: id.symbol).font(.system(size: 30, weight: .semibold)).foregroundStyle(.tint) }
                }
            }
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.primary.opacity(0.08)) }
            .accessibilityElement()
            .accessibilityLabel("\(id.title) in use")
    }
}

/// the add-on's pinned demo, looping, over its picture until the demo is on disk
struct AddonDemo: View {
    let id: Addons.ID
    var radius: CGFloat = Radius.row
    @State private var video: URL?

    var body: some View {
        AddonScreenshot(id: id, radius: radius)
            .overlay {
                if let video {
                    LoopingVideo(url: video)
                        .clipShape(.rect(cornerRadius: radius, style: .continuous))
                        .allowsHitTesting(false)
                        .accessibilityElement()
                        .accessibilityLabel("\(id.title) demo")
                }
            }
            .task { video = await Addons.shared.video(id) }
    }
}

private struct LoopingVideo: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> DemoPlayerView { DemoPlayerView(url) }

    func updateNSView(_ view: DemoPlayerView, context: Context) { view.isStill = context.environment.accessibilityReduceMotion }

    static func dismantleNSView(_ view: DemoPlayerView, coordinator: ()) { view.end() }
}

/// a file played muted, without controls, over and over, only while some of it shows in the key window
/// (or the window whose popover is key);
/// held on a frame otherwise, and on its first under Reduce Motion
final class DemoPlayerView: NSView {
    private let player = AVQueuePlayer()
    private let looper: AVPlayerLooper
    var isStill = false { didSet { updatePlayback() } }

    init(_ url: URL) {
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        super.init(frame: .zero)
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        let film = AVPlayerLayer(player: player)
        film.videoGravity = .resizeAspectFill
        layer = film
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var isPlaying: Bool { player.rate > 0 }
    var shows: Bool {
        guard let window, window.isKeyWindow || NSApp.keyWindow?.parent === window else { return false }
        return window.occlusionState.contains(.visible) && !visibleRect.isEmpty
    }

    override func viewDidMoveToWindow() {
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
            center.addObserver(self, selector: #selector(updatePlayback), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            center.addObserver(self, selector: #selector(updatePlayback), name: NSWindow.didResignKeyNotification, object: window)
            center.addObserver(self, selector: #selector(updatePlayback), name: NSWindow.didBecomeKeyNotification, object: nil)
        }
        if let clip = enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            center.addObserver(self, selector: #selector(updatePlayback), name: NSView.boundsDidChangeNotification, object: clip)
        }
        updatePlayback()
    }

    override func layout() {
        super.layout()
        updatePlayback()
    }

    @objc private func updatePlayback() {
        if shows, !isStill { player.play() } else { player.pause() }
    }

    func end() {
        NotificationCenter.default.removeObserver(self)
        player.pause()
        looper.disableLooping()
    }
}

private struct AddonTile: View {
    let id: Addons.ID
    let open: () -> Void
    @State private var addons = Addons.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 8) {
                    AddonDemo(id: id)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(id.title).font(.body.weight(.semibold))
                        Text(addons.failure(id) ?? id.detail)
                            .font(.caption)
                            .foregroundStyle(addons.failed[id] != nil ? AnyShapeStyle(.error) : AnyShapeStyle(.secondary))
                            .lineLimit(2, reservesSpace: true)
                    }
                    .padding(.horizontal, 6)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("About \(id.title)")
            HStack {
                Text(id.footnote).font(.caption).foregroundStyle(.tertiary)
                Spacer(minLength: 8)
                AddonButton(id: id)
            }
            .padding([.horizontal, .bottom], 6)
        }
        // the picture sits card − row from the edge, so its corners nest in the card's
        .padding(Radius.card - Radius.row)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: Radius.card, style: .continuous))
    }
}

/// a bigger picture and what it adds, with the same button
struct AddonDetail: View {
    let id: Addons.ID
    @State private var addons = Addons.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AddonDemo(id: id, radius: Radius.card)
            HStack(alignment: .firstTextBaseline) {
                Text(id.title).font(.title.bold())
                Spacer()
                AddonButton(id: id)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(id.points, id: \.self) { point in
                    Label(point, systemImage: "checkmark").labelStyle(PointStyle())
                }
            }
            .font(.body)
            if let failure = addons.failure(id) {
                Text(failure).font(.callout).foregroundStyle(.error)
            }
            HStack {
                Text(id.footnote).font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.glass)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private struct PointStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                configuration.icon.font(.subheadline.weight(.bold)).foregroundStyle(.tint)
                configuration.title
            }
        }
    }
}

/// Install, Remove, or Try Again after a failure, by the add-on's state
struct AddonButton: View {
    let id: Addons.ID
    @State private var addons = Addons.shared
    @State private var removing = false

    var body: some View {
        HStack(spacing: 8) {
            if addons.installing.contains(id) {
                ProgressView().controlSize(.small)
            } else if addons.failed[id] != nil, Addons.added.contains(id) {
                Button("Try Again") { Task { await addons.update() } }
                    .accessibilityLabel("Try adding \(id.title) again")
                Button("Remove", role: .destructive) { removing = true }
                    .accessibilityLabel("Remove \(id.title)")
            } else if addons.installed.contains(id) {
                Button("Remove", role: .destructive) { removing = true }
                    .accessibilityLabel("Remove \(id.title)")
            } else {
                Button("Install") { Task { await addons.install(id) } }
                    .buttonStyle(.glassProminent)
                    .accessibilityLabel("Install \(id.title)")
            }
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .confirmationDialog("Remove \(id.title)?", isPresented: $removing) {
            Button("Remove", role: .destructive) { addons.uninstall(id) }
        }
    }
}
