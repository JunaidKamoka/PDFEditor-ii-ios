//
//  BatchView.swift
//  Batch mode — pick several PDFs, choose one tool + options, run it across all
//  of them with progress, then add the results to the library or share them.
//

import SwiftUI
import UniformTypeIdentifiers

private let btRed = Color(red: 0.85, green: 0.13, blue: 0.13)

enum BatchKind: String, CaseIterable, Identifiable {
    case compress = "Compress"
    case grayscale = "Grayscale"
    case repairClean = "Repair & Clean"
    case web = "Optimize for Web"
    case flatten = "Flatten"
    case deskew = "Deskew"
    case rotate = "Rotate Pages"
    case watermark = "Watermark"
    case pageNumbers = "Page Numbers"
    case ocr = "OCR (searchable)"
    case stripJS = "Remove Scripts"
    case removeLinks = "Remove Links"
    var id: String { rawValue }
    var glyph: String {
        switch self {
        case .compress: return PH.save; case .grayscale: return PH.palette
        case .repairClean: return PH.eraser; case .web: return PH.zoomIn
        case .flatten: return PH.box; case .deskew: return PH.scan
        case .rotate: return PH.redo; case .watermark: return PH.highlighter
        case .pageNumbers: return PH.filePlus; case .ocr: return PH.textT
        case .stripJS: return PH.eraser; case .removeLinks: return PH.share
        }
    }
}

struct BatchView: View {
    let onOpen: (PDFFile) -> Void
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var files: [URL] = []
    @State private var picking = false
    @State private var kind: BatchKind = .compress

    // options
    @State private var compressLevel = 1
    @State private var rotateDeg = 90
    @State private var wmText = "CONFIDENTIAL"

    @State private var running = false
    @State private var done = 0
    @State private var results: [(name: String, url: URL)] = []
    @State private var failures: [String] = []
    @State private var finished = false
    @State private var shareItems: BatchShare?

    struct BatchShare: Identifiable { let id = UUID(); let urls: [URL] }

    var body: some View {
        NavStack {
            Group {
                if files.isEmpty { picker }
                else if running { progress }
                else if finished { resultsView }
                else { config }
            }
            .reviewOnSuccess(finished && !results.isEmpty)
            .navigationTitle("Batch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { res in
                if case .success(let urls) = res { files = urls.compactMap(copyIn) }
            }
            .sheet(item: $shareItems) { ShareSheet(items: $0.urls.map { $0 as Any }) }
            // No auto-opening picker: files are chosen explicitly via "Choose Files"
            // (QA: the picker popping up by itself bypassed the button).
        }
    }

