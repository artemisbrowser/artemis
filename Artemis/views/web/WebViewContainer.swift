// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI
import WebKit

/// clicks fall through to the page under it
private final class Still: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// presses fall through to the host, which drags the window when the page is away
private final class DockSlot: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// when a page stands still under a blurred picture of itself while its card changes width
enum PageBlur: String, CaseIterable {
    case edgeDrag, sidebarSlide, panelSlide

    /// over all three, off by default
    static let enabledKey = "pageBlur"
    var key: String { "pageBlur.\(rawValue)" }

    @MainActor
    var isOn: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey) && UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}

/// a blurred picture of the page, stretched over the slot; clicks fall through
private final class Veil: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// a stable slot for a tab's `WKWebView` in a browser window; it sits empty while
/// the mini-player borrows the view, so SwiftUI never tears the view down
final class WebHostView: NSView {
    weak var tab: BrowserTab?
    /// the last frame of the page, shown while another window has the real thing or over it as it wakes
    private let still = Still()
    /// what WebKit resizes in the page's stead to make room for a docked Web Inspector, so the page's frame stays ours
    private let dockSlot = DockSlot()
    /// in place only while a page is blurred
    private var veil: Veil?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // the page may outgrow this view mid-resize (see `layout()`)
        clipsToBounds = true
        still.imageScaling = .scaleProportionallyUpOrDown
        still.isHidden = true
        addSubview(dockSlot)
        addSubview(still)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(reclaim), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(
            self, selector: #selector(reclaim), name: BrowserWindows.didRegisterNotification, object: nil)
        center.addObserver(
            self, selector: #selector(windowDidResignKey), name: NSWindow.didResignKeyNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used from a nib") }

    /// puts the web view in this slot unless the mini-player has it. a web view
    /// lives in one window: the focused one takes it, others show its last frame
    func host(_ webView: WKWebView, borrowed: Bool) {
        guard !borrowed else {
            if webView.superview === self { webView.removeFromSuperview() }
            // the mini-player hands the page back to the slot that last held it, else to this
            if tab?.webHost == nil { tab?.webHost = self }
            return
        }
        guard webView.superview !== self else { return }
        guard canTakeLiveView(webView) else { return showStill() }
        if let tab, let holder = webView.window, holder !== window,
            BrowserWindows.shared.manager(for: holder)?.isShowing(tab) == true
        {
            // the frame the window it leaves still shows, taken before the move resizes it
            let configuration = WKSnapshotConfiguration()
            configuration.rect = webView.bounds
            configuration.afterScreenUpdates = false
            webView.takeSnapshot(with: configuration) { image, _ in
                MainActor.assumeIsolated { tab.stillFrame = image }
            }
        }
        // a page renders in its window's colour space. a named one reaches Core
        // Animation as a number; a display's ICC profile is re-parsed per surface
        if window?.colorSpace != .displayP3 { window?.colorSpace = .displayP3 }
        webView.removeFromSuperview()
        setPageFrame(webView, size: bounds.size)
        // the page's frame is managed in `layout()`
        webView.autoresizingMask = []
        let attach = NSSelectorFromString("_setInspectorAttachmentView:")
        if webView.responds(to: attach) { webView.perform(attach, with: dockSlot) }
        addSubview(webView, positioned: .below, relativeTo: still)
        tab?.webHost = self
        coverWake()
        if let tab, tab.stillFrame != nil, !isShownInSeveralWindows(tab) { tab.stillFrame = nil }
        focusHostedWebView()
    }

    /// free, already ours, or held by another browser window while this one is key and
    /// showing the tab: a warm or fading mount never takes a page from where it's seen.
    /// the mini-player's panel isn't a browser window, so its claim is never deferred to
    private func canTakeLiveView(_ webView: WKWebView) -> Bool {
        guard let window else { return false }
        guard let holder = webView.window, holder !== window else { return true }
        guard BrowserWindows.shared.manager(for: holder) != nil else { return true }
        guard window.isKeyWindow, let tab else { return false }
        return BrowserWindows.shared.manager(for: window)?.isShowing(tab) == true
    }

    /// the other window took the live view: stand its last frame in its place
    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        if let webView = subview as? WKWebView, !Self.isInspector(subview) {
            fill(webView, with: nil)
            showStill()
            removeVeil()
        }
        needsLayout = true
    }

    /// WebKit docks its inspector, a web view too, beside the page it inspects
    private static func isInspector(_ view: NSView) -> Bool { view.className.hasPrefix("WKInspector") }

    private var page: WKWebView? { subviews.first { $0 is WKWebView && !Self.isInspector($0) } as? WKWebView }

    /// called on every re-render, so a snapshot that lands late still appears. the
    /// mini-player's slot stays empty
    fileprivate func showStill() {
        still.image = tab?.isMiniPlayerActive == true ? nil : tab?.stillFrame
        still.isHidden = still.image == nil
    }

    /// over the live page, the still it slept with until it has loaded
    fileprivate func coverWake() {
        still.image = tab?.wakeStill
        still.isHidden = still.image == nil
    }

    /// takes the page back when this window turns key or registers: a claim from another
    /// window needs both, in either order
    @objc private func reclaim(_ note: Notification) {
        guard note.object as? NSWindow === window, let tab else { return }
        host(tab.webView, borrowed: tab.isMiniPlayerActive)
    }

    /// lets go of the still when this window goes back with the page on screen nowhere else
    @objc private func windowDidResignKey(_ note: Notification) {
        guard note.object as? NSWindow === window, let tab, tab.webView.superview === self,
            !isShownInSeveralWindows(tab)
        else { return }
        tab.stillFrame = nil
    }

    /// only a page on screen in more than one window needs a still
    private func isShownInSeveralWindows(_ tab: BrowserTab) -> Bool {
        BrowserWindows.shared.allManagers.count { $0.isShowing(tab) } > 1
    }

    // MARK: - Resize settling

    /// fires once the host has stopped changing size
    private var settleTask: Task<Void, Never>?
    /// true between the first layout of a run and the settle
    private var isResizing = false
    /// through a drag of the card's edge: the page is laid out once, as the drag ends, so its words hold still in between
    var isHeld = false {
        didSet { if oldValue, !isHeld { settlePage() } }
    }

    /// while the host animates, a page that still covers it keeps its frame, and the exact frame
    /// lands once it stops: each `WKWebView` resize is a full relayout and a new IOSurface. a page
    /// never grows past the host, which would clamp its scroll; a hidden one waits for the settle
    override func layout() {
        super.layout()
        let stage = stage
        if dockSlot.frame != stage { dockSlot.frame = stage }
        still.frame = pageFrame(size: stage.size)
        veil?.frame = still.frame
        guard let webView = page, !isVeiled else { return }
        guard PerfFlags.settlesPageResize else { return setPageFrame(webView, size: stage.size) }

        if !isHiddenOrHasHiddenAncestor {
            let page = webView.frame.size
            let covers =
                (isResizing || isHeld) && page.width >= stage.width.rounded(.down) && page.height >= stage.height.rounded(.down)
            setPageFrame(webView, size: covers ? page : stage.size)
        }

        if !isResizing { fill(webView, with: webView.underPageBackgroundColor) }
        isResizing = true
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled, let self, !isHeld { settlePage() }
        }
    }

