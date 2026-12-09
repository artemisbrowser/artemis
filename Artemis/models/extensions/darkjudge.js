// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// Dark by filtering: marks a page whose ground is mostly dark artemis-dark=off, which the filter leaves alone, and
// each large region against the page's grain artemis-dark-flip: dark or pictured on a light page, light on a dark one
(() => {
  if (window !== top || window.__artemisJudge) return;
  const ROOT = "artemis-dark", FLIP = "artemis-dark-flip";
  const stats = (window.__artemisJudge = { judged: 0, ms: 0, maxMs: 0, dark: 0, light: 0, flips: 0, state: "" });
  // a mid tone stays mid under the filter, so it votes neither way
  const DARK = 0.4, LIGHT = 0.55;
  const pen = Object.assign(document.createElement("canvas"), { width: 4, height: 4 }).getContext("2d", { willReadFrequently: true });

  // 0 black … 1 white, for a colour at least half opaque
  function luma(text) {
    let m = /rgba?\(([\d.]+), ([\d.]+), ([\d.]+)(?:, ([\d.]+))?\)/.exec(text);
    if (!m && text && !/^(transparent|none)$/.test(text)) {
      pen.fillStyle = "#010203";
      pen.fillStyle = text;
      const v = pen.fillStyle;
      m = v[0] === "#" && v !== "#010203" ? [v, ...[1, 3, 5].map((i) => parseInt(v.slice(i, i + 2), 16))] : /rgba?\(([\d.]+), ([\d.]+), ([\d.]+)(?:, ([\d.]+))?\)/.exec(v);
    }
    if (!m || (m[4] !== undefined && +m[4] < 0.5)) return null;
    return (0.2126 * m[1] + 0.7152 * m[2] + 0.0722 * m[3]) / 255;
  }
  // a picture's mean lightness, null where it is clear or cross-origin
  function pixels(el) {
    try {
      pen.clearRect(0, 0, 4, 4);
      pen.drawImage(el, 0, 0, 4, 4);
      const d = pen.getImageData(0, 0, 4, 4).data;
      let sum = 0, n = 0;
      for (let i = 0; i < d.length; i += 4) if (d[i + 3] > 200) (sum += (0.2126 * d[i] + 0.7152 * d[i + 1] + 0.0722 * d[i + 2]) / 255), n++;
      return n >= 8 ? sum / n : null;
    } catch {
      return null;
    }
  }
  const large = (el) => {
    const r = el.getBoundingClientRect();
    return r.width * r.height >= innerWidth * innerHeight * 0.04 && r.width >= 120;
  };
  // [lightness or null, whether it is a picture] of what `el` paints itself, null when it paints nothing
  function paint(el) {
    if (/^(IMG|VIDEO|CANVAS)$/.test(el.tagName)) return large(el) ? [pixels(el), true] : null;
    const cs = getComputedStyle(el);
    if (/url\(/.test(cs.backgroundImage)) {
      if (large(el)) return [null, true];
    } else if (cs.backgroundImage !== "none") {
      const stops = (cs.backgroundImage.match(/rgba?\([^)]*\)/g) ?? []).map(luma).filter((l) => l !== null);
      if (stops.length) return [stops.reduce((a, b) => a + b) / stops.length, false];
    }
    const l = luma(cs.backgroundColor);
    return l === null ? null : [l, false];
  }
  // [lightness, the element painting it, whether it is a picture] under a point; a picture that can't be read
  // takes the lightness of the ground behind it
  function ground(x, y) {
    let picture = null;
    for (let e = document.elementFromPoint(x, y); e && e !== document.documentElement; e = e.parentElement) {
      const p = paint(e);
      if (p && p[0] !== null) return picture ? [p[0], picture, true] : [p[0], e, p[1]];
      if (p) picture ||= e;
    }
    // the canvas takes the root's background, else the body's, else the colour scheme the page asked for
    for (const e of [document.documentElement, document.body]) {
      const l = e && luma(getComputedStyle(e).backgroundColor);
      if (l !== null && l !== undefined) return [l, picture, !!picture];
    }
    const scheme = getComputedStyle(document.documentElement).colorScheme;
    return [/dark/.test(scheme) && (!/light/.test(scheme) || matchMedia("(prefers-color-scheme: dark)").matches) ? 0 : 1, picture, !!picture];
  }

  const flipped = new Set();
  function judge() {
    if (!document.body) return requestAnimationFrame(judge);
    const t0 = performance.now(), [W, H] = [innerWidth, innerHeight];
    const darks = new Set(), lights = new Set(), pictures = new Set(), points = [];
    let dark = 0, light = 0, baseDark = 0, baseLight = 0;
    for (const y of [24, H / 6, H / 3, H / 2, (2 * H) / 3, (5 * H) / 6, H - 24]) {
      for (const x of [W / 10, (3 * W) / 10, W / 2, (7 * W) / 10, (9 * W) / 10]) {
        const [l, el, picture] = ground(x, y);
        // an image is shown as it is already; a large background picture is turned back with what it holds
        if (picture && !/^(IMG|VIDEO|CANVAS)$/.test(el.tagName)) pictures.add(el);
        if (el && !picture) points.push([l, el]);
        const base = !picture && (!el || el === document.body);
        if (l < DARK) dark++, base && baseDark++, el && !picture && darks.add(el);
        else if (l >= LIGHT) light++, base && baseLight++, el && !picture && lights.add(el);
      }
    }
    // where the page's own ground shows at enough points, it decides, and the regions over it are flipped to match
    const off = baseDark + baseLight >= 3 ? baseDark > baseLight : dark > light;
    const state = off ? "off" : "on";
    const root = document.documentElement;
    if (root.getAttribute(ROOT) !== state) root.setAttribute(ROOT, state), flipped.forEach((el) => el.removeAttribute(FLIP)), flipped.clear();
    // against the grain: what the filter would get wrong, where no more of its points go with the page than against it
    const against = (el) => {
      if (el === document.body || !el.isConnected || !large(el)) return false;
      const p = paint(el);
      if (!p || !(off ? !p[1] && p[0] >= LIGHT : p[1] || p[0] < DARK)) return false;
      let mine = 0, theirs = 0;
      for (const [l, g] of points) {
        if (el.contains(g) && (l < DARK || l >= LIGHT)) (l < DARK) === off ? theirs++ : mine++;
      }
      return theirs <= mine;
    };
    for (const el of flipped) if (!against(el)) flipped.delete(el), el.removeAttribute(FLIP);
    for (const el of off ? lights : [...darks, ...pictures]) {
      if (flipped.has(el) || [...flipped].some((f) => f.contains(el)) || !against(el)) continue;
      for (const inner of flipped) if (el.contains(inner)) flipped.delete(inner), inner.removeAttribute(FLIP);
      flipped.add(el);
      el.setAttribute(FLIP, "");
    }
    const ms = performance.now() - t0;
    Object.assign(stats, { judged: stats.judged + 1, ms: stats.ms + ms, maxMs: Math.max(stats.maxMs, ms), dark, light, flips: flipped.size, state });
  }
  // a theme switch on the root or body is judged before the frame it changes; anything else at most every 300 ms
  let timer = 0;
  const now = () => requestAnimationFrame(judge);
  const soon = () => (timer ||= setTimeout(() => ((timer = 0), now()), 300));
  new MutationObserver((records) => {
    for (const r of records) {
      if (r.type === "attributes" && (r.target === document.documentElement || r.target === document.body)) return now();
    }
    soon();
  }).observe(document, { attributes: true, childList: true, subtree: true, attributeFilter: ["class", "style", "data-theme", "data-color-mode", "data-mode", "theme", "dark"] });
  matchMedia("(prefers-color-scheme: dark)").addEventListener("change", now);
  for (const type of ["DOMContentLoaded", "load", "pageshow", "popstate", "hashchange", "visibilitychange"]) window.addEventListener(type, now);
  document.addEventListener("load", (e) => e.target instanceof HTMLLinkElement && now(), true);
  addEventListener("scroll", soon, { passive: true });
  now();
})();
