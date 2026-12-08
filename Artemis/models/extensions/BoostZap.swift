// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import WebKit

/// a picked element: the selector that finds it and the name the Zap pane lists it by
struct ZapPick: Equatable {
    let selector: String
    let name: String
}

/// Zap's picker: outlines the element under the pointer and reports a selector for the one clicked.
/// it runs in the Boosts world, so the page can neither see it nor answer for it
@MainActor
enum BoostZap {
    /// the tab being picked in, one at a time
    private(set) static weak var picking: BrowserTab?
    /// the pick under way; an earlier one that answers late leaves it alone
    private static var run = 0

    /// picks until Esc or `stop`. `keep` false also hides each pick on the page itself, until the next load
    static func pick(in tab: BrowserTab, keep: Bool, hide: (ZapPick) -> Void) async {
        stop()
        run += 1
        let mine = run
        picking = tab
        defer { if run == mine { picking = nil } }
        while run == mine, picking === tab,
            let picked = try? await tab.webView.callAsyncJavaScript(
                source, arguments: ["keep": keep], in: nil, contentWorld: BoostInjection.world) as? [String: Any],
            let selector = picked["selector"] as? String {
            hide(ZapPick(selector: selector, name: picked["name"] as? String ?? Boost.zapName(selector)))
        }
    }

    /// shows `selector`'s elements outlined while `on`, hidden again after. one peek at a time per page
    static func peek(_ selector: String, on: Bool, in tab: BrowserTab) {
        tab.webView.callAsyncJavaScript(
            peekSource, arguments: ["selector": selector, "mode": on ? "peek" : "end"], in: nil, in: BoostInjection.world)
    }

    /// puts back what a Hide Until Reload pick hid
    static func unhide(_ selector: String, in tab: BrowserTab) {
        tab.webView.callAsyncJavaScript(
            peekSource, arguments: ["selector": selector, "mode": "show"], in: nil, in: BoostInjection.world)
    }

    /// `data-artemis-peek` lifts a saved zap's rule (see `Boost.zapCSS`); `zapOnce` holds what Hide Until Reload hid
    private static let peekSource = """
        const once = window.zapOnce ??= new WeakSet();
        for (const ring of window.zapRings ?? []) ring.remove();
        window.zapRings = [];
        for (const el of document.querySelectorAll('[data-artemis-peek]')) {
          el.removeAttribute('data-artemis-peek');
          if (once.has(el)) el.style.setProperty('display', 'none', 'important');
        }
        let found = [];
        try { found = [...document.querySelectorAll(selector)].slice(0, 20) } catch {}
        if (mode === 'show') {
          for (const el of found) if (once.delete(el)) el.style.removeProperty('display');
        }
        if (mode !== 'peek' || !found.length) return;
        for (const el of found) {
          el.setAttribute('data-artemis-peek', '');
          if (once.has(el)) el.style.removeProperty('display');
        }
        const first = found[0].getBoundingClientRect();
        if (first.bottom < 0 || first.top > innerHeight) found[0].scrollIntoView({ block: 'center' });
        for (const el of found) {
          const box = el.getBoundingClientRect(), ring = document.createElement('div');
          ring.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;border-radius:6px;' +
            'outline:2px solid #3b82f6;background:rgba(59,130,246,.18)';
          Object.assign(ring.style, { left: box.left + 'px', top: box.top + 'px', width: box.width + 'px', height: box.height + 'px' });
          document.documentElement.appendChild(ring);
          window.zapRings.push(ring);
        }
        """

    static func stop() {
        guard let tab = picking else { return }
        picking = nil
        run += 1
        tab.webView.evaluateJavaScript("window.zapStop?.()", in: nil, in: BoostInjection.world)
    }

    /// resolves with the clicked element's selector and a name for it, or null when stopped. a selector
    /// always passes `Boost.isContained`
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
          const kinds = [[/cookie|consent|gdpr/, 'Cookie notice'], [/(^|[-_ ])(ads?|advert\\w*|sponsor\\w*|promo)([-_ ]|$)|adslot|dfp-/, 'Ad'],
            [/newsletter|subscribe|sign-?up/, 'Sign-up box'], [/paywall/, 'Paywall'], [/modal|popup|overlay|lightbox/, 'Pop-up'],
            [/chat|intercom|zendesk/, 'Chat'], [/share|social/, 'Share buttons'], [/comment/, 'Comments'],
            [/related|recommend|outbrain|taboola/, 'Recommendations'], [/banner/, 'Banner'], [/sidebar|[-_]rail/, 'Sidebar'],
            [/header|masthead/, 'Header'], [/footer/, 'Footer'], [/(^|[-_ ])(nav|menu)/, 'Menu']];
          const roles = { banner: 'Banner', navigation: 'Menu', complementary: 'Sidebar', contentinfo: 'Footer', dialog: 'Pop-up',
            alertdialog: 'Pop-up', alert: 'Alert', search: 'Search', button: 'Button', img: 'Image', toolbar: 'Toolbar' };
          const tags = { header: 'Header', nav: 'Menu', footer: 'Footer', aside: 'Sidebar', video: 'Video', audio: 'Audio player',
            img: 'Image', picture: 'Image', svg: 'Image', canvas: 'Image', iframe: 'Embed', button: 'Button', a: 'Link', form: 'Form',
            input: 'Field', dialog: 'Pop-up', table: 'Table', ul: 'List', ol: 'List', h1: 'Heading', h2: 'Heading', h3: 'Heading',
            p: 'Paragraph', article: 'Article', section: 'Section', figure: 'Figure' };
          const nameOf = el => {
            const tidy = s => (s ?? '').replace(/\\s+/g, ' ').trim();
            const words = [el.id, typeof el.className === 'string' ? el.className : '', el.getAttribute('data-testid')].join(' ').toLowerCase();
            const kind = kinds.find(([re]) => re.test(words))?.[1] ?? roles[el.getAttribute('role')] ?? tags[el.localName];
            let text = tidy(el.getAttribute('aria-label') || el.getAttribute('alt') || el.getAttribute('title') || el.innerText?.slice(0, 400));
            if (text.length > 40) text = text.slice(0, 40).replace(/\\s\\S*$/, '') + '…';
            if (text) return (kind ? kind + ' ' : '') + '“' + text + '”';
            const box = el.getBoundingClientRect(), pinned = /fixed|sticky/.test(getComputedStyle(el).position);
            const top = pinned ? box.top : box.top + scrollY, height = pinned ? innerHeight : document.documentElement.scrollHeight;
            const where = box.width < innerWidth / 3 ? (box.left > innerWidth / 2 ? 'right side' : 'left side')
              : top < innerHeight / 3 ? 'top of page' : top + box.height > height - innerHeight / 3 ? 'bottom of page' : '';
            return (kind ?? 'Element') + (where ? ', ' + where : '');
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
              const picked = { selector: selector(target), name: nameOf(target) };
              if (!keep) {
                target.style.setProperty('display', 'none', 'important');
                (window.zapOnce ??= new WeakSet()).add(target);
              }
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
