//
//  StampView.swift
//  Watermark and Page-number tools with a LIVE preview overlaid on page 1.
//

import SwiftUI

private let acrobatRed4 = Color(red: 0.85, green: 0.13, blue: 0.13)

enum StampMode { case watermark, pageNumbers }

struct StampView: View {
    let input: URL
    let mode: StampMode
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    // Watermark
    @State private var wmText = "CONFIDENTIAL"
    @State private var wmOpacity: Double = 0.25
    @State private var wmDiagonal = true
    @State private var wmColorIdx = 0
    @State private var wmSizeIdx = 1
    // Page numbers
    @State private var fmtIdx = 3
    @State private var posIdx = 0
    @State private var startAt = 1
    @State private var pnSizeIdx = 0

    @State private var pageCount = 0
    @State private var preview: UIImage?
    @State private var running = false
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?

    private let wmColors: [(String, Color, (CGFloat, CGFloat, CGFloat))] = [
        ("Gray", .gray, (0.5, 0.5, 0.5)), ("Red", .red, (0.8, 0.1, 0.1)),
        ("Blue", .blue, (0.1, 0.2, 0.8)), ("Black", .black, (0, 0, 0))
    ]
    private let wmSizes: [(String, CGFloat)] = [("S", 36), ("M", 54), ("L", 76)]
    private let pnSizes: [(String, CGFloat)] = [("S", 11), ("M", 14), ("L", 18)]
    private let fmts = ["1", "Page 1", "1 / N", "1 of N", "Page 1 of N"]
    private let positions = ["Bottom center", "Bottom right", "Bottom left", "Top center", "Top right"]

