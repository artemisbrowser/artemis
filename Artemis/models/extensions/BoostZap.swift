// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import WebKit

/// Zap's picker: outlines the element under the pointer and reports a selector for the one clicked.
/// it runs in the Boosts world, so the page can neither see it nor answer for it
@MainActor
enum BoostZap {
    /// the tab being picked in, one at a time
    private(set) static weak var picking: BrowserTab?
    /// the pick under way; an earlier one that answers late leaves it alone
    private static var run = 0

    /// picks until Esc or `stop`. `keep` false hides each pick on the page itself, gone at the next
    /// load, and reports nothing
    static func pick(in tab: BrowserTab, keep: Bool, hide: (String) -> Void) async {
        stop()
        run += 1
        let mine = run
        picking = tab
        defer { if run == mine { picking = nil } }
        while run == mine, picking === tab,
            let selector = try? await tab.webView.callAsyncJavaScript(
                source, arguments: ["keep": keep], in: nil, contentWorld: BoostInjection.world) as? String {
            if keep { hide(selector) }
        }
    }

    static func stop() {
        guard let tab = picking else { return }
        picking = nil
        run += 1
        tab.webView.evaluateJavaScript("window.zapStop?.()", in: nil, in: BoostInjection.world)
    }

    /// resolves with the clicked element's selector, or null when stopped. a selector always passes
    /// `Boost.isContained`
    private static let source = """
        return await new Promise(done => {
          const ring = document.createElement('div');
          ring.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;border-radius:6px;' +
            'outline:2px solid #3b82f6;background:rgba(59,130,246,.18);transition:all 60ms;display:none';
          document.documentElement.appendChild(ring);
          let target = null, trail = [];
          const plain = s => /^[A-Za-z_][\\w-]*$/.test(s) && !/\\d{3,}|^(css|sc|jsx?)-|[A-Z][a-z]+[A-Z].*\\d/.test(s);
          const only = s => { try { return document.querySelectorAll(s).length === 1 } catch { return false } };
          const selector = el => {
            if (el.id && plain(el.id) && only('#' + el.id)) return '#' + el.id;
            const tag = CSS.escape(el.localName);
            for (const name of ['data-testid', 'aria-label', 'role']) {
              const value = el.getAttribute(name);
              if (value && !/[{}@;"\\\\\\n\\r\\f]|\\/\\*/.test(value) && only(`${tag}[${name}="${value}"]`)) return `${tag}[${name}="${value}"]`;
            }
            const classes = [...el.classList].filter(plain).slice(0, 3);
            if (classes.length && only(tag + '.' + classes.join('.'))) return tag + '.' + classes.join('.');
            const path = [];
            for (let node = el; node?.parentElement && node !== document.documentElement; node = node.parentElement) {
              if (node.id && plain(node.id) && only('#' + node.id)) { path.unshift('#' + node.id); break }
              const same = [...node.parentElement.children].filter(c => c.localName === node.localName);
              path.unshift(CSS.escape(node.localName) + (same.length > 1 ? `:nth-of-type(${same.indexOf(node) + 1})` : ''));
            }
            return path.join(' > ');
          };
          const show = el => {
            target = el;
            if (!el) return ring.style.display = 'none';
            const box = el.getBoundingClientRect();
            Object.assign(ring.style, { display: 'block', left: box.left + 'px', top: box.top + 'px',
              width: box.width + 'px', height: box.height + 'px' });
          };
          const finish = value => {
            for (const [type, handler] of handlers) window.removeEventListener(type, handler, true);
            ring.remove();
            delete window.zapStop;
            done(value);
          };
          const swallow = event => { event.preventDefault(); event.stopImmediatePropagation() };
          const handlers = [
            ['mousemove', event => {
              const el = document.elementFromPoint(event.clientX, event.clientY);
              if (trail.length && target?.contains(el)) return;
              if (el !== target) { trail = []; show(el === document.documentElement || el === document.body ? null : el) }
            }],
            ['scroll', () => show(target)],
            ['mousedown', swallow], ['mouseup', swallow], ['pointerdown', swallow], ['pointerup', swallow],
            ['click', event => {
              swallow(event);
              if (target && !target.isConnected) show(document.elementFromPoint(event.clientX, event.clientY));
              if (!target || target === document.documentElement || target === document.body) return;
              const picked = selector(target);
              if (!keep) target.style.setProperty('display', 'none', 'important');
              finish(picked);
            }],
            ['keydown', event => {
              if (event.key === 'Escape') { swallow(event); finish(null) }
              else if (event.key === 'ArrowUp' && target?.parentElement && target.parentElement !== document.body) {
                swallow(event); trail.push(target); show(target.parentElement);
              } else if (event.key === 'ArrowDown' && trail.length) { swallow(event); show(trail.pop()) }
              else if (event.key === 'Enter' && target) { swallow(event); target.click() }
            }],
          ];
          for (const [type, handler] of handlers) window.addEventListener(type, handler, true);
          window.zapStop = () => finish(null);
        });
        """
}
