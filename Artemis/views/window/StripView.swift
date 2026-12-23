// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import AppKit

/// Top layout's tab strip: the current space's Today rows as layer-backed cells placed by frame.
/// Only cells on screen exist; the rest wait in `pool`.
final class StripView: NSView {
    private let manager: TabManager
    private var rows: [SidebarRow] = []
    /// open folders drilled past, drawn as their icon alone
    private var iconOnly: Set<String> = []
    /// the faint backgrounds behind open folders, one per run
    private var folderFills: [CALayer] = []
    private(set) var placement = StripLayout(items: [], viewport: 0)
    private(set) var offset: CGFloat = 0
    private var cells: [String: StripCell] = [:]
    private var pool: [StripCell] = []
    private let selection = NSGlassEffectView()
    /// the placement from before a close under the pointer, held until the pointer leaves
    private var frozen: StripLayout?
    private var thaw: DispatchWorkItem?
    private var resign: NSObjectProtocol?
    private static let thawDelay: TimeInterval = 0.4

    var ink: NSColor = .labelColor {
        didSet {
            cells.values.forEach { $0.ink = ink }
            fillFolders()
        }
    }

    var cellCount: Int { cells.count }
    /// row 1's drop targets for a tab dragged out to the left
    var drop: BarDrop?

    /// a today row lifted past `dragSlop`: it follows the pointer, and the strip makes room for it
    private struct Drag {
        let row: SidebarRow
        var id: String { row.id }
        /// only a lone tab splits with another or leaves for row 1
        var tab: BrowserTab? { if case .tab(let tab) = row.kind { tab } else { nil } }
        /// the pointer's x within the cell at the lift
        let grab: CGFloat
        var x: CGFloat
        var over: BarDrop.Target?
        var merge: String?
        var dwelling: String?
        var moved = false
        /// past the first quarter of its slot: at an open folder's end, that is after the folder, not in it
        var pastEnd = false
    }

    private var renaming: (commit: (String) -> Void, field: NSTextField, cell: StripCell)?
    private var press: (id: String, x: CGFloat)?
    private var drag: Drag?
    private var dwell: DispatchWorkItem?
    private var edgeTimer: Timer?
    private static let edgeZone: CGFloat = 40
    private static let dragSlop: CGFloat = 4
    /// how far in from an end with more tabs past it the cells fade out
    private static let fade: CGFloat = 24
    private static let mergeDwell: TimeInterval = 0.36

    init(manager: TabManager) {
        self.manager = manager
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        selection.cornerRadius = Radius.field
        selection.isHidden = true
        addSubview(selection)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        observe()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        edgeTimer?.invalidate()
        dwell?.cancel()
        thaw?.cancel()
        resign.map(NotificationCenter.default.removeObserver)
    }

    override var isFlipped: Bool { true }

