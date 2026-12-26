// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// `AddressText` as a picture in a layer, so a new address dissolves in the render server instead of laying the
/// sidebar out every frame; SwiftUI draws the words itself where there is no picture
struct AddressPicture: View {
    @Environment(\.displayScale) private var scale
    @Environment(\.colorSchemeContrast) private var contrast
    let tab: BrowserTab?
    let ink: Color
    /// false where the old address must go at once: a locked space, an address being edited
    let dissolves: Bool
    /// when the glide this address comes with set off, on the media clock
    var start: CFTimeInterval?

    /// room beside the words for a letter that leans out of its own width
    private static let bleed: CGFloat = 6

    /// the last picture, and the widths it is right for: from its own to the one it was drawn for, as nothing
    /// longer fitted there either
    private final class Drawn {
        var face: AddressLayer.Face?, scale: CGFloat = 0, height: CGFloat = 0
        var picture: CGImage?, fits: ClosedRange<CGFloat> = 0...0
        /// all the words' width, measured once a width is outgrown
        var whole: CGFloat?
    }
    @State private var drawn = Drawn()

    var body: some View {
        // as tall as the pill, so the words round to the pixels they'd take in it
        GeometryReader { room in
            let face = AddressLayer.Face(
                address: UrlField.displayText(for: tab), warns: UrlField.warnsNotSecure(tab), ink: ink, contrast: contrast)
            if let picture = picture(of: face, in: room.size) {
                AddressLayer(
                    face: face, picture: picture, scale: scale, dissolves: dissolves, start: start
                )
                .padding(.horizontal, -Self.bleed)
                .transition(.identity)
            } else {
                words(inPicture: false).contentTransition(.opacity).frame(maxHeight: .infinity).transition(.identity)
            }
        }
        .allowsHitTesting(false)
    }

    private func words(inPicture: Bool) -> some View {
        AddressText(tab: tab, inPicture: inPicture).font(.body).foregroundStyle(ink)
    }

    private func picture(of face: AddressLayer.Face, in room: CGSize) -> CGImage? {
        guard room.width > 0, room.height > 0 else { return nil }
        var most = room.width
        if drawn.face == face, drawn.scale == scale, drawn.height == room.height {
            if drawn.fits.contains(room.width) { return drawn.picture }
            if room.width > drawn.fits.upperBound {
                let whole = drawn.whole ?? draw(in: .infinity, height: room.height).map(width) ?? .infinity
                drawn.whole = whole
                if whole <= room.width { most = .infinity }
            }
        } else {
            (drawn.face, drawn.scale, drawn.height, drawn.whole) = (face, scale, room.height, nil)
        }
        drawn.picture = draw(in: most, height: room.height)
        drawn.fits = min(drawn.picture.map(width) ?? most, most)...most
        return drawn.picture
    }

    /// the width of the words in a picture of them
    private func width(_ picture: CGImage) -> CGFloat { CGFloat(picture.width) / scale - 2 * Self.bleed }

    private func draw(in width: CGFloat, height: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(
            content: words(inPicture: true).frame(height: height).padding(.horizontal, Self.bleed)
                .environment(\.displayScale, scale))
        renderer.proposedSize = .init(width: width + 2 * Self.bleed, height: height)
        renderer.scale = scale
        return renderer.cgImage
    }
}

struct AddressLayer: NSViewRepresentable {
    /// what the picture shows: a change of any part dissolves, a new width or scale only redraws
    struct Face: Equatable {
        let address: String, warns: Bool, ink: Color, contrast: ColorSchemeContrast
    }

    let face: Face
    let picture: CGImage
    let scale: CGFloat
    let dissolves: Bool
    let start: CFTimeInterval?

    func makeNSView(context: Context) -> Canvas { Canvas() }

    func updateNSView(_ view: Canvas, context: Context) {
        view.show(self, animated: context.transaction.animation != nil)
    }

    final class Canvas: NSView, CAAnimationDelegate {
        /// a sublayer, as AppKit sets the contents scale of a view's own layer
        private let still = CALayer()
        private(set) var face: Face?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(still)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        var isDissolving: Bool { still.animation(forKey: kCATransition) != nil }

        fileprivate func show(_ new: AddressLayer, animated: Bool) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let moved = face.map { $0.address != new.face.address || $0.warns != new.face.warns } ?? false
            let wasDissolving = isDissolving
            // a second address inside the first one's dissolve shows at once
            if moved && wasDissolving || !new.dissolves { still.removeAnimation(forKey: kCATransition) }
            if animated, new.dissolves, !wasDissolving, face != nil, face != new.face {
                let dissolve = CATransition()
                dissolve.type = .fade
                dissolve.duration = 0.2
                // a frame drawn just before the dissolve begins keeps the old address
                dissolve.fillMode = .backwards
                if let start = new.start {
                    // at most half-way in when first drawn
                    dissolve.beginTime = still.convertTime(max(start, CACurrentMediaTime() - dissolve.duration / 2), from: nil)
                }
                dissolve.delegate = self
                still.add(dissolve, forKey: kCATransition)
            }
            face = new.face
            still.contents = new.picture
            still.contentsScale = new.scale
            still.frame = CGRect(
                x: 0, y: 0, width: CGFloat(new.picture.width) / new.scale, height: CGFloat(new.picture.height) / new.scale)
        }

        /// Core Animation lets go of a finished transition, and of the old picture in it, on time only for a delegate
        /// that has this method
        func animationDidStop(_ animation: CAAnimation, finished: Bool) {}
    }
}
