// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

/// every setting the Settings search can find; each case marks its row with `.settingsAnchor`
nonisolated enum SettingID: String, CaseIterable, Sendable {
    case defaultBrowser
    case importBrowser
    case showOnboarding
    case whatsNew
    case showWhatsNew
    case changelog
    case updateChannel
    case autoUpdate
    case autoInstall
    case checkForUpdates
    case exportLogs
    case discord
    case socialX
    case bluesky
    case reddit
    case sourceCode
    case usageAnalytics
    case errorReportsState
    case exportBackup
    case restoreBackup
    case hardReset
    case licence
    case acknowledgements
    case website
    case swipeNavigation
    case hapticsSpaceSwitch
    case hapticsReorder
    case hapticsResizeStep
    case developerBar
    case downloadsFolder
    case downloadsAsk
    case capturesScreenshots
    case capturesPreset
    case capturesPresets
    case capturesExport
    case capturesWarn
    case capturesAskToDelete
    case capturesRulerZoom
    case captureSecrets
    case tabSleep
    case sleepingTabsLook
    case autoPictureInPicture
    case miniPlayerCorners
    case miniPlayerSkip
    case miniPlayerSiteButtons
    case edgeThickness
    case tabLayout
    case nowPlaying
    case shortcuts
    case resetShortcuts
    case shortcutsTour
    case folderSecondLine
    case folderTabCount
    case appIcon
    case profileList
    case profileName
    case tabProfiles
    case searchEngine
    case searchSuggestions
    case archiveAfter
    case translateTo
    case translationRules
    case pageWatches
    case deleteProfile
    case savedPasswords
    case suggestedPasswords
    case leakCheck
    case offerToSavePasswords
    case fillPasswords
    case unlockPasswords
    case neverSaved
    case importExportPasswords
    case importApplePasswords
    case addresses
    case cards
    case fillAddresses
    case fillCards
    case offerToSaveAutofill
    case unlockCards
    case unlockAddresses
    case clearTimeRange
    case clearHistory
    case clearCookies
    case clearCache
    case clearArchive
    case clearPageText
    case clearAutofill
    case clearAgentChats
    case clearDownloads
    case clearZoom
    case clearPermissions
    case clearNow
    case blockAds
    case hideCookies
    case hideAnnoyances
    case cleanLinks
    case copyCleanLinks
    case adultHistory
    case faviconsFromDuckDuckGo
    case updateBlocklists
    case incognitoTouchID
    case fingerprintDefence
    case siteBlocking
    case sitePermissions
    case forgetAllSites
    case appleEventsJavaScript
    case incognitoAppleScript
    case spotlight
    case errorReports
    case sendFeedback
    case dataFolder
    case favouriteRows
    case resizeSteps
    case pageBlur
    case pageBlurDrag
    case pageBlurSidebar
    case pageBlurPanel
    case revealDelay
    case hoverArea
    case revealSpeed
    case spaceSwitchSpeed
    case spaceHeader
    case newTabPage
    case pinnedLinksPeek
    case pinnedSeparation
    case pinnedFoldKeepsAwake
    case splitOffDestination
    case tabPreviews
    case previewSites
    case splitDirection
    case splitGapMatchesEdge
    case splitGap
    case paneHold
    case splitInnerCorners
    case autoResizePanes
    case dimInactivePanes
    case linkedSplits
    case dropGuides
    case routingRules
    case describeRule
    case externalLinks
    case webApps
    case peekCorner
    case scoutFrame
    case bangs
    case customSearchEngines
    case scopeLayout
    case scopesAfterOpening
    case scopesWhileOpen
    case preloadTopHit
    case instantAnswers
    case indexPageText
    case eraseIndex
    case extensionsEnabled
    case boostsAddon
    case devToolsAddon
    case webAppsAddon
    case intelligenceAddon
    case agentAddon
    case captureAddon
    case easelsAddon
    case boostsEnabled
    case boostIndicator
    case boostDark
    case boosts
    case installedExtensions
    case extensionStore
    case suggestedExtensions
    case extensionFromDisk
    case onDeviceModel
    case tidyTabNames
    case askAboutPage
    case iconIdeas
    case askSettings
    case askHistory
    case rulesFromWords
    case sortTabs
    case addEngine
    case builtInAgent
    case agentFillsSaved
    case agentsEnabled
    case agentSetup
    case agentConnect
    case agentSpaces
    case agentScripts
    case agentsFillSaved
    case agentAdvanced
    case agentPowersProfile
    case agentPowerFrames
    case agentPowerLogs
    case agentPowerMarkup
    case agentPowerCaptures
    case agentPowerViewport
    case agentPowerNative
    case agentPowerDialogs
    case agentPowerDownloads
    case agentPowerRepl
    case agentPowerFiles
    case agentPowerCookies
    case agentPowerSignedFetch
    case agentPowerAnySite
    case agentPowerHttpOnly
    case agentFiles
    case agentFolders
    case approvedAgents
    case connectedAgents
}

nonisolated struct SettingsEntry: Sendable {
    let pane: SettingsPane
    /// the profile page the row sits on, nil when it's on the pane itself
    var page: ProfilesNavigator.Page? = nil
    let title: String
    /// the visible section header above the row
    var section: String? = nil
    /// words a person might search for that the title doesn't say
    var keywords: [String] = []
}

