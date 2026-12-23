// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import Accelerate
import SwiftUI
import WebKit

/// clicks fall through to the page under it
private final class Still: NSImageView {
    nonisolated override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// presses fall through to the host, which drags the window when the page is away
private final class DockSlot: NSView {
    nonisolated override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Off-main Accelerate 3-pass `vImageBoxConvolve_ARGB8888` Gaussian blur approximation for drag
/// and shell-slide resize snapshots. Smoothly blurs a 640px-capped snapshot in ~1-2ms with zero
/// permanent CoreImage shader cache memory.
private nonisolated enum DragSnapshotBlur {
    static func blur(_ source: CGImage, radius: CGFloat) -> CGImage? {
        let width = source.width
        let height = source.height
        guard width > 0, height > 0, radius.isFinite else { return nil }

        let clampedRadius = Double(min(max(radius, 2.0), 40.0))
        var boxSize = UInt32(floor(clampedRadius * 3.0 * sqrt(2.0 * Double.pi) / 4.0 + 0.5))
        if boxSize < 3 { boxSize = 3 }
        if boxSize % 2 == 0 { boxSize += 1 }

        let colorSpace: CGColorSpace = {
            if let space = source.colorSpace, space.model == .rgb {
                return space
            }
            return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        }()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        guard let ctxA = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: bitmapInfo
        ),
        let ctxB = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: bitmapInfo
        ),
        let dataA = ctxA.data,
        let dataB = ctxB.data
        else { return nil }

        ctxA.interpolationQuality = .none
        ctxA.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))

        var bufA = vImage_Buffer(
            data: dataA,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: ctxA.bytesPerRow
        )
        var bufB = vImage_Buffer(
            data: dataB,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: ctxB.bytesPerRow
        )

        let flags = vImage_Flags(kvImageEdgeExtend)
        let tempSize = vImageBoxConvolve_ARGB8888(
            &bufA, &bufB, nil, 0, 0, boxSize, boxSize, nil,
            flags | vImage_Flags(kvImageGetTempBufferSize)
        )
        guard tempSize >= 0 else { return nil }
        let tempBuffer: UnsafeMutableRawPointer? = tempSize > 0
            ? UnsafeMutableRawPointer.allocate(byteCount: tempSize, alignment: 64)
            : nil
        defer { tempBuffer?.deallocate() }

        guard vImageBoxConvolve_ARGB8888(&bufA, &bufB, tempBuffer, 0, 0, boxSize, boxSize, nil, flags) == kvImageNoError,
              vImageBoxConvolve_ARGB8888(&bufB, &bufA, tempBuffer, 0, 0, boxSize, boxSize, nil, flags) == kvImageNoError,
              vImageBoxConvolve_ARGB8888(&bufA, &bufB, tempBuffer, 0, 0, boxSize, boxSize, nil, flags) == kvImageNoError
        else { return nil }

        return ctxB.makeImage()
    }
}

