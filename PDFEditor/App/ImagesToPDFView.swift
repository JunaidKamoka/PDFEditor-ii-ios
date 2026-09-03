//
//  ImagesToPDFView.swift
//  Build a PDF from images with full control: reorder, per-image properties,
//  page size / orientation / fit-vs-fill / margin, and a LIVE page preview.
//

import SwiftUI

private let acrobatRed2 = Color(red: 0.85, green: 0.13, blue: 0.13)

struct ImagesToPDFView: View {
    @State var images: [UIImage]
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    enum PageSize: String, CaseIterable, Identifiable {
        case fit = "Fit to image", a4 = "A4", letter = "Letter"
        var id: String { rawValue }
    }
    @State private var pageSize: PageSize = .a4
    @State private var landscape = false
    @State private var fill = false
    @State private var marginLevel = 1          // 0 none · 1 small · 2 medium
    @State private var editMode: EditMode = .inactive

    @State private var running = false
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?

    /// Page size in points (nil = fit page to each image).
    private var pageDims: (CGFloat, CGFloat)? {
        switch pageSize {
        case .fit:    return nil
        case .a4:     return landscape ? (842, 595) : (595, 842)
        case .letter: return landscape ? (792, 612) : (612, 792)
        }
    }
    private var marginPts: CGFloat { [0, 18, 36][marginLevel] }
    private var marginFrac: CGFloat {
        guard let (w, _) = pageDims else { return 0 }
        return w > 0 ? marginPts / w : 0
    }

    var body: some View {
        NavStack {
            Group {
                if running { runningView }
                else if let output { resultView(output) }
                else { editor }
            }
            .navigationTitle("Images → PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if output == nil && !running && images.count > 1 { EditButton() }
                }
            }
            .environment(\.editMode, $editMode)
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    // MARK: editor

    private var editor: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    Text("Live preview").font(.app(12)).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(Array(images.enumerated()), id: \.offset) { idx, img in
                                VStack(spacing: 4) {
                                    PagePreview(image: img, dims: pageDims, fill: fill, marginFrac: marginFrac)
                                    Text("\(idx + 1)").font(.app(10)).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                }

                Section("Page setup") {
                    Picker("Page size", selection: $pageSize) {
                        ForEach(PageSize.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if pageSize != .fit {
                        Toggle("Landscape", isOn: $landscape)
                        Picker("Fit", selection: $fill) {
                            Text("Fit (contain)").tag(false); Text("Fill (cover)").tag(true)
                        }.pickerStyle(.segmented)
                        Picker("Margin", selection: $marginLevel) {
                            Text("None").tag(0); Text("Small").tag(1); Text("Medium").tag(2)
                        }.pickerStyle(.segmented)
                    } else {
                        Text("Each page matches its image's shape.").font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("Images (\(images.count)) — drag to reorder") {
                    ForEach(Array(images.enumerated()), id: \.offset) { idx, img in
                        HStack(spacing: 12) {
                            Image(uiImage: img).resizable().scaledToFill()
                                .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(.systemGray4), lineWidth: 0.5))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Image \(idx + 1)").font(.app(14, weight: .medium))
                                Text("\(Int(img.size.width * img.scale)) × \(Int(img.size.height * img.scale)) px")
                                    .font(.app(11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                    .onMove { from, to in images.move(fromOffsets: from, toOffset: to) }
                    .onDelete { images.remove(atOffsets: $0) }
                }

                if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            }

            Button { run() } label: {
                HStack(spacing: 8) { PhIcon(PH.filePlus, size: 17); Text("Create PDF (\(images.count) page\(images.count == 1 ? "" : "s"))") }
                    .frame(maxWidth: .infinity).font(.app(16, weight: .semibold))
                    .foregroundStyle(.white).padding(.vertical, 14)
                    .background(images.isEmpty ? Color.gray : acrobatRed2, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(images.isEmpty).padding(12).background(.bar)
        }
    }

    private var runningView: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Building PDF…").foregroundStyle(.secondary) }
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
        HStack(spacing: 12) {
            PhIcon(glyph, size: 20).foregroundStyle(.white)
            Text(title).font(.app(16, weight: .semibold)).foregroundStyle(.white)
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(tint, in: RoundedRectangle(cornerRadius: 14))
    }

    private func run() {
        running = true; errorText = nil
        let (pw, ph) = pageDims ?? (0, 0)
        ToolService.imagesToPDF(images, pageW: pw, pageH: ph, margin: marginPts, fill: fill) { res in
            running = false
            switch res {
            case .success(let u): output = u
            case .failure(let e): errorText = e.localizedDescription
            }
        }
    }
}

/// A live thumbnail of one image composed onto its page (respects size/fit/margin).
private struct PagePreview: View {
    let image: UIImage
    let dims: (CGFloat, CGFloat)?
    let fill: Bool
    let marginFrac: CGFloat

    var body: some View {
        let aspect: CGFloat = {
            if let (w, h) = dims, h > 0 { return w / h }
            return image.size.height > 0 ? image.size.width / image.size.height : 0.7
        }()
        let h: CGFloat = 150
        let w = max(40, h * aspect)
        ZStack {
            Rectangle().fill(Color.white)
            Image(uiImage: image).resizable()
                .aspectRatio(contentMode: fill ? .fill : .fit)
                .padding(marginFrac * w)
                .frame(width: w, height: h)
                .clipped()
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(.systemGray4), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
    }
}