    private func settlePage() {
        settleTask?.cancel()
        isResizing = false
        guard let webView = page else { return }
        fill(webView, with: nil)
        if !isVeiled { setPageFrame(webView, size: stage.size) }
    }

    // MARK: - Veil

    private var isVeiled = false
    /// tells a picture or a fade that lands late that its veil is over
    private var veilRun = 0
    private nonisolated static let blurs = CIContext()
    #if ARTEMIS_LAB
        static var pictures = 0
    #endif

    /// holds the page at its size under a blurred picture of it, until `unveilPage()`
    func veilPage() {
        guard !isVeiled, !isHiddenOrHasHiddenAncestor, let webView = page, webView.bounds.width > 1, webView.bounds.height > 1,
            let tab, tab.devViewport == nil, EaselPages.canvas(over: tab) == nil
        else { return }
        isVeiled = true
        veilRun += 1
        guard veil == nil else { return fadeVeil(to: 1) }
        #if ARTEMIS_LAB
            Self.pictures += 1
        #endif
        let run = veilRun
        let width = min(webView.bounds.width, 320)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        configuration.snapshotWidth = width as NSNumber
        configuration.afterScreenUpdates = false
        // 11 pt on the page, in the picture's pixels
        let sigma = 11 / webView.bounds.width
        webView.takeSnapshot(with: configuration) { [weak self] image, _ in
            guard let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            Task { @MainActor in
                let soft = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                    ? picture : await Self.blur(picture, sigma: sigma * CGFloat(picture.width))
                guard let self, self.veilRun == run else { return }
                let veil = Veil(frame: self.still.frame)
                veil.wantsLayer = true
                veil.layer?.contents = soft
                veil.alphaValue = 0
                self.addSubview(veil)
                self.veil = veil
                self.fadeVeil(to: 1)
            }
        }
    }

