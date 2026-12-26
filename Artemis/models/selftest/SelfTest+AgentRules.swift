// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

#if ARTEMIS_LAB
import AppIntents
import AppKit
import ArtemisKit
import AVFoundation
import CommonCrypto
import Compression
import CoreLocation
import CryptoKit
import JavaScriptCore
import Network
import os
import Sparkle
import SQLite3
import SwiftUI
import Translation
import UniformTypeIdentifiers
import UserNotifications
import WebKit

extension SelfTest {
    /// the gate's rules asked directly, with no page or process
    static func testAgentRules(manager: TabManager) async {
        let previous = manager.selectedTabID
        let program = AgentTask.program, check = OwnerUnlock.check
        AgentTask.program = nil
        OwnerUnlock.check = { _ in true }
        let tab = manager.newTab(url: URL(string: "https://start.selftest.invalid/")!, select: true)
        defer {
            AgentTask.program = program
            OwnerUnlock.check = check
            manager.close(tab)
            manager.selectedTabID = previous
            UserDefaults.standard.removeObject(forKey: AgentTask.Mode.storageKey)
        }
        func site(_ name: String) -> URL { URL(string: "https://\(name).selftest.invalid/page")! }
        func made() async -> (task: AgentTask, asked: () -> [String])? {
            guard let task = AgentTask(in: manager) else { return nil }
            var asked: [String] = []
            task.answers = {
                asked.append($0.title)
                return .always
            }
            await task.choose(.auto)
            return (task, { asked })
        }
        guard let (task, asked) = await made() else {
            return record("agent rules: a task starts in a main window", false)
        }

        func standing(_ tool: String, _ what: String, key: String? = nil, at url: URL? = nil) -> String {
            switch AgentTask.standing(of: tool, what, key: key, at: url ?? site("shop")) {
            case .usual: "usual"
            case .asked: "asked"
            case .refused: "refused"
            }
        }
        let standings = [
            standing("click", "Click button \"Delete email\""), standing("click", "Click button \"Move to Trash\""),
            standing("click", "Click button \"Allow\"", at: URL(string: "https://accounts.selftest.invalid/oauth/authorize")!),
            standing("click", "Click button \"Share with people\""), standing("fill", "Fill textbox \"Verification code\""),
            standing("click", "Click button \"Place order\""), standing("click", "Click link \"Create account\""),
            standing("fill", "Fill textbox \"Card number\""), standing("fill", "Fill textbox \"Passport number\""),
            standing("click", "Click button \"Save\""), standing("click", "Click link \"Next\""),
            standing("hover", "Hover over button \"Delete\""), standing("fill", "Fill textbox \"Search\""),
            standing("press_key", "Press Shift+Enter in button \"Place order\"", key: "Enter"),
            standing("press_key", "Press Tab in button \"Place order\"", key: "Tab"),
        ]
        record(
            "agent rules: deleting, granting access, sharing and sensitive fields are always asked; buying, new accounts and card or ID details always refused; the rest is the mode's",
            standings == ["asked", "asked", "asked", "asked", "asked", "refused", "refused", "refused", "refused", "usual", "usual", "usual", "usual", "refused", "usual"],
            "\(standings)")

        // each decision whole, its reason included: the fixtures above, and one per pattern and near miss
        let card = AgentTask.Standing.refused("it would enter card or identity details.")
        let buy = AgentTask.Standing.refused("it would buy, pay or create an account.")
        let deletes = AgentTask.Standing.asked("Artemis always asks before the agent deletes anything.")
        let access = AgentTask.Standing.asked("Artemis always asks before the agent gives anything access to an account.")
        let shares = AgentTask.Standing.asked("Artemis always asks before the agent changes who can see or do what.")
        let sensitive = AgentTask.Standing.asked("Artemis always asks before the agent enters sensitive information.")
        let oauth = URL(string: "https://accounts.selftest.invalid/oauth/authorize")!
        let cases: [(tool: String, what: String, key: String?, leads: String, at: URL?, want: AgentTask.Standing)] = [
            ("click", "Click button \"Delete email\"", nil, "", nil, deletes), ("click", "Click button \"Move to Trash\"", nil, "", nil, deletes),
            ("click", "Click button \"Allow\"", nil, "", oauth, access), ("click", "Click button \"Share with people\"", nil, "", nil, shares),
            ("fill", "Fill textbox \"Verification code\"", nil, "", nil, sensitive), ("click", "Click button \"Place order\"", nil, "", nil, buy),
            ("click", "Click link \"Create account\"", nil, "", nil, buy), ("fill", "Fill textbox \"Card number\"", nil, "", nil, card),
            ("fill", "Fill textbox \"Passport number\"", nil, "", nil, card), ("click", "Click button \"Save\"", nil, "", nil, .usual),
            ("click", "Click link \"Next\"", nil, "", nil, .usual), ("hover", "Hover over button \"Delete\"", nil, "", nil, .usual),
            ("fill", "Fill textbox \"Search\"", nil, "", nil, .usual),
            ("press_key", "Press Shift+Enter in button \"Place order\"", "Enter", "", nil, buy),
            ("press_key", "Press Tab in button \"Place order\"", "Tab", "", nil, .usual),
            ("fill", "Fill textbox \"CVV\"", nil, "", nil, card), ("type_text", "Type into textbox \"Expiry date\"", nil, "", nil, card),
            ("type_text", "Type into textbox \"Card number\"", nil, "", nil, card), ("click", "Click button \"Subscribe\"", nil, "", nil, buy),
            ("click", "Click button \"Start your free trial\"", nil, "", nil, buy), ("click", "Click link \"Sign up\"", nil, "", nil, buy),
            ("press_key", "Press Space in button \"Buy now\"", " ", "", nil, buy), ("click", "Click link \"Payment history\"", nil, "", nil, .usual),
            ("click", "Click button \"Empty bin\"", nil, "", nil, deletes), ("click", "Click link \"Clear history\"", nil, "", nil, deletes),
            ("click", "Click button \"REMOVE\"", nil, "", nil, deletes), ("click", "Click button \"Sign in with Google\"", nil, "", nil, access),
            ("click", "Click button \"Continue with GitHub\"", nil, "", nil, access), ("click", "Click button \"Grant\"", nil, "", nil, access),
            ("click", "Click link \"Next\"", nil, "https://id.selftest.invalid/consent", nil, access),
            ("hover", "Hover over link \"Sign in with Google\"", nil, "", nil, .usual), ("click", "Click button \"Invite\"", nil, "", nil, shares),
            ("click", "Click button \"Make public\"", nil, "", nil, shares), ("click", "Click button \"Add members\"", nil, "", nil, shares),
            ("fill", "Fill textbox \"Password\"", nil, "", nil, sensitive), ("fill", "Fill textbox \"IBAN\"", nil, "", nil, sensitive),
            ("fill", "Fill textbox \"Date of birth\"", nil, "", nil, sensitive), ("fill", "Fill textbox \"Pinecone\"", nil, "", nil, .usual),
            ("press_key", "Press Enter in textbox \"Password\"", "Enter", "", nil, .usual),
        ]
        let decided = cases.map { AgentTask.standing(of: $0.tool, $0.what, key: $0.key, leads: $0.leads, at: $0.at ?? site("shop")) }
        let wrong = zip(cases, decided).filter { $0.want != $1 }.map { "\($0.what) \($0.leads): \($1)" }
        record("agent rules: each act's standing, its reason included, is decided as it always was", wrong.isEmpty, "\(wrong)")

        try? await task.may("Click A", [], at: site("shop"), use: nil, task.turn)
        try? await task.may("Click B", [], at: site("shop"), use: nil, task.turn)
        record(
            "agent rules: Auto asks before each act until Claude Code confirms its classifier, allowed or not",
            task.classifies == nil && asked() == ["Click A", "Click B"], "\(asked())")

        guard let manual = AgentTask(in: manager) else { return }
        await manual.choose(.manual)
        var manualAsked: [String] = []
        manual.answers = {
            manualAsked.append("\($0.title) \($0.always)")
            return .always
        }
        try? await manual.may("Click A", [], at: site("shop"), use: nil, manual.turn)
        try? await manual.may("Click B", [], at: URL(string: "https://shop.selftest.invalid/other")!, use: nil, manual.turn)
        try? await manual.may("Click C", [], at: site("bank"), use: nil, manual.turn)
        try? await manual.may("Click D", [], at: site("shop"), .asked("Why."), use: nil, manual.turn)
        let refusal = (try? await manual.may("Click E", [], at: site("shop"), .refused("it would buy."), use: nil, manual.turn)) == nil
        record(
            "agent rules: in Manual, Always allow covers that site alone; the always-ask list asks there still, with no Always choice, and the refused list never asks",
            manual.mode == .manual && manualAsked == ["Click A true", "Click C true", "Click D false"] && refusal
                && manual.entries.contains { $0.kind == .refused && $0.text == "Click E" },
            "\(manualAsked)")

        let earlier = task.turn
        task.send("go on")
        task.stop()
        let stopped = (try? task.running(task.turn)) == nil
        task.send("and on")
        record(
            "agent rules: a call from before Stop, or from an earlier prompt, does not run; one under the prompt in hand does",
            stopped && (try? task.running(earlier)) == nil && (try? task.running(task.turn)) != nil, "\(stopped) \(earlier) \(task.turn)")

        let release = if let program { await cliRelease(program) } else { "none" }
        record(
            "agent rules: the Claude Code installed is the release Artemis's auto mode and permission asks were checked against",
            release.hasPrefix(AgentTask.checkedRelease + " "), "\(release) vs \(AgentTask.checkedRelease)")

        guard let waiting = AgentTask(in: manager) else { return }
        await waiting.choose(.bypass)
        record(
            "agent bypass: until the model is known it runs under Auto's rules",
            waiting.mode == .bypass && !waiting.isFree && waiting.gate == .auto && AgentTask.Mode.stored != .bypass,
            "\(waiting.mode) \(waiting.gate)")
        record(
            "agent bypass: models are cleared by name, whatever suffix they carry",
            AgentModel.bypassRefusal("claude-opus-5-5-20260922") == nil && AgentModel.bypassRefusal("claude-fable-5-2[1m]") == nil
                && AgentModel.bypassRefusal("claude-opus-4-8")?.contains("known to obey") == true
                && AgentModel.bypassRefusal("gpt-5.6")?.contains("no published record") == true
                && AgentModel.bypassRefusal("claude-opus-5-5-evil") != nil)

        let space = manager.currentSpace
        let lockedBefore = space.requiresUnlock
        space.requiresUnlock = true
        let locked = SpaceLock.shared.isLocked(space)
        let refused = AgentTask(in: manager) == nil
        space.requiresUnlock = lockedBefore
        record("agent task: none starts in a locked space", locked && refused, "\(locked) \(refused)")
    }
}
#endif
