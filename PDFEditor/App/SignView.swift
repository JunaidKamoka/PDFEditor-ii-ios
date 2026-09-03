//
//  SignView.swift
//  Digital Signature — cryptographically sign a PDF (PKCS#7) with a bundled
//  identity. Pick a page + placement, add an optional reason/location, sign.
//

import SwiftUI

private let sgRed = Color(red: 0.85, green: 0.13, blue: 0.13)

struct SignView: View {
    let input: URL
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var pageCount = 0
    @State private var page = 0
    @State private var posIdx = 1            // 0 BL, 1 BR, 2 TL, 3 TR
    // Persisted signer identity — the user fills these once; they're shown in the
    // visible signature (a custom appearance, not the built-in test cert's name).
    @AppStorage("signerName")    private var signerName = ""
    @AppStorage("signerOrg")     private var organization = ""
    @AppStorage("signerContact") private var contact = ""
    @State private var reason = "I approve this document"
    @State private var location = ""
    @State private var pageImage: UIImage?
    @State private var pageSize = CGSize(width: 612, height: 792)

    @State private var available = true
    @State private var running = false
    @State private var output: URL?
    @State private var errorText: String?
    @State private var shareURL: URL?

    private let positions = ["Bottom left", "Bottom right", "Top left", "Top right"]

    /// Signature rect in top-left page points for the chosen corner.
    private var sigRect: CGRect {
        let w = min(pageSize.width * 0.42, 264), h = min(pageSize.height * 0.13, 96)
        let m: CGFloat = 28
        let x = (posIdx == 1 || posIdx == 3) ? pageSize.width - w - m : m
        let y = (posIdx == 2 || posIdx == 3) ? m : pageSize.height - h - m
        return CGRect(x: x, y: y, width: w, height: h)
    }

