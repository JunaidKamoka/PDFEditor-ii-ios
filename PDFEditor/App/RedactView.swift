//
//  RedactView.swift
//  Redact — permanently remove every occurrence of a word/phrase (text + the
//  pixels behind it), drawing black boxes. Unlike a highlight, the content is
//  deleted from the file, not just hidden.
//

import SwiftUI

private let rdRed = Color(red: 0.85, green: 0.13, blue: 0.13)

struct RedactView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var term = ""
    @State private var running = false
    @State private var output: URL?
    @State private var count = 0
    @State private var errorText: String?
    @State private var shareURL: URL?
    @FocusState private var focused: Bool

    var body: some View {
        NavStack {
            Group {
                if running { progress }
                else if let output { resultView(output) }
                else { form }
            }
            .navigationTitle("Redact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    private var form: some View {
        Form {
            Section("Text to remove") {
                TextField("Word or phrase (e.g. a name, SSN)", text: $term)
                    .font(.app(16)).focused($focused).autocorrectionDisabled()
            }
            Section {
                Label {
                    Text("Redaction is permanent. The matching text and anything underneath it are deleted from the file and cannot be recovered.")
                        .font(.app(13))
                } icon: { PhIcon(PH.eraser, size: 18).foregroundStyle(rdRed) }
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            Section {
                Button { redact() } label: {
                    HStack(spacing: 8) { PhIcon(PH.eraser, size: 17); Text("Find & Redact") }
                        .frame(maxWidth: .infinity).font(.app(16, weight: .semibold))
                }
                .disabled(term.trimmingCharacters(in: .whitespaces).isEmpty)
                .listRowBackground(term.trimmingCharacters(in: .whitespaces).isEmpty ? Color.gray : rdRed)
                .foregroundStyle(.white)
            }
        }
        .onAppear { focused = true }
    }

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Redacting…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack { Circle().fill((count > 0 ? Color.green : Color.orange).opacity(0.15)).frame(width: 84, height: 84)
                     PhIcon(PH.eraser, size: 32).foregroundStyle(count > 0 ? .green : .orange) }
            Text(count > 0 ? "Redacted \(count) match\(count == 1 ? "" : "es")" : "No matches found")
                .font(.app(22, weight: .bold)).multilineTextAlignment(.center)
            if count == 0 {
                Text("“\(term)” wasn't found in the document text.").font(.app(13)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal, 40)
                Button("Try another term") { output = nil; term = ""; count = 0 }.padding(.top, 4)
            } else {
                VStack(spacing: 12) {
                    Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", rdRed) }
                    Button { _ = library.importFile(from: url); dismiss() } label: { row(PH.folder, "Add to Library", .gray) }
                    Button { shareURL = url } label: { row(PH.share, "Share / Save to Files", .blue) }
                }.padding(.horizontal)
            }
            Spacer()
        }.padding(.top, 36)
    }

    private func row(_ glyph: String, _ title: String, _ tint: Color) -> some View {
        HStack(spacing: 12) { PhIcon(glyph, size: 20).foregroundStyle(.white)
                              Text(title).font(.app(16, weight: .semibold)).foregroundStyle(.white); Spacer() }
            .padding(.horizontal, 16).padding(.vertical, 14).background(tint, in: RoundedRectangle(cornerRadius: 14))
    }

    private func redact() {
        focused = false; running = true; errorText = nil
        ToolService.redactText(input, text: term.trimmingCharacters(in: .whitespaces)) { res in
            running = false
            switch res {
            case .success(let r): count = r.count; output = r.url
            case .failure(let e): errorText = e.localizedDescription
            }
        }
    }
}