    /// gives the page its new size in one step, then clears the picture once the page has drawn at it
    func unveilPage() {
        guard isVeiled else { return }
        isVeiled = false
        veilRun += 1
        guard let webView = page else { return }
        setPageFrame(webView, size: stage.size)
        guard veil != nil else { return }
        let run = veilRun
        let clear = { [weak self] in
            guard let self, veilRun == run else { return }
            veilRun += 1
            fadeVeil(to: 0)
        }
        unsafeBitCast(webView, to: WKWebViewPresentationSPI.self)._doAfterNextPresentationUpdate(clear)
        // a page too busy to draw is shown as it is
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: clear)
    }

    private func removeVeil() {
        isVeiled = false
        veilRun += 1
        veil?.removeFromSuperview()
        veil = nil
    }

    private func fadeVeil(to alpha: CGFloat) {
        let run = veilRun
        NSAnimationContext.runAnimationGroup { context in
            context.duration = alpha == 1 ? 0.08 : Motion.reduceMotion ? 0.1 : 0.18
            veil?.animator().alphaValue = alpha
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if let self, alpha == 0, self.veilRun == run { self.removeVeil() }
            }
        }
    }

    private nonisolated static func blur(_ picture: CGImage, sigma: CGFloat) async -> CGImage? {
        await Task.detached(priority: .userInitiated) {
            let image = CIImage(cgImage: picture)
            return blurs.createCGImage(
                image.clampedToExtent().applyingGaussianBlur(sigma: sigma), from: image.extent)
        }.value
    }

    /// the host less a docked Web Inspector, which WebKit adds beside the page along the bottom edge
    private var stage: CGRect {
        let dock = subviews.first { Self.isInspector($0) && !$0.isHidden }?.frame.height ?? 0
        return CGRect(x: bounds.minX, y: bounds.minY + dock, width: bounds.width, height: max(0, bounds.height - dock))
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        needsLayout = true
    }

    /// anchored top-left in AppKit's bottom-left space, so a tall page overhangs the bottom.
    /// whole points: WebKit shows a swipe's snapshot only when it is the page's truncated size
    private func pageFrame(size: CGSize) -> CGRect {
        let stage = stage
        guard let viewport = tab?.devViewport else {
            let height = size.height.rounded(.down)
            return CGRect(x: stage.minX, y: stage.maxY - height, width: size.width.rounded(.down), height: height)
        }
        // a developer viewport sits centred on the card, drawn as large as fits
        let scale = Self.fit(viewport, in: stage.size)
        let width = ((viewport.width + 0.01) * scale).rounded(), height = (viewport.height * scale).rounded(.up)
        return CGRect(
            x: stage.minX + ((stage.width - width) / 2).rounded(.down),
            y: stage.minY + ((stage.height - height) / 2).rounded(.down), width: width, height: height)
    }

    static let stageMargin: CGFloat = 16

    /// the scale a viewport is drawn at: its width lands on a whole point, and dividing back never falls short of it
    static func fit(_ viewport: CGSize, in room: CGSize) -> CGFloat {
        let most = max(0.1, min(1, (room.width - 2 * stageMargin) / viewport.width, (room.height - 2 * stageMargin) / viewport.height))
        return most == 1 ? 1 : (viewport.width * most).rounded(.down) / (viewport.width + 0.01)
    }

    /// what shows where a page that has just grown is yet to draw; nil is WebKit's own grey
    private func fill(_ webView: WKWebView, with color: NSColor?) {
        let set = NSSelectorFromString("_setBackgroundColor:")
        if webView.responds(to: set) { webView.perform(set, with: color) }
    }

    private func setPageFrame(_ webView: WKWebView, size: CGSize) {
        let page = unsafeBitCast(webView, to: ViewportSPI.self)
        if let tab, tab.devViewport != nil || page._viewScale != 1 || page._layoutMode != 0 {
            let scale = tab.devViewport.map { Self.fit($0, in: stage.size) } ?? 1
            // fixed layout makes the css viewport the preset; the view scale alone only changes innerWidth
            page._setLayoutMode(tab.devViewport == nil ? 0 : 1)
            if let viewport = tab.devViewport { page._setFixedLayoutSize(viewport) }
            if page._viewScale != scale { page._setViewScale(scale) }
            // AppKit re-lays out a view whose layout reads an observed value that changes, so the
            // scale is published after this pass and never read here
            DispatchQueue.main.async { [weak tab] in
                if let tab, tab.devScale != scale { tab.devScale = scale }
            }
            webView.layer?.cornerRadius = tab.devViewport == nil ? 0 : Radius.row
            webView.layer?.cornerCurve = .continuous
            webView.layer?.masksToBounds = tab.devViewport != nil
        }
        let frame = pageFrame(size: size)
        placeHandles(around: frame)
        guard webView.frame != frame else { return }
        webView.frame = frame
    }

    private var handles: [ViewportHandle] = []

    /// a developer viewport's right, bottom and corner grips, in the stage's margin
    private func placeHandles(around page: CGRect) {
        guard tab?.devViewport != nil else {
            handles.forEach { $0.removeFromSuperview() }
            return handles = []
        }
        if handles.isEmpty {
            handles = ViewportHandle.Edge.allCases.map { ViewportHandle(edge: $0, host: self) }
            handles.forEach(addSubview)
        }
        for handle in handles {
            let side = Self.stageMargin, long = ViewportHandle.length
            handle.frame =
                switch handle.edge {
                case .right: CGRect(x: page.maxX, y: page.midY - long / 2, width: side, height: long)
                case .bottom: CGRect(x: page.midX - long / 2, y: page.minY - side, width: long, height: side)
                case .corner: CGRect(x: page.maxX, y: page.minY - side, width: side, height: side)
                }
        }
    }

    /// an http(s) page shown in the key window becomes first responder, so `document.hasFocus()` holds, and the
    /// canvas of the easel the window shows does unless a text box in it has the keyboard; on mount and tab
    /// switch only, never from a hidden or unshown mount, and never over the field of a command bar that stays open
    func focusHostedWebView() {
        guard let window, window.isKeyWindow, !isHidden,
            !(window.firstResponder is NSText && BrowserWindows.shared.manager(for: window)?.isCommandBarVisible == true),
            let webView = page
        else { return }
        if let canvas = tab.flatMap(EaselPages.canvas(over:)) {
            if tab === BrowserWindows.shared.manager(for: window)?.selectedTab,
                (window.firstResponder as? NSView)?.isDescendant(of: canvas) != true
            {
                window.makeFirstResponder(canvas)
            }
            return
        }
        guard let scheme = webView.url?.scheme, scheme == "http" || scheme == "https",
            // of a split's panes only the chosen one; a window not yet registered has no manager to ask
            let tab, BrowserWindows.shared.manager(for: window).map({ $0.selectedTab === tab || $0.peekTab === tab }) != false
        else { return }
        window.makeFirstResponder(webView)
    }

    /// a slot can't claim the page until it has a window to compare against
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, let tab { host(tab.webView, borrowed: tab.isMiniPlayerActive) }
        focusHostedWebView()
    }

    /// true while this slot holds the real page rather than a still
    fileprivate var hostsLiveView: Bool { page != nil }
}

