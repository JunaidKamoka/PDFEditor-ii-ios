//
//  BookmarksView.swift
//  Table of Contents — reads the PDF's bookmark/outline tree and shows it with
//  indentation + page numbers.
//

import SwiftUI

private let bmRed = Color(red: 0.85, green: 0.13, blue: 0.13)

struct BookmarksView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var marks: [MuBookmark] = []
    @State private var loading = true

    var body: some View {
        NavStack {
            Group {
                if loading { ProgressView("Reading outline…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if marks.isEmpty { empty }
                else { list }
            }
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { if let f = library.importFile(from: input) { onOpen(f) } } label: {
                        HStack(spacing: 5) { PhIcon(PH.editText, size: 15); Text("Open").font(.app(16, weight: .semibold)) }.foregroundStyle(bmRed)
                    }
                }
            }
            .onAppear { if loading { ToolService.outline(input) { marks = $0; loading = false } } }
        }
    }

    private var list: some View {
        List {
            Section {
                ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
                    HStack(spacing: 8) {
                        Text(m.title.isEmpty ? "—" : m.title)
                            .font(.app(m.level == 0 ? 16 : 15, weight: m.level == 0 ? .semibold : .regular))
                            .padding(.leading, CGFloat(m.level) * 18)
                            .lineLimit(2)
                        Spacer()
                        if m.page >= 0 {
                            Text("\(m.page + 1)").font(.app(13)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            } footer: {
                Text("\(marks.count) bookmark\(marks.count == 1 ? "" : "s"). Open the document to read from these sections.")
                    .font(.app(12))
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            PhIcon(PH.note, size: 44).foregroundStyle(.secondary)
            Text("No bookmarks").font(.app(17, weight: .semibold))
            Text("This PDF has no table of contents / outline.")
                .font(.app(13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { if let f = library.importFile(from: input) { onOpen(f) } } label: {
                Text("Open in Editor").font(.app(15, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 20).padding(.vertical, 10).background(bmRed, in: Capsule())
            }.padding(.top, 6)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }
}
