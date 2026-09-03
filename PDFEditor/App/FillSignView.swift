//
//  FillSignView.swift
//  Fill & Sign — create a signature (draw / type / photo), then place, drag and
//  resize it on the page, plus add text, today's date and ✓ / ✗ marks. Everything
//  is rendered to a transparent PNG and flattened into the PDF (WYSIWYG).
//

import SwiftUI
import PencilKit
import PhotosUI

private let fsRed = Color(red: 0.85, green: 0.13, blue: 0.13)

// MARK: - Model

struct SignElement: Identifiable {
    let id = UUID()
    var page: Int
    var rect: CGRect          // top-left page-point space
    var image: UIImage
}

// MARK: - Main view

struct FillSignView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var elements: [SignElement] = []
    @State private var selected: UUID?
    @State private var page = 0
    @State private var pageCount = 0
    @State private var pageImage: UIImage?
    @State private var loadFailed = false
    @State private var pageSize = CGSize(width: 612, height: 792)

    @State private var showSignature = false
    @State private var textPrompt = false
    @State private var pendingText = ""
    @State private var showPhoto = false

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
            .navigationTitle("Fill & Sign")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { apply() } label: { HStack(spacing: 5) { PhIcon(PH.check, size: 15); Text("Apply").font(.app(16, weight: .bold)) }.foregroundStyle(fsRed) }
                        .disabled(elements.isEmpty)
                }
            }
            .reviewOnSuccess(output != nil)
            .onAppear {
                if pageCount == 0 { pageCount = ToolService.pageCount(input) }
                if pageImage == nil { renderPage() }
            }
            .sheet(isPresented: $showSignature) {
                SignaturePadView { img in addElement(img, widthFraction: 0.38) }
            }
            .sheet(isPresented: $showPhoto) {
                MultiImagePicker { imgs in if let i = imgs.first { addElement(i, widthFraction: 0.4) } }.ignoresSafeArea()
            }
            .appSheet(isPresented: $textPrompt) {
                VStack(spacing: 14) {
                    SheetHeader(title: "Add text")
                    SheetTextField(placeholder: "Type text", text: $pendingText)
                    HStack(spacing: 10) {
                        SheetSecondaryButton(title: "Cancel") { textPrompt = false; pendingText = "" }
                        SheetPrimaryButton(title: "Add") {
                            textPrompt = false
                            if let img = Self.textImage(pendingText, size: 30) { addElement(img, widthFraction: 0.4, keepAspect: true) }
                            pendingText = ""
                        }
                    }
                }
            }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    // MARK: editor

    private var editor: some View {
        VStack(spacing: 0) {
            pageArea.frame(maxHeight: .infinity)
            Divider()
            toolbar
        }
        .background(Color(.systemGroupedBackground))
    }

    private var pageArea: some View {
        GeometryReader { geo in
            let avail = CGSize(width: geo.size.width - 24, height: geo.size.height - 24)
            let scale = min(avail.width / max(pageSize.width, 1), avail.height / max(pageSize.height, 1))
            let dispW = pageSize.width * scale, dispH = pageSize.height * scale
            ZStack {
                if let pageImage {
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: pageImage).resizable().frame(width: dispW, height: dispH)
                            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(.systemGray4), lineWidth: 0.5))
                            .onTapGesture { selected = nil }
                        ForEach($elements) { $el in
                            if el.page == page {
                                ElementView(el: $el, scale: scale,
                                            selected: selected == el.id,
                                            onSelect: { selected = el.id },
                                            onDelete: { elements.removeAll { $0.id == el.id }; selected = nil })
                            }
                        }
                    }
                    .frame(width: dispW, height: dispH)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
                } else if loadFailed {
                    // A corrupt/unopenable PDF must not spin forever — say so.
                    VStack(spacing: 10) {
                        PhIcon(PH.xCircle, size: 38).foregroundStyle(.secondary)
                        Text("Can't open this file").font(.app(15, weight: .semibold))
                        Text("It may be damaged or password-protected.")
                            .font(.app(12)).foregroundStyle(.secondary)
                    }
                } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var toolbar: some View {
        VStack(spacing: 10) {
            if pageCount > 1 {
                HStack(spacing: 18) {
                    Button { step(-1) } label: { PhIcon(PH.caretLeft, size: 16) }.disabled(page == 0)
                    Text("Page \(page + 1) of \(pageCount)").font(.app(13, weight: .semibold)).monospacedDigit()
                    Button { step(1) } label: { PhIcon(PH.caretRight, size: 16) }.disabled(page >= pageCount - 1)
                }.foregroundStyle(.primary).padding(.top, 8)
            }
            HStack(spacing: 12) {
                tool(PH.sign, "Signature") { showSignature = true }
                tool(PH.textT, "Text") { pendingText = ""; textPrompt = true }
                tool(PH.note, "Date") { if let i = Self.textImage(Self.todayString(), size: 26) { addElement(i, widthFraction: 0.34, keepAspect: true) } }
                tool(PH.bold, "Check") { if let i = Self.textImage("✓", size: 60, color: .systemGreen) { addElement(i, widthFraction: 0.1, keepAspect: true) } }
                tool(PH.image, "Photo") { showPhoto = true }
            }
            .padding(.horizontal, 12).padding(.bottom, 12).padding(.top, pageCount > 1 ? 0 : 12)
            if let errorText { Text(errorText).font(.app(12)).foregroundStyle(.red) }
        }
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func tool(_ glyph: String, _ title: String, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            VStack(spacing: 5) {
                PhIcon(glyph, size: 22).foregroundStyle(fsRed)
                    .frame(width: 52, height: 44).background(fsRed.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                Text(title).font(.app(11)).foregroundStyle(.primary)
            }
        }
        .buttonStyle(.plain)                 // stop the default blue accent tinting the labels
        .frame(maxWidth: .infinity)
    }

    // MARK: progress / result

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Applying…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack { Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                     PhIcon(PH.sign, size: 36).foregroundStyle(.green) }
            Text("Signed!").font(.app(22, weight: .bold))
            VStack(spacing: 12) {
                Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", fsRed) }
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
        page = p; selected = nil; renderPage()
    }

    private func renderPage() {
        let idx = page
        ToolService.queue.async {
            guard let doc = MuDocument(path: input.path), doc.pageCount > 0 else {
                DispatchQueue.main.async { loadFailed = true }
                return
            }
            let i = min(max(idx, 0), doc.pageCount - 1)
            let size = doc.size(ofPage: i)
            let scale = size.width > 0 ? 1100 / size.width : 1
            let img = doc.renderPage(i, scale: scale)
            DispatchQueue.main.async {
                if idx == page { pageImage = img; pageSize = size; if img == nil { loadFailed = true } }
            }
        }
    }

    /// Add an element centred on the current page, sized to a fraction of page width.
    private func addElement(_ img: UIImage, widthFraction: CGFloat, keepAspect: Bool = true) {
        let w = pageSize.width * widthFraction
        let ar = img.size.height / max(img.size.width, 1)
        let h = keepAspect ? w * ar : w * 0.4
        let rect = CGRect(x: (pageSize.width - w) / 2, y: (pageSize.height - h) / 2, width: w, height: h)
        let el = SignElement(page: page, rect: rect, image: img)
        elements.append(el); selected = el.id
    }

    private func apply() {
        guard !elements.isEmpty else { return }
        running = true; errorText = nil
        let stamps = elements.map { ToolService.PlacedStamp(page: $0.page, rect: $0.rect, image: $0.image) }
        ToolService.fillSign(input, stamps: stamps) { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
    }

    // MARK: helpers

    static func todayString() -> String {
        let f = DateFormatter(); f.dateStyle = .medium; return f.string(from: Date())
    }

    /// Render text to a transparent-background image (for typed text / date / checks).
    static func textImage(_ text: String, size: CGFloat, color: UIColor = .black) -> UIImage? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let font = UIFont(name: "SnellRoundhand-Bold", size: size) ?? UIFont.systemFont(ofSize: size, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let s = (t as NSString).size(withAttributes: attrs)
        let pad: CGFloat = 8
        let fmt = UIGraphicsImageRendererFormat.default(); fmt.opaque = false; fmt.scale = 3
        let r = UIGraphicsImageRenderer(size: CGSize(width: ceil(s.width) + pad * 2, height: ceil(s.height) + pad * 2), format: fmt)
        return r.image { _ in (t as NSString).draw(at: CGPoint(x: pad, y: pad), withAttributes: attrs) }
    }
}

// MARK: - Draggable / resizable element overlay

private struct ElementView: View {
    @Binding var el: SignElement
    let scale: CGFloat
    let selected: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void
    @State private var startRect: CGRect?

    var body: some View {
        let w = el.rect.width * scale, h = el.rect.height * scale
        let cx = (el.rect.minX + el.rect.width / 2) * scale
        let cy = (el.rect.minY + el.rect.height / 2) * scale
        Image(uiImage: el.image).resizable()
            .frame(width: max(w, 8), height: max(h, 8))
            .overlay {
                if selected {
                    Rectangle().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundColor(.blue)
                }
            }
            .overlay(alignment: .topLeading) { if selected { deleteHandle.offset(x: -11, y: -11) } }
            .overlay(alignment: .bottomTrailing) { if selected { resizeHandle.offset(x: 11, y: 11) } }
            .position(x: cx, y: cy)
            .gesture(moveGesture)
            .onTapGesture { onSelect() }
    }

    private var moveGesture: some Gesture {
        DragGesture()
            .onChanged { v in
                if startRect == nil { startRect = el.rect; onSelect() }
                guard let s = startRect else { return }
                el.rect.origin = CGPoint(x: s.minX + v.translation.width / scale,
                                         y: s.minY + v.translation.height / scale)
            }
            .onEnded { _ in startRect = nil }
    }

    private var resizeHandle: some View {
        Circle().fill(.white).frame(width: 22, height: 22)
            .overlay(Circle().stroke(.blue, lineWidth: 2))
            .overlay(PhIcon(PH.caretRight, size: 9).foregroundStyle(.blue).rotationEffect(.degrees(45)))
            .gesture(
                DragGesture()
                    .onChanged { v in
                        if startRect == nil { startRect = el.rect; onSelect() }
                        guard let s = startRect else { return }
                        let newW = max(24, s.width + v.translation.width / scale)
                        let ar = s.height / max(s.width, 1)
                        el.rect.size = CGSize(width: newW, height: newW * ar)
                    }
                    .onEnded { _ in startRect = nil }
            )
    }

    private var deleteHandle: some View {
        Button(action: onDelete) {
            Circle().fill(.red).frame(width: 22, height: 22)
                .overlay(PhIcon(PH.minus, size: 12).foregroundStyle(.white))
        }
    }
}

// MARK: - Signature pad (draw / type / photo)

struct SignaturePadView: View {
    let onDone: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var mode = 0          // 0 draw, 1 type
    @State private var canvas = PKCanvasView()
    @State private var typed = ""
    @State private var hasDrawing = false   // updated live via the canvas delegate

    var body: some View {
        NavStack {
            VStack(spacing: 0) {
                Picker("", selection: $mode) { Text("Draw").tag(0); Text("Type").tag(1) }
                    .pickerStyle(.segmented).padding()

                if mode == 0 {
                    PencilPad(canvas: canvas) { hasDrawing = $0 }
                        .background(Color(.secondarySystemBackground))
                        .overlay(alignment: .bottom) {
                            Text("Sign above").font(.app(13)).foregroundStyle(.secondary).padding(.bottom, 8)
                        }
                } else {
                    VStack(spacing: 18) {
                        TextField("Type your name", text: $typed)
                            .font(.custom("SnellRoundhand-Bold", size: 34))
                            .multilineTextAlignment(.center)
                            .padding().background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal)
                        Spacer()
                    }.padding(.top, 30)
                }
            }
            .navigationTitle("Signature").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Clear") {
                        if mode == 0 { canvas.drawing = PKDrawing(); hasDrawing = false } else { typed = "" }
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button { done() } label: {
                        Text("Use Signature").font(.app(16, weight: .semibold)).frame(maxWidth: .infinity)
                    }.disabled(mode == 0 ? !hasDrawing : typed.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func done() {
        if mode == 0 {
            let b = canvas.drawing.bounds
            guard !b.isEmpty else { return }
            let img = canvas.drawing.image(from: b, scale: 3)   // transparent background
            onDone(img); dismiss()
        } else if let img = FillSignView.textImage(typed, size: 60) {
            onDone(img); dismiss()
        }
    }
}

private struct PencilPad: UIViewRepresentable {
    let canvas: PKCanvasView
    var onChange: (Bool) -> Void = { _ in }
    func makeUIView(context: Context) -> PKCanvasView {
        canvas.drawingPolicy = .anyInput
        canvas.tool = PKInkingTool(.pen, color: .black, width: 5)
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.delegate = context.coordinator
        return canvas
    }
    func updateUIView(_ uiView: PKCanvasView, context: Context) {
        context.coordinator.onChange = onChange
    }
    func makeCoordinator() -> Coordinator { Coordinator(onChange) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var onChange: (Bool) -> Void
        init(_ onChange: @escaping (Bool) -> Void) { self.onChange = onChange }
        func canvasViewDrawingDidChange(_ cv: PKCanvasView) {
            onChange(!cv.drawing.strokes.isEmpty)
        }
    }
}

// MARK: - Saved-signature history + picker panel

/// Persists drawn/typed signatures so they can be reused across documents and
/// launches. Stored as transparent PNGs under Documents/signatures.
final class SignatureStore: ObservableObject {
    struct Item: Identifiable { let id: String; let url: URL; let image: UIImage }
    @Published private(set) var items: [Item] = []

    private var dir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("signatures", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    init() { reload() }

    func reload() {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        items = urls.filter { $0.pathExtension == "png" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return da > db
            }
            .compactMap { url in UIImage(contentsOfFile: url.path).map { Item(id: url.lastPathComponent, url: url, image: $0) } }
    }

    func add(_ image: UIImage) {
        guard let data = image.pngData() else { return }
        try? data.write(to: dir.appendingPathComponent("\(UUID().uuidString).png"))
        reload()
        if items.count > 20 {                       // keep only the 20 most recent
            for old in items.dropFirst(20) { try? FileManager.default.removeItem(at: old.url) }
            reload()
        }
    }

    func delete(_ item: Item) { try? FileManager.default.removeItem(at: item.url); reload() }
}

/// The "full" sign panel (full-screen): reuse a saved signature from history, or
/// create a new one. History keeps the 20 most recent, newest first.
struct SignaturePanel: View {
    @ObservedObject var store: SignatureStore
    let onPick: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showPad = false

    private let cols = [GridItem(.adaptive(minimum: 150), spacing: 12)]
    private let red = Color(red: 0.85, green: 0.13, blue: 0.13)

    var body: some View {
        NavStack {
            VStack(spacing: 0) {
                if store.items.isEmpty {
                    VStack(spacing: 10) {
                        PhIcon(PH.sign, size: 52).foregroundStyle(.secondary)
                        Text("No saved signatures").font(.app(17, weight: .semibold))
                        Text("Create one below — it's saved here to reuse.")
                            .font(.app(13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 40)
                } else {
                    ScrollView {
                        LazyVGrid(columns: cols, spacing: 12) {
                            ForEach(store.items) { item in
                                Button { onPick(item.image); dismiss() } label: {
                                    // White card so the black-ink signature is always
                                    // visible (a dark card hid it in dark mode).
                                    Image(uiImage: item.image).resizable().scaledToFit()
                                        .frame(height: 78).frame(maxWidth: .infinity).padding(12)
                                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.systemGray4), lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) { store.delete(item) } label: { Label("Delete", systemImage: "trash") }
                                }
                            }
                        }
                        .padding(16)
                    }
                }

                Divider()
                Button { showPad = true } label: {
                    HStack(spacing: 8) {
                        PhIcon(PH.sign, size: 18)
                        Text("Create New Signature").font(.app(16, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 15)
                    .foregroundStyle(.white)
                    .background(red, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain).padding(16)
            }
            .navigationTitle("Signatures").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { dismiss() } } }
            .fullScreenCover(isPresented: $showPad) {
                SignaturePadView { img in store.add(img); onPick(img); dismiss() }
            }
        }
    }
}

// MARK: - Stamp module (templates · custom · render & apply)

extension UIColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

/// A stamp definition (text + colour + border style). Rendered to an image and
/// placed as a movable annotation. Custom stamps persist; templates are built-in.
struct StampSpec: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var text: String                       // center / main text
    var colorHex: String
    var style: Style = .boxed              // rectangular border style
    var shape: Shape = .rect
    var topText: String = ""               // curved top text (round seal)
    var bottomText: String = ""            // curved bottom text (round seal)
    enum Style: String, Codable, CaseIterable, Identifiable {
        case boxed, rounded, text
        var id: String { rawValue }
        var label: String {
            switch self { case .boxed: return "Box"; case .rounded: return "Rounded"; case .text: return "Text only" }
        }
    }
    enum Shape: String, Codable, CaseIterable, Identifiable {
        case rect, circle, postage
        var id: String { rawValue }
        var label: String {
            switch self { case .rect: return "Rectangle"; case .circle: return "Round seal"; case .postage: return "Postage" }
        }
    }
}

enum StampRenderer {
    /// Renders a stamp to a transparent, high-resolution image — a rectangular
    /// label, or a round seal with curved text + concentric rings.
    static func image(for spec: StampSpec) -> UIImage {
        switch spec.shape {
        case .circle:  return circular(spec)
        case .postage: return postage(spec)
        case .rect:    return rectangular(spec)
        }
    }

    /// A postage stamp: white body with a perforated (scalloped) edge, an inner
    /// frame, a big center label and optional small top/bottom lines.
    private static func postage(_ spec: StampSpec) -> UIImage {
        let color = UIColor(hex: spec.colorHex) ?? .systemRed
        let center = (spec.text.isEmpty ? "STAMP" : spec.text).uppercased() as NSString
        let small = UIFont.systemFont(ofSize: 22, weight: .semibold)
        let perf: CGFloat = 12
        let framePad = perf + 16
        let centerProbe = UIFont.systemFont(ofSize: 56, weight: .heavy)
        let cs = center.size(withAttributes: [.font: centerProbe])
        let smallH = small.lineHeight
        let extra = (spec.topText.isEmpty ? 0 : smallH + 10) + (spec.bottomText.isEmpty ? 0 : smallH + 10)
        let W = max(cs.width + framePad * 2 + 28, 250)
        let H = cs.height + framePad * 2 + extra + 24
        let size = CGSize(width: W, height: H)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            UIColor.white.setFill()
            UIBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
            color.setStroke()
            let frame = CGRect(origin: .zero, size: size).insetBy(dx: framePad, dy: framePad)
            let fp = UIBezierPath(rect: frame); fp.lineWidth = 3; fp.stroke()

            let bigFont = fitFont(center as String, maxWidth: frame.width - 16, weight: .heavy, start: 56)
            let bigAttrs: [NSAttributedString.Key: Any] = [.font: bigFont, .foregroundColor: color]
            let bs = center.size(withAttributes: bigAttrs)
            center.draw(at: CGPoint(x: size.width / 2 - bs.width / 2, y: size.height / 2 - bs.height / 2), withAttributes: bigAttrs)
            let smAttrs: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: color]
            if !spec.topText.isEmpty {
                let t = spec.topText.uppercased() as NSString
                let s = t.size(withAttributes: smAttrs)
                t.draw(at: CGPoint(x: size.width / 2 - s.width / 2, y: frame.minY + 8), withAttributes: smAttrs)
            }
            if !spec.bottomText.isEmpty {
                let t = spec.bottomText.uppercased() as NSString
                let s = t.size(withAttributes: smAttrs)
                t.draw(at: CGPoint(x: size.width / 2 - s.width / 2, y: frame.maxY - 8 - s.height), withAttributes: smAttrs)
            }

            // Punch perforations (transparent half-circles) around all four edges.
            c.setBlendMode(.clear)
            UIColor.black.setFill()
            let step = perf * 1.9
            var x = perf
            while x < W {
                UIBezierPath(ovalIn: CGRect(x: x - perf, y: -perf, width: perf * 2, height: perf * 2)).fill()
                UIBezierPath(ovalIn: CGRect(x: x - perf, y: H - perf, width: perf * 2, height: perf * 2)).fill()
                x += step
            }
            var y = perf
            while y < H {
                UIBezierPath(ovalIn: CGRect(x: -perf, y: y - perf, width: perf * 2, height: perf * 2)).fill()
                UIBezierPath(ovalIn: CGRect(x: W - perf, y: y - perf, width: perf * 2, height: perf * 2)).fill()
                y += step
            }
            c.setBlendMode(.normal)
        }
    }

    private static func rectangular(_ spec: StampSpec) -> UIImage {
        let color = UIColor(hex: spec.colorHex) ?? .systemRed
        let text = (spec.text.isEmpty ? "STAMP" : spec.text).uppercased()
        let font = UIFont.systemFont(ofSize: 64, weight: .heavy)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let ts = (text as NSString).size(withAttributes: attrs)
        let padH: CGFloat = 36, padV: CGFloat = 20, border: CGFloat = 6
        let size = CGSize(width: ceil(ts.width) + padH * 2 + border * 2,
                          height: ceil(ts.height) + padV * 2 + border * 2)
        return UIGraphicsImageRenderer(size: size).image { _ in
            if spec.style != .text {
                let box = CGRect(origin: .zero, size: size).insetBy(dx: border / 2, dy: border / 2)
                let path = UIBezierPath(roundedRect: box, cornerRadius: spec.style == .rounded ? 16 : 4)
                path.lineWidth = border
                color.setStroke()
                path.stroke()
            }
            (text as NSString).draw(at: CGPoint(x: (size.width - ts.width) / 2,
                                                y: (size.height - ts.height) / 2),
                                    withAttributes: attrs)
        }
    }

    private static func circular(_ spec: StampSpec) -> UIImage {
        let color = UIColor(hex: spec.colorHex) ?? .systemRed
        let S: CGFloat = 460
        return UIGraphicsImageRenderer(size: CGSize(width: S, height: S)).image { ctx in
            let c = ctx.cgContext
            let center = CGPoint(x: S / 2, y: S / 2)
            let outerR = S / 2 - 16
            let innerR = outerR - 36
            color.setStroke()
            c.setLineWidth(8);   c.strokeEllipse(in: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2))
            c.setLineWidth(2.5); c.strokeEllipse(in: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2))

            let bandR = (outerR + innerR) / 2
            let arcFont = UIFont.systemFont(ofSize: 32, weight: .bold)
            if !spec.topText.isEmpty    { drawArc(spec.topText.uppercased(),    c, center, bandR, arcFont, color, top: true) }
            if !spec.bottomText.isEmpty { drawArc(spec.bottomText.uppercased(), c, center, bandR, arcFont, color, top: false) }

            // Side stars separating the two arcs (3 and 9 o'clock).
            let star = "★" as NSString
            let starAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 24), .foregroundColor: color]
            let ssz = star.size(withAttributes: starAttrs)
            for ang in [CGFloat(0), CGFloat.pi] {
                star.draw(at: CGPoint(x: center.x + bandR * cos(ang) - ssz.width / 2,
                                      y: center.y + bandR * sin(ang) - ssz.height / 2), withAttributes: starAttrs)
            }

            // Center label, shrunk to fit, with divider lines above and below.
            let centerText = (spec.text.isEmpty ? "STAMP" : spec.text).uppercased() as NSString
            let cFont = fitFont(centerText as String, maxWidth: innerR * 1.7, weight: .heavy, start: 56)
            let cAttrs: [NSAttributedString.Key: Any] = [.font: cFont, .foregroundColor: color]
            let cs = centerText.size(withAttributes: cAttrs)
            centerText.draw(at: CGPoint(x: center.x - cs.width / 2, y: center.y - cs.height / 2), withAttributes: cAttrs)
            c.setLineWidth(2.5)
            let half = min(max(cs.width, innerR) * 0.55, innerR * 0.92)
            for dy in [-(cs.height / 2 + 14), cs.height / 2 + 14] {
                c.move(to: CGPoint(x: center.x - half, y: center.y + dy))
                c.addLine(to: CGPoint(x: center.x + half, y: center.y + dy))
            }
            c.strokePath()
        }
    }

    /// Draws `text` along a circular arc (top arc reads left→right across the top;
    /// bottom arc reads left→right across the bottom, glyphs flipped to stay upright).
    private static func drawArc(_ text: String, _ ctx: CGContext, _ center: CGPoint,
                                _ radius: CGFloat, _ font: UIFont, _ color: UIColor, top: Bool) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let chars = text.map { String($0) }
        let sizes = chars.map { ($0 as NSString).size(withAttributes: attrs) }
        let track = font.pointSize * 0.16
        let totalLen = sizes.reduce(0) { $0 + $1.width } + track * CGFloat(max(chars.count - 1, 0))
        let dir: CGFloat = top ? 1 : -1
        var theta = (top ? -CGFloat.pi / 2 : CGFloat.pi / 2) - dir * (totalLen / radius) / 2
        for (i, ch) in chars.enumerated() {
            let sz = sizes[i]
            let charArc = sz.width / radius
            let a = theta + dir * charArc / 2
            let phi = a + (top ? CGFloat.pi / 2 : -CGFloat.pi / 2)
            ctx.saveGState()
            ctx.translateBy(x: center.x + radius * cos(a), y: center.y + radius * sin(a))
            ctx.rotate(by: phi)
            (ch as NSString).draw(at: CGPoint(x: -sz.width / 2, y: -sz.height / 2), withAttributes: attrs)
            ctx.restoreGState()
            theta += dir * (charArc + track / radius)
        }
    }

    private static func fitFont(_ text: String, maxWidth: CGFloat, weight: UIFont.Weight, start: CGFloat) -> UIFont {
        var size = start
        while size > 12 {
            let f = UIFont.systemFont(ofSize: size, weight: weight)
            if (text as NSString).size(withAttributes: [.font: f]).width <= maxWidth { return f }
            size -= 2
        }
        return UIFont.systemFont(ofSize: 12, weight: weight)
    }
}

