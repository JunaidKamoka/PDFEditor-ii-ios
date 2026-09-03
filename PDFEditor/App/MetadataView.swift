//
//  MetadataView.swift
//  Edit document metadata (Title / Author / Subject / Keywords / Creator).
//

import SwiftUI

private let mdRed = Color(red: 0.85, green: 0.13, blue: 0.13)

struct MetadataView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var fields: [String: String] = [:]
    @State private var loading = true
    @State private var running = false
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?

    private let rows: [(String, String)] = [
        ("title", "Title"), ("author", "Author"), ("subject", "Subject"),
        ("keywords", "Keywords"), ("creator", "Creator")
    ]

    var body: some View {
        NavStack {
            Group {
                if loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if running { progress }
                else if let output { resultView(output) }
                else { form }
            }
            .navigationTitle("Metadata")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !loading && output == nil {
                        Button { save() } label: { HStack(spacing: 5) { PhIcon(PH.save, size: 15); Text("Save").font(.app(16, weight: .bold)) }.foregroundStyle(mdRed) }
                    }
                }
            }
            .reviewOnSuccess(output != nil)
            .onAppear { if loading { ToolService.metadata(input) { fields = $0; loading = false } } }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    private var form: some View {
        Form {
            Section {
                ForEach(rows, id: \.0) { key, label in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(label).font(.app(12, weight: .semibold)).foregroundStyle(.secondary)
                        if #available(iOS 16.0, *) {
                            TextField(label, text: binding(key), axis: key == "keywords" ? .vertical : .horizontal)
                                .font(.app(16)).lineLimit(key == "keywords" ? 1...3 : 1...1)
                        } else {
                            TextField(label, text: binding(key)).font(.app(16))   // single-line on iOS 15
                        }
                    }
                }
            }
            if !(fields["producer"] ?? "").isEmpty {
                Section("Producer (read-only)") { Text(fields["producer"] ?? "").font(.app(14)).foregroundStyle(.secondary) }
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
        }
    }

    private func binding(_ k: String) -> Binding<String> {
        Binding(get: { fields[k] ?? "" }, set: { fields[k] = $0 })
    }

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Saving…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack { Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                     PhIcon(PH.note, size: 32).foregroundStyle(.green) }
            Text("Metadata saved!").font(.app(22, weight: .bold))
            VStack(spacing: 12) {
                Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", mdRed) }
                Button { _ = library.importFile(from: url); dismiss() } label: { row(PH.folder, "Add to Library", .gray) }
                Button { shareURL = url } label: { row(PH.share, "Share / Save to Files", .blue) }
            }.padding(.horizontal)
            Spacer()
        }.padding(.top, 36)
    }

    private func row(_ glyph: String, _ title: String, _ tint: Color) -> some View {
        HStack(spacing: 12) { PhIcon(glyph, size: 20).foregroundStyle(.white)
                              Text(title).font(.app(16, weight: .semibold)).foregroundStyle(.white); Spacer() }
            .padding(.horizontal, 16).padding(.vertical, 14).background(tint, in: RoundedRectangle(cornerRadius: 14))
    }

    private func save() {
        running = true; errorText = nil
        ToolService.setMetadata(input, metadata: fields) { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
    }
}
