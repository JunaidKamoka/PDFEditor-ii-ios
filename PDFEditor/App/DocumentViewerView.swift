//
//  DocumentViewerView.swift
//  A native MuPDF-powered document viewer. Opens ANY format the bundled MuPDF
//  supports — PDF, EPUB, XPS, CBZ/CBR, images, DOCX/PPTX/XLSX, TXT, FB2, MOBI,
//  SVG, HTML — and renders pages with windowed rendering + pinch-zoom. Read-only.
//  This is the in-app preview (replaces Quick Look) and powers the Viewer tool.
//

import SwiftUI

// MARK: - Render model
//
// Mirrors EditorModel's threading contract: the MuPDF document is only ever
// touched on the serial `work` queue; the UI reads cached page sizes + images.
// Rendering is windowed (only pages near the viewport) and coalesced (a fast
// scroll collapses into ~2 passes) so a 1000-page document stays memory-bounded.

@MainActor
final class DocViewerModel: ObservableObject {
    @Published var pageCount = 0
    @Published var images: [Int: UIImage] = [:]
    @Published var pageSizes: [Int: CGSize] = [:]
    @Published var isPDF = false
    @Published var loaded = false
    @Published var failed = false

    private var doc: MuDocument?
    private let work = DispatchQueue(label: "docviewer.worker", qos: .userInitiated)
    private var renderedWidth: [Int: CGFloat] = [:]
    private let maxDim: CGFloat = 2200   // cap the longest rendered pixel edge

    private var renderScheduled = false
    private var latest: (range: ClosedRange<Int>, width: CGFloat)?

    func load(_ url: URL) {
        guard doc == nil, !loaded else { return }
        work.async { [weak self] in
            let d = MuDocument(path: url.path)
            let n = d?.pageCount ?? 0
            let pdf = d?.isPDF ?? false
            DispatchQueue.main.async {
                guard let self else { return }
                self.doc = d
                self.pageCount = n
                self.isPDF = pdf
                self.loaded = true
                self.failed = (d == nil || n == 0)
            }
        }
    }

    func pageSize(_ i: Int) -> CGSize { pageSizes[i] ?? CGSize(width: 612, height: 792) }

    /// Evict pages outside a small keep-window (synchronous, so memory stays
    /// bounded while scrubbing), then render the latest visible range (coalesced).
    func setVisible(_ range: ClosedRange<Int>, width: CGFloat) {
        guard pageCount > 0, width > 0 else { return }
        let keepLo = max(0, range.lowerBound - 2)
        let keepHi = min(pageCount - 1, range.upperBound + 2)
        for i in Array(images.keys) where i < keepLo || i > keepHi {
            images[i] = nil; renderedWidth[i] = nil
        }
        latest = (range, width)
        scheduleRenderPass()
    }

    private func scheduleRenderPass() {
        guard !renderScheduled, let lv = latest else { return }
        renderScheduled = true
        renderVisible(lv.range, lv.width)                       // leading edge: paint now
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            self.renderScheduled = false
            if let lv2 = self.latest { self.renderVisible(lv2.range, lv2.width) }   // trailing edge
        }
    }

    private func renderVisible(_ range: ClosedRange<Int>, _ width: CGFloat) {
        let lo = max(0, range.lowerBound - 1)
        let hi = min(pageCount - 1, range.upperBound + 1)
        guard lo <= hi else { return }
        for i in lo...hi { ensureRender(i, width: width) }
    }

    private func ensureRender(_ index: Int, width: CGFloat) {
        guard let doc, width > 0, index >= 0, index < pageCount else { return }
        if renderedWidth[index] == width, images[index] != nil { return }
        renderedWidth[index] = width
        let screenScale = UIScreen.main.scale
        let maxDim = self.maxDim
        work.async { [weak self] in
            let size = doc.size(ofPage: index)
            let pw = max(size.width, 1), ph = max(size.height, 1)
            var scale = (width / pw) * screenScale
            let longest = max(pw, ph) * scale
            if longest > maxDim { scale *= maxDim / longest }   // bound memory
            let img = doc.renderPage(index, scale: scale)
            DispatchQueue.main.async {
                guard let self else { return }
                if size.width > 0 { self.pageSizes[index] = size }
                // Drop the render if the page left the keep-window while rendering.
                guard self.renderedWidth[index] == width else { return }
                if let img { self.images[index] = img }
            }
        }
    }
}

// MARK: - Viewer

