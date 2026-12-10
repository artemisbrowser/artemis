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

/// a stable slot for a tab's `WKWebView` in a browser window; it sits empty while
/// the mini-player borrows the view, so SwiftUI never tears the view down
final class WebHostView: NSView {
    weak var tab: BrowserTab? {
        didSet {
            devHoverWork?.cancel()
            devInside = false
            oldValue?.devBarHover = false
        }
    }

    /// the floating developer bar's trailing edge is the card's leading one (sidebar on the right)
    var devMirrored = false
    /// the corner that floats the developer bar, and the pending show/hide after it
    private var devTrackingArea: NSTrackingArea?
    private var devHoverWork: DispatchWorkItem?
    private var devInside = false
    /// the last frame of the page, shown while another window has the real thing or over it as it wakes
    private let still = Still()
    /// what WebKit resizes in the page's stead to make room for a docked Web Inspector, so the page's frame stays ours
    private let dockSlot = DockSlot()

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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let devTrackingArea { removeTrackingArea(devTrackingArea) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseMoved, .inVisibleRect, .activeInKeyWindow], owner: self, userInfo: nil)
        devTrackingArea = area
        addTrackingArea(area)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let tab, tab.isDevPage else { return super.mouseMoved(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        // hysteresis: once shown, the whole top strip keeps it up, so reaching
        // the bar's leftmost capsule never drops it mid-gesture
        let wide = tab.devBarHover ? bounds.width : 560
        let x = devMirrored ? bounds.minX : bounds.maxX - wide
        let zone = CGRect(x: x, y: bounds.maxY - 56, width: wide, height: 56)
        let inside = zone.contains(point)
        guard inside != devInside else { return }
        devInside = inside
        devHover(inside)
    }

    override func mouseExited(with event: NSEvent) {
        guard devInside else { return }
        devInside = false
        devHover(false)
    }

    /// dwell to show, a short grace to hide: a fast click on the page's own
    /// corner button lands before the bar ever takes the hit
    private func devHover(_ inside: Bool) {
        devHoverWork?.cancel()
        guard let tab else { return }
        let work = DispatchWorkItem { [weak self, weak tab] in
            guard let self, self.tab === tab else { return }
            tab?.devBarHover = inside
        }
        devHoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.25 : 0.5), execute: work)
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
        // WebKit's element fullscreen has the page in a window of its own; leave it there
        guard webView.fullscreenState == .notInFullscreen else { return false }
        guard let holder = webView.window, holder !== window else { return true }
        guard BrowserWindows.shared.manager(for: holder) != nil else { return true }
        guard window.isKeyWindow, let tab else { return false }
        return BrowserWindows.shared.manager(for: window)?.isShowing(tab) == true
    }

    /// the other window took the live view: stand its last frame in its place
    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        if subview is WKWebView, !Self.isInspector(subview) { showStill() }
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

    /// while the host animates, a page that still covers it keeps its frame, and the exact frame
    /// lands once it stops: each `WKWebView` resize is a full relayout and a new IOSurface. a page
    /// never grows past the host, which would clamp its scroll; a hidden one waits for the settle
    override func layout() {
        super.layout()
        let stage = stage
        if dockSlot.frame != stage { dockSlot.frame = stage }
        still.frame = pageFrame(size: stage.size)
        guard let webView = page else { return }
        guard PerfFlags.settlesPageResize else { return setPageFrame(webView, size: stage.size) }

        if !isHiddenOrHasHiddenAncestor {
            let page = webView.frame.size
            let covers =
                isResizing && page.width >= stage.width.rounded(.down) && page.height >= stage.height.rounded(.down)
            setPageFrame(webView, size: covers ? page : stage.size)
        }

        isResizing = true
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            isResizing = false
            if let webView = page { setPageFrame(webView, size: stage.size) }
        }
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

    /// an http(s) page shown in the key window becomes first responder, so
    /// `document.hasFocus()` holds; on mount and tab switch only, and never over
    /// the field of a command bar that stays open
    func focusHostedWebView() {
        guard let window, window.isKeyWindow,
            !(window.firstResponder is NSText && BrowserWindows.shared.manager(for: window)?.isCommandBarVisible == true),
            let webView = page,
            let scheme = webView.url?.scheme, scheme == "http" || scheme == "https"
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

    func makeNSView(context: Context) -> WebHostView {
        let container = WebHostView()
        container.devMirrored = context.environment.layoutDirection == .rightToLeft
        container.tab = tab
        container.host(tab.webView, borrowed: tab.isMiniPlayerActive)
        container.isHidden = !isVisible && PerfFlags.hidesOffscreenPages
        return container
    }

    func updateNSView(_ nsView: WebHostView, context: Context) {
        nsView.devMirrored = context.environment.layoutDirection == .rightToLeft
        nsView.tab = tab
        if nsView.hostsLiveView { nsView.coverWake() } else { nsView.showStill() }
        // reading `isMiniPlayerActive` re-runs this when the mini-player hands the view back
        nsView.host(tab.webView, borrowed: tab.isMiniPlayerActive)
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
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSViewType, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    let tabs: [BrowserTab]
    let shownID: BrowserTab.ID?

    func makeNSView(context: Context) -> PageStackView {
        let view = PageStackView()
        view.update(tabs: tabs, shownID: shownID, mirrored: context.environment.layoutDirection == .rightToLeft)
        return view
    }

    func updateNSView(_ view: PageStackView, context: Context) {
        view.update(tabs: tabs, shownID: shownID, mirrored: context.environment.layoutDirection == .rightToLeft)
    }
}

@objc private protocol WKWebViewPresentationSPI {
    func _doAfterNextPresentationUpdate(_ updateBlock: @escaping () -> Void)
}

final class PageStackView: NSView {
    private var hosts: [BrowserTab.ID: (host: WebHostView, generation: Int)] = [:]
    private var shownID: BrowserTab.ID?
    /// held opaque under the incoming page until its fade lands, mounted or not
    private var fadingID: BrowserTab.ID?
    private var fadeToken = 0
    /// the shown page, mounted before its first commit and held clear until it commits
    private var pendingID: BrowserTab.ID?
    private var startedToken = 0
    /// the tabs the card last asked for; a held page outside them goes when its fade lands
    private var mounted: Set<BrowserTab.ID> = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(tabs: [BrowserTab], shownID new: BrowserTab.ID?, mirrored: Bool) {
        mounted = Set(tabs.map(\.id))
        let switched = new != shownID
        if switched {
            let holds = PerfFlags.holdsCrossfadePage
            // a page that never showed has nothing to fade from
            fadingID = shownID.flatMap { $0 != pendingID && hosts[$0] != nil && (holds || mounted.contains($0)) ? $0 : nil }
            shownID = new
        }
        for (id, entry) in hosts where !mounted.contains(id) && id != fadingID {
            entry.host.removeFromSuperview()
            hosts[id] = nil
        }
        for tab in tabs {
            if let entry = hosts[tab.id], entry.generation == tab.webViewGeneration {
                entry.host.devMirrored = mirrored
                if entry.host.hostsLiveView { entry.host.coverWake() } else { entry.host.showStill() }
                entry.host.host(tab.webView, borrowed: tab.isMiniPlayerActive)
                continue
            }
            hosts[tab.id]?.host.removeFromSuperview()
            let host = WebHostView(frame: bounds)
            host.wantsLayer = true
            host.devMirrored = mirrored
            host.tab = tab
            // hidden before it joins the window, so a warm page never starts out visible
            host.isHidden = isHidden(tab.id)
            addSubview(host)
            host.host(tab.webView, borrowed: tab.isMiniPlayerActive)
            hosts[tab.id] = (host, tab.webViewGeneration)
        }
        applyVisibility()
        if switched {
            fade()
        } else if let id = pendingID, id == shownID, let host = hosts[id]?.host, host.tab?.url != nil {
            fade()
            host.focusHostedWebView()
        }
    }

    private func isHidden(_ id: BrowserTab.ID) -> Bool {
        id != shownID && id != fadingID && PerfFlags.hidesOffscreenPages
    }

    private func applyVisibility() {
        for (id, entry) in hosts {
            let host = entry.host
            host.layer?.zPosition = id == shownID ? 2 : (id == fadingID ? 1 : 0)
            host.alphaValue = id == shownID || id == fadingID ? 1 : 0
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
        if tab.url == nil {
            hold.repeatCount = .infinity
            host.layer?.add(hold, forKey: "hold")
            pendingID = id
            return crossfade(token, incoming: false)
        }
        host.layer?.add(hold, forKey: "hold")
        let start = { [weak self] in
            guard let self, token == fadeToken, startedToken != token else { return }
            startedToken = token
            crossfade(token)
        }
        unsafeBitCast(webView, to: WKWebViewPresentationSPI.self)._doAfterNextPresentationUpdate(start)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: start)
    }

    private func crossfade(_ token: Int, incoming: Bool = true) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.duration = Motion.contentSwapDuration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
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
        if incoming, let id = shownID, let layer = hosts[id]?.host.layer {
            animation.fromValue = 0
            animation.toValue = 1
            // a frame drawn before the fade's begin time would show the page at full opacity
            animation.fillMode = .backwards
            layer.removeAnimation(forKey: "hold")
            layer.add(animation, forKey: "fade")
        } else if let id = fadingID, let host = hosts[id]?.host {
            animation.fromValue = 1
            animation.toValue = 0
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
        for (host, _) in hosts.values where host.frame != bounds {
            host.frame = bounds
            host.needsLayout = true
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