/// WebKit lays the page out at the fixed size (mode 1) and draws it at the view scale
@objc private protocol ViewportSPI {
    var _viewScale: CGFloat { get }
    var _layoutMode: UInt { get }
    func _setViewScale(_ scale: CGFloat)
    func _setLayoutMode(_ mode: UInt)
    func _setFixedLayoutSize(_ size: CGSize)
}

/// hosts a tab's `WKWebView` in SwiftUI. the tab owns the web view; callers key
/// this with `.id` on the tab and its `webViewGeneration`
struct WebViewContainer: NSViewRepresentable {
    /// fills what it's offered, sparing SwiftUI an Auto Layout measurement of its subtree
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    let tab: BrowserTab
    /// false for a page mounted but not looked at. only hiding the host tells
    /// WebKit the page is off screen; at `.opacity(0)` it keeps rendering
    var isVisible = true
    /// false for a pane on its way out whose page the window now shows elsewhere
    var takesPage = true

    func makeNSView(context: Context) -> WebHostView {
        let container = WebHostView()
        container.tab = tab
        container.host(tab.webView, borrowed: tab.isMiniPlayerActive)
        container.isHidden = !isVisible && PerfFlags.hidesOffscreenPages
        return container
    }

    func updateNSView(_ nsView: WebHostView, context: Context) {
        nsView.tab = tab
        if nsView.hostsLiveView { nsView.coverWake() } else { nsView.showStill() }
        // reading `isMiniPlayerActive` re-runs this when the mini-player hands the view back
        if takesPage { nsView.host(tab.webView, borrowed: tab.isMiniPlayerActive) }
        let hidden = !isVisible && PerfFlags.hidesOffscreenPages
        if nsView.isHidden != hidden {
            nsView.isHidden = hidden
            // a page that isn't first responder reads `document.hasFocus()` as
            // false, which focus-gated video players refuse to start on
            if !hidden { nsView.focusHostedWebView() }
        }
    }
}

