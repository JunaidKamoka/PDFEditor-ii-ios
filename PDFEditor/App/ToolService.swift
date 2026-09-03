//
//  ToolService.swift
//  File-level PDF tools (merge / split / rotate / delete / extract …) backed by
//  the MuPDF bridge's class methods. Each runs off the main thread and returns
//  output file URL(s) in the temp dir.
//

import Foundation

enum ToolError: LocalizedError {
    case failed(String)
    var errorDescription: String? { switch self { case .failed(let m): return m } }
}

enum ToolService {
    static let queue = DispatchQueue(label: "pdf.tools", qos: .userInitiated)

    private static func tempOutput(_ base: String, ext: String = "pdf") -> URL {
        let safe = base.replacingOccurrences(of: "/", with: "-")
        let name = "\(safe)-\(UUID().uuidString.prefix(6)).\(ext)"
        return FileManager.default.temporaryDirectory.appendingPathComponent(name)
    }

    static func pageCount(_ url: URL) -> Int { MuDocument.pageCount(atPath: url.path) }

    /// Parse "1-3,5,8-" (1-based, inclusive) into sorted unique 0-based indices.
    static func parseRange(_ text: String, count: Int) -> [Int] {
        guard count > 0 else { return [] }
        var out = Set<Int>()
        for raw in text.split(whereSeparator: { $0 == "," || $0 == " " }) {
            let part = raw.trimmingCharacters(in: .whitespaces)
            if part.isEmpty { continue }
            if let dash = part.firstIndex(of: "-") {
                let loStr = String(part[part.startIndex..<dash])
                let hiStr = String(part[part.index(after: dash)...])
                let lo = Int(loStr) ?? 1
                let hi = Int(hiStr) ?? count
                if lo <= hi { for p in lo...hi where p >= 1 && p <= count { out.insert(p - 1) } }
            } else if let p = Int(part), p >= 1, p <= count {
                out.insert(p - 1)
            }
        }
        return out.sorted()
    }

    // MARK: - Operations (callbacks on the main thread)

    static func merge(_ inputs: [URL], completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Merged")
        run(completion) { MuDocument.mergePDFs(inputs.map { $0.path }, toPath: out.path) ? out : nil }
    }

    static func rotate(_ input: URL, pages: [Int]?, degrees: Int,
                       completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Rotated")
        run(completion) {
            MuDocument.rotatePDF(atPath: input.path,
                                 pages: pages?.map { NSNumber(value: $0) },
                                 degrees: degrees, toPath: out.path) ? out : nil
        }
    }

    static func delete(_ input: URL, pages: [Int],
                       completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Pages-removed")
        run(completion) {
            MuDocument.deletePages(atPath: input.path,
                                   pages: pages.map { NSNumber(value: $0) },
                                   toPath: out.path) ? out : nil
        }
    }

    static func extract(_ input: URL, pages: [Int],
                        completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Extracted")
        run(completion) {
            MuDocument.extractPages(atPath: input.path,
                                    pages: pages.map { NSNumber(value: $0) },
                                    toPath: out.path) ? out : nil
        }
    }

    /// Rebuild with pages in `order` (source indices), each rotated by `rotations[i]`.
    static func reorder(_ input: URL, order: [Int], rotations: [Int],
                        completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Organized")
        run(completion) {
            MuDocument.reorderPDF(atPath: input.path, toPath: out.path,
                                  order: order.map { NSNumber(value: $0) },
                                  rotations: rotations.map { NSNumber(value: $0) }) ? out : nil
        }
    }

    /// Insert pages at `at` (0-based). `insertURL` = another PDF, else a blank page.
    static func insertPages(_ input: URL, at: Int, insertURL: URL?, blank: CGSize,
                            completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Inserted")
        run(completion) {
            MuDocument.insertPages(atPath: input.path, toPath: out.path, at: at,
                                   insertPath: insertURL?.path,
                                   blankWidth: blank.width, blankHeight: blank.height) ? out : nil
        }
    }

    static func nUp(_ input: URL, perSheet: Int, completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("N-up")
        run(completion) { MuDocument.nUpPDF(atPath: input.path, toPath: out.path, perSheet: perSheet) ? out : nil }
    }