    var body: some View {
        NavStack {
            Group {
                if !available { unavailable }
                else if running { progress }
                else if let output { resultView(output) }
                else { editor }
            }
            .navigationTitle("Digital Signature")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } } }
            .reviewOnSuccess(output != nil)
            .onAppear {
                available = ToolService.signingAvailable()
                if pageCount == 0 { pageCount = ToolService.pageCount(input); page = max(pageCount - 1, 0) }
                if pageImage == nil { renderPage() }
            }
            .sheet(item: $shareURL) { ShareSheet(items: [$0]) }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            previewArea.frame(maxHeight: .infinity)
            Divider()
            controls
        }.background(Color(.systemGroupedBackground))
    }

    private var previewArea: some View {
        GeometryReader { geo in
            ZStack {
                Color(.systemGroupedBackground)
                if let pageImage {
                    let scale = min(geo.size.width * 0.84 / max(pageSize.width, 1),
                                    geo.size.height * 0.92 / max(pageSize.height, 1))
                    let dispW = pageSize.width * scale, dispH = pageSize.height * scale
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: pageImage).resizable().frame(width: dispW, height: dispH)
                            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(.systemGray4), lineWidth: 0.5))
                        let r = sigRect
                        ZStack {
                            RoundedRectangle(cornerRadius: 4).fill(sgRed.opacity(0.12))
                            RoundedRectangle(cornerRadius: 4).stroke(sgRed, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            VStack(spacing: 1) {
                                PhIcon(PH.sign, size: 13).foregroundStyle(sgRed)
                                Text("Signed").font(.app(8, weight: .bold)).foregroundStyle(sgRed)
                            }
                        }
                        .frame(width: r.width * scale, height: r.height * scale)
                        .offset(x: r.minX * scale, y: r.minY * scale)
                    }
                    .frame(width: dispW, height: dispH)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                } else { ProgressView() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var controls: some View {
        Form {
            if pageCount > 1 {
                Section("Page") { Stepper("Page \(page + 1) of \(pageCount)", value: $page, in: 0...(pageCount - 1))
                    .onChange(of: page) { _ in renderPage() } }
            }
            Section("Placement") {
                Picker("Position", selection: $posIdx) {
                    ForEach(0..<positions.count, id: \.self) { Text(positions[$0]).tag($0) }
                }.pickerStyle(.segmented)
            }
            Section("Signer") {
                TextField("Your name", text: $signerName)
                    .textInputAutocapitalization(.words)
                TextField("Organization (optional)", text: $organization)
                TextField("Contact / email (optional)", text: $contact)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never)
            }
            Section("Details") {
                TextField("Reason", text: $reason)
                TextField("Location (optional)", text: $location)
                Text("The visible signature shows the details above. It's cryptographically sealed (PKCS#7) with the app's built-in test certificate (self-signed) — swap in your own .p12 for a trusted identity.")
                    .font(.app(12)).foregroundStyle(.secondary)
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
            Section {
                Button { sign() } label: { HStack(spacing: 8) { PhIcon(PH.sign, size: 17); Text("Sign Document") }.frame(maxWidth: .infinity).font(.app(16, weight: .semibold)) }
                    .listRowBackground(sgRed).foregroundStyle(.white)
            }
        }.frame(height: 380)
    }

    private var progress: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Signing…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultView(_ url: URL) -> some View {
        VStack(spacing: 18) {
            ZStack { Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                     PhIcon(PH.sign, size: 36).foregroundStyle(.green) }
            Text("Signed!").font(.app(22, weight: .bold))
            Text("A PKCS#7 digital signature was embedded.")
                .font(.app(13)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 40)
            VStack(spacing: 12) {
                Button { if let f = library.importFile(from: url) { onOpen(f) } } label: { row(PH.editText, "Open in Editor", sgRed) }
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

    private var unavailable: some View {
        VStack(spacing: 12) {
            PhIcon(PH.sign, size: 44).foregroundStyle(.secondary)
            Text("Signing unavailable").font(.app(17, weight: .semibold))
            Text("This build was compiled without the crypto backend.").font(.app(13)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }

    private func renderPage() {
        let idx = page
        ToolService.queue.async {
            guard let doc = MuDocument(path: input.path), doc.pageCount > 0 else { return }
            let i = min(max(idx, 0), doc.pageCount - 1)
            let size = doc.size(ofPage: i)
            let scale = size.width > 0 ? 600 / size.width : 1
            let img = doc.renderPage(i, scale: scale)
            DispatchQueue.main.async { if idx == page { pageImage = img; pageSize = size } }
        }
    }

    private func sign() {
        running = true; errorText = nil
        ToolService.sign(input, page: page, rect: sigRect, reason: reason, location: location,
                         graphicPNG: signatureAppearancePNG()) { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
    }

    /// Renders the user's signer block to a PNG used as the visible signature
    /// appearance. Returns nil if no name is set (→ falls back to the cert default).
    private func signatureAppearancePNG() -> Data? {
        let name = signerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let size = CGSize(width: 700, height: 260)
        let fmt = UIGraphicsImageRendererFormat.default(); fmt.opaque = false; fmt.scale = 3
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            let red = UIColor(red: 0.85, green: 0.13, blue: 0.13, alpha: 1)
            (name as NSString).draw(at: CGPoint(x: 10, y: 6),
                withAttributes: [.font: UIFont.systemFont(ofSize: 60, weight: .bold), .foregroundColor: red])
            let sep = UIBezierPath(); sep.move(to: CGPoint(x: 10, y: 84)); sep.addLine(to: CGPoint(x: 690, y: 84))
            UIColor(white: 0.7, alpha: 1).setStroke(); sep.lineWidth = 1.5; sep.stroke()
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm"
            func t(_ s: String?) -> String? { let v = s?.trimmingCharacters(in: .whitespacesAndNewlines); return (v?.isEmpty == false) ? v : nil }
            var lines: [String] = ["Digitally signed by \(name)" + (t(organization).map { ", \($0)" } ?? "")]
            lines.append("Date: \(df.string(from: Date()))")
            if let r = t(reason)   { lines.append("Reason: \(r)") }
            if let l = t(location) { lines.append("Location: \(l)") }
            if let c = t(contact)  { lines.append("Contact: \(c)") }
            var y: CGFloat = 96
            for l in lines.prefix(4) {
                (l as NSString).draw(at: CGPoint(x: 10, y: y),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 24), .foregroundColor: UIColor(white: 0.13, alpha: 1)])
                y += 30
            }
        }
        return img.pngData()
    }
}