/// the card's mounted pages, one `WebHostView` each, in a single AppKit view.
/// only the shown page and the one it fades in over are unhidden
struct PageStack: NSViewRepresentable {
    @Environment(TabManager.self) private var tabManager
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    let tabs: [BrowserTab]
    let shownID: BrowserTab.ID?
    /// a split still lies over the card
    let isCovered: Bool

    func makeNSView(context: Context) -> PageStackView {
        let view = PageStackView()
        tabManager.pageStack = view
        view.update(tabs: tabs, shownID: shownID, isCovered: isCovered)
        return view
    }

    func updateNSView(_ view: PageStackView, context: Context) {
        view.update(tabs: tabs, shownID: shownID, isCovered: isCovered)
    }
}

/// private WKWebView SPI: runs the block once the web view has put its next frame on screen
@objc protocol WKWebViewPresentationSPI {
    func _doAfterNextPresentationUpdate(_ updateBlock: @escaping () -> Void)
}

extension TabManager {
    /// shows WebKit the pages `space` would show, under the card, so they paint before a switch; nil ends the peek
    func peek(at space: Space?) {
        guard let stack = pageStack else { return }
        guard let space, !SpaceLock.shared.isLocked(space), let page = shownPage(in: space) else { return stack.peek(at: []) }
        guard essential(in: space) == nil, let group = space.splitGroup(containing: page.id) else { return stack.peek(at: [page]) }
        let panes = group.layoutRoot.paneFrames(in: CGRect(origin: .zero, size: stack.bounds.size), gap: splitPaneGap)
        stack.peek(at: space.tabs(in: group), sizes: Dictionary(uniqueKeysWithValues: panes.map { ($0.tab, $0.rect.size) }))
    }
}

