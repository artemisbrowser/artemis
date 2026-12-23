// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import QuartzCore
import SwiftUI

/// Evaluates an `NSView.hitTest(_:)` body on the main actor when AppKit calls in from a
/// nonisolated context under default `MainActor` isolation.
nonisolated func mainThreadHitTest(_ body: @MainActor () -> NSView?) -> NSView? {
    if Thread.isMainThread {
        return MainActor.assumeIsolated(body)
    }
    return DispatchQueue.main.sync {
        MainActor.assumeIsolated(body)
    }
}

/// The Spaces sidebar's discrete stepped width, chrome thresholds, and resize callbacks,
/// read only by isolated leaf views so `MainView` never re-runs during hover or drag.
@Observable final class SidebarLiveWidth {
    /// discrete stepped Spaces sidebar width (`160...448pt`), animated once per step on SwiftUI's render server
    var width: CGFloat
    /// discrete threshold booleans (flip only once on crossing, never 120Hz floats)
    var hidesTrafficLights: Bool
    var hideForward: Bool
    var hasLeadingDockedSeam: Bool
    var hasTrailingDockedSeam: Bool
    var isResizing: Bool = false
    var isHoveringHandle: Bool = false
    var isPanelResizing: Bool = false
    var isHoveringPanelHandle: Bool = false

    @ObservationIgnored var onBeginInteractiveResize: ((CGFloat) -> Void)?
    @ObservationIgnored var onUpdateInteractiveResize: ((CGFloat) -> Void)?
    @ObservationIgnored var onEndInteractiveResize: ((CGFloat) -> Void)?
    @ObservationIgnored var onBeginInteractivePanelResize: ((CGFloat) -> Void)?
    @ObservationIgnored var onUpdateInteractivePanelResize: ((CGFloat) -> Void)?
    @ObservationIgnored var onEndInteractivePanelResize: ((CGFloat) -> Void)?
    @ObservationIgnored var onPrewarmLibraryBlur: ((@escaping () -> Void) -> Void)?

    init(
        _ width: CGFloat,
        hidesTrafficLights: Bool = false,
        hideForward: Bool = false,
        hasLeadingDockedSeam: Bool = true,
        hasTrailingDockedSeam: Bool = false
    ) {
        self.width = width
        self.hidesTrafficLights = hidesTrafficLights
        self.hideForward = hideForward
        self.hasLeadingDockedSeam = hasLeadingDockedSeam
        self.hasTrailingDockedSeam = hasTrailingDockedSeam
    }
}

/// The window's sidebar and web card as AppKit views, each in its own hosting
/// view and placed by frame. Sliding the sidebar moves its view without laying
/// it out, and only the card's host resizes, so no animation frame re-lays out
/// the whole window. The agent panel is a third host on the trailing edge, moved the same way.
struct BrowserShell<Sidebar: View, Content: View, Panel: View>: NSViewRepresentable {
    /// fills what it's offered, sparing SwiftUI an Auto Layout measurement of its subtree
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    struct Placement: Equatable {
        /// the sidebar host's target x along the leading edge, in window points
        var sidebarX: CGFloat
        /// the in-window x where `sidebarHost.frame` stays parked while slides animate purely via layer transform
        var sidebarParkedX: CGFloat
        /// the off-screen x used as the starting origin for an overlay peek (clears shadow)
        var sidebarOverlayHiddenX: CGFloat
        /// whether the sidebar is visible (pinned or peeking)
        var isSidebarRevealed: Bool
        var sidebarWidth: CGFloat
        /// the Spaces sidebar's target width (`160...448pt`, never Library's width)
        var sidebarRigWidth: CGFloat
        /// the resize grip strip beside the sidebar (0 when thin-rim seam handle is used)
        var rigGripWidth: CGFloat = 0
        /// whether the sidebar is collapsed (interactive overlay resize leaves `contentX` untouched)
        var isSidebarCollapsed: Bool = false
        /// whether the sidebar currently floats above the web card (overlay peek, floating Library, or FolderPeek)
        var isSidebarFloatingOverContent: Bool = false
        /// where `contentX` rests when collapsed (0 in fullscreen edge-to-edge, else `edgeInset`)
        var collapsedContentX: CGFloat = 0
        /// whether docked Library is actively sliding so a pure-GPU rectangular mask tracks the seam
        var isLibraryDockedSliding: Bool = false
        /// whether traffic lights are allowed to hide at narrow sidebar widths (`!showsToolbar && !tabsOnTop`)
        var canHideTrafficLights: Bool = true
        /// whether a folder peek currently disables trailing pass-through on the sidebar host
        var hasFolderPeek: Bool = false
        /// hover-only strips at the sidebar host's edges; clicks pass through them
        var sidebarPassLeading: CGFloat
        var sidebarPassTrailing: CGFloat
        /// where the card's host starts; it runs to `contentTrailing` short of the window's trailing edge.
        /// every x is from the leading edge: right to left, the window's right
        var contentX: CGFloat
        var contentTrailing: CGFloat = 0
        /// whether the trailing agent panel is currently docked beside the page (resizes `contentTrailing`)
        var isAgentPanelDocked: Bool = false
        /// how far the panel's host is in from the trailing edge, and its width
        var panelInset: CGFloat = 0
        var panelWidth: CGFloat = 0
        /// set while a mask on the sidebar's host draws the rig's page-side edge; a change springs it
        var edge: PanelEdge?
    }

    struct PanelEdge: Equatable {
        /// from the sidebar host's leading edge
        var x: CGFloat
        var shadow: Double
    }

    /// the state whose changes pick the motion: pinning, peeking, the agent panel, library widening,
    /// and programmatic sidebar width changes
    struct Cause: Equatable {
        var collapsed: Bool
        var overlayVisible: Bool
        var panelOpen: Bool
        var panelFloating: Bool
        var libraryWide: Bool
        var libraryFloating: Bool
        var sidebarWidth: CGFloat
    }

    struct MotionSprings {
        var sidebar: Spring?
        var content: Spring?
        var panel: Spring?
        var widthAnimation: Animation?
    }