struct DocumentViewerView: View {
    let input: URL
    /// Optional: when set (and the document is a PDF) an "Edit" action appears.
    var onOpenInEditor: ((URL) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = DocViewerModel()
    @StateObject private var zoomCtl = ZoomController()
    @State private var visibleRange: ClosedRange<Int> = 0...0
    @State private var visiblePage = 0

    private var title: String { input.deletingPathExtension().lastPathComponent }

    var body: some View {
        NavStack {
            Group {
                if model.failed { failedState }
                else if !model.loaded || model.pageCount == 0 {
                    ProgressView("Opening…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { viewer }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: { PhIcon(PH.x, size: 16) }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if let onOpenInEditor, model.isPDF {
                        Button { onOpenInEditor(input) } label: {
                            HStack(spacing: 5) { PhIcon(PH.editText, size: 14); Text("Edit").font(.app(15.5, weight: .bold)) }
                                .foregroundStyle(acRed)
                        }
                    }
                }
            }
            .onAppear { model.load(input) }
        }
    }

    private var viewer: some View {
        GeometryReader { geo in
            let colW = min(geo.size.width - 16, 760)
            let total = contentHeight(colW)
            ZStack(alignment: .bottom) {
                ZoomableScrollView(contentSize: CGSize(width: geo.size.width, height: total),
                                   minZoom: 1, maxZoom: 6, controller: zoomCtl,
                                   onVisible: { rect in
                                       let range = visiblePageRange(rect, colW: colW)
                                       model.setVisible(range, width: colW)
                                       visiblePage = range.lowerBound
                                       if range != visibleRange { visibleRange = range }
                                   }) {
                    ZStack(alignment: .topLeading) {
                        Color.clear.frame(width: geo.size.width, height: total)
                        ForEach(windowIndices(), id: \.self) { i in
                            pageRow(i, width: colW)
                                .position(x: geo.size.width / 2, y: pageTop(i, colW) + rowHeight(i, colW) / 2)
                        }
                    }
                    .frame(width: geo.size.width, height: total, alignment: .topLeading)
                }
                if model.pageCount > 1 { pageIndicator }
            }
            .onAppear { prime(colW) }
            .onChange(of: colW) { prime($0) }
        }
    }

    /// Kick the first render: ZoomableScrollView only reports visibility on scroll
    /// or a content-size change, so prime the initial window explicitly.
    private func prime(_ colW: CGFloat) {
        guard model.pageCount > 0, colW > 0 else { return }
        let range = 0...min(2, model.pageCount - 1)
        if visibleRange != range { visibleRange = range }
        model.setVisible(range, width: colW)
    }

    private var pageIndicator: some View {
        Text("\(min(visiblePage + 1, model.pageCount)) / \(model.pageCount)")
            .font(.app(12, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
            .padding(.horizontal, 13).padding(.vertical, 7)
            .background(Color.black.opacity(0.62), in: Capsule())
            .padding(.bottom, 18)
    }

    private var failedState: some View {
        VStack(spacing: 12) {
            PhIcon(PH.fileText, size: 44).foregroundStyle(.secondary)
            Text("Can't preview this file").font(.app(17, weight: .semibold))
            Text("This document type isn't supported for preview.")
                .font(.app(13)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 34)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }

    // MARK: - Windowed layout (mirrors EditorView's page list)

    private func rowHeight(_ i: Int, _ colW: CGFloat) -> CGFloat {
        let s = model.pageSize(i)
        return s.width > 0 ? colW * s.height / s.width : colW * 1.3
    }
    private func contentHeight(_ colW: CGFloat) -> CGFloat {
        var h: CGFloat = 16
        for i in 0..<max(model.pageCount, 0) { h += rowHeight(i, colW) + 16 }
        return max(h, colW)
    }
    private func pageTop(_ i: Int, _ colW: CGFloat) -> CGFloat {
        var y: CGFloat = 16
        for j in 0..<i { y += rowHeight(j, colW) + 16 }
        return y
    }
    private func windowIndices() -> [Int] {
        guard model.pageCount > 0 else { return [] }
        let lo = max(0, visibleRange.lowerBound - 2)
        let hi = min(model.pageCount - 1, visibleRange.upperBound + 2)
        return lo <= hi ? Array(lo...hi) : []
    }
    private func visiblePageRange(_ rect: CGRect, colW: CGFloat) -> ClosedRange<Int> {
        guard model.pageCount > 0 else { return 0...0 }
        var y: CGFloat = 16
        var first = -1, last = 0
        for i in 0..<model.pageCount {
            let rt = y, rb = y + rowHeight(i, colW)
            if rb >= rect.minY && rt <= rect.maxY { if first < 0 { first = i }; last = i }
            y = rb + 16
        }
        if first < 0 { let p = min(max(visiblePage, 0), model.pageCount - 1); return p...p }
        return first...last
    }

    private func pageRow(_ i: Int, width: CGFloat) -> some View {
        let h = rowHeight(i, width)
        return ZStack {
            Rectangle().fill(Color.white).shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            if let img = model.images[i] {
                Image(uiImage: img).resizable().scaledToFit()
            } else {
                ProgressView()
            }
        }
        .frame(width: width, height: h)
    }
}
