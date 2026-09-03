//
//  ResultView.swift
//  The single, app-wide "your file is ready" screen. A frosted-glass result card
//  with a live document thumbnail (tap to preview), and proper actions:
//  Open in Editor · Preview (Quick Look) · Print · Share · Add to Library.
//  Used by Scan, Convert, OCR, and every tool that produces a file.
//

import SwiftUI
import QuickLook
import UIKit

/// An optional extra action surfaced as a full-width glass row (e.g. OCR's
/// "Read & Copy Text"). Keeps `ResultView` reusable without bespoke variants.
struct ResultAction: Identifiable {
    let id = UUID()
    let glyph: String
    let title: String
    var tint: Color = acRed
    let action: () -> Void
}

/// A reusable, modern success screen for a produced file.
///
/// Always offers Preview / Print / Share (they only need the file URL). Pass
/// `onOpenInEditor` / `onAddToLibrary` to surface those actions when they apply,
/// and `extraActions` for tool-specific follow-ups.
struct ResultView: View {
    let url: URL
    var title: String = "Done!"
    var subtitle: String? = nil
    var accent: Color = acRed
    var onOpenInEditor: (() -> Void)? = nil
    var onAddToLibrary: (() -> Void)? = nil
    var extraActions: [ResultAction] = []

    @State private var thumb: UIImage?
    @State private var pageInfo: String?
    @State private var loaded = false
    @State private var showPreview = false
    @State private var showShare = false
    @State private var appear = false