/// Persists custom stamps (newest first, capped at 20) as JSON. Templates static.
final class StampStore: ObservableObject {
    @Published private(set) var custom: [StampSpec] = []

    static let templates: [StampSpec] = [
        .init(text: "ORIGINAL", colorHex: "111111", shape: .circle, topText: "BEST QUALITY",    bottomText: "100% GUARANTEED"),
        .init(text: "VERIFIED", colorHex: "3B6FE0", shape: .circle, topText: "OFFICIAL SEAL",   bottomText: "AUTHENTIC"),
        .init(text: "APPROVED", colorHex: "1E9E54", shape: .circle, topText: "QUALITY CONTROL", bottomText: "CERTIFIED"),
        .init(text: "PAID",     colorHex: "D72631", shape: .circle, topText: "RECEIVED",         bottomText: "WITH THANKS"),
        .init(text: "AIR MAIL", colorHex: "D72631", shape: .postage, topText: "PAR AVION", bottomText: "POSTAGE"),
        .init(text: "POSTAGE",  colorHex: "1E9E54", shape: .postage, topText: "",         bottomText: "PAID"),
        .init(text: "APPROVED",     colorHex: "1E9E54"),
        .init(text: "REJECTED",     colorHex: "D72631"),
        .init(text: "DRAFT",        colorHex: "3B6FE0"),
        .init(text: "CONFIDENTIAL", colorHex: "D72631"),
        .init(text: "FINAL",        colorHex: "1E9E54"),
        .init(text: "REVIEWED",     colorHex: "7C3AED"),
        .init(text: "URGENT",       colorHex: "EA580C"),
        .init(text: "PAID",         colorHex: "1E9E54"),
        .init(text: "VOID",         colorHex: "6B7280"),
        .init(text: "COPY",         colorHex: "6B7280"),
        .init(text: "COMPLETED",    colorHex: "1E9E54"),
        .init(text: "FOR REVIEW",   colorHex: "3B6FE0"),
    ]

