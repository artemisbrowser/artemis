// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit
import SwiftUI

/// observable, as a space is: the editor reloads its draft when the points it is bound to change
@Observable private final class MeshHeld { var appearance = SpaceAppearance() }

extension SelfTest {
    /// `meshspoken`: the gradient editor's colour points as VoiceOver meets them, each with its picker, its moves and Delete
    static func testMeshSpoken() async {
        let held = MeshHeld()
        held.appearance.meshPoints = [
            MeshPoint(x: 0.25, y: 0.5, color: RGBA(1, 0, 0)), MeshPoint(x: 0.75, y: 0.5, color: RGBA(0, 0, 1)),
        ]
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: MeshEditor(
                appearance: Binding { held.appearance } set: { held.appearance = $0 }, canvasHeight: 124
            ).environment(TooltipState()))
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        setAssistive(true)
        defer {
            setAssistive(false)
            window.close()
        }
        func value(_ label: String) -> String {
            labelled(label, in: window)?.value(forKey: "accessibilityValue") as? String ?? "none"
        }
        func act(_ name: String, on label: String) -> Bool {
            let actions = labelled(label, in: window)?.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction]
            return actions?.first { $0.name == name }.map { $0.handler?() ?? ($0.target?.perform($0.selector) != nil) } ?? false
        }
        await settle(.seconds(5)) { labelled("Colour 2 of 2", in: window) != nil }
        let first = value("Colour 1 of 2")
        record(
            "mesh spoken: each colour point is an element that says its place in the set, its colour and where it sits",
            labelled("Colour 2 of 2", in: window) != nil && first.hasSuffix("25 percent across, 50 percent down"), first)

        func isAcross() -> Bool { abs((held.appearance.meshPoints.first?.x ?? 0) - 0.35) < 0.001 }
        let moved = act("Move Right", on: "Colour 1 of 2")
        await settle(.seconds(2)) { isAcross() }
        record(
            "mesh spoken: Move Right takes a point a tenth of the canvas across",
            moved && isAcross(), "acted \(moved), x \(held.appearance.meshPoints.first?.x ?? -1)")

        let added = act("Add Colour", on: "Gradient colours")
        await settle(.seconds(2)) { held.appearance.meshPoints.count == 3 }
        record(
            "mesh spoken: Add Colour on the canvas drops a third point",
            added && held.appearance.meshPoints.count == 3 && labelled("Colour 3 of 3", in: window) != nil,
            "acted \(added), \(held.appearance.meshPoints.count) points")

        let kept = held.appearance.meshPoints.dropFirst().map(\.id)
        let deleted = act("Delete", on: "Colour 1 of 3")
        await settle(.seconds(2)) { held.appearance.meshPoints.count == 2 }
        record(
            "mesh spoken: Delete removes the point it was asked on, and no other",
            deleted && held.appearance.meshPoints.map(\.id) == kept, "acted \(deleted), \(held.appearance.meshPoints.count) points")
    }
}
#endif