/// a stable slot for a tab's `WKWebView` in a browser window; it sits empty while
/// the mini-player borrows the view, so SwiftUI never tears the view down
final class WebHostView: NSView {
    weak var tab: BrowserTab?
    /// the last frame of the page, shown while another window has the real thing or over it as it wakes
    private let still = Still()
    /// what WebKit resizes in the page's stead to make room for a docked Web Inspector, so the page's frame stays ours
    private let dockSlot = DockSlot()
    /// edge-to-edge 1-shot pre-blurred GPU snapshot layer placed above `WKWebView` during
    /// interactive sidebar/panel drags and animated shell slides so widening and shrinking scale
    /// one cached 640px texture with zero live blur, zero void strip, and zero visual pop on release
    private let frozenSnapshotLayer: CALayer = {
        let layer = CALayer()
        layer.actions = [
            "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "contents": NSNull(),
            "opacity": NSNull(), "hidden": NSNull(), "contentsGravity": NSNull(),
            "contentsScale": NSNull(), "zPosition": NSNull(),
        ]
        layer.contentsGravity = .resize
        layer.zPosition = 900
        layer.opacity = 0
        layer.isHidden = true
        return layer
    }()
    /// lightweight flat-color tint scrim giving instant response while the pre-blurred snapshot arrives
    /// and handling Reduce Transparency cleanly
    private let dragScrimLayer: CALayer = {
        let layer = CALayer()
        layer.actions = [
            "bounds": NSNull(), "position": NSNull(), "frame": NSNull(),
            "opacity": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(), "zPosition": NSNull(),
        ]
        layer.zPosition = 910
        layer.opacity = 0
        layer.isHidden = true
        return layer
    }()
    private var clipCornerRadii: (topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) = (0, 0, 0, 0)
    private var hasAppliedCornerRadii = false
    private var cornerMaskLayer: CAShapeLayer?
    private var lastCornerMaskSize: CGSize = .zero
    private var lastCornerMaskRadii: (topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) = (-1, -1, -1, -1)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // the page may outgrow this view mid-resize (see `layout()`)
        clipsToBounds = true
        still.imageScaling = .scaleProportionallyUpOrDown
        still.isHidden = true
        addSubview(dockSlot)
        addSubview(still)
        layer?.addSublayer(frozenSnapshotLayer)
        layer?.addSublayer(dragScrimLayer)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(reclaim), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(
            self, selector: #selector(reclaim), name: BrowserWindows.didRegisterNotification, object: nil)
        center.addObserver(
            self, selector: #selector(windowDidResignKey), name: NSWindow.didResignKeyNotification, object: nil)
        center.addObserver(
            self, selector: #selector(windowWillStartLiveResize),
            name: NSWindow.willStartLiveResizeNotification, object: nil)
        center.addObserver(
            self, selector: #selector(windowDidResize), name: NSWindow.didResizeNotification, object: nil)
    }

    deinit {
        blurSnapshotTask?.cancel()
        unblurFloorWorkItem?.cancel()
        unblurCeilingWorkItem?.cancel()
        settleTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used from a nib") }

    /// Synchronizes hardware corner clipping on `WebHostView.layer` in the exact same Core Animation
    /// transaction as layout so `WKWebView` never lags behind SwiftUI `.clipShape` during shell slides.
    func setCornerRadii(topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) {
        let ctl = max(topLeft, 0)
        let ctr = max(topRight, 0)
        let cbr = max(bottomRight, 0)
        let cbl = max(bottomLeft, 0)
        if hasAppliedCornerRadii,
           abs(clipCornerRadii.topLeft - ctl) <= 0.01,
           abs(clipCornerRadii.topRight - ctr) <= 0.01,
           abs(clipCornerRadii.bottomRight - cbr) <= 0.01,
           abs(clipCornerRadii.bottomLeft - cbl) <= 0.01
        {
            return
        }
        hasAppliedCornerRadii = true
        clipCornerRadii = (topLeft: ctl, topRight: ctr, bottomRight: cbr, bottomLeft: cbl)
        syncCornerClipping()
    }

    private func syncCornerClipping() {
        guard let rootLayer = layer else { return }
        let tl = max(clipCornerRadii.topLeft, 0)
        let tr = max(clipCornerRadii.topRight, 0)
        let br = max(clipCornerRadii.bottomRight, 0)
        let bl = max(clipCornerRadii.bottomLeft, 0)

        let nonZero = [tl, tr, br, bl].filter { $0 > 0.01 }
        let allEqualNonZero: Bool = {
            guard let first = nonZero.first else { return true }
            return nonZero.allSatisfy { abs($0 - first) <= 0.01 }
        }()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if nonZero.isEmpty {
            if rootLayer.mask != nil { rootLayer.mask = nil }
            if rootLayer.cornerRadius != 0 { rootLayer.cornerRadius = 0 }
            if rootLayer.cornerCurve != .continuous { rootLayer.cornerCurve = .continuous }
            if rootLayer.maskedCorners != [] { rootLayer.maskedCorners = [] }
            if !rootLayer.masksToBounds { rootLayer.masksToBounds = true }
            lastCornerMaskSize = .zero
            lastCornerMaskRadii = (-1, -1, -1, -1)
            return
        }

        if allEqualNonZero, let r = nonZero.first {
            var activeCorners: CACornerMask = []
            let flipped = rootLayer.isGeometryFlipped
            if tl > 0.01 { activeCorners.insert(flipped ? .layerMinXMinYCorner : .layerMinXMaxYCorner) }
            if tr > 0.01 { activeCorners.insert(flipped ? .layerMaxXMinYCorner : .layerMaxXMaxYCorner) }
            if bl > 0.01 { activeCorners.insert(flipped ? .layerMinXMaxYCorner : .layerMinXMinYCorner) }
            if br > 0.01 { activeCorners.insert(flipped ? .layerMaxXMaxYCorner : .layerMaxXMinYCorner) }

            if rootLayer.mask != nil { rootLayer.mask = nil }
            if abs(rootLayer.cornerRadius - r) > 0.01 { rootLayer.cornerRadius = r }
            if rootLayer.cornerCurve != .continuous { rootLayer.cornerCurve = .continuous }
            if rootLayer.maskedCorners != activeCorners { rootLayer.maskedCorners = activeCorners }
            if !rootLayer.masksToBounds { rootLayer.masksToBounds = true }
            lastCornerMaskSize = .zero
            lastCornerMaskRadii = (-1, -1, -1, -1)
            return
        }

        if rootLayer.cornerRadius != 0 { rootLayer.cornerRadius = 0 }
        if !rootLayer.masksToBounds { rootLayer.masksToBounds = true }
        guard bounds.width > 0, bounds.height > 0 else {
            if rootLayer.mask != nil { rootLayer.mask = nil }
            lastCornerMaskSize = .zero
            return
        }

        let mask: CAShapeLayer
        if let existing = cornerMaskLayer {
            mask = existing
        } else {
            let shape = CAShapeLayer()
            shape.actions = [
                "bounds": NSNull(), "position": NSNull(), "frame": NSNull(),
                "path": NSNull(), "fillColor": NSNull(),
            ]
            shape.fillColor = NSColor.black.cgColor
            cornerMaskLayer = shape
            mask = shape
        }
        if rootLayer.mask !== mask {
            rootLayer.mask = mask
        }
        if mask.frame != bounds {
            mask.frame = bounds
        }
        let radiiChanged = abs(lastCornerMaskRadii.topLeft - tl) > 0.01
            || abs(lastCornerMaskRadii.topRight - tr) > 0.01
            || abs(lastCornerMaskRadii.bottomRight - br) > 0.01
            || abs(lastCornerMaskRadii.bottomLeft - bl) > 0.01
        if lastCornerMaskSize != bounds.size || radiiChanged {
            let rect = CGRect(origin: .zero, size: bounds.size)
            let flipped = rootLayer.isGeometryFlipped
            let shape = UnevenRoundedRectangle(
                topLeadingRadius: flipped ? tl : bl,
                bottomLeadingRadius: flipped ? bl : tl,
                bottomTrailingRadius: flipped ? br : tr,
                topTrailingRadius: flipped ? tr : br,
                style: .continuous)
            mask.path = shape.path(in: rect).cgPath
            lastCornerMaskSize = bounds.size
            lastCornerMaskRadii = (tl, tr, br, bl)
        }
    }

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
        if subview is WKWebView, !Self.isInspector(subview) {
            if isBlurResizing || isAwaitingUnblurSettle || isResizeShieldVisible {
                resetResizeBlurImmediate()
            }
            showStill()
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

    /// safety guarantee: a user window live-resize immediately releases any drag freeze and snapshot shield
    @objc private func windowWillStartLiveResize(_ note: Notification) {
        guard note.object as? NSWindow === window else { return }
        if isBlurResizing || isAwaitingUnblurSettle || isResizeShieldVisible {
            resetResizeBlurImmediate()
        }
    }

    /// safety guarantee: programmatic or tiled window resize outside an active blur resize clears any lingering shield
    @objc private func windowDidResize(_ note: Notification) {
        guard note.object as? NSWindow === window else { return }
        if !isBlurResizing && (isAwaitingUnblurSettle || isResizeShieldVisible) {
            resetResizeBlurImmediate()
        }
    }

    // MARK: - Unified 1-shot pre-blurred GPU snapshot resize engine

    private static let presentationUpdateSelector = NSSelectorFromString("_doAfterNextPresentationUpdate:")
    private static let snapshotOpacityAnimationKey = "frozenSnapshotOpacity"
    private static let scrimOpacityAnimationKey = "dragScrimOpacity"
    private static let targetSnapshotBlurRadius: CGFloat = 22.0
    private static let maxDragSnapshotWidth: Int = 640

    /// true while `BrowserShell` is running any sidebar/panel drag or animated shell width slide
    private var isBlurResizing = false
    /// true after committing the single post-resize frame while holding the blurred snapshot for WebKit/SPA reflow
    private var isAwaitingUnblurSettle = false
    /// true while `frozenSnapshotLayer` is actively dissolving out after reflow
    private var isDissolvingSnapshot = false
    /// true while an async 1-shot `takeSnapshot` + Accelerate blur is in flight
    private var isSnapshotCaptureInFlight = false
    /// callbacks awaiting the currently in-flight pre-blurred snapshot (flushed on success, error, or reset)
    private var pendingSnapshotReadyCallbacks: [() -> Void] = []
    /// fade-in duration for the currently in-flight blurred snapshot install
    private var activeFadeInDuration: CFTimeInterval = 0.08
    /// monotonic token invalidating stale snapshot/blur/unblur/dissolve callbacks whenever a new resize starts or clears
    private var dragResizeGeneration = 0
    nonisolated(unsafe) private var blurSnapshotTask: Task<Void, Never>?
    nonisolated(unsafe) private var unblurFloorWorkItem: DispatchWorkItem?
    nonisolated(unsafe) private var unblurCeilingWorkItem: DispatchWorkItem?
    /// when true, pin the physical right edge (`x = bounds.width - width`) during blur resizes;
    /// when false, pin the physical left edge (`x = 0`)
    private var shellAnchorTrailing = false

    private var isResizeShieldVisible: Bool {
        !frozenSnapshotLayer.isHidden || !dragScrimLayer.isHidden
    }

    private func flushPendingSnapshotReadyCallbacks() {
        guard !pendingSnapshotReadyCallbacks.isEmpty else { return }
        let callbacks = pendingSnapshotReadyCallbacks
        pendingSnapshotReadyCallbacks.removeAll()
        for callback in callbacks {
            callback()
        }
    }

    private func cancelUnblurSettle() {
        unblurFloorWorkItem?.cancel()
        unblurFloorWorkItem = nil
        unblurCeilingWorkItem?.cancel()
        unblurCeilingWorkItem = nil
        isAwaitingUnblurSettle = false
    }

    private func cancelBlurSnapshotTask() {
        blurSnapshotTask?.cancel()
        blurSnapshotTask = nil
    }

    private func syncDragShieldFrames() {
        if let rootLayer = layer {
            if frozenSnapshotLayer.superlayer !== rootLayer {
                rootLayer.addSublayer(frozenSnapshotLayer)
            }
            if dragScrimLayer.superlayer !== rootLayer {
                rootLayer.addSublayer(dragScrimLayer)
            }
        }
        if frozenSnapshotLayer.frame != bounds {
            frozenSnapshotLayer.frame = bounds
        }
        if dragScrimLayer.frame != bounds {
            dragScrimLayer.frame = bounds
        }
    }

    private func applyFrozenDragPlacement(to webView: WKWebView) {
        let stage = stage
        let size = webView.frame.size
        let x = shellAnchorTrailing ? stage.maxX - size.width : stage.minX
        let y = stage.maxY - size.height
        let anchored = CGRect(origin: CGPoint(x: x, y: y), size: size)
        if webView.frame != anchored {
            webView.frame = anchored
        }
    }

    private func currentPresentationOpacity(of targetLayer: CALayer, key: String) -> Float {
        guard !targetLayer.isHidden else { return 0 }
        if targetLayer.animation(forKey: key) != nil {
            return targetLayer.presentation()?.opacity ?? targetLayer.opacity
        }
        return targetLayer.opacity
    }

    private func applyDragScrimColor(reduceTransparency: Bool) {
        let match = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua, .vibrantDark, .vibrantLight])
        let isDark = match == .darkAqua || match == .vibrantDark
        if reduceTransparency {
            dragScrimLayer.backgroundColor = isDark
                ? NSColor(srgbRed: 0.10, green: 0.10, blue: 0.12, alpha: 0.36).cgColor
                : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 0.36).cgColor
        } else {
            dragScrimLayer.backgroundColor = isDark
                ? NSColor.black.withAlphaComponent(0.06).cgColor
                : NSColor.white.withAlphaComponent(0.06).cgColor
        }
    }

    private func showDragScrim(reduceTransparency: Bool) {
        applyDragScrimColor(reduceTransparency: reduceTransparency)
        if !dragScrimLayer.isHidden,
           dragScrimLayer.opacity >= 0.999,
           dragScrimLayer.animation(forKey: Self.scrimOpacityAnimationKey) != nil
        {
            return
        }
        let fromOpacity = currentPresentationOpacity(of: dragScrimLayer, key: Self.scrimOpacityAnimationKey)
        let duration: TimeInterval = Motion.reduceMotion ? 0.04 : 0.08
        dragScrimLayer.removeAnimation(forKey: Self.scrimOpacityAnimationKey)
        dragScrimLayer.isHidden = false
        dragScrimLayer.opacity = 1
        if abs(1 - fromOpacity) > 0.001 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = fromOpacity
            fade.toValue = Float(1)
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.fillMode = .backwards
            dragScrimLayer.add(fade, forKey: Self.scrimOpacityAnimationKey)
        }
    }

