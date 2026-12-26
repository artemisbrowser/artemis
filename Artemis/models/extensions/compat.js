// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// Artemis compatibility layer — injected at install by ExtensionCompat.
(() => {
  "use strict";
  let api = globalThis.browser ?? globalThis.chrome;
  // taken now: sandboxes (LavaMoat) later make reading an undeclared global throw
  const { URL, location, navigator } = globalThis;
  // a main-world script shares the web page's global: its `chrome` and `browser` are the page's, never an extension's
  let pageWorld = true;
  try { pageWorld = !!location && !/-extension:$/.test(location.protocol) && !globalThis.browser?.runtime?.id; } catch (e) {}
  // extension pages, backgrounds and content scripts get Symbol.dispose and Symbol.asyncDispose before their code
  // runs, registered, so every frame of the extension shares them; a web page's own Symbol is never touched
  if (!pageWorld) for (const name of ["dispose", "asyncDispose"]) {
    try { if (typeof Symbol[name] !== "symbol") Object.defineProperty(Symbol, name, { value: Symbol.for(`Symbol.${name}`) }); } catch (e) {}
  }
  // there the shim patches a stand-in of its own, never the page's objects, once per page
  if (pageWorld && api) api = Object.hasOwn(globalThis, "__artemisKept") ? null : {};
  if (!api || api.__artemisCompat) return;
  // WebKit's API prototypes are rebuilt once their last object is collected, losing any
  // patch on them; whatever the shim patches stays reachable from here
  const kept = [];
  try { Object.defineProperty(globalThis, "__artemisKept", { value: kept }); } catch (e) {}
  const keep = (object) => { kept.push(object); return object; };
  // an extension page framed in a site runs in the site's process, where WebKit kills the page over
  // any call to these namespaces: their methods fail there, and the rest stays as WebKit has it
  if (/-extension:$/.test(globalThis.location?.protocol || "")
      && Array.from(globalThis.location.ancestorOrigins || []).some((origin) => !/-extension:/.test(origin))) {
    const harmless = new Set(["getBadgeBackgroundColor", "setBadgeBackgroundColor", "isRegexSupported"]);
    const failing = (namespace, name) => (...args) => {
      const error = new Error(`${namespace}.${name} is not available to an extension page framed in a website`);
      if (name === "connect") throw error;
      const callback = args.findLast((arg) => typeof arg === "function");
      if (callback) queueMicrotask(() => callback());
      // menus.create answers with the item's id at once
      if (name === "create" && /menus$/i.test(namespace)) return args[0]?.id ?? 1;
      return callback ? undefined : Promise.reject(error);
    };
    const NativeError = Error;
    for (const global of ["chrome", "browser"]) {
      const root = globalThis[global];
      if (!root) continue;
      let view = Object.create(root);
      for (const namespace of ["action", "alarms", "browserAction", "commands", "contextMenus", "cookies",
        "declarativeNetRequest", "menus", "pageAction", "scripting", "tabs", "webNavigation", "windows"]) {
        const real = root[namespace];
        if (!real) continue;
        const proto = Object.getPrototypeOf(real), methods = {};
        for (const name of [...Object.getOwnPropertyNames(real), ...Object.getOwnPropertyNames(proto)]) {
          if (name === "constructor" || typeof real[name] !== "function") continue;
          const value = harmless.has(name) ? real[name].bind(real) : failing(namespace, name);
          methods[name] = { value, writable: true, enumerable: true, configurable: true };
        }
        // WebKit answers a few names itself whatever the prototype holds, so scripts read them from the view
        if (proto !== Object.prototype) Object.defineProperties(keep(proto), methods);
        Object.defineProperty(view, namespace, { value: Object.create(real, methods), enumerable: true, configurable: true });
      }
      // WebKit reads these globals to deliver events, with no script on the stack, and needs its own object
      Object.defineProperty(globalThis, global, {
        get: () => (String(new NativeError().stack).includes("\n") ? view : root),
        set: (next) => { view = next; }, enumerable: true, configurable: true,
      });
    }
    return;
  }
  // never let the shim itself be the thing that breaks an extension: a
  // throw here would abort this injection before the extension's own code
  // ran. every step below is individually guarded, and the whole body is
  // wrapped at the end
  try {
    Object.defineProperty(api, "__artemisCompat", { value: 1, enumerable: false });
  } catch (e) {
    try { api.__artemisCompat = 1; } catch (e2) { /* read-only api object */ }
  }

  // WebKit delivers events through the context's own `browser` (else `chrome`) global: neither takes a foreign
  // object (an old webextension-polyfill); a page's takes `browser = chrome` and stays configurable for its later
  // scripts' own (`const chrome = browser`); a worker's stays native, as the view there gets no events
  let view = null;
  let adopted = false;
  const worker = typeof importScripts === "function";
  if (!pageWorld) for (const name of ["chrome", "browser"]) {
    try {
      const value = globalThis[name];
      if (value) Object.defineProperty(globalThis, name, {
        get: () => ((name === "chrome" || adopted) && view) || value,
        set: (next) => { if (name === "browser" && !worker && view && next === view) adopted = true; },
        enumerable: true, configurable: !worker,
      });
    } catch (e) {}
  }
  // a worker's own fill may redefine a pinned global (SingleFile): the call returns, changing nothing
  if (worker) for (const owner of [Object, Reflect]) {
    const define = owner.defineProperty;
    owner.defineProperty = function (target, key, descriptor) {
      if (target === globalThis && (key === "chrome" || key === "browser")) return owner === Object ? target : true;
      return define.call(this, target, key, descriptor);
    };
  }

  try {

  // === 1. detached-method fix (the big generic one) =====================
  // WebKit's runtime returns `undefined` from tabs.query / windows.getAll
  // (and friends) when the method is called detached from its namespace —
  // `const q = browser.tabs.query; q({})`. That's precisely what
  // webextension-polyfill and every hand-rolled promisify wrapper does, so
  // extensions get `undefined` where they expect an array and die on
  // `.filter`/destructuring. Rebinding each function to its owner makes a
  // detached reference behave exactly like an attached call.
  // The methods live on each namespace's PROTOTYPE (only events and
  // constants are own properties), so walking own properties alone finds
  // nothing to fix. Walk the prototype chain and shadow each method with a
  // bound own property.
  const objectProto = Object.prototype;
  const keysOf = (obj) => {
    const keys = new Set();
    let cursor = obj;
    while (cursor && cursor !== objectProto) {
      try { Object.getOwnPropertyNames(cursor).forEach((k) => keys.add(k)); } catch (e) {}
      cursor = Object.getPrototypeOf(cursor);
    }
    return keys;
  };
  const skipKeys = new Set(["constructor", "lastError", "__artemisCompat", "__proto__"]);
  // Chrome ignores a listener that isn't a function and can say whether an event has any
  const soften = (event) => {
    const { addListener, removeListener, hasListener } = event;
    const live = new Set();
    try {
      event.addListener = (fn, ...rest) => {
        if (typeof fn !== "function") return;
        live.add(fn);
        return addListener(fn, ...rest);
      };
      event.removeListener = (fn) => { if (typeof fn === "function") { live.delete(fn); removeListener(fn); } };
      if (typeof hasListener === "function") event.hasListener = (fn) => typeof fn === "function" && hasListener(fn);
      if (typeof event.hasListeners !== "function") event.hasListeners = () => live.size > 0;
    } catch (e) {}
  };
  const bindAll = (obj, depth, seen) => {
    if (!obj || depth > 3 || seen.has(obj)) return;
    seen.add(obj);
    keep(obj);  // a collected namespace or event comes back without its patches
    for (const key of keysOf(obj)) {
      if (skipKeys.has(key)) continue;
      let value;
      try { value = obj[key]; } catch (e) { continue; }
      if (typeof value === "function") {
        try { obj[key] = value.bind(obj); } catch (e) { /* frozen — leave it */ }
      } else if (value && typeof value === "object") {
        bindAll(value, depth + 1, seen);
      }
    }
    if (typeof obj.addListener === "function" && typeof obj.removeListener === "function") soften(obj);
  };
  bindAll(api, 0, new Set());

  // A namespace WebKit has rebuilt after collection would lose the shadowing above;
  // bindAll keeps every object it touches, and these pins re-resolve the live
  // instance where defineProperty on a namespace still holds.
  // namespace -> (event name, event) => the listener methods extensions see.
  // copied onto each live event object (WebKit ignores defineProperty on a
  // namespace, so pinning can't carry them), and reapplied by the pins where they hold
  const eventHooks = new Map();
  const hookedEvents = new WeakMap();
  const hookEvents = (namespace, hook) => {
    eventHooks.set(namespace, hook);
    const target = api[namespace];
    if (!target) return;
    for (const name of Object.keys(target)) {
      const event = target[name];
      if (event && typeof event === "object" && !hookedEvents.has(event)) {
        const methods = hook(name, event);
        if (methods) Object.assign(event, methods);
        hookedEvents.set(event, event);
      }
    }
  };
  // an event's listener methods that run each listener only when `admit(args)`, which may edit them, holds
  const admitting = (event, admit) => {
    const { addListener, removeListener, hasListener } = event;
    const wrapped = new WeakMap();
    const wrap = (fn) => {
      if (typeof fn !== "function") return fn;
      if (!wrapped.has(fn)) wrapped.set(fn, function (...args) {
        return admit(args) ? fn.apply(this, args) : undefined;
      });
      return wrapped.get(fn);
    };
    return {
      addListener: (fn, ...rest) => addListener.call(event, wrap(fn), ...rest),
      removeListener: (fn) => removeListener.call(event, wrapped.get(fn) || fn),
      hasListener: (fn) => hasListener.call(event, wrapped.get(fn) || fn),
    };
  };
  const boundCache = new WeakMap();  // instance -> Map(prop -> bound fn)
  // runtime.lastError reads this while a shim callback runs, as in WebKit's own callbacks
  let failing = null;
  const REAL = Symbol("real namespace");
  const stabilizeNamespaces = () => {
    for (const key of keysOf(api)) {
      if (skipKeys.has(key)) continue;
      let value;
      try { value = api[key]; } catch (e) { continue; }
      if (!value || typeof value !== "object") continue;
      let desc = null, cursor = api;
      while (cursor && !(desc = Object.getOwnPropertyDescriptor(cursor, key))) {
        cursor = Object.getPrototypeOf(cursor);
      }
      const getter = desc && desc.get;
      const fresh = getter
        ? () => { try { return getter.call(api) ?? value; } catch (e) { return value; } }
        : () => value;
      // anything written through the proxy (our API fills, an extension's
      // own wrappers) lives in this overlay, so a later instance swap
      // can't silently un-fill detectLanguage & co.
      const overlay = new Map();
      // a property defined on the view (1Password's frozen logger) lands on the proxy's own target
      const defined = (target, prop) => Object.prototype.hasOwnProperty.call(target, prop);
      const handler = {
        get(_, prop) {
          if (failing && key === "runtime" && prop === "lastError") return failing;
          if (prop === REAL) return fresh();
          if (defined(_, prop)) return _[prop];
          if (overlay.has(prop)) return overlay.get(prop);
          const target = fresh();
          let v;
          try { v = target[prop]; } catch (e) { return undefined; }
          if (typeof v !== "function") {
            const hook = v && typeof v === "object" && eventHooks.get(key);
            if (!hook) return v;
            if (!hookedEvents.has(v)) {
              const methods = hook(prop, v);
              if (methods) Object.assign(v, methods);
              hookedEvents.set(v, v);
            }
            return v;
          }
          let perTarget = boundCache.get(target);
          if (!perTarget) { perTarget = new Map(); boundCache.set(target, perTarget); }
          let bound = perTarget.get(prop);
          if (!bound) { bound = v.bind(target); perTarget.set(prop, bound); }
          return bound;
        },
        set(_, prop, v) {
          overlay.set(prop, v);
          try { fresh()[prop] = v; } catch (e) {}
          return true;
        },
        has(_, prop) {
          if (overlay.has(prop) || defined(_, prop)) return true;
          try { return prop in fresh(); } catch (e) { return false; }
        },
        // every member is own and enumerable, as in Chrome, so `{ ...chrome.alarms }` copies
        // events WebKit keeps hidden and methods it keeps on the prototype
        ownKeys(_) {
          const keys = new Set([...Reflect.ownKeys(_), ...overlay.keys()]);
          try { for (const k of Reflect.ownKeys(fresh())) keys.add(k); } catch (e) {}
          try { for (const k of keysOf(fresh())) if (k !== "constructor") keys.add(k); } catch (e) {}
          return [...keys];
        },
        getOwnPropertyDescriptor(_, prop) {
          if (defined(_, prop)) return Object.getOwnPropertyDescriptor(_, prop);
          if (overlay.has(prop)) {
            return { value: overlay.get(prop), writable: true,
                     enumerable: true, configurable: true };
          }
          try {
            const target = fresh();
            const d = Object.getOwnPropertyDescriptor(target, prop);
            if (d) { d.configurable = true; d.enumerable = true; return d; }
            if (prop === "constructor" || !(prop in target) || prop in objectProto) return undefined;
            return { value: handler.get(_, prop), writable: true, enumerable: true, configurable: true };
          } catch (e) { return undefined; }
        },
      };
      views.set(key, new Proxy({}, handler));
    }
  };
  // WebKit's namespaces are read-only and ignore defineProperty, so the shim patches these
  // views of them: `chrome` and the shim read the views, `browser` stays WebKit's for delivery
  const views = new Map();
  try {
    stabilizeNamespaces();
    const real = api;
    view = api = new Proxy({}, {
      get: (_, key) => (views.has(key) ? views.get(key) : real[key]),
      set: (_, key, value) => { views.set(key, value); try { real[key] = value; } catch (e) {} return true; },
      defineProperty: (_, key, d) => {
        if (d.configurable === false) return false;
        if ("value" in d) views.set(key, d.value); else views.delete(key);
        try { Object.defineProperty(real, key, d); } catch (e) {}
        return true;
      },
      deleteProperty: (_, key) => { views.delete(key); try { delete real[key]; } catch (e) {} return true; },
      has: (_, key) => views.has(key) || key in real,
      ownKeys: () => [...new Set([...Reflect.ownKeys(real), ...views.keys()])],
      getOwnPropertyDescriptor: (_, key) => {
        if (views.has(key)) return { value: views.get(key), writable: true, enumerable: true, configurable: true };
        const d = Object.getOwnPropertyDescriptor(real, key);
        if (d) d.configurable = true;
        return d;
      },
    });
  } catch (e) {}

  // === 2. missing-API fills ============================================
  // chrome.i18n.detectLanguage isn't implemented by WebKit. Report "not
  // reliable" rather than guessing a language: every caller we've seen
  // treats that as "unknown" and moves on, which is the honest answer.
  api.i18n = api.i18n || {};
  if (!api.i18n.detectLanguage) {
    api.i18n.detectLanguage = (text, cb) => {
      const result = { isReliable: false, languages: [] };
      if (typeof cb === "function") { cb(result); return; }
      return Promise.resolve(result);
    };
  }

  // chrome.action.setBadgeTextColor (Chrome 110+) isn't implemented by
  // WebKit. It's purely cosmetic, but calling a missing method throws —
  // and when that happens inside an extension's reactive startup chain it
  // takes the whole extension down with it (this exact call was killing
  // Surfshark's init from its badge code). Accept and ignore.
  if (api.action && typeof api.action.setBadgeTextColor !== "function") {
    api.action.setBadgeTextColor = (details, cb) => {
      if (typeof cb === "function") { cb(); return; }
      return Promise.resolve();
    };
  }

  // WebKit rejects an icon given as both pixels and a path; Chrome draws the pixels (Violentmonkey)
  for (const action of [api.action, api.browserAction]) {
    const setIcon = action && action.setIcon;
    if (typeof setIcon !== "function") continue;
    action.setIcon = (details, ...rest) => {
      if (details && details.imageData && details.path) {
        details = Object.assign({}, details);
        delete details.path;
      }
      return setIcon(details, ...rest);
    };
  }

  // WebKit keeps requestIdleCallback behind an off-by-default flag; Chrome's workers have none, and code
  // that finds one there assumes a window (Scribe binds it to `window`)
  if (!worker && typeof globalThis.requestIdleCallback !== "function" && typeof setTimeout === "function") {
    globalThis.requestIdleCallback = (callback) => setTimeout(() => {
      const start = Date.now();
      callback({ didTimeout: false, timeRemaining: () => Math.max(0, 50 - (Date.now() - start)) });
    }, 1);
    globalThis.cancelIdleCallback = (id) => clearTimeout(id);
  }

  // Chrome takes a callback after the alarm info, or returns a promise; WebKit reads a third
  // argument as a bad info, and returns nothing
  if (api.alarms && typeof api.alarms.create === "function") {
    const create = api.alarms.create;
    api.alarms.create = (...args) => {
      const cb = typeof args[args.length - 1] === "function" ? args.pop() : null;
      const created = create.apply(api.alarms, args);
      if (!cb) return Promise.resolve(created);
      Promise.resolve(created).then(() => cb(), () => cb());
    };
  }

  if (api.storage && !api.storage.AccessLevel) {
    api.storage.AccessLevel = { TRUSTED_CONTEXTS: "TRUSTED_CONTEXTS", TRUSTED_AND_UNTRUSTED_CONTEXTS: "TRUSTED_AND_UNTRUSTED_CONTEXTS" };
  }

  // Chrome answers `undefined` for an alarm that isn't set, where WebKit answers null
  if (api.alarms && typeof api.alarms.get === "function") {
    const get = api.alarms.get;
    api.alarms.get = (...args) => {
      const cb = typeof args[args.length - 1] === "function" ? args.pop() : null;
      const found = Promise.resolve(get.apply(api.alarms, args)).then((alarm) => alarm ?? undefined);
      if (!cb) return found;
      found.then(cb, () => cb());
    };
  }

  // WebKit delivers nothing, and reports no error, to a target naming both a documentId and a frameId
  if (api.tabs) for (const [name, at] of [["sendMessage", 1], ["connect", 0]]) {
    const original = api.tabs[name];
    if (typeof original !== "function") continue;
    api.tabs[name] = (tabId, ...rest) => {
      const options = rest[at];
      if (options && typeof options === "object" && options.documentId !== undefined && "frameId" in options) {
        const { frameId, ...byDocument } = options;
        rest[at] = byDocument;
      }
      return original.call(api.tabs, tabId, ...rest);
    };
  }

  // Chrome answers an empty message name with ""; WebKit throws
  if (api.i18n && typeof api.i18n.getMessage === "function") {
    const getMessage = api.i18n.getMessage;
    api.i18n.getMessage = (name, ...rest) => name === "" ? "" : getMessage(name, ...rest);
  }

  const NATIVE_ID = "app.artemis.compat";

  // the app turns verbose RPC tracing on only for ARTEMIS_DIAG runs;
  // errors and auth steps are always reported regardless
  let traceRPC = false;

  // === diagnostics ======================================================
  // WebKit surfaces only a truncated prefix of an extension's console
  // errors (mobx's "uncaught error in Reaction[…]" arrives without the
  // error it is reporting), which makes real breakage unreadable. Forward
  // them to the app: extension pages can reach native directly, content
  // scripts relay through the background (which forwards below).
  // a report may never leave an unobserved promise and may never travel
  // through the traced sendMessage below: either feeds the listeners that
  // call report, and one failed report then becomes 2ⁿ per round-trip
  const report = (() => {
    const BUDGET = 200;
    const sendNative = api.runtime?.sendNativeMessage?.bind(api.runtime);
    const sendRelay = api.runtime?.sendMessage?.bind(api.runtime);
    let spent = 0, previous = null;
    return (level, text) => {
      const body = String(text).slice(0, 900);
      if (spent >= BUDGET || body === previous) return;
      previous = body; spent += 1;
      const payload = { artemisCompat: "log", level, text: body };
      try {
        const pending = sendNative ? sendNative(NATIVE_ID, payload)
          : sendRelay ? sendRelay({ __artemisCompatLog: payload }) : null;
        pending?.then?.(null, () => {});
      } catch (e) {}
    };
  })();
  const describe = (value) => {
    if (!value || typeof value !== "object") return String(value);
    // JSC's stack leaves out the message
    if (value.stack || value.message) return [value.message, value.stack].filter(Boolean).join("\n");
    let json = "";
    try { json = JSON.stringify(value); } catch (e) {}
    return json && json !== "{}" ? json : Object.prototype.toString.call(value) + " " + String(value);
  };
  const nativeError = console.error;
  console.error = function (...args) {
    try { report("error", args.map(describe).join(" ")); } catch (e) {}
    return nativeError.apply(console, args);
  };
  // a content world hears every error the page has, a page Error cloned into this world, and its own muted
  // ("Script error.", no file, no value): it relays only a rejection of a promise made in this world
  const content = typeof location === "object" && !String(location.href).startsWith(api.runtime?.getURL?.("") || "\0");
  const ownRealm = (value) => {
    for (let proto = value; proto; proto = Object.getPrototypeOf(proto)) if (proto === Object.prototype) return true;
    return false;
  };
  globalThis.addEventListener?.("unhandledrejection", (event) => {
    if (event && (!content || ownRealm(event.promise))) report("rejection", describe(event.reason));
  });
  if (!content) globalThis.addEventListener?.("error", (event) => {
    report("uncaught", [event?.message, event?.error?.stack].filter(Boolean).join("\n") || "?");
  });

  // WebKit's storage set() refuses an items object whose prototype isn't Object's
  // (Object.create(null), a class instance); Chrome stores its own enumerable keys.
  // patched on the shared prototype too: sandboxes (LavaMoat) reach the method there
  if (api.storage) {
    const plain = (items) => items && typeof items === "object"
      && Object.getPrototypeOf(items) !== Object.prototype ? Object.assign({}, items) : items;
    const wrapped = new WeakSet();
    const wrap = (set) => {
      const fixed = function (items, ...rest) { return set.call(this, plain(items), ...rest); };
      wrapped.add(fixed);
      return fixed;
    };
    for (const name of ["local", "sync", "session", "managed"]) {
      const area = api.storage[name];
      if (!area || typeof area.set !== "function") continue;
      const proto = Object.getPrototypeOf(area);
      if (proto && typeof proto.set === "function" && !wrapped.has(proto.set)) {
        try {
          Object.defineProperty(keep(proto), "set", { value: wrap(proto.set), writable: true, configurable: true });
        } catch (e) {}
      }
      if (Object.prototype.hasOwnProperty.call(area, "set") && !wrapped.has(area.set)) {
        const own = area.set;
        area.set = (items, ...rest) => own.call(area, plain(items), ...rest);
      }
    }
  }

  // Chrome tells a context without storage.session (a content script) nothing of its changes
  if (api.storage && !api.storage.session) {
    hookEvents("storage", (name, event) => (name === "onChanged" && typeof event.addListener === "function"
      ? admitting(event, (args) => args[1] !== "session") : null));
  }

  // === sendMessage failures ===============================================
  // reported, since an extension's own RPC layer may swallow them; a message
  // to another extension, unreachable here, fails asynchronously as in Chrome
  if (api.runtime && typeof api.runtime.sendMessage === "function") {
    const send = api.runtime.sendMessage;
    const outgoing = (args) => {
      const from = location ? " from " + String(location.href).slice(0, 120) : "";
      try { return JSON.stringify(args[0]).slice(0, 200) + from; } catch (e) { return "?" + from; }
    };
    const unreachable = "Could not establish connection. Receiving end does not exist.";
    const elsewhere = (error) => /cross-extension messaging/.test(String(error && error.message));
    api.runtime.sendMessage = function (...args) {
      let result;
      const callback = args[args.length - 1];
      if (typeof callback === "function") {
        args[args.length - 1] = function (...reply) {
          if (!elsewhere(api.runtime.lastError)) return callback.apply(this, reply);
          failing = { message: unreachable };
          try { return callback(); } finally { failing = null; }
        };
      }
      try {
        result = send.apply(api.runtime, args);
      } catch (e) {
        report("rpc", "sendMessage threw for " + outgoing(args) + ": " + e.message);
        if (!elsewhere(e)) throw e;
        if (typeof callback !== "function") return Promise.reject(new Error(unreachable));
        Promise.resolve().then(() => {
          failing = { message: unreachable };
          try { callback(); } finally { failing = null; }
        });
        return;
      }
      if (result && typeof result.then === "function") {
        return result.then(
          (reply) => {
            if ((reply === undefined || reply === null) && traceRPC) {
              report("rpc", "empty reply for " + outgoing(args));
            }
            return reply;
          },
          (error) => {
            report("rpc", "rejected for " + outgoing(args) + ": "
              + (error && error.message ? error.message : error));
            throw elsewhere(error) ? new Error(unreachable) : error;
          });
      }
      return result;
    };
  }

  // extension files aren't served as application/wasm, which streaming compilation insists on
  if (typeof WebAssembly === "object" && typeof WebAssembly.instantiateStreaming === "function") {
    for (const [streaming, whole] of [["instantiateStreaming", "instantiate"], ["compileStreaming", "compile"]]) {
      const original = WebAssembly[streaming];
      try {
        WebAssembly[streaming] = async (source, ...rest) => {
          const response = await source;
          const type = response && response.headers && response.headers.get("content-type");
          return /^application\/wasm\b/i.test(type || "") ? original.call(WebAssembly, response, ...rest)
            : WebAssembly[whole](await response.arrayBuffer(), ...rest);
        };
      } catch (e) {}
    }
  }

  // the generic fixes are done — content scripts stop here (everything
  // below needs the native bridge, which only extension pages have)
  globalThis.__artemisCompatReady = true;
  const call = (type, payload) => {
    try {
      const r = api.runtime.sendNativeMessage(
        NATIVE_ID, Object.assign({ artemisCompat: type }, payload || {}));
      return r && typeof r.then === "function" ? r : Promise.resolve(r);
    } catch (e) {
      return Promise.reject(e);
    }
  };

  // WebKit refuses window.close() once a page's history passes one entry, as a popup's routing does; Chrome
  // closes the popup. Native closes it only if the popup's own window holds the token
  try {
    if (typeof window === "object" && typeof window.close === "function") {
      const close = window.close.bind(window);
      window.close = function () {
        if (history.length > 1) {
          window.__artemisCloseToken = crypto.randomUUID();
          call("popup.close", { token: window.__artemisCloseToken }).catch(() => {});
        }
        close();
      };
    }
  } catch (e) {}

  const makeEvent = () => {
    const listeners = new Set();
    return {
      addListener: (fn) => listeners.add(fn),
      removeListener: (fn) => listeners.delete(fn),
      hasListener: (fn) => listeners.has(fn),
      hasListeners: () => listeners.size > 0,
      _listeners: listeners,
      _fire: (...args) => [...listeners].forEach((fn) => { try { fn(...args); } catch (e) { console.error("[artemis-compat]", e); } }),
    };
  };

  const failWith = (message, fn) => {
    failing = { message: String(message) };
    try { fn(); } finally { failing = null; }
  };

  // callback form or promise form, as the caller chose; a failure reaches a
  // callback with no arguments and runtime.lastError set, as in Chrome
  const settle = (cb, promise) => {
    if (typeof cb !== "function") return promise;
    promise.then((value) => cb(value), (error) => failWith((error && error.message) || error, () => cb()));
  };
  // ms since 1970 from Chrome's number or Firefox's Date or date string (all digits: ms); NaN for anything else
  const time = (value) => (typeof value === "number" ? value
    : typeof value === "string" && /^\d+$/.test(value) ? Number(value)
    : typeof value === "string" || value instanceof Date ? +new Date(value) : NaN);

  // storage.managed is enterprise policy, which Artemis never sets: an empty
  // read-only area, reachable from content scripts too
  if (api.storage && !api.storage.managed) {
    const readOnly = () => Promise.reject(new Error("storage.managed is read-only."));
    api.storage.managed = {
      get: (keys, cb) => settle(typeof keys === "function" ? keys : cb, Promise.resolve({})),
      getBytesInUse: (keys, cb) => settle(typeof keys === "function" ? keys : cb, Promise.resolve(0)),
      set: readOnly, remove: readOnly, clear: readOnly,
      onChanged: makeEvent(),
    };
  }

  // a port whose real counterpart arrives later: messages queue until then
  // a port that never connects disconnects with runtime.lastError set to `failure`
  const pendingPort = (name, open, failure) => {
    const onMessage = makeEvent(), onDisconnect = makeEvent();
    const queue = [];
    let real = null, closed = false;
    const port = {
      name, sender: undefined, onMessage, onDisconnect,
      get error() { return real ? real.error : null; },
      postMessage: (message) => { if (real) real.postMessage(message); else if (!closed) queue.push(message); },
      disconnect: () => { closed = true; if (real) real.disconnect(); },
    };
    open((connected) => {
      if (closed) { if (connected) connected.disconnect(); return; }
      if (!connected) { closed = true; failWith(failure, () => onDisconnect._fire(port)); return; }
      real = connected;
      real.onMessage.addListener((message) => onMessage._fire(message, port));
      real.onDisconnect.addListener(() => { closed = true; onDisconnect._fire(port); });
      queue.splice(0).forEach((message) => real.postMessage(message));
    });
    return port;
  };

  // WebKit throws when the background hasn't registered onConnect yet (it is
  // still starting); Chrome waits for it. retry for up to 10s, then give up
  // the way Chrome does, with a disconnect
  if (api.runtime && typeof api.runtime.connect === "function") {
    const connect = api.runtime.connect;
    const notReady = (error) => /onConnect listeners/.test(String(error && error.message));
    // another extension is unreachable here; Chrome hands back a port that disconnects
    const elsewhere = (error) => /cross-extension messaging/.test(String(error && error.message));
    const unreachable = "Could not establish connection. Receiving end does not exist.";
    api.runtime.connect = (...args) => {
      try {
        // WebKit's port keeps sender null whatever a page writes; Chrome's lets the connecting page set it
        const real = connect(...args);
        return pendingPort(real.name, (deliver) => deliver(real), unreachable);
      } catch (error) {
        if (elsewhere(error)) {
          return pendingPort("", (deliver) => setTimeout(() => deliver(null), 0), unreachable);
        }
        if (!notReady(error) || typeof setTimeout !== "function") throw error;
        const info = args.find((arg) => arg && typeof arg === "object") || {};
        return pendingPort(info.name || "", (deliver) => {
          let tries = 0;
          const attempt = () => {
            try { deliver(connect(...args)); } catch (e) {
              if (notReady(e) && ++tries < 100) setTimeout(attempt, 100); else deliver(null);
            }
          };
          setTimeout(attempt, 100);
        }, unreachable);
      }
    };
  }

  // the shim's own channel is the only native host; Chrome disconnects a port to any other
  if (api.runtime && typeof api.runtime.connectNative === "function") {
    const connectNative = api.runtime.connectNative;
    api.runtime.connectNative = (application) => application === NATIVE_ID ? connectNative(application)
      : pendingPort(String(application || ""), (deliver) => setTimeout(() => deliver(null), 0),
        "Specified native messaging host not found.");
  }

  // @content-cut: content scripts get everything above and the closing below.
  // the rest needs sendNativeMessage, which only extension pages have
  if (!api.runtime || !api.runtime.sendNativeMessage) return;
  try {
    api.runtime.sendNativeMessage(NATIVE_ID, { artemisCompat: "trace.enabled" })
      .then((answer) => { traceRPC = !!(answer && answer.enabled); }, () => {});
  } catch (e) {}

  // === UA identity for extension pages =================================
  // WebKit hands extension pages a bare UA — "…AppleWebKit/605.1.15
  // (KHTML, like Gecko)" — with no browser token at all. Extensions that
  // branch on the browser (Bitwarden's device detection) match *nothing*
  // and crash on the null (their background died at
  // `this.device.toString`). Pages already read as Safari (Artemis' UA
  // tracks the installed Safari), so completing the extension-page UA to
  // Safari makes detection consistent — and routes Safari-specific code
  // paths at us, which we service (PasswordManagerBridge)
  try {
    const ua = navigator.userAgent;
    if (ua && !/ (Safari|Chrome|Chromium|Firefox)\//.test(ua)) {
      const patched = ua + " Version/26.0 Safari/605.1.15";
      try {
        Object.defineProperty(Navigator.prototype, "userAgent",
          { get: () => patched, configurable: true });
      } catch (e) {
        Object.defineProperty(navigator, "userAgent",
          { get: () => patched, configurable: true });
      }
    }
  } catch (e) {}

  const manifest = (() => {
    try { return api.runtime.getManifest() || {}; } catch (e) { return {}; }
  })();
  const required = manifest.permissions || [];
  // the optional ones only Artemis implements are built too, shown once granted (hideUngranted)
  const bridged = /*@bridged*/[];
  const optionalBridged = (manifest.optional_permissions || [])
    .filter((p) => bridged.includes(p) && !required.includes(p) && p !== "proxy" && p !== "privacy");
  const declared = required.concat(optionalBridged);
  const granted = new Set();

  // a frame of a manifest sandbox page loads through Artemis's scheme, which sends the sandbox
  // policy WebKit never applies; search and hash carry over
  const sandboxPages = new Set(((manifest.sandbox || {}).pages || []).map((page) => String(page).replace(/^\//, "")));
  if (sandboxPages.size && typeof HTMLIFrameElement === "function") {
    const { Element, HTMLIFrameElement } = globalThis;
    const sandboxed = (value) => {
      try {
        const url = new URL(String(value), location.href);
        if (url.protocol === location.protocol && url.host === location.host
            && sandboxPages.has(decodeURIComponent(url.pathname.slice(1))))
          return "artemis-sandbox:" + url.href.slice(url.protocol.length);
      } catch (e) {}
      return value;
    };
    const { setAttribute } = Element.prototype;
    Element.prototype.setAttribute = function (name, value) {
      return setAttribute.call(this, name, this instanceof HTMLIFrameElement
        && String(name).toLowerCase() === "src" ? sandboxed(value) : value);
    };
    const src = Object.getOwnPropertyDescriptor(HTMLIFrameElement.prototype, "src");
    Object.defineProperty(HTMLIFrameElement.prototype, "src",
      { ...src, set(value) { src.set.call(this, sandboxed(value)); } });
  }

  // === 6. chrome.idle — bridged to real system idle =====================
  // WebKit leaves chrome.idle undefined. Password managers use it for the
  // "lock the vault when the machine goes idle / locks" timeout — a real
  // security feature, not cosmetics — so the fill is backed by the actual
  // system idle clock (CGEventSource) and the real screen-lock state,
  // polled through the native bridge only while someone is listening.
  if (declared.includes("idle") && (!api.idle || typeof api.idle.queryState !== "function")) {
    const onStateChanged = makeEvent();
    let detectionInterval = 60;  // Chrome's default and minimum, seconds
    let lastState = "active";
    let pollTimer = null;
    const stateFrom = (reply, threshold) =>
      reply && reply.locked ? "locked"
        : (reply && reply.seconds >= threshold ? "idle" : "active");
    const poll = () => {
      call("idle.query", {}).then((reply) => {
        const state = stateFrom(reply, detectionInterval);
        if (state !== lastState) { lastState = state; onStateChanged._fire(state); }
      }).catch(() => {});
    };
    const ensurePolling = () => {
      // bare JS engines (the self-test's JSContext) have no setInterval;
      // queryState still works there, polling just can't
      if (!pollTimer && typeof setInterval === "function") {
        pollTimer = setInterval(poll, 15000);
      }
    };
    const stopPollingIfUnheard = () => {
      // unheard changes go unseen, so the next listener starts from active and hears a lock
      if (pollTimer && !onStateChanged.hasListeners()) { clearInterval(pollTimer); pollTimer = null; lastState = "active"; }
    };
    api.idle = {
      onStateChanged: {
        addListener: (fn) => { onStateChanged.addListener(fn); ensurePolling(); },
        removeListener: (fn) => { onStateChanged.removeListener(fn); stopPollingIfUnheard(); },
        hasListener: (fn) => onStateChanged.hasListener(fn),
        hasListeners: () => onStateChanged.hasListeners(),
      },
      setDetectionInterval: (seconds) => {
        detectionInterval = Math.max(15, Number(seconds) || 60);
      },
      queryState: (threshold, cb) => {
        const pending = call("idle.query", {})
          .then((reply) => stateFrom(reply, Math.max(15, Number(threshold) || 60)))
          .catch(() => "active");
        if (typeof cb === "function") { pending.then(cb); return; }
        return pending;
      },
    };
  }

  // === power — one keep-awake per extension, held natively until released or unloaded ===
  if (declared.includes("power") && !(api.power && typeof api.power.requestKeepAwake === "function")) {
    let sent = Promise.resolve();  // in order, so a release never overtakes its request
    const send = (type, payload) => { sent = sent.then(() => call(type, payload)).catch(() => {}); };
    api.power = {
      Level: { SYSTEM: "system", DISPLAY: "display" },
      requestKeepAwake: (level) => {
        if (level !== "system" && level !== "display") {
          throw new TypeError("Error in invocation of power.requestKeepAwake(power.Level level): "
            + "Error at parameter 'level': Value must be one of display, system.");
        }
        send("power.requestKeepAwake", { level });
      },
      releaseKeepAwake: () => send("power.releaseKeepAwake"),
    };
  }

  // WebKit's importScripts drains microtasks even for an empty or missing file
  // (Chrome's doesn't), closing a worker's startup window; those never reach it
  const inertImports = manifest.artemis_inert_imports;
  if (inertImports && typeof importScripts === "function") {
    const nativeImport = importScripts;
    self.importScripts = function (...urls) {
      const live = [];
      for (const url of urls) {
        const exists = inertImports[new URL(String(url), location.href).pathname];
        if (exists === false) throw new DOMException("Failed to load worker script", "NetworkError");
        if (exists !== true) live.push(url);
      }
      if (live.length || !urls.length) return nativeImport.apply(this, live);
    };
  }
  const base64 = (buffer) => new Uint8Array(buffer).toBase64();
  const expect = (reply, failure) => {
    if (!(reply && reply.ok)) throw new Error((reply && reply.error) || failure);
  };

  // WebKit fires onInstalled "install" for any extension loaded more than five
  // seconds after launch (a slow start, a re-patch); Chrome fires nothing on a
  // restart. only an extension Artemis installed this session hears "install"
  const installed = api.runtime.onInstalled;
  if (installed && typeof installed.addListener === "function") {
    const { addListener, removeListener, hasListener } = installed;
    const fresh = () => call("runtime.installedNow").then((reply) => !reply || reply.fresh !== false, () => true);
    const filtered = new WeakMap();
    const filter = (fn) => {
      if (!filtered.has(fn)) filtered.set(fn, function (details, ...rest) {
        if (!details || details.reason !== "install") return fn.call(this, details, ...rest);
        fresh().then((isFresh) => { if (isFresh) fn.call(this, details, ...rest); });
      });
      return filtered.get(fn);
    };
    Object.assign(installed, {
      addListener: (fn, ...rest) => addListener(filter(fn), ...rest),
      removeListener: (fn) => removeListener(filtered.get(fn) || fn),
      hasListener: (fn) => hasListener(filtered.get(fn) || fn),
    });
  }

  // native → page events ride connectNative ports, one per page, opened by
  // the first listener or call that needs one; native broadcasts to all
  const pushHandlers = new Map(), heardPushes = new Set();
  let pushPort = null, pushWanted = false;
  const inBackground = (() => {
    if (typeof document === "undefined") return true;
    try { return api.extension.getBackgroundPage() === globalThis; } catch (e) { return false; }
  })();
  // `held`: opened for held rule writes only, and closed once they land
  const openPushPort = (held) => {
    pushWanted = pushWanted || !held;
    if (pushPort || typeof api.runtime.connectNative !== "function") return;
    try {
      pushPort = api.runtime.connectNative(NATIVE_ID);
      pushPort.onMessage.addListener((message) => {
        const handler = message && pushHandlers.get(message.event);
        // a background's port may hear one event both live and from what waited for it to start
        if (!handler || (message.seq && heardPushes.has(message.seq))) return;
        if (message.seq) heardPushes.add(message.seq);
        try { handler(message); } catch (e) {}
      });
      pushPort.onDisconnect.addListener(() => { pushPort = null; });
      if (inBackground) announceBackground();
    } catch (e) { pushPort = null; }
  };
  // WebKit hands a message posted before the port connected back to the page: it is sent again
  const announceBackground = () => { if (pushPort) pushPort.postMessage({ event: "push.background" }); };
  pushHandlers.set("push.background", announceBackground);
  const pushedEvent = (name, deliver) => {
    const event = makeEvent();
    const add = event.addListener;
    event.addListener = (fn) => { add(fn); openPushPort(); };
    pushHandlers.set(name, (message) => deliver(event, message));
    return event;
  };

  // === 7. chrome.notifications — Notification Center ===================
  // create() hands its id to a callback synchronously: one that never fires
  // strands the caller's promise chain
  if (declared.includes("notifications")
    && (!api.notifications || typeof api.notifications.create !== "function")) {
    let counter = 0;
    const finishWith = (cb, value) => {
      if (typeof cb === "function") { try { cb(value); } catch (e) {} return; }
      return Promise.resolve(value);
    };
    api.notifications = Object.assign(api.notifications || {}, {
      create: (a, b, c) => {
        const id = typeof a === "string" && a ? a : "artemis-note-" + (++counter);
        const cb = typeof b === "function" ? b : c;
        const options = ((a && typeof a === "object") ? a : b) || {};
        const buttons = (Array.isArray(options.buttons) ? options.buttons : []).slice(0, 2)
          .map((button) => String((button && button.title) || ""));
        openPushPort();
        call("notifications.show", {
          id,
          title: options.title || "",
          body: options.message || "",
          context: options.contextMessage || "",
          silent: !!options.silent,
          buttons: buttons.length ? buttons : undefined,
        }).catch(() => {});
        return finishWith(cb, id);
      },
      update: (id, options, cb) => finishWith(cb, false),
      clear: (id, cb) => settle(cb, call("notifications.clear", { id: String(id) })
        .then((reply) => !!(reply && reply.wasCleared), () => false)),
      getAll: (cb) => settle(cb, call("notifications.list").then(
        (reply) => Object.fromEntries(((reply && reply.ids) || []).map((id) => [id, true])),
        () => ({}))),
      getPermissionLevel: (cb) => finishWith(cb, "granted"),
      onClicked: pushedEvent("notifications.clicked", (event, m) => event._fire(m.id)),
      onClosed: pushedEvent("notifications.closed", (event, m) => event._fire(m.id, true)),
      onButtonClicked: pushedEvent("notifications.buttonClicked",
        (event, m) => event._fire(m.id, m.buttonIndex)),
      onPermissionLevelChanged: makeEvent(),
      onShowSettings: makeEvent(),
    });
  }

  // === 8. offscreen documents + runtime.getContexts =====================
  // native holds the document as a windowless extension page, which has the
  // full API and runtime messaging with the background
  const extensionURL = (path) =>
    /^[a-z][a-z0-9+.-]*:/i.test(path) ? path : api.runtime.getURL(path);
  if (!api.offscreen && declared.includes("offscreen")) {
    const reasons = ["TESTING", "AUDIO_PLAYBACK", "IFRAME_SCRIPTING", "DOM_SCRAPING",
      "BLOBS", "DOM_PARSER", "USER_MEDIA", "DISPLAY_MEDIA", "WEB_RTC", "CLIPBOARD",
      "LOCAL_STORAGE", "WORKERS", "BATTERY_STATUS", "MATCH_MEDIA", "GEOLOCATION"];
    api.offscreen = {
      Reason: Object.fromEntries(reasons.map((reason) => [reason, reason])),
      createDocument: (parameters, cb) => settle(cb, call("offscreen.create", {
        url: extensionURL(String((parameters && parameters.url) || "")),
      }).then((reply) => expect(reply, "Unable to create the offscreen document."))),
      closeDocument: (cb) => settle(cb, call("offscreen.close")
        .then((reply) => expect(reply, "No current offscreen document."))),
      hasDocument: (cb) => settle(cb, call("contexts.list")
        .then((reply) => !!(reply && reply.offscreen))),
    };
  }
  if (typeof api.runtime.getContexts !== "function") {
    const types = ["TAB", "POPUP", "BACKGROUND", "OFFSCREEN_DOCUMENT", "SIDE_PANEL",
      "DEVELOPER_TOOLS"];
    if (!api.runtime.ContextType) {
      api.runtime.ContextType = Object.fromEntries(types.map((type) => [type, type]));
    }
    api.runtime.getContexts = (filter, cb) => settle(cb, call("contexts.list").then((reply) => {
      const found = [{ contextType: "BACKGROUND" }];
      if (reply && reply.offscreen) {
        found.push({ contextType: "OFFSCREEN_DOCUMENT", documentUrl: reply.offscreen });
      }
      if (reply && reply.sidePanel) {
        found.push({ contextType: "SIDE_PANEL", documentUrl: reply.sidePanel });
      }
      const wanted = filter || {};
      return found
        .map((context, index) => Object.assign({ contextId: "artemis-" + index,
          frameId: -1, incognito: false, tabId: -1, windowId: -1 }, context))
        .filter((context) => !wanted.contextTypes
          || wanted.contextTypes.includes(context.contextType))
        .filter((context) => !wanted.documentUrls
          || wanted.documentUrls.includes(context.documentUrl));
    }));
  }

  // === tabCapture ==========================================================
  // WebKit can't capture a tab: the stream is silent, and the gain and filter nodes
  // it feeds are replayed on the tab's own media elements by native
  if (declared.includes("tabCapture") && !(api.tabCapture && api.tabCapture.getMediaStreamId)) {
    const prefix = "artemis-tab:";
    const activeTab = () => Promise.resolve(api.tabs.query({ active: true, currentWindow: true }))
      .then((tabs) => (tabs && tabs[0] ? tabs[0].id : Promise.reject(new Error("No active tab."))));
    const streams = new WeakMap(), owner = new WeakMap(), next = new WeakMap();
    const paramNode = new WeakMap(), written = new WeakMap(), sources = new Map(), queued = new Set();
    const send = (tabId, chain) => Promise.resolve(api.tabs.get(tabId))
      .then((tab) => call("tabCapture.apply", { tabId, url: tab.url, index: tab.index, title: tab.title, chain }))
      .catch(() => {});
    const read = (param) => (written.has(param) ? written.get(param) : param.value);
    const sync = (tabId) => {
      if (queued.has(tabId)) return;
      queued.add(tabId);
      setTimeout(() => {
        queued.delete(tabId);
        const chain = [], seen = new Set();
        for (let node = sources.get(tabId); node && !seen.has(node); node = next.get(node)) {
          seen.add(node);
          if (node instanceof GainNode) chain.push({ kind: "gain", gain: read(node.gain) });
          if (node instanceof BiquadFilterNode) {
            chain.push({ kind: "filter", type: node.type, frequency: read(node.frequency), Q: read(node.Q), gain: read(node.gain) });
          }
        }
        send(tabId, chain);
      }, 30);
    };
    const silent = (tabId) => {
      const stream = new AudioContext().createMediaStreamDestination().stream;
      streams.set(stream, tabId);
      return stream;
    };
    api.tabCapture = Object.assign(api.tabCapture || {}, {
      getMediaStreamId: (options, cb) => {
        if (typeof options === "function") [cb, options] = [options, null];
        const target = options && options.targetTabId != null ? Promise.resolve(options.targetTabId) : activeTab();
        return settle(cb, target.then((tabId) => prefix + tabId));
      },
    });
    if (typeof AudioContext === "function") {
      api.tabCapture.capture = (options, cb) => settle(cb, activeTab().then(silent));
      let devices = navigator.mediaDevices;
      if (!devices) {
        devices = {};
        try { Object.defineProperty(navigator, "mediaDevices", { value: devices, configurable: true }); } catch (e) {}
      }
      const getUserMedia = devices.getUserMedia && devices.getUserMedia.bind(devices);
      devices.getUserMedia = (constraints) => {
        const wanted = (constraints && constraints.audio && constraints.audio.mandatory) || {};
        const id = String(wanted.chromeMediaSourceId || "");
        if (id.startsWith(prefix)) return Promise.resolve(silent(Number(id.slice(prefix.length))));
        return getUserMedia ? getUserMedia(constraints)
          : Promise.reject(new DOMException("Media capture is not supported.", "NotSupportedError"));
      };
      const context = AudioContext.prototype, createSource = context.createMediaStreamSource, close = context.close;
      context.createMediaStreamSource = function (stream) {
        const node = createSource.call(this, stream);
        if (streams.has(stream)) {
          const tabId = streams.get(stream);
          if (!sources.size) {
            api.tabs.onUpdated.addListener((id, info) => info.status === "complete" && sources.has(id) && sync(id));
          }
          sources.set(tabId, node);
          owner.set(node, tabId);
          owner.set(this, tabId);
        }
        return node;
      };
      context.close = function () {
        if (owner.has(this)) {
          sources.delete(owner.get(this));
          send(owner.get(this), []);
        }
        return close.call(this);
      };
      const connect = AudioNode.prototype.connect;
      AudioNode.prototype.connect = function (to, ...rest) {
        const result = connect.call(this, to, ...rest);
        if (owner.has(this) && to instanceof AudioNode) {
          next.set(this, to);
          owner.set(to, owner.get(this));
          for (const key of ["gain", "frequency", "Q"]) if (to[key] instanceof AudioParam) paramNode.set(to[key], to);
          sync(owner.get(this));
        }
        return result;
      };
      const touched = (param, value) => {
        const node = paramNode.get(param);
        if (!node) return;
        written.set(param, Number(value));
        sync(owner.get(node));
      };
      const value = Object.getOwnPropertyDescriptor(AudioParam.prototype, "value");
      Object.defineProperty(AudioParam.prototype, "value", Object.assign({}, value, {
        set(v) { value.set.call(this, v); touched(this, v); },
      }));
      for (const name of ["setValueAtTime", "linearRampToValueAtTime", "exponentialRampToValueAtTime", "setTargetAtTime"]) {
        const original = AudioParam.prototype[name];
        AudioParam.prototype[name] = function (v, ...rest) {
          const result = original.call(this, v, ...rest);
          touched(this, v);
          return result;
        };
      }
      const type = Object.getOwnPropertyDescriptor(BiquadFilterNode.prototype, "type");
      Object.defineProperty(BiquadFilterNode.prototype, "type", Object.assign({}, type, {
        set(v) { type.set.call(this, v); if (owner.has(this)) sync(owner.get(this)); },
      }));
    }
  }

  // === service worker ↔ extension pages ====================================
  // WebKit's extension worker lists no page among its clients and pages see no
  // controller: both ends meet on a BroadcastChannel, which only this origin shares
  const workerScript = manifest.background && manifest.background.service_worker;
  if (workerScript && typeof BroadcastChannel === "function") {
    const channel = keep(new BroadcastChannel("__artemis_sw"));
    const Message = globalThis.ExtendableMessageEvent || MessageEvent;
    // a MessagePort can't cross the channel: each end relays it under one id
    const relays = new Map();
    // a port's messages wait for `gate`, the post that carries it to the other end
    const relay = (port, id, gate) => {
      relays.set(id, port);
      port.onmessage = ({ data }) => (gate || Promise.resolve()).then(() => channel.postMessage({ port: id, data }));
    };
    const sent = (transfer, gate) => [...((transfer && transfer.transfer) || transfer || [])].filter((p) => p instanceof MessagePort).map((port) => {
      const id = crypto.randomUUID();
      relay(port, id, gate);
      return id;
    });
    const sourced = (target, data, source, ids) => {
      const ports = (ids || []).map((id) => {
        const { port1, port2 } = new MessageChannel();
        relay(port2, id);
        return port1;
      });
      const event = new Message("message", { data, ports });
      Object.defineProperty(event, "source", { value: source });
      target.dispatchEvent(event);
    };
    // `instanceof Type` also holds for the bridge's stand-ins, which inherit none of Type's methods
    const claim = (Type, mine) => typeof Type === "function" && Object.defineProperty(Type, Symbol.hasInstance, {
      value: (object) => mine(object) || Function.prototype[Symbol.hasInstance].call(Type, object), configurable: true });
    const relayed = (m) => {
      const port = m && typeof m.port === "string" && relays.get(m.port);
      if (port) port.postMessage(m.data);
      return !!port;
    };
    // a sandboxed page throws on reading serviceWorker
    let container = null;
    try { container = navigator && navigator.serviceWorker; } catch (e) {}
    if (typeof ServiceWorkerGlobalScope === "function" && globalThis instanceof ServiceWorkerGlobalScope) {
      const pages = new Map();
      // a worker may check that a message's source is a WindowClient
      for (const Type of [globalThis.Client, globalThis.WindowClient]) claim(Type, (object) => object != null && pages.get(object.id) === object);
      channel.onmessage = ({ data: m }) => {
        if (relayed(m) || !m || typeof m.from !== "string") return;
        const page = pages.get(m.from) || { id: m.from, url: m.url, type: "window",
          frameType: "top-level", focused: false, visibilityState: "visible",
          postMessage: (data, transfer) => channel.postMessage({ to: m.from, data, ports: sent(transfer) }) };
        page.seen = Date.now();
        pages.set(m.from, page);
        if ("data" in m) sourced(globalThis, m.data, page, m.ports);
      };
      const clients = globalThis.clients;
      const matchAll = clients.matchAll.bind(clients), get = clients.get.bind(clients);
      // a census: each open page answers within 50 ms, a closed one never
      clients.matchAll = async (options) => {
        const found = await matchAll(options);
        if (options && options.type && options.type !== "window" && options.type !== "all") return found;
        const since = Date.now();
        channel.postMessage({ who: true });
        await new Promise((resolve) => setTimeout(resolve, 50));
        return found.concat([...pages.values()].filter((page) => page.seen >= since));
      };
      clients.get = async (id) => pages.get(id) || get(id);
    } else if (container && !container.controller) {
      const id = crypto.randomUUID();
      const send = (extra) => channel.postMessage(Object.assign({ from: id, url: location.href }, extra));
      // an idle worker is unloaded and hears no channel until something loads it
      let woken = Promise.resolve();
      const worker = Object.assign(new EventTarget(), {
        scriptURL: api.runtime.getURL(workerScript), state: "activated",
        postMessage: (data, transfer) => {
          const copy = structuredClone(data);
          let ports;
          woken = woken.then(() => call("background.wake")).catch(() => {}).then(() => send({ data: copy, ports }));
          ports = sent(transfer, woken);
        },
      });
      // a page may check that what answers it is a ServiceWorker
      claim(globalThis.ServiceWorker, (object) => object === worker);
      channel.onmessage = ({ data: m }) => {
        if (relayed(m)) return;
        if (m && m.who) send();
        else if (m && m.to === id) sourced(container, m.data, worker, m.ports);
      };
      const registration = { active: worker, installing: null, waiting: null, scope: api.runtime.getURL("") };
      // the worker answers none of the page's own loads: a page loads uncontrolled and the
      // worker takes it once parsed, firing no controllerchange
      let controller = worker;
      if (typeof document === "object" && document.readyState === "loading") {
        controller = null;
        document.addEventListener("DOMContentLoaded", () => { controller = worker; }, { once: true });
      }
      Object.defineProperty(container, "controller", { get: () => controller, configurable: true });
      Object.defineProperty(container, "ready", { value: Promise.resolve(registration), configurable: true });
    }
  }

  // === 9. identity — OAuth through a sign-in window =====================
  // the redirect host is the one the store registered for this package;
  // native stops the flow at that host and hands back the URL
  if (!api.identity && declared.includes("identity")) {
    const redirectHost = manifest.artemis_redirect_host;
    const notSignedIn = () => Promise.reject(new Error("The user is not signed in."));
    api.identity = {
      getRedirectURL: (path) =>
        "https://" + redirectHost + "/" + String(path || "").replace(/^\/+/, ""),
      launchWebAuthFlow: (details, cb) => settle(cb, call("identity.launch", {
        url: String((details && details.url) || ""),
        interactive: !!(details && details.interactive),
      }).then((reply) => {
        if (reply && reply.url) return reply.url;
        throw new Error((reply && reply.error) || "Authorization page could not be loaded.");
      })),
      getAuthToken: (details, cb) =>
        settle(typeof details === "function" ? details : cb, notSignedIn()),
      getProfileUserInfo: (details, cb) => settle(typeof details === "function" ? details : cb,
        Promise.resolve({ email: "", id: "" })),
      getAccounts: (cb) => settle(cb, Promise.resolve([])),
      removeCachedAuthToken: (details, cb) => settle(cb, Promise.resolve()),
      clearAllCachedAuthTokens: (cb) => settle(cb, Promise.resolve()),
      onSignInChanged: makeEvent(),
    };
  }

  // === 10. sidePanel — a panel window on the browser's edge =============
  // per-tab options live in this page; the global ones and the action-click
  // behaviour live natively, where the action click is handled
  if (!api.sidePanel && declared.includes("sidePanel")) {
    const perTab = new Map();
    const tabOptions = (options) =>
      options && options.tabId !== undefined ? perTab.get(options.tabId) : undefined;
    const state = () => call("sidePanel.state").then((reply) => reply || {});
    api.sidePanel = {
      setOptions: (options, cb) => {
        const o = options || {};
        if (o.tabId !== undefined) {
          perTab.set(o.tabId, Object.assign({}, perTab.get(o.tabId), o));
          return settle(cb, Promise.resolve());
        }
        return settle(cb, call("sidePanel.configure", { path: o.path, enabled: o.enabled })
          .then(() => {}));
      },
      getOptions: (options, cb) => settle(cb, state().then((s) =>
        Object.assign({ enabled: s.enabled !== false, path: s.path }, tabOptions(options)))),
      setPanelBehavior: (behavior, cb) => settle(cb, call("sidePanel.configure", {
        openPanelOnActionClick: !!(behavior && behavior.openPanelOnActionClick),
      }).then(() => {})),
      getPanelBehavior: (cb) => settle(cb, state()
        .then((s) => ({ openPanelOnActionClick: !!s.openPanelOnActionClick }))),
      open: (options, cb) => {
        const tab = tabOptions(options);
        if (tab && tab.enabled === false) {
          return settle(cb, Promise.reject(new Error("The side panel is disabled for this tab.")));
        }
        return settle(cb, call("sidePanel.open", { path: (tab && tab.path) || "" })
          .then((reply) => expect(reply, "No active side panel for this extension.")));
      },
      close: (options, cb) => settle(cb, call("sidePanel.close").then(() => {})),
      onOpened: makeEvent(),
      onClosed: makeEvent(),
    };
  }

  // === 11. tabGroups — Artemis has none =================================
  // queries answer "no groups", grouping is refused, and tabs carry the
  // groupId an ungrouped Chrome tab has. only for manifests that ask
  if (api.tabs && !api.tabGroups && declared.includes("tabGroups")) {
    const NONE = -1;
    const refuse = () => Promise.reject(new Error("Tab groups are not supported in Artemis."));
    const colors = ["grey", "blue", "red", "yellow", "green", "pink", "purple", "cyan", "orange"];
    api.tabGroups = {
      TAB_GROUP_ID_NONE: NONE,
      Color: Object.fromEntries(colors.map((color) => [color.toUpperCase(), color])),
      query: (info, cb) => settle(cb, Promise.resolve([])),
      get: (id, cb) => settle(cb, refuse()),
      update: (id, properties, cb) => settle(cb, refuse()),
      move: (id, properties, cb) => settle(cb, refuse()),
      onCreated: makeEvent(),
      onUpdated: makeEvent(),
      onMoved: makeEvent(),
      onRemoved: makeEvent(),
    };
    if (typeof api.tabs.group !== "function") {
      api.tabs.group = (options, cb) => settle(cb, refuse());
    }
    if (typeof api.tabs.ungroup !== "function") {
      api.tabs.ungroup = (ids, cb) => settle(cb, Promise.resolve());
    }
    const ungrouped = (tab) => {
      if (tab && typeof tab === "object" && tab.groupId === undefined) tab.groupId = NONE;
      return tab;
    };
    const shaped = (result) => Array.isArray(result) ? result.map(ungrouped) : ungrouped(result);
    for (const name of ["query", "get", "getCurrent", "create", "update", "duplicate"]) {
      const original = api.tabs[name];
      if (typeof original !== "function") continue;
      // the callback stays WebKit's own, so runtime.lastError is set inside it
      api.tabs[name] = (...args) => {
        if (typeof args[args.length - 1] === "function") {
          const cb = args.pop();
          return original(...args, (result) => cb(shaped(result)));
        }
        return Promise.resolve(original(...args)).then(shaped);
      };
    }
  }

  // === tabs zoom settings — Artemis zooms per site from 100%, as the user sets it ===
  if (api.tabs && typeof api.tabs.getZoomSettings !== "function") {
    const settings = { mode: "automatic", scope: "per-origin", defaultZoomFactor: 1 };
    api.tabs.getZoomSettings = (tabId, cb) =>
      settle(typeof tabId === "function" ? tabId : cb, Promise.resolve(Object.assign({}, settings)));
    api.tabs.setZoomSettings = (...args) => {
      const cb = typeof args[args.length - 1] === "function" ? args.pop() : undefined;
      const asked = args.find((arg) => arg && typeof arg === "object") || {};
      const same = (asked.mode || "automatic") === settings.mode && (asked.scope || "per-origin") === settings.scope;
      return settle(cb, same ? Promise.resolve() : Promise.reject(new Error("Artemis keeps zoom per site.")));
    };
  }

  // === favicon — Chrome's `_favicon/` resource, from icons of sites in this profile's history ===
  // WebKit serves no such file: a fetch is answered here and an image's source swapped for the
  // icon; with no icon for the site, both fail
  if (declared.includes("favicon")) {
    const isFavicon = (url) => { try { return new URL(url, location.href).href.startsWith(api.runtime.getURL("_favicon/")); } catch (e) { return false; } };
    const icon = (url) => call("favicon.get", { pageUrl: new URL(url, location.href).searchParams.get("pageUrl") || "" })
      .then((reply) => (reply && reply.url) || null, () => null);
    const fetchOriginal = globalThis.fetch;
    globalThis.fetch = function (input, init) {
      const url = typeof input === "string" ? input : input && input.url;
      if (!url || !isFavicon(url)) return fetchOriginal.apply(this, arguments);
      return icon(url).then((data) => (data ? fetchOriginal(data) : new Response(null, { status: 404 })));
    };
    if (typeof document !== "undefined" && typeof MutationObserver === "function") {
      const pixel = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7";
      const asked = new WeakMap();
      const swap = (img) => {
        const wanted = img.getAttribute("src");
        if (!wanted || !isFavicon(wanted) || asked.get(img) === wanted) return;
        asked.set(img, wanted);
        img.src = pixel;
        icon(wanted).then((data) => { if (img.getAttribute("src") === pixel) img.src = data || wanted; });
      };
      const scan = (node) => {
        if (node.tagName === "IMG") swap(node);
        if (node.querySelectorAll) node.querySelectorAll("img[src*='_favicon/']").forEach(swap);
      };
      new MutationObserver((records) => {
        for (const record of records) {
          if (record.type === "attributes") swap(record.target);
          else record.addedNodes.forEach((node) => node.nodeType === 1 && scan(node));
        }
      }).observe(document, { subtree: true, childList: true, attributes: true, attributeFilter: ["src"] });
    }
  }

  // === 12. management — this extension's own record =====================
  if (!api.management) {
    const localized = (value) => {
      const key = /^__MSG_(\w+)__$/.exec(String(value || ""));
      return key ? (api.i18n.getMessage(key[1]) || String(value)) : String(value || "");
    };
    const optionsPage = manifest.options_ui ? manifest.options_ui.page : manifest.options_page;
    const self = () => ({
      id: api.runtime.id,
      name: localized(manifest.name),
      shortName: localized(manifest.short_name || manifest.name),
      description: localized(manifest.description),
      version: manifest.version,
      versionName: manifest.version_name,
      enabled: true, mayDisable: true, isApp: false,
      installType: "normal", type: "extension",
      offlineEnabled: !!manifest.offline_enabled,
      homepageUrl: manifest.homepage_url || "",
      optionsUrl: optionsPage ? api.runtime.getURL(optionsPage) : "",
      permissions: required.filter((p) => typeof p === "string" && !p.includes("://")),
      hostPermissions: manifest.host_permissions || [],
      icons: [],
    });
    api.management = {
      getSelf: (cb) => settle(cb, Promise.resolve(self())),
      get: (id, cb) => settle(cb, id === api.runtime.id ? Promise.resolve(self())
        : Promise.reject(new Error("Failed to find extension with id " + id + "."))),
      getAll: (cb) => settle(cb, Promise.resolve([self()])),
      getPermissionWarningsById: (id, cb) => settle(cb, Promise.resolve([])),
      getPermissionWarningsByManifest: (text, cb) => settle(cb, Promise.resolve([])),
      setEnabled: (id, enabled, cb) => settle(cb,
        Promise.reject(new Error("Extensions are switched on and off in Settings."))),
      uninstallSelf: (options, cb) => settle(typeof options === "function" ? options : cb,
        call("management.uninstallSelf")
          .then((reply) => expect(reply, "User cancelled uninstall."))),
      onInstalled: makeEvent(),
      onUninstalled: makeEvent(),
      onEnabled: makeEvent(),
      onDisabled: makeEvent(),
    };
  }

  // printing goes through the macOS print panel, which never asks an extension for printers
  if (!api.printerProvider && declared.includes("printerProvider")) {
    api.printerProvider = { onGetPrintersRequested: makeEvent(), onGetUsbPrinterInfoRequested: makeEvent(),
      onGetCapabilityRequested: makeEvent(), onPrintRequested: makeEvent() };
  }

  // WebKit writes no MHTML: one part holding the page's markup, with a <base> so its links resolve
  if (!api.pageCapture && declared.includes("pageCapture")) {
    const snapshot = () => {
      const base = document.querySelector("base") ? "" : `<base href="${location.href.replace(/"/g, "&quot;")}">`;
      return [location.href, document.title,
        "<!DOCTYPE html>" + document.documentElement.outerHTML.replace(/<head[^>]*>/i, (head) => head + base)];
    };
    const capture = (tabId) => api.scripting
      ? api.scripting.executeScript({ target: { tabId }, func: snapshot }).then((results) => results[0].result)
      : api.tabs.executeScript(tabId, { code: `(${snapshot})()` }).then((results) => results[0]);
    const base64 = (text) => new TextEncoder().encode(text).toBase64();
    const mhtml = ([url, title, html]) => {
      const boundary = `----MultipartBoundary--${crypto.randomUUID()}----`;
      return new Blob([["From: <Saved by Artemis>", `Snapshot-Content-Location: ${url}`,
        `Subject: =?utf-8?B?${base64(title.replace(/[\r\n]+/g, " "))}?=`, `Date: ${new Date().toUTCString()}`, "MIME-Version: 1.0",
        `Content-Type: multipart/related; type="text/html"; boundary="${boundary}"`, "", `--${boundary}`,
        "Content-Type: text/html; charset=utf-8", "Content-Transfer-Encoding: base64", `Content-Location: ${url}`, "",
        base64(html).replace(/.{76}/g, "$&\r\n"), `--${boundary}--`, ""].join("\r\n")], { type: "multipart/related" });
    };
    api.pageCapture = {
      saveAsMHTML: (details, cb) => settle(cb, Promise.resolve(details && details.tabId).then(capture).then(mhtml)),
    };
  }

  if (api.action && typeof api.action.getUserSettings !== "function") {
    api.action.getUserSettings = (cb) => settle(cb, call("action.userSettings")
      .then((reply) => ({ isOnToolbar: !!(reply && reply.isOnToolbar) })));
    if (!api.action.onUserSettingsChanged) api.action.onUserSettingsChanged = makeEvent();
  }

  // === 13. downloads — into ~/Downloads ==================================
  // web URLs download through the current tab's session; blob: and data:
  // URLs resolve only in this page, so their bytes travel to native
  if (!api.downloads && declared.includes("downloads")) {
    let nextID = 1;
    const done = (cb, value) => settle(cb, Promise.resolve(value));
    api.downloads = {
      download: (options, cb) => settle(cb, (async () => {
        const o = options || {};
        const url = String(o.url || "");
        const payload = { filename: String(o.filename || ""), saveAs: !!o.saveAs };
        if (/^(blob|data):/i.test(url)) {
          payload.bytesBase64 = base64(await (await fetch(url)).arrayBuffer());
        } else {
          payload.url = new URL(url, location && location.href).href;
        }
        expect(await call("downloads.download", payload), "Download failed.");
        return nextID++;
      })()),
      search: (query, cb) => done(cb, []),
      erase: (query, cb) => done(cb, []),
      cancel: (id, cb) => done(cb),
      pause: (id, cb) => done(cb),
      resume: (id, cb) => done(cb),
      open: () => {},
      show: () => {},
      showDefaultFolder: () => { call("downloads.showFolder").catch(() => {}); },
      onCreated: makeEvent(),
      onChanged: makeEvent(),
      onErased: makeEvent(),
      onDeterminingFilename: makeEvent(),
    };
  }

  // === 14. search — the user's engine; Chrome's and Firefox's spellings ==
  if (!api.search && declared.includes("search")) {
    const query = (text, disposition, cb) => settle(cb, call("search.query", {
      text: String(text || ""), disposition: disposition || "CURRENT_TAB",
    }).then(() => {}));
    api.search = {
      query: (info, cb) => query(info && info.text, info && info.disposition, cb),
      search: (info) => query(info && info.query, info && info.disposition),
      get: () => call("search.engines").then((reply) => reply.engines),
    };
  }

  // === 15. clipboard writes without a focused page ======================
  // an offscreen or background document never has focus, so WebKit refuses
  // its copies; the text goes through native, gated on clipboardWrite
  try {
    if (typeof document !== "undefined" && typeof document.execCommand === "function") {
      const exec = document.execCommand;
      document.execCommand = function (command, ...rest) {
        const copied = exec.call(document, command, ...rest);
        if (copied || String(command).toLowerCase() !== "copy") return copied;
        const field = document.activeElement;
        const text = field && typeof field.value === "string"
            && typeof field.selectionStart === "number"
          ? field.value.slice(field.selectionStart, field.selectionEnd)
          : String(globalThis.getSelection ? getSelection() : "");
        if (!text) return copied;
        call("clipboard.write", { text }).catch(() => {});
        return true;
      };
    }
    const clipboard = navigator && navigator.clipboard;
    if (clipboard && typeof clipboard.writeText === "function") {
      const writeText = clipboard.writeText.bind(clipboard);
      clipboard.writeText = (text) => writeText(text).catch((error) =>
        call("clipboard.write", { text: String(text) }).then((reply) => {
          if (!(reply && reply.ok)) throw error;
        }));
    }
  } catch (e) {}

  // === 5. SameSite bridge for host-permitted fetches ===================
  // Chrome exempts an extension's host-permitted requests from SameSite
  // cookie enforcement; WebKit doesn't, so a background fetch to a site
  // whose session cookie is SameSite=Lax arrives logged-out (Surfshark's
  // token exchange 401'd exactly here — proven by replaying the call
  // natively with cookies attached, which returned 200). When the target
  // host holds Lax/Strict cookies the fetch is performed natively with
  // them attached; everything else stays on the normal path.
  try {
    const nativeFetch = globalThis.fetch;
    if (typeof nativeFetch === "function" && typeof Request === "function") {
      const bridgeByHost = new Map();  // host -> {bridge: Promise<boolean>, at}, shared by fetches in flight
      globalThis.fetch = async function (input, init) {
        let refused = false;
        try {
          // from a clone: a Request built from the caller's would take its body, and the caller's fetch would then throw
          const probe = new Request(input instanceof Request ? input.clone() : input, init);
          if (/^https?:/.test(probe.url) && probe.credentials !== "omit") {
            const host = new URL(probe.url).host;
            let cached = bridgeByHost.get(host);
            if (!cached || Date.now() - cached.at > 10000) {
              cached = { at: Date.now(), bridge: call("fetch.needsBridge", { url: probe.url })
                .then((answer) => !!(answer && answer.bridge), () => false) };
              bridgeByHost.set(host, cached);
            }
            if (await cached.bridge) {
              const method = probe.method || "GET";
              const bodyBase64 = method !== "GET" && method !== "HEAD"
                ? base64(await probe.clone().arrayBuffer()) : null;
              const headers = {};
              probe.headers.forEach((value, key) => { headers[key] = value; });
              const reply = await call("fetch.perform",
                { url: probe.url, method, headers, bodyBase64 });
              if (reply && reply.networkError) {
                refused = true;
              } else if (reply && typeof reply.status === "number") {
                const bytes = reply.bodyBase64 ? Uint8Array.fromBase64(reply.bodyBase64) : null;
                return new Response(bytes, {
                  status: reply.status,
                  statusText: reply.statusText || "",
                  headers: reply.headers || {},
                });
              } else {
                report("fetch-bridge", "bridge failed for " + probe.url + ", falling through");
              }
            }
          }
        } catch (e) {
          report("fetch-bridge", (e && e.message) || String(e));
        }
        // a redirect out of the extension's reach fails as Chrome's CORS check would, unretried
        if (refused) throw new TypeError("Failed to fetch");
        return nativeFetch.apply(this, arguments);
      };
    }
  } catch (e) {}

  // relay content-script diagnostics (they have no native channel) and
  // report what the runtime says about this context, which is how a
  // "you look like a private window" refusal gets diagnosed
  try {
    api.runtime.onMessage?.addListener((message) => {
      const relayed = message && message.__artemisCompatLog;
      // a content world relays its console reports and nothing else
      if (relayed && relayed.artemisCompat === "log") {
        try { api.runtime.sendNativeMessage(NATIVE_ID, relayed); } catch (e) {}
      }
    });
  } catch (e) {}

  // the relays above reach no listener of the extension's own
  const relay = (message) => !!(message && message.__artemisCompatLog);
  // a worker woken by a message gets it as soon as its script has run: one that adds onMessage
  // after an await (Zotero) would miss it, so in its first 5 s a message waits up to 5 s for one
  if (typeof ServiceWorkerGlobalScope === "function" && globalThis instanceof ServiceWorkerGlobalScope
      && api.runtime.onMessage && typeof setTimeout === "function") {
    const event = api.runtime.onMessage, { addListener } = event;
    const filtered = admitting(event, (args) => !relay(args[0]));
    const listeners = new Set(), waiting = [], started = Date.now();
    hookEvents("runtime", (name) => name !== "onMessage" ? null : {
      addListener: (fn, ...rest) => {
        filtered.addListener(fn, ...rest);
        if (typeof fn === "function") listeners.add(fn);
        waiting.splice(0).forEach((deliver) => deliver());
      },
      removeListener: (fn) => { listeners.delete(fn); filtered.removeListener(fn); },
      hasListener: filtered.hasListener,
    });
    addListener.call(event, (message, sender) => {
      if (relay(message) || listeners.size || Date.now() - started > 5000) return;
      return new Promise((resolve) => {
        const deliver = () => {
          let pending = false;
          for (const fn of [...listeners]) {
            try {
              const result = fn(message, sender, resolve);
              if (result && typeof result.then === "function") result.then(resolve, () => resolve());
              pending = pending || result === true || (result && typeof result.then === "function");
            } catch (e) {}
          }
          if (!pending) resolve();
        };
        waiting.push(deliver);
        setTimeout(() => { if (waiting.includes(deliver)) resolve(); }, 5000);
      });
    });
  } else if (api.runtime && api.runtime.onMessage) {
    hookEvents("runtime", (name, event) => name === "onMessage" ? admitting(event, (args) => !relay(args[0])) : null);
  }

  // === 4. declarativeNetRequest =======================================
  // WebKit compiles every enabled ruleset into one content-rule-list and
  // fails the whole atomic batch over a single rule it can't translate.
  // Extensions leave that rejection unhandled, which kills their init chain.
  const dnr = api.declarativeNetRequest;
  if (dnr) {
    // Chrome's global static-rule pool; ExtensionCompat trims what WebKit can't hold
    if (typeof dnr.getAvailableStaticRuleCount !== "function") {
      dnr.getAvailableStaticRuleCount = (cb) => settle(cb, Promise.resolve(30000));
    }
    // native rewrites the ruleset's file; WebKit reads it again when the ruleset is enabled anew
    const staticRules = (options) => call("rules.static", options || {}).then((reply) => {
      if (!reply || reply.error) throw new Error((reply && reply.error) || "Static rules are unavailable.");
      return reply.disabled || [];
    });
    if (typeof dnr.getDisabledRuleIds !== "function") {
      dnr.getDisabledRuleIds = (options, cb) => settle(cb, staticRules({ rulesetId: options && options.rulesetId }));
    }
    if (typeof dnr.updateStaticRules !== "function") {
      dnr.updateStaticRules = (options, cb) => settle(cb, staticRules(options)
        .then(() => dnr.getEnabledRulesets())
        .then((ids) => ids.includes(options.rulesetId)
          ? dnr.updateEnabledRulesets({ enableRulesetIds: [options.rulesetId] }) : undefined)
        .then(() => undefined));
    }
    const badRuleIndex = (error) => {
      const message = error && error.message ? error.message : String(error || "");
      const match = /rule at index (\d+)/.exec(message);
      return match ? Number(match[1]) : -1;
    };
    // WebKit's rule regex has no alternation and no \d \w \s. a regexFilter using them is spelt
    // out, one rule per branch: the first under the rule's own id, the rest under ids the
    // extension never sees
    const splitBase = 1e9, lastBase = 15e8, splitMost = 16;
    const sets = { d: "0-9", w: "A-Za-z0-9_", s: " \\t\\n\\r\\f" }, capture = "\u0001";
    const spelledOut = (source) => {
      let at = 0;
      const branches = (nested) => {
        const done = [];
        let open = [""];
        const add = (parts) => { open = open.flatMap((head) => parts.map((part) => head + part)); };
        while (at < source.length) {
          const c = source[at];
          if (c === ")") { if (!nested) throw 0; break; }
          if (c === "|") { done.push(...open); open = [""]; at++; }
          else if (c === "\\") {
            const name = source[at + 1] || "", set = sets[name.toLowerCase()];
            add([set ? (name in sets ? "[" : "[^") + set + "]" : c + name]); at += 2;
          } else if (c === "[") {
            const set = /^\[\^?\]?(?:\\.|[^\]\\])*\]/.exec(source.slice(at));
            if (!set) throw 0;
            add([set[0].replace(/\\(.)/g, (whole, name) => sets[name] || whole)]); at += set[0].length;
          } else if (c === "(") {
            const head = /^\((\?:)?/.exec(source.slice(at))[0];
            at += head.length;
            if (source[at] === "?") throw 0;
            const inner = branches(true);
            if (source[at++] !== ")") throw 0;
            const count = /^(?:[*+?]|\{\d+(?:,\d*)?\})?\??/.exec(source.slice(at))[0];
            at += count.length;
            // a repeated choice has no finite list of branches; an optional one does
            if (inner.length > 1 && count && count[0] !== "?") throw 0;
            add(inner.map((body) => head === "(" || count
              ? (head === "(" ? capture : head) + body + ")" + count : body));
          } else { add([c]); at++; }
          if (done.length + open.length > splitMost) throw 0;
        }
        // a group captured inside one branch would change number once the branches part
        if (done.length && done.concat(open).some((branch) => branch.includes(capture))) throw 0;
        return done.concat(open);
      };
      try {
        const all = branches(false);
        return at === source.length ? all.map((branch) => branch.split(capture).join("(")) : null;
      } catch (e) { return null; }
    };
    const splittable = (id) => Number.isInteger(id) && id > 0 && id < (lastBase - splitBase) / splitMost;
    // part n of rule `id`, held last or not: under the ids above where they fit, else from keyedBase on,
    // in rows keyed by ownKey. `part` reads one back as [rule id, n, last]
    const keyedBase = 2 ** 32, ownKey = "artemisOwnId", lastRows = 21e8;
    const placeable = (id) => Number.isInteger(id) && id > 0 && id < 2 ** 47;
    // on the domains it excludes WebKit stops at such a rule, and rules of one priority run in id order, redirects in
    // reverse where the manifest says so: a rule that excludes domains is held to run after every rule that doesn't
    const isRedirect = (rule) => !!rule.action && rule.action.type === "redirect";
    const excludesDomains = (rule) => ((rule.condition || {}).excludedRequestDomains || []).length > 0;
    const heldLast = (rule) => placeable(rule.id)
      && excludesDomains(rule) !== (isRedirect(rule) && !!manifest.artemis_later_redirects_first);
    const piece = (id, last, n) => !placeable(id) || !last && !n && id < splitBase ? id
      : splittable(id) ? (last ? lastBase : splitBase) + id * splitMost + n
        : keyedBase + id * 2 * splitMost + (last ? splitMost : 0) + n;
    const part = (at) => at >= keyedBase
      ? [(at - keyedBase - at % (2 * splitMost)) / (2 * splitMost), at % splitMost, Math.floor(at / splitMost) % 2]
      : at >= splitBase && at < sessionBase
        ? [Math.floor((at - splitBase) % (lastBase - splitBase) / splitMost), at % splitMost, +(at >= lastBase)] : [at, 0, 0];
    // WebKit ignores requestDomains beside a regexFilter: a regex that matches any site
    // would then fire on every site, so such a rule is left out
    const everywhere = (condition) => {
      if (typeof condition.regexFilter !== "string" || !(condition.requestDomains || []).length) return false;
      try {
        return new RegExp(condition.regexFilter, condition.isUrlFilterCaseSensitive ? "" : "i")
          .test("https://artemis-probe.invalid/");
      } catch (e) { return false; }
    };
    const split = (options) => {
      if (!options || typeof options !== "object") return options;
      const kept = (options.addRules || []).filter((rule) => !rule || !rule.condition || !everywhere(rule.condition));
      if (options.addRules && kept.length < options.addRules.length) {
        report("dnr", "left out " + (options.addRules.length - kept.length)
          + " rules whose regexFilter would match beyond their requestDomains");
      }
      const addRules = kept.flatMap((rule) => {
        if (!rule || !rule.condition) return [rule];
        const condition = Object.assign({}, rule.condition);
        const excludes = (condition.excludedRequestDomains || []).length > 0;
        // WebKit compiles no list holding a rule with both of these and no excludedRequestMethods;
        // given the same methods there, its stop on the excluded domains covers just those
        if (excludes && condition.requestMethods && !condition.excludedRequestMethods) {
          condition.excludedRequestMethods = condition.requestMethods;
        }
        const filter = condition.regexFilter;
        const spelt = typeof filter === "string" && /[|]|\\[dwsDWS]/.test(filter) ? spelledOut(filter) : null;
        const parts = spelt && (spelt.length === 1 || placeable(rule.id)) ? spelt : null;
        const last = heldLast(rule);
        return (parts || [filter]).map((branch, n) => Object.assign({}, rule, {
          id: piece(rule.id, last, n),
          condition: parts ? Object.assign({}, condition, { regexFilter: branch }) : condition,
        }));
      });
      const removeRuleIds = (options.removeRuleIds || []).flatMap((id) => placeable(id)
        ? Array.from({ length: 2 * splitMost }, (_, n) => piece(id, n >= splitMost, n % splitMost)) : [id]);
      return Object.assign({}, options, options.addRules && { addRules }, options.removeRuleIds && { removeRuleIds });
    };
    const unsplit = (rules) => rules.flatMap((rule) => {
      const [id, n] = part(rule.id);
      return n ? [] : [id === rule.id ? rule : Object.assign({}, rule, { id })];
    });
    // session rules are held as dynamic rules that carry their own id under sessionKey, numbered
    // in id order from sessionBase. only ids set since the context loaded read as present; the rest
    // stay in force, so a set that repeats them compiles nothing, until the purge drops them
    const sessionBase = 2e9, sessionKey = "artemisSessionId";
    const getDynamic = dnr.getDynamicRules, updateDynamic = dnr.updateDynamicRules, updateRulesets = dnr.updateEnabledRulesets;
    const held = () => Promise.resolve(getDynamic.call(dnr))
      .then((rules) => (rules || []).filter((rule) => sessionKey in rule), () => []);
    // a redirect stored for the opposite order, under the id it has in this one
    const placed = (rule) => {
      const [id, n, last] = part(rule.id), now = isRedirect(rule) && +heldLast(Object.assign({}, rule, { id }));
      return now === false || now === last ? rule : Object.assign({}, rule, { id: piece(id, now, n) });
    };
    const asKeyed = (key) => ({ [key]: id, ...rule }) => placed(Object.assign(rule, { id })), asSession = asKeyed(sessionKey);
    const order = (a, b) => part(a.id)[2] - part(b.id)[2] || a.id - b.id;
    const stored = (rules) => rules.sort(order)
      .map((rule, n) => Object.assign({}, rule, { id: sessionBase + 1 + n, [sessionKey]: rule.id }));
    // own parts from keyedBase on: held last from lastRows, the rest in splitBase rows no part numbered above takes
    const keyed = (rules) => rules.sort(order).map((rule, n) => Object.assign({}, rule, {
      id: part(rule.id)[2] ? lastRows + n : splitBase + n * splitMost, [ownKey]: rule.id,
    }));
    // WebKit's own rows as the parts they hold. a row past splitBase no part could be (a later part has a regexFilter,
    // a held-last one excludes domains) was stored as is, by an earlier shim, for an own id that far
    const ownRows = (rows) => rows.filter((rule) => !(sessionKey in rule));
    const pieces = (rows) => ownRows(rows).map((rule) => {
      if (ownKey in rule) return asKeyed(ownKey)(rule);
      const [id, n, last] = part(rule.id), condition = rule.condition || {};
      const regex = typeof condition.regexFilter === "string";
      return rule.id < splitBase || id > 0 && (last ? (excludesDomains(rule) || isRedirect(rule)) && (!n || regex) : n && regex)
        ? placed(rule) : Object.assign({}, rule, { id: piece(rule.id, heldLast(rule), 0) });
    });
    // the ids set since load, after applying `change`; null where native can't say, and all count
    const sessionLive = (change) => call("sessionRules.live", change || {})
      .then((reply) => reply && Array.isArray(reply.live) ? new Set(reply.live) : null, () => null);
    let sessionQueue = Promise.resolve();
    const queued = (run) => (sessionQueue = sessionQueue.then(run, run));
    // a background holds its dynamic writes in its first 5 s, each resolving once the app counts it; they
    // land as one write 500 ms after the last, by 3 s after the first; its other pages wait for that
    const holdRules = /*@holdRules*/false, background = inBackground;
    let holdUntil = holdRules && background ? Date.now() + 5000 : 0;
    // a background starting holds nothing yet, whatever one before it left counted
    if (holdUntil) call("rules.held", { fresh: true }).catch(() => {});
    const landed = holdRules && !background ? () => call("rules.settled").catch(() => {}) : () => {};
    let waiting = null;
    let journalKeys = 0;
    // what a cut write would lose, kept by the app: as `target`, the own rows the store held after the last answered
    // write; by key, each dynamic call and each of the background's rulesets calls not yet answered. the reply, or null
    const journal = (change) => !holdRules ? Promise.resolve(null) : call("rules.journal", change).then((reply) => {
      if (reply && reply.full) report("dnr", "rule journal past its cap and emptied: a cut now loses what it cuts");
      return reply || null;
    }, () => null);
    // WebKit answers every rule whatever the filter; Chrome only those under filter.ruleIds
    dnr.getDynamicRules = (filter, callback) => {
      if (typeof filter === "function") { callback = filter; filter = {}; }
      const ids = filter && filter.ruleIds, ops = waiting ? waiting.ops.slice() : [];
      burst = null;
      return settle(callback, queued(() => Promise.resolve(landed()).then(() => getDynamic.call(dnr)))
        .then((rules) => unsplit([...merge(rules || [], ops).own.values()])
          .filter((rule) => !ids || ids.includes(rule.id))));
    };
    dnr.getSessionRules = (filter, callback) => {
      if (typeof filter === "function") { callback = filter; filter = {}; }
      const ids = filter && filter.ruleIds;
      burst = null;
      return settle(callback, queued(() => Promise.all([sessionLive(), held()]))
        .then(([live, rules]) => unsplit(rules.map(asSession).filter((rule) => !live || live.has(rule.id)))
          .filter((rule) => !ids || ids.includes(rule.id))));
    };
    // one writer at a time across the extension's pages and background, each reading what the last one wrote;
    // the writer says every 10 s that it still holds its turn
    const inTurn = (work) => call("rules.lock", {}).then((reply) => reply && reply.turn, () => undefined).then((turn) => {
      const keep = typeof setInterval === "function" && setInterval(() => call("rules.keep", { turn }).catch(() => {}), 10000);
      return Promise.resolve().then(work).finally(() => {
        if (keep) clearInterval(keep);
        call("rules.unlock", { turn }).catch(() => {});
      });
    });
    if (typeof setTimeout === "function") setTimeout(() => queued(() => inTurn(() => Promise.all([sessionLive(), held()])
      .then(([live, rules]) => live && rules.map(asSession).some((rule) => !live.has(rule.id)) && updateDynamic.call(dnr, {
        removeRuleIds: rules.map((rule) => rule.id),
        addRules: stored(rules.map(asSession).filter((rule) => live.has(rule.id))),
      })).then(read).then((rules) => rules.some(isRedirect) && commit([])))
      .catch((error) => { if (!stuck && stuckBy(error)) stuck = Date.now(); })), 20000);
    // resend without the rule WebKit named, a partial write beating none, unless `kept` holds it; settles to how it went
    const attempt = (send, options, kept = () => false, dropped = 0) => {
      let pending;
      try { pending = send.call(dnr, options); } catch (e) { pending = Promise.reject(e); }
      return Promise.resolve(pending).then(() => ({ dropped, sent: options }), (error) => {
        const index = badRuleIndex(error), rules = options && options.addRules;
        return index >= 0 && dropped < 50 && Array.isArray(rules) && index < rules.length && !kept(rules[index])
          ? attempt(send, Object.assign({}, options, {
            addRules: rules.slice(0, index).concat(rules.slice(index + 1)),
          }), kept, dropped + 1)
          : { dropped, error };
      });
    };
    const told = (name, { dropped, error }) => {
      if (error) {
        report("dnr", name + " failed" + (dropped ? " after dropping " + dropped + " unsupported rules" : "")
          + ": " + (error && error.message ? error.message : error));
      } else if (dropped) report("dnr", name + " dropped " + dropped + " rules WebKit cannot hold");
    };
    const canon = (rule) => JSON.stringify(rule, (key, value) => value && typeof value === "object" && !Array.isArray(value)
      ? Object.fromEntries(Object.keys(value).sort().map((name) => [name, value[name]])) : value);
    // the dynamic and session writes asked since the last read, before a write starts, reach WebKit
    // as one write in the order asked, or as none when the rules come out the same
    let burst = null;
    // `ops` over WebKit's `rules` in order: the dynamic and session rules they leave, and the ops refused
    const merge = (rules, ops) => {
      const own = new Map(pieces(rules).map((rule) => [rule.id, rule]));
      const session = new Map(rules.filter((rule) => sessionKey in rule).map(asSession).map((rule) => [rule.id, rule]));
      const refused = [];
      for (const op of ops) {
        const into = op.session ? session : own, added = (op.options.addRules || []).filter(Boolean);
        const removed = new Set(op.options.removeRuleIds || []);
        const ids = added.map((rule) => part(rule.id)).filter(([, n]) => !n).map(([id]) => id);
        // as in Chrome, a dynamic write adding an id still held is refused whole and changes nothing
        const kept = op.session || !ids.length ? new Set() : new Set([...into.keys()]
          .filter((at) => !removed.has(at)).map(part).filter(([, n]) => !n).map(([id]) => id));
        const clash = op.session ? undefined : ids.find((id, n) => ids.indexOf(id) !== n || kept.has(id));
        if (clash !== undefined) {
          refused.push([op, new Error("Rule with id " + clash + " does not have a unique ID.")]);
          continue;
        }
        removed.forEach((id) => into.delete(id));
        added.forEach((rule) => into.set(rule.id, rule));
      }
      return { own, session, refused };
    };
    // the rows WebKit stores for what `merge` leaves
    const rows = (own, session) => {
      const mine = [...own.values()], far = (rule) => rule.id >= keyedBase;
      return mine.filter((rule) => !far(rule)).concat(keyed(mine.filter(far)), stored([...session.values()]));
    };
    // a write WebKit's store refuses past its savepoint leaves the store open on it, and what lands after is
    // lost when it closes; a write emptying the store closes it, so a stuck store is rewritten whole
    let stuck = 0;
    const stuckBy = (error) => /Failed to (delete rules from|add) dynamic rule/.test(error = String(error && error.message || error))
      && !/Maximum number/.test(error);
    // a write WebKit cannot load even after rolling it back leaves the store open too
    const unloaded = (error) => /Unable to load declarativeNetRequest rules/.test(String(error && error.message || error));
    const read = () => Promise.resolve().then(() => getDynamic.call(dnr)).then((rules) => rules || []);
    // two reads of the store agree; a rule as asked can read back otherwise
    const same = (a, b) => {
      const index = new Map(a.map((rule) => [rule.id, canon(rule)]));
      return a.length === b.length && b.every((rule) => index.get(rule.id) === canon(rule));
    };
    // a rule read from the store is never dropped: a rewrite WebKit refuses one of fails whole
    const whole = (from, to, kept = () => true) => attempt(updateDynamic, { removeRuleIds: from.map((rule) => rule.id), addRules: to }, kept);
    // a failed write whose delete emptied the store closed it and kept what it inserted: `base` goes back,
    // answering whether the store had changed
    const restore = (base) => read().then((now) => !same(now, base)
      && whole(now, base).then((back) => { stuck = back.error ? stuck || Date.now() : 0; return true; }));
    // `ops` over `rules`, their calls marked sent in this turn; a journal without a target gets `rules` as one
    const marked = (rules, ops) => {
      const keyed = ops.filter((op) => op.key);
      return Promise.all(keyed.map((op) => op.journaled)).then((replies) => keyed.length && journal({
        sent: keyed.map((op) => op.key), ...(replies.some((reply) => reply && reply.ok && !reply.target) ? { put: { target: ownRows(rules) } } : {}),
      })).then(() => merge(rules, ops));
    };
    // `ops` over a stuck store in one whole write, tried while refused until 2 s after it stuck
    const cure = (ops) => read().then((rules) => marked(rules, ops).then(({ own, session, refused }) => {
      const to = rows(own, session);
      if (!rules.length && !to.length) return { outcome: { dropped: 0 }, refused };
      const known = new Set(rules.map(({ id, ...rule }) => canon(rule)));
      // an empty store has nothing to remove: the rules land in it first, and the rewrite removes what that left,
      // WebKit removing only ids its last load found
      const sent = rules.length ? whole(rules, to, ({ id, ...rule }) => known.has(canon(rule)))
        : attempt(updateDynamic, { addRules: to }).then((first) => first.error ? first : read().then((now) => now.length
          ? whole(now, first.sent.addRules).then((outcome) => Object.assign(outcome, { dropped: first.dropped }))
          : { dropped: first.dropped, sent: { removeRuleIds: [], addRules: [] } }));
      return sent.then((outcome) => read().then((now) => {
        const ids = new Set(now.map((rule) => rule.id));
        // cured only by a rewrite whose delete emptied the store, closing it, and that reads back as sent
        if (!outcome.error && outcome.sent.removeRuleIds.length && now.length === outcome.sent.addRules.length
          && outcome.sent.addRules.every((rule) => ids.has(rule.id))) {
          stuck = 0;
          return { outcome, refused, now };
        }
        const failed = outcome.error ? outcome : { dropped: outcome.dropped, error: "WebKit's store kept none of it" };
        if (!same(now, rules)) return restore(rules).then(() => ({ outcome: failed, refused }));
        return outcome.error && stuckBy(outcome.error) && Date.now() - stuck < 2000
          ? new Promise((next) => setTimeout(next, 100)).then(() => cure(ops))
          : { outcome: failed, refused };
      }));
    }));
    const commit = (ops) => (stuck ? cure(ops) : read().then((rules) => marked(rules, ops).then(({ own, session, refused }) => {
      const before = new Map(rules.map((rule) => [rule.id, rule]));
      const after = new Map(rows(own, session).map((rule) => [rule.id, rule]));
      // an untouched dynamic rule comes back as the very object read; session, keyed and split rows are copies
      const changed = (a, b) => a !== b && canon(a) !== canon(b);
      const removeRuleIds = [...before.keys()].filter((id) => !after.has(id) || changed(after.get(id), before.get(id)));
      const addRules = [...after.values()].filter((rule) => !before.has(rule.id) || changed(rule, before.get(rule.id)));
      const sent = removeRuleIds.length || addRules.length
        ? attempt(updateDynamic, { removeRuleIds, addRules }) : Promise.resolve({ dropped: 0 });
      // WebKit reports a write whose rules fail to compile as landed, its store left open on it and reading as before
      const rolledBack = (now, sent) => {
        const read = new Map(now.map((rule) => [rule.id, rule]));
        return sent.addRules.some((rule) => !read.has(rule.id) || canon(read.get(rule.id)) === canon(before.get(rule.id)))
          || removeRuleIds.some((id) => !after.has(id) && read.has(id));
      };
      return sent.then((outcome) => !outcome.error ? outcome.sent
        ? read().then((now) => rolledBack(now, outcome.sent) ? (stuck = Date.now(), cure(ops)) : { outcome, refused, now })
        : { outcome, refused }
        : (rules.length && removeRuleIds.length === rules.length ? restore(rules) : Promise.resolve(false))
          .then((changed) => changed || !stuckBy(outcome.error) && !unloaded(outcome.error) ? { outcome, refused }
            : (stuck = Date.now(), cure(ops))));
    }))).then(({ outcome, refused, now }) => {
      const merged = ops.filter((op) => !refused.some(([each]) => each === op));
      // a merged write WebKit refuses, but for a stuck store, is retried call by call, refused calls too: each
      // gets its own outcome, and a session call's ids read as set only once its write lands
      const retried = outcome.error && !(stuck && stuckBy(outcome.error)) && ops.length > 1;
      const keys = retried ? [] : ops.map((op) => op.key).filter(Boolean);
      // the calls leave the journal answered, and what landed becomes the target
      const journaled = keys.length && journal({ remove: keys, ...(now && !outcome.error ? { put: { target: ownRows(now) } } : {}) });
      return retried
        ? ops.reduce((chain, op) => chain.then(() => commit([op])).catch((error) => {
          if (op.key) journal({ remove: [op.key] });
          if (!op.settled) { told(op.name, { dropped: 0, error }); op.settle(); }
        }), Promise.resolve())
        : Promise.resolve(journaled).then(() => outcome.error ? null : merged.reduce((chain, op) => op.session ? chain.then(() => sessionLive({
          remove: op.options.removeRuleIds || [], add: (op.options.addRules || []).filter(Boolean).map((rule) => rule.id),
        })) : chain, Promise.resolve())).then(() => {
          if (merged.length) told(merged.map((op) => op.name).join(" + "), outcome);
          merged.forEach((op) => op.settle());
          refused.forEach(([op, error]) => { told(op.name, { dropped: 0, error }); op.settle(); });
        });
    });
    // a call told it failed leaves the journal
    const run = (ops) => inTurn(() => commit(ops)).catch((error) => {
      const keys = ops.map((op) => op.key).filter(Boolean);
      if (keys.length) journal({ remove: keys });
      ops.filter((each) => !each.settled).forEach((each) => { told(each.name, { dropped: 0, error }); each.settle(); });
    });
    const settling = (op, resolve) => Object.assign(op, { settle: () => { op.settled = true; resolve(); } });
    const enqueue = (op) => new Promise((resolve) => {
      if (!burst) {
        const ops = burst = [];
        queued(() => new Promise((next) => typeof setTimeout === "function" ? setTimeout(next, 0) : next())
          .then(() => ops.some((op) => !op.session) ? landed() : null).then(() => { burst = null; return run(ops); }));
      }
      burst.push(settling(op, resolve));
    });
    const hold = (op) => new Promise((resolve) => {
      if (!waiting) {
        waiting = { ops: [], cap: setTimeout(land, 3000) };
        openPushPort(true);
        waiting.known = call("rules.held", { add: 1 });
        waiting.known.catch(() => {});
      }
      clearTimeout(waiting.quiet);
      waiting.quiet = setTimeout(land, Date.now() < holdUntil ? 500 : 0);
      waiting.ops.push(settling(op, resolve));
    });
    const land = () => {
      if (!waiting) return Promise.resolve();
      const { ops, cap, quiet } = waiting;
      waiting = null;
      burst = null;
      clearTimeout(cap);
      clearTimeout(quiet);
      call("rules.held", { add: -1, landing: 1 }).catch(() => {});
      return queued(() => run(ops)).then(() => {
        // an open port can keep a background from idling out
        if (pushPort && !pushWanted && !waiting) { pushPort.disconnect(); pushPort = null; }
        return call("rules.held", { landing: -1 }).catch(() => {});
      });
    };
    // asked before the extension's code runs, a module's top level too, and replayed first in the queue: a cut journal
    // puts the store back as the target held it, but for the rules a page wrote since, and lays its calls over that,
    // one write; pages wait until it is replayed. a write that landed before the cut is undone and redone
    const started = holdUntil && call("rules.journal", { start: true });
    if (started) queued(() => started.then((reply) => {
      const { target, ...asked } = reply && reply.entries || {}, seq = (key) => key.split(".").map(Number);
      const keys = Object.keys(asked).sort((a, b) => seq(a)[0] - seq(b)[0] || seq(a)[1] - seq(b)[1]);
      if (!target && !keys.length) return;
      call("rules.held", { landing: 1 }).catch(() => {});
      return inTurn(() => read().then((rules) => {
        const own = new Map(pieces(rules).map((rule) => [rule.id, canon(rule)]));
        const want = new Map(pieces(target || []).map((rule) => [rule.id, rule]));
        const later = new Set(reply.later || []), back = target ? {
          removeRuleIds: [...own.keys()].filter((id) => !later.has(part(id)[0]) && (!want.has(id) || canon(want.get(id)) !== own.get(id))),
          addRules: [...want.values()].filter((rule) => !later.has(part(rule.id)[0]) && own.get(rule.id) !== canon(rule)),
        } : {};
        return commit([{ name: "replay", options: back }].concat(keys.filter((key) => !asked[key].rulesets).map((key) => ({
          name: "updateDynamicRules", options: split(asked[key].options) || {},
        }))).map((op) => settling(op, () => {})));
      })).then(() => keys.filter((key) => asked[key].rulesets).reduce((chain, key) => chain
        .then(() => attempt(updateRulesets, asked[key].options)).then((outcome) => told("updateEnabledRulesets", outcome)), Promise.resolve()))
        .catch((error) => report("dnr", "rule journal replay failed: " + error)).then(() => journal({ replayed: true }))
        .finally(() => call("rules.held", { landing: -1 }).catch(() => {}));
    }).catch(() => {}));
    // native lands them before it unloads the background or quits; writes after that go straight
    if (holdUntil) pushHandlers.set("rules.land", () => { holdUntil = 0; land(); });
    if (holdRules && api.runtime && typeof api.runtime.reload === "function") {
      const reload = api.runtime.reload, flushed = () => background ? Promise.all([land(), queued(() => {})]) : landed();
      api.runtime.reload = (...args) => { holdUntil = 0; flushed().then(() => reload.apply(api.runtime, args)); };
    }
    // native drops a page's write count 30 s without word, so this page speaks for its unfinished writes every 10 s
    let writing = 0, speaking = null;
    const writer = Math.random().toString(36).slice(2) + Date.now().toString(36);
    const counted = (add) => {
      writing += add;
      call("rules.writing", { add, writer }).catch(() => {});
      if (writing > 0 && !speaking && typeof setInterval === "function") {
        speaking = setInterval(() => call("rules.writing", { add: 0, writer }).catch(() => {}), 10000);
      } else if (!writing && speaking) {
        clearInterval(speaking);
        speaking = null;
      }
    };
    for (const name of ["updateEnabledRulesets", "updateDynamicRules", "updateSessionRules"]) {
      const original = dnr[name];
      if (typeof original !== "function") continue;
      dnr[name] = function (...args) {
        const callback = typeof args[args.length - 1] === "function" ? args.pop() : null;
        const options = name === "updateEnabledRulesets" ? args[0] : split(args[0]) || {};
        // a held write counts as unfinished through rules.held
        const dynamic = name === "updateDynamicRules", early = dynamic && Date.now() < holdUntil;
        const held = early || dynamic && waiting;
        const rulesets = name === "updateEnabledRulesets";
        const key = (dynamic || rulesets && background) && holdRules
          ? Math.floor(performance.timeOrigin + performance.now()) + "." + journalKeys++ + "." + Math.random().toString(36).slice(2) : undefined;
        const journaled = key && journal({ put: { [key]: { rulesets, options: args[0] } }, ...(background ? {} : { page: true }) });
        // a session write joins the held ones and lands them now: one write, in the order asked
        const joins = !held && name === "updateSessionRules" && waiting;
        if (!held) counted(1);
        // a rulesets call goes after a cut journal's replay, as dynamic writes do
        const lands = rulesets
          ? queued(() => Promise.resolve(landed()).then(() => journaled).then(() => attempt(original, options)))
            .then((outcome) => { told(name, outcome); return key && journal({ remove: [key] }); }).then(() => {})
          : (held || joins ? hold : enqueue)({ name, session: name === "updateSessionRules", options, key, journaled });
        // told stored once native counts it held and has it journalled, so an unload lands it or the next background does
        const known = early && Promise.all([waiting.known, journaled])
          .then(([reply, kept]) => reply && reply.ok && kept && kept.ok ? undefined : lands, () => lands);
        if (joins) land();
        if (!held) lands.finally(() => counted(-1));
        // a refused write is reported, and still resolves
        return (early ? known : lands).then(() => { if (callback) { try { callback(); } catch (e) {} } });
      };
    }
    // WebKit answers getMatchedRules without the `rule` a caller buckets on,
    // so a blocking panel reads 0 however much was blocked. native keeps the
    // real ledger of blocked requests for the page and answers from it.
    if (typeof dnr.getMatchedRules === "function") {
      dnr.getMatchedRules = function (filter, callback) {
        if (typeof filter === "function") { callback = filter; filter = {}; }
        const asked = filter || {};
        // native keeps the ledger of the active tab only; any other tab reads empty
        const active = asked.tabId === undefined || !api.tabs ? Promise.resolve(true)
          : Promise.resolve(api.tabs.query({ active: true, currentWindow: true }))
            .then((tabs) => !!tabs && tabs.some((tab) => tab.id === asked.tabId), () => false);
        return active.then((ours) => ours ? call("dnr.matchedRules", {
          tabId: asked.tabId, minTimeStamp: asked.minTimeStamp,
        }) : { rulesMatchedInfo: [] }).then((reply) => {
          const result = { rulesMatchedInfo: (reply && reply.rulesMatchedInfo) || [] };
          if (callback) { try { callback(result); } catch (e) {} }
          return result;
        }, () => {
          const empty = { rulesMatchedInfo: [] };
          if (callback) { try { callback(empty); } catch (e) {} }
          return empty;
        });
      };
    }

    // the enabled set is WebKit's, not the manifest's: a failed compile rolls
    // it back and an extension can disable rulesets across a restart
    try {
      Promise.resolve(dnr.getEnabledRulesets()).then((ids) => {
        report("dnr", "enabled rulesets: " + ((ids && ids.length) ? ids.join(", ") : "none"));
      }, () => {});
    } catch (e) {}
  }

  // Firefox packages ask which Firefox they run in; Chrome ones treat the
  // function's absence as "this is Chrome", so only gecko manifests get it
  // installed from Firefox's store (served as moz-extension:) or declared for Firefox
  const gecko = (manifest.browser_specific_settings || manifest.applications || {}).gecko
    || (location && location.protocol === "moz-extension:");
  if (gecko && typeof api.runtime.getBrowserInfo !== "function") {
    api.runtime.getBrowserInfo = (cb) => settle(cb, Promise.resolve(
      { name: "Firefox", vendor: "Mozilla", version: "140.0", buildID: "20260101000000" }));
  }
  // a Firefox build sees the Firefox it was told it runs in: some pick their code
  // path from the user agent (Browsec). its own pages only; the web never sees it
  if (gecko && navigator && !/Firefox\//.test(navigator.userAgent)) {
    try {
      Object.defineProperty(navigator, "userAgent", {
        value: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:140.0) Gecko/20100101 Firefox/140.0",
        configurable: true,
      });
    } catch (e) {}
  }

  // a permission only Artemis implements is answered by Artemis, the rest by WebKit; one WebKit has
  // never heard of is one this extension doesn't hold
  if (api.permissions) {
    for (const name of ["contains", "request", "remove"]) {
      const original = api.permissions[name];
      if (typeof original !== "function") continue;
      api.permissions[name] = (permissions, cb) => {
        const answer = (async () => {
          const asked = (permissions && permissions.permissions) || [];
          const ours = asked.filter((p) => bridged.includes(p));
          const rest = Object.assign({}, permissions, { permissions: asked.filter((p) => !ours.includes(p)) });
          if (ours.length) {
            const reply = await call("permissions." + name, { names: ours });
            if (reply && reply.error) throw new Error(reply.error);
            if (!(reply && reply.ok)) return false;
            for (const p of ours) name === "remove" ? granted.delete(p) : granted.add(p);
            if (!rest.permissions.length && !(rest.origins && rest.origins.length)) return true;
          }
          try { return await original(rest); } catch (error) {
            if (/not a valid permission/.test(String(error && error.message))) return false;
            throw error;
          }
        })();
        return settle(cb, answer);
      };
    }
  }

  // WebKit refuses a whole filter over one pattern or type it can't parse, where
  // Chrome and Firefox accept them; those are dropped, and a filter left with
  // nothing it can match is never registered
  const parsablePattern = (pattern) => pattern === "<all_urls>"
    || /^(\*|https?|file|chrome-extension|moz-extension|webkit-extension):\/\//.test(pattern);
  const webRequestTypes = new Set(["main_frame", "sub_frame", "stylesheet", "script", "image",
    "font", "object", "xmlhttprequest", "ping", "csp_report", "media", "beacon", "web_manifest",
    "xslt", "other"]);
  const parsableFilter = (filter) => {
    if (!filter || typeof filter !== "object") return filter;
    const urls = Array.isArray(filter.urls) ? filter.urls.filter(parsablePattern) : filter.urls;
    const types = Array.isArray(filter.types)
      ? filter.types.filter((type) => webRequestTypes.has(type)) : filter.types;
    if ((urls && !urls.length) || (types && !types.length)) return null;
    return urls === filter.urls && types === filter.types ? filter
      : Object.assign({}, filter, { urls, types });
  };
  // WebKit names every frame's document main_frame; outside frame 0 it is a sub_frame,
  // so a listener sees that type and is asked for frame documents under either name
  const frameListeners = new WeakMap();  // listener -> the one WebKit holds
  const relabelling = (fn, types) => {
    if (typeof fn !== "function") return fn;
    if (!frameListeners.has(fn)) {
      frameListeners.set(fn, function (details, ...rest) {
        if (details && details.type === "main_frame" && details.frameId !== 0) {
          details = Object.assign({}, details, { type: "sub_frame" });
        }
        if (types && details && !types.includes(details.type)) return;
        return fn.call(this, details, ...rest);
      });
    }
    return frameListeners.get(fn);
  };
  // WebKit sends no webRequest for its own extension's pages, so a tab that completes on one
  // the package lacks (Acrobat's restored chrome-extension://id/https://… tabs) is reported then
  const ownPageLoads = (fn, filter) => {
    const origin = api.runtime && typeof api.runtime.getURL === "function" ? api.runtime.getURL("/") : null;
    const patterns = (filter && Array.isArray(filter.urls) ? filter.urls : [])
      .filter((pattern) => origin && pattern.startsWith(origin))
      .map((pattern) => new RegExp("^" + pattern.replace(/[.+?^${}()|[\]\\]/g, "\\$&").replace(/\*/g, ".*") + "$"));
    if (!patterns.length || !api.tabs || !api.tabs.onUpdated) return;
    api.tabs.onUpdated.addListener((tabId, change, tab) => {
      const url = tab && tab.url;
      if (change.status !== "complete" || !url || !patterns.some((re) => re.test(url))) return;
      const timeStamp = Date.now();
      fn({ tabId, url, frameId: 0, parentFrameId: -1, type: "main_frame", method: "GET",
        requestId: "own-" + timeStamp, timeStamp });
    });
  };
  const filtering = (addListener, own) => function (fn, filter, ...rest) {
    const parsable = parsableFilter(filter);
    if (parsable === null) return;
    const types = parsable && Array.isArray(parsable.types) ? parsable.types : null;
    const asked = types && types.includes("sub_frame") && !types.includes("main_frame")
      ? Object.assign({}, parsable, { types: types.concat("main_frame") }) : parsable;
    if (own && typeof fn === "function") ownPageLoads(fn, parsable);
    return addListener.call(this, relabelling(fn, types), asked, ...rest);
  };
  const unwrapping = (method) => function (fn, ...rest) {
    return method.call(this, frameListeners.get(fn) || fn, ...rest);
  };
  const listenerMethods = (event, own) => typeof event.addListener !== "function" ? null : {
    addListener: filtering(event.addListener, own),
    ...(typeof event.removeListener === "function" && { removeListener: unwrapping(event.removeListener) }),
    ...(typeof event.hasListener === "function" && { hasListener: unwrapping(event.hasListener) }),
  };
  hookEvents("webRequest", (name, event) => listenerMethods(event, name === "onBeforeRequest"));
  // instances WebKit builds later have no own addListener and read the shared prototype
  try {
    // native events are accessors, not own values, so take one by name
    const sample = api.webRequest && api.webRequest.onBeforeRequest;
    const proto = sample && Object.getPrototypeOf(sample);
    const methods = proto && proto !== Object.prototype ? listenerMethods(proto) : null;
    // the prototype's methods are non-writable but configurable, so assignment throws
    if (methods) keep(proto);
    for (const [name, value] of Object.entries(methods || {})) {
      Object.defineProperty(proto, name, { value, writable: true, configurable: true });
    }
  } catch (e) {}
  if (api.webRequest && typeof api.webRequest.handlerBehaviorChanged !== "function") {
    // WebKit keeps no webRequest cache, so there is nothing to flush
    api.webRequest.handlerBehaviorChanged = (cb) => settle(cb, Promise.resolve());
  }
  // Firefox gives `menus` to the "contextMenus" permission as well
  if (!api.menus && api.contextMenus) { try { api.menus = api.contextMenus; } catch (e) {} }
  for (const namespace of ["menus", "contextMenus"]) {
    const menus = api[namespace];
    if (!menus) continue;
    // WebKit takes only its own manifest version's action context, and no null parent
    const actionContext = manifest.manifest_version >= 3 ? "action" : "browser_action";
    const parsable = (properties) => {
      if (!properties || typeof properties !== "object") return properties;
      const copy = Object.assign({}, properties);
      for (const key of ["documentUrlPatterns", "targetUrlPatterns"]) {
        if (Array.isArray(copy[key])) copy[key] = copy[key].filter(parsablePattern);
      }
      if (copy.parentId === null) delete copy.parentId;
      if (Array.isArray(copy.contexts)) {
        copy.contexts = [...new Set(copy.contexts.map((context) =>
          ["action", "browser_action"].includes(context)
            || (context === "page_action" && actionContext === "action") ? actionContext : context))];
      }
      return copy;
    };
    const create = menus.create, update = menus.update, remove = menus.remove, parents = new Map();
    // an id with no item: Chrome rejects in its own words, which extensions match; Firefox ignores it
    const missing = (id) => (error) => {
      if (!/Menu item not found/.test(error && error.message)) throw error;
      if (!gecko) throw new Error("Cannot find menu item with id " + id);
    };
    if (typeof create === "function") {
      menus.create = (properties, cb) => {
        const copy = parsable(properties);
        if (copy && copy.id != null) parents.set(String(copy.id), copy.parentId);
        return create(copy, cb);
      };
    }
    if (typeof update === "function") {
      // WebKit refuses an update that names the parent the item already has (Stands)
      menus.update = (id, properties, cb) => {
        const copy = parsable(properties), parent = copy && copy.parentId;
        const known = parents.get(String(id));
        const moved = () => { if (parent != null) parents.set(String(id), parent); };
        return settle(cb, update(id, copy).then(moved, (error) => {
          if (parent == null || parent === id || (known !== undefined && known !== parent)
            || !/another ancestor/.test(error && error.message)) throw error;
          const rest = Object.assign({}, copy);
          delete rest.parentId;
          return update(id, rest);
        }).catch(missing(id)));
      };
    }
    if (typeof remove === "function") menus.remove = (id, cb) => settle(cb, remove(id).catch(missing(id)));
  }

  // a Firefox build's cookie stores go by Firefox's names, the ones its tabs carry. each incognito
  // window has a jar of its own: a jar keeps the name it was first seen with while it lives, and
  // "firefox-private" goes only to one first seen as the only incognito jar
  let firefoxStores = null;
  if (gecko && api.cookies && typeof api.cookies.getAllCookieStores === "function") {
    const listStores = api.cookies.getAllCookieStores.bind(api.cookies);
    const named = new Map();
    firefoxStores = async () => {
      const stores = (await listStores()) || [];
      for (const id of named.keys()) if (!stores.some((store) => store.id === id)) named.delete(id);
      for (const store of stores) {
        if (named.has(store.id)) continue;
        const name = store.incognito ? "firefox-private" : "firefox-default";
        const alone = stores.filter((each) => !each.incognito === !store.incognito).length === 1;
        named.set(store.id, alone && ![...named.values()].includes(name) ? name : store.id);
      }
      return stores.map((store) => ({ ...store, native: store.id, id: named.get(store.id) }));
    };
    const native = async (details) => {
      if (!details || !/^firefox-(default|private)$/.test(details.storeId || "")) return details;
      const store = (await firefoxStores()).find((each) => each.id === details.storeId);
      if (!store) throw new Error("No cookie store " + details.storeId);
      return { ...details, storeId: store.native };
    };
    const renamed = async (found) => {
      if (!found || typeof found !== "object") return found;
      const names = new Map((await firefoxStores()).map((store) => [store.native, store.id]));
      const one = (cookie) => (cookie && names.has(cookie.storeId)
        ? { ...cookie, storeId: names.get(cookie.storeId) } : cookie);
      return Array.isArray(found) ? found.map(one) : one(found);
    };
    for (const name of ["get", "getAll", "set", "remove"]) {
      const original = api.cookies[name].bind(api.cookies);
      api.cookies[name] = (details, cb) => settle(cb, native(details).then(original).then(renamed));
    }
    api.cookies.getAllCookieStores = (cb) => settle(cb,
      firefoxStores().then((stores) => stores.map(({ native, ...store }) => store)));
  }

  // WebKit fires cookies.onChanged with no details, in bursts; Chrome sends one
  // {removed, cookie, cause} per changed cookie, so diff snapshots of the jar
  if (api.cookies && api.cookies.onChanged) {
    const changed = makeEvent();
    const identity = (c) => [c.storeId, c.domain, c.path, c.name].join("\n");
    let jar = null, running = null, again = false, watching = false;
    const diff = async () => {
      const next = new Map((await api.cookies.getAll({})).map((c) => [identity(c), c]));
      const previous = jar;
      jar = next;
      if (!previous) return;
      for (const [key, old] of previous) {
        const now = next.get(key);
        if (!now) {
          const expired = old.expirationDate !== undefined && old.expirationDate * 1000 <= Date.now();
          changed._fire({ removed: true, cookie: old, cause: expired ? "expired" : "explicit" });
        } else if (JSON.stringify(now) !== JSON.stringify(old)) {
          changed._fire({ removed: true, cookie: old, cause: "overwrite" });
          changed._fire({ removed: false, cookie: now, cause: "explicit" });
        }
      }
      for (const [key, now] of next) {
        if (!previous.has(key)) changed._fire({ removed: false, cookie: now, cause: "explicit" });
      }
    };
    const refresh = () => {
      if (running) { again = true; return; }
      running = diff().catch(() => {}).then(() => {
        running = null;
        if (again) { again = false; refresh(); }
      });
    };
    // a page load changes dozens of cookies, one event each: the jar is read once they pause for
    // 500 ms, and at least every 2 s while they run on
    let pending = null, since = 0;
    const soon = () => {
      if (pending === null) since = Date.now();
      clearTimeout(pending);
      pending = setTimeout(() => { pending = null; refresh(); }, Math.max(0, Math.min(500, since + 2000 - Date.now())));
    };
    hookEvents("cookies", (name, event) => {
      if (name !== "onChanged" || typeof event.addListener !== "function") return null;
      const nativeAdd = event.addListener;
      return {
        addListener: (fn) => {
          if (!watching) { watching = true; nativeAdd.call(event, soon); refresh(); }
          changed.addListener(fn);
        },
        removeListener: changed.removeListener, hasListener: changed.hasListener,
        hasListeners: changed.hasListeners,
      };
    });
  }

  // Chrome answers null for a tab with no document yet (restored, hibernated);
  // WebKit throws "Main frame not found"
  if (api.webNavigation) {
    for (const name of ["getAllFrames", "getFrame"]) {
      const original = api.webNavigation[name];
      if (typeof original !== "function") continue;
      api.webNavigation[name] = (details, cb) => settle(cb, Promise.resolve()
        .then(() => original(details))
        .catch((error) => {
          if (/frame not found/i.test(String(error && error.message))) return null;
          throw error;
        }));
    }
    // Chrome takes a filter without `url` (as {frameType}) as no filter; WebKit throws
    // onCommitted says how the navigation began; WebKit doesn't tell, so each is a plain link
    const began = ([details]) => {
      if (details && !details.transitionQualifiers) {
        try { Object.assign(details, { transitionType: "link", transitionQualifiers: [] }); } catch (e) {}
      }
      return true;
    };
    hookEvents("webNavigation", (name, event) => {
      if (typeof event.addListener !== "function") return null;
      const methods = name === "onCommitted" ? admitting(event, began) : { addListener: event.addListener };
      return Object.assign(methods, { addListener: ((add) => function (fn, filter) {
        return filter && typeof filter === "object" && !("url" in filter) ? add.call(this, fn) : add.apply(this, arguments);
      })(methods.addListener) });
    });
  }

  // === history, topSites, sessions — the current profile's, natively ======
  // history keeps one record per page, so a page's visits are its latest one
  if (!api.history && declared.includes("history")) {
    const item = (entry) => ({ id: entry.url, url: entry.url, title: entry.title,
      lastVisitTime: entry.lastVisitTime, visitCount: entry.visitCount, typedCount: entry.typedCount });
    const search = (query) => call("history.search", query)
      .then((reply) => ((reply && reply.items) || []).map(item));
    const visited = makeEvent(), removed = makeEvent();
    const forget = (payload, all) => call("history.delete", payload).then((reply) => {
      removed._fire({ allHistory: all, urls: (reply && reply.urls) || [] });
      if (reply && reply.error) throw new Error(reply.error);
    });
    let watching = false;
    const onVisited = Object.assign({}, visited, {
      addListener: (fn) => {
        visited.addListener(fn);
        if (watching || !api.tabs || !api.tabs.onUpdated) return;
        watching = true;
        api.tabs.onUpdated.addListener((tabId, change, tab) => {
          if (!change || change.status !== "complete" || !tab || tab.incognito) return;
          if (!/^https?:/.test(tab.url || "")) return;
          search({ url: tab.url }).then((items) => items[0] && visited._fire(items[0]), () => {});
        });
      },
    });
    // as Chrome's schema: a call missing what names its pages is refused, never widened to a default range
    const lacking = (value, param, keys, valid) => {
      const missing = keys.find((key) => !valid(value && value[key]));
      return missing && Promise.reject(new Error(
        "Error at parameter '" + param + "': Missing required property '" + missing + "'."));
    };
    const text = (value) => typeof value === "string", when = (value) => Number.isFinite(time(value));
    api.history = {
      search: (query, cb) => settle(cb, search(query || {})),
      getVisits: (details, cb) => settle(cb, lacking(details, "details", ["url"], text)
        || search({ url: details.url }).then((items) =>
          items.map((entry) => ({ id: entry.id, visitId: entry.id, visitTime: entry.lastVisitTime,
            referringVisitId: "0", transition: "link", isLocal: true })))),
      addUrl: (details, cb) => settle(cb, call("history.add", details || {}).then(() => {})),
      deleteUrl: (details, cb) => settle(cb, lacking(details, "details", ["url"], text)
        || forget({ url: details.url }, false)),
      deleteRange: (range, cb) => settle(cb, lacking(range, "range", ["startTime", "endTime"], when)
        || forget({ start: time(range.startTime), end: time(range.endTime) }, false)),
      deleteAll: (cb) => settle(cb, forget({ all: true }, true)),
      onVisited,
      onVisitRemoved: removed,
    };
  }
  if (!api.topSites && declared.includes("topSites")) {
    api.topSites = {
      get: (cb) => settle(cb, call("topSites.get").then((reply) => (reply && reply.sites) || [])),
    };
  }
  if (!api.sessions && declared.includes("sessions")) {
    api.sessions = {
      getRecentlyClosed: (filter, cb) => settle(typeof filter === "function" ? filter : cb,
        call("sessions.recent", { maxResults: filter && filter.maxResults })
          .then((reply) => (reply && reply.sessions) || [])),
      restore: (sessionId, cb) => settle(typeof sessionId === "function" ? sessionId : cb,
        call("sessions.restore", { sessionId: typeof sessionId === "string" ? sessionId : null })
          .then((reply) => (reply && reply.session) || null)),
      getDevices: (filter, cb) => settle(typeof filter === "function" ? filter : cb, Promise.resolve([])),
      onChanged: makeEvent(),
    };
    // Firefox's per-tab and per-window values, kept for this browser session
    if (gecko) {
      const values = new Map();  // "tab:<id>" / "window:<id>" -> Map(key -> JSON)
      const slot = (kind, id) => {
        const name = kind + ":" + id;
        if (!values.has(name)) values.set(name, new Map());
        return values.get(name);
      };
      for (const [kind, Kind] of [["tab", "Tab"], ["window", "Window"]]) {
        api.sessions["set" + Kind + "Value"] = (id, key, value) =>
          Promise.resolve(void slot(kind, id).set(key, JSON.stringify(value)));
        api.sessions["get" + Kind + "Value"] = (id, key) => {
          const json = slot(kind, id).get(key);
          return Promise.resolve(json === undefined ? undefined : JSON.parse(json));
        };
        api.sessions["remove" + Kind + "Value"] = (id, key) => Promise.resolve(void slot(kind, id).delete(key));
      }
      api.tabs?.onRemoved?.addListener((id) => values.delete("tab:" + id));
      api.windows?.onRemoved?.addListener((id) => values.delete("window:" + id));
    }
  }

  // === browsingData — cleared from the current profile's data store ========
  if (!api.browsingData && declared.includes("browsingData")) {
    const all = ["appcache", "cache", "cacheStorage", "cookies", "downloads", "fileSystems",
      "formData", "history", "indexedDB", "localStorage", "passwords", "serviceWorkers", "webSQL"];
    const kept = new Set(["downloads", "formData", "passwords"]);
    const filterable = new Set(["appcache", "cache", "cacheStorage", "cookies", "fileSystems", "indexedDB",
      "localStorage", "serviceWorkers", "webSQL"]);
    // as in Chrome, an origin filter on a type it can't filter, or naming something not an origin, is refused
    const remove = (options, types) => {
      const given = options || {}, chosen = Object.keys(types || {}).filter((type) => types[type]);
      const since = given.since == null ? 0 : time(given.since);
      if (!Number.isFinite(since)) return Promise.reject(new Error("Error at property 'since': expected a time."));
      // Firefox names one store; Artemis removes only from this profile's own
      if (given.cookieStoreId != null && given.cookieStoreId !== "firefox-default") {
        return Promise.reject(new Error("Invalid cookieStoreId: " + given.cookieStoreId));
      }
      const filters = [given.origins, given.excludeOrigins].filter((list) => list != null);
      // a Firefox host is finer than the per-site records WebKit keeps: only cookies, matched exactly, of any age
      const hostnames = given.hostnames;
      if (hostnames != null && !(Array.isArray(hostnames) && hostnames.every((host) => typeof host === "string" && /^[^\s/?#@:]+$/.test(host)))) {
        return Promise.reject(new Error("Hostnames must be a list of hostnames."));
      }
      if (hostnames != null && (filters.length || since > 0 || chosen.some((type) => type !== "cookies"))) {
        return Promise.reject(new Error("Only cookies, from any time, can be removed by hostname."));
      }
      if (filters.length && chosen.some((type) => !filterable.has(type))) {
        return Promise.reject(new Error("At least one data type doesn't support filtering by origin."));
      }
      if (!filters.every(Array.isArray)) return Promise.reject(new Error("Origins must be a list of origins."));
      const bad = filters.flat().find((origin) => typeof origin !== "string" || !/^[a-z][a-z\d+.-]*:\/\/[^/?#]/i.test(origin));
      if (bad !== undefined) return Promise.reject(new Error("'" + bad + "' is not a valid origin."));
      return call("browsingData.remove",
        { since, origins: given.origins, excludeOrigins: given.excludeOrigins, hostnames, types: chosen })
        .then((reply) => expect(reply, "Removing browsing data failed."));
    };
    api.browsingData = {
      remove: (options, types, cb) => settle(cb, remove(options, types)),
      settings: (cb) => settle(cb, Promise.resolve({
        options: { since: 0 },
        dataToRemove: Object.fromEntries(all.map((type) => [type, false])),
        dataRemovalPermitted: Object.fromEntries(all.map((type) => [type, !kept.has(type)])),
      })),
    };
    const single = { removeAppcache: "appcache", removeCache: "cache", removeCacheStorage: "cacheStorage",
      removeCookies: "cookies", removeDownloads: "downloads", removeFileSystems: "fileSystems",
      removeFormData: "formData", removeHistory: "history", removeIndexedDB: "indexedDB",
      removeLocalStorage: "localStorage", removePasswords: "passwords",
      removeServiceWorkers: "serviceWorkers", removeWebSQL: "webSQL" };
    for (const [name, type] of Object.entries(single)) {
      api.browsingData[name] = (options, cb) => settle(cb, remove(options, { [type]: true }));
    }
  }

  // === contentSettings — the site permissions Artemis keeps; the rest are fixed ==
  if (declared.includes("contentSettings")
      && !(api.contentSettings && api.contentSettings.cookies && typeof api.contentSettings.cookies.get === "function")) {
    const fixed = { autoVerify: "allow", clipboard: "ask", cookies: "allow", images: "allow",
      javascript: "allow", plugins: "block", popups: "block", unsandboxedPlugins: "block" };
    const kept = ["automaticDownloads", "camera", "location", "microphone", "notifications"];
    api.contentSettings = api.contentSettings || {};
    for (const type of [...kept, ...Object.keys(fixed)]) {
      const ask = (op, details) => call("contentSettings." + op, Object.assign({}, details, { type }));
      const pick = (details, cb) => (typeof details === "function" ? details : cb);
      api.contentSettings[type] = {
        get: (details, cb) => settle(cb, type in fixed ? Promise.resolve({ setting: fixed[type] })
          : ask("get", details).then((reply) => {
            if (reply && reply.ok === false) throw new Error(reply.error || "Failed to get the content setting.");
            return { setting: (reply && reply.setting) || "ask" };
          })),
        set: (details, cb) => settle(cb, ask("set", details)
          .then((reply) => expect(reply, "Failed to set the content setting."))),
        clear: (details, cb) => settle(pick(details, cb), type in fixed ? Promise.resolve()
          : ask("clear", details).then((reply) => expect(reply, "Failed to clear the content setting."))),
        getResourceIdentifiers: (cb) => settle(cb, Promise.resolve(undefined)),
      };
    }
  }

  // === fontSettings — the Mac's installed font families ====================
  if (!api.fontSettings && declared.includes("fontSettings")) {
    const generic = (details) => ({ fontId: "", levelOfControl: "not_controllable" });
    api.fontSettings = {
      getFontList: (cb) => settle(cb, call("fontSettings.list").then((reply) => (reply && reply.fonts) || [])),
      getFont: (details, cb) => settle(cb, Promise.resolve(generic(details))),
      getDefaultFontSize: (details, cb) => settle(typeof details === "function" ? details : cb,
        Promise.resolve({ pixelSize: 16, levelOfControl: "not_controllable" })),
      getDefaultFixedFontSize: (details, cb) => settle(typeof details === "function" ? details : cb,
        Promise.resolve({ pixelSize: 13, levelOfControl: "not_controllable" })),
      getMinimumFontSize: (details, cb) => settle(typeof details === "function" ? details : cb,
        Promise.resolve({ pixelSize: 0, levelOfControl: "not_controllable" })),
    };
  }

  // === system.display — the Mac's screens ==================================
  if (declared.includes("system.display") && !(api.system && api.system.display)) {
    api.system = api.system || {};
    api.system.display = {
      getInfo: (flags, cb) => settle(typeof flags === "function" ? flags : cb,
        call("system.display").then((reply) => (reply && reply.displays) || [])),
      onDisplayChanged: makeEvent(),
    };
  }

  // === tts — the background page's own speech synthesis ===================
  if (!api.tts && declared.includes("tts") && globalThis.speechSynthesis) {
    const synth = globalThis.speechSynthesis;
    // the voice list loads asynchronously; an early read is empty
    const loaded = () => synth.getVoices().length ? Promise.resolve() : new Promise((done) => {
      synth.addEventListener("voiceschanged", done, { once: true });
      setTimeout(done, 1000);
    });
    const voices = () => loaded().then(() => synth.getVoices().map((voice) => ({ voiceName: voice.name,
      lang: voice.lang, remote: !voice.localService,
      eventTypes: ["start", "end", "interrupted", "error", "word"] })));
    api.tts = {
      speak: (text, options, cb) => {
        if (typeof options === "function") { cb = options; options = {}; }
        const o = options || {};
        if (!o.enqueue) synth.cancel();
        const utterance = new SpeechSynthesisUtterance(String(text || ""));
        if (o.lang) utterance.lang = o.lang;
        if (o.rate) utterance.rate = o.rate;
        if (o.pitch) utterance.pitch = o.pitch;
        if (o.volume !== undefined) utterance.volume = o.volume;
        const voice = o.voiceName && synth.getVoices().find((v) => v.name === o.voiceName);
        if (voice) utterance.voice = voice;
        const report = (type, extra) => { try { o.onEvent && o.onEvent(Object.assign({ type }, extra)); } catch (e) {} };
        utterance.onstart = () => report("start", { charIndex: 0 });
        utterance.onend = () => report("end", { charIndex: String(text || "").length });
        utterance.onerror = (event) => report(event.error === "interrupted" ? "interrupted" : "error",
          { errorMessage: event.error });
        utterance.onboundary = (event) => report("word", { charIndex: event.charIndex });
        synth.speak(utterance);
        return settle(cb, Promise.resolve());
      },
      stop: () => synth.cancel(),
      pause: () => synth.pause(),
      resume: () => synth.resume(),
      isSpeaking: (cb) => settle(cb, Promise.resolve(synth.speaking)),
      getVoices: (cb) => settle(cb, voices()),
      onVoicesChanged: makeEvent(),
    };
  }

  // a worker has no speech synthesis: its speech is spoken natively, which reports no word boundaries
  if (!api.tts && declared.includes("tts")) {
    api.tts = {
      speak: (text, options, cb) => {
        if (typeof options === "function") { cb = options; options = {}; }
        const o = options || {};
        const report = (type, charIndex) => { try { o.onEvent && o.onEvent({ type, charIndex }); } catch (e) {} };
        const length = String(text || "").length;
        report("start", 0);
        const said = { text: String(text || ""), enqueue: !!o.enqueue };
        for (const name of ["lang", "rate", "pitch", "volume", "voiceName"]) if (o[name] != null) said[name] = o[name];
        call("tts.speak", said).then((reply) => (reply && reply.event) || "error", () => "error")
          .then((event) => report(event, event === "end" ? length : 0));
        return settle(cb, Promise.resolve());
      },
      stop: () => { call("tts.stop").catch(() => {}); },
      pause: () => { call("tts.pause").catch(() => {}); },
      resume: () => { call("tts.resume").catch(() => {}); },
      isSpeaking: (cb) => settle(cb, call("tts.isSpeaking").then((reply) => !!reply.speaking)),
      getVoices: (cb) => settle(cb, call("tts.voices").then((reply) => reply.voices || [])),
      onVoicesChanged: makeEvent(),
    };
  }

  // === tabs.highlight — one window, one selection: the first index wins ====
  if (api.tabs && typeof api.tabs.highlight !== "function") {
    api.tabs.highlight = (info, cb) => settle(cb, (async () => {
      const indices = [].concat((info && info.tabs) ?? []);
      const query = info && info.windowId !== undefined ? { windowId: info.windowId } : { currentWindow: true };
      const tabs = await api.tabs.query(query);
      const target = tabs.find((tab) => tab.index === indices[0]);
      if (!target) throw new Error("No tab at index: " + indices[0] + ".");
      await api.tabs.update(target.id, { active: true });
      return api.windows ? api.windows.get(target.windowId, { populate: true }) : undefined;
    })());
  }

  // Artemis installs updates itself; there is never one waiting to apply
  if (typeof api.runtime.requestUpdateCheck !== "function") {
    api.runtime.requestUpdateCheck = (cb) => settle(cb, Promise.resolve({ status: "no_update" }));
  }

  // a script's code behind its include and exclude globs; ExtensionCompat fills in the matcher
  const anyGlob = /*@glob*/null;
  const wrap = (script, code) => {
    const test = (globs) => "(" + anyGlob + ")("
      + JSON.stringify(globs.map((glob) => String(glob).replace(/\?/g, "\u0001"))) + ", location.href)";
    const lines = ["artemisUserScript: {"];
    if ((script.includeGlobs || []).length) lines.push("if (!" + test(script.includeGlobs) + ") break artemisUserScript;");
    if ((script.excludeGlobs || []).length) lines.push("if (" + test(script.excludeGlobs) + ") break artemisUserScript;");
    lines.push(code, "}");
    return lines.join("\n");
  };
  const source = async (entry) => (entry.code !== undefined ? String(entry.code)
    : (await fetch(api.runtime.getURL(entry.file))).text());

  // === contentScripts — Firefox's runtime registration, run natively while the extension runs ===
  if (!api.contentScripts && manifest.manifest_version === 2) {
    let next = 0;
    const style = (css) => "(() => { const s = document.createElement('style'); s.textContent = "
      + JSON.stringify(css) + "; (document.head || document.documentElement).appendChild(s); })();";
    api.contentScripts = {
      register: async (options) => {
        const o = options || {};
        const parts = [];
        for (const entry of o.css || []) parts.push(style(await source(entry)));
        for (const entry of o.js || []) parts.push(await source(entry));
        const id = "cs-" + (++next) + "-" + Date.now();
        expect(await call("contentScripts.register", { id, code: wrap(o, parts.join("\n;\n")),
          matches: o.matches || [], excludeMatches: o.excludeMatches || [], allFrames: !!o.allFrames,
          runAt: o.runAt || "document_idle", world: o.world === "MAIN" ? "MAIN" : "ISOLATED" }),
          "Couldn't register the content script.");
        return { unregister: () => call("contentScripts.unregister", { id }).then(() => {}) };
      },
    };
  }

  // WebKit refuses a whole script over one match pattern naming a port (Chrome honours it):
  // those patterns are left out, and a script left with none is not registered
  if (api.scripting) for (const name of ["registerContentScripts", "updateContentScripts"]) {
    const original = api.scripting[name];
    if (typeof original !== "function") continue;
    const ported = (pattern) => /^[^:]+:\/\/[^/]*:\d+\//.test(pattern);
    api.scripting[name] = (scripts, cb) => {
      const kept = !Array.isArray(scripts) ? scripts : scripts.flatMap((script) => {
        if (!script || !Array.isArray(script.matches) || !script.matches.some(ported)) return [script];
        const matches = script.matches.filter((pattern) => !ported(pattern));
        report("warn", `scripting.${name}: "${script.id}" loses its match patterns with a port`);
        return matches.length ? [{ ...script, matches }] : [];
      });
      return settle(cb, Array.isArray(kept) && !kept.length ? Promise.resolve() : original.call(api.scripting, kept));
    };
  }

  // === WebSocket in a service worker — native, on a port of its own ========
  // WebKit deadlocks the extension's process when its service worker constructs one
  if (typeof importScripts === "function" && typeof WebSocket === "function"
    && api.runtime && typeof api.runtime.connectNative === "function") {
    class BridgedWebSocket extends EventTarget {
      constructor(url, protocols = []) {
        super();
        let parsed;
        try { parsed = new URL(url, location.href); } catch (e) { parsed = null; }
        if (parsed && /^https?:$/.test(parsed.protocol)) parsed.protocol = parsed.protocol.replace("http", "ws");
        protocols = typeof protocols === "string" ? [protocols] : [...protocols].map(String);
        if (!parsed || !/^wss?:$/.test(parsed.protocol) || parsed.hash || new Set(protocols).size !== protocols.length) {
          throw new DOMException("The URL or protocols are not a WebSocket's.", "SyntaxError");
        }
        Object.assign(this, { url: parsed.href, readyState: 0, protocol: "", extensions: "", bufferedAmount: 0,
          binaryType: "blob", onopen: null, onmessage: null, onerror: null, onclose: null });
        const emit = (event) => {
          this.dispatchEvent(event);
          const handler = this["on" + event.type];
          if (typeof handler === "function") { try { handler.call(this, event); } catch (e) {} }
        };
        const closed = (code, reason, clean) => {
          if (this.readyState === 3) return;
          this.readyState = 3;
          if (!clean) emit(new Event("error"));
          emit(new CloseEvent("close", { code, reason, wasClean: clean }));
        };
        const port = this.port = api.runtime.connectNative(NATIVE_ID);
        port.onMessage.addListener((message) => {
          if (!message || this.readyState === 3) return;
          if (message.socket === "open") {
            this.readyState = 1;
            this.protocol = message.protocol;
            emit(new Event("open"));
          } else if (message.socket === "message") {
            let data = message.text;
            if (typeof data !== "string") {
              data = Uint8Array.fromBase64(message.base64).buffer;
              if (this.binaryType === "blob") data = new Blob([data]);
            }
            emit(new MessageEvent("message", { data, origin: parsed.origin }));
          } else if (message.socket === "close") {
            closed(message.code, message.reason, message.clean);
          }
        });
        port.onDisconnect.addListener(() => closed(1006, "", false));
        // WebKit hands a message posted before the port connected back to the worker: it is sent again
        const open = { event: "socket.open", url: this.url, protocols };
        port.onMessage.addListener((message) => { if (message && message.event === open.event) port.postMessage(open); });
        port.postMessage(open);
        // a Blob is read before it is sent, and nothing sent after it may overtake it
        this.sending = Promise.resolve();
      }

      send(data) {
        if (this.readyState === 0) throw new DOMException("The socket is still connecting.", "InvalidStateError");
        if (this.readyState !== 1) return;
        const post = (message) => { try { this.port.postMessage(message); } catch (e) {} };
        if (data instanceof Blob) {
          this.sending = this.sending.then(() => data.arrayBuffer()).then((buffer) => post({ base64: base64(buffer) }));
        } else {
          const message = data instanceof ArrayBuffer ? { base64: base64(data) }
            : ArrayBuffer.isView(data) ? { base64: base64(data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength)) }
            : { text: String(data) };
          this.sending = this.sending.then(() => post(message));
        }
      }

      close(code, reason = "") {
        if (code !== undefined && code !== 1000 && !(code >= 3000 && code <= 4999)) {
          throw new DOMException("The close code must be 1000 or between 3000 and 4999.", "InvalidAccessError");
        }
        if (this.readyState >= 2) return;
        this.readyState = 2;
        this.sending.then(() => { try { this.port.postMessage({ close: { code: code || 1000, reason: String(reason) } }); } catch (e) {} });
      }
    }
    for (const [name, value] of [["CONNECTING", 0], ["OPEN", 1], ["CLOSING", 2], ["CLOSED", 3]]) {
      BridgedWebSocket[name] = BridgedWebSocket.prototype[name] = value;
    }
    Object.defineProperty(BridgedWebSocket, "name", { value: "WebSocket" });
    globalThis.WebSocket = BridgedWebSocket;
  }

  // === userScripts — a content world of the extension's own ===============
  // a script's code is written into the package and run natively: in the page's world for a
  // MAIN-world one, else where `chrome` is only the messaging configureWorld allows. globs are
  // checked in the file
  if (!api.userScripts && declared.includes("userScripts") && api.scripting) {
    const VERSION = 2;
    let registry = null;  // { scripts: id -> script with its files, world: { messaging } }
    // Chrome applies each call whole, in call order; here one spans many awaits, so a call waits for
    // those of every page and the background, then reads what they left. a page framed in an http
    // site has no locks
    const serial = async (work) => (navigator.locks
      ? navigator.locks.request("artemis-user-scripts", () => { registry = null; return work(); }) : work());
    // WebKit keeps serving a content-script path's first contents: changed code needs a new name
    const digest = (text) => {
      let hash = 0x811c9dc5;
      for (let i = 0; i < text.length; i++) hash = Math.imul(hash ^ text.charCodeAt(i), 0x01000193);
      return (hash >>> 0).toString(36);
    };
    const write = async (script) => {
      const paths = [];
      for (const [index, entry] of (script.js || []).entries()) {
        const code = wrap(script, await source(entry));
        const reply = await call("userScripts.write", { name: script.id + "-" + index + "-" + digest(code), code });
        expect(reply, "Couldn't store user script " + script.id + ".");
        paths.push(reply.path);
      }
      return paths;
    };
    // native rebuilds the world from every registry it is handed
    const save = () => call("userScripts.registry",
      { set: Object.assign({ version: VERSION, order: Object.keys(registry.scripts) }, registry) });
    const load = async () => {
      if (!registry) {
        const stored = ((await call("userScripts.registry")) || {}).registry || {};
        registry = { scripts: stored.scripts || {}, world: stored.world || {} };
        if (stored.version !== VERSION && Object.keys(registry.scripts).length) {
          for (const script of Object.values(registry.scripts)) script.files = await write(script);
          await save();
        }
      }
      return registry;
    };
    const fileNames = (paths) => paths.map((path) => path.split("/").pop().replace(/\.js$/, ""));
    const visible = ({ files, ...script }) => script;
    // names a document the same in every world of its frame; native reads this same expression
    const frameKey = () => [performance.timeOrigin, (performance.getEntriesByType("navigation")[0] || {}).name, document.referrer].join("|");
    api.userScripts = {
      register: (scripts, cb) => settle(cb, serial(async () => {
        const known = (await load()).scripts;
        for (const script of scripts) {
          if (known[script.id]) throw new Error("Duplicate script ID '" + script.id + "'");
        }
        for (const script of scripts) known[script.id] = Object.assign({}, script, { files: await write(script) });
        await save();
      })),
      update: (scripts, cb) => settle(cb, serial(async () => {
        const known = (await load()).scripts;
        const changed = [], replaced = [];
        for (const update of scripts) {
          if (!known[update.id]) throw new Error("Script with ID '" + update.id + "' does not exist.");
          const script = Object.assign({}, known[update.id], update);
          replaced.push(...(known[update.id].files || []));
          changed.push(known[script.id] = Object.assign(script, { files: await write(script) }));
        }
        await save();
        const kept = changed.flatMap((script) => script.files);
        await call("userScripts.delete", { names: fileNames(replaced.filter((file) => !kept.includes(file))) });
      })),
      unregister: (filter, cb) => settle(typeof filter === "function" ? filter : cb, serial(async () => {
        const known = (await load()).scripts;
        const wanted = filter && typeof filter === "object" && filter.ids;
        const ids = Object.keys(known).filter((id) => !wanted || wanted.includes(id));
        if (!ids.length) return;
        await call("userScripts.delete", { names: ids.flatMap((id) => fileNames(known[id].files || [])) });
        ids.forEach((id) => delete known[id]);
        await save();
      })),
      getScripts: (filter, cb) => settle(typeof filter === "function" ? filter : cb, serial(() => load()).then(
        (state) => Object.values(state.scripts).map(visible)
          .filter((script) => !(filter && filter.ids) || filter.ids.includes(script.id)))),
      execute: (injection, cb) => settle(cb, (async () => {
        const o = injection || {};
        if (o.world === "MAIN") {
          const files = await write({ id: "execute-" + Date.now(), js: o.js });
          try {
            return await api.scripting.executeScript({ target: o.target, files, world: "MAIN",
              injectImmediately: !!o.injectImmediately });
          } finally {
            call("userScripts.delete", { names: fileNames(files) }).catch(() => {});
          }
        }
        const code = [];
        for (const entry of o.js || []) code.push(await source(entry));
        // the world is reached natively, which finds the tab by its main document
        const frames = await api.scripting.executeScript({ target: { tabId: o.target.tabId }, func: frameKey });
        const reply = await call("userScripts.execute", { keys: frames.map((frame) => frame.result), code });
        expect(reply, "Couldn't run the script in that tab.");
        return [{ frameId: 0, result: reply.result }];
      })()),
      configureWorld: (properties, cb) => settle(cb, serial(() => load().then((state) => {
        state.world = { messaging: !!(properties && properties.messaging) };
        return save();
      })).then(() => {})),
      getWorldConfigurations: (cb) => settle(cb, serial(() => load()).then((state) => [state.world])),
      resetWorldConfiguration: (worldId, cb) => settle(typeof worldId === "function" ? worldId : cb,
        serial(() => load().then((state) => { state.world = {}; return save(); })).then(() => {})),
    };

    // the world's messages arrive on the push port, and only once this page has said it listens.
    // WebKit hands a message posted before the port connected back to the page: it is sent again
    const announce = () => {
      openPushPort();
      if (pushPort) pushPort.postMessage({ event: "userScripts.listening" });
    };
    pushHandlers.set("userScripts.listening", announce);
    const listened = () => {
      const event = makeEvent();
      const add = event.addListener;
      event.addListener = (fn) => { add(fn); announce(); };
      return event;
    };
    const userMessage = api.runtime.onUserScriptMessage = listened();
    const userConnect = api.runtime.onUserScriptConnect = listened();
    const text = (message) => JSON.stringify(message === undefined ? null : message);
    const senders = new Map();  // frame key -> { tab, frameId }, empty when no tab shows it
    const senderOf = async (frame) => {
      if (!senders.has(frame.key)) {
        if (senders.size > 500) senders.clear();
        let found = {};
        const tabs = await api.tabs.query({});
        tabs.sort((a, b) => (b.url === frame.page) - (a.url === frame.page));
        for (const tab of tabs) {
          const hit = (await api.scripting.executeScript({ target: { tabId: tab.id, allFrames: true }, func: frameKey })
            .catch(() => [])).find((result) => result.result === frame.key);
          if (hit) { found = { tab, frameId: hit.frameId }; break; }
        }
        senders.set(frame.key, found);
      }
      return Object.assign({ id: api.runtime.id, url: frame.url, origin: new URL(frame.url).origin },
        senders.get(frame.key));
    };
    // one at a time, so a port's messages keep the order its page sent them in
    let arriving = Promise.resolve();
    const arrive = (name, handle) => pushHandlers.set(name, (message) => {
      arriving = arriving.then(() => handle(message)).catch(() => {});
    });
    const ports = new Map();
    arrive("userScripts.message", async (pushed) => {
      const sender = await senderOf(pushed.frame);
      let waits = false, answered = false;
      const respond = (value) => {
        if (answered) return;
        answered = true;
        call("userScripts.reply", value === undefined ? { id: pushed.id } : { id: pushed.id, message: text(value) });
      };
      for (const fn of userMessage._listeners) {
        try {
          const result = fn(JSON.parse(pushed.message), sender, respond);
          if (result === true) waits = true;
          else if (result && typeof result.then === "function") { waits = true; result.then(respond, () => respond()); }
        } catch (e) {}
      }
      if (!waits) respond();
    });
    arrive("userScripts.connect", async (pushed) => {
      const id = pushed.port;
      const port = { name: pushed.name, sender: await senderOf(pushed.frame),
        onMessage: makeEvent(), onDisconnect: makeEvent(),
        postMessage: (message) => { call("userScripts.port", { port: id, message: text(message) }); },
        disconnect: () => { if (ports.delete(id)) call("userScripts.port", { port: id, closed: true }); } };
      ports.set(id, port);
      userConnect._fire(port);
    });
    arrive("userScripts.port", (pushed) => {
      const port = ports.get(pushed.port);
      if (!port) return;
      if (!pushed.closed) return port.onMessage._fire(JSON.parse(pushed.message), port);
      ports.delete(pushed.port);
      port.onDisconnect._fire(port);
    });

    // a tab's user scripts hear tabs.sendMessage beside its content scripts, as in Chrome: the
    // first answer from either wins, and the call fails only when neither side listens
    if (api.tabs && typeof api.tabs.sendMessage === "function") {
      const toContent = api.tabs.sendMessage;
      api.tabs.sendMessage = (tabId, message, ...rest) => {
        const callback = typeof rest[rest.length - 1] === "function" ? rest.pop() : null;
        const frameId = (rest[0] || {}).frameId;
        const target = frameId === undefined ? { tabId, allFrames: true } : { tabId, frameIds: [frameId] };
        const toWorld = call("userScripts.tabMessage", {}).then((any) => (any && any.heard
          ? api.scripting.executeScript({ target, func: frameKey }).then((frames) => call("userScripts.tabMessage",
            { keys: frames.map((frame) => frame.result), message: text(message) }))
          : {})).catch(() => ({}));
        return settle(callback, new Promise((resolve, reject) => {
          let left = 2, heard = false, error;
          const done = (listened, answered, value, failure) => {
            if (answered) return resolve(value);
            heard = heard || listened;
            error = error || failure;
            if (--left === 0) { if (heard) resolve(); else reject(error); }
          };
          Promise.resolve().then(() => toContent.call(api.tabs, tabId, message, ...rest))
            .then((value) => done(true, value !== undefined, value), (failure) => done(false, false, undefined, failure));
          toWorld.then((reply) => done(!!(reply && reply.heard), !!reply && typeof reply.reply === "string",
            reply && typeof reply.reply === "string" ? JSON.parse(reply.reply) : undefined));
        }));
      };
    }

    // registrations WebKit keeps from shims that ran MAIN-world scripts through it
    (async () => {
      const ids = (await api.scripting.getRegisteredContentScripts()).map((script) => script.id)
        .filter((id) => id.startsWith("artemis-user:"));
      if (ids.length) await api.scripting.unregisterContentScripts({ ids });
    })().catch(() => {});
    // the permission can come and go from Settings, another page or another profile
    if (optionalBridged.includes("userScripts") && api.permissions) {
      for (const [event, change] of [["onAdded", "add"], ["onRemoved", "delete"]]) {
        api.permissions[event].addListener((changed) => {
          if ((changed.permissions || []).includes("userScripts")) granted[change]("userScripts");
        });
      }
    }
  }

  // Chrome's UrlFilter: every key in one filter must hold, any filter may match
  const matchesFilter = (filter, raw) => {
    // parsed by hand: a bare JavaScriptCore context has no URL constructor
    const parts = /^([a-z][a-z0-9+.-]*):\/\/(?:[^@/?#]*@)?(\[[^\]]*\]|[^/?#:]*)(?::\d+)?([^?#]*)(?:\?([^#]*))?/i
      .exec(String(raw));
    if (!parts) return false;
    const scheme = parts[1].toLowerCase(), host = parts[2].toLowerCase();
    const path = parts[3] || "/", query = parts[4] || "";
    const tests = {
      hostContains: (v) => host.includes(v), hostEquals: (v) => host === v,
      hostPrefix: (v) => host.startsWith(v), hostSuffix: (v) => host.endsWith(v),
      pathContains: (v) => path.includes(v), pathEquals: (v) => path === v,
      pathPrefix: (v) => path.startsWith(v), pathSuffix: (v) => path.endsWith(v),
      queryContains: (v) => query.includes(v), queryEquals: (v) => query === v,
      queryPrefix: (v) => query.startsWith(v), querySuffix: (v) => query.endsWith(v),
      urlContains: (v) => raw.includes(v), urlEquals: (v) => raw === v,
      urlPrefix: (v) => raw.startsWith(v), urlSuffix: (v) => raw.endsWith(v),
      urlMatches: (v) => new RegExp(v).test(raw),
      schemes: (v) => v.includes(scheme),
    };
    return Object.entries(filter).every(([key, value]) => !tests[key] || tests[key](value));
  };
  // === webNavigation same-document events, derived from tabs.onUpdated ====
  // a URL change on a tab that isn't loading is a pushState or a fragment
  // jump. tabs.onUpdated is only watched once someone subscribes
  if (api.webNavigation && api.tabs && api.tabs.onUpdated
    && !api.webNavigation.onHistoryStateUpdated) {
    const urls = new Map();
    const historyState = makeEvent(), fragment = makeEvent();
    let watching = false;
    const watch = () => {
      if (watching) return;
      watching = true;
      Promise.resolve(api.tabs.query({}))
        .then((tabs) => (tabs || []).forEach((tab) => urls.has(tab.id) || urls.set(tab.id, tab.url)),
          () => {});
      api.tabs.onUpdated.addListener((tabId, change, tab) => {
        if (!change || !change.url) return;
        const previous = urls.get(tabId);
        urls.set(tabId, change.url);
        if (change.status === "loading" || (tab && tab.status === "loading")) return;
        const details = { tabId, url: change.url, frameId: 0, parentFrameId: -1, processId: -1,
          transitionType: "link", transitionQualifiers: [], timeStamp: Date.now() };
        const page = (url) => url.split("#")[0];
        // a tab not seen before can't be a fragment jump: there's no page to compare
        (previous && page(previous) === page(change.url) ? fragment : historyState)._fire(details);
      });
      api.tabs.onRemoved && api.tabs.onRemoved.addListener((tabId) => urls.delete(tabId));
    };
    const filtered = (event) => {
      const wrappers = new Map();
      return {
        addListener: (fn, filter) => {
          const urlFilters = filter && Array.isArray(filter.url) ? filter.url : null;
          const wrapper = urlFilters
            ? (details) => { if (urlFilters.some((f) => matchesFilter(f, details.url))) fn(details); }
            : fn;
          wrappers.set(fn, wrapper);
          event.addListener(wrapper);
          watch();
        },
        removeListener: (fn) => { event.removeListener(wrappers.get(fn) || fn); wrappers.delete(fn); },
        hasListener: (fn) => wrappers.has(fn),
        hasListeners: () => wrappers.size > 0,
      };
    };
    api.webNavigation.onHistoryStateUpdated = filtered(historyState);
    api.webNavigation.onReferenceFragmentUpdated = filtered(fragment);
  }

  // === 3. Chrome's enums, constants and events, where WebKit lacks them ====
  // read at boot (`runtime.OnInstalledReason.INSTALL`), a missing one throws.
  // the events never fire; functions are never stubbed, only implemented
  const inertEvent = () => ({
    addListener() {}, removeListener() {}, hasListener: () => false, hasListeners: () => false,
  });
  // a namespace the manifest declares that WebKit can't provide at all (debugger,
  // tabCapture…) gets its enums and inert events, so registering a listener at
  // boot doesn't kill the extension. no functions: a stub would pass a feature check
  for (const [path, entry] of Object.entries(/*@gaps*/{})) {
    let ns = api;
    for (const key of path.split(".")) ns = ns && ns[key];
    if (!ns || typeof ns !== "object") {
      const root = path.split(".")[0];
      if (!declared.includes(path) && !declared.includes(root) && !(root === "omnibox" && manifest.omnibox)) continue;
      ns = api;
      for (const key of path.split(".")) {
        if (!ns[key] || typeof ns[key] !== "object") ns[key] = {};
        ns = ns[key];
      }
    }
    for (const [name, values] of Object.entries(entry.enums || {})) {
      if (!(name in ns)) ns[name] = Object.freeze(values);
    }
    for (const [name, value] of Object.entries(entry.consts || {})) {
      if (!(name in ns)) ns[name] = value;
    }
    for (const name of entry.events || []) {
      if (!(name in ns)) ns[name] = inertEvent();
    }
  }
  // WebKit reports an empty url for a blank tab or frame (about:blank is outside every host
  // permission); Chrome says "about:blank" to an extension that may see their URLs
  const blank = (tab) => {
    if (tab && typeof tab === "object" && tab.url === "") tab.url = "about:blank";
    return tab;
  };
  const blanks = (list) => (Array.isArray(list) ? list.map(blank) : list);
  const refine = (view, fixes) => {
    const ns = view[REAL] || view;
    const proto = Object.getPrototypeOf(ns);
    for (const [name, fix, prepare] of fixes) {
      const original = proto && proto[name];
      if (typeof original !== "function") continue;
      const fixed = function (...args) {
        const cb = typeof args[args.length - 1] === "function" ? args.pop() : null;
        if (prepare) prepare(args);
        return settle(cb, Promise.resolve(original.apply(this, args)).then(fix));
      };
      try {
        Object.defineProperty(keep(proto), name, { value: fixed, writable: true, configurable: true });
      } catch (e) {}
      // the detached-method fix put a bound copy of the original on the instance
      if (Object.prototype.hasOwnProperty.call(ns, name)) view[name] = fixed.bind(ns);
    }
  };
  // a frame's url is hidden as "" without host access, so only an all-sites extension's "" is blank
  if (api.webNavigation && [...declared, ...(manifest.host_permissions || [])]
    .some((p) => p === "<all_urls>" || /^(\*|https?):\/\/\*\//.test(p))) {
    refine(api.webNavigation, [["getAllFrames", blanks], ["getFrame", blank]]);
  }
  if (api.tabs && (declared.includes("tabs") || (manifest.host_permissions || []).length
      || declared.some((p) => p.includes("://") || p === "<all_urls>"))) {
    refine(api.tabs, [["query", blanks], ["get", blank], ["getCurrent", blank]]);
    const tabArg = { onCreated: 0, onUpdated: 2 };
    hookEvents("tabs", (name, event) => {
      if (!(name in tabArg) || typeof event.addListener !== "function") return null;
      return admitting(event, (args) => (blank(args[tabArg[name]]), true));
    });
  }
  // Chrome takes a file as this extension's own URL as well as a path; WebKit finds only paths
  const own = api.runtime && typeof api.runtime.getURL === "function" ? api.runtime.getURL("") : "";
  const relative = (file) => (own && typeof file === "string" && file.startsWith(own) ? file.slice(own.length) : file);
  const ownFiles = (args) => {
    const details = args.find((arg) => arg && typeof arg === "object");
    if (details && Array.isArray(details.files)) details.files = details.files.map(relative);
    if (details && typeof details.file === "string") details.file = relative(details.file);
  };
  const same = (value) => value;
  for (const key of ["scripting", "tabs"]) {
    if (api[key]) refine(api[key], ["executeScript", "insertCSS", "removeCSS"].map((name) => [name, same, ownFiles]));
  }
  // Chrome and Firefox give a popup or a background no current tab; WebKit hands them the
  // active one (Proton Pass lays its popup out as a full tab when it gets one)
  if (api.tabs && typeof api.tabs.getCurrent === "function") {
    const original = api.tabs.getCurrent;
    const tabless = () => {
      if (typeof document === "undefined") return true;
      try {
        return api.extension.getViews({ type: "popup" }).includes(globalThis)
          || api.extension.getBackgroundPage() === globalThis;
      } catch (e) { return false; }
    };
    try {
      api.tabs.getCurrent = (cb) => settle(cb, tabless() ? Promise.resolve() : Promise.resolve(original.call(api.tabs)));
    } catch (e) {}
  }
  // there is no keyword mode for a default suggestion to show in
  if (api.omnibox && typeof api.omnibox.setDefaultSuggestion !== "function") {
    api.omnibox.setDefaultSuggestion = (suggestion, cb) => settle(cb, Promise.resolve());
  }
  // Firefox's menu-shown events never fire: Artemis builds its menu without telling
  // extensions, so a refresh has nothing to redo
  if (api.menus) {
    for (const name of ["onShown", "onHidden"]) if (!(name in api.menus)) api.menus[name] = inertEvent();
    if (typeof api.menus.refresh !== "function") api.menus.refresh = (cb) => settle(cb, Promise.resolve());
  }
  // Chrome and Firefox read a null tabId or windowId as none given; WebKit rejects the call
  for (const action of [api.action, api.browserAction, api.pageAction]) {
    for (const name of ["setBadgeText", "setBadgeBackgroundColor", "setTitle", "setIcon", "setPopup",
      "getBadgeText", "getBadgeBackgroundColor", "getTitle", "getPopup"]) {
      const original = action && action[name];
      if (typeof original !== "function") continue;
      action[name] = function (details, ...rest) {
        if (details && typeof details === "object" && (details.tabId === null || details.windowId === null)) {
          details = Object.assign({}, details);
          for (const key of ["tabId", "windowId"]) if (details[key] === null) delete details[key];
        }
        return original.call(this, details, ...rest);
      };
    }
  }
  // Firefox's badge text colour: Artemis draws badges in one colour
  for (const action of gecko ? [api.action, api.browserAction] : []) {
    if (!action || typeof action.setBadgeTextColor === "function") continue;
    action.setBadgeTextColor = (details, cb) => settle(cb, Promise.resolve());
    action.getBadgeTextColor = (details, cb) => settle(cb, Promise.resolve([255, 255, 255, 255]));
  }
  // Firefox's theme API with nothing themed: Artemis has no Firefox themes
  if (gecko && !api.theme) {
    api.theme = { getCurrent: (windowId, cb) => settle(typeof windowId === "function" ? windowId : cb,
      Promise.resolve({ colors: null, images: null, properties: null })), onUpdated: inertEvent() };
  }
  // Firefox names each tab's cookie store: the one whose tabs hold it, as getAllCookieStores names it
  if (gecko && api.tabs) {
    const stored = (stores) => (tab) => (tab && typeof tab === "object" && !tab.cookieStoreId
      ? { ...tab, cookieStoreId: (stores.find((store) => (store.tabIds || []).includes(tab.id)) || {}).id
          || (tab.incognito ? "firefox-private" : "firefox-default") } : tab);
    for (const name of ["query", "get", "getCurrent", "create", "update", "duplicate"]) {
      const original = api.tabs[name];
      if (typeof original !== "function") continue;
      api.tabs[name] = (...args) => {
        const cb = typeof args[args.length - 1] === "function" ? args.pop() : null;
        return settle(cb, Promise.resolve(original.apply(api.tabs, args)).then(async (found) => {
          const named = stored(firefoxStores ? await firefoxStores().catch(() => []) : []);
          return Array.isArray(found) ? found.map(named) : named(found);
        }));
      };
    }
  }
  // === tabs.detectLanguage — the page's text, read natively ================
  if (api.tabs) {
    api.tabs.detectLanguage = (tabId, cb) => {
      if (typeof tabId === "function") { cb = tabId; tabId = undefined; }
      const tab = typeof tabId === "number" ? api.tabs.get(tabId)
        : Promise.resolve(api.tabs.query({ active: true, currentWindow: true })).then((tabs) => tabs && tabs[0]);
      return settle(cb, Promise.resolve(tab)
        .then((found) => (found && found.url ? call("tabs.detectLanguage", { url: found.url }) : null))
        .then((reply) => (reply && reply.language) || "und"));
    };
  }

  // === system.cpu, system.memory — this Mac's ============================
  if (declared.includes("system.cpu") || declared.includes("system.memory")) {
    const info = () => call("system.info").then((reply) => reply || {});
    api.system = api.system || {};
    if (declared.includes("system.cpu")) {
      api.system.cpu = { getInfo: (cb) => settle(cb, info().then((mac) => ({
        numOfProcessors: mac.cores || navigator.hardwareConcurrency, modelName: mac.model || "",
        archName: /Intel/.test(mac.model || "") ? "x86_64" : "arm64", features: [], temperatures: [],
        processors: Array.from({ length: mac.cores || navigator.hardwareConcurrency },
          () => ({ usage: { user: 0, kernel: 0, idle: 0, total: 0 } })),
      }))) };
    }
    if (declared.includes("system.memory")) {
      api.system.memory = { getInfo: (cb) => settle(cb, info().then((mac) => (
        { capacity: mac.memory || 0, availableCapacity: mac.available || 0 }))) };
    }
  }

  // === declarativeContent — rules that show the action, matched by page URL ===
  // a css condition can't be seen from here: such a rule goes by its pageUrl alone
  const pageAction = api.action || api.pageAction || api.browserAction;
  if (declared.includes("declarativeContent") && pageAction && api.tabs && api.tabs.onUpdated) {
    const dc = api.declarativeContent = api.declarativeContent || {};
    for (const name of ["PageStateMatcher", "ShowAction", "ShowPageAction", "SetIcon", "RequestContentScript"]) {
      dc[name] = function (fields) { Object.assign(this, fields, { instanceType: "declarativeContent." + name }); };
    }
    const shown = new Set();
    let rules = null, watching = false;
    const load = () => (rules ? Promise.resolve(rules) : call("declarativeContent.rules")
      .then((reply) => (rules = rules || JSON.parse((reply && reply.rules) || "[]")), () => (rules = rules || [])));
    const shows = (rule, url) => (rule.actions || []).some((a) => /\.Show(Page)?Action$/.test(a.instanceType || ""))
      && (rule.conditions || []).some((c) => !c.pageUrl || matchesFilter(c.pageUrl, url));
    const apply = (tab) => {
      if (!tab || typeof tab.id !== "number") return;
      const show = !!tab.url && rules.some((rule) => shows(rule, tab.url));
      if (show === shown.has(tab.id)) return;
      if (show) shown.add(tab.id); else shown.delete(tab.id);
      try { Promise.resolve(pageAction[show ? "enable" : "disable"](tab.id)).catch(() => {}); } catch (e) {}
    };
    const sweep = () => {
      if (!watching && rules.length) {
        watching = true;
        api.tabs.onUpdated.addListener((id, change, tab) => { if (change && (change.url || change.status)) apply(tab); });
        if (api.tabs.onRemoved) api.tabs.onRemoved.addListener((id) => shown.delete(id));
      }
      return Promise.resolve(api.tabs.query({})).then((tabs) => (tabs || []).forEach(apply), () => {});
    };
    const change = (edit) => (first, cb) => {
      if (typeof first === "function") { cb = first; first = undefined; }
      return settle(cb, load().then(() => {
        const result = edit(first);
        return call("declarativeContent.rules", { set: JSON.stringify(rules) }).catch(() => {}).then(sweep).then(() => result);
      }));
    };
    const named = (ids) => (rule) => !Array.isArray(ids) || ids.includes(rule.id);
    Object.assign(dc.onPageChanged = dc.onPageChanged || inertEvent(), {
      addRules: change((added) => {
        const fresh = (added || []).map((rule) => Object.assign({ priority: 100 },
          JSON.parse(JSON.stringify(rule)), { id: rule.id || "_" + Math.random().toString(36).slice(2) }));
        rules.push(...fresh);
        return fresh;
      }),
      removeRules: change((ids) => { rules = rules.filter((rule) => !named(ids)(rule)); }),
      getRules: (ids, cb) => {
        if (typeof ids === "function") { cb = ids; ids = undefined; }
        return settle(cb, load().then(() => rules.filter(named(ids))));
      },
    });
    load().then(sweep);
  }

  // Firefox's pageAction.show and hide: the action, enabled or not for a tab
  if (api.pageAction && typeof api.pageAction.show !== "function" && typeof pageAction.enable === "function") {
    api.pageAction.show = (tabId, cb) => settle(cb, Promise.resolve(pageAction.enable(tabId)));
    api.pageAction.hide = (tabId, cb) => settle(cb, Promise.resolve(pageAction.disable(tabId)));
  }

  // answered as Firefox does with containers turned off
  if (!api.contextualIdentities && declared.includes("contextualIdentities")) {
    const disabled = () => Promise.reject(new Error("Contextual identities are currently disabled"));
    api.contextualIdentities = {
      query: disabled, get: disabled, create: disabled, update: disabled, remove: disabled, move: disabled,
      onCreated: inertEvent(), onUpdated: inertEvent(), onRemoved: inertEvent(),
    };
  }

  // an optional permission's namespace is undefined until the user grants it, as in Chrome
  if (optionalBridged.length) {
    const built = {};
    const namespace = (p) => p.split(".")[0];
    for (const ns of new Set(optionalBridged.map(namespace))) {
      if (!(ns in api) || required.some((p) => namespace(p) === ns)) continue;
      built[ns] = api[ns];
      Object.defineProperty(api, ns, { configurable: true, enumerable: true,
        get: () => optionalBridged.some((p) => namespace(p) === ns && granted.has(p)) ? built[ns] : undefined });
    }
    for (const p of optionalBridged) {
      call("permissions.contains", { names: [p] }).then((reply) => { if (reply && reply.ok) granted.add(p); }, () => {});
    }
  }

  if ((api.proxy && api.proxy.settings)
    || !(declared.includes("proxy") || declared.includes("privacy"))) return;

  // --- ChromeSetting emulation (chrome.types.ChromeSetting) -------------
  // native owns the truth; a local cache answers get() when native is slow.
  const makeSetting = (name, defaultValue) => {
    let cached = { value: defaultValue, levelOfControl: "controllable_by_this_extension" };
    const onChange = makeEvent();
    const finish = (cb, result) => { if (typeof cb === "function") cb(result); return Promise.resolve(result); };
    return {
      onChange,
      get(details, cb) {
        if (typeof details === "function") { cb = details; details = {}; }
        return call("setting.get", { name })
          .then((r) => { if (r && r.value !== undefined) cached = r; return finish(cb, Object.assign({}, cached)); })
          .catch(() => finish(cb, Object.assign({}, cached)));
      },
      set(details, cb) {
        const value = details && details.value;
        return call("setting.set", { name, value, scope: details && details.scope })
          .catch(() => {})
          .then(() => {
            cached = { value, levelOfControl: "controlled_by_this_extension" };
            onChange._fire(Object.assign({}, cached));
            if (name === "proxy") solicitProxyCredentials(value);
            return finish(cb, undefined);
          });
      },
      clear(details, cb) {
        if (typeof details === "function") { cb = details; details = {}; }
        return call("setting.clear", { name, scope: details && details.scope })
          .catch(() => {})
          .then(() => {
            cached = { value: defaultValue, levelOfControl: "controllable_by_this_extension" };
            onChange._fire(Object.assign({}, cached));
            return finish(cb, undefined);
          });
      },
    };
  };

  // --- chrome.proxy ----------------------------------------------------
  if (declared.includes("proxy")) {
    api.proxy = {
      settings: makeSetting("proxy", { mode: "system" }),
      onProxyError: makeEvent(),   // native has no push channel yet; inert
      onError: makeEvent(),        // firefox alias some bundles fall back to
    };
  }

  // --- Firefox proxy.onRequest -----------------------------------------
  // Firefox asks the extension per request; WebKit takes one proxy per data
  // store. the handlers answer for a representative request, that answer is
  // applied as a fixed proxy, and they are asked again whenever it may move
  if (gecko && declared.includes("proxy")) {
    const handlers = [];
    let applied = "", polling = null;
    const sample = () => ({ requestId: "artemis", url: "https://www.example.com/", method: "GET",
      type: "main_frame", tabId: -1, frameId: 0, parentFrameId: -1, incognito: false,
      thirdParty: false, fromCache: false, timeStamp: Date.now() });
    const credentialsOf = (info) => {
      if (info.username) return { username: info.username, password: info.password || "" };
      const basic = /^Basic\s+(.+)$/i.exec(info.proxyAuthorizationHeader || "");
      if (!basic) return null;
      try {
        const [username, ...rest] = atob(basic[1]).split(":");
        return { username, password: rest.join(":") };
      } catch (e) { return null; }
    };
    const resolve = async () => {
      if (!handlers.length && !applied) return;
      let info = null;
      for (const handler of handlers.slice()) {
        try { info = await handler(sample()); } catch (e) {}
        if (Array.isArray(info)) info = info[0];
        if (info) break;
      }
      const proxied = info && info.type && info.type !== "direct" && info.host;
      const value = proxied ? { mode: "fixed_servers", rules: { singleProxy: {
        scheme: info.type === "socks" ? "socks5" : info.type, host: info.host, port: Number(info.port),
      } } } : null;
      const key = JSON.stringify(value);
      if (key === applied) return;
      applied = key;
      if (!value) return call("setting.clear", { name: "proxy" }).catch(() => {});
      // the bridge takes a login only from the extension whose proxy is on
      await call("setting.set", { name: "proxy", value }).catch(() => {});
      const credentials = credentialsOf(info);
      if (credentials) await call("proxy.credentials", credentials).catch(() => {});
    };
    api.proxy.onRequest = {
      addListener: (fn) => {
        if (!handlers.includes(fn)) handlers.push(fn);
        if (!polling) polling = setInterval(resolve, 5000);
        resolve();
      },
      removeListener: (fn) => {
        const index = handlers.indexOf(fn);
        if (index >= 0) handlers.splice(index, 1);
        if (!handlers.length && polling) { clearInterval(polling); polling = null; }
        resolve();
      },
      hasListener: (fn) => handlers.includes(fn),
      hasListeners: () => handlers.length > 0,
    };
    if (api.storage && api.storage.onChanged) api.storage.onChanged.addListener(() => resolve());
  }

  // --- chrome.privacy ---------------------------------------------------
  if (declared.includes("privacy")) {
    api.privacy = api.privacy || {};
    api.privacy.network = api.privacy.network || {};
    api.privacy.network.webRTCIPHandlingPolicy = makeSetting("webRTCIPHandlingPolicy", "default");
    api.privacy.network.peerConnectionEnabled = makeSetting("peerConnectionEnabled", true);
    api.privacy.services = api.privacy.services || {};
    // password managers flip these to disable a built-in password manager;
    // Artemis doesn't have one, so an inert setting is the truthful answer
    if (!api.privacy.services.passwordSavingEnabled) {
      api.privacy.services.passwordSavingEnabled = makeSetting("passwordSavingEnabled", false);
    }
    if (!api.privacy.services.autofillAddressEnabled) {
      api.privacy.services.autofillAddressEnabled = makeSetting("autofillAddressEnabled", false);
    }
    api.privacy.websites = api.privacy.websites || {};
    // settings Artemis has no switch for answer as Chrome does for one an extension can't control
    const fixed = (value) => {
      const state = () => ({ value, levelOfControl: "not_controllable" });
      const done = (details, cb) => settle(typeof details === "function" ? details : cb, Promise.resolve());
      return { onChange: makeEvent(), set: done, clear: done,
        get: (details, cb) => settle(typeof details === "function" ? details : cb, Promise.resolve(state())) };
    };
    const fixedSettings = {
      network: { networkPredictionEnabled: false },
      services: { alternateErrorPagesEnabled: false, autofillEnabled: false, autofillCreditCardEnabled: false,
        safeBrowsingEnabled: false, safeBrowsingExtendedReportingEnabled: false, searchSuggestEnabled: true,
        spellingServiceEnabled: false, translationServiceEnabled: false },
      websites: { hyperlinkAuditingEnabled: false, referrersEnabled: true, doNotTrackEnabled: false,
        thirdPartyCookiesAllowed: false, protectedContentEnabled: true, topicsEnabled: false,
        fledgeEnabled: false, adMeasurementEnabled: false, relatedWebsiteSetsEnabled: false },
    };
    for (const [group, settings] of Object.entries(fixedSettings)) {
      for (const [name, value] of Object.entries(settings)) {
        if (!api.privacy[group][name]) api.privacy[group][name] = fixed(value);
      }
    }
  }

  // --- proxy credentials (webRequest.onAuthRequired) ---------------------
  // WebKit fires onAuthRequired observationally and IGNORES listener return
  // values, so an extension can never answer a 407 through it. the shim
  // keeps its own listener list, and when a proxy config lands it invokes
  // the handler with a synthetic proxy challenge (asyncBlocking-style) and
  // ships the credentials to native, which bakes them into the proxy config.
  const authListeners = [];
  let pendingProxyValue = null;

  // Replace onAuthRequired with a STABLE event object we own. WebKit
  // exposes it via a getter that mints a fresh wrapper on every access,
  // so hooking the per-access object's addListener patches a throwaway —
  // the extension's real registration lands on a different object and we
  // never see it (creds=false, every CONNECT 407s, macOS shows its own
  // proxy-password dialog). Installing a stable object on the webRequest
  // namespace (which IS stable/assignable, unlike its event getters)
  // means every access — the extension's included — returns ours.
  if (declared.includes("proxy")) try {
    const wr = api.webRequest;
    if (wr) {
      // capture the real event once, for observational continuity
      let realEvent = null;
      try { realEvent = wr.onAuthRequired; } catch (e) {}
      // capture the originals BEFORE patching: strategy (a) overwrites
      // realEvent.addListener with ours, so a dynamic lookup here would
      // call us back — infinite recursion (34,879 registrations deep on
      // the first run that got this far)
      const origAdd = realEvent && typeof realEvent.addListener === "function"
        ? realEvent.addListener.bind(realEvent) : null;
      const origRemove = realEvent && typeof realEvent.removeListener === "function"
        ? realEvent.removeListener.bind(realEvent) : null;
      const stableAuth = {
        addListener: (fn, filter, extraInfoSpec) => {
          if (authListeners.indexOf(fn) >= 0) return;  // idempotent
          authListeners.push(fn);
          try { origAdd && origAdd(fn, filter); } catch (e) {}
          report("auth", "listener registered (" + authListeners.length + ")");
          if (pendingProxyValue) solicitProxyCredentials(pendingProxyValue);
        },
        removeListener: (fn) => {
          const i = authListeners.indexOf(fn);
          if (i >= 0) authListeners.splice(i, 1);
          try { origRemove && origRemove(fn); } catch (e) {}
        },
        hasListener: (fn) => authListeners.indexOf(fn) >= 0,
      };
      // Redefining the real property is refused: WebKit exposes
      // onAuthRequired as a non-writable data property whose bindings
      // reject redefinition (the descriptor claims configurable, and
      // defineProperty still doesn't take). The event object itself IS
      // stable, so patch its addListener first; if that's locked too,
      // shadow the whole webRequest namespace on the api object — the
      // level that already accepts our method shadowing.
      let installed = false;
      let how = "none";

      // (a) patch the stable event object's addListener
      try {
        if (realEvent) {
          Object.defineProperty(realEvent, "addListener", {
            value: stableAuth.addListener, configurable: true, writable: true });
          Object.defineProperty(realEvent, "removeListener", {
            value: stableAuth.removeListener, configurable: true, writable: true });
          installed = realEvent.addListener === stableAuth.addListener;
          if (installed) how = "event.addListener";
        }
      } catch (e) {}

      // (b) shadow the namespace with a proxy that hands out our event
      // object; every other member stays bound to the real namespace
      if (!installed) {
        try {
          const wrProxy = new Proxy(wr, {
            get(target, prop, receiver) {
              if (prop === "onAuthRequired") return stableAuth;
              const value = Reflect.get(target, prop, target);
              return typeof value === "function" ? value.bind(target) : value;
            },
          });
          try {
            Object.defineProperty(api, "webRequest", {
              value: wrProxy, configurable: true, writable: true, enumerable: true });
          } catch (e) { api.webRequest = wrProxy; }
          installed = api.webRequest.onAuthRequired === stableAuth;
          if (installed) how = "namespace proxy";
        } catch (e) { how = "proxy threw: " + (e && e.message); }
      }

      if (!installed) {
        // report exactly HOW it refused, so the next attempt isn't a guess
        let why = "unknown";
        try {
          const own = Object.getOwnPropertyDescriptor(wr, "onAuthRequired");
          const proto = Object.getOwnPropertyDescriptor(
            Object.getPrototypeOf(wr) || {}, "onAuthRequired");
          const d = own || proto;
          why += "onWr=" + !!own + " onProto=" + !!proto
            + " configurable=" + (d && d.configurable)
            + " hasGet=" + !!(d && d.get) + " hasSet=" + !!(d && d.set)
            + " writable=" + (d && d.writable)
            + " frozen=" + Object.isFrozen(wr)
            + " extensible=" + Object.isExtensible(wr)
            + " stableEvent=" + (wr.onAuthRequired === wr.onAuthRequired);
        } catch (e) { why = "probe threw: " + e.message; }
        report("auth", "onAuthRequired hook FAILED to install — " + why);
      } else {
        report("auth", "onAuthRequired hook installed via " + how);
      }
    } else {
      report("auth", "no webRequest namespace");
    }
  } catch (e) { report("auth", "hook threw: " + (e && e.message)); }

  const proxyServerOf = (value) => {
    const rules = value && value.rules;
    return rules && (rules.singleProxy || rules.proxyForHttps || rules.fallbackProxy);
  };

  function solicitProxyCredentials(value) {
    const server = proxyServerOf(value);
    if (!server) { pendingProxyValue = null; return; }
    if (!authListeners.length) {
      report("auth", "no auth listeners yet, holding solicitation");
      pendingProxyValue = value;
      return;  // retried when one registers
    }
    report("auth", "soliciting credentials for " + server.host + " from " + authListeners.length + " listener(s)");
    pendingProxyValue = null;
    const details = {
      // unique per solicitation: their handler keeps a retry count keyed
      // on requestId and cancels past the second attempt, so a constant id
      // would poison every reconnect after the first
      requestId: "artemis-proxy-preflight-" + Date.now(),
      url: (server.scheme || "https") + "://" + server.host + ":" + (server.port || 443) + "/",
      method: "CONNECT",
      isProxy: true,
      challenger: { host: server.host, port: server.port || 443 },
      scheme: "basic",
      realm: "",
      statusCode: 407,
      statusLine: "HTTP/1.1 407 Proxy Authentication Required",
      responseHeaders: [],
      frameId: 0, parentFrameId: -1, tabId: -1, type: "other",
      timeStamp: Date.now(),
    };
    const deliver = (result) => {
      const creds = result && result.authCredentials;
      if (creds && creds.username !== undefined) {
        report("auth", "credentials obtained, forwarding");
        call("proxy.credentials", { username: String(creds.username), password: String(creds.password || "") }).catch(() => {});
      }
    };
    // an asyncBlocking handler delivers through the CALLBACK and its own
    // promise resolves to undefined (Surfshark's is exactly
    // `async (d, cb) => { if (!cb) return di(d); di(d).then(cb) }`), so
    // watch both paths and take whichever actually yields credentials
    let settled = false;
    const consider = (result) => {
      if (settled) return;
      const creds = result && result.authCredentials;
      if (!(creds && creds.username !== undefined)) return;
      settled = true;
      deliver(result);
    };
    for (const fn of authListeners.slice()) {
      try {
        let returned;
        const fromCallback = new Promise((resolve) => {
          returned = fn(details, resolve);
        });
        Promise.resolve(fromCallback).then(consider).catch(() => {});
        if (returned !== undefined) {
          Promise.resolve(returned).then(consider).catch(() => {});
        }
      } catch (e) { console.error("[artemis-compat] auth listener", e); }
    }
    setTimeout(() => {
      if (!settled) report("auth", "no credentials delivered within 10s");
    }, 10000);
  }

  // @content-resume
  } catch (e) {
    // a compat-layer failure must never be the extension's problem: log
    // and let it run exactly as it would have without us
    try { console.error("[artemis-compat] shim failed:", e && e.message); } catch (e2) {}
  }
})();
