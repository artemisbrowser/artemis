// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import WebKit

/// text the user typed that a page hasn't sent, in any of its frames. every document notes which boxes the user
/// typed in, and tells Artemis that it was typed in, never where or what; a password's text is never read
enum UnsentText {
    private static let messageName = "artemisTyped"

    private final class Reporter: NSObject, WKScriptMessageHandler {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            (message.webView as? ArtemisWebView)?.owningTab?.noteTyping()
        }
    }

    static func install(into controller: WKUserContentController) {
        controller.add(Reporter(), contentWorld: EditingFocusReporter.world, name: messageName)
        controller.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: EditingFocusReporter.world))
    }

    /// nil when the page's frames haven't all answered within `seconds`
    static func isHeld(in webView: WKWebView, within seconds: Double) async -> Bool? {
        await withCheckedContinuation { reply in
            var reply: CheckedContinuation<Bool?, Never>? = reply
            func finish(_ held: Bool?) {
                reply?.resume(returning: held)
                reply = nil
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { finish(nil) } }
            Task {
                let frames: [WKFrameInfo?] = await PageTranslation.allFrames(in: webView) ?? [nil]
                var waiting = frames.count
                for frame in frames {
                    webView.evaluateJavaScript("artemisUnsent()", in: frame, in: EditingFocusReporter.world) { answer in
                        waiting -= 1
                        // a frame that went away meanwhile answers with an error
                        if (try? answer.get()) as? Bool == true { finish(true) } else if waiting == 0 { finish(false) }
                    }
                }
            }
        }
    }

    private static let source = #"""
    (() => {
      const seen = new WeakSet();
      let typed = [];
      // once, and again only after an answer that this frame holds no text
      let told = false;
      const tell = () => {
        if (told) return;
        told = true;
        webkit.messageHandlers.artemisTyped.postMessage(true);
      };
      const mark = e => {
        let el = e.composedPath()[0];
        if (!(el instanceof Element)) return;
        while (el.isContentEditable && el.parentElement?.isContentEditable) el = el.parentElement;
        if (!(el.isContentEditable || /^(input|textarea)$/.test(el.localName))) return;
        tell();
        if (seen.has(el)) return;
        seen.add(el);
        const secret = el.type === 'password';
        // these all come before the box changes
        typed.push({ ref: new WeakRef(el), secret, before: secret ? '' : el.value });
      };
      // an editor may take these and draw the text itself, with no `beforeinput`
      addEventListener('keydown', e => { if (e.isTrusted && e.key.length === 1 && !e.metaKey && !e.ctrlKey) mark(e); }, true);
      for (const type of ['paste', 'drop']) addEventListener(type, e => { if (e.isTrusted) mark(e); }, true);
      // a page's execCommand is trusted too, but no microtask runs until the script that called it ends
      let settled = false;
      addEventListener('beforeinput', () => { settled = false; Promise.resolve().then(() => { settled = true; }); }, true);
      addEventListener('beforeinput', e => { if (e.isTrusted && settled) mark(e); }, true);

      const skip = ['hidden', 'password', 'submit', 'button', 'reset', 'image', 'file', 'range', 'color'];
      const changed = el => el.type === 'checkbox' || el.type === 'radio'
        ? el.checked !== el.defaultChecked : !skip.includes(el.type) && el.value !== el.defaultValue;
      // an editor's own labels and placeholders aren't editable, and its empty lines may hold a zero-width space
      const hasText = el => {
        const texts = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
        while (texts.nextNode()) {
          const text = texts.currentNode;
          if (/[^\s\u200B]/.test(text.data) && text.parentElement?.isContentEditable) return true;
        }
        return false;
      };
      const holds = ({ ref, secret, before }) => {
        const el = ref.deref();
        if (!el?.isConnected) return false;
        if (secret || el.type === 'password') return el.checkVisibility({ visibilityProperty: true });
        if (el.isContentEditable) return hasText(el);
        // a framework may keep `defaultValue` equal to what is typed
        return changed(el) || (!skip.includes(el.type) && el.value !== '' && el.value !== before);
      };
      // a form with a password box may have been filled in for the user, so only what they typed there counts
      globalThis.artemisUnsent = () => {
        typed = typed.filter(({ ref }) => ref.deref());
        const held = typed.some(holds) || [...document.querySelectorAll('input, textarea')]
          .some(el => !el.form?.querySelector('input[type=password]') && changed(el));
        if (!held) told = false;
        return held;
      };
      // a page back from the back/forward cache is a new load to Artemis
      addEventListener('pageshow', e => {
        if (!e.persisted) return;
        told = false;
        if (artemisUnsent()) tell();
      });
    })();
    """#
}
