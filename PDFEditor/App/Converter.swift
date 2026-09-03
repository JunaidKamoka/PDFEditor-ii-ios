//
//  Converter.swift
//  Full PDF → (Word / ODT / HTML / XHTML / Text / CSV / Images / CBZ / PostScript)
//  conversion with real MuPDF document-writer options and page selection.
//

import SwiftUI
import CoreImage

extension UIImage {
    func grayscale() -> UIImage? {
        guard let ci = CIImage(image: self),
              let f = CIFilter(name: "CIPhotoEffectMono") else { return nil }
        f.setValue(ci, forKey: kCIInputImageKey)
        guard let out = f.outputImage,
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg, scale: scale, orientation: imageOrientation)
    }
}

// MARK: - Conversion service (independent of ToolService)

enum ConvertSvc {
    static let q = DispatchQueue(label: "pdf.convert", qos: .userInitiated)

    /// Single-file document formats via MuPDF's document writer + options.
    static func toDoc(_ url: URL, writer: String, ext: String, options: String?, pages: [Int]?,
                      completion: @escaping (Result<URL, Error>) -> Void) {
        let base = url.deletingPathExtension().lastPathComponent
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(base)-\(UUID().uuidString.prefix(6)).\(ext)")
        q.async {
            let ok = MuDocument.convertPDF(atPath: url.path, toPath: out.path, format: writer,
                                           options: options,
                                           pages: pages?.map { NSNumber(value: $0) })
            DispatchQueue.main.async {
                completion(ok ? .success(out) : .failure(ToolError.failed("Conversion failed")))
            }
        }
    }

    /// Per-page images (PNG/JPEG, color/gray, DPI, page subset).
    static func toImages(_ url: URL, dpi: Int, jpeg: Bool, gray: Bool, pages: [Int]?,
                         completion: @escaping (Result<[URL], Error>) -> Void) {
        q.async {
            guard let doc = MuDocument(path: url.path) else {
                DispatchQueue.main.async { completion(.failure(ToolError.failed("Open failed"))) }; return
            }
            let n = doc.pageCount, scale = CGFloat(dpi) / 72.0
            let want = pages.map(Set.init)
            let ext = jpeg ? "jpg" : "png"
            var urls: [URL] = []
            for i in 0..<n {
                if let want, !want.contains(i) { continue }
                let size = doc.size(ofPage: i)
                let s = size.width > 0 ? scale : 1
                guard var img = doc.renderPage(i, scale: s) else { continue }
                if gray { img = img.grayscale() ?? img }
                guard let data = jpeg ? img.jpegData(compressionQuality: 0.85) : img.pngData() else { continue }
                let u = FileManager.default.temporaryDirectory
                    .appendingPathComponent("page-\(i + 1)-\(UUID().uuidString.prefix(4)).\(ext)")
                try? data.write(to: u); urls.append(u)
            }
            DispatchQueue.main.async {
                completion(urls.isEmpty ? .failure(ToolError.failed("Render failed")) : .success(urls))
            }
        }
    }
}

// MARK: - Formats

enum ConvertFormat: String, CaseIterable, Identifiable {
    case word, odt, html, xhtml, text, csv, images, cbz, postscript
    var id: String { rawValue }

    var title: String {
        switch self {
        case .word: return "Word"; case .odt: return "OpenDocument"; case .html: return "HTML"
        case .xhtml: return "XHTML"; case .text: return "Text"; case .csv: return "CSV (tables)"
        case .images: return "Images"; case .cbz: return "Comic (CBZ)"; case .postscript: return "PostScript"
        }
    }
    var glyph: String {
        switch self {
        case .word: return PH.editText; case .odt: return PH.editText
        case .html, .xhtml: return PH.grid; case .text: return PH.note; case .csv: return PH.grid
        case .images: return PH.docImage; case .cbz: return PH.image; case .postscript: return PH.pdf
        }
    }
    var writer: String {
        switch self {
        case .word: return "docx"; case .odt: return "odt"; case .html: return "html"
        case .xhtml: return "xhtml"; case .text: return "text"; case .csv: return "csv"
        case .cbz: return "cbz"; case .postscript: return "ps"; case .images: return ""
        }
    }
    var ext: String {
        switch self {
        case .word: return "docx"; case .odt: return "odt"; case .html: return "html"
        case .xhtml: return "xhtml"; case .text: return "txt"; case .csv: return "csv"
        case .cbz: return "cbz"; case .postscript: return "ps"; case .images: return ""
        }
    }
    var isImages: Bool { self == .images }
    var isWordy: Bool { self == .word || self == .odt }
    var isStext: Bool { self == .html || self == .xhtml || self == .text || self == .csv }
}