    /// Split into chunks of `every` pages → multiple PDFs.
    static func split(_ input: URL, every: Int,
                      completion: @escaping (Result<[URL], Error>) -> Void) {
        queue.async {
            let total = MuDocument.pageCount(atPath: input.path)
            guard total > 0, every > 0 else {
                DispatchQueue.main.async { completion(.failure(ToolError.failed("Empty document"))) }; return
            }
            var outputs: [URL] = []
            var start = 0
            var part = 1
            while start < total {
                let end = min(start + every, total)
                let pages = (start..<end).map { NSNumber(value: $0) }
                let out = tempOutput("Part-\(part)")
                if MuDocument.extractPages(atPath: input.path, pages: pages, toPath: out.path) {
                    outputs.append(out)
                }
                start = end; part += 1
            }
            DispatchQueue.main.async {
                completion(outputs.isEmpty ? .failure(ToolError.failed("Split failed")) : .success(outputs))
            }
        }
    }

    // MARK: - Convert & optimize

    static func imagesToPDF(_ images: [UIImage], pageW: CGFloat, pageH: CGFloat,
                            margin: CGFloat, fill: Bool,
                            completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Images")
        queue.async {
            let datas = images.compactMap { $0.jpegData(compressionQuality: 0.9) }
            let ok = !datas.isEmpty && MuDocument.images(toPDF: datas, toPath: out.path,
                                                         pageWidth: pageW, pageHeight: pageH,
                                                         margin: margin, fill: fill)
            DispatchQueue.main.async { completion(ok ? .success(out) : .failure(ToolError.failed("Could not build PDF"))) }
        }
    }

    /// Convert to a single-file document format via MuPDF's document writer.
    /// `options` is a MuPDF writer option string; `pages` limits the page set.
    static func convertDoc(_ input: URL, format: String, ext: String,
                           options: String?, pages: [Int]?,
                           completion: @escaping (Result<URL, Error>) -> Void) {
        let base = input.deletingPathExtension().lastPathComponent
        let out = tempOutput(base, ext: ext)
        run(completion) {
            MuDocument.convertPDF(atPath: input.path, toPath: out.path, format: format,
                                  options: options,
                                  pages: pages?.map { NSNumber(value: $0) }) ? out : nil
        }
    }

    static func compress(_ input: URL, maxDPI: Int, quality: Int,
                         completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Compressed")
        run(completion) {
            MuDocument.compressPDF(atPath: input.path, toPath: out.path,
                                   maxDPI: maxDPI, jpegQuality: quality) ? out : nil
        }
    }

    static func stripJS(_ input: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("NoJS")
        queue.async {
            let n = MuDocument.stripJavaScript(atPath: input.path, toPath: out.path)
            DispatchQueue.main.async {
                n >= 0 ? completion(.success(out)) : completion(.failure(ToolError.failed("Couldn't strip scripts")))
            }
        }
    }

    static func setPageLabels(_ input: URL, style: Int, prefix: String, start: Int,
                              completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Labeled")
        run(completion) {
            MuDocument.applyPageLabels(atPath: input.path, toPath: out.path,
                                     style: style, prefix: prefix, start: start) ? out : nil
        }
    }

    static func grayscale(_ input: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Grayscale")
        run(completion) { MuDocument.grayscalePDF(atPath: input.path, toPath: out.path) ? out : nil }
    }

    /// PowerPoint/Word/Excel (Office Open XML) → PDF via MuPDF's office handler.
    static func officeToPDF(_ input: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput(input.deletingPathExtension().lastPathComponent)
        run(completion) {
            MuDocument.convertOfficeToPDF(atPath: input.path, toPath: out.path) ? out : nil
        }
    }

    static func linearize(_ input: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("FastWeb")
        run(completion) { MuDocument.linearizePDF(atPath: input.path, toPath: out.path) ? out : nil }
    }

    static func repairPDF(_ input: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Repaired")
        run(completion) { MuDocument.repairPDF(atPath: input.path, toPath: out.path) ? out : nil }
    }

    static func flatten(_ input: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Flattened")
        run(completion) { MuDocument.flattenPDF(atPath: input.path, toPath: out.path) ? out : nil }
    }

    static func deskew(_ input: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Deskewed")
        run(completion) { MuDocument.deskewPDF(atPath: input.path, toPath: out.path) ? out : nil }
    }