    private var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("stamps.json")
    }

    init() { load() }

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([StampSpec].self, from: data) else { return }
        custom = list
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(custom) { try? data.write(to: fileURL) }
    }

    /// Adds a new stamp or updates an existing one (matched by id); newest first, max 20.
    func add(_ spec: StampSpec) {
        custom.removeAll { $0.id == spec.id }
        custom.insert(spec, at: 0)
        if custom.count > 20 { custom = Array(custom.prefix(20)) }
        persist()
    }

    func delete(_ spec: StampSpec) { custom.removeAll { $0.id == spec.id }; persist() }
}

/// Full-screen stamp picker: built-in templates + your saved custom stamps, with
/// create/edit. Tapping a stamp renders it and applies it to the page.
struct StampPanel: View {
    @ObservedObject var store: StampStore
    let onApply: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editing = StampSpec(text: "", colorHex: "D72631")
    @State private var editorIsCreate = false
    @State private var showEditor = false

    private let cols = [GridItem(.adaptive(minimum: 150), spacing: 12)]
    private let red = Color(red: 0.85, green: 0.13, blue: 0.13)

    var body: some View {
        NavStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if !store.custom.isEmpty { grid("My Stamps", store.custom, deletable: true) }
                        grid("Templates", StampStore.templates, deletable: false)
                    }.padding(16)
                }
                Divider()
                Button {
                    editing = StampSpec(text: "", colorHex: "D72631"); editorIsCreate = true; showEditor = true
                } label: {
                    HStack(spacing: 8) { PhIcon(PH.seal, size: 18); Text("Create Custom Stamp").font(.app(16, weight: .semibold)) }
                        .frame(maxWidth: .infinity).padding(.vertical, 15)
                        .foregroundStyle(.white).background(red, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain).padding(16)
            }
            .navigationTitle("Stamps").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { dismiss() } } }
            .fullScreenCover(isPresented: $showEditor) {
                StampEditor(spec: editing) { saved in
                    store.add(saved)
                    if editorIsCreate { onApply(StampRenderer.image(for: saved)); dismiss() }
                }
            }
        }
    }

    @ViewBuilder private func grid(_ title: String, _ specs: [StampSpec], deletable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.app(13, weight: .semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: cols, spacing: 12) {
                ForEach(specs) { spec in
                    let img = StampRenderer.image(for: spec)
                    Button { onApply(img); dismiss() } label: {
                        Image(uiImage: img).resizable().scaledToFit()
                            .frame(maxWidth: .infinity).frame(height: 90).padding(12)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.systemGray4), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if deletable {
                            Button { editing = spec; editorIsCreate = false; showEditor = true } label: { Label("Edit", systemImage: "pencil") }
                            Button(role: .destructive) { store.delete(spec) } label: { Label("Delete", systemImage: "trash") }
                        }
                    }
                }
            }
        }
    }
}