final class PageStackView: NSView {
    private var hosts: [BrowserTab.ID: (host: WebHostView, generation: Int)] = [:]
    private var shownID: BrowserTab.ID?
    /// held opaque under the incoming page until its fade lands, mounted or not
    private var fadingID: BrowserTab.ID?
    private var fadeToken = 0
    /// the shown page, mounted before its first commit and held clear until it commits
    private var pendingID: BrowserTab.ID?
    /// pages at zero opacity while shown or fading: held until they paint, or on their way out alone
    private var clear: Set<BrowserTab.ID> = []
    private var startedToken = 0
    /// the tabs the card last asked for; a held page outside them goes when its fade lands
    private var mounted: Set<BrowserTab.ID> = []
    /// pages a swipe heads for, shown at zero alpha so WebKit paints them, at foreground priority, before the lift
    private var peeking: Set<BrowserTab.ID> = []
    /// a peeked split's panes, laid out at their pane's size so landing never re-lays them out
    private var peekSizes: [BrowserTab.ID: CGSize] = [:]
    /// the pages the last switch landed on while they were peeked
    private var landedPeek: Set<BrowserTab.ID> = []
    /// a split lies over the pages, so the one a switch lands on shows as soon as it has painted
    private var isCovered = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(tabs: [BrowserTab], shownID new: BrowserTab.ID?, isCovered: Bool) {
        mounted = Set(tabs.map(\.id))
        self.isCovered = isCovered
        let switched = new != shownID
        // still unhidden from its own fade out, so no unhide hands it the keyboard
        let warm = switched && new.flatMap { hosts[$0] }?.host.isHidden == false
        if switched {
            // the space a switch lands on shows its pages; any other gets them back hidden
            let landed = new.map(peeking.contains) == true
            landedPeek = landed ? peeking : []
            for id in peeking {
                guard let tab = hosts[id]?.host.tab else { continue }
                if landed { tab.peekMuted = false } else { unpeek(tab) }
            }
            peeking = []
            peekSizes = [:]
            let holds = PerfFlags.holdsCrossfadePage
            // a page that never showed has nothing to fade from
            fadingID = shownID.flatMap { $0 != pendingID && hosts[$0] != nil && (holds || mounted.contains($0)) ? $0 : nil }
            shownID = new
            clear = []
        }
        for (id, entry) in hosts where !mounted.contains(id) && id != fadingID && !peeking.contains(id) {
            entry.host.removeFromSuperview()
            hosts[id] = nil
        }
        for tab in tabs {
            if let entry = hosts[tab.id], entry.generation == tab.webViewGeneration {
                if entry.host.hostsLiveView { entry.host.coverWake() } else { entry.host.showStill() }
                entry.host.host(tab.webView, borrowed: tab.isMiniPlayerActive)
                continue
            }
            mount(tab)
        }
        applyVisibility()
        if switched {
            fade()
            if warm, let id = new { hosts[id]?.host.focusHostedWebView() }
        } else if let id = pendingID, id == shownID, let host = hosts[id]?.host, host.tab?.url != nil {
            fade()
            host.focusHostedWebView()
        }
    }

    private func mount(_ tab: BrowserTab) {
        hosts[tab.id]?.host.removeFromSuperview()
        let host = WebHostView(frame: peekSizes[tab.id].map { CGRect(origin: bounds.origin, size: $0) } ?? bounds)
        host.wantsLayer = true
        host.tab = tab
        // hidden before it joins the window, so a warm page never starts out visible
        host.isHidden = isHidden(tab.id)
        addSubview(host)
        host.host(tab.webView, borrowed: tab.isMiniPlayerActive)
        hosts[tab.id] = (host, tab.webViewGeneration)
    }

    private func isHidden(_ id: BrowserTab.ID) -> Bool {
        id != shownID && id != fadingID && !peeking.contains(id) && PerfFlags.hidesOffscreenPages
    }

    /// painted under a peek, so a switch to it needn't wait for WebKit
    func painted(_ id: BrowserTab.ID) -> Bool { peeking.contains(id) || landedPeek.contains(id) }

    /// shows WebKit the pages a swipe heads for, muted, mounting any the card doesn't keep; [] ends the peek
    func peek(at tabs: [BrowserTab], sizes: [BrowserTab.ID: CGSize] = [:]) {
        // a page making sound in the background, or shown in another window, is awake; a peeked one stays peeked
        let windows = BrowserWindows.shared.allManagers
        // nor one still drawn elsewhere in the window, as a split fading out
        let tabs = tabs.filter { tab in
            tab.id != shownID && tab.madeWebView.map { $0.window == nil || $0.isDescendant(of: self) } == true && !tab.isMiniPlayerActive
                && (peeking.contains(tab.id) || !tab.isAudible && !windows.contains { $0.isShowing(tab) })
        }
        let ids = Set(tabs.map(\.id))
        if peekSizes != sizes {
            peekSizes = sizes
            needsLayout = true
        }
        guard ids != peeking else { return }
        for id in peeking.subtracting(ids) {
            guard let entry = hosts[id] else { continue }
            if let tab = entry.host.tab { unpeek(tab) }
            if !mounted.contains(id), id != fadingID {
                entry.host.removeFromSuperview()
                hosts[id] = nil
            }
        }
        peeking = ids
        for tab in tabs {
            tab.peekMuted = true
            if hosts[tab.id]?.generation != tab.webViewGeneration { mount(tab) }
        }
        applyVisibility()
    }

