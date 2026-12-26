// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import SwiftUI

nonisolated func bundledList<T: Decodable>(_ name: String) -> [T] {
    guard let url = Bundle.main.url(forResource: name, withExtension: "json"), let data = try? Data(contentsOf: url) else { return [] }
    return (try? JSONDecoder().decode([T].self, from: data)) ?? []
}

/// someone outside the team whose work landed; `match` and `commits` exist for tools/credits.py
nonisolated struct Contributor: Decodable, Identifiable, Sendable {
    struct Work: Decodable, Sendable {
        let what: String
        var link: URL?
    }

    let name: String
    let login: String
    let commits: Int
    let work: [Work]
    var id: String { login }
    var profile: URL? { URL(string: "https://github.com/\(login)") }
    var commitCount: String { commits == 1 ? "1 commit" : "\(commits) commits" }

    /// most commits first
    static let all: [Contributor] = (bundledList("contributors") as [Contributor])
        .sorted { ($0.commits, $1.name) > ($1.commits, $0.name) }
}

/// third-party work Artemis ships or downloads; tools/acknowledgements.py checks the file against the tree
nonisolated struct Acknowledgement: Decodable, Identifiable, Sendable {
    let name: String
    let licence: String
    let link: URL
    let use: String
    let downloaded: Bool
    var id: String { name }

    static let all: [Acknowledgement] = bundledList("acknowledgements")
}

/// contributors, each opening what they did, then the open source work Artemis uses
struct AcknowledgementsSheet: View {
    let open: (URL) -> Void
    @State private var showing: Contributor?
    @State private var leavingFor: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text("Acknowledgements").font(.title2.weight(.semibold)).padding(.top, 20)
            Form {
                if !Contributor.all.isEmpty {
                    Section("Contributors") {
                        ForEach(Contributor.all) { person in
                            Button { showing = person } label: {
                                HStack(spacing: 6) {
                                    Text(person.name)
                                    Spacer(minLength: 12)
                                    Text(person.commitCount).foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(person.name)
                            .accessibilityValue(person.commitCount)
                            .accessibilityHint("Shows what \(person.name) did")
                        }
                    }
                }
                section("Built Into Artemis", Acknowledgement.all.filter { !$0.downloaded })
                section("Downloaded by Artemis", Acknowledgement.all.filter(\.downloaded))
                section("Plane Photos", PlanePhoto.all.map {
                    Acknowledgement(name: $0.name, licence: $0.licence, link: $0.link, use: "Photo by \($0.author), cropped and resized.", downloaded: false)
                })
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.glass)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 520, height: 600)
        .onExitCommand { dismiss() }
        .sheet(item: $showing, onDismiss: { leavingFor.map(open) }) { person in
            ContributorDetail(person: person) { url in
                leavingFor = url
                showing = nil
            }
        }
    }

    private func section(_ title: String, _ items: [Acknowledgement]) -> some View {
        Section(title) {
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                        Text(item.use).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Text(item.licence).font(.callout).foregroundStyle(.secondary)
                    Button { open(item.link) } label: { Image(systemName: "arrow.up.right") }
                        .buttonStyle(.borderless)
                        .tooltip("Open \(item.name)")
                        .accessibilityLabel("Open \(item.name)")
                }
            }
        }
    }
}

private struct ContributorDetail: View {
    let person: Contributor
    let open: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name).font(.title2.weight(.semibold))
                if let profile = person.profile {
                    Button("@\(person.login)") { open(profile) }
                        .buttonStyle(.link)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(person.work.enumerated()), id: \.offset) { _, work in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(work.what).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if let link = work.link {
                            Button { open(link) } label: { Image(systemName: "arrow.up.right") }
                                .buttonStyle(.borderless)
                                .tooltip("Open on GitHub")
                                .accessibilityLabel("Open on GitHub")
                        }
                    }
                }
            }
            .font(.body)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.glass)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onExitCommand { dismiss() }
    }
}