    let sidebar: Sidebar
    let content: Content
    let panel: Panel
    let placement: Placement
    let cause: Cause
    let revealDuration: Double
    let sidebarScroll: SidebarScroll
    let liveSidebarWidth: SidebarLiveWidth
    let onMiddleClick: () -> Void
    var contentSignature: AnyHashable? = nil
    var panelSignature: AnyHashable? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(cause: cause, contentSignature: contentSignature, panelSignature: panelSignature)
    }

    func makeNSView(context: Context) -> ShellView<Sidebar, Content, Panel> {
        let view = ShellView(sidebar: sidebar, content: content, panel: panel, liveSidebarWidth: liveSidebarWidth)
        view.sidebarHost.scroll = sidebarScroll
        view.sidebarHost.onMiddleClick = onMiddleClick
        view.sidebarHost.relaysScroll = !cause.libraryWide
        view.move(
            to: placement,
            mirrored: context.environment.layoutDirection == .rightToLeft,
            springs: MotionSprings())
        return view
    }

    func updateNSView(_ view: ShellView<Sidebar, Content, Panel>, context: Context) {
        view.sidebarHost.rootView = sidebar
        view.sidebarHost.relaysScroll = !cause.libraryWide
        view.sidebarHost.onMiddleClick = onMiddleClick
        if contentSignature == nil || contentSignature != context.coordinator.contentSignature {
            view.contentHost.rootView = content
            context.coordinator.contentSignature = contentSignature
        }
        if panelSignature == nil || panelSignature != context.coordinator.panelSignature {
            view.panelHost.rootView = panel
            context.coordinator.panelSignature = panelSignature
        }
        let last = context.coordinator.cause
        context.coordinator.cause = cause
        var springs = MotionSprings()
        if cause.collapsed != last.collapsed {
            let wasPeeking = last.overlayVisible || cause.overlayVisible
            if wasPeeking {
                // pinning from a peeking overlay keeps the sidebar put while the web card glides smoothly
                springs.sidebar = nil
                springs.content = Motion.sidebarSpring
            } else {
                springs.sidebar = Motion.sidebarSpring
                springs.content = Motion.sidebarSpring
            }
        } else if cause.overlayVisible != last.overlayVisible {
            if cause.collapsed {
                // critically damped reveal so zero overshoot can expose a leading web-page sliver
                springs.sidebar = Motion.reduceMotion
                    ? Spring(duration: 0.12, bounce: 0)
                    : Spring(duration: revealDuration, bounce: 0)
            }
        } else if cause.panelOpen != last.panelOpen {
            springs.content = Motion.panelSlideSpring
            springs.panel = Motion.panelSlideSpring
        } else if cause.panelFloating != last.panelFloating, cause.panelOpen {
            springs.content = Motion.panelSlideSpring
        } else if cause.libraryWide != last.libraryWide {
            springs.sidebar = Motion.librarySpring
            if !cause.collapsed, !cause.libraryFloating {
                springs.content = Motion.librarySpring
            }
        } else if cause.libraryFloating != last.libraryFloating, cause.libraryWide {
            springs.content = Motion.librarySpring
        } else if cause.sidebarWidth != last.sidebarWidth {
            if !view.consumeCommittedInteractiveWidth(cause.sidebarWidth) {
                springs.sidebar = Motion.resizeSnapSpring
                springs.content = Motion.resizeSnapSpring
                springs.widthAnimation = Motion.resizeSnap
            }
        }
        if context.transaction.disablesAnimations {
            springs = MotionSprings()
        }
        view.move(
            to: placement,
            mirrored: context.environment.layoutDirection == .rightToLeft,
            springs: springs)
    }

    final class Coordinator {
        var cause: Cause
        var contentSignature: AnyHashable?
        var panelSignature: AnyHashable?
        init(cause: Cause, contentSignature: AnyHashable?, panelSignature: AnyHashable?) {
            self.cause = cause
            self.contentSignature = contentSignature
            self.panelSignature = panelSignature
        }
    }
}

final class ShellView<Sidebar: View, Content: View, Panel: View>: NSView {
    let sidebarHost: PassthroughHostingView<Sidebar>
    let contentHost: NSHostingView<Content>
    let panelHost: NSHostingView<Panel>

    private struct PendingPanelSlide {
        let generation: UInt64
        let contentTrailing: CGFloat
        let panelInset: CGFloat
        let contentSpring: Spring?
        let panelSpring: Spring?
        var remainingHosts: Int
    }

    private struct PendingLibraryPrewarm {
        let generation: UInt64
        var remainingHosts: Int
        let completion: () -> Void
    }

    private let liveSidebarWidth: SidebarLiveWidth
    private var mirrored = false
    private var sidebarParkedX: CGFloat = 0
    private var sidebarRevealed = true
    private var isAnimatingContentWidth = false
    private var isLibraryBlurPrewarmed = false
    private var isInteractiveResizing = false
    /// true after mouseUp until the final 32pt step spring settles so the single WebKit resize + unblur fire on the exact final width
    private var isInteractiveSettling = false
    private var isInteractivePanelResizing = false
    private var committedInteractiveWidth: CGFloat?
    private var pendingWidth: CGFloat?
    private var pendingWidthAnimation: Animation?
    private var pendingThresholdWidth: CGFloat?
    private var pendingThresholdAnimating = false
    private var pendingSyncGeneration: UInt64 = 0
    private var pendingPanelSlideGeneration: UInt64 = 0
    private var pendingPanelSlide: PendingPanelSlide?
    private var pendingPanelSlideTimeout: DispatchWorkItem?
    private var libraryPrewarmGeneration: UInt64 = 0
    private var pendingLibraryPrewarm: PendingLibraryPrewarm?
    private var libraryPrewarmTimeout: DispatchWorkItem?
    private var desiredLeadingDockedSeam: Bool
    private var desiredTrailingDockedSeam: Bool
    private var seamSyncScheduled = false
    private var currentPlacementIsCollapsed = false
    private var currentSidebarFloatingOverContent = false
    private var currentCollapsedContentX: CGFloat = 0
    private var currentSidebarRigWidth: CGFloat = CGFloat(WindowChrome.sidebarDefaultWidth)
    private var currentPlacementIsAgentPanelDocked = false
    private var currentPanelOpen = false
    private var isLibraryDockedSliding = false
    private var currentRigGripWidth: CGFloat = 0
    private var currentCanHideTrafficLights = true
    private var currentHasFolderPeek = false
    private var currentPassLeading: CGFloat = 0
    private var sidebarX = Glide()
    private var sidebarWidth = Glide()
    private var contentX = Glide()
    private var contentTrailing = Glide()
    private var panelInset = Glide()
    private var panelWidth: CGFloat = 0
    private var link: CADisplayLink?
    private var edge: BrowserShell<Sidebar, Content, Panel>.PanelEdge?
    /// hardware-clipped container (`masksToBounds = true`) holding `edgeShadow` and `sidebarHost`;
    /// sits strictly below `contentHost` when docked/collapsing and above `panelHost` when floating
    private let sidebarClip = SidebarClipContainerView()
    private var sidebarClipAboveContent = false
    /// the edge's shadow, under the masked host and moved with it
    private let edgeShadow = InertView()
    private var lastEdgeShadowSize: CGSize = .zero
    private var edgeSlides = 0

