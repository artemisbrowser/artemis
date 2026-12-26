// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    static func testChromeTintTracksBackdrop(manager: TabManager) {
        let dark = SpaceAppearance(fill: .solid, colors: [RGBA(0.05, 0.05, 0.10)])
        let light = SpaceAppearance(fill: .solid, colors: [RGBA(0.94, 0.94, 0.96)])
        record(
            "ink: a dark backdrop inks white, a light one inks near-black",
            RGBA(dark.chromeInk).brightness > 0.9 && RGBA(light.chromeInk).brightness < 0.2,
            "dark \(RGBA(dark.chromeInk).brightness) light \(RGBA(light.chromeInk).brightness)")

        // a space parked at the crossover must still be decisive: a half-mixed grey on a
        // mid-luminance backdrop is ~1.2:1. Arc's pastel themes import into this band
        let atCrossover = SpaceAppearance(fill: .solid, colors: [RGBA(0.60, 0.60, 0.60)]).chromeInk
        record(
            "ink: a backdrop at the crossover luminance still inks decisively",
            RGBA(atCrossover) == RGBA(SpaceAppearance.darkInk)
                || RGBA(atCrossover) == RGBA(Color.white),
            "brightness \(RGBA(atCrossover).brightness)")

        // Arc's magenta-and-green theme: luma ~0.46 read as dark, but black has the higher contrast
        let arcPair = SpaceAppearance(
            fill: .gradient, colors: [RGBA(0.97, -0.20, 0.86), RGBA(-0.15, 0.90, -0.28)])
        record(
            "ink: a mid-tone vivid backdrop picks black, the higher-contrast ink",
            RGBA(arcPair.chromeInk) == RGBA(SpaceAppearance.darkInk),
            "luminance \(arcPair.backdropLuminance)")

        // the ramp lives in the blend between two spaces, not in one space's
        // resting value: two dark neighbours must not dim at all mid-slide
        let midSame = SpaceAppearance.blend(dark.chromeInk, dark.chromeInk, 0.5)
        record(
            "ink: two same-polarity spaces never wash out mid-transition",
            RGBA(midSame).brightness > 0.9,
            "brightness \(RGBA(midSame).brightness)")

        // and a dark↔light switch does pass through the middle rather than
        // flipping — that transient crossing is the whole point of the blend
        let midCross = SpaceAppearance.blend(dark.chromeInk, light.chromeInk, 0.5)
        let crossB = RGBA(midCross).brightness
        record(
            "ink: a dark↔light switch crossfades instead of flipping",
            crossB < RGBA(dark.chromeInk).brightness - 0.05
                && crossB > RGBA(light.chromeInk).brightness + 0.05,
            "brightness \(crossB)")

        // a solid fill paints one colour, whatever mesh a gradient left behind
        let red = RGBA(0.9, 0.1, 0.1)
        let solid = SpaceAppearance(
            fill: .solid, colors: [red, RGBA(0.1, 0.1, 0.9)],
            meshPoints: [MeshPoint(x: 0.5, y: 0.5, color: RGBA(0.5, 0.1, 0.9))])
        let solidAccent = RGBA(solid.accent)
        record(
            "ink: a solid space's accent and card base come from its one colour",
            solid.paletteColors == [red] && solidAccent.r > solidAccent.b,
            "accent \(solidAccent)")

        guard manager.spaces.count >= 2 else {
            note("ink: one space only; the position blend check needs two")
            return
        }
        let original = manager.backdropPosition
        defer { manager.backdropPosition = original }
        let a = manager.spaces[0].appearance
        let b = manager.spaces[1].appearance
        manager.backdropPosition = 0
        let atA = manager.blendedAccent
        manager.backdropPosition = 1
        let atB = manager.blendedAccent
        manager.backdropPosition = 0.5
        let between = manager.blendedAccent
        let expected = SpaceAppearance.blend(a.accent, b.accent, 0.5)
        // a tolerance, not equality: `accent` is built in HSB and every colour
        // here reaches sRGB by a different number of NSColor conversions, so the
        // components agree to about a part in 10^-8, not bit for bit
        func same(_ x: Color, _ y: Color) -> Bool {
            let p = RGBA(x), q = RGBA(y)
            return abs(p.r - q.r) < 0.002 && abs(p.g - q.g) < 0.002
                && abs(p.b - q.b) < 0.002
        }
        record(
            "ink: the accent reads backdropPosition, not the springy page position",
            same(atA, a.accent) && same(atB, b.accent) && same(between, expected),
            "ends \(same(atA, a.accent))/\(same(atB, b.accent)) mid \(same(between, expected))")

        /// whether `change` told a view that had read the ink
        func tells(_ change: () -> Void) -> Bool {
            let told = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking { _ = manager.blendedInk } onChange: { told.withLock { $0 = true } }
            change()
            return told.withLock { $0 }
        }
        let (first, second) = (manager.spaces[0], manager.spaces[1])
        defer { (first.appearance, second.appearance) = (a, b) }
        manager.backdropPosition = 0
        (first.appearance, second.appearance) = (dark, dark)
        let kept = (1...4).filter { step in tells { manager.backdropPosition = Double(step) / 4 } }
        manager.backdropPosition = 0
        let edited = tells {
            manager.backdropPosition = 1
            second.appearance = light
        }
        let shown = manager.blendedInk
        let turned = (0...3).reversed().filter { step in tells { manager.backdropPosition = Double(step) / 4 } }
        record(
            "ink: the steps between two dark spaces tell no view, those between a light and a dark one each do",
            kept.isEmpty && turned == [3, 2, 1, 0], "told at quarters \(kept) between dark, \(turned) from light to dark")
        record(
            "ink: a view last told at one space hears when the space it is over now turns light",
            edited && shown == light.chromeInk, "told \(edited), right ink \(shown == light.chromeInk)")
    }
}
#endif
