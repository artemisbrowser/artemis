// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// Dark by recolouring: each element's computed colours, flipped in lightness with hue kept, as
// generated rules keyed by an attribute. Media is never touched, but for small dark grey glyphs.
(() => {
  if (window.__artemisRecolour) return;
  const stats = (window.__artemisRecolour = {
    start: performance.now(), firstFrame: 0, firstBg: "", ready: 0,
    batches: 0, batchMs: 0, maxBatchMs: 0, elements: 0, tagged: 0, rules: 0, rescans: 0, slots: 0,
    records: 0, observerMs: 0, hovers: 0, maxHoverMs: 0, states: 0, maxStateMs: 0, maxSheetMs: 0, stop,
  });

  // INHERIT holds the root's and body's inherited colours, which reach every element
  const TAG = "artemis-dk", BEFORE = "artemis-dkb", AFTER = "artemis-dka", INHERIT = "artemis-dki", FRESH = "artemis-dkn", HOLD = "artemis-dkh";
  const ATTRS = [TAG, BEFORE, AFTER, INHERIT], OWN = ATTRS.slice(0, 3), PSEUDO = ["", "::before", "::after", ""];
  const SKIP = new Set(["VIDEO", "CANVAS", "IFRAME", "FRAME", "EMBED", "OBJECT", "SOURCE", "TRACK",
    "SCRIPT", "STYLE", "LINK", "META", "HEAD", "TITLE", "BR", "WBR", "NOSCRIPT", "TEMPLATE", "image"]);
  const style = document.createElement("style");
  const shared = new CSSStyleSheet();
  const rules = new Map();
  const texts = [];
  // specificity (4,1,0) with !important: above site rules
  const lift = ":not(#\\0)".repeat(4);
  // every rule is screen-only, so a printout shows the page as the site styles it
  const screen = (text) => `@media screen { ${text} }`;
  const still = screen(`[${FRESH}], [${FRESH}]::before, [${FRESH}]::after { transition: none !important; }`);
  let stopped = false;

  // sRGB ⇄ OKLab, Björn Ottosson's matrices
  const lin = (c) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
  const gam = (c) => (c <= 0.0031308 ? 12.92 * c : 1.055 * c ** (1 / 2.4) - 0.055);
  function lab(r, g, b) {
    [r, g, b] = [lin(r), lin(g), lin(b)];
    const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
    const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
    const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
    return [0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
      1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
      0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s];
  }
  function rgb(L, a, b) {
    const l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3;
    const m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3;
    const s = (L - 0.0894841775 * a - 1.291485548 * b) ** 3;
    return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
      -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
      -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s];
  }
  // new lightness, chroma scaled down until the colour fits sRGB
  function relit(L, a, b, chroma) {
    let k = chroma;
    for (let i = 0; i < 8; i++, k *= 0.8) {
      const c = rgb(L, a * k, b * k);
      if (c.every((v) => v >= -0.001 && v <= 1.001)) return c.map((v) => Math.round(gam(Math.min(Math.max(v, 0), 1)) * 255));
    }
    return rgb(L, 0, 0).map((v) => Math.round(gam(Math.min(Math.max(v, 0), 1)) * 255));
  }

  const parsed = /^rgba?\((\d+(?:\.\d+)?),\s*(\d+(?:\.\d+)?),\s*(\d+(?:\.\d+)?)(?:,\s*([\d.]+))?\)$/;
  function mapper(shift) {
    const cache = new Map();
    return (text) => {
      let out = cache.get(text);
      if (out !== undefined) return out;
      if (cache.size > 4000) cache.clear();
      out = null;
      const m = parsed.exec(text);
      if (m && m[4] !== "0") {
        const [L, a, b] = lab(m[1] / 255, m[2] / 255, m[3] / 255);
        const next = shift(L);
        if (next !== null) {
          const [r, g, bl] = relit(next[0], a, b, next[1]);
          out = `rgb(${r} ${g} ${bl}${m[4] === undefined ? "" : " / " + m[4]})`;
        }
      }
      cache.set(text, out);
      return out;
    };
  }
  // a light surface turns dark, its depth kept in order; dark ones stay
  const darken = (L) => (L > 0.45 ? [0.2 + (1 - L) * 0.45, 0.8] : null);
  const surface = mapper(darken);
  // on a light ground, a dark surface stays lighter than that ground turns
  const raised = mapper((L) => (L < 0.25 ? [0.5 - L, 0.8] : darken(L)));
  // dark ink turns light; ink already light, like a bright red link, stays
  const ink = mapper((L) => (L < 0.6 ? [0.95 - L * 0.5, 1] : null));
  // an edge on a light ground flips with it; on a dark one it stays
  const edge = mapper((L) => (L > 0.5 ? [0.3 + (1 - L) * 0.3, 0.8] : [0.95 - L * 0.7, 0.8]));
  const gradient = (text) => text.replace(/rgba?\([^)]*\)/g, (c) => surface(c) || c);

  // a glyph: an image at most 48 px high, on a transparent ground, mostly dark grey. it resolves to a copy
  // with those pixels lightened and coloured ones exact, at the original's size in CSS pixels
  const small = (w, h) => h > 0 && h <= 48 && w <= 400;
  const greyDark = (px, i) => Math.max(px[i], px[i + 1], px[i + 2]) <= 110 && Math.max(px[i], px[i + 1], px[i + 2]) - Math.min(px[i], px[i + 1], px[i + 2]) <= 40;
  const looks = new Map();
  function sample(url, w, h) {
    return new Promise((done) => {
      const img = new Image();
      if (new URL(url, location.href).origin !== location.origin && !url.startsWith("data:")) img.crossOrigin = "anonymous";
      img.onerror = () => done(null);
      img.onload = () => {
        try {
          [w, h] = w ? [w, h] : [img.naturalWidth, img.naturalHeight];
          if (!small(w, h)) return done(null);
          const scale = Math.max(devicePixelRatio, 1);
          const pen = Object.assign(document.createElement("canvas"), { width: Math.ceil(w * scale), height: Math.ceil(h * scale) })
            .getContext("2d", { willReadFrequently: true });
          pen.drawImage(img, 0, 0, pen.canvas.width, pen.canvas.height);
          const image = pen.getImageData(0, 0, pen.canvas.width, pen.canvas.height), px = image.data;
          let clear = 0, dark = 0, other = 0;
          for (let i = 0; i < px.length; i += 4) {
            if (px[i + 3] < 26) clear++;
            else if (px[i + 3] >= 128) greyDark(px, i) ? dark++ : other++;
          }
          const all = px.length / 4;
          if (clear < all * 0.2 || dark < all * 0.014 || other > dark * 2) return done(null);
          for (let i = 0; i < px.length; i += 4) if (px[i + 3] && greyDark(px, i)) for (let c = i; c < i + 3; c++) px[c] = 229.5 - 0.8 * px[c];
          pen.putImageData(image, 0, 0);
          done(`image-set(url("${pen.canvas.toDataURL()}") ${scale}x)`);
        } catch {
          done(null);
        }
      };
      img.src = url;
    });
  }
  // the lightened copy once `url` is known to be a glyph; until then `el` waits to be reread
  function glyph(url, el, w, h) {
    if (!url) return null;
    const key = `${w}x${h} ${url}`;
    const seen = looks.get(key);
    if (seen instanceof Set) seen.add(el);
    else if (seen !== undefined) return seen;
    else {
      if (looks.size > 1000) for (const [k, v] of looks) if (!(v instanceof Set) && looks.delete(k) && looks.size < 800) break;
      looks.set(key, new Set([el]));
      sample(url, w, h).then((found) => {
        const waiting = looks.get(key);
        looks.set(key, found);
        if (found) for (const e of waiting) shallow.add(e);
        schedule();
      });
    }
    return null;
  }

  // the rule's index in both sheets, where `still` is first; throws on a selector WebKit can't parse
  function insert(text) {
    text = screen(text);
    shared.insertRule(text, shared.cssRules.length);
    if (style.sheet) style.sheet.insertRule(text, style.sheet.cssRules.length);
    return texts.push(text);
  }
  function rule(attr, pseudo, body) {
    const key = attr + pseudo + body;
    let id = rules.get(key);
    if (id) return id;
    id = String(rules.size + 1);
    rules.set(key, id);
    insert(`[${attr}="${id}"]${lift}${pseudo} { ${body} }`);
    stats.rules = rules.size;
    return id;
  }
  // an element recoloured over and over, like one whose inline colour animates, keeps one rule per attribute
  const churn = new WeakMap(), slots = new WeakMap();
  // an element whose page strips attributes it didn't set is addressed by its own unique selector
  const pinned = new WeakMap();
  const target = (el, attr, id) => (pinned.has(el) ? `${pinned.get(el)}:not([${HOLD}])` : `[${attr}="${id}"]`);
  function slot(el, attr, pseudo, body) {
    const own = slots.get(el) ?? {};
    slots.set(el, own);
    const held = own[attr];
    if (!held) {
      const id = "s" + ++stats.slots;
      own[attr] = { id, at: insert(`${target(el, attr, id)}${lift}${pseudo} { ${body} }`) };
      return id;
    }
    texts[held.at - 1] = screen(`${target(el, attr, held.id)}${lift}${pseudo} { ${body} }`);
    for (const sheet of [style.sheet, shared]) {
      const inner = sheet?.cssRules[held.at]?.cssRules[0];
      if (inner) inner.style.cssText = body;
    }
    return held.id;
  }

  // what computed colours can't show, recoloured from the site's own rules: selection, placeholders,
  // markers, backdrops, scrollbars, upload buttons and visited links
  const special = /::(selection|placeholder|-webkit-input-placeholder|marker|backdrop|-webkit-scrollbar|file-selector-button|-webkit-file-upload-button)|:visited/;
  const remaps = [["color", () => ink], ["background-color", (s) => (/scrollbar-thumb/.test(s) ? edge : surface)], ["caret-color", () => ink],
    ["outline-color", () => edge], ["text-decoration-color", () => ink], ["-webkit-text-fill-color", () => ink], ["fill", () => ink],
    ["stroke", () => ink], ...["top", "right", "bottom", "left"].map((side) => [`border-${side}-color`, () => edge])];
  // above the element rules, whose specificity is (4,1,0)
  const raise = ":not(#\\0)".repeat(6);
  const pen = document.createElement("canvas").getContext("2d");
  function resolve(text) {
    if (!text || /var\(|current|inherit|initial|unset|revert/i.test(text)) return null;
    if (parsed.test(text)) return text;
    pen.fillStyle = "#010203";
    pen.fillStyle = text;
    const v = pen.fillStyle;
    if (v[0] !== "#") return v;
    return v === "#010203" ? null : `rgb(${[1, 3, 5].map((i) => parseInt(v.slice(i, i + 2), 16)).join(", ")})`;
  }
  function parts(selector) {
    const out = [];
    let depth = 0, from = 0;
    for (let i = 0; i < selector.length; i++) {
      if (selector[i] === "(") depth++;
      else if (selector[i] === ")") depth--;
      else if (selector[i] === "," && !depth) out.push(selector.slice(from, i)), (from = i + 1);
    }
    return [...out, selector.slice(from)].map((part) => {
      const at = part.indexOf("::");
      return at < 0 ? part.trim() + raise : (part.slice(0, at) + raise + part.slice(at)).trim();
    });
  }
  const walked = new WeakSet();
  function specials(sheet) {
    if (!sheet || walked.has(sheet) || sheet.ownerNode === style) return;
    walked.add(sheet);
    const t0 = performance.now();
    const walk = (list, wrap) => {
      for (const r of list) {
        if (r instanceof CSSMediaRule) walk(r.cssRules, (t) => wrap(`@media ${r.media.mediaText} { ${t} }`));
        else if (r instanceof CSSSupportsRule) walk(r.cssRules, (t) => wrap(`@supports ${r.conditionText} { ${t} }`));
        else if (window.CSSLayerBlockRule && r instanceof CSSLayerBlockRule) walk(r.cssRules, wrap);
        else if (r.selectorText && special.test(r.selectorText)) {
          const body = remaps.map(([prop, pick]) => {
            const c = resolve(r.style.getPropertyValue(prop)), next = c && pick(r.selectorText)(c);
            return next && `${prop}: ${next} !important`;
          }).filter(Boolean).join("; ");
          try {
            if (body) insert(wrap(`${parts(r.selectorText).join(", ")} { ${body} }`));
          } catch {}
        }
      }
    };
    try {
      walk(sheet.cssRules, (t) => t);
    } catch {}
    stats.maxSheetMs = Math.max(stats.maxSheetMs, performance.now() - t0);
  }
  // a link the site leaves to the browser's colours keeps a visited colour apart from its own
  const visited = new Set();
  function unvisited(id) {
    if (visited.has(id)) return;
    visited.add(id);
    insert(`[${TAG}="${id}"]${lift}:visited { color: ${ink("rgb(85, 26, 139)")} !important }`);
  }

  // OKLab lightness of a colour at least half opaque
  const tones = new Map();
  function tone(text) {
    let L = tones.get(text);
    if (L !== undefined) return L;
    if (tones.size > 4000) tones.clear();
    const m = parsed.exec(text);
    L = m && (m[4] === undefined || m[4] >= 0.5) ? lab(m[1] / 255, m[2] / 255, m[3] / 255)[0] : null;
    tones.set(text, L);
    return L;
  }
  // the ground the site paints `el` on: true light, false dark, "media" a picture, from its own background
  // or the nearest read ancestor's
  const ground = new WeakMap();
  // a bar at most 3 px thick is a line, drawn as an edge on its parent's ground
  const thin = (cs) => Math.min(parseFloat(cs.width), parseFloat(cs.height)) <= 3;
  function under(el) {
    for (let up = el.parentElement ?? el.getRootNode().host; up; up = up.parentElement ?? up.getRootNode().host) {
      const light = ground.get(up);
      if (light !== undefined) return [light, up];
    }
    return [undefined, null];
  }
  function onLight(el, cs, base, from, isThin) {
    const L = isThin ? null : tone(cs.backgroundColor);
    const light = L !== null ? L > 0.45 : base !== "media" && over(el, from) ? "media" : base;
    ground.set(el, light);
    return light ?? true;
  }

  // text on a large canvas, video or image that sits under it, inside the nearest painted ancestor.
  // a canvas counts only where it is opaque
  const screens = new Set();
  let frame = 0, shownAt = -1, shown = [];
  const hasText = (el) => [...el.childNodes].some((n) => n.nodeType === 3 && n.data.trim());
  function pictures() {
    const out = [];
    for (const m of screens) {
      if (!m.isConnected) {
        screens.delete(m);
        continue;
      }
      const s = m.getBoundingClientRect();
      if (s.width < 160 || s.height < 90) continue;
      let cells = null;
      if (m.tagName === "CANVAS") {
        try {
          const small = Object.assign(document.createElement("canvas"), { width: 32, height: Math.max(1, Math.round((32 * s.height) / s.width)) })
            .getContext("2d", { willReadFrequently: true });
          small.drawImage(m, 0, 0, small.canvas.width, small.canvas.height);
          cells = small.getImageData(0, 0, small.canvas.width, small.canvas.height);
        } catch {}
      }
      out.push([m, s, cells]);
    }
    return out;
  }
  function over(el, from) {
    if (!screens.size || !hasText(el)) return false;
    if (shownAt !== frame) (shown = pictures()), (shownAt = frame);
    if (!shown.length) return false;
    const r = el.getBoundingClientRect();
    if (!r.width || !r.height) return false;
    return shown.some(([m, s, cells]) => {
      if (r.left < s.left - 2 || r.right > s.right + 2 || r.top < s.top - 2 || r.bottom > s.bottom + 2) return false;
      if (el.contains(m) || (from && !from.contains(m))) return false;
      if (!cells) return true;
      const x = Math.floor((((r.left + r.right) / 2 - s.left) / s.width) * cells.width);
      const y = Math.floor((((r.top + r.bottom) / 2 - s.top) / s.height) * cells.height);
      return cells.data[(Math.min(y, cells.height - 1) * cells.width + Math.min(x, cells.width - 1)) * 4 + 3] > 200;
    });
  }

  const unblend = (cs) => /multiply|darken|burn/.test(cs.mixBlendMode) && "mix-blend-mode: normal !important";
  const urlOf = (text) => /^url\("?([^"]*)"?\)$/.exec(text)?.[1];
  // `light`: the ground `el` paints on; `base`: the read ground behind its own background, if any
  function declarations(cs, el, light, base, pseudo) {
    const out = [];
    const isRoot = !pseudo && el === document.documentElement, isThin = thin(cs), media = light === "media";
    // the root's scheme darkens the canvas and form controls, and a body's colour still reaches the canvas
    if (isRoot) out.push("color-scheme: dark !important");
    // an element that asks for a light scheme of its own, for its form controls and scrollbars
    else if (!pseudo && /light/.test(cs.colorScheme) && !/dark/.test(cs.colorScheme)
      && getComputedStyle(el.parentElement ?? el).colorScheme !== cs.colorScheme) out.push("color-scheme: dark !important");
    // a small masked element's background is the colour of its glyph; a large one is a ground
    const masked = (cs.maskImage || cs.webkitMaskImage || "none") !== "none"
      && (pseudo || ((r) => small(r.width, r.height))(el.getBoundingClientRect()));
    // a translucent dark layer over a light ground dims what is under it, so it is never lifted
    const lifts = base === true && cs.opacity === "1" && !/^rgba\(.*, 0?\.\d+\)$/.test(cs.backgroundColor);
    const bg = masked ? !media && ink(cs.backgroundColor) : isThin ? light === true && edge(cs.backgroundColor)
      : (lifts ? raised : surface)(cs.backgroundColor);
    if (bg) out.push(`background-color: ${bg} !important`);
    if (cs.backgroundImage.includes("gradient")) out.push(`background-image: ${gradient(cs.backgroundImage)} !important`);
    const icon = glyph(urlOf(cs.backgroundImage), el);
    if (icon) out.push(`background-image: ${icon} !important`);
    const shape = pseudo && glyph(urlOf(cs.content), el);
    if (shape) out.push(`content: ${shape} !important`);
    const blend = unblend(cs);
    if (blend) out.push(blend);
    const c = !media && ink(cs.color);
    if (c) out.push(`color: ${c} !important`);
    const caret = cs.caretColor !== cs.color && !media && ink(cs.caretColor);
    if (caret) out.push(`caret-color: ${caret} !important`);
    for (const side of ["Top", "Right", "Bottom", "Left"]) {
      if (light !== true || cs[`border${side}Width`] === "0px") continue;
      const c = edge(cs[`border${side}Color`]);
      if (c) out.push(`border-${side.toLowerCase()}-color: ${c} !important`);
    }
    const [thumb, track] = cs.scrollbarColor?.match(/rgba?\([^)]*\)/g) ?? [];
    if (track && light === true) out.push(`scrollbar-color: ${edge(thumb) || thumb} ${surface(track) || track} !important`);
    if (!pseudo && !media && el instanceof SVGElement) {
      for (const prop of ["fill", "stroke"]) {
        const c = cs[prop].startsWith("rgb") ? ink(cs[prop]) : null;
        if (c) out.push(`${prop}: ${c} !important`);
      }
    }
    return out;
  }

  // a root's or body's inherited colours, once the page has drawn, are read only on first sight:
  // setting them aside restyles every element on the page
  const top = (el) => el === document.documentElement || el === document.body;
  const keeps = (el) => stats.firstFrame && seen.has(el) && top(el);
  const inherited = /^(color|color-scheme|caret-color):/;
  // [own, ::before, ::after, inherited (undefined: kept), mid-transition, the browser's link colour]
  function read(el) {
    const cs = getComputedStyle(el);
    if (el.tagName === "IMG") {
      // a JPEG has no transparent ground, so it is never a glyph
      const icon = small(el.width, el.height) && !/\.jpe?g(\?|$)/i.test(el.currentSrc) && glyph(el.currentSrc, el, el.width, el.height);
      const own = [icon && `content: ${icon} !important`, unblend(cs)];
      return [own.filter(Boolean).join("; "), "", "", "", false, false];
    }
    const [base, from] = under(el), light = onLight(el, cs, base, from, thin(cs));
    const own = declarations(cs, el, light, base, false);
    const found = top(el) ? [own.filter((d) => !inherited.test(d)).join("; ")] : [own.join("; ")];
    for (const pseudo of PSEUDO.slice(1, 3)) {
      const ps = getComputedStyle(el, pseudo);
      found.push(ps.content !== "none" && ps.content !== "normal" ? declarations(ps, el, light, light, true).join("; ") : "");
    }
    found.push(!top(el) ? "" : keeps(el) ? undefined : own.filter((d) => inherited.test(d)).join("; "));
    return [...found, /[1-9]/.test(cs.transitionDuration), el.tagName === "A" && cs.color === "rgb(0, 0, 238)"];
  }

  // the ids each element was last given; one the page strips pins the element
  const given = new WeakMap();
  function pin(el) {
    if (pinned.has(el) || el.getRootNode() !== document) return;
    const unique = (sel) => { try { return document.querySelectorAll(sel).length === 1; } catch { return false; } };
    let sel = el.id ? `#${CSS.escape(el.id)}` : el.localName + [...el.classList].map((c) => "." + CSS.escape(c)).join("");
    for (const a of el.attributes) {
      if (unique(sel)) break;
      if (/^data-[\w-]*id$/.test(a.name) && a.value.length < 80) sel += `[${a.name}="${CSS.escape(a.value)}"]`;
    }
    if (!unique(sel)) return;
    pinned.set(el, sel);
    slots.delete(el);
    shallow.add(el);
    schedule();
  }
  // a newly recoloured element skips the site's transitions for one frame, so it never fades from light
  const fresh = [];
  function write(el, ids) {
    if (pinned.has(el)) {
      if (ids.some(Boolean)) stats.tagged++;
      return;
    }
    given.set(el, ids);
    const set = (attr, id) => {
      const was = el.getAttribute(attr);
      if (id === was || id === undefined) return;
      if (attr === TAG && id && was) churn.set(el, (churn.get(el) ?? 0) + 1);
      if (id) el.setAttribute(attr, id);
      else el.removeAttribute(attr);
      if (id && was === null && !el.hasAttribute(FRESH)) {
        el.setAttribute(FRESH, "");
        if (fresh.push(el) === 1) requestAnimationFrame(() => fresh.splice(0).forEach((e) => e.removeAttribute(FRESH)));
      }
    };
    ATTRS.forEach((attr, i) => set(attr, ids[i]));
    if (ids.some(Boolean)) stats.tagged++;
  }

  const roots = new WeakSet();
  function adopt(root) {
    if (roots.has(root)) return;
    roots.add(root);
    root.adoptedStyleSheets = [...root.adoptedStyleSheets, shared];
    observer.observe(root, watching);
  }

  function collect(tops, deep) {
    const found = [];
    const visit = (el) => {
      if (el.tagName === "CANVAS" || el.tagName === "VIDEO" || el.tagName === "IMG") screens.add(el);
      if (SKIP.has(el.tagName)) return;
      found.push(el);
      if (el.shadowRoot) {
        adopt(el.shadowRoot);
        for (const child of el.shadowRoot.children) visit(child);
      }
      if (deep) for (const child of el.children) visit(child);
    };
    tops.forEach(visit);
    return found;
  }

  function aside(els, off) {
    for (const el of els) {
      if (pinned.has(el)) {
        if (off) el.setAttribute(HOLD, "");
        else el.removeAttribute(HOLD);
        continue;
      }
      for (const attr of keeps(el) ? OWN : ATTRS) {
        const [from, to] = off ? [attr, attr + "-was"] : [attr + "-was", attr];
        const id = el.getAttribute(from);
        if (id === null) continue;
        el.removeAttribute(from);
        el.setAttribute(to, id);
      }
    }
  }

  // each element is read as the site styles it, its own rules set aside, then all are written at once.
  // one caught mid-transition is read again with transitions off, then shown its old colour once more,
  // so the site's transition runs from the old recolouring to the new
  const seen = new WeakSet();
  function apply(found) {
    // the site's pending style and layout settle before the batch's clock starts
    void document.documentElement.offsetWidth;
    const t0 = performance.now();
    // a pinned element whose own selector no longer finds it is addressed afresh
    for (const el of found) if (pinned.has(el) && !el.matches(pinned.get(el))) pinned.delete(el), pin(el);
    const held = found.filter((el) => pinned.has(el) || ATTRS.some((a) => el.hasAttribute(a)));
    aside(held, true);
    const values = found.map(read);
    const moving = [...found.keys()].filter((i) => values[i][4] && seen.has(found[i]) && !found[i].hasAttribute(FRESH));
    moving.forEach((i) => found[i].setAttribute(FRESH, ""));
    moving.forEach((i) => (values[i] = read(found[i])));
    aside(held, false);
    moving.forEach((i) => void getComputedStyle(found[i]).color);
    moving.forEach((i) => found[i].removeAttribute(FRESH));
    // every rule is in before any attribute changes, so the sheets are re-indexed once
    const ids = values.map((v, k) => ATTRS.map((attr, i) => {
      const el = found[k], own = pinned.has(el);
      if (!v[i]) {
        if (own && v[i] === "" && slots.get(el)?.[attr]) slot(el, attr, PSEUDO[i], "");
        return v[i] === undefined ? undefined : null;
      }
      return own || churn.get(el) > 8 ? slot(el, attr, PSEUDO[i], v[i]) : rule(attr, PSEUDO[i], v[i]);
    }));
    values.forEach((v, k) => v[5] && ids[k][0] && unvisited(ids[k][0]));
    found.forEach((el, i) => {
      seen.add(el);
      write(el, ids[i]);
    });
    stats.elements += found.length;
    const ms = performance.now() - t0;
    stats.batches++;
    stats.batchMs += ms;
    stats.maxBatchMs = Math.max(stats.maxBatchMs, ms);
  }

  // what is new and on screen is read for this frame; rereads, and a large read's offscreen rest,
  // in slices between frames
  const backlog = new Set();
  let draining = false;
  // nothing runs while the page is hidden
  const idle = (f) => document.hidden ? document.addEventListener("visibilitychange", () => idle(f), { once: true })
    : window.requestIdleCallback ? requestIdleCallback(f, { timeout: 50 }) : setTimeout(f, 16);
  function scan(tops, deep) {
    const found = collect(tops, deep);
    if (found.length <= 200) return apply(found);
    const now = [];
    const [w, h] = [innerWidth, innerHeight];
    for (const el of found) {
      if (seen.has(el)) backlog.add(el);
      else if (found.length <= 1200) now.push(el);
      else {
        const r = el.getBoundingClientRect();
        if ((r.width || r.height) && r.bottom >= 0 && r.top <= h && r.right >= 0 && r.left <= w) now.push(el);
        else backlog.add(el);
      }
    }
    apply(now);
    drain();
  }
  function drain() {
    if (draining || !backlog.size) return;
    draining = true;
    idle(() => {
      draining = false;
      if (stopped) return;
      frame++;
      for (const end = performance.now() + 20; backlog.size && performance.now() < end; ) {
        const chunk = [];
        for (const el of backlog) {
          backlog.delete(el);
          if (el.isConnected && chunk.push(el) === 100) break;
        }
        if (chunk.length) apply(chunk);
      }
      drain();
    });
  }

  // changes gather until the next frame and are recoloured just before it paints
  const pending = new Set(), shallow = new Set();
  let full = false, scheduled = false, lastFull = -Infinity, wait = 0;
  function schedule() {
    if (scheduled || stopped) return;
    scheduled = true;
    requestAnimationFrame(flush);
  }
  function flush() {
    scheduled = false;
    if (!document.documentElement || stopped) return;
    frame++;
    for (const sheet of document.styleSheets) specials(sheet);
    if (focusing) {
      focusing = false;
      if (document.activeElement !== focused) flip(focused, (focused = document.activeElement));
    }
    const t0 = performance.now(), hover = moved.size > 0;
    if (hover) restate();
    // whole-page reads come at most every 300 ms after the first frame
    const since = performance.now() - lastFull;
    const whole = full && (since >= 300 || !stats.firstFrame);
    if (whole) {
      full = false;
      stats.rescans++;
      lastFull = performance.now();
      scan([document.documentElement], true);
    } else if (full) {
      clearTimeout(wait);
      wait = setTimeout(schedule, 300 - since);
    }
    if (!whole) {
      const covered = (el) => {
        for (let up = el.parentElement; up; up = up.parentElement) if (pending.has(up)) return true;
        return false;
      };
      const tops = [...pending].filter((el) => el.isConnected && !covered(el));
      if (tops.length) scan(tops, true);
      const own = [...shallow].filter((el) => el.isConnected && !pending.has(el));
      if (own.length) apply(own);
    }
    if (hover) stats.hovers++, (stats.maxHoverMs = Math.max(stats.maxHoverMs, performance.now() - t0));
    pending.clear();
    shallow.clear();
    if (!stats.firstFrame) {
      stats.firstFrame = performance.now() - stats.start;
      stats.firstBg = [document.documentElement, document.body]
        .map((e) => e && getComputedStyle(e).backgroundColor).filter((c) => c && c !== "rgba(0, 0, 0, 0)").pop()
        ?? "canvas " + getComputedStyle(document.documentElement).colorScheme;
    }
  }
  function queue(el) {
    if (el === document.documentElement || el === document.body) everything();
    else if (el.tagName === "STYLE") el !== style && restyled([el.sheet]);
    else pending.add(el);
    schedule();
  }
  // a sheet added late rereads only what its colour rules select; one it can't read rereads the page
  const painted = /colou?r|background|border|fill|stroke|--/;
  function restyled(sheets, only = () => true) {
    states = null;
    const hit = new Set();
    try {
      const walk = (list) => {
        for (const r of list) {
          if (r.selectorText && painted.test(r.style.cssText) && only(r.selectorText)) {
            let found = [];
            try {
              found = document.querySelectorAll(r.selectorText.replace(/::?(before|after)\b/g, ""));
            } catch {}
            for (const el of found) hit.add(el);
          }
          if (r.cssRules) walk(r.cssRules);
          if (hit.size > 3000) throw 0;
        }
      };
      for (const sheet of sheets) if (sheet) walk(sheet.cssRules);
    } catch {
      return everything();
    }
    for (const el of hit) pending.add(el);
    schedule();
  }
  // a class on the root or body reaches the whole page, so only rules naming a changed class are reread
  function reclassed(el, old) {
    const was = new Set((old ?? "").split(/\s+/).filter(Boolean));
    const changed = [...el.classList].filter((c) => !was.delete(c)).concat([...was]);
    if (changed.length) restyled([...document.styleSheets], (selector) => changed.some((c) => selector.includes("." + c)));
  }
  function everything() {
    full = true;
    schedule();
  }

  // :hover, :focus and :active flip along two branches of ancestors. what the site's state rules
  // select there is reread; with a sheet it can't read, the four nearest the pointer or focus are too
  const moved = new Set(), leaves = new Set();
  let lit = new Set(), states = null, hovered = null, focused = null, focusing = false;
  function flip(from, to) {
    const chain = (e) => {
      const out = [];
      for (; e; e = e.parentElement) out.push(e);
      return out;
    };
    const [was, now] = [chain(from), chain(to)];
    while (was.length && was.at(-1) === now.at(-1)) was.pop(), now.pop();
    for (const branch of [was, now]) branch.forEach((e, i) => (moved.add(e), i < 4 && leaves.add(e)));
    schedule();
  }
  function stateRules() {
    if (states) return states;
    const t0 = performance.now();
    const own = [], deep = [], probe = document.createDocumentFragment();
    let opaque = false;
    const walk = (list) => {
      for (const r of list) {
        if (r.selectorText && /:(hover|focus|active)/.test(r.selectorText) && painted.test(r.style.cssText)) {
          const selector = r.selectorText.replace(/::?(before|after)\b/g, "");
          try {
            probe.querySelector(selector);
            own.push(selector);
            if (/:(hover|focus|active)[^\s>+~,]*[\s>+~]+[^,]/.test(selector)) deep.push(selector);
          } catch {}
        }
        if (r.cssRules) walk(r.cssRules);
      }
    };
    for (const sheet of document.styleSheets) {
      try {
        if (sheet.ownerNode !== style) walk(sheet.cssRules);
      } catch {
        opaque = true;
      }
    }
    stats.states++;
    stats.maxStateMs = Math.max(stats.maxStateMs, performance.now() - t0);
    return (states = { own: own.join(", "), deep: deep.join(", "), opaque });
  }
  function restate() {
    const { own, deep, opaque } = stateRules();
    const next = new Set();
    if (own) for (const el of [...lit, ...moved]) if (el.isConnected && el.matches(own)) next.add(el);
    if (deep) {
      for (const el of moved) if (el.isConnected && !moved.has(el.parentElement)) for (const hit of el.querySelectorAll(deep)) next.add(hit);
    }
    for (const el of [...lit, ...next, ...(opaque ? leaves : [])]) {
      if (el.isConnected && el !== document.documentElement && el !== document.body) shallow.add(el);
    }
    moved.clear();
    leaves.clear();
    lit = next;
  }
  document.addEventListener("pointerover", (e) => flip(hovered, (hovered = e.target)), true);
  document.addEventListener("pointerout", (e) => e.relatedTarget || flip(hovered, (hovered = null)), true);
  for (const type of ["pointerdown", "pointerup"]) document.addEventListener(type, (e) => flip(null, e.target), true);
  for (const type of ["focusin", "focusout"]) document.addEventListener(type, () => ((focusing = true), schedule()), true);

  const watching = { childList: true, subtree: true, attributes: true, attributeOldValue: true, attributeFilter: ["class", "style", ...ATTRS] };
  // an inline style's colour declarations; a custom property restyles the subtree that reads it
  const colours = (text) => (text ?? "").split(";").filter((d) => /^\s*(--|[\w-]*colou?r\s*:|background(-image)?\s*:|border[\w-]*\s*:|fill|stroke)/.test(d)).join(";");
  const observer = new MutationObserver((records) => {
    const t0 = performance.now();
    stats.records += records.length;
    for (const r of records) {
      if (r.type === "childList") {
        for (const node of r.addedNodes) if (node.nodeType === 1) queue(node);
        if (r.target.tagName === "STYLE" && r.target !== style) restyled([r.target.sheet]);
        if (!style.isConnected && document.documentElement) connect();
      } else if (ATTRS.includes(r.attributeName)) {
        const el = r.target, a = r.attributeName;
        if (given.get(el)?.[ATTRS.indexOf(a)] && el.getAttribute(a) === null && !el.hasAttribute(a + "-was")) pin(el);
      } else if (r.target.nodeType === 1) {
        // a class can restyle the whole subtree; an inline style restyles only its element and what inherits
        if (r.attributeName === "style") {
          const [was, now] = [colours(r.oldValue), colours(r.target.getAttribute("style"))];
          if (was !== now && /--/.test(was + now)) queue(r.target);
          else if (was !== now) shallow.add(r.target), schedule();
        } else if (stats.firstFrame && (r.target === document.documentElement || r.target === document.body)) {
          reclassed(r.target, r.oldValue);
        } else queue(r.target);
      }
    }
    // a page that changes while hidden queues no more than a whole-page read
    if (pending.size + shallow.size > 3000) pending.clear(), shallow.clear(), (full = true);
    stats.observerMs += performance.now() - t0;
  });

  // a sheet that loads before the first frame is read by that frame; an image is checked for a glyph once it loads
  document.addEventListener("load", (e) => {
    if (stopped) return;
    if (e.target.tagName === "IMG") shallow.add(e.target), schedule();
    else if (stats.firstFrame && e.target instanceof HTMLLinkElement && e.target.rel.includes("stylesheet")) restyled([e.target.sheet]);
  }, true);
  // shadow trees attached while parsing, after their host was read
  const sweep = () => {
    if (stopped) return;
    for (const el of document.querySelectorAll("*")) if (el.shadowRoot && !roots.has(el.shadowRoot)) queue(el);
  };
  document.addEventListener("DOMContentLoaded", () => {
    stats.ready = performance.now() - stats.start;
    sweep();
  });
  window.addEventListener("load", sweep);

  // a page whose CSP refuses inline styles gets no sheet from `style`, so the document adopts the shared one
  function connect() {
    document.documentElement.append(style);
    style.textContent = [still, ...texts].join("\n");
    if (!style.sheet) adopt(document);
  }
  // takes every recolouring off the page
  function stop() {
    stopped = true;
    observer.disconnect();
    style.remove();
    shared.replaceSync("");
    backlog.clear();
    const tags = [...ATTRS, FRESH, HOLD];
    for (const el of document.querySelectorAll(tags.map((t) => `[${t}]`).join(","))) tags.forEach((t) => el.removeAttribute(t));
    delete window.__artemisRecolour;
  }
  shared.insertRule(still);
  observer.observe(document, watching);
  if (document.documentElement) {
    connect();
    scan([document.documentElement], true);
  }
  schedule();
})();