    init(sidebar: Sidebar, content: Content, panel: Panel, liveSidebarWidth: SidebarLiveWidth) {
        sidebarHost = PassthroughHostingView(rootView: sidebar)
        contentHost = NSHostingView(rootView: content)
        panelHost = NSHostingView(rootView: panel)
        self.liveSidebarWidth = liveSidebarWidth
        self.desiredLeadingDockedSeam = liveSidebarWidth.hasLeadingDockedSeam
        self.desiredTrailingDockedSeam = liveSidebarWidth.hasTrailingDockedSeam
        super.init(frame: .zero)
        // frames are set here, so the hosts publish no sizing constraints, and
        // the window's hidden titlebar is no safe area to them
        contentHost.sizingOptions = []
        contentHost.safeAreaRegions = []
        sidebarHost.sizingOptions = []
        sidebarHost.safeAreaRegions = []
        panelHost.sizingOptions = []
        panelHost.safeAreaRegions = []
        sidebarClip.wantsLayer = true
        sidebarClip.clipsToBounds = true
        sidebarClip.autoresizesSubviews = false
        sidebarClip.layer?.masksToBounds = true
        edgeShadow.wantsLayer = true
        sidebarHost.wantsLayer = true
        sidebarClip.addSubview(edgeShadow)
        sidebarClip.addSubview(sidebarHost)
        // Docked sidebar starts strictly underneath `contentHost` so fast collapses or rapid toggles
        // can never bleed tab buttons or chrome over the web page.
        addSubview(sidebarClip)
        addSubview(contentHost)
        addSubview(panelHost)
        liveSidebarWidth.onBeginInteractiveResize = { [weak self] initialWidth in
            self?.beginInteractiveResize(initialWidth: initialWidth)
        }
        liveSidebarWidth.onUpdateInteractiveResize = { [weak self] width in
            self?.updateInteractiveResize(to: width)
        }
        liveSidebarWidth.onEndInteractiveResize = { [weak self] finalWidth in
            self?.endInteractiveResize(finalWidth: finalWidth)
        }
        liveSidebarWidth.onBeginInteractivePanelResize = { [weak self] initialWidth in
            self?.beginInteractivePanelResize(initialWidth: initialWidth)
        }
        liveSidebarWidth.onUpdateInteractivePanelResize = { [weak self] width in
            self?.updateInteractivePanelResize(to: width)
        }
        liveSidebarWidth.onEndInteractivePanelResize = { [weak self] finalWidth in
            self?.endInteractivePanelResize(finalWidth: finalWidth)
        }
        liveSidebarWidth.onPrewarmLibraryBlur = { [weak self] completion in
            self?.prewarmLibraryBlur(completion: completion)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// returns true once when SwiftUI commits the width an interactive drag already settled on
    func consumeCommittedInteractiveWidth(_ width: CGFloat) -> Bool {
        guard let committed = committedInteractiveWidth else { return false }
        committedInteractiveWidth = nil
        return abs(committed - width) <= 0.5
    }

    func beginInteractiveResize(initialWidth: CGFloat) {
        let now = CACurrentMediaTime()
        let w = CGFloat(WindowChrome.snappedSidebarWidth(Double(initialWidth)))
        invalidatePendingLiveSidebarSync()
        // An overlay drag leaves the page width alone. Its end handler will not
        // remove the snapshot, so the existing width slide must finish normally.
        if !currentPlacementIsCollapsed {
            cancelPendingPanelSlideGate()
            cancelLibraryPrewarm()
            isAnimatingContentWidth = false
            isLibraryBlurPrewarmed = false
        }
        isInteractiveResizing = true
        isInteractiveSettling = false
        committedInteractiveWidth = nil
        liveSidebarWidth.isResizing = true
        if abs(liveSidebarWidth.width - w) > 0.001 {
            liveSidebarWidth.width = w
        }
        if !currentPlacementIsCollapsed {
            if contentX.isVisuallySettled(at: now) {
                contentX.set(w + currentRigGripWidth, spring: nil, at: now)
            }
            beginWebHostBlurResize(anchorTrailing: !mirrored, fadeInDuration: 0.10)
        }
        applyInteractivePassThrough(for: w)
        place(at: now)
    }

    func updateInteractiveResize(to rawWidth: CGFloat) {
        guard isInteractiveResizing else { return }
        let now = CACurrentMediaTime()
        let w = CGFloat(WindowChrome.snappedSidebarWidth(Double(rawWidth)))
        // Mutate `liveSidebarWidth.width` once per discrete 32pt step so SwiftUI evaluates the sidebar
        // once per step and runs all layout/reflow interpolation on the GPU render server.
        if abs(liveSidebarWidth.width - w) > 0.001 {
            withAnimation(Motion.interactiveStep) {
                liveSidebarWidth.width = w
            }
        }
        if !currentPlacementIsCollapsed {
            // `WKWebView` stays size-frozen under the 1-shot pre-blurred snapshot for the entire drag
            // (zero mid-drag DOM reflows); only `contentX` glides smoothly at display refresh rate per step.
            contentX.set(w + currentRigGripWidth, spring: Motion.interactiveStepSpring, at: now)
        }
        syncThresholds(for: w, interactive: true)
        applyInteractivePassThrough(for: w)
        place(at: now)
        ensureDisplayLink(at: now)
    }

    func endInteractiveResize(finalWidth rawWidth: CGFloat) {
        guard isInteractiveResizing else { return }
        let now = CACurrentMediaTime()
        let w = CGFloat(WindowChrome.snappedSidebarWidth(Double(rawWidth)))
        isInteractiveResizing = false
        invalidatePendingLiveSidebarSync()
        committedInteractiveWidth = w
        if abs(liveSidebarWidth.width - w) > 0.001 {
            withAnimation(Motion.interactiveStep) {
                liveSidebarWidth.width = w
            }
        }
        if !currentPlacementIsCollapsed {
            contentX.set(w + currentRigGripWidth, spring: Motion.interactiveStepSpring, at: now)
        }
        syncThresholds(for: w, interactive: false)
        applyInteractivePassThrough(for: w)
        let settled = currentPlacementIsCollapsed || contentX.isVisuallySettled(at: now)
        if settled {
            if !currentPlacementIsCollapsed {
                contentX.snapToTarget()
            }
            isInteractiveSettling = false
            liveSidebarWidth.isResizing = false
            place(at: now)
            if !currentPlacementIsCollapsed {
                flushContentLayoutForCommit()
                endWebHostBlurResize(immediate: false)
            }
            syncDockedSeams(at: now)
        } else {
            // let the final 32pt step spring finish gliding smoothly before committing the single WebKit resize
            isInteractiveSettling = true
            place(at: now)
            ensureDisplayLink(at: now)
        }
    }

    func beginInteractivePanelResize(initialWidth: CGFloat) {
        let now = CACurrentMediaTime()
        let w = initialWidth.rounded()
        // Only a docked panel takes over the page resize. Transfer an active
        // sidebar settle so it cannot dissolve the snapshot during this drag.
        if currentPlacementIsAgentPanelDocked {
            handOffInteractiveSettleForBlurSlide()
            cancelPendingPanelSlideGate()
            cancelLibraryPrewarm()
            isAnimatingContentWidth = false
            isLibraryBlurPrewarmed = false
        }
        isInteractivePanelResizing = true
        liveSidebarWidth.isPanelResizing = true
        panelWidth = w
        panelInset.set(w, spring: nil, at: now)
        if currentPlacementIsAgentPanelDocked {
            contentTrailing.set(w, spring: nil, at: now)
            beginWebHostBlurResize(anchorTrailing: mirrored, fadeInDuration: 0.10)
        }
        place(at: now)
    }

    func updateInteractivePanelResize(to rawWidth: CGFloat) {
        guard isInteractivePanelResizing else { return }
        let now = CACurrentMediaTime()
        let w = rawWidth.rounded()
        panelWidth = w
        panelInset.set(w, spring: nil, at: now)
        if currentPlacementIsAgentPanelDocked {
            contentTrailing.set(w, spring: nil, at: now)
        }
        place(at: now)
    }

    func endInteractivePanelResize(finalWidth rawWidth: CGFloat) {
        guard isInteractivePanelResizing else { return }
        let now = CACurrentMediaTime()
        let w = rawWidth.rounded()
        isInteractivePanelResizing = false
        liveSidebarWidth.isPanelResizing = false
        panelWidth = w
        panelInset.set(w, spring: nil, at: now)
        if currentPlacementIsAgentPanelDocked {
            contentTrailing.set(w, spring: nil, at: now)
        }
        place(at: now)
        if currentPlacementIsAgentPanelDocked {
            flushContentLayoutForCommit()
            endWebHostBlurResize(immediate: false)
        }
        syncDockedSeams(at: now)
    }

    private func handOffInteractiveSettleForBlurSlide() {
        guard isInteractiveSettling else { return }
        isInteractiveSettling = false
        liveSidebarWidth.isResizing = false
    }

    private func finishInteractiveSettle(at now: CFTimeInterval, immediate: Bool = false) {
        guard isInteractiveSettling else { return }
        isInteractiveSettling = false
        liveSidebarWidth.isResizing = false
        if !currentPlacementIsCollapsed, !contentX.isSettled(at: now) {
            contentX.snapToTarget()
        }
        place(at: now)
        if !currentPlacementIsCollapsed {
            flushContentLayoutForCommit()
            endWebHostBlurResize(immediate: immediate)
        }
        syncDockedSeams(at: now)
    }

    private func cancelPendingPanelSlideGate() {
        pendingPanelSlideGeneration &+= 1
        pendingPanelSlideTimeout?.cancel()
        pendingPanelSlideTimeout = nil
        pendingPanelSlide = nil
    }

    private func cancelLibraryPrewarm() {
        libraryPrewarmGeneration &+= 1
        libraryPrewarmTimeout?.cancel()
        libraryPrewarmTimeout = nil
        pendingLibraryPrewarm = nil
    }

    func prewarmLibraryBlur(completion: @escaping () -> Void) {
        cancelLibraryPrewarm()
        if isInteractiveResizing || isInteractivePanelResizing {
            DispatchQueue.main.async(execute: completion)
            return
        }
        var visibleHosts: [WebHostView] = []
        forEachWebHost(in: contentHost) { host in
            if !host.isHidden && !host.isHiddenOrHasHiddenAncestor {
                visibleHosts.append(host)
            }
        }
        guard !visibleHosts.isEmpty else {
            DispatchQueue.main.async(execute: completion)
            return
        }
        isLibraryBlurPrewarmed = true
        let generation = libraryPrewarmGeneration
        // Hold a +1 sentinel across the synchronous loop so hosts finishing inline
        // never invoke `completion` before the loop finishes.
        pendingLibraryPrewarm = PendingLibraryPrewarm(
            generation: generation,
            remainingHosts: visibleHosts.count + 1,
            completion: completion)
        for host in visibleHosts {
            host.beginBlurResize(anchorTrailing: !mirrored, fadeInDuration: 0.05) { [weak self] in
                self?.handleLibraryPrewarmHostReady(generation: generation)
            }
        }
        if var pending = pendingLibraryPrewarm, pending.generation == generation {
            pending.remainingHosts -= 1
            if pending.remainingHosts <= 0 {
                // All visible hosts finished synchronously: defer one turn to preserve Commit 0 -> Commit 1 ordering.
                pendingLibraryPrewarm = nil
                DispatchQueue.main.async(execute: completion)
            } else {
                pendingLibraryPrewarm = pending
                let timeout = DispatchWorkItem { [weak self] in
                    self?.completeLibraryPrewarm(generation: generation)
                }
                libraryPrewarmTimeout = timeout
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.055, execute: timeout)
            }
        }
    }

    private func handleLibraryPrewarmHostReady(generation: UInt64) {
        guard var pending = pendingLibraryPrewarm, pending.generation == generation else { return }
        pending.remainingHosts -= 1
        if pending.remainingHosts <= 0 {
            completeLibraryPrewarm(generation: generation)
        } else {
            pendingLibraryPrewarm = pending
        }
    }

    private func completeLibraryPrewarm(generation: UInt64) {
        guard let pending = pendingLibraryPrewarm, pending.generation == generation else { return }
        pendingLibraryPrewarm = nil
        libraryPrewarmTimeout?.cancel()
        libraryPrewarmTimeout = nil
        pending.completion()
    }

    private func handlePanelSlideHostReady(generation: UInt64) {
        guard var pending = pendingPanelSlide, pending.generation == generation else { return }
        pending.remainingHosts -= 1
        if pending.remainingHosts <= 0 {
            launchPendingPanelSlide(generation: generation)
        } else {
            pendingPanelSlide = pending
        }
    }

    private func launchPendingPanelSlide(generation: UInt64) {
        guard let pending = pendingPanelSlide, pending.generation == generation else { return }
        pendingPanelSlide = nil
        pendingPanelSlideTimeout?.cancel()
        pendingPanelSlideTimeout = nil
        let launchNow = CACurrentMediaTime()
        if !isInteractivePanelResizing {
            contentTrailing.set(pending.contentTrailing, spring: pending.contentSpring, at: launchNow)
            panelInset.set(pending.panelInset, spring: pending.panelSpring, at: launchNow)
        }
        place(at: launchNow)
        syncDockedSeams(at: launchNow)
        if isAnimatingContentWidth,
           contentX.isVisuallySettled(at: launchNow),
           contentTrailing.isVisuallySettled(at: launchNow)
        {
            finishWebHostResize(at: launchNow)
        }
        ensureDisplayLink(at: launchNow)
    }

    private func syncDockedSeams(at now: CFTimeInterval) {
        let leading = !currentPlacementIsCollapsed
            || (isAnimatingContentWidth && !contentX.isVisuallySettled(at: now))
        let trailing = currentPlacementIsAgentPanelDocked
            || contentTrailing.value(at: now) > 0.5
            || (isAnimatingContentWidth && !contentTrailing.isVisuallySettled(at: now))
            || pendingPanelSlide != nil
        scheduleDockedSeamSync(leading: leading, trailing: trailing)
    }

    private func scheduleDockedSeamSync(leading: Bool, trailing: Bool) {
        desiredLeadingDockedSeam = leading
        desiredTrailingDockedSeam = trailing
        guard liveSidebarWidth.hasLeadingDockedSeam != leading
            || liveSidebarWidth.hasTrailingDockedSeam != trailing
        else { return }
        guard !seamSyncScheduled else { return }
        seamSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.seamSyncScheduled = false
            if self.liveSidebarWidth.hasLeadingDockedSeam != self.desiredLeadingDockedSeam {
                self.liveSidebarWidth.hasLeadingDockedSeam = self.desiredLeadingDockedSeam
            }
            if self.liveSidebarWidth.hasTrailingDockedSeam != self.desiredTrailingDockedSeam {
                self.liveSidebarWidth.hasTrailingDockedSeam = self.desiredTrailingDockedSeam
            }
        }
    }

