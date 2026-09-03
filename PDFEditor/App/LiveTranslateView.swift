//
//  LiveTranslateView.swift
//  Realtime camera OCR + translation — a Google-Translate-style "camera" mode.
//  Live camera feed → Apple Vision (VNRecognizeTextRequest) recognises text every
//  few frames → Apple Translation (TranslationSession, iOS 18) translates the
//  strings → translated text is overlaid in-place over the original, updating live.
//
//  MuPDF has no translation and Tesseract is far too slow per-frame, so this uses
//  Apple's on-device Vision + Translation (the same stack Google/Apple use for
//  live camera translation). OCR works on iOS 16+; the translation overlay needs
//  iOS 18+ (gracefully degrades to a live OCR overlay below that).
//

import SwiftUI
import AVFoundation
import Vision
import Translation
import NaturalLanguage
import CoreImage
import PhotosUI
import UniformTypeIdentifiers

private let trRed = Color(red: 0.85, green: 0.13, blue: 0.13)

// MARK: - Languages Apple Translation supports

let kTranslateLangs: [String] = [
    "ar", "zh-Hans", "zh-Hant", "nl", "en", "fr", "de", "hi", "id", "it",
    "ja", "ko", "pl", "pt-BR", "ru", "es", "th", "tr", "uk", "vi"
]

func langDisplayName(_ code: String) -> String {
    Locale.current.localizedString(forIdentifier: code)?.capitalized
        ?? Locale.current.localizedString(forLanguageCode: code)?.capitalized
        ?? code.uppercased()
}

// MARK: - Model

/// One recognised text region, stored in NORMALIZED (0…1, top-left) coordinates of
/// the captured (upright) image — the view rect is derived at draw time from the
/// same container that shows the image, so the pill can never drift off the text.
struct ScannedBox: Identifiable {
    let id: String
    let text: String
    let norm: CGRect        // normalized, top-left origin, in the captured image's space
}

final class LiveTranslateModel: ObservableObject {
    @Published var boxes: [ScannedBox] = []
    @Published var cache: [String: String] = [:]      // source → translated
    @Published var frozen = false                      // true after a capture
    @Published var translating = false                 // a capture's batch is in flight
    @Published var torchOn = false
    @Published var paused = false                      // true when the tab isn't visible
    @Published var sourceCode: String? = nil           // nil = auto-detect
    @Published var detectedCode: String? = nil         // NL-detected source for the frozen capture
    @Published var targetCode: String = defaultTarget()
    @Published var noText = false                      // capture found nothing to translate
    @Published var frozenImage: UIImage?               // the EXACT captured frame (so boxes align)
    @Published var frozenFit = false                   // uploads show letterboxed (fit), camera fills
    @Published var capturing = false                   // brief: shutter tapped, OCR running
    @Published var captureSeq = 0                      // bumped on shutter tap → camera grabs a frame
    // Language-pack download state (Apple Translation needs on-device language packs).
    @Published var needsDownload = false               // the source/target pack isn't installed
    @Published var unsupportedPair = false             // Apple can't translate this language pair
    @Published var downloadRequested = false           // user tapped Download → driver runs prepareTranslation

    private var pending: [String] = []
    private var inflight = Set<String>()

    static func defaultTarget() -> String {
        let dev = Locale.current.languageCode ?? "en"   // Locale.language is iOS 16+
        return dev == "en" ? "es" : "en"
    }

    /// The source we actually translate FROM: the user's pick, else what we detected.
    var effectiveSourceCode: String? { sourceCode ?? detectedCode }
    // `Locale.Language` is iOS 16+; only ever read from the iOS 18 TranslationDriver.
    @available(iOS 16.0, *)
    var effectiveSourceLang: Locale.Language? {
        effectiveSourceCode.map { Locale.Language(identifier: $0) }
    }
    @available(iOS 16.0, *)
    var targetLang: Locale.Language { Locale.Language(identifier: targetCode) }

    /// Shutter pressed — ask the camera to grab + OCR the CURRENT frame. There is no
    /// live OCR; everything (image + boxes) comes from one captured frame so the pills
    /// land exactly on the text.
    func requestCapture() {
        guard !frozen else { return }
        noText = false
        frozenFit = false      // camera frames fill; only uploads letterbox
        capturing = true
        captureSeq += 1
    }

