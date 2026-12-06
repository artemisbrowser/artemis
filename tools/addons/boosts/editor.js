// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// the Boost panel's Code tab: one editor per language, talking to the app through
// webkit.messageHandlers.boostEditor; the app sets text with BoostEditor.set(lang, text)
import { basicSetup } from "codemirror";
import { EditorView, keymap } from "@codemirror/view";
import { indentWithTab } from "@codemirror/commands";
import { Compartment } from "@codemirror/state";
import { oneDark } from "@codemirror/theme-one-dark";
import { css } from "@codemirror/lang-css";
import { javascript } from "@codemirror/lang-javascript";

const views = {};
const dark = matchMedia("(prefers-color-scheme: dark)");
const look = new Compartment();
const scheme = () => (dark.matches ? oneDark : []);
dark.addEventListener("change", () => {
  for (const view of Object.values(views)) view.dispatch({ effects: look.reconfigure(scheme()) });
});
const send = (lang, text) => window.webkit?.messageHandlers?.boostEditor?.postMessage({ lang, text });
const theme = EditorView.theme({
  "&": { height: "100%", fontSize: "12px" },
  ".cm-scroller": { fontFamily: "ui-monospace, SF Mono, Menlo, monospace" },
});

function make(lang, parent) {
  views[lang] = new EditorView({
    parent,
    extensions: [
      basicSetup,
      keymap.of([indentWithTab]),
      theme,
      look.of(scheme()),
      lang === "css" ? css() : javascript(),
      EditorView.updateListener.of((u) => u.docChanged && send(lang, u.state.doc.toString())),
    ],
  });
}

window.BoostEditor = {
  mount(lang, parent) { make(lang, parent); },
  set(lang, text) {
    const view = views[lang];
    if (!view || view.state.doc.toString() === text) return;
    view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: text } });
  },
  focus(lang) { views[lang]?.focus(); },
};
