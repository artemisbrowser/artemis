// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppKit

/// a lab's own clipboard in place of the Mac's: every general pasteboard lookup in the process, WebKit's included,
/// goes through the two methods replaced here
nonisolated enum LabClipboard {
    /// how often any app has written to the Mac's clipboard; its contents are never read
    nonisolated(unsafe) static var realWrites = { NSPasteboard.general.changeCount }

    /// call before any window or page exists
    static func install() {
        guard let id = Bundle.main.bundleIdentifier, id.hasPrefix("dev.findles.Artemis.") else { return }
        typealias Named = @convention(c) (AnyClass, Selector, NSString?) -> NSPasteboard?
        let selector = NSSelectorFromString("pasteboardWithName:")
        guard let general = class_getClassMethod(NSPasteboard.self, NSSelectorFromString("generalPasteboard")),
            let named = class_getClassMethod(NSPasteboard.self, selector)
        else { fatalError("a lab can't keep off the Mac's clipboard") }
        let lookup = unsafeBitCast(method_getImplementation(named), to: Named.self)
        let real = NSPasteboard.general
        nonisolated(unsafe) let own = NSPasteboard(name: .init("\(id).clipboard"))
        own.clearContents()
        realWrites = { real.changeCount }
        let toOwn: @convention(block) (AnyObject) -> NSPasteboard = { _ in own }
        // WebKit can ask with no name
        let byName: @convention(block) (AnyObject, NSString?) -> NSPasteboard? = { _, name in
            name as String? == NSPasteboard.Name.general.rawValue ? own : lookup(NSPasteboard.self, selector, name)
        }
        method_setImplementation(general, imp_implementationWithBlock(toOwn))
        method_setImplementation(named, imp_implementationWithBlock(byName))
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            own.releaseGlobally()
        }
    }
}
#endif