    /// a page a peek left: its mute lifts once it shows, or is silent 1.5 s after the peek ends
    private func unpeek(_ tab: BrowserTab) {
        let id = tab.id
        Task { [weak self, weak tab] in
            try? await Task.sleep(for: .seconds(1.5))
            while let tab, tab.peekMuted, self?.peeking.contains(id) != true {
                if !tab.isAudible || BrowserWindows.shared.allManagers.contains(where: { $0.isShowing(tab) }) {
                    tab.peekMuted = false
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func applyVisibility() {
        for (id, entry) in hosts {
            let host = entry.host
            host.layer?.zPosition = id == shownID ? 2 : (id == fadingID ? 1 : 0)
            host.alphaValue = (id == shownID || id == fadingID) && !clear.contains(id) ? 1 : 0
            let hidden = isHidden(id)
            guard host.isHidden != hidden else { continue }
            host.isHidden = hidden
            // a page that isn't first responder reads `document.hasFocus()` as
            // false, which focus-gated video players refuse to start on
            if !hidden {
                host.needsLayout = true
                host.focusHostedWebView()
            }
        }
    }

    /// the incoming page fades in over the outgoing one; with no incoming page
    /// the outgoing one fades out instead
    private func fade() {
        fadeToken += 1
        let token = fadeToken
        pendingID = nil
        for entry in hosts.values { entry.host.layer?.removeAnimation(forKey: "hold") }
        guard BrowserTab.skipsPaintWait, let id = shownID, let host = hosts[id]?.host, host.hostsLiveView,
            let tab = host.tab
        else { return crossfade(token) }
        let webView = tab.webView
        // the incoming page has nothing to show until it has painted in this window; its fade
        // replaces the hold in one transaction
        let hold = CABasicAnimation(keyPath: "opacity")
        hold.fromValue = 0
        hold.toValue = 0
        hold.duration = 1
        // held by its model value too: a frame composited without the hold must not show it
        clear.insert(id)
        host.alphaValue = 0
        if tab.url == nil {
            hold.repeatCount = .infinity
            host.layer?.add(hold, forKey: "hold")
            pendingID = id
            // the page it leaves stays until this one commits, at most 1 s
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, token == fadeToken, pendingID == id else { return }
                crossfade(token, incoming: false)
            }
            return
        }
        host.layer?.add(hold, forKey: "hold")
        let start = { [weak self] in
            guard let self, token == fadeToken, startedToken != token else { return }
            startedToken = token
            crossfade(token)
        }
        let present = { unsafeBitCast(webView, to: WKWebViewPresentationSPI.self)._doAfterNextPresentationUpdate(start) }
        // a page fresh from its commit stays held, over the page it replaces, until it paints something worth showing
        if tab.hasPainted { present() } else { tab.afterPaint.append(present) }
        DispatchQueue.main.asyncAfter(deadline: .now() + (tab.hasPainted ? 0.25 : 0.6), execute: start)
    }

    private func crossfade(_ token: Int, incoming: Bool = true) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.duration = Motion.contentSwapDuration * SplitMorph.pace
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // a frame drawn before the fade's begin time would show its end
        animation.fillMode = .backwards
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, token == fadeToken else { return }
            if let id = fadingID, !mounted.contains(id) {
                hosts[id]?.host.removeFromSuperview()
                hosts[id] = nil
            }
            fadingID = nil
            applyVisibility()
        }
        if incoming, let id = shownID, let host = hosts[id]?.host, let layer = host.layer {
            animation.fromValue = 0
            animation.toValue = 1
            layer.removeAnimation(forKey: "hold")
            clear.remove(id)
            host.alphaValue = 1
            if !isCovered { layer.add(animation, forKey: "fade") }
        } else if let id = fadingID, let host = hosts[id]?.host {
            animation.fromValue = 1
            animation.toValue = 0
            clear.insert(id)
            host.alphaValue = 0
            host.layer?.add(animation, forKey: "fade")
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        if !bounds.isEmpty {
            BrowserWindows.shared.manager(for: window)?.pageSize = CGSize(
                width: floor(bounds.width), height: floor(bounds.height))
        }
        for (id, entry) in hosts {
            let frame = peekSizes[id].map { CGRect(origin: bounds.origin, size: $0) } ?? bounds
            guard entry.host.frame != frame else { continue }
            entry.host.frame = frame
            entry.host.needsLayout = true
        }
    }

    /// only the shown page takes the pointer; the one fading out under it never does
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let id = shownID, let host = hosts[id]?.host, !host.isHidden else { return nil }
        return host.hitTest(convert(point, from: superview))
    }
}

/// a grip that resizes a developer viewport: the page is centred, so the edge follows the pointer at twice the drag
final class ViewportHandle: NSView {
    enum Edge: CaseIterable { case right, bottom, corner }
    static let length: CGFloat = 36
    let edge: Edge
    private weak var host: WebHostView?
    private var start: (viewport: CGSize, point: CGPoint)?
    /// Escape, while a drag is down, puts the viewport back
    private var escape: Any?