    /// Guarantees `PageStackView` and `WebHostView` hold the exact final settled bounds before
    /// `endBlurResize` commits the single `WKWebView.frame` update.
    private func flushContentLayoutForCommit() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentHost.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }

    private func ensureDisplayLink(at now: CFTimeInterval) {
        guard window != nil else { return }
        if !isSettled(at: now), link == nil {
            let link = displayLink(target: self, selector: #selector(step))
            if let maximum = window?.screen?.maximumFramesPerSecond, maximum > 60, !Motion.reduceMotion {
                let peak = Float(maximum)
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: peak, preferred: peak)
            }
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    private func applyInteractivePassThrough(for width: CGFloat) {
        let passTrailing: CGFloat = currentHasFolderPeek
            ? 0
            : max(sidebarWidth.target - (currentPassLeading + width + currentRigGripWidth), 0)
        sidebarHost.passLeading = mirrored ? passTrailing : currentPassLeading
        sidebarHost.passTrailing = mirrored ? currentPassLeading : passTrailing
    }

    private func invalidatePendingLiveSidebarSync() {
        pendingSyncGeneration &+= 1
        pendingWidth = nil
        pendingWidthAnimation = nil
        pendingThresholdWidth = nil
        pendingThresholdAnimating = false
    }

    private func computedThresholds(for width: CGFloat, interactive: Bool) -> (hidesTrafficLights: Bool, hideForward: Bool) {
        let nextHideLights: Bool
        if !currentCanHideTrafficLights {
            nextHideLights = false
        } else if interactive {
            nextHideLights = liveSidebarWidth.hidesTrafficLights ? (width < 244) : (width < 236)
        } else {
            nextHideLights = width < 240
        }
        let nextHideForward: Bool
        if interactive {
            nextHideForward = liveSidebarWidth.hideForward ? (width < 194) : (width < 186)
        } else {
            nextHideForward = width < 190
        }
        return (nextHideLights, nextHideForward)
    }

    private func syncThresholds(for width: CGFloat, interactive: Bool) {
        let (nextHideLights, nextHideForward) = computedThresholds(for: width, interactive: interactive)
        if liveSidebarWidth.hidesTrafficLights != nextHideLights {
            liveSidebarWidth.hidesTrafficLights = nextHideLights
        }
        if liveSidebarWidth.hideForward != nextHideForward {
            liveSidebarWidth.hideForward = nextHideForward
        }
    }

    private func scheduleLiveSidebarSync(for width: CGFloat, widthAnimation: Animation?) {
        let widthChanged = abs(liveSidebarWidth.width - width) > 0.001
        let (nextHideLights, nextHideForward) = computedThresholds(for: width, interactive: false)
        let thresholdsChanged =
            liveSidebarWidth.hidesTrafficLights != nextHideLights
            || liveSidebarWidth.hideForward != nextHideForward

        guard widthChanged || thresholdsChanged else {
            invalidatePendingLiveSidebarSync()
            return
        }

        let samePendingWidth = pendingWidth.map { abs($0 - width) <= 0.001 } ?? false
        if widthChanged {
            pendingWidth = width
            if let widthAnimation {
                pendingWidthAnimation = widthAnimation
            } else if !samePendingWidth {
                pendingWidthAnimation = nil
            }
        } else {
            pendingWidth = nil
            pendingWidthAnimation = nil
        }

        pendingThresholdWidth = width
        pendingThresholdAnimating = pendingWidthAnimation != nil

        pendingSyncGeneration &+= 1
        let gen = pendingSyncGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingSyncGeneration == gen, !self.isInteractiveResizing else { return }
            let targetWidth = self.pendingWidth
            let targetAnimation = self.pendingWidthAnimation
            let targetThresholdWidth = self.pendingThresholdWidth
            let shouldAnimateWidth = self.pendingThresholdAnimating
            self.pendingWidth = nil
            self.pendingWidthAnimation = nil
            self.pendingThresholdWidth = nil
            self.pendingThresholdAnimating = false

            if let targetWidth, abs(self.liveSidebarWidth.width - targetWidth) > 0.001 {
                if shouldAnimateWidth, let targetAnimation {
                    withAnimation(targetAnimation) {
                        self.liveSidebarWidth.width = targetWidth
                    }
                } else {
                    self.liveSidebarWidth.width = targetWidth
                }
            }
            if let targetThresholdWidth {
                self.syncThresholds(for: targetThresholdWidth, interactive: false)
            }
        }
    }

    func move(
        to placement: BrowserShell<Sidebar, Content, Panel>.Placement,
        mirrored: Bool,
        springs: BrowserShell<Sidebar, Content, Panel>.MotionSprings
    ) {
        let now = CACurrentMediaTime()
        let wasRevealed = sidebarRevealed
        let wasLibraryDockedSliding = isLibraryDockedSliding
        let wasPlacementCollapsed = currentPlacementIsCollapsed
        // a sidebar leaving the window drops the keyboard its own fields hold,
        // and nothing else's. deferred: resigning a SwiftUI field writes its state
        if wasRevealed, !placement.isSidebarRevealed {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window,
                    (window.firstResponder as? NSView)?.isDescendant(of: sidebarHost) == true
                else { return }
                window.makeFirstResponder(nil)
            }
        }
        if isInteractiveResizing, placement.isSidebarCollapsed != currentPlacementIsCollapsed {
            endInteractiveResize(finalWidth: liveSidebarWidth.width)
        }
        if isInteractivePanelResizing,
            placement.panelInset <= 0.5 || placement.isAgentPanelDocked != currentPlacementIsAgentPanelDocked
        {
            endInteractivePanelResize(finalWidth: panelWidth)
        }

        let currentContentX = contentX.value(at: now)
        let currentContentTrailing = contentTrailing.value(at: now)
        let currentContentW = max(bounds.width - currentContentX - currentContentTrailing, 0)
        let targetContentW = max(bounds.width - placement.contentX - placement.contentTrailing, 0)
        let contentWidthDelta = abs(targetContentW - currentContentW)
        let leadingDelta = abs(placement.contentX - currentContentX)
        let trailingDelta = abs(placement.contentTrailing - currentContentTrailing)
        let startsAnimatedContentSlide = !isInteractiveResizing && !isInteractivePanelResizing
            && springs.content != nil && contentWidthDelta > 0.5 && bounds.width > 0
        let startsLibraryPrewarm = !isInteractiveResizing && !isInteractivePanelResizing
            && !isAnimatingContentWidth && !startsAnimatedContentSlide
            && !wasLibraryDockedSliding && placement.isLibraryDockedSliding

        if isInteractiveSettling {
            if startsAnimatedContentSlide || startsLibraryPrewarm {
                // Hand off cleanly into the new slide without tearing down the active blur shield.
                handOffInteractiveSettleForBlurSlide()
            } else if placement.isSidebarCollapsed != wasPlacementCollapsed || placement.isLibraryDockedSliding {
                finishInteractiveSettle(at: now, immediate: true)
            }
        }

        sidebarRevealed = placement.isSidebarRevealed
        sidebarParkedX = placement.sidebarParkedX
        currentPlacementIsCollapsed = placement.isSidebarCollapsed
        currentSidebarFloatingOverContent = placement.isSidebarFloatingOverContent
        currentCollapsedContentX = placement.collapsedContentX
        currentSidebarRigWidth = placement.sidebarRigWidth
        currentPlacementIsAgentPanelDocked = placement.isAgentPanelDocked
        currentPanelOpen = placement.panelInset > 0.5
        isLibraryDockedSliding = placement.isLibraryDockedSliding
        currentRigGripWidth = placement.rigGripWidth
        currentCanHideTrafficLights = placement.canHideTrafficLights
        currentHasFolderPeek = placement.hasFolderPeek
        currentPassLeading = placement.sidebarPassLeading
        self.mirrored = mirrored

        // when revealing from a settled hidden state, snap the hidden start origin so pinned expand
        // travels 1:1 with `contentX` and overlay peek enters cleanly with its shadow from off-screen
        if !wasRevealed, sidebarRevealed, springs.sidebar != nil, sidebarX.isSettled(at: now) {
            if springs.content != nil {
                let contentTravel = abs(placement.contentX - contentX.value(at: now))
                if contentTravel > 0.5 {
                    sidebarX.set(placement.sidebarX - contentTravel, spring: nil, at: now)
                }
            } else {
                sidebarX.set(placement.sidebarOverlayHiddenX, spring: nil, at: now)
            }
        }

        sidebarX.set(placement.sidebarX, spring: springs.sidebar, at: now)
        sidebarWidth.set(placement.sidebarWidth, spring: nil, at: now)
        if !isInteractiveResizing {
            let nextWidth = placement.sidebarRigWidth
            scheduleLiveSidebarSync(for: nextWidth, widthAnimation: springs.widthAnimation)
            if !(isInteractiveSettling && springs.content == nil && abs(placement.contentX - contentX.target) <= 0.5) {
                contentX.set(placement.contentX, spring: springs.content, at: now)
            }
        }
        if !isInteractivePanelResizing {
            panelWidth = placement.panelWidth
        }
        if isInteractiveResizing || isInteractiveSettling {
            applyInteractivePassThrough(for: liveSidebarWidth.width)
        } else {
            sidebarHost.passLeading = mirrored ? placement.sidebarPassTrailing : placement.sidebarPassLeading
            sidebarHost.passTrailing = mirrored ? placement.sidebarPassLeading : placement.sidebarPassTrailing
        }
        let from = edge?.x
        edge = placement.edge

        // Commit-0 docked Library pre-warm: start 1-shot pre-blur before Commit 1 launches `librarySpring`.
        if startsLibraryPrewarm, !isLibraryBlurPrewarmed {
            beginWebHostBlurResize(anchorTrailing: !mirrored, fadeInDuration: 0.06)
            isLibraryBlurPrewarmed = true
        } else if isLibraryBlurPrewarmed, !placement.isLibraryDockedSliding, !startsAnimatedContentSlide,
                  !isAnimatingContentWidth, !isInteractiveResizing, !isInteractiveSettling, !isInteractivePanelResizing
        {
            cancelLibraryPrewarm()
            isLibraryBlurPrewarmed = false
            endWebHostBlurResize(immediate: false)
        }

        var deferPanelSprings = false
        if startsAnimatedContentSlide {
            cancelPendingPanelSlideGate()
            cancelLibraryPrewarm()
            let anchorTrailing = trailingDelta > leadingDelta ? mirrored : !mirrored
            isAnimatingContentWidth = true
            isLibraryBlurPrewarmed = false

            let isPanelDrivenSlide = trailingDelta > leadingDelta && leadingDelta <= 0.5
            if isPanelDrivenSlide {
                var visibleHosts: [WebHostView] = []
                forEachWebHost(in: contentHost) { host in
                    if !host.isHidden && !host.isHiddenOrHasHiddenAncestor {
                        visibleHosts.append(host)
                    }
                }
                if !visibleHosts.isEmpty {
                    let slideGeneration = pendingPanelSlideGeneration
                    // Hold a +1 sentinel across the synchronous loop so hosts completing inline
                    // never re-enter `launchPendingPanelSlide` before the loop finishes.
                    pendingPanelSlide = PendingPanelSlide(
                        generation: slideGeneration,
                        contentTrailing: placement.contentTrailing,
                        panelInset: placement.panelInset,
                        contentSpring: springs.content,
                        panelSpring: springs.panel,
                        remainingHosts: visibleHosts.count + 1)
                    for host in visibleHosts {
                        host.beginBlurResize(anchorTrailing: anchorTrailing, fadeInDuration: 0.06) { [weak self] in
                            self?.handlePanelSlideHostReady(generation: slideGeneration)
                        }
                    }
                    if var pending = pendingPanelSlide, pending.generation == slideGeneration {
                        pending.remainingHosts -= 1
                        if pending.remainingHosts <= 0 {
                            // All visible hosts were ready synchronously.
                            pendingPanelSlide = nil
                        } else {
                            pendingPanelSlide = pending
                            deferPanelSprings = true
                            let timeout = DispatchWorkItem { [weak self] in
                                self?.launchPendingPanelSlide(generation: slideGeneration)
                            }
                            pendingPanelSlideTimeout = timeout
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: timeout)
                        }
                    }
                }
            } else {
                // Sidebar / Library-driven slide: launch blur and springs immediately at t = 0
                // so `BrowserShell` stays in lockstep with `WindowBackdrop` and `PagerHost`.
                beginWebHostBlurResize(anchorTrailing: anchorTrailing, fadeInDuration: 0.06)
            }
        } else if let pending = pendingPanelSlide {
            let unchangedNoAnim = springs.content == nil && springs.panel == nil
                && abs(placement.contentTrailing - pending.contentTrailing) <= 0.5
                && abs(placement.panelInset - pending.panelInset) <= 0.5
            if unchangedNoAnim {
                deferPanelSprings = true
            } else {
                cancelPendingPanelSlideGate()
            }
        }

        if !isInteractivePanelResizing, !deferPanelSprings {
            contentTrailing.set(placement.contentTrailing, spring: springs.content, at: now)
            panelInset.set(placement.panelInset, spring: springs.panel, at: now)
        }

        place(at: now)
        syncDockedSeams(at: now)
        if let from, let to = edge?.x, from != to { slideEdge(by: from - to) }
        if isAnimatingContentWidth,
           pendingPanelSlide == nil,
           contentX.isVisuallySettled(at: now),
           contentTrailing.isVisuallySettled(at: now)
        {
            finishWebHostResize(at: now)
        }
        ensureDisplayLink(at: now)
    }

    override func layout() {
        super.layout()
        place(at: CACurrentMediaTime())
    }

    // a display link retains its target; one left running would keep a
    // closed window's view tree alive
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else {
            ensureDisplayLink(at: CACurrentMediaTime())
            return
        }
        if let link {
            link.invalidate()
            self.link = nil
        }
        cancelPendingPanelSlideGate()
        cancelLibraryPrewarm()
        invalidatePendingLiveSidebarSync()
        let needsBlurCleanup = isInteractiveResizing || isInteractiveSettling
            || isInteractivePanelResizing || isAnimatingContentWidth || isLibraryBlurPrewarmed
        isInteractiveResizing = false
        isInteractiveSettling = false
        isInteractivePanelResizing = false
        isAnimatingContentWidth = false
        isLibraryBlurPrewarmed = false
        liveSidebarWidth.isResizing = false
        liveSidebarWidth.isPanelResizing = false
        if needsBlurCleanup {
            endWebHostBlurResize(immediate: true)
        }
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if isSettled(at: now) {
            snapAllToTarget()
            link.invalidate()
            self.link = nil
            if isInteractiveSettling {
                finishInteractiveSettle(at: now)
            } else if isAnimatingContentWidth, pendingPanelSlide == nil {
                finishWebHostResize(at: now)
            } else {
                place(at: now)
                syncDockedSeams(at: now)
            }
            return
        }
        place(at: now)
        if isInteractiveSettling, currentPlacementIsCollapsed || contentX.isVisuallySettled(at: now) {
            finishInteractiveSettle(at: now)
        }
        if isAnimatingContentWidth,
           pendingPanelSlide == nil,
           contentX.isVisuallySettled(at: now),
           contentTrailing.isVisuallySettled(at: now)
        {
            finishWebHostResize(at: now)
        }
    }

    private func snapAllToTarget() {
        sidebarX.snapToTarget()
        sidebarWidth.snapToTarget()
        contentX.snapToTarget()
        contentTrailing.snapToTarget()
        panelInset.snapToTarget()
    }

    private func isSettled(at now: CFTimeInterval) -> Bool {
        sidebarX.isVisuallySettled(at: now)
            && sidebarWidth.isVisuallySettled(at: now)
            && contentX.isVisuallySettled(at: now)
            && contentTrailing.isVisuallySettled(at: now)
            && panelInset.isVisuallySettled(at: now)
    }

    private func beginWebHostBlurResize(anchorTrailing: Bool, fadeInDuration: CFTimeInterval) {
        forEachWebHost(in: contentHost) { host in
            if !host.isHidden && !host.isHiddenOrHasHiddenAncestor {
                host.beginBlurResize(anchorTrailing: anchorTrailing, fadeInDuration: fadeInDuration)
            }
        }
    }

    private func endWebHostBlurResize(immediate: Bool) {
        forEachWebHost(in: contentHost) { $0.endBlurResize(immediate: immediate) }
        forEachPageStack(in: contentHost) { $0.syncHiddenHosts() }
    }

    private func finishWebHostResize(at now: CFTimeInterval, immediate: Bool = false) {
        cancelLibraryPrewarm()
        isAnimatingContentWidth = false
        isLibraryBlurPrewarmed = false
        contentX.snapToTarget()
        contentTrailing.snapToTarget()
        place(at: now)
        flushContentLayoutForCommit()
        endWebHostBlurResize(immediate: immediate)
        syncDockedSeams(at: now)
    }

    private func forEachWebHost(in view: NSView, _ body: (WebHostView) -> Void) {
        if let host = view as? WebHostView {
            body(host)
            return
        }
        for subview in view.subviews {
            forEachWebHost(in: subview, body)
        }
    }

    private func forEachPageStack(in view: NSView, _ body: (PageStackView) -> Void) {
        if let stack = view as? PageStackView {
            body(stack)
            return
        }
        for subview in view.subviews {
            forEachPageStack(in: subview, body)
        }
    }

    private func syncSidebarZOrder(floating: Bool) {
        guard sidebarClipAboveContent != floating else { return }
        sidebarClipAboveContent = floating
        if floating {
            addSubview(sidebarClip, positioned: .above, relativeTo: panelHost)
        } else {
            addSubview(sidebarClip, positioned: .below, relativeTo: contentHost)
        }
    }

    /// frames land on the pixel grid: an off-grid host renders the page soft.
    /// Zero `@Observable` writes occur here so shell glides never trigger SwiftUI body rebuilds.
    private func place(at now: CFTimeInterval) {
        let height = bounds.height
        func rect(x: CGFloat, width: CGFloat) -> CGRect {
            backingAlignedRect(
                CGRect(x: mirrored ? bounds.width - x - width : x, y: 0, width: width, height: height),
                options: .alignAllEdgesNearest)
        }
        let settledHidden = !sidebarRevealed && sidebarX.isSettled(at: now)
        let isFloating = currentSidebarFloatingOverContent || edge != nil || currentHasFolderPeek
        syncSidebarZOrder(floating: isFloating)
        // keep `sidebarHost.frame` parked in-window at `sidebarParkedX` during slides so only
        // its layer transform animates (zero SwiftUI layout passes). Once settled hidden, hide
        // the host and park its frame off-screen with identity transform.
        let sidebar = rect(x: settledHidden ? sidebarX.target : sidebarParkedX, width: sidebarWidth.target)
        let slide = settledHidden
            ? 0
            : rect(x: sidebarX.value(at: now), width: sidebarWidth.value(at: now)).minX - sidebar.minX
        let x = contentX.value(at: now)
        let trailing = max(contentTrailing.value(at: now), 0)
        let content = rect(x: x, width: max(bounds.width - x - trailing, 0))
        let panel = rect(x: bounds.width - panelInset.value(at: now), width: panelWidth)
        let alignedContentX = mirrored ? bounds.width - content.maxX : content.minX
        let visibleStripWidth = max(alignedContentX - currentCollapsedContentX, 0)
        let clipRect: CGRect
        if isFloating {
            clipRect = bounds
        } else {
            let clipWidth = sidebarRevealed ? max(alignedContentX, 0) : visibleStripWidth
            let clipX = mirrored ? max(bounds.width - clipWidth, 0) : 0
            clipRect = backingAlignedRect(
                CGRect(x: clipX, y: 0, width: clipWidth, height: height),
                options: .alignAllEdgesNearest)
        }
        // Fold `-clipRect.minX` into the GPU layer transform so `sidebarHost.frame` never moves
        // during slides (zero per-frame layout passes in both LTR and RTL).
        let localSlide = settledHidden ? 0 : (slide - clipRect.minX)
        let sidebarClippedAway = !isFloating && !sidebarRevealed && clipRect.width <= 0.5
        let hideSidebar = settledHidden || sidebarClippedAway
        let targetOpacity: Float
        if isFloating {
            targetOpacity = 1
        } else if hideSidebar {
            targetOpacity = 0
        } else if !sidebarRevealed {
            let fadeSpan = min(max(currentSidebarRigWidth * 0.45, 48), 110)
            targetOpacity = Float(min(max(visibleStripWidth / fadeSpan, 0), 1))
        } else if contentX.isVisuallySettled(at: now) {
            targetOpacity = 1
        } else {
            let fadeSpan = min(max(currentSidebarRigWidth * 0.35, 36), 84)
            targetOpacity = Float(min(max(visibleStripWidth / fadeSpan, 0), 1))
        }
        let clipFrameChanged = sidebarClip.frame != clipRect
        let sidebarFrameChanged = sidebarHost.frame != sidebar
        let edgeShadowFrameChanged = edgeShadow.frame != sidebar
        let contentChanged = contentHost.frame != content
        let panelFrameChanged = panelHost.frame != panel
        let panelSizeChanged = panelHost.frame.size != panel.size
        let panelHidden = !currentPanelOpen
            && pendingPanelSlide == nil
            && panelInset.isSettled(at: now)
            && panelInset.value(at: now) <= 0.5

        // commit all host frames, transforms, clip mask, and WebView layout on the exact same GPU vsync
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if clipFrameChanged { sidebarClip.frame = clipRect }
        if sidebarFrameChanged { sidebarHost.frame = sidebar }
        if edgeShadowFrameChanged { edgeShadow.frame = sidebar }
        if contentChanged { contentHost.frame = content }
        if panelFrameChanged { panelHost.frame = panel }
        if panelHost.isHidden != panelHidden { panelHost.isHidden = panelHidden }
        // lay out before applying `slideX` and before unhiding so deferred layer geometry
        // updates never reset `transform` to identity on Frame 0 of a sidebar reveal.
        // never force `sidebarHost.layoutSubtreeIfNeeded()` inside `setDisableActions(true)` during
        // stepped resize so SwiftUI's top-row push animation (`SidebarToggleButton`) runs uninterrupted.
        if sidebarFrameChanged {
            sidebarHost.layoutSubtreeIfNeeded()
        }
        if edgeShadowFrameChanged {
            edgeShadow.layoutSubtreeIfNeeded()
        }
        let slideChanged = abs(sidebarHost.slideX - localSlide) > 0.001
            || abs((sidebarHost.layer?.affineTransform().tx ?? 0) - localSlide) > 0.001
            || abs(edgeShadow.slideX - localSlide) > 0.001
            || abs((edgeShadow.layer?.affineTransform().tx ?? 0) - localSlide) > 0.001
        if slideChanged {
            sidebarHost.slideX = localSlide
            edgeShadow.slideX = localSlide
            let transform = CGAffineTransform(translationX: localSlide, y: 0)
            sidebarHost.layer?.setAffineTransform(transform)
            edgeShadow.layer?.setAffineTransform(transform)
        }
        if let hostLayer = sidebarHost.layer, abs(hostLayer.opacity - targetOpacity) > 0.001 {
            hostLayer.opacity = targetOpacity
        }
        if sidebarHost.isHidden != hideSidebar { sidebarHost.isHidden = hideSidebar }
        if edgeShadow.isHidden != hideSidebar { edgeShadow.isHidden = hideSidebar }
        if sidebarClip.isHidden != hideSidebar { sidebarClip.isHidden = hideSidebar }
        if contentChanged {
            contentHost.layoutSubtreeIfNeeded()
        }
        if panelSizeChanged {
            panelHost.layoutSubtreeIfNeeded()
        }
        placeEdgeInTransaction(contentX: alignedContentX)
        CATransaction.commit()
    }

    /// draws either the floating rounded-edge mask + shadow (`edge != nil`) or the docked
    /// zero-radius rectangular GPU clip mask (`dockMaskActive`) tracking `contentX - rigGripWidth`
    private func placeEdgeInTransaction(contentX: CGFloat) {
        let dockMaskActive = edge == nil
            && (isLibraryDockedSliding || (!currentPlacementIsCollapsed && (isInteractiveResizing || isInteractiveSettling)))
        guard let host = sidebarHost.layer, let under = edgeShadow.layer,
            edge != nil || dockMaskActive || host.mask != nil || under.sublayers != nil
        else { return }
        if let edge {
            let width = sidebarHost.bounds.width + 2 * OverlayPanel.corner
            let slab = CGRect(
                x: mirrored ? sidebarHost.bounds.width - edge.x : edge.x - width, y: 0, width: width,
                height: sidebarHost.bounds.height)
            let mask = host.mask ?? CALayer()
            if host.mask == nil {
                mask.backgroundColor = .black
                host.mask = mask
            }
            mask.cornerRadius = OverlayPanel.corner
            mask.cornerCurve = .continuous
            mask.frame = slab
            let shadow = under.sublayers?.first ?? CALayer()
            if shadow.superlayer == nil {
                shadow.shadowColor = .black
                shadow.shadowRadius = OverlayPanel.shadowRadius
                under.addSublayer(shadow)
            }
            shadow.frame = slab
            if shadow.shadowPath == nil || lastEdgeShadowSize != slab.size {
                shadow.shadowPath = CGPath(
                    roundedRect: CGRect(origin: .zero, size: slab.size), cornerWidth: OverlayPanel.corner,
                    cornerHeight: OverlayPanel.corner, transform: nil)
                lastEdgeShadowSize = slab.size
            }
            shadow.shadowOffset = CGSize(width: mirrored ? -OverlayPanel.shadowX : OverlayPanel.shadowX, height: 0)
            shadow.shadowOpacity = Float(edge.shadow)
        } else if dockMaskActive {
            let clipEdgeX = currentPassLeading + max(contentX - currentRigGripWidth, 0)
            let rect = CGRect(
                x: mirrored ? sidebarHost.bounds.width - clipEdgeX : 0,
                y: 0,
                width: clipEdgeX,
                height: sidebarHost.bounds.height)
            let mask = host.mask ?? CALayer()
            if host.mask == nil {
                mask.backgroundColor = .black
                host.mask = mask
            }
            if mask.animationKeys() != nil {
                mask.removeAllAnimations()
            }
            mask.cornerRadius = 0
            mask.frame = rect
            under.sublayers = nil
            lastEdgeShadowSize = .zero
        } else {
            host.mask = nil
            under.sublayers = nil
            lastEdgeShadowSize = .zero
        }
    }

    private func slideEdge(by gap: CGFloat) {
        guard let mask = sidebarHost.layer?.mask, let shadow = edgeShadow.layer?.sublayers?.first else { return }
        edgeSlides += 1
        let gap = mirrored ? -gap : gap
        for layer in [mask, shadow] {
            layer.addSlide("position.x", gap: gap, curve: CASpringAnimation(Motion.librarySpring), key: "edge\(edgeSlides)")
        }
    }
}