    /// every click is the strip's, resolved by `placement` rather than by subview
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if let field = renaming?.field, let hit, hit === field || hit.isDescendant(of: field) { return hit }
        return hit == nil ? nil : self
    }

    private func observe() {
        let next = withObservationTracking {
            _ = manager.selectedTab?.id
            let space = manager.currentSpace
            let rows = SpaceLock.shared.isLocked(space) ? [] : space.rows(in: .today)
            for case .folder(let folder) in rows.map(\.kind) { _ = folder.name }
            return rows
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observe() }
        }
        apply(next)
    }

    private func apply(_ next: [SidebarRow]) {
        guard drag == nil else { return }
        if next.count > rows.count { frozen = nil }
        let selected = manager.selectedTab?.id
        (rows, iconOnly) = Self.drilled(next)
        relayout(animated: window != nil)
        if let index = rows.firstIndex(where: { $0.tabs.contains { $0.id == selected } }) {
            scroll(to: placement.offset(revealing: index, from: offset))
        }
    }

    override func layout() {
        super.layout()
        relayout(animated: false)
    }

    private func relayout(animated: Bool) {
        let items: [StripLayout.Item] = rows.map { row in
            switch row.kind {
            case .tab: .tab
            case .group: .split
            case .folder(let folder): .fixed(StripCell.chipWidth(iconOnly.contains(row.id) ? nil : folder.name))
            }
        }
        placement = StripLayout(items: items, viewport: bounds.width, frozen: frozen)
        offset = placement.clamped(offset)
        tile(animated: animated)
    }

    private func scroll(to target: CGFloat) {
        let clamped = placement.clamped(target)
        guard clamped != offset else { return }
        offset = clamped
        tile(animated: false)
    }

    /// places the cells on screen and returns the rest to the pool
    private func tile(animated: Bool) {
        let visible = placement.visible(at: offset)
        var wanted = Set(visible.map { rows[$0].id })
        if let drag { wanted.insert(drag.id) }
        for (id, cell) in cells where !wanted.contains(id) {
            cell.removeFromSuperview()
            cell.layer?.zPosition = 0
            cell.alphaValue = 1
            cells[id] = nil
            pool.append(cell)
        }
        let selected = manager.selectedTab?.id
        var glass: CGRect?
        for index in visible {
            let row = rows[index], frame = placement.frames[index]
            let rect = CGRect(x: frame.x - offset, y: 0, width: frame.width, height: bounds.height)
            let cell: StripCell
            if let live = cells[row.id] {
                cell = live
                if animated, cell.frame.minX != rect.minX {
                    let gap = cell.frame.minX - rect.minX
                    cell.frame = rect
                    cell.layer?.addSlide(
                        "position.x", gap: gap, curve: CASpringAnimation(Motion.hoverSpring), key: "slide")
                } else {
                    cell.frame = rect
                }
            } else {
                cell = pool.popLast() ?? StripCell()
                cell.frame = rect
                cell.ink = ink
                addSubview(cell)
                cells[row.id] = cell
            }
            cell.show(row, iconOnly: iconOnly.contains(row.id))
            cell.layer?.mask = row.id == drag?.id ? nil : edgeMask(for: rect)
            let isSelected = row.tabs.contains { $0.id == selected }
            cell.isSelected = isSelected
            if isSelected { glass = rect }
        }
        selection.isHidden = glass == nil
        if let glass { selection.frame = glass.insetBy(dx: 0, dy: StripCell.highlightInset) }
        fillFolders()
        refreshHover()
    }

    /// fades the part of a cell inside `fade` of an end the strip scrolls past; nil for a cell clear of both
    private func edgeMask(for rect: CGRect) -> CALayer? {
        let leading = offset > 0 && rect.minX < Self.fade
        let trailing = offset < placement.clamped(.infinity) && rect.maxX > bounds.width - Self.fade
        guard leading || trailing else { return nil }
        func stop(_ x: CGFloat) -> NSNumber { NSNumber(value: min(max((x - rect.minX) / rect.width, 0), 1)) }
        let mask = CAGradientLayer()
        mask.frame = CGRect(origin: .zero, size: rect.size)
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        mask.colors = [CGColor.clear, CGColor.black, CGColor.black, CGColor.clear]
        mask.locations = [
            leading ? stop(0) : 0, leading ? stop(Self.fade) : 0,
            trailing ? stop(bounds.width - Self.fade) : 1, trailing ? stop(bounds.width) : 1,
        ]
        return mask
    }

    /// AppKit sends no enter or exit for a cell that moves under a still pointer
    private func refreshHover() {
        guard let window, drag == nil else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        for cell in cells.values { cell.isHovered = bounds.contains(point) && cell.frame.contains(point) }
    }

    /// an open folder's run: its chip through its last visible row
    private var folderRuns: [ClosedRange<Int>] {
        var runs: [ClosedRange<Int>] = []
        let lifted = drag.flatMap { drag in rows.firstIndex { $0.id == drag.id } }
        func depth(_ i: Int) -> Int { i == lifted ? landing(at: i, pastEnd: drag?.pastEnd == true).depth : rows[i].depth }
        var i = 0
        while i < rows.count {
            var end = i
            while end + 1 < rows.count, depth(end + 1) > 0 { end += 1 }
            if case .folder(let folder) = rows[i].kind, rows[i].depth == 0, folder.isExpanded { runs.append(i...end) }
            i = end + 1
        }
        return runs
    }

    private func fillFolders() {
        let runs = folderRuns
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while folderFills.count < runs.count {
            let fill = CALayer()
            fill.cornerRadius = Radius.field + 2
            layer?.insertSublayer(fill, at: 0)
            folderFills.append(fill)
        }
        for (index, fill) in folderFills.enumerated() {
            fill.isHidden = index >= runs.count
            guard index < runs.count else { continue }
            let first = placement.frames[runs[index].lowerBound], last = placement.frames[runs[index].upperBound]
            fill.frame = CGRect(x: first.x - offset - 2, y: 2, width: last.x + last.width - first.x + 4, height: bounds.height - 4)
            fill.backgroundColor = ink.withAlphaComponent(0.06).cgColor
        }
        CATransaction.commit()
    }

    /// an open folder holding an open folder shows as its icon beside that folder, whose rows replace its own
    static func drilled(_ rows: [SidebarRow]) -> (rows: [SidebarRow], iconOnly: Set<String>) {
        var out: [SidebarRow] = [], iconOnly: Set<String> = []
        func end(of i: Int) -> Int {
            var j = i + 1
            while j < rows.count, rows[j].depth > rows[i].depth { j += 1 }
            return j
        }
        func isOpenFolder(_ row: SidebarRow) -> Bool {
            if case .folder(let folder) = row.kind { folder.isExpanded } else { false }
        }
        func emit(_ range: Range<Int>) {
            var i = range.lowerBound
            while i < range.upperBound {
                let row = rows[i], stop = end(of: i)
                out.append(row)
                if isOpenFolder(row),
                    let inner = (i + 1..<stop).first(where: { rows[$0].depth == row.depth + 1 && isOpenFolder(rows[$0]) })
                {
                    iconOnly.insert(row.id)
                    emit(inner..<end(of: inner))
                } else {
                    emit(i + 1..<stop)
                }
                i = stop
            }
        }
        emit(0..<rows.count)
        return (out, iconOnly)
    }

    /// opening a folder closes its open siblings, so it is the one drilled into; closing one closes all inside it
    func toggle(_ folder: TabFolder, in container: SidebarContainer) {
        let space = manager.currentSpace
        func closeAll(_ folder: TabFolder) {
            manager.setExpanded(folder, false)
            for case .folder(let id) in folder.children { space.folder(id).map(closeAll) }
        }
        if folder.isExpanded { return closeAll(folder) }
        for case .folder(let id) in space.entries(in: container) where id != folder.id {
            space.folder(id).map(closeAll)
        }
        manager.setExpanded(folder, true)
    }

    override func scrollWheel(with event: NSEvent) {
        guard placement.overflows else { return super.scrollWheel(with: event) }
        let delta = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        scroll(to: offset - delta * (event.hasPreciseScrollingDeltas ? 1 : 10))
    }

    override func mouseDown(with event: NSEvent) {
        endRename(commit: true)
        let point = convert(event.locationInWindow, from: nil)
        guard let index = placement.index(at: point.x, offset: offset), let cell = cells[rows[index].id] else { return }
        let row = rows[index]
        let local = convert(point, to: cell)
        if cell.closeHit(local), let tab = row.tabs.first {
            close(tab)
        } else {
            // a folder toggles on release, once the press is known not to be a drag
            press = (row.id, point.x)
            if case .group(_, let tabs) = row.kind {
                manager.selectedTabID = tabs[min(cell.pane(at: local.x), tabs.count - 1)].id
            } else if let tab = row.tabs.first {
                manager.selectedTabID = tab.id
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if drag == nil {
            guard let press, abs(point.x - press.x) > Self.dragSlop,
                let row = rows.first(where: { $0.id == press.id })
            else { return }
            // an open folder travels closed, as its chip alone
            if case .folder(let folder) = row.kind, folder.isExpanded {
                toggle(folder, in: row.container)
                apply(manager.currentSpace.rows(in: .today))
            }
            guard let cell = cells[row.id] else { return }
            drag = Drag(row: row, grab: min(press.x - cell.frame.minX, cell.frame.width - 1), x: point.x)
            cell.layer?.zPosition = 1
        }
        drag?.x = point.x
        var over: BarDrop.Target?
        if point.x < 0, drag?.tab != nil {
            let pinned = manager.currentSpace.rows(in: .pinned).filter { $0.depth == 0 }.map(\.id)
            over = drop?.target(atWindowX: event.locationInWindow.x, pinnedOrder: pinned)
        }
        drag?.over = over
        if drop?.target != over { drop?.target = over }
        if drag?.over == nil { follow() } else { settleDwell(nil) }
        place()
        if edgePush != 0, edgeTimer == nil {
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.edgeStep() }
            }
            RunLoop.main.add(timer, forMode: .common)
            edgeTimer = timer
        }
    }

    /// how far the lifted tab sits into an end's `edgeZone` of an overflowing run: negative at the leading end
    private var edgePush: CGFloat {
        guard let drag, drag.over == nil, placement.overflows else { return 0 }
        let zone = Self.edgeZone
        return drag.x < zone ? max(drag.x, 0) - zone : min(max(drag.x - (bounds.width - zone), 0), zone)
    }

    private func edgeStep() {
        let push = edgePush
        guard push != 0 else {
            edgeTimer?.invalidate()
            edgeTimer = nil
            return
        }
        scroll(to: offset + push * 0.3)
        follow()
        place()
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = press
        press = nil
        guard let drag else {
            if let row = rows.first(where: { $0.id == pressed?.id }), case .folder(let folder) = row.kind {
                toggle(folder, in: row.container)
            }
            return
        }
        self.drag = nil
        edgeTimer?.invalidate()
        edgeTimer = nil
        dwell?.cancel()
        drop?.target = nil
        cells[drag.id]?.layer?.zPosition = 0
        commit(drag)
        apply(manager.currentSpace.rows(in: .today))
    }

    /// steps the lifted row past each neighbour its centre crosses three quarters of, and dwells on
    /// one whose middle half it rests in
    private func follow() {
        guard let drag, var at = rows.firstIndex(where: { $0.id == drag.id }) else { return }
        let centre = drag.x - drag.grab + placement.frames[at].width / 2 + offset
        func edge(_ i: Int, _ fraction: CGFloat) -> CGFloat { placement.frames[i].x + placement.frames[i].width * fraction }
        while at + 1 < rows.count, centre > edge(at + 1, 0.75) {
            rows.swapAt(at, at + 1)
            self.drag?.moved = true
            at += 1
            relayout(animated: true)
        }
        while at > 0, centre < edge(at - 1, 0.25) {
            rows.swapAt(at, at - 1)
            self.drag?.moved = true
            at -= 1
            relayout(animated: true)
        }
        let pastEnd = centre > edge(at, 0.25)
        if pastEnd != drag.pastEnd {
            self.drag?.pastEnd = pastEnd
            fillFolders()
        }
        let under = drag.tab == nil ? nil : rows.indices.first { i in
            i != at && !rows[i].tabs.isEmpty && (edge(i, 0.25)...edge(i, 0.75)).contains(centre)
        }
        settleDwell(under.map { rows[$0].id })
    }

    private func settleDwell(_ id: String?) {
        guard id != drag?.dwelling else { return }
        dwell?.cancel()
        drag?.dwelling = id
        if drag?.merge != nil { drag?.merge = nil; markMerge(nil) }
        guard let id else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.drag?.dwelling == id else { return }
            self.drag?.merge = id
            self.markMerge(id)
        }
        dwell = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.mergeDwell, execute: work)
    }

    private func markMerge(_ id: String?) {
        for (key, cell) in cells { cell.isMergeTarget = key == id }
    }

    /// the lifted cell sits under the pointer; out over row 1 it fades
    private func place() {
        guard let drag, let cell = cells[drag.id] else { return }
        cell.layer?.removeAnimation(forKey: "slide")
        cell.layer?.mask = nil
        cell.frame.origin.x = min(max(drag.x - drag.grab, 0), bounds.width - cell.frame.width)
        cell.alphaValue = drag.over == nil ? 1 : 0.35
    }

    private func commit(_ drag: Drag) {
        cells[drag.id]?.alphaValue = 1
        markMerge(nil)
        switch (drag.over, drag.tab) {
        case (.favourites, let tab?): if !tab.isEssential { manager.toggleEssential(tab) }
        case (.pinned(let index), let tab?):
            // a pinned split is one row and an entry per pane
            let before = manager.currentSpace.rows(in: .pinned).filter { $0.depth == 0 }.prefix(index)
            manager.moveTab(tab, to: .section(.pinned), at: before.reduce(0) { $0 + max($1.tabs.count, 1) })
        default:
            if let tab = drag.tab, let merge = drag.merge, let target = rows.first(where: { $0.id == merge }) {
                if case .group(let group, _) = target.kind {
                    manager.addToSplit(group, tab: tab)
                } else if let other = target.tabs.first {
                    let leading = (rows.firstIndex { $0.id == drag.id } ?? 0) < (rows.firstIndex { $0.id == merge } ?? 0)
                    _ = manager.createSplit(leading ? [tab, other] : [other, tab], anchor: other)
                }
            } else if let (container, index) = slot(of: drag), drag.moved || container != drag.row.container {
                switch drag.row.kind {
                case .tab(let tab): manager.moveTab(tab, to: container, at: index)
                case .group(let group, _): manager.moveGroup(group, to: container, at: index)
                case .folder(let folder): manager.moveFolder(folder, to: container, at: index)
                }
            }
        }
    }

    /// the row a lifted row at `at` lands beside, and how deep: after the row before it at a folder's
    /// end while short of a quarter into its slot, else before the row after it
    private func landing(at: Int, pastEnd: Bool) -> (after: Int?, before: Int?, depth: Int) {
        let before = at + 1 < rows.count ? at + 1 : nil
        guard at > 0 else { return (nil, before, before.map { rows[$0].depth } ?? 0) }
        let outer = before.map { rows[$0].depth } ?? 0
        if rows[at - 1].depth > outer, !pastEnd { return (at - 1, nil, rows[at - 1].depth) }
        if before != nil { return (nil, before, outer) }
        // past the last folder's end: after that folder, at the top
        return (rows[..<at].lastIndex { $0.depth == 0 } ?? at - 1, nil, 0)
    }

    private func slot(of drag: Drag) -> (SidebarContainer, Int)? {
        let lifted = drag.row
        guard let at = rows.firstIndex(where: { $0.id == lifted.id }) else { return nil }
        let space = manager.currentSpace
        var own = lifted.tabs.map { SidebarEntry.tab($0.id) }
        if case .folder(let folder) = lifted.kind { own = [.folder(folder.id)] }
        func index(of row: SidebarRow) -> Int? {
            space.entries(in: row.container).filter { !own.contains($0) }.firstIndex { entry in
                switch row.kind {
                case .tab(let other): entry == .tab(other.id)
                case .group(_, let members): members.contains { entry == .tab($0.id) }
                case .folder(let folder): entry == .folder(folder.id)
                }
            }
        }
        let place = landing(at: at, pastEnd: drag.pastEnd)
        if let before = place.before, let i = index(of: rows[before]) { return (rows[before].container, i) }
        if let after = place.after, let i = index(of: rows[after]) { return (rows[after].container, i + max(rows[after].tabs.count, 1)) }
        return nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = placement.index(at: point.x, offset: offset) else { return nil }
        return switch rows[index].kind {
        case .tab(let tab):
            NSMenu(entries: TabMenu(tab: tab, tabManager: manager) { [weak self] in self?.beginRename(tab) }.entries)
        case .group(let group, _): NSMenu(entries: Sidebar.splitRowMenuEntries(group, in: manager))
        case .folder(let folder):
            NSMenu(
                entries: FolderRow.menuEntries(for: folder, in: manager.currentSpace, tabManager: manager) { [weak self] in
                    self?.beginRename(folder)
                })
        }
    }

    func beginRename(_ folder: TabFolder) {
        rename(row: "folder-\(folder.id)", from: folder.name) { [manager] in manager.rename(folder, to: $0) }
    }

    func beginRename(_ tab: BrowserTab) {
        rename(row: "tab-\(tab.id)", from: tab.displayTitle) { [manager] in
            if $0 != tab.displayTitle { manager.rename(tab, to: $0) }
        }
    }

    /// a field over the chip's name: return or a click away commits, escape discards
    private func rename(row id: String, from name: String, commit: @escaping (String) -> Void) {
        endRename(commit: false)
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        scroll(to: placement.offset(revealing: index, from: offset))
        guard let cell = cells[id] else { return }
        let field = NSTextField(string: name)
        field.font = StripCell.font
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = ink
        field.cell?.isScrollable = true
        field.delegate = self
        var frame = convert(cell.titleFrame, from: cell).insetBy(dx: -2, dy: -1)
        frame.size.width = max(frame.width, 120)
        field.frame = frame
        addSubview(field)
        cell.hidesTitle = true
        renaming = (commit, field, cell)
        window?.makeFirstResponder(field)
    }

    private func endRename(commit: Bool) {
        guard let (save, field, cell) = renaming else { return }
        renaming = nil
        if commit { save(field.stringValue) }
        field.removeFromSuperview()
        cell.hidesTitle = false
        if window?.firstResponder === field.currentEditor() { window?.makeFirstResponder(nil) }
    }

    override func otherMouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard event.buttonNumber == 2, let index = placement.index(at: point.x, offset: offset),
            let tab = rows[index].tabs.first, case .tab = rows[index].kind
        else { return }
        close(tab)
    }

    /// widths and the scroll stay put until the pointer leaves
    func close(_ tab: BrowserTab) {
        thaw?.cancel()
        frozen = placement
        manager.requestClose(tab)
    }

    override func mouseEntered(with event: NSEvent) { thaw?.cancel() }

    private func thawNow() {
        guard frozen != nil else { return }
        frozen = nil
        relayout(animated: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        resign.map(NotificationCenter.default.removeObserver)
        resign = window.map {
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: $0, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.thawNow() }
            }
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard frozen != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.thawNow() }
        thaw = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.thawDelay, execute: work)
    }
}