    private var picker: some View {
        VStack(spacing: 16) {
            PhIcon(PH.grid, size: 46).foregroundStyle(.secondary)
            Text("Select PDFs to process").font(.app(17, weight: .semibold))
            Button { picking = true } label: {
                HStack(spacing: 7) { PhIcon(PH.folder, size: 16); Text("Choose Files") }
                    .font(.app(15, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 22).padding(.vertical, 11).background(btRed, in: Capsule())
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }

    private var config: some View {
        Form {
            Section { Text("\(files.count) file\(files.count == 1 ? "" : "s") selected").font(.app(14)).foregroundStyle(.secondary) }
            Section("Apply to all") {
                Picker("Tool", selection: $kind) { ForEach(BatchKind.allCases) { Text($0.rawValue).tag($0) } }
            }
            switch kind {
            case .compress:
                Section("Compression") {
                    Picker("Level", selection: $compressLevel) { Text("Strong").tag(0); Text("Recommended").tag(1); Text("Light").tag(2) }.pickerStyle(.segmented)
                }
            case .rotate:
                Section("Rotation") {
                    Picker("Degrees", selection: $rotateDeg) { Text("90°").tag(90); Text("180°").tag(180); Text("270°").tag(270) }.pickerStyle(.segmented)
                }
            case .watermark:
                Section("Watermark") { TextField("Text", text: $wmText).autocorrectionDisabled() }
            default: EmptyView()
            }
            Section {
                Button { runBatch() } label: {
                    HStack(spacing: 8) { PhIcon(PH.playFill, size: 16); Text("Run on \(files.count) file\(files.count == 1 ? "" : "s")") }
                        .frame(maxWidth: .infinity).font(.app(16, weight: .semibold))
                }
                .disabled(kind == .watermark && wmText.isEmpty)
                .listRowBackground(btRed).foregroundStyle(.white)
                Button { files = []; finished = false } label: { HStack(spacing: 6) { PhIcon(PH.folder, size: 14); Text("Choose different files") } }
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var progress: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().stroke(Color(.systemGray5), lineWidth: 8).frame(width: 92, height: 92)
                Circle().trim(from: 0, to: max(Double(done) / Double(max(files.count, 1)), 0.02))
                    .stroke(btRed, style: StrokeStyle(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(-90)).frame(width: 92, height: 92)
                Text("\(done)/\(files.count)").font(.app(16, weight: .bold)).monospacedDigit()
            }
            Text("Processing…").font(.app(16, weight: .semibold))
            Text(kind.rawValue).font(.app(13)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resultsView: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    ForEach(Array(results.enumerated()), id: \.offset) { _, r in
                        HStack(spacing: 10) { PhIcon(PH.pdf, size: 16).foregroundStyle(.green); Text(r.name).font(.app(14)).lineLimit(1) }
                    }
                    ForEach(Array(failures.enumerated()), id: \.offset) { _, f in
                        HStack(spacing: 10) { PhIcon(PH.minus, size: 16).foregroundStyle(.red); Text(f).font(.app(14)).foregroundStyle(.secondary).lineLimit(1) }
                    }
                } header: { Text("\(results.count) done\(failures.isEmpty ? "" : ", \(failures.count) failed")") }
            }
            Divider()
            HStack(spacing: 12) {
                Button { for r in results { _ = library.importFile(from: r.url) }; dismiss() } label: {
                    barLabel(PH.folder, "Add all to Library", filled: true)
                }.disabled(results.isEmpty)
                Button { shareItems = BatchShare(urls: results.map { $0.url }) } label: {
                    barLabel(PH.share, "Share all", filled: false)
                }.disabled(results.isEmpty)
            }.padding(16)
        }
    }

    @ViewBuilder
    private func barLabel(_ g: String, _ t: String, filled: Bool) -> some View {
        HStack(spacing: 8) { PhIcon(g, size: 17); Text(t).font(.app(15, weight: .semibold)) }
            .foregroundStyle(filled ? .white : .primary)
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(filled ? AnyShapeStyle(btRed) : AnyShapeStyle(Color(.secondarySystemBackground)),
                        in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: run

    private func runBatch() {
        running = true; done = 0; results = []; failures = []; finished = false
        step(0)
    }

    private func step(_ i: Int) {
        guard i < files.count else { running = false; finished = true; return }
        let url = files[i]
        runOp(on: url) { res in
            switch res {
            case .success(let out): results.append((url.lastPathComponent, out))
            case .failure: failures.append(url.lastPathComponent)
            }
            done = i + 1
            step(i + 1)
        }
    }

    private func runOp(on url: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        switch kind {
        case .compress:
            let p = [0: (72, 40), 1: (120, 60), 2: (200, 80)][compressLevel] ?? (120, 60)
            ToolService.compress(url, maxDPI: p.0, quality: p.1, completion: completion)
        case .grayscale:   ToolService.grayscale(url, completion: completion)
        case .repairClean: ToolService.repairPDF(url, completion: completion)
        case .web:         ToolService.linearize(url, completion: completion)
        case .flatten:     ToolService.flatten(url, completion: completion)
        case .deskew:      ToolService.deskew(url, completion: completion)
        case .rotate:      ToolService.rotate(url, pages: nil, degrees: rotateDeg, completion: completion)
        case .watermark:
            ToolService.watermark(url, text: wmText, opacity: 0.25, fontSize: 54, diagonal: true,
                                  rgb: (0.5, 0.5, 0.5), pages: nil, completion: completion)
        case .pageNumbers:
            let n = ToolService.pageCount(url)
            let labels = (1...max(n, 1)).map { "\($0)" }
            ToolService.pageNumbers(url, labels: labels, position: 0, fontSize: 11, completion: completion)
        case .ocr:         ToolService.ocr(url, language: "eng", resolution: 200, completion: completion)
        case .stripJS:     ToolService.stripJS(url, completion: completion)
        case .removeLinks: ToolService.removeLinks(url, completion: completion)
        }
    }

    private func copyIn(_ src: URL) -> URL? {
        let need = src.startAccessingSecurityScopedResource()
        defer { if need { src.stopAccessingSecurityScopedResource() } }
        let dst = FileManager.default.temporaryDirectory
            .appendingPathComponent("batch-\(UUID().uuidString.prefix(6))-\(src.lastPathComponent)")
        return (try? FileManager.default.copyItem(at: src, to: dst)) != nil ? dst : nil
    }
}
