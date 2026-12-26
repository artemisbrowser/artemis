// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// a settings page's own search: AppKit's search field on the glass capsule the buttons beside it use
struct SettingsSearchField: View {
    let prompt: String
    @Binding var text: String
    /// matches, shown before the clear button while there's a query
    var count: Int?
    @State private var countWidth = 0.0
    @State private var focused = false
    /// the capsule's reach past the field at each end
    static let inset = 8.0

    var body: some View {
        Field(prompt: prompt, text: $text, trailing: count == nil ? 0 : countWidth, focused: $focused)
            .frame(height: GlassControl.height)
            .overlay(alignment: .trailing) {
                if let count {
                    let label = count == 1 ? "1 match" : "\(count) matches"
                    Text(label)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .onGeometryChange(for: CGFloat.self, of: \.size.width) { countWidth = $0 }
                        .padding(.trailing, Field.clearWidth)
                        .opacity(text.isEmpty ? 0 : 1)
                        .allowsHitTesting(false)
                        .accessibilityElement()
                        .accessibilityLabel(label)
                        .accessibilityHidden(text.isEmpty)
                }
            }
            .padding(.horizontal, Self.inset)
            .glassEffect(.regular, in: .capsule)
            // the system's focus ring: its colour, 3.5 pt, outside the edge; it arrives faint from 14 pt further out
            .overlay {
                let ring = focused ? 3.5 : 17.5
                Capsule().strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: ring).padding(-ring)
                    .animation(focused ? .easeOut(duration: 0.14) : nil, value: focused)
                    .opacity(focused ? 1 : 0)
                    .animation(focused ? .linear(duration: 0.16) : nil, value: focused)
                    .allowsHitTesting(false)
            }
    }

    private struct Field: NSViewRepresentable {
        /// room the clear button takes at the field's trailing edge
        static let clearWidth = 24.0

        let prompt: String
        @Binding var text: String
        /// width kept free of text before the clear button
        let trailing: CGFloat
        let focused: Binding<Bool>

        final class View: NSSearchField {
            var onFocus: ((Bool) -> Void)?
            private var watching: NSKeyValueObservation?

            override class var cellClass: AnyClass? {
                get { Cell.self }
                set {}
            }

            /// focus comes from a click or Tab, never from the window choosing its first key view
            override func becomeFirstResponder() -> Bool {
                guard let event = NSApp.currentEvent, event.type == .leftMouseDown || (event.type == .keyDown && event.keyCode == 48)
                else { return false }
                return super.becomeFirstResponder()
            }

            /// focused while the window's first responder is this field's editor; told after the change, outside any view update
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                watching = window?.observe(\.firstResponder) { [weak self] window, _ in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self?.onFocus?((window.firstResponder as? NSText)?.delegate === self) }
                    }
                }
            }
        }

        /// without a bezel the editor is given the whole field: it keeps to the text, clear of both buttons
        final class Cell: NSSearchFieldCell {
            var trailing = 0.0

            override func searchTextRect(forBounds rect: NSRect) -> NSRect {
                var text = super.searchTextRect(forBounds: rect)
                text.size.width -= trailing
                return text
            }

            override func select(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
                super.select(withFrame: searchTextRect(forBounds: rect), in: view, editor: editor, delegate: delegate, start: start, length: length)
            }

            override func edit(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
                super.edit(withFrame: searchTextRect(forBounds: rect), in: view, editor: editor, delegate: delegate, event: event)
            }
        }

        func makeNSView(context: Context) -> NSSearchField {
            let field = View()
            field.placeholderString = prompt
            field.controlSize = .large
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.onFocus = { focused.wrappedValue = $0 }
            field.sendsSearchStringImmediately = true
            field.target = context.coordinator
            field.action = #selector(Coordinator.changed)
            field.delegate = context.coordinator
            return field
        }

        func updateNSView(_ field: NSSearchField, context: Context) {
            context.coordinator.text = $text
            (field.cell as? Cell)?.trailing = trailing
            if field.stringValue != text { field.stringValue = text }
        }

        func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

        final class Coordinator: NSObject, NSSearchFieldDelegate {
            var text: Binding<String>
            init(text: Binding<String>) { self.text = text }
            @objc func changed(_ field: NSSearchField) { text.wrappedValue = field.stringValue }

            /// the action comes later than the letter: a redraw in between would write the old text back over it
            func controlTextDidChange(_ note: Notification) { (note.object as? NSSearchField).map(changed) }
        }
    }
}