private let acrobatRed = Color(red: 0.85, green: 0.13, blue: 0.13)

// MARK: - Converter screen

struct ConverterView: View {
    let input: URL
    let preset: ConvertFormat?     // when set, lock to this format (card-driven)
    @Environment(\.dismiss) private var dismiss

    init(input: URL, preset: ConvertFormat? = nil) {
        self.input = input
        self.preset = preset
        _format = State(initialValue: preset ?? .word)
    }

    @State private var format: ConvertFormat
    // Image settings
    @State private var imgJPEG = false
    @State private var imgDPI = 150
    @State private var imgGray = false
    // Word / ODT
    @State private var includeImages = true
    @State private var keepSpacing = true
    // stext (html/text/csv)
    @State private var preserveImages = true
    @State private var dehyphenate = false
    // Pages
    @State private var allPages = true
    @State private var selectedPages: Set<Int> = []
    @State private var showPagePick = false

    @State private var pageCount = 0
    @State private var previewImage: UIImage?
    @State private var running = false
    @State private var output: URL?
    @State private var multiImages: [URL] = []
    @State private var errorText: String?
    @State private var shareURL: URL?
    @State private var showShareMulti = false

    var body: some View {
        NavStack {
            Group {
                if running { runningView }
                else if output != nil || !multiImages.isEmpty { resultView }
                else { form }
            }
            .navigationTitle(preset != nil ? "PDF → \(format.title)" : "Convert PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .reviewOnSuccess(output != nil)
            .onAppear {
                if pageCount == 0 { pageCount = ToolService.pageCount(input) }
                if previewImage == nil { loadPreview() }
            }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
            .sheet(isPresented: $showShareMulti) { ShareSheet(items: multiImages) }
            .sheet(isPresented: $showPagePick) {
                NavStack {
                    PageSelectView(url: input, selected: $selectedPages)
                        .navigationTitle("Choose pages")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { showPagePick = false } } }
                }
            }
        }
    }

    private var form: some View {
        Form {
            if preset == nil {
                Section("Convert to") {
                    Picker("Format", selection: $format) {
                        ForEach(ConvertFormat.allCases) { f in Text(f.title).tag(f) }
                    }
                }
            } else {
                Section {
                    Label { Text(input.lastPathComponent).lineLimit(1) } icon: {
                        PhIcon(PH.pdf, size: 18).foregroundStyle(acrobatRed)
                    }
                    HStack {
                        Text("Output").foregroundStyle(.secondary)
                        Spacer()
                        Text(format.title).font(.app(15, weight: .semibold))
                    }
                }
            }
            settingsSection
            Section("Pages") {
                Toggle("All pages", isOn: $allPages)
                if !allPages {
                    Button { showPagePick = true } label: {
                        HStack {
                            Text("Choose pages")
                            Spacer()
                            Text(selectedPages.isEmpty ? "none" : "\(selectedPages.count) selected")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            Section {
                Button { run() } label: {
                    HStack(spacing: 8) { PhIcon(PH.swap, size: 16); Text("Convert") }
                        .frame(maxWidth: .infinity).font(.app(16, weight: .semibold))
                }
                .disabled(!canRun).listRowBackground(canRun ? acrobatRed : Color.gray).foregroundStyle(.white)
            }
        }
    }

    @ViewBuilder private var settingsSection: some View {
        if format.isImages {
            Section("Image settings") {
                Picker("Type", selection: $imgJPEG) { Text("PNG").tag(false); Text("JPEG").tag(true) }
                    .pickerStyle(.segmented)
                Picker("Resolution", selection: $imgDPI) {
                    Text("100 dpi").tag(100); Text("150 dpi").tag(150); Text("300 dpi").tag(300)
                }.pickerStyle(.segmented)
                Toggle("Grayscale", isOn: $imgGray)
            }
            Section("Preview — page 1") {
                HStack {
                    Spacer()
                    ZStack {
                        RoundedRectangle(cornerRadius: 6).fill(Color(.systemGray6))
                        if let previewImage {
                            Image(uiImage: previewImage).resizable().scaledToFit()
                                .grayscale(imgGray ? 1 : 0)               // live desaturate
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        } else { ProgressView() }
                    }
                    .frame(height: 200)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(.systemGray4), lineWidth: 0.5))
                    Spacer()
                }
                Text("Output: \(imgJPEG ? "JPEG" : "PNG") · \(imgDPI) dpi · \(imgGray ? "grayscale" : "color")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if format.isWordy {
            Section("Document settings") {
                Toggle("Include images", isOn: $includeImages)
                Toggle("Preserve layout spacing", isOn: $keepSpacing)
            }
        } else if format.isStext {
            Section("Text settings") {
                Toggle("Keep images", isOn: $preserveImages)
                Toggle("Join hyphenated words", isOn: $dehyphenate)
            }
        } else {
            Section { Text("\(format.title): exact page reproduction.").foregroundStyle(.secondary) }
        }
    }

    private var canRun: Bool { allPages || !selectedPages.isEmpty }

    private var pages: [Int]? { allPages ? nil : selectedPages.sorted() }

    private func docOptions() -> String? {
        if format.isWordy {
            // text=1 would emit plain text into a .docx (invalid Word); use the
            // real DOCX writer with image + layout-spacing controls instead.
            return "images=\(includeImages ? 1 : 0),spacing=\(keepSpacing ? 1 : 0)"
        } else if format.isStext {
            var parts: [String] = []
            if preserveImages { parts.append("preserve-images") }
            if dehyphenate { parts.append("dehyphenate") }
            return parts.isEmpty ? nil : parts.joined(separator: ",")
        }
        return nil
    }

    private func loadPreview() {
        let url = input
        ConvertSvc.q.async {
            guard let doc = MuDocument(path: url.path), doc.pageCount > 0 else { return }
            let size = doc.size(ofPage: 0)
            let scale = size.width > 0 ? 360 / size.width : 1
            let img = doc.renderPage(0, scale: scale)
            DispatchQueue.main.async { previewImage = img }
        }
    }

    private func run() {
        running = true; errorText = nil
        if format.isImages {
            ConvertSvc.toImages(input, dpi: imgDPI, jpeg: imgJPEG, gray: imgGray, pages: pages) { res in
                running = false
                switch res {
                case .success(let urls): multiImages = urls
                case .failure(let e): errorText = e.localizedDescription
                }
            }
        } else {
            ConvertSvc.toDoc(input, writer: format.writer, ext: format.ext,
                             options: docOptions(), pages: pages) { res in
                running = false
                switch res {
                case .success(let u): output = u
                case .failure(let e): errorText = e.localizedDescription
                }
            }
        }
    }

    private var runningView: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Converting…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resultView: some View {
        Group {
            if !multiImages.isEmpty {
                convertMultiResultView
            } else if let output {
                ResultView(url: output, title: "Converted!")
            }
        }
    }

    // Image-export conversions produce many in-memory images (no single URL).
    private var convertMultiResultView: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                PhIcon(PH.save, size: 38).foregroundStyle(.green)
            }
            Text("Converted!").font(.app(22, weight: .bold))
            Text("\(multiImages.count) image\(multiImages.count == 1 ? "" : "s") created.")
                .foregroundStyle(.secondary)
            VStack(spacing: 12) {
                Button { showShareMulti = true } label: { row(PH.share, "Share / Save \(multiImages.count) images") }
                Button { dismiss() } label: { row(PH.folder, "Done", .gray) }
            }
            .padding(.horizontal)
            Spacer()
        }
        .padding(.top, 40)
    }

    private func row(_ glyph: String, _ title: String, _ tint: Color = Color(red: 0.0, green: 0.48, blue: 1.0)) -> some View {
        HStack(spacing: 12) {
            PhIcon(glyph, size: 20).foregroundStyle(.white)
            Text(title).font(.app(15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(tint, in: RoundedRectangle(cornerRadius: 14))
    }
}