    private func restoreLiveSnapshotOpacity(fadeInDuration: CFTimeInterval) {
        if !frozenSnapshotLayer.isHidden,
           frozenSnapshotLayer.opacity >= 0.999,
           frozenSnapshotLayer.animation(forKey: Self.snapshotOpacityAnimationKey) != nil
        {
            return
        }
        let fromOpacity = currentPresentationOpacity(of: frozenSnapshotLayer, key: Self.snapshotOpacityAnimationKey)
        frozenSnapshotLayer.removeAnimation(forKey: Self.snapshotOpacityAnimationKey)
        frozenSnapshotLayer.opacity = 1
        if abs(1 - fromOpacity) > 0.001 {
            let restore = CABasicAnimation(keyPath: "opacity")
            restore.fromValue = fromOpacity
            restore.toValue = Float(1)
            restore.duration = Motion.reduceMotion ? 0.04 : min(fadeInDuration, 0.08)
            restore.timingFunction = CAMediaTimingFunction(name: .easeOut)
            restore.fillMode = .backwards
            frozenSnapshotLayer.add(restore, forKey: Self.snapshotOpacityAnimationKey)
        }
    }

    private func installFrozenSnapshot(_ cgImage: CGImage, animated: Bool, fadeInDuration: CFTimeInterval) {
        let fromOpacity = currentPresentationOpacity(of: frozenSnapshotLayer, key: Self.snapshotOpacityAnimationKey)
        let duration: TimeInterval = animated ? (Motion.reduceMotion ? 0.04 : fadeInDuration) : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncDragShieldFrames()
        frozenSnapshotLayer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        frozenSnapshotLayer.contents = cgImage
        frozenSnapshotLayer.isHidden = false
        if duration > 0, abs(1 - fromOpacity) > 0.001 {
            frozenSnapshotLayer.removeAnimation(forKey: Self.snapshotOpacityAnimationKey)
            frozenSnapshotLayer.opacity = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = fromOpacity
            fade.toValue = Float(1)
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.fillMode = .backwards
            frozenSnapshotLayer.add(fade, forKey: Self.snapshotOpacityAnimationKey)
        } else {
            frozenSnapshotLayer.removeAnimation(forKey: Self.snapshotOpacityAnimationKey)
            frozenSnapshotLayer.opacity = 1
        }
        CATransaction.commit()
    }