/// pure-hardware clipped container for `edgeShadow` and `sidebarHost`; enforces
/// bounds-gated hit testing so collapsed or clipped sidebar strips never take clicks
private final class SidebarClipContainerView: NSView {
    override var isFlipped: Bool { true }
    override func resizeSubviews(withOldSize oldSize: NSSize) {}

    nonisolated override func hitTest(_ point: NSPoint) -> NSView? {
        mainThreadHitTest { hitTestOnMainThread(point) }
    }

    private func hitTestOnMainThread(_ point: NSPoint) -> NSView? {
        guard !isHidden, bounds.width > 0.5, bounds.height > 0.5 else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        for subview in subviews.reversed() where !subview.isHidden {
            if let hit = subview.hitTest(local) {
                return hit
            }
        }
        return nil
    }
}

/// draws, never hit-tests; preserves its horizontal slide transform across AppKit layout passes
private final class InertView: NSView {
    var slideX: CGFloat = 0

    nonisolated override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.setAffineTransform(CGAffineTransform(translationX: slideX, y: 0))
        CATransaction.commit()
    }
}

/// A hosting view whose edge strips track hover but let clicks reach what's below.
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    var passLeading: CGFloat = 0
    var passTrailing: CGFloat = 0
    var slideX: CGFloat = 0

    override func layout() {
        super.layout()
        // Re-apply slide transform only when AppKit layout reset it away from `slideX`,
        // avoiding redundant CA transform writes on every scroll/layout tick.
        guard let hostLayer = layer, abs(hostLayer.affineTransform().tx - slideX) > 0.001 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hostLayer.setAffineTransform(CGAffineTransform(translationX: slideX, y: 0))
        CATransaction.commit()
    }

    nonisolated override func hitTest(_ point: NSPoint) -> NSView? {
        mainThreadHitTest { hitTestOnMainThread(point) }
    }

    private func hitTestOnMainThread(_ point: NSPoint) -> NSView? {
        // hits follow the drawn pixels, which a slide's layer transform moves off the frame
        let point = NSPoint(x: point.x - (layer?.affineTransform().tx ?? 0), y: point.y)
        let x = convert(point, from: superview).x
        guard x >= passLeading, x <= bounds.width - passTrailing else { return nil }
        return super.hitTest(point)
    }

    /// takes the scrolls no view in here took, so none goes on to the page beneath
    weak var scroll: SidebarScroll?
    var relaysScroll = true

    override func scrollWheel(with event: NSEvent) {
        guard relaysScroll else { return }
        scroll?.wheel(event)
    }

    var onMiddleClick: (() -> Void)?

    override func otherMouseUp(with event: NSEvent) {
        super.otherMouseUp(with: event)
        if event.buttonNumber == 2 { onMiddleClick?() }
    }
}

