// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit
import ArtemisKit
import WebKit

/// where ⌘Z and ⇧⌘Z go, and what the Edit menu calls them: a browser window's sidebar acts
/// undo on its `TabManager.undo`, while typing, page editing and Settings use the window's own
/// stack. the menu reads this through `@State`, so every title change is a published one
@Observable
final class UndoRoute {
    static let shared = UndoRoute()

    private(set) var undoTitle = "Undo"
    private(set) var redoTitle = "Redo"
    private(set) var canUndo = false
    private(set) var canRedo = false

    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var responderWatches: [ObjectIdentifier: NSKeyValueObservation] = [:]

    private init() {
        // never `.NSUndoManagerCheckpoint`: reading `canRedo` posts it
        let names: [Notification.Name] = [
            .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSMenu.didBeginTrackingNotification,
        ]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    /// the stack ⌘Z, or ⇧⌘Z with `redo`, reaches in `window`; nil when the text or page being edited undoes natively
    static func stack(in window: NSWindow, redo: Bool = false) -> UndoManager? {
        // a popover's acts belong to the window it hangs off
        let manager = BrowserWindows.shared.manager(for: window.parent ?? window)
        let acts = manager?.kind == .scout ? nil : manager?.undo
        // the open theme editor's steps come before its focused name field
        if acts != nil, let steps = manager?.themeSteps, steps.canUndo || steps.canRedo { return steps }
        guard let responder = window.firstResponder as? NSView else { return acts }
        if responder is NSText { return nil }
        guard let page = sequence(first: responder, next: \.superview).first(where: { $0 is WKWebView }) else { return acts }
        // the Web Inspector's own view counts as editing
        guard let tab = (page as? ArtemisWebView)?.owningTab, !tab.isEditingText else { return nil }
        guard let canvas = EaselPages.canvas(over: tab), responder.isDescendant(of: canvas), let steps = Addons.easels?.steps(of: canvas)
        else { return acts }
        // on an easel, whichever side's next step was done or undone last
        func at(_ stack: UndoManager?) -> TimeInterval { (stack as? TimedSteps).flatMap { redo ? $0.redoAt : $0.undoAt } ?? -1 }
        return at(steps) >= at(acts) ? steps : acts
    }

    /// ⌘Z or ⇧⌘Z in the key window. the native path goes down the responder chain, so WebKit
    /// runs its own undo and a page's editor hears it
    func perform(redo: Bool) {
        guard let window = NSApp.keyWindow else { return }
        if let stack = Self.stack(in: window, redo: redo), redo ? stack.canRedo : stack.canUndo {
            redo ? stack.redo() : stack.undo()
        } else {
            NSApp.sendAction(Selector((redo ? "redo:" : "undo:")), to: nil, from: nil)
        }
        refresh()
    }

    /// the menu follows a browser window's focus as well as its stacks
    func watch(_ window: NSWindow) {
        responderWatches[ObjectIdentifier(window)] = window.observe(\.firstResponder) { _, _ in
            MainActor.assumeIsolated { UndoRoute.shared.refresh() }
        }
    }

    func unwatch(_ window: NSWindow) {
        responderWatches[ObjectIdentifier(window)] = nil
    }

    /// recompute the titles once this turn of the run loop is done
    func refresh() {
        guard !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.async { [weak self] in self?.update() }
    }

    /// a missed refresh can only leave an item enabled with nothing behind it, never
    /// disable a ⌘Z a field still had
    private func update() {
        refreshQueued = false
        let window = NSApp.keyWindow
        let back = window.flatMap { Self.stack(in: $0) }, forward = window.flatMap { Self.stack(in: $0, redo: true) }
        let native = window?.undoManager
        let undoable = back?.canUndo == true ? back : native
        let redoable = forward?.canRedo == true ? forward : native
        let titles = (undoable?.undoMenuItemTitle ?? "Undo", redoable?.redoMenuItemTitle ?? "Redo")
        let enabled = (
            back?.canUndo == true || native?.canUndo == true, forward?.canRedo == true || native?.canRedo == true
        )
        if undoTitle != titles.0 { undoTitle = titles.0 }
        if redoTitle != titles.1 { redoTitle = titles.1 }
        if canUndo != enabled.0 { canUndo = enabled.0 }
        if canRedo != enabled.1 { canRedo = enabled.1 }
    }
}

/// a browser window's acts, keeping when each step to undo, and each to redo, was done or last undone.
/// a serial in each group's user info names it, so steps removed by target take no time with them
final class BrowserUndo: UndoManager, TimedSteps {
    private static let serial = UserInfoKey("serial")
    private var serials = 0
    private var moved: [Int: TimeInterval] = [:]
    private var disabled = 0
    /// the act this stack opened, and the event it opened in
    private var opener: (serial: Int, event: NSEvent?)?