    var body: some View {
        NavStack {
            Group {
                if running { progress }
                else if let output { resultView(output) }
                else { editor }
            }
            .navigationTitle(mode == .watermark ? "Watermark" : "Page Numbers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .reviewOnSuccess(output != nil)
            .onAppear {
                if pageCount == 0 { pageCount = ToolService.pageCount(input) }
                if preview == nil { loadPreview() }
            }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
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
                if let preview {
                    let iw = preview.size.width, ih = preview.size.height
                    let scale = min(geo.size.width * 0.86 / max(iw, 1), geo.size.height * 0.92 / max(ih, 1))
                    let w = iw * scale, h = ih * scale
                    ZStack {
                        Image(uiImage: preview).resizable().frame(width: w, height: h)
                            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(.systemGray4), lineWidth: 0.5))
                        overlay(w: w, h: h)
                    }
                    .frame(width: w, height: h)
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func overlay(w: CGFloat, h: CGFloat) -> some View {
        if mode == .watermark {
            Text(wmText.isEmpty ? " " : wmText)
                .font(.system(size: w * (wmSizes[wmSizeIdx].1 / 595), weight: .bold))
                .foregroundColor(wmColors[wmColorIdx].1)
                .opacity(wmOpacity)
                .rotationEffect(.degrees(wmDiagonal ? -45 : 0))
                .frame(width: w, height: h)
        } else {
            let label = pageLabel(1)
            let fs = w * (pnSizes[pnSizeIdx].1 / 595)
            Text(label).font(.system(size: fs)).foregroundStyle(.black)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .frame(width: w, height: h, alignment: pnAlignment)
                .padding(w * 0.05)
        }
    }

    private var pnAlignment: Alignment {
        switch posIdx {
        case 1: return .bottomTrailing; case 2: return .bottomLeading
        case 3: return .top; case 4: return .topTrailing; default: return .bottom
        }
    }

    private var controls: some View {
        Form {
            if mode == .watermark {
                Section("Text") { TextField("Watermark text", text: $wmText).autocorrectionDisabled() }
                Section("Style") {
                    HStack { Text("Opacity"); Slider(value: $wmOpacity, in: 0.05...1) }
                    Toggle("Diagonal", isOn: $wmDiagonal)
                    Picker("Size", selection: $wmSizeIdx) { ForEach(0..<wmSizes.count, id: \.self) { Text(wmSizes[$0].0).tag($0) } }.pickerStyle(.segmented)
                    Picker("Color", selection: $wmColorIdx) { ForEach(0..<wmColors.count, id: \.self) { Text(wmColors[$0].0).tag($0) } }.pickerStyle(.segmented)
                }
            } else {
                Section("Format") {
                    Picker("Format", selection: $fmtIdx) { ForEach(0..<fmts.count, id: \.self) { Text(fmts[$0]).tag($0) } }
                    Stepper("Start at \(startAt)", value: $startAt, in: 1...9999)
                }
                Section("Placement") {
                    Picker("Position", selection: $posIdx) { ForEach(0..<positions.count, id: \.self) { Text(positions[$0]).tag($0) } }
                    Picker("Size", selection: $pnSizeIdx) { ForEach(0..<pnSizes.count, id: \.self) { Text(pnSizes[$0].0).tag($0) } }.pickerStyle(.segmented)
                }
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            Section {
                Button { run() } label: { HStack(spacing: 8) { PhIcon(PH.check, size: 17); Text("Apply to \(pageCount) page\(pageCount == 1 ? "" : "s")") }.frame(maxWidth: .infinity).font(.app(16, weight: .semibold)) }
                    .disabled(mode == .watermark && wmText.isEmpty)
                    .listRowBackground((mode == .watermark && wmText.isEmpty) ? Color.gray : acrobatRed4)
                    .foregroundStyle(.white)
            }
        }
        .frame(height: mode == .watermark ? 340 : 320)
    }

    private func pageLabel(_ n: Int) -> String {
        let num = n + startAt - 1
        let total = max(pageCount, 1)
        switch fmtIdx {
        case 0: return "\(num)"
        case 1: return "Page \(num)"
        case 2: return "\(num) / \(total)"
        case 3: return "\(num) of \(total)"
        default: return "Page \(num) of \(total)"
        }
    }

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Applying…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack { Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84); PhIcon(PH.save, size: 38).foregroundStyle(.green) }
            Text("Done!").font(.app(22, weight: .bold))
            VStack(spacing: 12) {
                Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", acrobatRed4) }
                Button { _ = library.importFile(from: url); dismiss() } label: { row(PH.folder, "Add to Library", .gray) }
                Button { shareURL = url } label: { row(PH.share, "Share / Save to Files", .blue) }
            }.padding(.horizontal)
            Spacer()
        }.padding(.top, 40)
    }

    private func row(_ glyph: String, _ title: String, _ tint: Color) -> some View {
        HStack(spacing: 12) { PhIcon(glyph, size: 20).foregroundStyle(.white); Text(title).font(.app(16, weight: .semibold)).foregroundStyle(.white); Spacer() }
            .padding(.horizontal, 16).padding(.vertical, 14).background(tint, in: RoundedRectangle(cornerRadius: 14))
    }

    private func loadPreview() {
        let url = input
        ToolService.queue.async {
            guard let doc = MuDocument(path: url.path), doc.pageCount > 0 else { return }
            let size = doc.size(ofPage: 0)
            let scale = size.width > 0 ? 380 / size.width : 1
            let img = doc.renderPage(0, scale: scale)
            DispatchQueue.main.async { preview = img }
        }
    }

    private func run() {
        running = true; errorText = nil
        let done: (Result<URL, Error>) -> Void = { res in
            running = false
            switch res { case .success(let u): output = u; case .failure(let e): errorText = e.localizedDescription }
        }
        if mode == .watermark {
            ToolService.watermark(input, text: wmText, opacity: CGFloat(wmOpacity),
                                  fontSize: wmSizes[wmSizeIdx].1, diagonal: wmDiagonal,
                                  rgb: wmColors[wmColorIdx].2, pages: nil, completion: done)
        } else {
            let labels = (0..<max(pageCount, 0)).map { pageLabel($0 + 1) }
            ToolService.pageNumbers(input, labels: labels, position: posIdx,
                                    fontSize: pnSizes[pnSizeIdx].1, completion: done)
        }
    }
}