    private var hasEditor: Bool { onOpenInEditor != nil }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 20) {
                    thumbnailHero.padding(.top, 10)
                    header
                    actions
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
                // Bind the content to the ACTUAL available width so nothing can
                // overflow or get clipped, no matter how the host embeds this view.
                .frame(width: geo.size.width, alignment: .top)
            }
        }
        .background(Color(.systemBackground))   // plain white
        .onAppear {
            loadThumb()
            withAnimation(.spring(response: 0.5, dampingFraction: 0.82)) { appear = true }
        }
        .sheet(isPresented: $showPreview) { DocumentViewerView(input: url) }   // native MuPDF preview (was Quick Look)
        .sheet(isPresented: $showShare) { ShareSheet(items: [url]) }
    }

    // MARK: hero thumbnail (tap to preview)

    private var thumbnailHero: some View {
        Button { showPreview = true } label: {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let thumb {
                        Image(uiImage: thumb).resizable().scaledToFit()
                    } else {
                        ZStack {
                            Color(.secondarySystemBackground)
                            if loaded {
                                VStack(spacing: 10) {
                                    PhIcon(PH.fileText, size: 46).foregroundStyle(.secondary)
                                    Text(url.pathExtension.uppercased())
                                        .font(.app(13, weight: .bold)).foregroundStyle(.secondary)
                                }
                            } else {
                                ProgressView()
                            }
                        }
                        .frame(width: 190, height: 250)
                    }
                }
                .frame(maxWidth: 210, maxHeight: 290)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color(.systemGray4), lineWidth: 0.6)
                )
                .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 10)

                // "tap to preview" affordance
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    PhIcon(PH.expand, size: 18)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .frame(width: 38, height: 38)
                .overlay(Circle().stroke(Color.white.opacity(0.5), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
                .padding(10)
            }
        }
        .buttonStyle(.plain)
        .scaleEffect(appear ? 1 : 0.92)
        .opacity(appear ? 1 : 0)
    }

    // MARK: header — success check + title + subtitle

    private var header: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(Color.green)
                    PhIcon(PH.check, size: 16)
                        .font(.system(size: 12, weight: .heavy)).foregroundStyle(.white)
                }
                .frame(width: 22, height: 22)
                Text(title).font(.app(24, weight: .bold)).foregroundStyle(.primary)
            }
            Text(subtitle ?? pageInfo ?? url.lastPathComponent)
                .font(.app(13)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 12)
        }
        .opacity(appear ? 1 : 0)
    }

    // MARK: actions

    private var actions: some View {
        VStack(spacing: 12) {
            if hasEditor {
                primaryButton(PH.editText, "Open in Editor") { onOpenInEditor?() }
            } else {
                primaryButton(PH.share, "Share / Save to Files") { showShare = true }
            }

            ForEach(extraActions) { a in
                glassRow(a.glyph, a.title, a.tint, a.action)
            }

            // A 2-column grid: tiles always fit the row (2 → one row, 4 → 2×2),
            // so they can never overflow or clip the way a wide HStack did.
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 11),
                                GridItem(.flexible(), spacing: 11)], spacing: 11) {
                ForEach(tileActions) { t in
                    glassTile(t.glyph, t.title, t.tint, t.action)
                }
            }
        }
        .opacity(appear ? 1 : 0)
        .offset(y: appear ? 0 : 14)
    }

    /// The secondary action tiles (always Preview + Print; Share/Library when they apply).
    private var tileActions: [ResultAction] {
        var a: [ResultAction] = [
            ResultAction(glyph: PH.eye, title: "Preview", tint: .indigo) { showPreview = true },
            ResultAction(glyph: PH.printer, title: "Print", tint: .orange) { printFile(url: url, jobName: title) },
        ]
        if hasEditor {
            a.append(ResultAction(glyph: PH.share, title: "Share", tint: .blue) { showShare = true })
        }
        if onAddToLibrary != nil {
            a.append(ResultAction(glyph: PH.folder, title: "Library", tint: .gray) { onAddToLibrary?() })
        }
        return a
    }

    private func primaryButton(_ glyph: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                PhIcon(glyph, size: 19).foregroundStyle(.white)
                Text(label).font(.app(17, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            .background(accent, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .shadow(color: accent.opacity(0.35), radius: 12, y: 6)
        }
        .buttonStyle(PressableStyle())
    }

    private func glassRow(_ glyph: String, _ label: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 13) {
                ZStack {
                    Circle().fill(tint.opacity(0.16))
                    PhIcon(glyph, size: 19).foregroundStyle(tint)
                }
                .frame(width: 40, height: 40)
                Text(label).font(.app(16, weight: .semibold)).foregroundStyle(.primary)
                Spacer()
                PhIcon(PH.caretRight, size: 14).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 15).padding(.vertical, 13)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color(.systemGray4), lineWidth: 0.6)
            )
            .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
        }
        .buttonStyle(PressableStyle())
    }

    private func glassTile(_ glyph: String, _ label: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 9) {
                ZStack {
                    Circle().fill(tint.opacity(0.16))
                    PhIcon(glyph, size: 21).foregroundStyle(tint)
                }
                .frame(width: 46, height: 46)
                Text(label).font(.app(13, weight: .medium)).foregroundStyle(.primary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color(.systemGray4), lineWidth: 0.6)
            )
            .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
        }
        .buttonStyle(PressableStyle())
    }

    // MARK: thumbnail loading

    private func loadThumb() {
        guard thumb == nil else { return }
        let url = self.url
        let ext = url.pathExtension.lowercased()
        DispatchQueue.global(qos: .userInitiated).async {
            var img: UIImage?
            var info: String?
            if ["png", "jpg", "jpeg", "heic", "gif", "bmp", "tiff"].contains(ext) {
                img = UIImage(contentsOfFile: url.path)
                info = "Image"
            } else if let doc = MuDocument(path: url.path) {
                img = doc.renderPage(0, scale: 2.0)
                let n = doc.pageCount
                info = "\(n) page\(n == 1 ? "" : "s")"
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
            let sizeStr = size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            let infoLine = [info, sizeStr].compactMap { $0 }.joined(separator: " · ")
            DispatchQueue.main.async {
                self.thumb = img
                self.pageInfo = infoLine.isEmpty ? url.lastPathComponent : infoLine
                self.loaded = true
            }
        }
    }
}

// MARK: - Press feedback

/// A subtle scale-down on press, shared by the result buttons.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Quick Look preview

/// Wraps `QLPreviewController` so any produced file (PDF, docx, image…) can be
/// previewed in place without leaving the app.
struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }
    func updateUIViewController(_ vc: QLPreviewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

// MARK: - Print

/// Presents the system print sheet for a file (PDF / image).
func printFile(url: URL, jobName: String) {
    guard UIPrintInteractionController.canPrint(url) else { return }
    let pic = UIPrintInteractionController.shared
    let info = UIPrintInfo(dictionary: nil)
    info.outputType = .general
    info.jobName = jobName
    pic.printInfo = info
    pic.printingItem = url
    pic.present(animated: true, completionHandler: nil)
}