    init(edge: Edge, host: WebHostView) {
        (self.edge, self.host) = (edge, host)
        super.init(frame: .zero)
        wantsLayer = true
        let grip = CALayer()
        grip.cornerCurve = .continuous
        layer?.addSublayer(grip)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        let label =
            switch edge {
            case .right: "Viewport Width"
            case .bottom: "Viewport Height"
            case .corner: "Viewport Size"
            }
        setAccessibilityLabel(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        guard let grip = layer?.sublayers?.first else { return }
        let thick = min(bounds.width, bounds.height) / 4
        grip.frame =
            switch edge {
            case .right: bounds.insetBy(dx: (bounds.width - thick) / 2, dy: 0)
            case .bottom: bounds.insetBy(dx: 0, dy: (bounds.height - thick) / 2)
            case .corner: bounds.insetBy(dx: (bounds.width - 2 * thick) / 2, dy: (bounds.height - 2 * thick) / 2)
            }
        grip.cornerRadius = min(grip.frame.width, grip.frame.height) / 2
        let ink = BrowserWindows.shared.manager(for: window)?.currentSpace.appearance.cardInk ?? .white
        grip.backgroundColor = NSColor(ink).withAlphaComponent(0.35).cgColor
    }

    private var cursor: NSCursor {
        let position: NSCursor.FrameResizePosition =
            switch edge {
            case .right: .right
            case .bottom: .bottom
            case .corner: .bottomRight
            }
        return .frameResize(position: position, directions: .all)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { end() }
    }

    override func mouseDown(with event: NSEvent) {
        guard let viewport = host?.tab?.devViewport else { return }
        start = (viewport, event.locationInWindow)
        DragCursor.hold(cursor)
        escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] key in
            guard key.keyCode == 53, let self, let start else { return key }
            host?.tab?.devViewport = start.viewport
            end()
            return nil
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        resize(start.viewport, by: CGSize(width: event.locationInWindow.x - start.point.x, height: start.point.y - event.locationInWindow.y))
    }

    override func mouseUp(with event: NSEvent) { end() }

    private func end() {
        start = nil
        escape.map(NSEvent.removeMonitor)
        escape = nil
    }

    /// `drag` in the host's points, down and right positive
    private func resize(_ viewport: CGSize, by drag: CGSize) {
        guard let tab = host?.tab else { return }
        let range = DevMode.viewportRange, scale = tab.devScale
        func grown(_ side: CGFloat, _ by: CGFloat) -> CGFloat { min(range.upperBound, max(range.lowerBound, (side + 2 * by / scale).rounded())) }
        tab.devViewport = CGSize(
            width: edge == .bottom ? viewport.width : grown(viewport.width, drag.width),
            height: edge == .right ? viewport.height : grown(viewport.height, drag.height))
    }
}
