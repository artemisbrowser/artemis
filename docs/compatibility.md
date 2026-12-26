# Extension compatibility

Artemis runs Chrome and Firefox extensions through WebKit's extension support. The three jobs most people check first are tested end to end by the app's own self-test. The tests use the real packages from the Chrome Web Store and addons.mozilla.org.

Last run: 12 December 2026, on `34bcdf76`, macOS 27.2.1. Bitwarden 2026.11.1 relies on two fixes that first ship in the nightly after 1.2.0-nightly.26120822: `a79de55f` lets it sign in and unlock, and `34bcdf76` gets the Chrome Web Store to offer it. Earlier builds aren't offered 2026.11.1 by the Chrome Web Store, and can't unlock it if it arrives another way.

| Job              | Extension                         | What the test checks                                                                                                                                                       | Clip                                    | Still                                                                      |
| ---------------- | --------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------- | -------------------------------------------------------------------------- |
| Password manager | Bitwarden 2026.11.1               | Signs in from its popup, lists the login saved for the page, its Fill button puts the username and password into the form, and the popup then closes itself                | [bitwarden.mp4](compat/bitwarden.mp4)   | [popup](compat/bitwarden-popup.png), [filled](compat/bitwarden-filled.png) |
| Ad blocking      | uBlock Origin Lite 2026.1210.1510 | A script on its default lists stops loading; a plain script on the same page still runs. Its popup opens over the page. Turned off and on again, it has all its rules back | [ublock.mp4](compat/ublock.mp4)         | [popup](compat/ublock-popup.png)                                           |
| Dark mode        | Dark Reader 4.9.135               | A white page turns dark. Its popup's On/Off switch turns it light and dark again                                                                                           | [darkreader.mp4](compat/darkreader.mp4) | [on](compat/darkreader-on.png), [off](compat/darkreader-off.png)           |

## How it is tested

Every page is served from the test itself on 127.0.0.1, so no outside site can change the result. Artemis's built-in blocker is switched off for the ad-blocking test, so any blocking comes from the extension.

- [`SelfTest+ExtensionProof.swift`](../Artemis/models/selftest/SelfTest+ExtensionProof.swift) (group `extensionproof`) runs on every full self-test. It checks that uBlock Origin Lite blocks a listed script and that Dark Reader darkens a page.
- The same group checks that the Chrome Web Store offers Artemis Bitwarden 2026.11.1, which needs Chrome 134 or later.
- [`SelfTest+DiskWrites.swift`](../Artemis/models/selftest/SelfTest+DiskWrites.swift) (group `diskwrites`) turns uBlock Origin Lite off while it writes its rules: 500 ms and 1500 ms after its first rule sync, and in the middle of a write. Each time, it checks that all the rules are back once it is on again.
- [`SelfTest+StageParityShots.swift`](../Artemis/models/selftest/SelfTest+StageParityShots.swift) (group `parityshots`) is opt-in. It runs all three jobs above through each extension's own popup and saves the frames the clips are made from.
- Bitwarden signs in to a throwaway Vaultwarden server on 127.0.0.1, holding one test login. [`tools/parity-vault/vault.sh`](../tools/parity-vault/vault.sh) starts and seeds it. Bitwarden accepts only https servers, so the server uses a self-signed certificate, and only the test trusts it.
- [`SelfTest+ExtensionRuntimeProbe.swift`](../Artemis/models/selftest/SelfTest+ExtensionRuntimeProbe.swift) checks the extension APIs these jobs rely on, such as `fetch` with a request body, which Bitwarden's sign-in uses.

To run it yourself:

```sh
tools/parity-vault/vault.sh up    # needs docker
ARTEMIS_SELFTEST=parityshots,extensionproof   # set in a Debug lab build's environment
tools/parity-vault/vault.sh down
```

## Also tested

A wider check installs the 500 most-installed extensions from the Chrome Web Store and addons.mozilla.org into a lab build, starts each one, and opens its popup and options page. It looks for errors and for pages that stay blank or freeze. It does not sign in to anything, so it shows that an extension starts and draws its pages, not that every feature works.

From that nightly on, the Chrome Web Store also offers Artemis the extensions that need a newer Chrome than it used to name. These now install from the store and start: Bitwarden 2026.11.1, 1Password 8.12.48.25, Text Blaze 3.3.21, Violentmonkey 2.50.0 and Flexera Web Metering 26.1.0. MetaMask installs too, but doesn't work yet (see below). From the nightly after that one, Keep Awake 1.2.32 works as well: Artemis offers `chrome.power`, so an extension can keep the Mac awake once you allow "Keep your Mac awake" as you install it.