nonisolated extension SettingID {
    var entry: SettingsEntry {
        switch self {
        case .defaultBrowser:
            SettingsEntry(
                pane: .general, title: "Make Artemis Your Default Browser", section: "Default Browser",
                keywords: ["default app", "link handler", "set as default"])
        case .importBrowser:
            SettingsEntry(
                pane: .general, title: "Import from another browser",
                keywords: ["arc", "chrome", "safari", "bookmarks", "migrate"])
        case .showOnboarding:
            SettingsEntry(pane: .about, title: "Show onboarding", keywords: ["intro", "welcome", "setup", "first run", "tour"])
        case .whatsNew:
            SettingsEntry(pane: .about, title: "What's new", keywords: ["release notes", "changes", "highlights", "changelog"])
        case .showWhatsNew:
            SettingsEntry(
                pane: .about, title: "Show what's new after an update",
                keywords: ["release notes", "highlights", "after updating", "animation"])
        case .changelog:
            SettingsEntry(pane: .about, title: "Changelog", keywords: ["release notes", "history", "versions", "what changed"])
        case .updateChannel:
            SettingsEntry(
                pane: .about, title: "Channel", section: "Updates",
                keywords: ["beta", "release channel", "prerelease", "nightly"])
        case .autoUpdate:
            SettingsEntry(
                pane: .about, title: "Check for updates automatically", section: "Updates",
                keywords: ["auto update", "software update", "sparkle"])
        case .autoInstall:
            SettingsEntry(
                pane: .about, title: "Install updates automatically", section: "Updates",
                keywords: ["auto update", "download updates", "background", "silent"])
        case .checkForUpdates:
            SettingsEntry(
                pane: .about, title: "Check Now", section: "Updates",
                keywords: ["update", "version", "upgrade"])
        case .exportLogs:
            SettingsEntry(
                pane: .about, title: "Export Logs", section: "Feedback & Community",
                keywords: ["diagnostics", "crash", "errors", "debug", "bug report", "support"])
        case .discord:
            SettingsEntry(
                pane: .about, title: "Discord", section: "Feedback & Community",
                keywords: ["chat", "server", "help", "support", "community"])
        case .socialX:
            SettingsEntry(pane: .about, title: "X", section: "Feedback & Community", keywords: ["twitter", "social", "follow", "news"])
        case .bluesky:
            SettingsEntry(pane: .about, title: "Bluesky", section: "Feedback & Community", keywords: ["social", "follow", "news"])
        case .reddit:
            SettingsEntry(pane: .about, title: "Reddit", section: "Feedback & Community", keywords: ["social", "follow", "community"])
        case .sourceCode:
            SettingsEntry(
                pane: .about, title: "Source code", section: "Feedback & Community",
                keywords: ["github", "open source", "repository", "contribute"])
        case .usageAnalytics:
            SettingsEntry(
                pane: .about, title: ActiveCount.title, section: "Privacy",
                keywords: ["usage analytics", "tracking", "telemetry", "statistics", "metrics", "active users", "ip address"])
        case .errorReportsState:
            SettingsEntry(
                pane: .about, title: "Error reports", section: "Privacy",
                keywords: ["crash reports", "diagnostics"])
        case .exportBackup:
            SettingsEntry(
                pane: .about, title: "Export Backup…", section: "Backup",
                keywords: ["save settings", "transfer", "archive", "move to another mac"])
        case .restoreBackup:
            SettingsEntry(
                pane: .about, title: "Restore from Backup…", section: "Backup",
                keywords: ["import settings", "transfer", "recover"])
        case .hardReset:
            SettingsEntry(
                pane: .about, title: "Hard Reset…", section: "Reset",
                keywords: ["erase", "factory reset", "start over", "delete everything", "wipe", "fresh install"])
        case .licence:
            SettingsEntry(
                pane: .about, title: "Licence", section: "Credits",
                keywords: ["license", "gpl", "legal", "terms"])
        case .acknowledgements:
            SettingsEntry(
                pane: .about, title: "Acknowledgements", section: "Credits",
                keywords: [
                    "third party", "open source libraries", "licences", "notices", "attribution", "block lists",
                    "contributors", "thank you", "thanks", "people", "community", "pull requests",
                ] + Contributor.all.flatMap { [$0.name, $0.login] } + Acknowledgement.all.map(\.name))
        case .website:
            SettingsEntry(
                pane: .about, title: "Website", section: "Credits",
                keywords: ["artemisbrowser.app", "homepage", "download"])
        case .developerBar:
            SettingsEntry(
                pane: .general, title: "Developer Mode on local sites", section: "Navigation",
                keywords: ["developer mode", "localhost", "dev server", "console", "errors", "responsive", "hard reload"])
        case .swipeNavigation:
            SettingsEntry(
                pane: .general, title: "Swipe between pages", section: "Navigation",
                keywords: ["gestures", "trackpad", "back", "forward", "two finger swipe"])
        case .hapticsSpaceSwitch:
            SettingsEntry(
                pane: .general, title: "Haptic feedback when switching spaces", section: "Navigation",
                keywords: ["haptics", "trackpad", "force touch", "vibration", "tap", "swipe"])
        case .hapticsReorder:
            SettingsEntry(
                pane: .general, title: "Haptic feedback when reordering tabs", section: "Navigation",
                keywords: ["haptics", "trackpad", "force touch", "vibration", "tap", "drag"])
        case .hapticsResizeStep:
            SettingsEntry(
                pane: .general, title: "Haptic feedback when resizing in steps", section: "Navigation",
                keywords: ["haptics", "trackpad", "force touch", "vibration", "tap", "width"])
        case .downloadsFolder:
            SettingsEntry(
                pane: .general, title: "Save downloads to", section: "Downloads",
                keywords: ["download location", "download folder", "save path"])
        case .downloadsAsk:
            SettingsEntry(
                pane: .general, title: "Ask where to save each file", section: "Downloads",
                keywords: ["save as", "download prompt", "choose location"])
        case .capturesScreenshots:
            SettingsEntry(
                pane: .addon(.capture), title: "Show macOS screenshots in Library", section: "Captures",
                keywords: ["screenshot folder", "capture", "desktop", "screen shot"])
        case .capturesPreset:
            SettingsEntry(
                pane: .addon(.capture), title: "Apply to every capture", section: "Captures",
                keywords: ["preset", "screenshot", "format", "jpeg", "padding", "background", "redact", "blur"])
        case .capturesPresets:
            SettingsEntry(
                pane: .addon(.capture), title: "Presets", section: "Captures",
                keywords: ["capture preset", "screenshot", "edit", "delete", "new", "format", "quality", "padding", "background", "resize"])
        case .capturesExport:
            SettingsEntry(
                pane: .addon(.capture), title: "Export panel", section: "Captures",
                keywords: ["capture export", "layout", "preview", "compact", "save", "share", "screenshot"])
        case .capturesWarn:
            SettingsEntry(
                pane: .addon(.capture), title: "Warn about sensitive text", section: "Captures",
                keywords: ["redact", "blur", "email", "password", "card number", "api key", "private", "screenshot"])
        case .capturesAskToDelete:
            SettingsEntry(
                pane: .addon(.capture), title: "Ask before deleting a capture", section: "Captures",
                keywords: ["confirm", "close", "discard", "delete screenshot", "don't show again", "warning", "esc"])
        case .capturesRulerZoom:
            SettingsEntry(
                pane: .addon(.capture), title: "Magnify a ruler's edge", section: "Captures",
                keywords: ["measure", "lens", "loupe", "auto zoom", "focus", "pixel", "screenshot"])
        case .captureSecrets:
            SettingsEntry(
                pane: .addon(.intelligence), title: "Spot secrets in captures", section: "Features",
                keywords: ["ai", "redact", "password", "token", "screenshot", "sensitive"])
        case .tabSleep:
            SettingsEntry(
                pane: .tabs, title: "Sleep tabs after", section: "Memory",
                keywords: ["hibernate", "memory saver", "discard tabs", "tab suspender", "ram"])
        case .sleepingTabsLook:
            SettingsEntry(
                pane: .tabs, title: "Mark sleeping tabs", section: "Memory",
                keywords: ["asleep", "dim", "moon", "unloaded", "hibernated", "suspended tabs"])
        case .autoPictureInPicture:
            SettingsEntry(
                pane: .media, title: "Auto-enter when covered", section: "Mini-Player",
                keywords: ["pip", "picture in picture", "floating video", "auto pip"])
        case .miniPlayerCorners:
            SettingsEntry(
                pane: .media, title: "Corner rounding", section: "Mini-Player",
                keywords: ["picture in picture", "pip", "corner radius"])
        case .miniPlayerSkip:
            SettingsEntry(
                pane: .media, title: "Skip buttons jump", section: "Mini-Player",
                keywords: ["picture in picture", "seek", "skip seconds", "rewind"])
        case .miniPlayerSiteButtons:
            SettingsEntry(
                pane: .media, title: "Site Buttons", section: "Site Buttons",
                keywords: ["mini-player buttons", "pip buttons", "pills", "media controls"])
        case .edgeThickness:
            SettingsEntry(
                pane: .appearance, title: "Edge thickness", section: "Window",
                keywords: ["border", "padding", "inset", "frame", "margin"])
        case .tabLayout:
            SettingsEntry(
                pane: .sidebar, title: "Tabs", section: "Layout",
                keywords: ["sidebar position", "sidebar on the right", "right side", "left side", "flip", "swap", "vertical tabs"]
                    + (WindowChrome.offersTop ? ["tab bar", "horizontal tabs", "tabs on top"] : []))
        case .nowPlaying:
            SettingsEntry(
                pane: .media, title: "Now playing", section: "Sidebar",
                keywords: ["media controls", "music", "audio", "playback"])
        case .shortcuts:
            SettingsEntry(
                pane: .shortcuts, title: "Keyboard shortcuts",
                keywords: ["hotkeys", "key bindings", "keybindings", "rebind", "remap", "customise keys", "change shortcut"])
        case .resetShortcuts:
            SettingsEntry(pane: .shortcuts, title: "Reset All", keywords: ["default shortcuts", "restore keys", "undo changes"])
        case .shortcutsTour:
            SettingsEntry(
                pane: .shortcuts, title: "Learn the Essentials",
                keywords: ["tour", "walkthrough", "basics", "learn shortcuts", "tutorial", "essential shortcuts"])
        case .folderSecondLine:
            SettingsEntry(
                pane: .sidebar, title: "Second line", section: "Folders",
                keywords: ["folder preview", "hover", "subtitle"])
        case .folderTabCount:
            SettingsEntry(
                pane: .sidebar, title: "Tab count", section: "Folders",
                keywords: ["folder badge", "number of tabs"])
        case .appIcon:
            SettingsEntry(
                pane: .appearance, title: "App Icon", section: "App Icon",
                keywords: ["dock icon", "theme", "alternate icon", "home icon", "unlock"])
        case .profileList:
            SettingsEntry(
                pane: .profiles, title: "Your Profiles",
                keywords: ["new profile", "add profile", "delete profile", "favourites", "identities"])
        case .profileName:
            SettingsEntry(
                pane: .profiles, title: "Rename",
                keywords: ["profile name", "profile icon", "change icon"])
        case .tabProfiles:
            SettingsEntry(
                pane: .profiles, title: "Per-tab profiles",
                keywords: ["change profile", "tab profile", "different profile", "other profile", "one tab"])
        case .searchEngine:
            SettingsEntry(
                pane: .profiles, title: "Search engine", section: "Search",
                keywords: ["default search", "google", "duckduckgo", "search provider"])
        case .searchSuggestions:
            SettingsEntry(
                pane: .profiles, title: "Search engine suggestions", section: "Search",
                keywords: ["autocomplete", "completions", "suggest"])
        case .archiveAfter:
            SettingsEntry(
                pane: .profiles, title: "Archive tabs after", section: "Tabs",
                keywords: ["auto-archive", "close old tabs", "tab cleanup", "today tabs", "unpinned tabs"])
        case .translateTo:
            SettingsEntry(
                pane: .profiles, title: "Translate pages to", section: "Translation",
                keywords: ["translation language", "foreign", "locale"])
        case .translationRules:
            SettingsEntry(
                pane: .profiles, title: "Translation rules", section: "Translation",
                keywords: ["always translate", "never translate", "translate exceptions"])
        case .pageWatches:
            SettingsEntry(
                pane: .profiles, title: "Watched Pages", section: "Watched Pages",
                keywords: ["watch for changes", "monitor page", "page alerts", "restock", "price"])
        case .deleteProfile:
            SettingsEntry(
                pane: .profiles, title: "Delete Profile…",
                keywords: ["remove profile", "erase profile"])
        case .savedPasswords:
            SettingsEntry(
                pane: .profiles, page: .passwords, title: "Passwords", section: "Passwords",
                keywords: ["logins", "passkeys", "saved passwords", "credentials", "keychain"])
        case .suggestedPasswords:
            SettingsEntry(
                pane: .profiles, page: .passwords, title: "Add Suggested Password…", section: "Suggested Passwords",
                keywords: ["password generator", "recipe", "root password", "strong password"])
        case .leakCheck:
            SettingsEntry(
                pane: .profiles, page: .passwords, title: "Check roots against known leaks", section: "Suggested Passwords",
                keywords: ["have i been pwned", "breach", "compromised", "leaked passwords"])
        case .offerToSavePasswords:
            SettingsEntry(
                pane: .profiles, page: .passwords, title: "Offer to save passwords", section: "Options",
                keywords: ["save logins", "password prompt", "remember passwords"])
        case .fillPasswords:
            SettingsEntry(
                pane: .profiles, page: .passwords, title: "Fill from suggestions", section: "Options",
                keywords: ["autofill passwords", "fill logins", "login suggestions"])
        case .unlockPasswords:
            SettingsEntry(
                pane: .profiles, page: .passwords, title: "Passwords", section: "Ask for Touch ID",
                keywords: ["lock passwords", "require authentication", "biometric", "password timeout"])
        case .neverSaved:
            SettingsEntry(
                pane: .profiles, page: .passwords, title: "Never Saved", section: "Never Saved",
                keywords: ["blocked sites", "never save", "exceptions"])
        case .importExportPasswords:
            SettingsEntry(
                pane: .profiles, page: .passwords, title: "Import CSV…", section: "Import & Export",
                keywords: ["export passwords", "import passwords", "1password", "bitwarden", "backup"])
        case .importApplePasswords:
            SettingsEntry(
                pane: .profiles, page: .passwords, title: "Import from Apple Passwords…", section: "Import & Export",
                keywords: ["apple passwords", "keychain", "icloud keychain", "passkeys", "credential exchange", "cxf"])
        case .addresses:
            SettingsEntry(
                pane: .profiles, page: .autofill, title: "Add Details…", section: "Your Details",
                keywords: ["saved addresses", "shipping address", "home address", "contact info", "telephone number", "mobile number", "email"])
        case .cards:
            SettingsEntry(
                pane: .profiles, page: .autofill, title: "Add Card…", section: "Cards",
                keywords: ["credit card", "debit card", "payment methods", "saved cards"])
        case .fillAddresses:
            SettingsEntry(
                pane: .profiles, page: .autofill, title: "Fill details", section: "Options",
                keywords: ["autofill address", "form fill"])
        case .fillCards:
            SettingsEntry(
                pane: .profiles, page: .autofill, title: "Fill cards", section: "Options",
                keywords: ["autofill card", "payment autofill", "credit card"])
        case .offerToSaveAutofill:
            SettingsEntry(
                pane: .profiles, page: .autofill, title: "Offer to save", section: "Options",
                keywords: ["save addresses", "save cards", "remember forms"])
        case .unlockCards:
            SettingsEntry(
                pane: .profiles, page: .autofill, title: "Cards", section: "Ask for Touch ID",
                keywords: ["lock cards", "require authentication", "biometric"])
        case .unlockAddresses:
            SettingsEntry(
                pane: .profiles, page: .autofill, title: "Details", section: "Ask for Touch ID",
                keywords: ["lock addresses", "require authentication", "biometric"])
        case .clearTimeRange:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Time range",
                keywords: ["last hour", "all time", "period", "clear browsing data"])
        case .clearHistory:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Browsing history",
                keywords: ["visited pages", "delete history", "clear browsing data"])
        case .clearCookies:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Cookies and site data",
                keywords: ["sign out", "local storage", "delete cookies"])
        case .clearCache:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Cached files and images",
                keywords: ["cache", "temporary files", "free space"])
        case .clearArchive:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Archived tabs",
                keywords: ["archive", "library", "old tabs"])
        case .clearPageText:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Indexed page text",
                keywords: ["full text index", "page index", "search index"])
        case .clearAutofill:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Saved details and cards",
                keywords: ["autofill", "credit cards", "form data", "saved addresses"])
        case .clearAgentChats:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Agent chats",
                keywords: ["agent", "claude", "conversations", "chat history"])
        case .clearDownloads:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Downloads list", section: "Every Profile",
                keywords: ["download history", "clear downloads"])
        case .clearZoom:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Per-site zoom levels", section: "Every Profile",
                keywords: ["page zoom", "text size", "magnification"])
        case .clearPermissions:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Site permissions",
                keywords: ["camera", "microphone", "location", "reset permissions"])
        case .clearNow:
            SettingsEntry(
                pane: .profiles, page: .clearData, title: "Clear…",
                keywords: ["clear browsing data", "delete data", "wipe", "erase history"])
        case .blockAds:
            SettingsEntry(
                pane: .privacy, title: "Block ads & trackers", section: "Content Blocking",
                keywords: ["adblock", "ublock", "advertising", "tracking sites", "filter lists"])
        case .hideCookies:
            SettingsEntry(
                pane: .privacy, title: "Hide cookie banners", section: "Content Blocking",
                keywords: ["cookie notices", "cookie pop-ups", "consent", "gdpr"])
        case .hideAnnoyances:
            SettingsEntry(
                pane: .privacy, title: "Hide page clutter", section: "Content Blocking",
                keywords: ["annoyances", "newsletter", "social widgets", "share buttons", "notification prompts", "fanboy"])
        case .cleanLinks:
            SettingsEntry(
                pane: .privacy, title: "Clean links", section: "Content Blocking",
                keywords: ["tracking parameters", "fbclid", "gclid", "link tracking", "strip links"])
        case .copyCleanLinks:
            SettingsEntry(
                pane: .privacy, title: "Copy Clean Links with ⌘C", section: "Content Blocking",
                keywords: ["copy link", "clipboard", "copy url", "tracking parameters", "utm"])
        case .adultHistory:
            SettingsEntry(
                pane: .privacy, title: "Keep adult sites out of history", section: "Incognito and Your Data",
                keywords: ["nsfw", "porn", "private history", "suggestions"])
        case .faviconsFromDuckDuckGo:
            SettingsEntry(
                pane: .privacy, title: "Site icons from DuckDuckGo", section: "Incognito and Your Data",
                keywords: ["favicon", "favicons", "duckduckgo", "ddg", "google", "globe", "icon service"])
        case .updateBlocklists:
            SettingsEntry(
                pane: .privacy, title: "Update Blocklists", section: "Content Blocking",
                keywords: ["refresh filters", "download lists"])
        case .incognitoTouchID:
            SettingsEntry(
                pane: .privacy, title: "Touch ID for incognito windows", section: "Incognito and Your Data",
                keywords: ["private browsing", "lock incognito", "private window", "biometric"])
        case .fingerprintDefence:
            SettingsEntry(
                pane: .privacy, title: "Randomise device readings", section: "Fingerprint Defence",
                keywords: ["fingerprinting", "canvas", "anonymity", "fonts"])
        case .siteBlocking:
            SettingsEntry(
                pane: .privacy, title: "Blocking by Site", section: "Blocking by Site",
                keywords: ["site exceptions", "allow ads", "whitelist", "allowlist", "trackers on this site", "cookie banners", "turn off blocking"])
        case .sitePermissions:
            SettingsEntry(
                pane: .privacy, title: "Site Permissions", section: "Site Permissions",
                keywords: ["camera", "microphone", "location", "notifications", "allowed sites"])
        case .forgetAllSites:
            SettingsEntry(
                pane: .privacy, title: "Forget All Sites", section: "Site Permissions",
                keywords: ["reset permissions", "clear permissions", "revoke"])
        case .appleEventsJavaScript:
            SettingsEntry(
                pane: .privacy, title: "JavaScript from Apple Events", section: "Automation",
                keywords: ["applescript", "shortcuts", "osascript", "scripting"])
        case .incognitoAppleScript:
            SettingsEntry(
                pane: .privacy, title: "Incognito tabs in AppleScript", section: "Automation",
                keywords: ["scripting", "private windows", "apple events"])
        case .spotlight:
            SettingsEntry(
                pane: .privacy, title: "Spaces and tabs in Spotlight", section: "Automation",
                keywords: ["siri", "system search", "shortcuts", "core spotlight"])
        case .errorReports:
            SettingsEntry(
                pane: .privacy, title: "Send error reports", section: "Reports",
                keywords: ["crash reports", "diagnostics", "telemetry", "analytics"])
        case .sendFeedback:
            SettingsEntry(
                pane: .about, title: "Send Feedback…", section: "Feedback & Community",
                keywords: ["bug report", "contact", "feature request", "support"])
        case .dataFolder:
            SettingsEntry(
                pane: .about, title: "Browsing data", section: "Privacy",
                keywords: ["show data folder in finder", "storage location", "json files", "profile folder", "stored locally"])
        case .favouriteRows:
            SettingsEntry(
                pane: .sidebar, title: "Favourites", section: "Layout",
                keywords: ["favorites", "favourite rows", "rows of four", "even rows", "grid", "tiles"])
        case .resizeSteps:
            SettingsEntry(
                pane: .sidebar, title: "Resize the sidebar in steps", section: "Resizing",
                keywords: ["sidebar width", "snap", "shift drag", "agent panel width"])
        case .pageBlur:
            SettingsEntry(
                pane: .sidebar, title: "Blur the page while it changes size", section: "Resizing",
                keywords: ["blurred page", "resize blur", "frosted", "page jumps"])
        case .pageBlurDrag:
            SettingsEntry(
                pane: .sidebar, title: "Dragging an edge", section: "Resizing",
                keywords: ["blur the page while dragging", "resize blur"])
        case .pageBlurSidebar:
            SettingsEntry(
                pane: .sidebar, title: "Hiding or showing the sidebar", section: "Resizing",
                keywords: ["blur the page", "sidebar blur"])
        case .pageBlurPanel:
            SettingsEntry(
                pane: .sidebar, title: "Opening or closing the agent panel", section: "Resizing",
                keywords: ["blur the page", "agent panel blur"])
        case .revealDelay:
            SettingsEntry(
                pane: .sidebar, title: "Reveal delay", section: "Reveal",
                keywords: ["hover delay", "auto-hide sidebar", "peek sidebar"])
        case .hoverArea:
            SettingsEntry(
                pane: .sidebar, title: "Hover area", section: "Reveal",
                keywords: ["edge width", "hot zone", "trigger area"])
        case .revealSpeed:
            SettingsEntry(
                pane: .sidebar, title: "Reveal speed", section: "Reveal",
                keywords: ["animation speed", "slide duration"])
        case .spaceSwitchSpeed:
            SettingsEntry(
                pane: .sidebar, title: "Switching speed", section: "Spaces",
                keywords: ["space animation", "transition", "swipe spaces"])
        case .spaceHeader:
            SettingsEntry(
                pane: .sidebar, title: "Space header", section: "Spaces",
                keywords: ["space name", "space title", "space icon", "hide space name", "space line", "compact sidebar"])
        case .newTabPage:
            SettingsEntry(
                pane: .tabs, title: "New tabs open a page", section: "New Tabs",
                keywords: ["blank tab", "new tab page", "search bar", "command bar", "new tab extension", "homepage"])
        case .pinnedLinksPeek:
            SettingsEntry(
                pane: .tabs, title: "Open other sites in Peek", section: "Pinned Tabs",
                keywords: ["favourites", "favorites", "links", "glance", "preview", "external site", "stay on page"])
        case .pinnedSeparation:
            SettingsEntry(
                pane: .tabs, title: "When separating", section: "Pinned Tabs",
                keywords: ["split pinned tab", "pinned slot", "duplicate pinned"])
        case .pinnedFoldKeepsAwake:
            SettingsEntry(
                pane: .tabs, title: "Folding hides only sleeping pins", section: "Pinned Tabs",
                keywords: ["collapse pinned", "fold", "hide pinned tabs", "awake", "asleep", "open pins"])
        case .splitOffDestination:
            SettingsEntry(
                pane: .tabs, title: "Separated tab goes to", section: "Pinned Tabs",
                keywords: ["separate tab", "split-off tab", "today", "unpinned", "new tab position"])
        case .tabPreviews:
            SettingsEntry(
                pane: .tabs, title: "Show previews", section: "Previews",
                keywords: ["hover cards", "tab preview", "unread count", "pinned tab card"])
        case .previewSites:
            SettingsEntry(
                pane: .tabs, title: "Gmail", section: "Previews",
                keywords: ["github", "outlook", "icloud mail", "notifications", "recent pages"])
        case .splitDirection:
            SettingsEntry(
                pane: .tabs, title: "New splits open", section: "Split View",
                keywords: ["split screen", "columns", "rows", "side by side", "tiling"])
        case .autoResizePanes:
            SettingsEntry(
                pane: .tabs, title: "Auto-resize panes", section: "Split View",
                keywords: ["equal sizes", "split sizes", "rearrange"])
        case .splitGapMatchesEdge:
            SettingsEntry(
                pane: .tabs, title: "Match edge thickness", section: "Split View",
                keywords: ["gap", "pane spacing", "separation", "edge width"])
        case .splitGap:
            SettingsEntry(
                pane: .tabs, title: "Pane gap", section: "Split View",
                keywords: ["gap", "pane spacing", "separation", "touching"])
        case .splitInnerCorners:
            SettingsEntry(
                pane: .tabs, title: "Round inner corners", section: "Split View",
                keywords: ["flat", "corners", "seam", "rounded panes"])
        case .paneHold:
            SettingsEntry(
                pane: .tabs, title: "Hold to move a pane", section: "Split View",
                keywords: ["rearrange", "drag pane", "pick up", "long press", "move split"])
        case .dimInactivePanes:
            SettingsEntry(
                pane: .tabs, title: "Dim inactive panes", section: "Split View",
                keywords: ["focus", "fade", "highlight active"])
        case .linkedSplits:
            SettingsEntry(
                pane: .tabs, title: "Open links in the next pane", section: "Split View",
                keywords: ["linked", "linked splits", "link panes"])
        case .dropGuides:
            SettingsEntry(
                pane: .tabs, title: "Drop guides", section: "Split View",
                keywords: ["drag targets", "drop zones", "split overlay"])
        case .routingRules:
            SettingsEntry(
                pane: .links, title: "Rules", section: "Rules",
                keywords: ["routing", "air traffic control", "open site in space", "redirect"])
        case .describeRule:
            SettingsEntry(
                pane: .links, title: "Describe a Rule", section: "Describe a Rule",
                keywords: ["ai rule", "natural language", "draft rule", "routing"])
        case .externalLinks:
            SettingsEntry(
                pane: .links, title: "A link that matches a rule", section: "Links from Other Apps",
                keywords: ["external links", "other apps", "open in scout"])
        case .webApps:
            SettingsEntry(
                pane: .addon(.webApps), title: "Apps", section: "Apps",
                keywords: ["web apps", "install as app", "site as app", "pwa", "dock", "standalone window"])
        case .peekCorner:
            SettingsEntry(
                pane: .links, title: "Controls corner", section: "Peek",
                keywords: ["link preview", "shift click", "peek buttons"])
        case .scoutFrame:
            SettingsEntry(
                pane: .links, title: "Frame", section: "Scout",
                keywords: ["little arc", "scout colour", "popup window", "mini browser"])
        case .bangs:
            SettingsEntry(
                pane: .search, title: "Bangs", section: "Shortcuts",
                keywords: ["!bang", "duckduckgo bangs", "custom bangs", "search shortcuts", "keywords"])
        case .instantAnswers:
            SettingsEntry(
                pane: .search, title: "Instant answers from the web", section: "Answers",
                keywords: ["currency", "wikipedia", "weather", "air quality", "flights", "places", "people", "command bar answers", "exchange rates"])
        case .scopeLayout:
            SettingsEntry(
                pane: .search, title: "Scopes", section: "Shortcuts",
                keywords: ["command bar scopes", "scope buttons", "hold command", "command options", "ring", "snug"])
        case .scopesAfterOpening:
            SettingsEntry(
                pane: .search, title: "Hold ⌘ after ⌘T", section: "Shortcuts",
                keywords: ["hold command", "command bar scopes", "scope buttons", "scope delay", "new tab"])
        case .scopesWhileOpen:
            SettingsEntry(
                pane: .search, title: "Hold ⌘ in the command bar", section: "Shortcuts",
                keywords: ["hold command", "command bar scopes", "scope buttons", "scope delay"])
        case .preloadTopHit:
            SettingsEntry(
                pane: .search, title: "Preload top hit", section: "Shortcuts",
                keywords: ["preload", "prefetch", "load faster", "command bar", "autofill", "top hit"])
        case .customSearchEngines:
            SettingsEntry(
                pane: .search, title: "Custom search engines", section: "Shortcuts",
                keywords: ["searxng", "self-hosted", "local search engine", "add search engine", "custom bangs", "%s", "keyword"])
        case .indexPageText:
            SettingsEntry(
                pane: .search, title: "Index pages I visit", section: "Page Contents",
                keywords: ["full text", "history search", "page index", "content search"])
        case .eraseIndex:
            SettingsEntry(
                pane: .search, title: "Erase Index", section: "Page Contents",
                keywords: ["delete index", "clear page text", "full text"])
        case .extensionsEnabled:
            SettingsEntry(
                pane: .extensions, title: "Enable extensions",
                keywords: ["add-ons", "plugins", "webextensions", "disable all"])
        case .boostsAddon:
            SettingsEntry(
                pane: .addons, title: "Boosts",
                keywords: ["add-ons", "addons", "install", "custom css", "user styles", "userscripts"])
        case .devToolsAddon:
            SettingsEntry(
                pane: .addons, title: "Developer Tools",
                keywords: ["add-ons", "addons", "install", "web inspector", "devtools", "console", "debug"])
        case .webAppsAddon:
            SettingsEntry(
                pane: .addons, title: "Web Apps",
                keywords: ["add-ons", "addons", "install", "install as app", "pwa", "dock", "site as app"])
        case .intelligenceAddon:
            SettingsEntry(
                pane: .addons, title: "Intelligence",
                keywords: ["add-ons", "addons", "install", "ai", "apple intelligence", "ask about this page", "llm"])
        case .captureAddon:
            SettingsEntry(
                pane: .addons, title: "Capture",
                keywords: ["add-ons", "addons", "install", "screenshot", "annotate", "redact", "blur", "snip"])
        case .easelsAddon:
            SettingsEntry(
                pane: .addons, title: "Easels",
                keywords: ["add-ons", "addons", "install", "board", "canvas", "whiteboard", "moodboard"])
        case .agentAddon:
            SettingsEntry(
                pane: .addons, title: "Agent",
                keywords: ["add-ons", "addons", "install", "ai agent", "claude code", "mcp", "coding agents"])
        case .boostsEnabled:
            SettingsEntry(
                pane: .addon(.boosts), title: "Enable Boosts", section: "Boosts",
                keywords: ["custom css", "user styles", "userscripts", "site styles"])
        case .boostIndicator:
            SettingsEntry(
                pane: .addon(.boosts), title: "Indicator", section: "Boosts",
                keywords: ["boost indicator", "address bar", "dot", "bolt", "tint", "boosted site"])
        case .boostDark:
            SettingsEntry(
                pane: .addon(.boosts), title: "Dark", section: "Boosts",
                keywords: ["dark mode", "recolour", "recolor", "invert", "filter"])
        case .boosts:
            SettingsEntry(
                pane: .addon(.boosts), title: "Add Boost", section: "Boosts",
                keywords: ["custom css", "user styles", "userscripts", "site styles", "javascript", "restyle"])
        case .installedExtensions:
            SettingsEntry(
                pane: .extensions, title: "Installed", section: "Installed",
                keywords: ["manage extensions", "remove extension", "pin to url bar", "extension permissions", "allow in incognito"])
        case .extensionStore:
            SettingsEntry(
                pane: .extensions, title: "Add from a Store", section: "Add from a Store",
                keywords: ["chrome web store", "firefox add-ons", "install extension", "store url"])
        case .suggestedExtensions:
            SettingsEntry(
                pane: .extensions, title: "Suggested", section: "Suggested",
                keywords: ["recommended extensions", "popular extensions", "bitwarden"])
        case .extensionFromDisk:
            SettingsEntry(
                pane: .extensions, title: "Add from Disk…",
                keywords: ["sideload", "unpacked", "crx", "xpi", "zip"])
        case .onDeviceModel:
            SettingsEntry(
                pane: .addon(.intelligence), title: "Apple on-device model", section: "Engines",
                keywords: ["ai", "apple intelligence", "llm", "foundation models"])
        case .addEngine:
            SettingsEntry(
                pane: .addon(.intelligence), title: "Add Engine…", section: "Engines",
                keywords: ["ai", "ollama", "lm studio", "openai", "openrouter", "api key", "local model", "llm"])
        case .tidyTabNames:
            SettingsEntry(
                pane: .addon(.intelligence), title: "Tidy tab names", section: "Features",
                keywords: ["ai", "rename tabs", "short titles", "clean titles"])
        case .askAboutPage:
            SettingsEntry(
                pane: .addon(.intelligence), title: "Ask about this page (⌘F)", section: "Features",
                keywords: ["ai", "chat with page", "summarise", "question"])
        case .iconIdeas:
            SettingsEntry(
                pane: .addon(.intelligence), title: "Icon ideas", section: "Features",
                keywords: ["ai", "space icon", "emoji", "symbol suggestions"])
        case .askSettings:
            SettingsEntry(
                pane: .addon(.intelligence), title: "Ask in Settings search", section: "Features",
                keywords: ["ai", "find a setting", "question"])
        case .askHistory:
            SettingsEntry(
                pane: .addon(.intelligence), title: "Ask your history", section: "Features",
                keywords: ["ai", "find a page", "history search", "last week", "remember"])
        case .rulesFromWords:
            SettingsEntry(
                pane: .addon(.intelligence), title: "Link rules from a sentence", section: "Features",
                keywords: ["ai", "routing", "air traffic control", "open links in a space"])
        case .sortTabs:
            SettingsEntry(
                pane: .addon(.intelligence), title: "Name tidied folders", section: "Features",
                keywords: ["ai", "tidy", "tidy tabs", "sort tabs", "sorted folders", "organise tabs", "organize tabs", "group tabs"])
        case .builtInAgent:
            SettingsEntry(
                pane: .addon(.agent), title: "Built-in agent", section: "Built-in Agent",
                keywords: ["ai agent", "ask agent", "claude code", "claude", "turn off", "disable"])
        case .agentFillsSaved:
            SettingsEntry(
                pane: .addon(.agent), title: "Let the agent fill saved passwords and cards", section: "Built-in Agent",
                keywords: ["ai agent", "autofill", "touch id", "credit card", "login", "one-time code"])
        case .agentsEnabled:
            SettingsEntry(
                pane: .addon(.agent), title: "Coding agents can use Artemis", section: "Coding Agents",
                keywords: ["allow coding agents", "mcp", "claude code", "codex", "ai agents", "automation"])
        case .agentConnect:
            SettingsEntry(
                pane: .addon(.agent), title: "Connect an Agent", section: "Connect an Agent",
                keywords: ["claude code", "claude desktop", "codex", "cursor", "mcp config", "one click", "install mcp"])
        case .agentSetup:
            SettingsEntry(
                pane: .addon(.agent), title: "Other agents", section: "Connect an Agent",
                keywords: ["mcp command", "claude code", "codex", "json config", "copy mcp configuration"])
        case .agentSpaces:
            SettingsEntry(
                pane: .addon(.agent), title: "Spaces", section: "What Agents May Do",
                keywords: ["agent access", "allowed spaces", "mcp spaces", "spaces agents can reach"])
        case .agentScripts:
            SettingsEntry(
                pane: .addon(.agent), title: "Run scripts in pages", section: "What Agents May Do",
                keywords: ["javascript", "execute script", "mcp", "agent powers", "scripts in pages"])
        case .agentsFillSaved:
            SettingsEntry(
                pane: .addon(.agent), title: "Fill saved passwords and cards", section: "What Agents May Do",
                keywords: ["mcp", "coding agents", "autofill", "touch id", "credit card", "login", "one-time code", "agent powers", "saved fill"])
        case .agentAdvanced:
            SettingsEntry(
                pane: .addon(.agent), title: "Powers", section: "What Agents May Do",
                keywords: ["mcp", "agent powers", "safest", "most capable", "slider", "agent permissions", "advanced tools", "advanced agent tools"])
        case .agentPowersProfile:
            SettingsEntry(
                pane: .addon(.agent), title: "Profile", section: "What Agents May Do",
                keywords: ["agent powers", "advanced tools profile"])
        case .agentPowerFrames:
            SettingsEntry(
                pane: .addon(.agent), title: "Other sites' frames and closed page parts", section: "What Agents May Do",
                keywords: ["iframes", "embedded frames", "shadow dom", "cross-site frames", "agent powers"])
        case .agentPowerLogs:
            SettingsEntry(
                pane: .addon(.agent), title: "Console and network lists", section: "What Agents May Do",
                keywords: ["console messages", "network requests", "console and network activity", "devtools", "agent powers"])
        case .agentPowerMarkup:
            SettingsEntry(
                pane: .addon(.agent), title: "Page HTML and search", section: "What Agents May Do",
                keywords: ["page source", "page's code", "css selector", "search pages", "agent powers"])
        case .agentPowerCaptures:
            SettingsEntry(
                pane: .addon(.agent), title: "PDFs and labelled screenshots", section: "What Agents May Do",
                keywords: ["pdf", "annotated screenshot", "agent powers"])
        case .agentPowerViewport:
            SettingsEntry(
                pane: .addon(.agent), title: "Page size", section: "What Agents May Do",
                keywords: ["viewport", "resize page", "agent powers"])
        case .agentPowerNative:
            SettingsEntry(
                pane: .addon(.agent), title: "Real clicks and keys", section: "What Agents May Do",
                keywords: ["native input", "trusted events", "mouse", "keyboard", "agent powers"])
        case .agentPowerDialogs:
            SettingsEntry(
                pane: .addon(.agent), title: "Answer page dialogs", section: "What Agents May Do",
                keywords: ["alerts", "confirm", "prompt", "agent powers"])
        case .agentPowerDownloads:
            SettingsEntry(
                pane: .addon(.agent), title: "Download and save files", section: "What Agents May Do",
                keywords: ["download url", "save screenshot", "agent powers"])
        case .agentPowerRepl:
            SettingsEntry(
                pane: .addon(.agent), title: "JavaScript outside pages", section: "What Agents May Do",
                keywords: ["repl", "javascript session", "running its own scripts", "scratch", "agent powers"])
        case .agentPowerFiles:
            SettingsEntry(
                pane: .addon(.agent), title: "Files in agent folders", section: "What Agents May Do",
                keywords: ["file access", "read files", "reading and writing files", "upload", "agent powers"])
        case .agentPowerCookies:
            SettingsEntry(
                pane: .addon(.agent), title: "Cookies of open sites", section: "What Agents May Do",
                keywords: ["get cookies", "set cookies", "agent powers"])
        case .agentPowerSignedFetch:
            SettingsEntry(
                pane: .addon(.agent), title: "Requests signed in as you", section: "What Agents May Do",
                keywords: ["fetch", "signed in", "credentials", "agent powers"])
        case .agentPowerAnySite:
            SettingsEntry(
                pane: .addon(.agent), title: "Cookies of any site", section: "What Agents May Do",
                keywords: ["all cookies", "other sites", "agent powers"])
        case .agentPowerHttpOnly:
            SettingsEntry(
                pane: .addon(.agent), title: "Sign-in cookies", section: "What Agents May Do",
                keywords: ["httponly", "session cookies", "agent powers"])
        case .agentFolders:
            SettingsEntry(
                pane: .addon(.agent), title: "More folders for files", section: "What Agents May Do",
                keywords: ["mcp", "agent folders", "repl files"])
        case .agentFiles:
            SettingsEntry(
                pane: .addon(.agent), title: "Folder for agent files", section: "What Agents May Do",
                keywords: ["mcp", "upload", "download", "file picker"])
        case .approvedAgents:
            SettingsEntry(
                pane: .addon(.agent), title: "Approved Agents", section: "Approved Agents",
                keywords: ["trusted agents", "forget agent", "mcp clients"])
        case .connectedAgents:
            SettingsEntry(
                pane: .addon(.agent), title: "Connected Agents", section: "Connected Agents",
                keywords: ["active sessions", "disconnect", "mcp sessions"])
        }
    }

    /// false while the row's feature is switched off or not built in
    @MainActor var isAvailable: Bool {
        switch self {
        case .updateChannel, .autoUpdate, .autoInstall, .checkForUpdates: Updates.shared.isEnabled
        case .whatsNew: WhatsNew.note != nil
        case .translationRules:
            !ProfilesNavigator.shared.profile.translationRules.languages.isEmpty
                || !ProfilesNavigator.shared.profile.translationRules.sites.isEmpty
        case .pageWatches: !ProfilesNavigator.shared.profile.pageWatches.watches.isEmpty
        case .deleteProfile: !ProfilesNavigator.shared.profile.isDefault
        case .neverSaved: !PasswordStore.shared.neverSave.isEmpty
        case .updateBlocklists: ContentBlocker.shared.isActive
        case .forgetAllSites: BrowserWindows.shared.browserScope?.currentProfile.sitePermissions.sorted.isEmpty == false
        case .previewSites: TabPreviewCard.isEnabled
        case .pageBlurDrag, .pageBlurSidebar, .pageBlurPanel: UserDefaults.standard.bool(forKey: PageBlur.enabledKey)
        case .splitGap: UserDefaults.standard.object(forKey: SplitGap.matchesEdgeKey) as? Bool == false
        case .easelsAddon: Addons.ID.offered.contains(.easels)
        case .boostsEnabled, .boostIndicator, .boostDark, .boosts: BoostInjection.isAvailable
        case .webApps: Addons.shared.installed.contains(.webApps)
        case .builtInAgent, .agentFillsSaved, .agentsEnabled, .agentConnect: Addons.shared.installed.contains(.agent)
        case .agentsFillSaved: Addons.shared.installed.contains(.agent) && AgentBridge.shared.isEnabled
        case .agentSetup, .agentSpaces, .agentScripts, .agentAdvanced, .agentFiles, .agentFolders, .approvedAgents, .connectedAgents,
            .agentPowerFrames, .agentPowerLogs, .agentPowerMarkup, .agentPowerCaptures, .agentPowerViewport, .agentPowerNative, .agentPowerDialogs, .agentPowerDownloads, .agentPowerRepl, .agentPowerFiles, .agentPowerCookies, .agentPowerSignedFetch, .agentPowerAnySite, .agentPowerHttpOnly:
            Addons.shared.installed.contains(.agent) && AgentBridge.shared.isEnabled
        case .agentPowersProfile: Addons.shared.installed.contains(.agent) && AgentBridge.shared.isEnabled && BrowserCore.shared.profiles.count > 1
        case .onDeviceModel, .addEngine: Addons.shared.installed.contains(.intelligence)
        case .capturesScreenshots, .capturesPreset, .capturesPresets, .capturesWarn, .capturesAskToDelete, .capturesRulerZoom, .capturesExport: Addons.shared.installed.contains(.capture)
        case .captureSecrets:
            Addons.shared.installed.isSuperset(of: [.intelligence, .capture]) && ((Addons.intelligence?.isReady ?? false) || !IntelligenceEngine.all.isEmpty)
        case .tidyTabNames, .askAboutPage, .iconIdeas, .askSettings, .askHistory, .rulesFromWords, .sortTabs:
            Addons.shared.installed.contains(.intelligence) && ((Addons.intelligence?.isReady ?? false) || !IntelligenceEngine.all.isEmpty)
        default: true
        }
    }
}