    override init() {
        super.init()
        // a by-event group ends only at the next event; this stack ends each act with its turn as well
        groupsByEvent = false
        NotificationCenter.default.addObserver(self, selector: #selector(opened), name: .NSUndoManagerDidOpenUndoGroup, object: self)
    }

    /// a new act: a group opened outside an undo or redo
    @objc private func opened() {
        guard groupingLevel == 1, !isUndoing, !isRedoing else { return }
        serials += 1
        setActionUserInfoValue(serials, forKey: Self.serial)
        moved[serials] = ProcessInfo.processInfo.systemUptime
    }

    /// each act is its own top-level group, which ends with its event or its main-queue turn
    override func __registerUndoWithTarget(_ target: Any, handler: @escaping @MainActor (Any) -> Void) {
        if let opener, opener.event !== NSApp.currentEvent { end(opener.serial) }
        if groupingLevel == 0, isUndoRegistrationEnabled {
            beginUndoGrouping()
            let serial = serials
            opener = (serial, NSApp.currentEvent)
            DispatchQueue.main.async { [weak self] in self?.end(serial) }
        }
        super.__registerUndoWithTarget(target, handler: handler)
    }

    /// an explicit group opened under a new event starts a new act, as a registration does
    override func beginUndoGrouping() {
        if let opener, opener.event !== NSApp.currentEvent { end(opener.serial) }
        super.beginUndoGrouping()
    }

    private func end(_ act: Int) {
        if groupingLevel == 1, !isUndoing, !isRedoing, serials == act { endUndoGrouping() }
    }

    /// outside a group there is no act to name: registering was off, or the act has ended
    override func setActionName(_ actionName: String) {
        if groupingLevel > 0 { super.setActionName(actionName) }
    }

    /// ⌘Z, ⇧⌘Z and an act applied off any event end the act still open, as by-event grouping would
    func endOpen() {
        if groupingLevel == 1 { endUndoGrouping() }
    }

    /// the step ⌘Z or ⇧⌘Z is taking right now, with when it last moved
    private(set) var takingStep: (serial: Int, at: TimeInterval?, redo: Bool)?

    override func undo() {
        endOpen()
        let top = undoActionUserInfoValue(forKey: Self.serial) as? Int
        takingStep = top.map { ($0, moved[$0], false) }
        defer { takingStep = nil }
        super.undo()
        if let top { moved[top] = ProcessInfo.processInfo.systemUptime }
    }

    override func redo() {
        endOpen()
        let top = redoActionUserInfoValue(forKey: Self.serial) as? Int
        takingStep = top.map { ($0, moved[$0], true) }
        defer { takingStep = nil }
        super.redo()
        if let top { moved[top] = ProcessInfo.processInfo.systemUptime }
    }

    /// returns `step` to the side it was taken from, as it stood, while it is still next on the other
    func putBack(_ step: (serial: Int, at: TimeInterval?, redo: Bool)) {
        endOpen()
        let next = step.redo ? undoActionUserInfoValue(forKey: Self.serial) : redoActionUserInfoValue(forKey: Self.serial)
        guard next as? Int == step.serial else { return }
        step.redo ? super.undo() : super.redo()
        moved[step.serial] = step.at
    }

    override func disableUndoRegistration() {
        super.disableUndoRegistration()
        disabled += 1
    }

    override func enableUndoRegistration() {
        super.enableUndoRegistration()
        disabled -= 1
    }

    /// a disable outlives the clear, which on its own re-enables and lets the matching enable raise
    override func removeAllActions() {
        super.removeAllActions()
        moved = [:]
        for _ in 0..<disabled { super.disableUndoRegistration() }
    }

    /// the act ⌘Z would take back
    var undoSerial: Int? { undoActionUserInfoValue(forKey: Self.serial) as? Int }

    var undoAt: TimeInterval? { undoSerial.flatMap { moved[$0] } }
    var redoAt: TimeInterval? { (redoActionUserInfoValue(forKey: Self.serial) as? Int).flatMap { moved[$0] } }
}
