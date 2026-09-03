//
//  TextToPDFView.swift
//  Text → PDF — type or paste text (with an optional title) and turn it into a
//  clean, paginated PDF via MuPDF's Story (HTML/CSS layout) engine.
//

import SwiftUI

private let txtRed = Color(red: 0.85, green: 0.13, blue: 0.13)

struct TextToPDFView: View {
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var text = ""
    @State private var running = false
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?
    @FocusState private var editing: Bool

    var body: some View {
        NavStack {
            Group {
                if running { progress }
                else if let output { resultView(output) }
                else { editor }
            }
            .navigationTitle("Text to PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { create() } label: { HStack(spacing: 5) { PhIcon(PH.filePlus, size: 15); Text("Create").font(.app(16, weight: .bold)) }.foregroundStyle(txtRed) }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { editing = false } }
            }
        }
        .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            TextField("Title (optional)", text: $title)
                .font(.app(18, weight: .bold)).padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            TextEditor(text: $text)
                .font(.app(16)).focused($editing).padding(.horizontal, 12)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Type or paste your text here…")
                            .font(.app(16)).foregroundStyle(.tertiary).padding(.horizontal, 17).padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
            if let errorText { Text(errorText).font(.app(12)).foregroundStyle(.red).padding(8) }
        }
    }

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Creating PDF…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        ResultView(
            url: url,
            title: "PDF created!",
            onOpenInEditor: { if let f = library.importFile(from: url) { onOpen(f) } },
            onAddToLibrary: { _ = library.importFile(from: url); dismiss() }
        )
    }

    private func row(_ glyph: String, _ title: String, _ tint: Color) -> some View {
        HStack(spacing: 12) { PhIcon(glyph, size: 20).foregroundStyle(.white)
                              Text(title).font(.app(16, weight: .semibold)).foregroundStyle(.white); Spacer() }
            .padding(.horizontal, 16).padding(.vertical, 14).background(tint, in: RoundedRectangle(cornerRadius: 14))
    }

    private func create() {
        editing = false; running = true; errorText = nil
        ToolService.textToPDF(text, title: title) { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
    }
}
