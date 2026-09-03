//
//  PermissionsView.swift
//  Permissions viewer — shows what a PDF allows (print/copy/modify/…) and whether
//  it's encrypted / password-protected.
//

import SwiftUI

struct PermissionsView: View {
    let input: URL
    @Environment(\.dismiss) private var dismiss

    @State private var perms: [String: Bool]?
    @State private var loading = true

    private let rows: [(String, String, String)] = [
        ("print",    "Printing",          PH.pdf),
        ("printHQ",  "High-quality print", PH.image),
        ("copy",     "Copy text & images", PH.note),
        ("modify",   "Modify contents",    PH.editText),
        ("annotate", "Add annotations",    PH.highlighter),
        ("forms",    "Fill form fields",   PH.sign),
        ("assemble", "Assemble pages",     PH.grid),
    ]

    var body: some View {
        NavStack {
            Group {
                if loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                else { list }
            }
            .navigationTitle("Permissions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .onAppear(perform: load)
        }
    }

    private var list: some View {
        Form {
            Section {
                statusRow("Encrypted", perms?["encrypted"] == true ? "Yes" : "No",
                          color: perms?["encrypted"] == true ? .orange : .green)
                statusRow("Password to open", perms?["needsPassword"] == true ? "Required" : "No",
                          color: perms?["needsPassword"] == true ? .red : .green)
            } header: { Text("Security") }

            Section {
                ForEach(rows, id: \.0) { key, title, glyph in
                    HStack(spacing: 12) {
                        PhIcon(glyph, size: 18).foregroundStyle(.secondary).frame(width: 24)
                        Text(title).font(.app(15))
                        Spacer()
                        let allowed = perms?[key] ?? true
                        Text(allowed ? "Allowed" : "Blocked")
                            .font(.app(13, weight: .semibold))
                            .foregroundStyle(allowed ? .green : .red)
                    }
                }
            } header: { Text("What this PDF allows") }
            footer: { Text("Restrictions are advisory and set by the document's owner password.")
                .font(.app(12)) }
        }
    }

    private func statusRow(_ title: String, _ value: String, color: Color) -> some View {
        HStack {
            Text(title).font(.app(15))
            Spacer()
            Text(value).font(.app(14, weight: .semibold)).foregroundStyle(color)
        }
    }

    private func load() {
        ToolService.permissions(input) { p in perms = p; loading = false }
    }
}