/// which setting the Settings window should scroll to and light up
@MainActor @Observable final class SettingsSpotlight {
    static let shared = SettingsSpotlight()
    nonisolated static let space = "settingsPage"

    /// asked for, not yet scrolled to
    var pending: SettingID?
    /// glowing now
    var lit: SettingID?
    /// rows that have appeared on a page, for the self-test
    var seen: Set<SettingID> = []
    /// the lit row's frame in the settings page's coordinate space
    var litFrame: CGRect?

    func reveal(_ id: SettingID) {
        pending = id
        SettingsView.open()
    }
}

extension View {
    func settingsAnchor(_ id: SettingID) -> some View { modifier(SettingsAnchor(id: id)) }

    /// for one row of a ForEach block: nil leaves the row unmarked
    @ViewBuilder func settingsAnchor(_ id: SettingID?) -> some View {
        if let id { settingsAnchor(id) } else { self }
    }
}

private struct SettingsAnchor: ViewModifier {
    let id: SettingID
    @State private var frame = CGRect.zero
    private var spotlight: SettingsSpotlight { .shared }

    func body(content: Content) -> some View {
        let lit = spotlight.lit == id
        content
            .background {
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Color.accentColor.opacity(lit ? 0.22 : 0))
                    .padding(.horizontal, -6)
                    .padding(.vertical, -3)
                    .animation(Motion.fade, value: lit)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SettingsSpotlight.space)) } action: {
                frame = $0
                if lit { spotlight.litFrame = $0 }
            }
            .onChange(of: lit) { if lit { spotlight.litFrame = frame } }
            .onAppear { spotlight.seen.insert(id) }
            .id(id)
    }
}