    /// Called by the camera once it has OCR'd the captured frame: freeze THAT image,
    /// detect the source language from the whole text, and queue one translation pass.
    func finishCapture(image: UIImage, boxes newBoxes: [ScannedBox]) {
        capturing = false
        guard !newBoxes.isEmpty else { noText = true; return }   // nothing found — stay live
        noText = false
        frozenImage = image
        boxes = newBoxes
        frozen = true
        if sourceCode == nil { detectedCode = Self.detectLanguage(newBoxes.map { $0.text }) }
        translating = true
        note(newBoxes.map { $0.text })
    }

    func resume() {
        frozen = false; translating = false; detectedCode = nil; noText = false; capturing = false
        needsDownload = false; unsupportedPair = false; downloadRequested = false
        boxes = []; frozenImage = nil; frozenFit = false
        resetTranslations()
    }

    /// Re-run the current capture (e.g. after the user changes a language).
    func retranslate() {
        guard frozen, !boxes.isEmpty else { return }
        resetTranslations()
        translating = true
        note(boxes.map { $0.text })
    }

    /// Detect the dominant language across all recognised lines via NaturalLanguage,
    /// constrained to the languages Apple Translation can actually handle.
    static func detectLanguage(_ texts: [String]) -> String? {
        let joined = texts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard joined.count >= 3 else { return nil }
        let rec = NLLanguageRecognizer()
        rec.languageConstraints = kTranslateLangs.map { NLLanguage($0) }
        rec.processString(joined)
        guard let lang = rec.dominantLanguage else { return nil }
        return lang.rawValue              // "en", "es", "zh-Hans", …
    }

    /// Queue any source strings we don't yet have a translation for.
    func note(_ strings: [String]) {
        for s in strings where cache[s] == nil && !inflight.contains(s) && !pending.contains(s) {
            pending.append(s)
        }
    }

    func takePending(limit: Int = 24) -> [String] {
        let take = Array(pending.prefix(limit))
        if !take.isEmpty {
            pending.removeFirst(take.count)
            take.forEach { inflight.insert($0) }
        }
        return take
    }

    func store(_ pairs: [(String, String)]) {
        for (s, t) in pairs { cache[s] = t; inflight.remove(s) }
        if pending.isEmpty && inflight.isEmpty { translating = false }
    }

    /// A translation batch failed — let those strings be re-queued.
    func failed(_ strings: [String]) {
        strings.forEach { inflight.remove($0) }
        if pending.isEmpty && inflight.isEmpty { translating = false }
    }

    func resetTranslations() {
        cache.removeAll(); pending.removeAll(); inflight.removeAll()
    }

    func translatedAll() -> String {
        boxes.map { cache[$0.text] ?? $0.text }.joined(separator: "\n")
    }
}

// MARK: - Tab entry

struct ShareText: Identifiable { let id = UUID(); let text: String }

