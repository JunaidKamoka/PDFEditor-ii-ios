//
//  TextExtractView.swift
//  Extract a PDF's text into a live, readable, selectable view the user can
//  read/check, then Copy / Save (.txt) / Share. Per-page or whole-document.
//

import SwiftUI

final class TextStore: ObservableObject {
    @Published var full = ""
    @Published var pageTexts: [String] = []
    @Published var loading = true
    @Published var pageCount = 0

    private let q = DispatchQueue(label: "pdf.text", qos: .userInitiated)

    init(url: URL) {
        q.async { [weak self] in
            guard let doc = MuDocument(path: url.path) else {
                DispatchQueue.main.async { self?.loading = false }; return
            }
            let n = doc.pageCount
            var pages: [String] = []
            var all = ""
            for i in 0..<n {
                let t = (doc.text(ofPage: i) ?? "")
                pages.append(t)
                all += t
                if i < n - 1 { all += "\n\n──────────\n\n" }
            }
            DispatchQueue.main.async {
                self?.pageCount = n; self?.pageTexts = pages; self?.full = all; self?.loading = false
            }
        }
    }
}

struct TextExtractView: View {
    let input: URL
    @StateObject private var store: TextStore
    @Environment(\.dismiss) private var dismiss

    @State private var perPage = false
    @State private var page = 0
    @State private var shareURL: URL?
    @State private var toast: String?

    init(input: URL) {
        self.input = input
        _store = StateObject(wrappedValue: TextStore(url: input))
    }

    private var shownText: String {
        if perPage, store.pageTexts.indices.contains(page) { return store.pageTexts[page] }
        return store.full
    }
    private var wordCount: Int {
        store.full.split { $0 == " " || $0 == "\n" }.count
    }

    var body: some View {
        NavStack {
            VStack(spacing: 0) {
                if store.loading {
                    Spacer()
                    VStack(spacing: 12) { ProgressView().scaleEffect(1.3); Text("Extracting text…").foregroundStyle(.secondary) }
                    Spacer()
                } else if store.full.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        PhIcon(PH.note, size: 44).foregroundStyle(.secondary)
                        Text("No selectable text").font(.app(17, weight: .bold))
                        Text("This PDF may be scanned images. Use OCR to make it readable.")
                            .font(.app(13)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 40)
                    }
                    Spacer()
                } else {
                    header
                    Divider()
                    if perPage {
                        ScrollView {
                            Text(shownText.isEmpty ? "—" : shownText)
                                .font(.app(14)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                        }
                        pageBar
                    } else {
                        // Render ONE Text per page in a LazyVStack so an 80k-word
                        // document only lays out the visible pages (no freeze).
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 14) {
                                ForEach(Array(store.pageTexts.enumerated()), id: \.offset) { i, t in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("Page \(i + 1)")
                                            .font(.app(11, weight: .bold)).foregroundStyle(.secondary)
                                        Text(t.isEmpty ? "—" : t)
                                            .font(.app(14)).textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    Divider()
                                }
                            }
                            .padding(16)
                        }
                    }
                }
            }
            .navigationTitle("Extracted Text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button("Copy") {
                        UIPasteboard.general.string = shownText; flash("Copied")
                    }.disabled(store.full.isEmpty)
                    Button { saveTxt() } label: { PhIcon(PH.share, size: 20) }.disabled(store.full.isEmpty)
                }
            }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast).font(.app(13, weight: .semibold))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule()).padding(.bottom, 30)
                }
            }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(input.lastPathComponent).font(.app(13, weight: .semibold)).lineLimit(1)
                    Text("\(store.pageCount) page\(store.pageCount == 1 ? "" : "s") · \(wordCount) words")
                        .font(.app(11)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            Picker("", selection: $perPage) {
                Text("All pages").tag(false); Text("Per page").tag(true)
            }.pickerStyle(.segmented)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color(.secondarySystemBackground))
    }

    private var pageBar: some View {
        HStack {
            Button { if page > 0 { page -= 1 } } label: { PhIcon(PH.caretLeft, size: 20) }.disabled(page == 0)
            Spacer()
            Text("Page \(page + 1) of \(store.pageCount)").font(.app(13))
            Spacer()
            Button { if page < store.pageCount - 1 { page += 1 } } label: { PhIcon(PH.caretRight, size: 20) }
                .disabled(page >= store.pageCount - 1)
        }
        .padding(.horizontal, 20).padding(.vertical, 10).background(.bar)
    }

    private func saveTxt() {
        let base = input.deletingPathExtension().lastPathComponent
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("\(base).txt")
        try? store.full.data(using: .utf8)?.write(to: out)
        shareURL = out
    }

    private func flash(_ s: String) {
        toast = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if toast == s { toast = nil } }
    }
}