/// Create / edit a custom stamp: text, colour, border style — with a live preview.
struct StampEditor: View {
    @State var spec: StampSpec
    let onSave: (StampSpec) -> Void
    @Environment(\.dismiss) private var dismiss

    private let swatches: [(String, Color)] = [
        ("D72631", .red), ("1E9E54", .green), ("3B6FE0", .blue),
        ("EA580C", .orange), ("7C3AED", .purple), ("111111", .black), ("6B7280", .gray),
    ]

    var body: some View {
        NavStack {
            ScrollView {
                VStack(spacing: 18) {
                    Image(uiImage: StampRenderer.image(for: spec))
                        .resizable().scaledToFit().frame(height: spec.shape == .rect ? 84 : 150)
                        .frame(maxWidth: .infinity).padding(18)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(.systemGray4)))

                    Picker("Shape", selection: $spec.shape) {
                        ForEach(StampSpec.Shape.allCases) { Text($0.label).tag($0) }
                    }.pickerStyle(.segmented)

                    if spec.shape == .rect {
                        field("Stamp text", $spec.text)
                        Picker("Style", selection: $spec.style) {
                            ForEach(StampSpec.Style.allCases) { Text($0.label).tag($0) }
                        }.pickerStyle(.segmented)
                    } else {
                        let curved = spec.shape == .circle
                        field(curved ? "Top text (curved)" : "Top line", $spec.topText)
                        field("Center text", $spec.text)
                        field(curved ? "Bottom text (curved)" : "Bottom line", $spec.bottomText)
                    }

                    HStack(spacing: 14) {
                        ForEach(swatches, id: \.0) { hex, col in
                            Circle().fill(col).frame(width: 30, height: 30)
                                .overlay(Circle().stroke(Color.primary, lineWidth: spec.colorHex == hex ? 3 : 0))
                                .onTapGesture { spec.colorHex = hex }
                        }
                    }.padding(.top, 4)
                }.padding(20)
            }
            .navigationTitle("Custom Stamp").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Save") { onSave(spec); dismiss() }.disabled(!canSave)
                }
            }
        }
    }

    private var canSave: Bool {
        let joined = spec.shape == .rect ? spec.text : spec.text + spec.topText + spec.bottomText
        return !joined.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func field(_ placeholder: String, _ text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .font(.app(16, weight: .semibold)).multilineTextAlignment(.center)
            .textInputAutocapitalization(.characters).autocorrectionDisabled()
            .padding().background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}