struct LiveTranslateView: View {
    @StateObject private var model = LiveTranslateModel()
    @State private var authorized: Bool?
    @State private var showSourcePicker = false
    @State private var showTargetPicker = false
    @State private var copied = false
    @State private var showTranslated = true       // Original / Translated toggle (frozen)
    @State private var shareItem: ShareText?
    @State private var photoPick = false           // translate a gallery photo
    @State private var filePick = false            // translate an image/PDF from Files
    var onClose: (() -> Void)? = nil               // shown as an X when presented as a cover

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch authorized {
            case .some(true):  cameraStack
            // No camera access: uploads still work — a picked image freezes into the
            // same translate overlay, so only show the denied screen when live.
            case .some(false): if model.frozen || model.capturing { translateOverlay } else { denied }
            case nil:          ProgressView().tint(.white)
            }
        }
        .overlay(alignment: .topLeading) {
            if let onClose {
                Button { onClose() } label: {
                    PhIcon(PH.x, size: 20).foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(.black.opacity(0.4), in: Circle())
                }
                .padding(.leading, 14).padding(.top, 6)
            }
        }
        .background {
            if #available(iOS 18.0, *) { TranslationDriver(model: model) }
        }
        .sheet(item: $shareItem) { ShareSheet(items: [$0.text]) }
        .sheet(isPresented: $showSourcePicker) {
            LanguageSheet(title: "Translate from", includeAuto: true, selected: model.sourceCode) {
                model.sourceCode = $0
                if model.frozen { model.retranslate() } else { model.resetTranslations() }
            }
        }
        .sheet(isPresented: $showTargetPicker) {
            LanguageSheet(title: "Translate to", includeAuto: false, selected: model.targetCode) {
                model.targetCode = $0 ?? "en"
                if model.frozen { model.retranslate() } else { model.resetTranslations() }
            }
        }
        .sheet(isPresented: $photoPick) { TranslatePhotoPicker { img in if let img { translatePicked(img) } } }
        .fileImporter(isPresented: $filePick, allowedContentTypes: [.pdf, .image]) { result in
            guard case .success(let url) = result else { return }
            translatePickedFile(url)
        }
        .onAppear {
            model.paused = false; requestAccess()
            #if DEBUG
            if CommandLine.arguments.contains("-translatepick") {   // drive the Files-upload path
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    translatePickedFile(docs.appendingPathComponent("Welcome to PDF Editor.pdf"))
                }
            }
            #endif
        }
        .onDisappear { model.paused = true; model.torchOn = false }
        .statusBarHidden(true)
    }

    // MARK: camera + overlay

    private var cameraStack: some View {
        ZStack {
            CameraScanner(model: model).ignoresSafeArea()
            translateOverlay
        }
    }

    /// Everything drawn over the feed (or over black when translating an upload):
    /// the frozen capture + pills, hints, prompts and the top/bottom control bars.
    private var translateOverlay: some View {
        ZStack {

            // Frozen capture + translated pills drawn TOGETHER in one GeometryReader,
            // so the pills share the image's exact aspect-fill and sit on the text.
            if model.frozen, let img = model.frozenImage {
                frozenStack(img).allowsHitTesting(false)
            }

            // Live aiming hint (no live detection — just point and tap).
            if !model.frozen && !model.capturing && !model.noText {
                VStack(spacing: 10) {
                    PhIcon(PH.scan, size: 44).foregroundStyle(.white.opacity(0.85))
                    Text("Point at text, then tap to translate")
                        .font(.app(15, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 16))
            }

            // Language-pack prompt (frozen, pack missing or unsupported) — our own
            // clean card instead of Apple's sheet popping up repeatedly.
            if model.frozen && (model.needsDownload || model.unsupportedPair) {
                downloadPrompt
            }

            // Spinner while OCR'ing the capture (live) or translating it (frozen).
            if model.capturing {
                hintPill("Scanning…", icon: PH.scan, spinner: true)
            } else if model.frozen && model.translating && !model.needsDownload && !model.unsupportedPair {
                hintPill("Translating…", icon: PH.translate, spinner: true)
            }

            VStack(spacing: 0) {
                // Inset so the centered bar clears the top-leading close (✕) button.
                Group { if model.frozen { origTransToggle } else { languageBar } }
                    .padding(.horizontal, 62)
                Spacer()
                if model.frozen {
                    frozenBottom
                } else if authorized == true {
                    captureHint
                    bottomBar
                }
            }
        }
    }

    /// The frozen capture and its translated pills, drawn in ONE GeometryReader. The
    /// pills are positioned from each box's NORMALIZED rect through the SAME aspect-
    /// fill the image is shown with (`scaledToFill`), so they always land on the text
    /// — verified against a headless Vision OCR + render test.
    private func frozenStack(_ img: UIImage) -> some View {
        GeometryReader { geo in
            let iw = max(img.size.width, 1), ih = max(img.size.height, 1)
            // Camera frames fill the screen (.scaledToFill); uploads letterbox
            // (.scaledToFit) so no text is cropped away. Pills share the transform.
            let scale = model.frozenFit ? min(geo.size.width / iw, geo.size.height / ih)
                                        : max(geo.size.width / iw, geo.size.height / ih)
            let dw = iw * scale, dh = ih * scale
            let ox = (geo.size.width - dw) / 2, oy = (geo.size.height - dh) / 2
            ZStack(alignment: .topLeading) {
                // Base frame. In Translated mode it's blurred + darkened so the ORIGINAL
                // text can't show through and "mix" with the translation (Google-Lens
                // style: hide the previous, show only the translated pills). Original
                // mode keeps the frame sharp (radius 0 = no-op).
                Image(uiImage: img).resizable()
                    .aspectRatio(contentMode: model.frozenFit ? .fit : .fill)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .blur(radius: showTranslated ? 9 : 0, opaque: true)
                if showTranslated {
                    Color.black.opacity(0.5)
                        .frame(width: geo.size.width, height: geo.size.height)
                    ForEach(model.boxes) { box in
                        let r = CGRect(x: box.norm.minX * dw + ox, y: box.norm.minY * dh + oy,
                                       width: box.norm.width * dw, height: box.norm.height * dh)
                        let t = model.cache[box.text]
                        Text(t ?? box.text)
                            .font(.app(max(11, r.height * 0.62), weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1).minimumScaleFactor(0.35)
                            .padding(.horizontal, 5)
                            .frame(width: r.width + 10, height: r.height + 5)
                            // Opaque tile → the original underneath never bleeds through.
                            .background(RoundedRectangle(cornerRadius: 4)
                                .fill(Color(white: 0.08).opacity(t != nil ? 1.0 : 0.85)))
                            .position(x: r.midX, y: r.midY)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }

    // MARK: top language bar (Google-Translate style)

    private var sourceTitle: String {
        if let s = model.sourceCode { return langDisplayName(s) }
        if model.frozen, let d = model.detectedCode { return "\(langDisplayName(d)) ·auto" }
        return "Auto"
    }

    private var languageBar: some View {
        HStack(spacing: 10) {
            langPill(sourceTitle) { showSourcePicker = true }
            Button {
                // swap (only meaningful when source isn't auto)
                if let s = model.sourceCode {
                    let t = model.targetCode
                    model.sourceCode = t; model.targetCode = s; model.resetTranslations()
                }
            } label: {
                PhIcon(PH.swap, size: 17).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(Color(white: 0.3), in: Circle())
            }
            .opacity(model.sourceCode == nil ? 0.4 : 1)
            langPill(langDisplayName(model.targetCode)) { showTargetPicker = true }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.black.opacity(0.5), in: Capsule())
        .padding(.top, 8)
    }

    private func langPill(_ title: String, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 5) {
                Text(title).font(.app(14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                PhIcon(PH.caretDown, size: 11).foregroundStyle(.white.opacity(0.8))
            }
            .frame(maxWidth: 150)
        }
    }

    // MARK: language-pack download prompt

    private var downloadLangsText: String {
        let src = model.effectiveSourceCode.map(langDisplayName) ?? "this language"
        return "\(src) & \(langDisplayName(model.targetCode))"
    }

    private var downloadPrompt: some View {
        VStack(spacing: 14) {
            if model.unsupportedPair {
                PhIcon(PH.xCircle, size: 38).foregroundStyle(.white)
                Text("Translation isn't available for \(downloadLangsText)")
                    .font(.app(15, weight: .semibold)).foregroundStyle(.white)
                    .multilineTextAlignment(.center)
            } else {
                PhIcon(PH.globe, size: 38).foregroundStyle(.white)
                Text("Download \(downloadLangsText) to translate")
                    .font(.app(15, weight: .semibold)).foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text("A one-time, on-device download — works offline after.")
                    .font(.app(12)).foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                Button { model.downloadRequested = true } label: {
                    Text(model.downloadRequested ? "Downloading…" : "Download")
                        .font(.app(15, weight: .bold)).foregroundStyle(.black)
                        .padding(.horizontal, 28).padding(.vertical, 12)
                        .background(.white, in: Capsule())
                }
                .disabled(model.downloadRequested)
            }
        }
        .padding(24)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 32)
    }

    // MARK: bottom controls

    /// Status line just above the shutter (live).
    private var captureHint: some View {
        Group {
            if model.noText {
                hintPill("No text found — try again", icon: PH.scan)
            }
        }
        .padding(.bottom, 12)
        .animation(.easeInOut(duration: 0.2), value: model.noText)
    }

    private func hintPill(_ text: String, icon: String, spinner: Bool = false) -> some View {
        HStack(spacing: 9) {
            if spinner { ProgressView().tint(trRed) }
            else { PhIcon(icon, size: 16).foregroundStyle(.black) }
            Text(text).font(.app(15, weight: .semibold)).foregroundStyle(.black)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(.white, in: Capsule())                          // white → always visible
        .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
    }

    /// Live shutter row: torch + the big "translate this frame" button, plus
    /// gallery/file pickers so a photo or document can be translated too.
    private var bottomBar: some View {
        ZStack {
            Button { showTranslated = true; model.requestCapture() } label: {
                ZStack {
                    Circle().fill(.white).frame(width: 74, height: 74)
                    Circle().stroke(.white.opacity(0.6), lineWidth: 3).frame(width: 84, height: 84)
                    PhIcon(PH.translate, size: 30).foregroundStyle(.black)
                }
            }
            .disabled(model.capturing)
            HStack {
                circleButton(PH.bolt, active: model.torchOn) { model.torchOn.toggle() }
                Spacer()
                circleButton(PH.image, active: false) { photoPick = true }
                circleButton(PH.folder, active: false) { filePick = true }
            }
            .padding(.horizontal, 24)
        }
        .padding(.bottom, 26)
    }

    // MARK: frozen state — Google-Lens layout (top toggle, bottom languages + actions)

    private var origTransToggle: some View {
        HStack(spacing: 0) {
            segBtn("Original", on: !showTranslated) { withAnimation { showTranslated = false } }
            segBtn("Translated", on: showTranslated) { withAnimation { showTranslated = true } }
        }
        .padding(3)
        .background(Color.black.opacity(0.55), in: Capsule())
        .padding(.top, 10)
    }

    private func segBtn(_ t: String, on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            Text(t).font(.app(14, weight: .semibold))
                .foregroundStyle(on ? .black : .white)
                .padding(.horizontal, 20).padding(.vertical, 8)
                .background(on ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.clear), in: Capsule())
        }
    }

    private var frozenBottom: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                bigLangPill(sourceTitle) { showSourcePicker = true }
                Button { swapLangs() } label: {
                    PhIcon(PH.swap, size: 18).foregroundStyle(.white)
                        .frame(width: 42, height: 42).background(Color(white: 0.3), in: Circle())
                }
                bigLangPill(langDisplayName(model.targetCode)) { showTargetPicker = true }
            }
            HStack(spacing: 0) {
                actionBtn(PH.scan, "Rescan") { showTranslated = true; model.resume() }
                actionBtn(PH.image, "Photo") { photoPick = true }    // translate another upload
                actionBtn(PH.folder, "File") { filePick = true }     // without leaving the result
                actionBtn(copied ? PH.save : PH.copy, copied ? "Copied" : "Copy") {
                    UIPasteboard.general.string = model.translatedAll()
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                }
                actionBtn(PH.share, "Share") { shareItem = ShareText(text: model.translatedAll()) }
            }
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 24)
        .background(LinearGradient(colors: [.black.opacity(0), .black.opacity(0.45), .black.opacity(0.88)],
                                   startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .bottom))
    }

    private func bigLangPill(_ title: String, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 6) {
                Text(title).font(.app(15, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                PhIcon(PH.caretDown, size: 11).foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 14))   // opaque → no blending
        }
    }

    private func actionBtn(_ glyph: String, _ title: String, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            VStack(spacing: 5) {
                PhIcon(glyph, size: 20).foregroundStyle(.white)
                Text(title).font(.app(12)).foregroundStyle(.white)
            }.frame(maxWidth: .infinity)
        }
    }

    private func swapLangs() {
        let newSource = model.targetCode
        let newTarget = model.effectiveSourceCode ?? "en"
        model.sourceCode = newSource
        model.targetCode = newTarget
        if model.frozen { model.retranslate() } else { model.resetTranslations() }
    }

    private func circleButton(_ glyph: String, active: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            PhIcon(glyph, size: 22).foregroundStyle(active ? .yellow : .white)
                .frame(width: 52, height: 52)
                .background(.white.opacity(active ? 0.28 : 0.16), in: Circle())
        }
    }

    private var denied: some View {
        VStack(spacing: 14) {
            PhIcon(PH.camera, size: 46).foregroundStyle(.white.opacity(0.85))
            Text("Camera access needed").font(.app(18, weight: .bold)).foregroundStyle(.white)
            Text("Enable camera access in Settings to translate text live — or translate a photo or file instead.")
                .font(.app(14)).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
            Button { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) } label: {
                Text("Open Settings").font(.app(15, weight: .semibold))
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(.white, in: Capsule()).foregroundStyle(.black)
            }
            HStack(spacing: 12) {
                deniedPickButton(PH.image, "Photo") { photoPick = true }
                deniedPickButton(PH.folder, "File") { filePick = true }
            }
            .padding(.top, 8)
        }.padding(40)
    }

    private func deniedPickButton(_ glyph: String, _ title: String, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 7) {
                PhIcon(glyph, size: 17)
                Text(title).font(.app(14, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(.white.opacity(0.16), in: Capsule())
        }
    }

    private func requestAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: authorized = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { authorized = ok }
            }
        default: authorized = false
        }
    }

    // MARK: picked-image translate (Photos / Files)

    /// OCR a picked image with the same accurate one-shot Vision pass the camera
    /// uses, then feed the normal frozen flow (pills · translate · copy/share).
    private func translatePicked(_ raw: UIImage) {
        let img = uprighted(raw)
        showTranslated = true
        model.noText = false
        model.capturing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            req.minimumTextHeight = 0.012
            if #available(iOS 16.0, *) { req.automaticallyDetectsLanguage = true }
            var boxes: [ScannedBox] = []
            if let cg = img.cgImage {
                let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                try? handler.perform([req])
                boxes = (req.results ?? []).compactMap { obs in
                    guard let s = obs.topCandidates(1).first?.string,
                          s.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else { return nil }
                    let bb = obs.boundingBox    // normalized, bottom-left
                    let norm = CGRect(x: bb.minX, y: 1 - bb.maxY, width: bb.width, height: bb.height)
                    guard norm.width > 0.01, norm.height > 0.004 else { return nil }
                    return ScannedBox(id: "\(Int(norm.midY * 200))-\(s)", text: s, norm: norm)
                }
            }
            DispatchQueue.main.async {
                model.frozenFit = true     // uploads letterbox so no text is cropped
                model.finishCapture(image: img, boxes: boxes)
            }
        }
    }

    /// A picked file: images translate directly; PDFs render their first page.
    private func translatePickedFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if url.pathExtension.lowercased() == "pdf" {
            // Copy into the sandbox first — MuPDF reads a path, not a security scope.
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("translate-\(UUID().uuidString).pdf")
            guard (try? FileManager.default.copyItem(at: url, to: tmp)) != nil,
                  let doc = MuDocument(path: tmp.path),
                  let img = doc.renderPage(0, scale: 2.0) else { return }
            try? FileManager.default.removeItem(at: tmp)
            translatePicked(img)
        } else if let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
            translatePicked(img)
        }
    }

    /// Photo-library bytes keep their EXIF rotation; Vision boxes are computed on
    /// raw pixels. Bake the orientation in so the image and its boxes agree.
    private func uprighted(_ img: UIImage) -> UIImage {
        guard img.imageOrientation != .up else { return img }
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = img.scale
        return UIGraphicsImageRenderer(size: img.size, format: fmt).image { _ in
            img.draw(in: CGRect(origin: .zero, size: img.size))
        }
    }
}