    private func clearFrozenSnapshotImmediate() {
        isDissolvingSnapshot = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frozenSnapshotLayer.removeAnimation(forKey: Self.snapshotOpacityAnimationKey)
        frozenSnapshotLayer.opacity = 0
        frozenSnapshotLayer.isHidden = true
        frozenSnapshotLayer.contents = nil
        dragScrimLayer.removeAnimation(forKey: Self.scrimOpacityAnimationKey)
        dragScrimLayer.opacity = 0
        dragScrimLayer.isHidden = true
        CATransaction.commit()
        clearDragBackingColor()
    }

    private func applyDragBackingColor(for webView: WKWebView) {
        var resolved: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if let underColor: NSColor = webView.underPageBackgroundColor,
               let under = underColor.usingColorSpace(.sRGB),
               under.alphaComponent > 0.05
            {
                resolved = under.cgColor
                return
            }
            let match = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua, .vibrantDark, .vibrantLight])
            let isDark = match == .darkAqua || match == .vibrantDark
            resolved = isDark
                ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1).cgColor
                : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1).cgColor
        }
        if let color = resolved, layer?.backgroundColor != color {
            layer?.backgroundColor = color
        }
    }

    private func clearDragBackingColor() {
        guard layer?.backgroundColor != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = nil
        CATransaction.commit()
    }

    /// Freezes `WKWebView.frame.size` at 1:1 scale, captures ONE 640px-capped snapshot, runs a 1-shot
    /// off-main Accelerate Gaussian blur, and scales that cached texture via `CALayer.contentsGravity = .resize`
    /// across drags and animated shell slides (zero live blur, zero mid-slide DOM reflows).
    /// Supports zero-flash mid-flight reversals, handoffs, and re-triggers during settle/dissolve.
    func beginBlurResize(
        anchorTrailing: Bool,
        fadeInDuration: CFTimeInterval = 0.08,
        onSnapshotReady: (() -> Void)? = nil
    ) {
        guard !isHiddenOrHasHiddenAncestor, let webView = page,
              webView.bounds.width > 1, webView.bounds.height > 1
        else {
            resetResizeBlurImmediate()
            onSnapshotReady?()
            return
        }

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

        // Mid-flight reversal / handoff while already blur-resizing: never tear down or re-capture.
        if isBlurResizing {
            shellAnchorTrailing = anchorTrailing
            if !frozenSnapshotLayer.isHidden, frozenSnapshotLayer.contents != nil {
                cancelUnblurSettle()
                isDissolvingSnapshot = false
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                applyDragBackingColor(for: webView)
                syncDragShieldFrames()
                showDragScrim(reduceTransparency: reduceTransparency)
                restoreLiveSnapshotOpacity(fadeInDuration: fadeInDuration)
                applyFrozenDragPlacement(to: webView)
                CATransaction.commit()
                onSnapshotReady?()
                return
            }
            if isSnapshotCaptureInFlight {
                activeFadeInDuration = min(activeFadeInDuration, fadeInDuration)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                syncDragShieldFrames()
                applyFrozenDragPlacement(to: webView)
                CATransaction.commit()
                if let onSnapshotReady {
                    pendingSnapshotReadyCallbacks.append(onSnapshotReady)
                }
                return
            }
        }

        // Re-triggered during post-resize settle or dissolve with a live blurred snapshot:
        // cancel dissolve and restore full opacity immediately so Frame 0 is already blurred (zero flash).
        if (isAwaitingUnblurSettle || isDissolvingSnapshot),
           !frozenSnapshotLayer.isHidden, frozenSnapshotLayer.contents != nil
        {
            dragResizeGeneration += 1
            cancelBlurSnapshotTask()
            cancelUnblurSettle()
            isDissolvingSnapshot = false
            isSnapshotCaptureInFlight = false
            flushPendingSnapshotReadyCallbacks()
            isBlurResizing = true
            shellAnchorTrailing = anchorTrailing
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyDragBackingColor(for: webView)
            syncDragShieldFrames()
            showDragScrim(reduceTransparency: reduceTransparency)
            restoreLiveSnapshotOpacity(fadeInDuration: fadeInDuration)
            applyFrozenDragPlacement(to: webView)
            CATransaction.commit()
            onSnapshotReady?()
            return
        }

        // Fresh blur-resize start: freeze `WKWebView` at 1:1 and run 1-shot 640px Accelerate pre-blur.
        dragResizeGeneration += 1
        let generation = dragResizeGeneration
        cancelBlurSnapshotTask()
        cancelUnblurSettle()
        isDissolvingSnapshot = false
        flushPendingSnapshotReadyCallbacks()
        isBlurResizing = true
        isSnapshotCaptureInFlight = true
        shellAnchorTrailing = anchorTrailing
        activeFadeInDuration = fadeInDuration
        if let onSnapshotReady {
            pendingSnapshotReadyCallbacks.append(onSnapshotReady)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyDragBackingColor(for: webView)
        syncDragShieldFrames()
        showDragScrim(reduceTransparency: reduceTransparency)
        applyFrozenDragPlacement(to: webView)
        CATransaction.commit()

        let snapRect = webView.bounds
        let hostPixelWidth = max(bounds.width * (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2), 1)
        let config = WKSnapshotConfiguration()
        config.rect = snapRect
        config.snapshotWidth = NSNumber(value: min(Int(max(snapRect.width, 1)), Self.maxDragSnapshotWidth))
        config.afterScreenUpdates = false
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.dragResizeGeneration == generation,
                      self.isBlurResizing,
                      !self.isHiddenOrHasHiddenAncestor
                else {
                    if self.dragResizeGeneration == generation {
                        self.isSnapshotCaptureInFlight = false
                        self.flushPendingSnapshotReadyCallbacks()
                    }
                    return
                }
                guard let image,
                      let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                else {
                    self.isSnapshotCaptureInFlight = false
                    self.flushPendingSnapshotReadyCallbacks()
                    return
                }
                if reduceTransparency {
                    self.isSnapshotCaptureInFlight = false
                    self.installFrozenSnapshot(
                        cgImage,
                        animated: self.frozenSnapshotLayer.isHidden || self.frozenSnapshotLayer.opacity < 0.99,
                        fadeInDuration: self.activeFadeInDuration)
                    self.flushPendingSnapshotReadyCallbacks()
                    return
                }
                let scaledRadius = Self.targetSnapshotBlurRadius * (CGFloat(cgImage.width) / hostPixelWidth)
                let blurTask = Task.detached(priority: .userInitiated) {
                    DragSnapshotBlur.blur(cgImage, radius: scaledRadius)
                }
                self.blurSnapshotTask = Task { @MainActor [weak self] in
                    let blurred = await withTaskCancellationHandler {
                        await blurTask.value
                    } onCancel: {
                        blurTask.cancel()
                    }
                    guard let self else { return }
                    guard !Task.isCancelled,
                          self.dragResizeGeneration == generation,
                          self.isBlurResizing,
                          !self.isHiddenOrHasHiddenAncestor
                    else {
                        if self.dragResizeGeneration == generation {
                            self.isSnapshotCaptureInFlight = false
                            self.flushPendingSnapshotReadyCallbacks()
                        }
                        return
                    }
                    let finalImage = blurred ?? cgImage
                    let shouldAnimate = self.frozenSnapshotLayer.isHidden || self.frozenSnapshotLayer.opacity < 0.99
                    self.isSnapshotCaptureInFlight = false
                    self.installFrozenSnapshot(
                        finalImage,
                        animated: shouldAnimate,
                        fadeInDuration: self.activeFadeInDuration)
                    self.flushPendingSnapshotReadyCallbacks()
                }
            }
        }
    }

    /// Commits one single `WKWebView` resize to the final settled bounds underneath the opaque
    /// pre-blurred `frozenSnapshotLayer`, waits for WebKit/SPA reflow to paint, then smoothly
    /// dissolves the snapshot out to zero idle overhead.
    func endBlurResize(immediate: Bool = false) {
        let wasBlurResizing = isBlurResizing
        let shieldVisible = isResizeShieldVisible
        isBlurResizing = false
        isSnapshotCaptureInFlight = false
        dragResizeGeneration += 1
        let generation = dragResizeGeneration
        cancelBlurSnapshotTask()
        cancelUnblurSettle()
        isDissolvingSnapshot = false
        flushPendingSnapshotReadyCallbacks()

        guard let webView = page else {
            clearFrozenSnapshotImmediate()
            return
        }

        let targetFrame = pageFrame(size: stage.size)
        let didResize = !isHiddenOrHasHiddenAncestor
            && (abs(webView.frame.width - targetFrame.width) > 0.5
                || abs(webView.frame.height - targetFrame.height) > 0.5)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncDragShieldFrames()
        if !isHiddenOrHasHiddenAncestor {
            setPageFrame(webView, size: stage.size)
        }
        CATransaction.commit()

        if immediate || isHiddenOrHasHiddenAncestor {
            clearFrozenSnapshotImmediate()
        } else if wasBlurResizing || shieldVisible {
            if !didResize && frozenSnapshotLayer.isHidden {
                clearFrozenSnapshotImmediate()
            } else {
                scheduleUnblurAfterReflow(for: webView, didResize: didResize, generation: generation)
            }
        }
    }

    /// Immediate safety reset used on tab switch, hide, unmount, window resize, and view detach
    /// so the pre-blurred snapshot shield can never remain stuck on screen.
    func resetResizeBlurImmediate() {
        isBlurResizing = false
        isSnapshotCaptureInFlight = false
        dragResizeGeneration += 1
        cancelBlurSnapshotTask()
        cancelUnblurSettle()
        isDissolvingSnapshot = false
        flushPendingSnapshotReadyCallbacks()
        if let webView = page {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if !isHiddenOrHasHiddenAncestor {
                setPageFrame(webView, size: stage.size)
            }
            CATransaction.commit()
        }
        clearFrozenSnapshotImmediate()
    }

    private func scheduleUnblurAfterReflow(for webView: WKWebView, didResize: Bool, generation: Int) {
        guard didResize, window != nil else {
            beginSnapshotDissolve(generation: generation)
            return
        }
        // Hold the opaque pre-blurred snapshot briefly so heavy SPAs complete ResizeObserver reflow
        // offscreen, then wait for WebKit's next presentation commit (bounded at 0.26s) before dissolving.
        let minSettle: TimeInterval = Motion.reduceMotion ? 0.07 : 0.11
        let maxWait: TimeInterval = Motion.reduceMotion ? 0.16 : 0.26
        isAwaitingUnblurSettle = true
        var didBeginDissolve = false
        let triggerDissolve = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.dragResizeGeneration == generation, !didBeginDissolve else { return }
                didBeginDissolve = true
                self.unblurFloorWorkItem?.cancel()
                self.unblurFloorWorkItem = nil
                self.unblurCeilingWorkItem?.cancel()
                self.unblurCeilingWorkItem = nil
                self.isAwaitingUnblurSettle = false
                self.beginSnapshotDissolve(generation: generation)
            }
        }
        let ceiling = DispatchWorkItem(block: triggerDissolve)
        unblurCeilingWorkItem = ceiling
        DispatchQueue.main.asyncAfter(deadline: .now() + maxWait, execute: ceiling)

        let floor = DispatchWorkItem { [weak self, weak webView] in
            MainActor.assumeIsolated {
                guard let self, self.dragResizeGeneration == generation else { return }
                self.unblurFloorWorkItem = nil
                guard let webView, webView.superview === self, !self.isHiddenOrHasHiddenAncestor else {
                    triggerDissolve()
                    return
                }
                if webView.responds(to: Self.presentationUpdateSelector) {
                    unsafeBitCast(webView, to: WKWebViewPresentationSPI.self)._doAfterNextPresentationUpdate(triggerDissolve)
                } else {
                    triggerDissolve()
                }
            }
        }
        unblurFloorWorkItem = floor
        DispatchQueue.main.asyncAfter(deadline: .now() + minSettle, execute: floor)
    }

    private func beginSnapshotDissolve(generation: Int) {
        guard dragResizeGeneration == generation else { return }
        guard isResizeShieldVisible else {
            clearFrozenSnapshotImmediate()
            return
        }
        isDissolvingSnapshot = true
        let duration: TimeInterval = Motion.reduceMotion ? 0.10 : 0.18
        let snapshotStartOpacity = currentPresentationOpacity(of: frozenSnapshotLayer, key: Self.snapshotOpacityAnimationKey)
        let scrimStartOpacity = currentPresentationOpacity(of: dragScrimLayer, key: Self.scrimOpacityAnimationKey)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.dragResizeGeneration == generation else { return }
                self.clearFrozenSnapshotImmediate()
            }
        }
        frozenSnapshotLayer.removeAnimation(forKey: Self.snapshotOpacityAnimationKey)
        frozenSnapshotLayer.opacity = 0
        if snapshotStartOpacity > 0.001 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = snapshotStartOpacity
            fade.toValue = Float(0)
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            frozenSnapshotLayer.add(fade, forKey: Self.snapshotOpacityAnimationKey)
        }
        dragScrimLayer.removeAnimation(forKey: Self.scrimOpacityAnimationKey)
        dragScrimLayer.opacity = 0
        if scrimStartOpacity > 0.001 {
            let scrimFade = CABasicAnimation(keyPath: "opacity")
            scrimFade.fromValue = scrimStartOpacity
            scrimFade.toValue = Float(0)
            scrimFade.duration = duration
            scrimFade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            dragScrimLayer.add(scrimFade, forKey: Self.scrimOpacityAnimationKey)
        }
        CATransaction.commit()
    }

    // MARK: - Resize settling

    /// fires once the host has stopped changing size
    private var settleTask: Task<Void, Never>?
    /// true between the first layout of a run and the settle
    private var isResizing = false

    /// while the host animates, a page that still covers it keeps its frame, and the exact frame
    /// lands once it stops: each `WKWebView` resize is a full relayout and a new IOSurface.
    /// During `BrowserShell`'s blur resize, `WKWebView` stays frozen at 1:1 under the cached
    /// pre-blurred snapshot until `endBlurResize` commits the single final frame.
    override func layout() {
        super.layout()
        syncCornerClipping()
        syncDragShieldFrames()
        let stage = stage
        if dockSlot.frame != stage { dockSlot.frame = stage }
        still.frame = pageFrame(size: stage.size)
        guard let webView = page else { return }
        if isBlurResizing {
            applyFrozenDragPlacement(to: webView)
            return
        }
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
            guard !Task.isCancelled, let self, !self.isBlurResizing else { return }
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

    /// an http(s) page shown in the key window becomes first responder, so `document.hasFocus()` holds, and the
    /// canvas of the easel the window shows does unless a text box in it has the keyboard; on mount and tab
    /// switch only, never from a hidden or unshown mount, and never over the field of a command bar that stays open
    func focusHostedWebView() {
        guard let window, window.isKeyWindow, !isHidden,
            !(window.firstResponder is NSText && BrowserWindows.shared.manager(for: window)?.isCommandBarVisible == true),
            let webView = page
        else { return }
        if let canvas = tab.flatMap(EaselPages.canvas(over:)) {
            if tab === BrowserWindows.shared.manager(for: window)?.displayedContentTab,
                (window.firstResponder as? NSView)?.isDescendant(of: canvas) != true
            {
                window.makeFirstResponder(canvas)
            }
            return
        }
        guard let scheme = webView.url?.scheme, scheme == "http" || scheme == "https",
            // a window not yet registered has no manager to ask
            let tab, BrowserWindows.shared.manager(for: window)?.isShowing(tab) != false
        else { return }
        window.makeFirstResponder(webView)
    }

    /// a slot can't claim the page until it has a window to compare against
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if isBlurResizing || isAwaitingUnblurSettle || isResizeShieldVisible {
                resetResizeBlurImmediate()
            }
            return
        }
        if let tab { host(tab.webView, borrowed: tab.isMiniPlayerActive) }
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
        container.tab = tab
        container.host(tab.webView, borrowed: tab.isMiniPlayerActive)
        container.isHidden = !isVisible && PerfFlags.hidesOffscreenPages
        return container
    }

    func updateNSView(_ nsView: WebHostView, context: Context) {
        nsView.tab = tab
        if nsView.hostsLiveView { nsView.coverWake() } else { nsView.showStill() }
        // reading `isMiniPlayerActive` re-runs this when the mini-player hands the view back
        nsView.host(tab.webView, borrowed: tab.isMiniPlayerActive)
        let hidden = !isVisible && PerfFlags.hidesOffscreenPages
        if nsView.isHidden != hidden {
            if hidden { nsView.resetResizeBlurImmediate() }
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
    var clipTopLeftRadius: CGFloat = 0
    var clipTopRightRadius: CGFloat = 0
    var clipBottomRightRadius: CGFloat = 0
    var clipBottomLeftRadius: CGFloat = 0

    func makeNSView(context: Context) -> PageStackView {
        let view = PageStackView()
        view.update(
            tabs: tabs,
            shownID: shownID,
            clipTopLeftRadius: clipTopLeftRadius,
            clipTopRightRadius: clipTopRightRadius,
            clipBottomRightRadius: clipBottomRightRadius,
            clipBottomLeftRadius: clipBottomLeftRadius)
        return view
    }

    func updateNSView(_ view: PageStackView, context: Context) {
        view.update(
            tabs: tabs,
            shownID: shownID,
            clipTopLeftRadius: clipTopLeftRadius,
            clipTopRightRadius: clipTopRightRadius,
            clipBottomRightRadius: clipBottomRightRadius,
            clipBottomLeftRadius: clipBottomLeftRadius)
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
    private var clipRadii: (topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) = (0, 0, 0, 0)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(
        tabs: [BrowserTab],
        shownID new: BrowserTab.ID?,
        clipTopLeftRadius: CGFloat = 0,
        clipTopRightRadius: CGFloat = 0,
        clipBottomRightRadius: CGFloat = 0,
        clipBottomLeftRadius: CGFloat = 0
    ) {
        clipRadii = (
            topLeft: clipTopLeftRadius,
            topRight: clipTopRightRadius,
            bottomRight: clipBottomRightRadius,
            bottomLeft: clipBottomLeftRadius)
        mounted = Set(tabs.map(\.id))
        let switched = new != shownID
        // still unhidden from its own fade out, so no unhide hands it the keyboard
        let warm = switched && new.flatMap { hosts[$0] }?.host.isHidden == false
        if switched {
            let holds = PerfFlags.holdsCrossfadePage
            // a page that never showed has nothing to fade from
            fadingID = shownID.flatMap { $0 != pendingID && hosts[$0] != nil && (holds || mounted.contains($0)) ? $0 : nil }
            shownID = new
        }
        for (id, entry) in hosts where !mounted.contains(id) && id != fadingID {
            entry.host.resetResizeBlurImmediate()
            entry.host.removeFromSuperview()
            hosts[id] = nil
        }
        for tab in tabs {
            if let entry = hosts[tab.id], entry.generation == tab.webViewGeneration {
                entry.host.setCornerRadii(
                    topLeft: clipRadii.topLeft, topRight: clipRadii.topRight,
                    bottomRight: clipRadii.bottomRight, bottomLeft: clipRadii.bottomLeft)
                if entry.host.hostsLiveView { entry.host.coverWake() } else { entry.host.showStill() }
                entry.host.host(tab.webView, borrowed: tab.isMiniPlayerActive)
                continue
            }
            hosts[tab.id]?.host.resetResizeBlurImmediate()
            hosts[tab.id]?.host.removeFromSuperview()
            let host = WebHostView(frame: bounds)
            host.wantsLayer = true
            host.tab = tab
            host.setCornerRadii(
                topLeft: clipRadii.topLeft, topRight: clipRadii.topRight,
                bottomRight: clipRadii.bottomRight, bottomLeft: clipRadii.bottomLeft)
            // hidden before it joins the window, so a warm page never starts out visible
            host.isHidden = isHidden(tab.id)
            addSubview(host)
            host.host(tab.webView, borrowed: tab.isMiniPlayerActive)
            hosts[tab.id] = (host, tab.webViewGeneration)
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

    /// Resets any lingering resize blur shield on hidden hosts and brings their frames up to date
    /// after a shell slide finishes.
    func syncHiddenHosts() {
        for (id, entry) in hosts where id != shownID && id != fadingID {
            entry.host.resetResizeBlurImmediate()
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
            if hidden { host.resetResizeBlurImmediate() }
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
                hosts[id]?.host.resetResizeBlurImmediate()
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
    nonisolated override func hitTest(_ point: NSPoint) -> NSView? {
        mainThreadHitTest {
            guard let id = shownID, let host = hosts[id]?.host, !host.isHidden else { return nil }
            return host.hitTest(convert(point, from: superview))
        }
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
