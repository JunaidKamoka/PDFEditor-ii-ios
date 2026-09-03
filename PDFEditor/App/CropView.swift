//
//  CropView.swift
//  Crop Pages — drag a crop rectangle over the page (corner handles), apply to the
//  current page or all pages (sets the PDF CropBox), or auto-trim white margins.
//

import SwiftUI

private let cropRed = Color(red: 0.85, green: 0.13, blue: 0.13)

struct CropView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var page = 0
    @State private var pageCount = 0
    @State private var pageImage: UIImage?
    @State private var pageSize = CGSize(width: 612, height: 792)
    @State private var crop = CGRect.zero          // page-point space
    @State private var allPages = true

    @State private var running = false
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?

    var body: some View {
        NavStack {
            Group {
                if running { progress }
                else if let output { resultView(output) }
                else { editor }
            }
            .navigationTitle("Crop Pages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { apply() } label: { HStack(spacing: 5) { PhIcon(PH.check, size: 15); Text("Apply").font(.app(16, weight: .bold)) }.foregroundStyle(cropRed) }
                        .disabled(running || crop.width < 10)
                }
            }
            .reviewOnSuccess(output != nil)
            .onAppear {
                if pageCount == 0 { pageCount = ToolService.pageCount(input) }
                if pageImage == nil { renderPage() }
            }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            cropArea.frame(maxHeight: .infinity)
            Divider()
            controls
        }
        .background(Color(.systemGroupedBackground))
    }

    private var cropArea: some View {
        GeometryReader { geo in
            let avail = CGSize(width: geo.size.width - 24, height: geo.size.height - 24)
            let scale = min(avail.width / max(pageSize.width, 1), avail.height / max(pageSize.height, 1))
            let dispW = pageSize.width * scale, dispH = pageSize.height * scale
            ZStack {
                if let pageImage {
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: pageImage).resizable().frame(width: dispW, height: dispH)
                        CropOverlay(crop: $crop, scale: scale, pageSize: pageSize)
                            .frame(width: dispW, height: dispH)
                    }
                    .frame(width: dispW, height: dispH)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
                } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if pageCount > 1 {
                HStack(spacing: 18) {
                    Button { step(-1) } label: { PhIcon(PH.caretLeft, size: 16) }.disabled(page == 0)
                    Text("Page \(page + 1) of \(pageCount)").font(.app(13, weight: .semibold)).monospacedDigit()
                    Button { step(1) } label: { PhIcon(PH.caretRight, size: 16) }.disabled(page >= pageCount - 1)
                }.foregroundStyle(.primary).padding(.top, 10)
            }
            HStack(spacing: 10) {
                Button { resetCrop() } label: { chip(PH.box, "Reset") }.buttonStyle(.plain)
                Button { autoTrim() } label: { chip(PH.scan, "Auto-trim") }.buttonStyle(.plain)
                if pageCount > 1 {
                    Button { allPages.toggle() } label: {
                        chip(allPages ? PH.checkCircle : PH.circle, "All pages", iconTint: allPages ? cropRed : .primary)
                    }.buttonStyle(.plain)
                }
            }
            if let errorText { Text(errorText).font(.app(12)).foregroundStyle(.red) }
        }
        .padding(.horizontal, 14).padding(.bottom, 14).padding(.top, pageCount > 1 ? 0 : 12)
        .background(Color(.secondarySystemGroupedBackground))
    }

    /// One consistent chip for all three bottom controls — identical gray pill; the
    /// toggle's state shows only through its check icon, so the colours stay uniform.
    private func chip(_ glyph: String, _ title: String, iconTint: Color = .primary) -> some View {
        HStack(spacing: 6) {
            PhIcon(glyph, size: 15).foregroundStyle(iconTint)
            Text(title).font(.app(13, weight: .semibold)).foregroundStyle(.primary)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
    }

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Cropping…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack { Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                     PhIcon(PH.box, size: 32).foregroundStyle(.green) }
            Text("Cropped!").font(.app(22, weight: .bold))
            VStack(spacing: 12) {
                Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", cropRed) }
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

    // MARK: actions

    private func step(_ d: Int) {
        let p = page + d
        guard p >= 0, p < pageCount else { return }
        page = p; renderPage()
    }

    private func renderPage() {
        let idx = page
        ToolService.queue.async {
            guard let doc = MuDocument(path: input.path), doc.pageCount > 0 else { return }
            let i = min(max(idx, 0), doc.pageCount - 1)
            let size = doc.size(ofPage: i)
            let scale = size.width > 0 ? 1100 / size.width : 1
            let img = doc.renderPage(i, scale: scale)
            DispatchQueue.main.async {
                if idx == page {
                    pageImage = img; pageSize = size
                    if crop == .zero { resetCrop() }
                }
            }
        }
    }

    private func resetCrop() {
        let inset = min(pageSize.width, pageSize.height) * 0.06
        crop = CGRect(x: inset, y: inset, width: pageSize.width - inset * 2, height: pageSize.height - inset * 2)
    }

    private func autoTrim() {
        running = true; errorText = nil
        ToolService.autoTrim(input, margin: 6) { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
    }

    private func apply() {
        running = true; errorText = nil
        ToolService.crop(input, rect: crop, pages: allPages ? nil : [page]) { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
    }
}

// MARK: - Crop overlay (dim mask + draggable corners)

private struct CropOverlay: View {
    @Binding var crop: CGRect        // page-point space
    let scale: CGFloat
    let pageSize: CGSize
    @State private var startCrop: CGRect?

    var body: some View {
        let dispW = pageSize.width * scale, dispH = pageSize.height * scale
        let r = CGRect(x: crop.minX * scale, y: crop.minY * scale,
                       width: crop.width * scale, height: crop.height * scale)
        ZStack(alignment: .topLeading) {
            // dim everything outside the crop (even-odd hole)
            Path { p in
                p.addRect(CGRect(x: 0, y: 0, width: dispW, height: dispH))
                p.addRect(r)
            }
            .fill(.black.opacity(0.5), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            Rectangle().stroke(.white, lineWidth: 1.5)
                .frame(width: r.width, height: r.height)
                .offset(x: r.minX, y: r.minY)
                .contentShape(Rectangle())
                .gesture(moveGesture)

            handle(.topLeading, at: CGPoint(x: r.minX, y: r.minY))
            handle(.topTrailing, at: CGPoint(x: r.maxX, y: r.minY))
            handle(.bottomLeading, at: CGPoint(x: r.minX, y: r.maxY))
            handle(.bottomTrailing, at: CGPoint(x: r.maxX, y: r.maxY))
        }
    }

    private var moveGesture: some Gesture {
        DragGesture()
            .onChanged { v in
                if startCrop == nil { startCrop = crop }
                guard let s = startCrop else { return }
                var nx = s.minX + v.translation.width / scale
                var ny = s.minY + v.translation.height / scale
                nx = min(max(0, nx), pageSize.width - s.width)
                ny = min(max(0, ny), pageSize.height - s.height)
                crop = CGRect(x: nx, y: ny, width: s.width, height: s.height)
            }
            .onEnded { _ in startCrop = nil }
    }

    private func handle(_ corner: Alignment, at pt: CGPoint) -> some View {
        Circle().fill(.white).frame(width: 22, height: 22)
            .overlay(Circle().stroke(cropRed, lineWidth: 2.5))
            .position(x: pt.x, y: pt.y)
            .gesture(
                DragGesture()
                    .onChanged { v in
                        if startCrop == nil { startCrop = crop }
                        guard let s = startCrop else { return }
                        let dx = v.translation.width / scale, dy = v.translation.height / scale
                        var x0 = s.minX, y0 = s.minY, x1 = s.maxX, y1 = s.maxY
                        switch corner {
                        case .topLeading:     x0 += dx; y0 += dy
                        case .topTrailing:    x1 += dx; y0 += dy
                        case .bottomLeading:  x0 += dx; y1 += dy
                        default:              x1 += dx; y1 += dy
                        }
                        x0 = max(0, min(x0, x1 - 30)); y0 = max(0, min(y0, y1 - 30))
                        x1 = min(pageSize.width, max(x1, x0 + 30)); y1 = min(pageSize.height, max(y1, y0 + 30))
                        crop = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                    }
                    .onEnded { _ in startCrop = nil }
            )
    }
}