/// Single-image Photos picker for translate-from-gallery.
private struct TranslatePhotoPicker: UIViewControllerRepresentable {
    let onPick: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var cfg = PHPickerConfiguration()
        cfg.filter = .images
        cfg.selectionLimit = 1
        let vc = PHPickerViewController(configuration: cfg)
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPick) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: (UIImage?) -> Void
        init(_ onPick: @escaping (UIImage?) -> Void) { self.onPick = onPick }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let p = results.first?.itemProvider, p.canLoadObject(ofClass: UIImage.self) else {
                onPick(nil); return
            }
            p.loadObject(ofClass: UIImage.self) { [onPick] obj, _ in
                DispatchQueue.main.async { onPick(obj as? UIImage) }
            }
        }
    }
}

// MARK: - Translation driver (iOS 18+)

@available(iOS 18.0, *)
private struct TranslationDriver: View {
    @ObservedObject var model: LiveTranslateModel
    @State private var config: TranslationSession.Configuration?

    var body: some View {
        Color.clear
            .translationTask(config) { session in
                // Check if the language pack is on the device WITHOUT showing any UI,
                // so we never surprise the user with Apple's download sheet.
                await checkAvailability()
                while !Task.isCancelled {
                    if model.unsupportedPair { try? await Task.sleep(nanoseconds: 300_000_000); continue }
                    // Pack missing → wait until the user taps our Download button, then
                    // show Apple's download sheet exactly ONCE (no more repeated popups).
                    if model.needsDownload {
                        if model.downloadRequested {
                            model.downloadRequested = false
                            do { try await session.prepareTranslation(); model.needsDownload = false }
                            catch { /* user dismissed — stay put, don't re-show */ }
                        } else {
                            try? await Task.sleep(nanoseconds: 200_000_000); continue
                        }
                    }
                    let batch = model.takePending()
                    if batch.isEmpty { try? await Task.sleep(nanoseconds: 150_000_000); continue }
                    do {
                        let reqs = batch.map { TranslationSession.Request(sourceText: $0) }
                        let responses = try await session.translations(from: reqs)
                        model.store(responses.map { ($0.sourceText, $0.targetText) })
                    } catch {
                        model.failed(batch)
                        try? await Task.sleep(nanoseconds: 400_000_000)
                    }
                }
            }
            // Build/rebuild the session only after the source→target pair SETTLES.
            // In live mode the auto-detected source changes on nearly every camera
            // frame, so rebuilding on each change restarted the session and made
            // Apple re-present its download sheet over and over ("opening, closing,
            // opening, closing") for an un-downloaded language. `.task(id:)` cancels
            // and restarts the debounce on every change, so the config is rebuilt
            // ONCE, after the pair has been stable for a beat.
            .task(id: configKey) {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                guard let src = model.effectiveSourceLang else { config = nil; return }
                config = TranslationSession.Configuration(source: src, target: model.targetLang)
            }
    }

