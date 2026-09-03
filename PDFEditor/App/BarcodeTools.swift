//
//  BarcodeTools.swift
//  QR / Barcode — generate (CoreImage) → save as PDF or share, and scan
//  (AVFoundation metadata) → decode + copy / open. All native iOS (no MuPDF
//  barcode build needed).
//

import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import AVFoundation

private let bcRed = Color(red: 0.85, green: 0.13, blue: 0.13)

enum BarcodeType: String, CaseIterable, Identifiable {
    case qr = "QR Code", code128 = "Barcode (128)", pdf417 = "PDF417", aztec = "Aztec"
    var id: String { rawValue }
}

func makeBarcode(_ text: String, type: BarcodeType) -> UIImage? {
    let data = Data(text.utf8)
    let img: CIImage?
    switch type {
    case .qr:      let f = CIFilter.qrCodeGenerator();      f.message = data; f.correctionLevel = "M"; img = f.outputImage
    case .code128: let f = CIFilter.code128BarcodeGenerator(); f.message = data; img = f.outputImage
    case .pdf417:  let f = CIFilter.pdf417BarcodeGenerator();  f.message = data; img = f.outputImage
    case .aztec:   let f = CIFilter.aztecCodeGenerator();      f.message = data; img = f.outputImage
    }
    guard let out = img else { return nil }
    let scaled = out.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
    let ctx = CIContext()
    guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
    return UIImage(cgImage: cg)
}

// MARK: - Generate

struct BarcodeGenView: View {
    let onOpen: (PDFFile) -> Void
    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var type: BarcodeType = .qr
    @State private var running = false
    @State private var output: URL?
    @State private var shareImage: ImgItem?
    @State private var errorText: String?
    @State private var shareURL: URL?

    struct ImgItem: Identifiable { let id = UUID(); let image: UIImage }

    private var image: UIImage? { text.isEmpty ? nil : makeBarcode(text, type: type) }

    var body: some View {
        NavStack {
            Group {
                if running { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if let output { resultView(output) }
                else { editor }
            }
            .reviewOnSuccess(output != nil)
            .navigationTitle("QR / Barcode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
            .sheet(item: $shareImage) { ShareSheet(items: [$0.image]) }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(.systemGroupedBackground)
                if let image {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                        .frame(maxWidth: 260, maxHeight: 260).padding(20)
                        .background(.white, in: RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                } else {
                    VStack(spacing: 10) { PhIcon(PH.grid, size: 44).foregroundStyle(.secondary)
                        Text("Enter text to generate").font(.app(14)).foregroundStyle(.secondary) }
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            Form {
                Section("Content") {
                    if #available(iOS 16.0, *) {
                        TextField("Text or URL", text: $text, axis: .vertical).lineLimit(1...3)
                    } else {
                        TextField("Text or URL", text: $text)   // single-line on iOS 15 (no growing axis)
                    }
                    Picker("Type", selection: $type) { ForEach(BarcodeType.allCases) { Text($0.rawValue).tag($0) } }
                }
                Section {
                    Button { savePDF() } label: { Text("Save as PDF").frame(maxWidth: .infinity).font(.app(16, weight: .semibold)) }
                        .disabled(image == nil).listRowBackground(image == nil ? Color.gray : bcRed).foregroundStyle(.white)
                    Button { if let image { shareImage = ImgItem(image: image) } } label: { Text("Share Image").frame(maxWidth: .infinity).font(.app(16, weight: .semibold)) }
                        .disabled(image == nil)
                }
                if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            }
            .frame(height: 280)
        }
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack { Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                     PhIcon(PH.grid, size: 32).foregroundStyle(.green) }
            Text("Saved!").font(.app(22, weight: .bold))
            VStack(spacing: 12) {
                Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", bcRed) }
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

    private func savePDF() {
        guard let image else { return }
        running = true; errorText = nil
        // Centre the barcode on an A4 page (margin via fit).
        ToolService.imagesToPDF([image], pageW: 595, pageH: 842, margin: 150, fill: false) { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
    }
}

// MARK: - Scan

struct BarcodeScanView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = BarcodeScanModel()
    @State private var authorized: Bool?
    @State private var copied = false

    var body: some View {
        NavStack {
            ZStack {
                Color.black.ignoresSafeArea()
                switch authorized {
                case .some(true):
                    BarcodeCamera(model: model).ignoresSafeArea()
                    VStack {
                        Spacer()
                        RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.8), lineWidth: 3)
                            .frame(width: 230, height: 230)
                        Spacer()
                        if let r = model.result { resultCard(r) }
                        else { Text("Point at a QR or barcode").font(.app(15, weight: .semibold))
                            .foregroundStyle(.white).padding(.bottom, 40) }
                    }
                case .some(false):
                    VStack(spacing: 12) { PhIcon(PH.camera, size: 44).foregroundStyle(.white)
                        Text("Camera access needed").font(.app(16, weight: .bold)).foregroundStyle(.white) }
                case nil: ProgressView().tint(.white)
                }
            }
            .navigationTitle("Scan").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) }.tint(.white) } }
            .onAppear(perform: requestAccess)
        }
    }

    private func resultCard(_ r: String) -> some View {
        VStack(spacing: 12) {
            Text(r).font(.app(15, weight: .medium)).foregroundStyle(.white).lineLimit(3)
                .multilineTextAlignment(.center).padding(.horizontal)
            HStack(spacing: 12) {
                Button { UIPasteboard.general.string = r; copied = true } label: {
                    label(copied ? "Copied" : "Copy", PH.copy) }
                if let url = URL(string: r), r.lowercased().hasPrefix("http") {
                    Button { UIApplication.shared.open(url) } label: { label("Open", PH.share) }
                }
                Button { model.result = nil; copied = false; model.resume() } label: { label("Rescan", PH.camera) }
            }
        }.padding(18).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
            .padding(.bottom, 36).padding(.horizontal, 20)
    }

    private func label(_ t: String, _ g: String) -> some View {
        HStack(spacing: 6) { PhIcon(g, size: 15); Text(t).font(.app(14, weight: .semibold)) }
            .foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 9)
            .background(.white.opacity(0.2), in: Capsule())
    }

    private func requestAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: authorized = true
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { authorized = ok } }
        default: authorized = false
        }
    }
}

