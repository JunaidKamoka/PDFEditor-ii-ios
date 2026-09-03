//
//  LibraryModel.swift
//  Manages the on-device PDF library (the home screen). Files live in the app's
//  Documents directory so they are writable and editable in place. The bundled
//  sample is seeded once on first launch. Thumbnails + page counts come from MuPDF.
//

import SwiftUI
import UIKit

struct PDFFile: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    var name: String { url.deletingPathExtension().lastPathComponent }

    static func == (a: PDFFile, b: PDFFile) -> Bool { a.url == b.url }
    func hash(into h: inout Hasher) { h.combine(url) }
}

@MainActor
final class LibraryModel: ObservableObject {
    @Published var files: [PDFFile] = []
    @Published var thumbnails: [URL: UIImage] = [:]
    @Published var pageCounts: [URL: Int] = [:]
    @Published var fileSizes: [URL: String] = [:]
    @Published var byteSizes: [URL: Int] = [:]
    @Published var modifiedDates: [URL: Date] = [:]

    private let work = DispatchQueue(label: "library.worker", qos: .userInitiated)

    private var docsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Seeds the bundled sample (once) and lists the library.
    func load() {
        seedSampleIfNeeded()
        refresh()
    }

    private func seedSampleIfNeeded() {
        guard let src = Bundle.main.url(forResource: "sample", withExtension: "pdf") else { return }
        let dst = docsDir.appendingPathComponent("Welcome to PDF Editor.pdf")
        // Bump the marker whenever the bundled welcome doc changes so existing
        // installs re-seed the new copy once (v2 = the MuPDF-free welcome guide).
        let seededMarker = docsDir.appendingPathComponent(".seeded-welcome-v2")
        if !FileManager.default.fileExists(atPath: seededMarker.path) {
            try? FileManager.default.removeItem(at: dst)
            try? FileManager.default.copyItem(at: src, to: dst)
            // Tidy up the old seed name from earlier builds.
            try? FileManager.default.removeItem(at: docsDir.appendingPathComponent("MuPDF Sample.pdf"))
            FileManager.default.createFile(atPath: seededMarker.path, contents: Data())
        }
    }

    func refresh() {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: docsDir, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles])) ?? []
        let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return da > db
            }
        files = pdfs.map { PDFFile(url: $0) }
        for url in pdfs {
            modifiedDates[url] = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
        for f in files where thumbnails[f.url] == nil { loadMetadata(f.url) }
    }

    private func loadMetadata(_ url: URL) {
        let scale = 0.45 * UIScreen.main.scale
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(size ?? 0), countStyle: .file)
        work.async { [weak self] in
            let doc = MuDocument(path: url.path)
            let count = doc?.pageCount ?? 0
            let thumb = doc?.renderPage(0, scale: scale)
            DispatchQueue.main.async {
                self?.pageCounts[url] = count
                self?.fileSizes[url] = sizeStr
                self?.byteSizes[url] = size ?? 0
                if let thumb { self?.thumbnails[url] = thumb }
            }
        }
    }

    /// Imports an external PDF (from the Files picker) into the library.
    @discardableResult
    func importFile(from src: URL) -> PDFFile? {
        let needsScope = src.startAccessingSecurityScopedResource()
        defer { if needsScope { src.stopAccessingSecurityScopedResource() } }

        // Trigger download if it's a not-yet-local iCloud placeholder.
        try? FileManager.default.startDownloadingUbiquitousItem(at: src)

        var dst = docsDir.appendingPathComponent(src.lastPathComponent)
        var n = 1
        while FileManager.default.fileExists(atPath: dst.path) {
            let base = src.deletingPathExtension().lastPathComponent
            dst = docsDir.appendingPathComponent("\(base) \(n).pdf")
            n += 1
        }

        // Coordinated read so files from iCloud / Google Drive / other providers
        // (which may need to materialise) copy reliably — not just local files.
        var ok = false
        var coordErr: NSError?
        NSFileCoordinator().coordinate(readingItemAt: src, options: [.withoutChanges], error: &coordErr) { url in
            ok = (try? FileManager.default.copyItem(at: url, to: dst)) != nil
        }
        if !ok { ok = (try? FileManager.default.copyItem(at: src, to: dst)) != nil }
        guard ok else { return nil }

        refresh()
        return PDFFile(url: dst)
    }

    /// Creates a blank one-page PDF and adds it to the library.
    @discardableResult
    func createBlank(named name: String = "Untitled") -> PDFFile? {
        var dst = docsDir.appendingPathComponent("\(name).pdf")
        var n = 1
        while FileManager.default.fileExists(atPath: dst.path) {
            dst = docsDir.appendingPathComponent("\(name) \(n).pdf"); n += 1
        }
        // US Letter, 612x792 pt.
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(dst as CFURL, mediaBox: nil, nil) else { return nil }
        var box = bounds
        ctx.beginPage(mediaBox: &box)
        ctx.endPage()
        ctx.closePDF()
        refresh()
        return PDFFile(url: dst)
    }

    func delete(_ file: PDFFile) {
        try? FileManager.default.removeItem(at: file.url)
        thumbnails[file.url] = nil
        pageCounts[file.url] = nil
        fileSizes[file.url] = nil
        byteSizes[file.url] = nil
        modifiedDates[file.url] = nil
        refresh()
    }

    /// Renames a document in place (stays in the library).
    func rename(_ file: PDFFile, to newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var dst = docsDir.appendingPathComponent("\(clean).pdf")
        var n = 1
        while FileManager.default.fileExists(atPath: dst.path) && dst != file.url {
            dst = docsDir.appendingPathComponent("\(clean) \(n).pdf"); n += 1
        }
        guard (try? FileManager.default.moveItem(at: file.url, to: dst)) != nil else { return }
        thumbnails[dst] = thumbnails[file.url]; thumbnails[file.url] = nil
        pageCounts[dst] = pageCounts[file.url]; pageCounts[file.url] = nil
        fileSizes[dst]  = fileSizes[file.url];  fileSizes[file.url]  = nil
        byteSizes[dst]  = byteSizes[file.url];  byteSizes[file.url]  = nil
        refresh()
    }

    /// Duplicates a document with a " copy" suffix.
    @discardableResult
    func duplicate(_ file: PDFFile) -> PDFFile? {
        let base = file.url.deletingPathExtension().lastPathComponent
        var dst = docsDir.appendingPathComponent("\(base) copy.pdf")
        var n = 2
        while FileManager.default.fileExists(atPath: dst.path) {
            dst = docsDir.appendingPathComponent("\(base) copy \(n).pdf"); n += 1
        }
        guard (try? FileManager.default.copyItem(at: file.url, to: dst)) != nil else { return nil }
        refresh(); return PDFFile(url: dst)
    }
}