    static func permissions(_ input: URL, completion: @escaping ([String: Bool]) -> Void) {
        queue.async {
            let d = MuDocument.permissions(atPath: input.path)
            let m = d.reduce(into: [String: Bool]()) { $0[$1.key] = $1.value.boolValue }
            DispatchQueue.main.async { completion(m) }
        }
    }

    static func watermark(_ input: URL, text: String, opacity: CGFloat, fontSize: CGFloat,
                          diagonal: Bool, rgb: (CGFloat, CGFloat, CGFloat), pages: [Int]?,
                          completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Watermarked")
        run(completion) {
            MuDocument.watermarkPDF(atPath: input.path, toPath: out.path, text: text,
                                    opacity: opacity, fontSize: fontSize, diagonal: diagonal,
                                    red: rgb.0, green: rgb.1, blue: rgb.2,
                                    pages: pages?.map { NSNumber(value: $0) }) ? out : nil
        }
    }

    static func pageNumbers(_ input: URL, labels: [String], position: Int, fontSize: CGFloat,
                            completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Numbered")
        run(completion) {
            MuDocument.pageNumbersPDF(atPath: input.path, toPath: out.path,
                                      labels: labels, position: position, fontSize: fontSize) ? out : nil
        }
    }

    /// Render typed text (with an optional title) into a paginated PDF.
    static func textToPDF(_ text: String, title: String,
                          completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Text")
        queue.async {
            let html = buildHTML(text: text, title: title)
            let ok = MuDocument.buildPDF(atPath: out.path, fromHTML: html,
                                         pageWidth: 595, pageHeight: 842, margin: 56, fontSize: 12)
            DispatchQueue.main.async {
                completion(ok ? .success(out) : .failure(ToolError.failed("Couldn't create PDF")))
            }
        }
    }