extension StripView: NSTextFieldDelegate {
    func controlTextDidEndEditing(_ notification: Notification) { endRename(commit: true) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation(_:)) else { return false }
        endRename(commit: false)
        return true
    }
}

/// one strip item: favicon, title and ✕ as layers, refilled when the pool hands it to another row.
/// a split draws each pane's favicon and title, split by hairlines
final class StripCell: NSView {
    static let font = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let iconSize: CGFloat = 16
    private static let closeSize: CGFloat = 20
    private static let padding: CGFloat = 10
    /// the hover fill and the selected glass both sit this far inside the cell's height
    static let highlightInset: CGFloat = 4

    /// one per pane; a tab or folder uses the first
    private var icons: [CALayer] = []
    private var titles: [CATextLayer] = []
    private var dividers: [CALayer] = []
    private var panes = 1
    private let closeMark = CALayer()
    private let fill = CALayer()
    private var watching: String?
    /// a split's panes as last drawn; its row id outlives a change of members
    private(set) var members: [BrowserTab.ID] = []

    var ink: NSColor = .labelColor { didSet { restyle() } }
    var isSelected = false { didSet { if isSelected != oldValue { restyle() } } }
    fileprivate var isHovered = false { didSet { if isHovered != oldValue { restyle() } } }
    /// a dragged tab dwelling here splits with it on release
    var isMergeTarget = false { didSet { if isMergeTarget != oldValue { restyle() } } }
    private var isFolder = false
    private var isGroup = false
    private var iconOnly = false
    /// a rename field stands in for the name
    var hidesTitle = false { didSet { needsLayout = true } }
    var titleFrame: CGRect { titles[0].frame }