These were fixed or confirmed in the December 2026 pass:

- Password managers: 1Password 8.12.48.25 (Chrome and Firefox), iCloud Passwords 3.4.1, Proton Pass 1.45.0, Keeper 18.3.1, RoboForm 10.0.2.0 and MultiPassword 2.5.18 (to their sign-in pages)
- Ad blocking and privacy: Ghostery 10.6.16 (Chrome and Firefox), Adblock Plus 4.55.0, Malwarebytes Browser Guard 3.3.11, Decentraleyes 3.0.3, Cookie AutoDelete 3.8.2 (Firefox), Web Threat Shield 2.3.26191.1, Bitdefender Web Sage 4.0.9
- Shopping: Honey 19.8.0, Keepa 5.80
- Writing and translation: LanguageTool 11.5.0 (Chrome) and 11.3.1 (Firefox), QuillBot 4.129.0, Google Input Tools 110, Google Dictionary 4.2.6, TWP - Translate Web Pages 10.2.1.0, NaturalReader 8.0.6, Immersive Translate 1.35.4, MaxAI 8.37.5, AIPRM 1.4.10.13, ImTranslator 21.0
- Video: Enhancer for YouTube 3.0.19 (Chrome) and 2.0.136 (Firefox), TubeBuddy 2323, 7TV 3.1.27, Video Download Helper 10.7.9.2 (Chrome and Firefox)
- Saving and reading: SingleFile 1.45.0, FireShot 1.12.18 (Firefox), Read Aloud 2.1.13, Global Speed 3.4.124, Zotero Connector 5.0.218
- VPNs: Touch VPN 5.0.23, Hotspot Shield 5.2.13, Browsec 4.1.2
- Tools: Adobe Acrobat 26.11.2.0 (options page), ColorZilla 4.1 (Chrome) and 3.4 (Firefox), Coinbase Wallet 3.151.1, Claude 1.0.111, IE Tab 19.11.29.1, Brisk Teaching 1.0.448, Auto Refresh Plus 9.3.1, FoxyProxy 9.9 (popup), Startpage 2.1.1 (Firefox), Pendo Launcher 5.98.0, BTRoblox 3.7.1, Ecosia 6.5.3 (Firefox), Tactiq 3.1.7933, Violentmonkey 2.50.0, Stylus 2.4.18 (Chrome), ScriptCat 1.5.2, StayFocusd 4.8.3, Custom Cursor 4.1.5, Click&Clean 9.8.2.0, Redux DevTools 3.2.12, Google Scholar Button 3.6, Trust Wallet 26.48.2, Slush 26.22.6

## Extensions that can't work yet

- Kaspersky Protection, Web PKI, Госплагин, Certisign, Web Signer, ActivID, Fortinet, Avaya, Browser Security Plus, 影刀RPA, Рутокен Коннект, ГИС НР and other signing or agent plug-ins: their pages open, but they talk to a desktop app from the same vendor, mostly through native messaging, which Artemis doesn't offer to outside apps.
- MetaMask 13.61.0: it installs and opens, but its LavaMoat sandbox fails as it starts ("property "URL" of globalThis is inaccessible under scuttling mode").
- Norton Password Manager, Avira and Solflare: they wait for push messages (`chrome.gcm`), which WebKit has no service for.
- Loom and the volume boosters: they record the tab's picture or sound (`tabCapture`), which WebKit doesn't expose to extensions.
- Free Download Manager: it checks for Chrome's exact user agent and stops.
- Firefox container extensions: they need Firefox's `contextualIdentities`; Artemis separates sites with profiles instead.
- Tree Style Tab: it replaces the sidebar and moves tabs (`tabs.move`), which Artemis doesn't let extensions do yet.
- Voice In and Screen Recorder: they need the microphone or camera, which Artemis doesn't let extensions ask for.
- eJOY: it talks to a second extension of its own, and WebKit has no messaging between extensions.
- Surfshark (Firefox): it calls `XPCNativeWrapper`, which exists only inside Firefox.
- Adobe Photoshop: it reads `navigator.connection`, which WebKit doesn't have.
- NoScript 13.6.40 (Firefox): its pages open, but it fetches each page's rules through a request its own blocking `webRequest` listener answers, and WebKit's `webRequest` can only watch.

## Known limits

- Extensions get the APIs that WebKit implements. Where Chrome has an API WebKit lacks, Artemis fills the gap where it can. When an extension still fails, report it with the extension's name.
- The Bitwarden test uses a self-hosted server rather than bitwarden.com, so it needs no real account. The extension code is the same either way.