    private static func buildHTML(text: String, title: String) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
             .replacingOccurrences(of: "<", with: "&lt;")
             .replacingOccurrences(of: ">", with: "&gt;")
        }
        let body = text.components(separatedBy: "\n").map { line in
            line.trimmingCharacters(in: .whitespaces).isEmpty ? "<p>&nbsp;</p>" : "<p>\(esc(line))</p>"
        }.joined()
        let h = title.isEmpty ? "" : "<h1>\(esc(title))</h1>"
        return "<html><head><style>body{font-family:sans-serif;line-height:1.45;}h1{font-size:1.7em;margin:0 0 12px;}p{margin:0 0 7px;}</style></head><body>\(h)\(body)</body></html>"
    }

    /// Set the crop box to `rect` (top-left page points) on `pages` (nil = all).
    static func crop(_ input: URL, rect: CGRect, pages: [Int]?,
                     completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Cropped")
        run(completion) {
            MuDocument.cropPDF(atPath: input.path, toPath: out.path, rect: rect,
                               pages: pages?.map { NSNumber(value: $0) }) ? out : nil
        }
    }

    static func autoTrim(_ input: URL, margin: CGFloat,
                         completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Trimmed")
        run(completion) {
            MuDocument.autoTrimPDF(atPath: input.path, toPath: out.path, margin: margin) ? out : nil
        }
    }

    /// Render each page to a PNG image file at `dpi`.
    static func pdfToImages(_ input: URL, dpi: Int,
                            completion: @escaping (Result<[URL], Error>) -> Void) {
        queue.async {
            guard let doc = MuDocument(path: input.path) else {
                DispatchQueue.main.async { completion(.failure(ToolError.failed("Open failed"))) }; return
            }
            let n = doc.pageCount
            let scale = CGFloat(dpi) / 72.0
            var urls: [URL] = []
            for i in 0..<n {
                let size = doc.size(ofPage: i)
                let s = size.width > 0 ? scale : 1
                if let img = doc.renderPage(i, scale: s), let data = img.pngData() {
                    let u = FileManager.default.temporaryDirectory
                        .appendingPathComponent("page-\(i + 1)-\(UUID().uuidString.prefix(4)).png")
                    try? data.write(to: u); urls.append(u)
                }
            }
            DispatchQueue.main.async {
                completion(urls.isEmpty ? .failure(ToolError.failed("Render failed")) : .success(urls))
            }
        }
    }

    /// Pull every distinct embedded image out of a PDF (decoded UIImages).
    static func extractImages(_ input: URL, completion: @escaping ([UIImage]) -> Void) {
        queue.async {
            let datas = MuDocument.extractImages(fromPath: input.path)
            let imgs = datas.compactMap { UIImage(data: $0) }
            DispatchQueue.main.async { completion(imgs) }
        }
    }

    static func fileSize(_ url: URL) -> Int {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? Int) ?? 0
    }

    // MARK: - Metadata / Redact / Outline

    static func metadata(_ input: URL, completion: @escaping ([String: String]) -> Void) {
        queue.async {
            let d = MuDocument.metadata(atPath: input.path)
            DispatchQueue.main.async { completion(d) }
        }
    }

    static func setMetadata(_ input: URL, metadata: [String: String],
                            completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Metadata")
        run(completion) { MuDocument.writeMetadata(atPath: input.path, toPath: out.path, metadata: metadata) ? out : nil }
    }

    static func redactText(_ input: URL, text: String,
                           completion: @escaping (Result<(url: URL, count: Int), Error>) -> Void) {
        let out = tempOutput("Redacted")
        queue.async {
            let n = MuDocument.redactText(atPath: input.path, toPath: out.path, text: text)
            DispatchQueue.main.async {
                if n >= 0 { completion(.success((out, n))) }
                else { completion(.failure(ToolError.failed("Redaction failed"))) }
            }
        }
    }

    static func outline(_ input: URL, completion: @escaping ([MuBookmark]) -> Void) {
        queue.async {
            let b = MuDocument.outline(atPath: input.path)
            DispatchQueue.main.async { completion(b) }
        }
    }

    static func links(_ input: URL, completion: @escaping ([MuLink]) -> Void) {
        queue.async { let l = MuDocument.links(atPath: input.path); DispatchQueue.main.async { completion(l) } }
    }

    static func removeLinks(_ input: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("NoLinks")
        run(completion) { MuDocument.removeLinks(atPath: input.path, toPath: out.path) ? out : nil }
    }

    static func attachments(_ input: URL, completion: @escaping ([MuAttachment]) -> Void) {
        queue.async { let a = MuDocument.attachments(atPath: input.path); DispatchQueue.main.async { completion(a) } }
    }

    static func addAttachment(_ input: URL, data: Data, name: String,
                              completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Attached")
        run(completion) { MuDocument.addAttachment(atPath: input.path, toPath: out.path, data: data, name: name) ? out : nil }
    }

    static func extractAttachment(_ input: URL, index: Int, name: String,
                                  completion: @escaping (URL?) -> Void) {
        // `name` is the attachment's filename from inside the (untrusted) PDF.
        // Reduce it to a bare filename so a crafted name like "../../foo" can't
        // escape the temp directory (appendingPathComponent does NOT strip "..").
        let base = (name as NSString).lastPathComponent.replacingOccurrences(of: "/", with: "-")
        let safe = (base.isEmpty || base == "." || base == "..") ? "attachment" : base
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(safe)
        queue.async {
            let ok = MuDocument.extractAttachment(atPath: input.path, index: index, toPath: out.path)
            DispatchQueue.main.async { completion(ok ? out : nil) }
        }
    }

    // MARK: - Digital signature

    static func signingAvailable() -> Bool { MuDocument.signingAvailable() }

    static var signerP12Path: String? { Bundle.main.path(forResource: "signer", ofType: "p12") }

    static func sign(_ input: URL, page: Int, rect: CGRect, reason: String, location: String,
                     graphicPNG: Data? = nil,
                     completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Signed")
        let p12 = signerP12Path ?? ""
        run(completion) {
            MuDocument.signPDF(atPath: input.path, toPath: out.path, p12Path: p12, password: "editor",
                               page: page, rect: rect, reason: reason, location: location,
                               graphicPNG: graphicPNG) ? out : nil
        }
    }

    // MARK: - Forms

    static func formFields(_ input: URL, completion: @escaping ([MuFormField]) -> Void) {
        queue.async {
            let fields = MuDocument.formFields(atPath: input.path)
            DispatchQueue.main.async { completion(fields) }
        }
    }

    static func fillForm(_ input: URL, values: [Int: String],
                         completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Filled")
        run(completion) {
            var dict = [NSNumber: String]()
            for (k, v) in values { dict[NSNumber(value: k)] = v }
            return MuDocument.fillForm(atPath: input.path, toPath: out.path, values: dict) ? out : nil
        }
    }

    // MARK: - Fill & Sign

    /// One element to flatten onto the PDF. `rect` is in top-left page points.
    struct PlacedStamp { let page: Int; let rect: CGRect; let image: UIImage }

    static func fillSign(_ input: URL, stamps: [PlacedStamp],
                         completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("Signed")
        queue.async {
            let mu: [MuStamp] = stamps.compactMap { s in
                guard let png = s.image.pngData() else { return nil }
                let m = MuStamp(); m.page = s.page; m.rect = s.rect; m.imageData = png; return m
            }
            let ok = !mu.isEmpty && MuDocument.stampPDF(atPath: input.path, toPath: out.path, stamps: mu)
            DispatchQueue.main.async {
                completion(ok ? .success(out) : .failure(ToolError.failed("Couldn't apply marks")))
            }
        }
    }

    // MARK: - OCR (make scanned PDFs searchable)

    /// Cancellation token for a running OCR job.
    final class OCRCanceller { var cancelled = false }

    /// Whether OCR (Tesseract) is compiled into the linked MuPDF.
    static func ocrAvailable() -> Bool { MuDocument.ocrAvailable() }

    /// Directory that holds `<language>.traineddata`, shipped in the app bundle.
    static var tessdataDir: String? {
        if let u = Bundle.main.url(forResource: "eng", withExtension: "traineddata", subdirectory: "tessdata") {
            return u.deletingLastPathComponent().path
        }
        if let u = Bundle.main.url(forResource: "eng", withExtension: "traineddata") {
            return u.deletingLastPathComponent().path
        }
        return nil
    }

    /// Languages we ship a trained-data file for.
    static var ocrLanguages: [String] {
        guard let dir = tessdataDir,
              let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return ["eng"] }
        let langs = files.filter { $0.hasSuffix(".traineddata") }
            .map { String($0.dropLast(".traineddata".count)) }.sorted()
        return langs.isEmpty ? ["eng"] : langs
    }

    /// OCR the whole document into a searchable PDF. `onProgress` is delivered on
    /// the main thread with 0…1 completion; set `canceller.cancelled` to stop.
    static func ocr(_ input: URL, language: String = "eng", resolution: Int = 200,
                    canceller: OCRCanceller? = nil,
                    onProgress: ((Double) -> Void)? = nil,
                    completion: @escaping (Result<URL, Error>) -> Void) {
        let out = tempOutput("OCR")
        let dir = tessdataDir ?? ""
        queue.async {
            let block: (@convention(block) (Int32, Int32, Int32) -> Bool)? =
                (onProgress != nil || canceller != nil) ? { page, count, percent in
                    if let onProgress {
                        let frac = (Double(page) + Double(percent) / 100.0) / Double(max(Int(count), 1))
                        DispatchQueue.main.async { onProgress(min(max(frac, 0), 1)) }
                    }
                    return !(canceller?.cancelled ?? false)
                } : nil
            let ok = MuDocument.ocrPDF(atPath: input.path, toPath: out.path,
                                       language: language, dataDir: dir,
                                       resolution: resolution, progress: block)
            DispatchQueue.main.async {
                if canceller?.cancelled == true { completion(.failure(ToolError.failed("Cancelled"))) }
                else { completion(ok ? .success(out) : .failure(ToolError.failed("OCR failed"))) }
            }
        }
    }

    /// OCR a single page and return the recognised text (for a live preview).
    static func ocrPageText(_ input: URL, page: Int, language: String = "eng",
                            resolution: Int = 200,
                            completion: @escaping (String?) -> Void) {
        let dir = tessdataDir ?? ""
        queue.async {
            let txt = MuDocument.ocrPageText(atPath: input.path, page: page,
                                             language: language, dataDir: dir, resolution: resolution)
            DispatchQueue.main.async { completion(txt) }
        }
    }

    // MARK: - Helper

    private static func run(_ completion: @escaping (Result<URL, Error>) -> Void,
                            _ work: @escaping () -> URL?) {
        queue.async {
            let result = work()
            DispatchQueue.main.async {
                if let url = result { completion(.success(url)) }
                else { completion(.failure(ToolError.failed("Operation failed"))) }
            }
        }
    }
}