    /// Decides up-front whether the source→target pack is installed, downloadable,
    /// or unsupported — using `LanguageAvailability`, which shows NO UI.
    private func checkAvailability() async {
        guard let src = model.effectiveSourceLang else { return }
        let status = await LanguageAvailability().status(from: src, to: model.targetLang)
        switch status {
        case .installed:   model.needsDownload = false; model.unsupportedPair = false
        case .supported:   model.needsDownload = true;  model.unsupportedPair = false
        case .unsupported: model.unsupportedPair = true; model.needsDownload = false
        @unknown default:  model.needsDownload = false; model.unsupportedPair = false
        }
    }

    /// Stable identity of the source→target pair that `.task(id:)` debounces on.
    /// Empty when no source is known yet (nil source → no session → no surprise
    /// auto-detect / download UI).
    private var configKey: String {
        model.effectiveSourceLang == nil ? "" : "\(model.effectiveSourceCode ?? "")>\(model.targetCode)"
    }
}

// MARK: - Language picker sheet

private struct LanguageSheet: View {
    let title: String
    let includeAuto: Bool
    let selected: String?
    let onPick: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var codes: [String] {
        let all = kTranslateLangs.sorted { langDisplayName($0) < langDisplayName($1) }
        guard !search.isEmpty else { return all }
        return all.filter { langDisplayName($0).localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavStack {
            List {
                if includeAuto && search.isEmpty {
                    row(label: "Auto-detect", isOn: selected == nil) { onPick(nil); dismiss() }
                }
                ForEach(codes, id: \.self) { c in
                    row(label: langDisplayName(c), isOn: selected == c) { onPick(c); dismiss() }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Search languages")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { dismiss() } } }
        }
    }

    private func row(label: String, isOn: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack {
                Text(label).font(.app(16)).foregroundStyle(isOn ? trRed : .primary)
                Spacer()
                if isOn { Circle().fill(trRed).frame(width: 9, height: 9) }
            }
        }
    }
}

// MARK: - Camera + Vision (UIViewRepresentable)

final class CameraPreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

struct CameraScanner: UIViewRepresentable {
    @ObservedObject var model: LiveTranslateModel

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView()
        view.previewLayer.videoGravity = .resizeAspectFill
        context.coordinator.start(on: view)
        return view
    }

    func updateUIView(_ uiView: CameraPreviewUIView, context: Context) {
        // Keep the camera running while live (so a capture can grab a frame) and stop
        // it once frozen (we then show the captured still image) or when the tab hides.
        context.coordinator.setRunning(!model.paused && !model.frozen)
        context.coordinator.setTorch(model.torchOn)
        context.coordinator.syncCapture(model.captureSeq)
    }

    func makeCoordinator() -> ScannerCoordinator { ScannerCoordinator(model: model) }

    static func dismantleUIView(_ uiView: CameraPreviewUIView, coordinator: ScannerCoordinator) {
        coordinator.stop()
    }
}

final class ScannerCoordinator: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let model: LiveTranslateModel
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "live.translate.camera")
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var device: AVCaptureDevice?
    private var request: VNRecognizeTextRequest!
    private var captureRequested = false
    private var lastCaptureSeq = 0
    private let ciContext = CIContext()

    init(model: LiveTranslateModel) {
        self.model = model
        super.init()
        let req = VNRecognizeTextRequest()
        // .accurate gives much cleaner boxes + recognised text (→ better translation).
        // We no longer translate every frame, so we can afford it; the throttle +
        // `processing` guard keep the feed responsive.
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.minimumTextHeight = 0.012
        if #available(iOS 16.0, *) { req.automaticallyDetectsLanguage = true }
        self.request = req
    }

    func start(on view: CameraPreviewUIView) {
        previewLayer = view.previewLayer
        queue.async { [weak self] in self?.configure() }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .hd1280x720
        guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: cam),
              session.canAddInput(input) else { session.commitConfiguration(); return }
        session.addInput(input)
        device = cam

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }

        // NOTE: we deliberately do NOT rotate the data-output connection — the
        // sample buffers stay sensor-native (landscape), and captureOutput tells
        // Vision the correct orientation per frame + maps boxes to the preview by
        // hand. Rotating the output here was the cause of the 90°-rotated boxes.
        DispatchQueue.main.async { [weak self] in
            self?.previewLayer?.session = self?.session
            if let pc = self?.previewLayer?.connection {
                if #available(iOS 17.0, *), pc.isVideoRotationAngleSupported(90) { pc.videoRotationAngle = 90 }
                else if pc.isVideoOrientationSupported { pc.videoOrientation = .portrait }
            }
        }
        session.commitConfiguration()
        session.startRunning()
    }

    /// The shutter bumped `captureSeq` — arm a one-shot grab of the next frame.
    func syncCapture(_ seq: Int) {
        queue.async { [weak self] in
            guard let self, seq != self.lastCaptureSeq else { return }
            self.lastCaptureSeq = seq
            self.captureRequested = true
        }
    }

    /// Pause/resume capture so the camera isn't left running when the tab is hidden.
    func setRunning(_ run: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            if run, !self.session.isRunning { self.session.startRunning() }
            else if !run, self.session.isRunning { self.session.stopRunning() }
        }
    }

    func setTorch(_ on: Bool) {
        queue.async { [weak self] in
            guard let dev = self?.device, dev.hasTorch, (try? dev.lockForConfiguration()) != nil else { return }
            dev.torchMode = on ? .on : .off
            dev.unlockForConfiguration()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            if let dev = self.device, dev.hasTorch, dev.torchMode == .on,
               (try? dev.lockForConfiguration()) != nil {
                dev.torchMode = .off; dev.unlockForConfiguration()
            }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        // NO live OCR — we only process the ONE frame the user captures, so the image
        // and its boxes come from the exact same instant (pills land on the text).
        guard captureRequested, !model.frozen else { return }
        captureRequested = false
        guard let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let bufW = CGFloat(CVPixelBufferGetWidth(pixel))
        let bufH = CGFloat(CVPixelBufferGetHeight(pixel))

        // The buffer is normally sensor-landscape (bufW>bufH); held portrait, a
        // back-camera frame needs a 90° CW (.right) rotation to be upright.
        let landscape = bufW > bufH
        let orient: CGImagePropertyOrientation = landscape ? .right : .up

        // Snapshot the EXACT captured frame to an upright UIImage.
        let ci = CIImage(cvPixelBuffer: pixel).oriented(orient)
        let snapshot: UIImage? = ciContext.createCGImage(ci, from: ci.extent).map { UIImage(cgImage: $0) }

        // OCR that same frame (.accurate; we have time — it's one shot).
        let handler = VNImageRequestHandler(cvPixelBuffer: pixel, orientation: orient, options: [:])
        try? handler.perform([request])
        let results = (request.results ?? [])
        // Store NORMALIZED top-left boxes — no view math here. The frozen image and
        // these boxes are drawn together later in one GeometryReader, so they share
        // the exact same aspect-fill and can't be offset from each other.
        let boxes: [ScannedBox] = results.compactMap { obs in
            guard let s = obs.topCandidates(1).first?.string,
                  s.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else { return nil }
            let bb = obs.boundingBox    // normalized, bottom-left
            let norm = CGRect(x: bb.minX, y: 1 - bb.maxY, width: bb.width, height: bb.height)
            guard norm.width > 0.01, norm.height > 0.004 else { return nil }
            let key = "\(Int(norm.midY * 200))-\(s)"
            return ScannedBox(id: key, text: s, norm: norm)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let img = snapshot { self.model.finishCapture(image: img, boxes: boxes) }
            else { self.model.capturing = false }
        }
    }
}