    private static let globe = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)

    /// a folder chip's width, or its icon alone's without a name; its trailing room matches a tab's ✕
    static func chipWidth(_ name: String?) -> CGFloat {
        guard let name else { return padding * 2 + iconSize }
        return ceil((name as NSString).size(withAttributes: NSFont.attribute(font)).width) + padding * 1.5 + iconSize + 6 + closeSize
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        fill.cornerRadius = Radius.field
        layer?.addSublayer(fill)
        closeMark.contentsGravity = .center
        layer?.addSublayer(closeMark)
        ensurePanes(1)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    private func ensurePanes(_ count: Int) {
        let scale = window?.backingScaleFactor ?? 2
        while icons.count < count {
            let icon = CALayer(), title = CATextLayer()
            title.font = Self.font
            title.fontSize = Self.font.pointSize
            title.foregroundColor = ink.cgColor
            for sub in [icon, title] {
                sub.contentsScale = scale
                layer?.addSublayer(sub)
            }
            icons.append(icon)
            titles.append(title)
            if icons.count > 1 {
                let divider = CALayer()
                divider.backgroundColor = ink.withAlphaComponent(0.2).cgColor
                layer?.addSublayer(divider)
                dividers.append(divider)
            }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        for sub in icons + titles + [closeMark] { sub.contentsScale = scale }
    }

    func show(_ row: SidebarRow, iconOnly: Bool) {
        isFolder = if case .folder = row.kind { true } else { false }
        isGroup = if case .group = row.kind { true } else { false }
        if self.iconOnly != iconOnly {
            self.iconOnly = iconOnly
            needsLayout = true
        }
        let ids = isGroup ? row.tabs.map(\.id) : []
        guard watching != row.id || members != ids else { return }
        watching = row.id
        members = ids
        fill(row)
    }

    /// re-reads one row's titles and icons whenever any changes, and nothing else
    private func fill(_ row: SidebarRow) {
        let id = row.id, drawn = members
        let parts = withObservationTracking {
            switch row.kind {
            case .tab(let tab): [(tab.displayTitle, tab.favicon ?? Self.globe)]
            case .group(_, let tabs): tabs.map { ($0.displayTitle, $0.favicon ?? Self.globe) }
            case .folder(let folder): [(folder.name, NSImage(systemSymbolName: "folder", accessibilityDescription: nil))]
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.watching == id, self.members == drawn else { return }
                self.fill(row)
            }
        }
        ensurePanes(parts.count)
        panes = parts.count
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, (text, image)) in parts.enumerated() {
            titles[index].string = text
            icons[index].contents = image
        }
        CATransaction.commit()
        needsLayout = true
        setAccessibilityLabel(parts.map(\.0).joined(separator: ", "))
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let mid = bounds.midY, p = Self.padding, s = Self.iconSize, c = Self.closeSize
        fill.frame = bounds.insetBy(dx: 0, dy: Self.highlightInset)
        let showsClose = !isFolder && !isGroup && (isSelected || isHovered)
        closeMark.isHidden = !showsClose
        // the ✕ box as far in from the fill's end as from its top, and the title as far again before it
        let inset = (bounds.height - 2 * Self.highlightInset - c) / 2
        closeMark.frame = CGRect(x: bounds.width - inset - c, y: mid - c / 2, width: c, height: c)
        let lineHeight = ceil(Self.font.ascender - Self.font.descender)
        let end = isFolder ? bounds.width - p : closeMark.frame.minX - inset
        let pane = bounds.width / CGFloat(panes)
        for index in icons.indices {
            let shown = index < panes
            icons[index].isHidden = !shown
            titles[index].isHidden = !shown || iconOnly || hidesTitle
            if index > 0 { dividers[index - 1].isHidden = !shown }
            guard shown else { continue }
            let x = pane * CGFloat(index)
            icons[index].frame = CGRect(x: x + p, y: mid - s / 2, width: s, height: s)
            let titleX = x + p + s + 6
            let titleEnd = panes > 1 ? x + pane - p / 2 : end
            titles[index].frame = CGRect(x: titleX, y: mid - lineHeight / 2, width: max(0, titleEnd - titleX), height: lineHeight)
            fade(titles[index])
            if index > 0 { dividers[index - 1].frame = CGRect(x: x - 0.5, y: mid - 8, width: 1, height: 16) }
        }
        CATransaction.commit()
    }

    /// a soft fade where `title` runs past its room, at the end its words run to; none while it fits
    private func fade(_ title: CATextLayer) {
        let width = title.bounds.width
        let overflows = width > 0 && title.preferredFrameSize().width > width + 0.5
        let leftward = overflows && (title.string as? String)?.startsRightToLeft == true
        // a right-to-left title keeps its start in view
        title.alignmentMode = leftward ? .right : .natural
        guard overflows else { return title.mask = nil }
        let mask = title.mask as? CAGradientLayer ?? CAGradientLayer()
        mask.frame = title.bounds
        mask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        mask.locations = [0, NSNumber(value: max(0, 1 - 20 / width)), 1]
        mask.startPoint = CGPoint(x: leftward ? 1 : 0, y: 0.5)
        mask.endPoint = CGPoint(x: leftward ? 0 : 1, y: 0.5)
        title.mask = mask
    }

    /// the ✕'s 20×20 target, at every width
    func closeHit(_ point: CGPoint) -> Bool { !closeMark.isHidden && closeMark.frame.contains(point) }

    /// the pane under `x`, in cell points
    func pane(at x: CGFloat) -> Int { min(panes - 1, max(0, Int(x / (bounds.width / CGFloat(panes))))) }

    private func restyle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for title in titles { title.foregroundColor = ink.cgColor }
        for divider in dividers { divider.backgroundColor = ink.withAlphaComponent(0.2).cgColor }
        closeMark.contents = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold).applying(.init(paletteColors: [ink])))
        fill.backgroundColor = !isSelected && isHovered ? ink.withAlphaComponent(0.08).cgColor : nil
        fill.borderWidth = isMergeTarget ? 1.5 : 0
        fill.borderColor = ink.withAlphaComponent(0.6).cgColor
        CATransaction.commit()
        needsLayout = true
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
}
