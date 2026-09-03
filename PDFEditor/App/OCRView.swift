//
//  OCRView.swift
//  OCR tool — turn a scanned (image-only) PDF into a fully searchable one.
//  Realtime: render each page, OCR a single page on demand so the user can READ
//  and CHECK the recognised text before committing the whole document, full
//  options (language, quality), and a live progress bar with cancel.
//

import SwiftUI

private let acrobatRedO = Color(red: 0.85, green: 0.13, blue: 0.13)

struct OCRView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    // Options
    @State private var lang = "eng"
    @State private var resIdx = 1                 // 0 Fast / 1 Balanced / 2 Best
    private let resolutions: [(String, String, Int)] = [
        ("Fast", "150 dpi", 150), ("Balanced", "200 dpi", 200), ("Best", "300 dpi", 300)
    ]

    // Preview
    @State private var pageCount = 0
    @State private var previewPage = 0
    @State private var previewImage: UIImage?
    @State private var previewText: String?
    @State private var previewing = false

    // Run
    @State private var running = false
    @State private var progress: Double = 0
    @State private var canceller = ToolService.OCRCanceller()
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?
    @State private var showText = false

    @State private var available = true
    private var dataReady: Bool { ToolService.tessdataDir != nil }
    private var languages: [String] { ToolService.ocrLanguages }

    var body: some View {
        NavStack {
            Group {
                if !available || !dataReady { unavailable }
                else if running { progressView }
                else if let output { resultView(output) }
                else { editor }
            }
            .navigationTitle("OCR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .onAppear {
                available = ToolService.ocrAvailable()
                if pageCount == 0 { pageCount = ToolService.pageCount(input) }
                if previewImage == nil { loadPreview() }
            }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
            .sheet(isPresented: $showText) {
                if let output { TextExtractView(input: output) }
            }
        }
    }

    // MARK: editor

    private var editor: some View {
        VStack(spacing: 0) {
            previewArea.frame(maxHeight: .infinity)
            Divider()
            controls
        }
    }

    private var previewArea: some View {
        GeometryReader { geo in
            ZStack {
                Color(.systemGroupedBackground)
                VStack(spacing: 10) {
                    if let img = previewImage {
                        let scale = min(geo.size.width * 0.8 / max(img.size.width, 1),
                                        geo.size.height * 0.5 / max(img.size.height, 1))
                        Image(uiImage: img).resizable()
                            .frame(width: img.size.width * scale, height: img.size.height * scale)
                            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(.systemGray4), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                    } else { ProgressView() }

                    pager
                    recognisedPanel
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var pager: some View {
        HStack(spacing: 18) {
            Button { step(-1) } label: { PhIcon(PH.caretLeft, size: 16) }.disabled(previewPage == 0)
            Text("Page \(previewPage + 1) of \(max(pageCount, 1))").font(.app(13, weight: .semibold)).monospacedDigit()
            Button { step(1) } label: { PhIcon(PH.caretRight, size: 16) }.disabled(previewPage >= pageCount - 1)
        }.foregroundStyle(.primary)
    }

    @ViewBuilder private var recognisedPanel: some View {
        if previewing {
            HStack(spacing: 8) { ProgressView(); Text("Reading this page…").font(.app(13)).foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity).padding(.vertical, 10)
        } else if let t = previewText {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Recognised text").font(.app(12, weight: .bold)).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(t.split(whereSeparator: { $0.isWhitespace }).count) words")
                        .font(.app(11)).foregroundStyle(.secondary)
                }
                ScrollView {
                    Text(t.isEmpty ? "No text found on this page." : t)
                        .font(.app(13)).foregroundStyle(t.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 150)
                .padding(10)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(.horizontal, 20)
        } else {
            Button { previewOCR() } label: {
                HStack(spacing: 8) { PhIcon(PH.search, size: 15); Text("Preview text on this page").font(.app(14, weight: .semibold)) }
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(acrobatRedO.opacity(0.1), in: Capsule())
                    .foregroundStyle(acrobatRedO)
            }
        }
    }

    private var controls: some View {
        Form {
            Section("Recognition") {
                if languages.count > 1 {
                    Picker("Language", selection: $lang) {
                        ForEach(languages, id: \.self) { Text($0.uppercased()).tag($0) }
                    }
                } else {
                    HStack { Text("Language"); Spacer(); Text(lang.uppercased()).foregroundStyle(.secondary) }
                }
                Picker("Quality", selection: $resIdx) {
                    ForEach(0..<resolutions.count, id: \.self) { Text(resolutions[$0].0).tag($0) }
                }.pickerStyle(.segmented)
                Text("Higher quality is more accurate but slower. Every page is rasterised with a hidden, selectable text layer behind it.")
                    .font(.app(12)).foregroundStyle(.secondary)
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            Section {
                Button { run() } label: {
                    HStack(spacing: 8) {
                        PhIcon(PH.search, size: 17)
                        Text("Make Searchable — \(pageCount) page\(pageCount == 1 ? "" : "s")")
                    }
                    .frame(maxWidth: .infinity).font(.app(16, weight: .semibold))
                }
                .listRowBackground(acrobatRedO).foregroundStyle(.white)
            }
        }
        .frame(height: 290)
        .onChange(of: resIdx) { _ in previewText = nil }   // quality changed → invite a fresh preview
    }

    // MARK: progress / result

    private var progressView: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle().stroke(Color(.systemGray5), lineWidth: 8).frame(width: 92, height: 92)
                Circle().trim(from: 0, to: max(progress, 0.02))
                    .stroke(acrobatRedO, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90)).frame(width: 92, height: 92)
                    .animation(.easeOut(duration: 0.25), value: progress)
                Text("\(Int(progress * 100))%").font(.app(18, weight: .bold)).monospacedDigit()
            }
            Text("Recognising text…").font(.app(16, weight: .semibold))
            Text("Page \(min(Int(progress * Double(pageCount)) + 1, pageCount)) of \(pageCount)")
                .font(.app(13)).foregroundStyle(.secondary)
            Button(role: .destructive) { canceller.cancelled = true } label: {
                Text("Cancel").font(.app(15, weight: .semibold))
            }.padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func resultView(_ url: URL) -> some View {
        ResultView(
            url: url,
            title: "Now searchable!",
            subtitle: "A selectable text layer was added to every page.",
            onOpenInEditor: { if let f = library.importFile(from: url) { onOpen(f) } },
            onAddToLibrary: { _ = library.importFile(from: url); dismiss() },
            extraActions: [ResultAction(glyph: PH.note, title: "Read & Copy Text", tint: .teal) { showText = true }]
        )
    }

    private func row(_ glyph: String, _ title: String, _ tint: Color) -> some View {
        HStack(spacing: 12) { PhIcon(glyph, size: 20).foregroundStyle(.white)
                              Text(title).font(.app(16, weight: .semibold)).foregroundStyle(.white); Spacer() }
            .padding(.horizontal, 16).padding(.vertical, 14).background(tint, in: RoundedRectangle(cornerRadius: 14))
    }

    private var unavailable: some View {
        VStack(spacing: 14) {
            PhIcon(PH.search, size: 44).foregroundStyle(.secondary)
            Text(available ? "OCR language data missing" : "OCR isn't available in this build")
                .font(.app(16, weight: .semibold)).multilineTextAlignment(.center)
            Text(available
                 ? "The recognition data (eng.traineddata) isn't in this app bundle. Do a clean build (Product ▸ Clean Build Folder) and reinstall."
                 : "This build was compiled without OCR (Tesseract) support.")
                .font(.app(13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: actions

    private func step(_ d: Int) {
        let p = previewPage + d
        guard p >= 0, p < pageCount else { return }
        previewPage = p; previewText = nil; previewing = false; loadPreview()
    }

    private func loadPreview() {
        let page = previewPage
        ToolService.queue.async {
            guard let doc = MuDocument(path: input.path), doc.pageCount > 0 else { return }
            let i = min(max(page, 0), doc.pageCount - 1)
            let size = doc.size(ofPage: i)
            let scale = size.width > 0 ? 520 / size.width : 1
            let img = doc.renderPage(i, scale: scale)
            DispatchQueue.main.async { if page == previewPage { previewImage = img } }
        }
    }

    private func previewOCR() {
        previewing = true; previewText = nil
        let p = previewPage
        ToolService.ocrPageText(input, page: p, language: lang,
                                resolution: resolutions[resIdx].2) { txt in
            guard p == previewPage else { return }   // ignore results for a page we navigated away from
            previewing = false
            previewText = (txt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func run() {
        running = true; progress = 0; errorText = nil
        canceller = ToolService.OCRCanceller()
        ToolService.ocr(input, language: lang, resolution: resolutions[resIdx].2,
                        canceller: canceller,
                        onProgress: { p in progress = p }) { res in
            running = false
            switch res {
            case .success(let u): output = u
            case .failure(let e):
                if canceller.cancelled { errorText = nil }   // silent on user cancel
                else { errorText = e.localizedDescription }
            }
        }
    }
}