/// One value moving toward its target on a spring, sampled by time. A retarget
/// mid-flight carries the current velocity into the new spring.
private struct Glide {
    private(set) var target: CGFloat = 0
    private var from: CGFloat = 0
    private var start: CFTimeInterval = 0
    private var spring: Spring?
    private var initialVelocity: CGFloat = 0

    mutating func set(_ value: CGFloat, spring: Spring?, at now: CFTimeInterval) {
        guard value != target else { return }
        let velocity = spring == nil ? 0 : self.velocity(at: now)
        from = self.value(at: now)
        target = value
        start = now
        self.spring = spring
        initialVelocity = velocity
    }

    mutating func snapToTarget() {
        from = target
        spring = nil
        initialVelocity = 0
    }

    func value(at now: CFTimeInterval) -> CGFloat {
        guard let spring, !isSettled(at: now) else { return target }
        return from
            + spring.value(target: target - from, initialVelocity: initialVelocity, time: now - start)
    }

    func velocity(at now: CFTimeInterval) -> CGFloat {
        guard let spring, !isSettled(at: now) else { return 0 }
        return spring.velocity(target: target - from, initialVelocity: initialVelocity, time: now - start)
    }

    func isSettled(at now: CFTimeInterval) -> Bool {
        guard let spring else { return true }
        return now - start >= spring.settlingDuration
    }

    /// true once the spring is either fully settled or already within a quarter-point (half a physical
    /// pixel on 2x Retina) of its target at low velocity, avoiding imperceptible tail waiting before reflow
    func isVisuallySettled(at now: CFTimeInterval) -> Bool {
        if isSettled(at: now) { return true }
        return abs(value(at: now) - target) <= 0.25 && abs(velocity(at: now)) <= 10
    }
}