final class BarcodeScanModel: ObservableObject {
    @Published var result: String?
    var paused = false
    func found(_ s: String) { if !paused && result == nil { result = s; paused = true } }
    func resume() { paused = false }
}

struct BarcodeCamera: UIViewRepresentable {
    @ObservedObject var model: BarcodeScanModel
    func makeUIView(context: Context) -> CameraPreviewUIView {
        let v = CameraPreviewUIView(); v.previewLayer.videoGravity = .resizeAspectFill
        context.coordinator.start(on: v); return v
    }
    func updateUIView(_ uiView: CameraPreviewUIView, context: Context) {}
    func makeCoordinator() -> Coord { Coord(model: model) }
    static func dismantleUIView(_ uiView: CameraPreviewUIView, coordinator: Coord) { coordinator.stop() }

    final class Coord: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let model: BarcodeScanModel
        let session = AVCaptureSession()
        let queue = DispatchQueue(label: "barcode.scan")
        init(model: BarcodeScanModel) { self.model = model }

        func start(on view: CameraPreviewUIView) {
            view.previewLayer.session = session
            queue.async { [weak self] in self?.configure() }
        }
        private func configure() {
            session.beginConfiguration()
            guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) else {
                session.commitConfiguration(); return }
            session.addInput(input)
            let out = AVCaptureMetadataOutput()
            if session.canAddOutput(out) { session.addOutput(out) }
            out.setMetadataObjectsDelegate(self, queue: queue)
            out.metadataObjectTypes = [.qr, .code128, .pdf417, .aztec, .ean13, .ean8,
                                       .code39, .code93, .upce, .dataMatrix, .itf14]
            session.commitConfiguration()
            session.startRunning()
        }
        func stop() { queue.async { [weak self] in if self?.session.isRunning == true { self?.session.stopRunning() } } }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objs: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard let obj = objs.first as? AVMetadataMachineReadableCodeObject, let s = obj.stringValue else { return }
            DispatchQueue.main.async { self.model.found(s) }
        }
    }
}
