//
//  ScanToPDFView.swift
//  Scan to PDF — Apple's native multi-page document scanner (edge detection +
//  perspective correction), turned into a PDF, optionally OCR'd to be searchable.
//

import SwiftUI
import VisionKit
import UniformTypeIdentifiers

private let scanRed = Color(red: 0.85, green: 0.13, blue: 0.13)

struct ScanToPDFView: View {
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var images: [UIImage] = []
    @State private var showScanner = true
    @State private var appending = false        // append vs replace on next scan
    @State private var dragItem: Int?           // drag-to-reorder source
    @State private var doOCR = false
    @State private var running = false
    @State private var stage = ""
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?

    var body: some View {
        NavStack {
            Group {
                if running { progress }
                else if let output { resultView(output) }
                else if images.isEmpty { Color(.systemBackground) }
                else { review }
            }
            .navigationTitle("Scan to PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .fullScreenCover(isPresented: $showScanner) {
                DocScanner(onScan: { imgs in
                                if appending { images += imgs } else { images = imgs }
                                appending = false; showScanner = false
                                if images.isEmpty { dismiss() } },
                           onCancel: { appending = false; showScanner = false; if images.isEmpty { dismiss() } })
                    .ignoresSafeArea()
            }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    private var review: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(images.count) page\(images.count == 1 ? "" : "s")").font(.app(13)).foregroundStyle(.secondary)
                Spacer()
                Text("Drag to reorder").font(.app(12)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18).padding(.top, 6)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 12) {
                    ForEach(images.indices, id: \.self) { i in pageThumb(i) }
                    addTile
                }.padding(16)
            }
            Divider()
            VStack(spacing: 12) {
                Toggle(isOn: $doOCR) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Make searchable (OCR)").font(.app(15, weight: .semibold))
                        Text("Adds a selectable text layer.").font(.app(12)).foregroundStyle(.secondary)
                    }
                }.tint(scanRed)
                Button { build() } label: {
                    HStack(spacing: 8) { PhIcon(PH.filePlus, size: 17); Text("Create PDF (\(images.count))") }
                        .font(.app(16, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(images.isEmpty ? Color(.systemGray3) : scanRed, in: RoundedRectangle(cornerRadius: 14))
                }.disabled(images.isEmpty)
                if let errorText { Text(errorText).font(.app(12)).foregroundStyle(.red) }
            }.padding(16)
        }
    }

    private func pageThumb(_ i: Int) -> some View {
        Image(uiImage: images[i]).resizable().scaledToFit()
            .frame(height: 150).frame(maxWidth: .infinity)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.systemGray4), lineWidth: 0.5))
            .overlay(alignment: .topLeading) {
                Text("\(i + 1)").font(.app(11, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22).background(.black.opacity(0.55), in: Circle()).padding(5)
            }
            .overlay(alignment: .topTrailing) {
                Button { withAnimation { _ = images.remove(at: i) } } label: {
                    PhIcon(PH.xCircle, size: 22)
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.5))
                }.padding(4)
            }
            .opacity(dragItem == i ? 0.35 : 1)
            .onDrag { dragItem = i; return NSItemProvider(object: "\(i)" as NSString) }
            .onDrop(of: [.text], isTargeted: nil) { _ in
                if let from = dragItem, from != i {
                    withAnimation { images.move(fromOffsets: IndexSet(integer: from), toOffset: i > from ? i + 1 : i) }
                }
                dragItem = nil; return true
            }
    }

    private var addTile: some View {
        Button { appending = true; showScanner = true } label: {
            VStack(spacing: 8) {
                PhIcon(PH.plus, size: 26)
                Text("Add Pages").font(.app(12, weight: .medium))
            }
            .foregroundStyle(scanRed)
            .frame(maxWidth: .infinity).frame(height: 150)
            .background(scanRed.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(scanRed.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
        }.buttonStyle(.plain)
    }

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4)
            Text(stage.isEmpty ? "Building…" : stage).foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        ResultView(
            url: url,
            title: "Scanned!",
            onOpenInEditor: { if let f = library.importFile(from: url) { onOpen(f) } },
            onAddToLibrary: { _ = library.importFile(from: url); dismiss() }
        )
    }

    private func build() {
        guard !images.isEmpty else { return }
        running = true; errorText = nil; stage = "Creating PDF…"
        ToolService.imagesToPDF(images, pageW: 0, pageH: 0, margin: 0, fill: true) { res in
            switch res {
            case .failure(let e): running = false; errorText = e.localizedDescription
            case .success(let pdf):
                if doOCR {
                    stage = "Recognising text…"
                    ToolService.ocr(pdf, language: "eng", resolution: 200) { ocrRes in
                        running = false
                        switch ocrRes { case .success(let u): output = u
                                        case .failure: output = pdf }   // fall back to non-OCR PDF
                    }
                } else { running = false; output = pdf }
            }
        }
    }
}

// MARK: - Apple document scanner

struct DocScanner: UIViewControllerRepresentable {
    let onScan: ([UIImage]) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: VNDocumentCameraViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan, onCancel: onCancel) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onScan: ([UIImage]) -> Void
        let onCancel: () -> Void
        init(onScan: @escaping ([UIImage]) -> Void, onCancel: @escaping () -> Void) {
            self.onScan = onScan; self.onCancel = onCancel
        }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFinishWith scan: VNDocumentCameraScan) {
            var imgs: [UIImage] = []
            for i in 0..<scan.pageCount { imgs.append(scan.imageOfPage(at: i)) }
            onScan(imgs)
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { onCancel() }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { onCancel() }
    }
}
