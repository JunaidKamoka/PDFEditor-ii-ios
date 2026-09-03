//
//  EditorModel.swift
//  Owns the MuPDF document, the active editing tool, and a cache of rendered
//  page images. All MuPDF work happens on a background queue; the bridge
//  serializes access internally.
//

import SwiftUI
import UIKit

enum EditTool: String, CaseIterable, Identifiable {
    case pan        = "Pan"
    case highlight  = "Highlight"
    case underline  = "Underline"
    case strike     = "Strike"
    case squiggly   = "Squiggly"
    case stamp      = "Stamp"
    case sign       = "Sign"
    case image      = "Image"
    case ink        = "Draw"
    case rect       = "Box"
    case oval       = "Circle"
    case line       = "Line"
    case arrow      = "Arrow"
    case polygon    = "Polygon"
    case whiteout   = "Whiteout"
    case text       = "Text"
    case note       = "Note"
    case editText   = "Edit"
    case erase      = "Redact"

    var id: String { rawValue }

    /// Phosphor glyph for this tool (custom line icons, not SF Symbols).
    var phGlyph: String {
        switch self {
        case .pan:       return PH.hand
        case .highlight: return PH.highlighter
        case .underline: return PH.underline
        case .strike:    return PH.strike
        case .squiggly:  return PH.textT
        case .stamp:     return PH.seal
        case .sign:      return PH.sign
        case .image:     return PH.image
        case .ink:       return PH.draw
        case .rect:      return PH.box
        case .oval:      return PH.circle
        case .line:      return PH.minus
        case .arrow:     return PH.caretRight
        case .polygon:   return PH.polygon
        case .whiteout:  return PH.selection
        case .text:      return PH.note
        case .note:      return PH.comment
        case .editText:  return PH.pencil
        case .erase:     return PH.redact
        }
    }

    /// Tools that act on the page's real content (not annotations).
    var isContentTool: Bool { self == .editText || self == .erase }

    /// Tools where a TAP on an existing annotation selects it (a drag still draws or
    /// scrolls) — every markup/draw tool AND Pan, so after Done (which returns to Pan)
    /// the just-drawn shape stays tappable. (Text/Note place; Erase/Whiteout are wipes.)
    var allowsAnnotSelect: Bool {
        switch self {
        case .text, .note, .polygon, .erase, .whiteout: return false
        default: return true
        }
    }

    /// Tools whose colour/width the user sets (drawing + text) — the focused add bar
    /// keeps a slim colour strip for these; placement tools (sign/stamp/image) don't.
    var usesColor: Bool {
        switch self {
        case .highlight, .underline, .strike, .squiggly,
             .ink, .rect, .oval, .line, .arrow, .polygon, .text: return true
        default: return false
        }
    }

    /// A markup "add" action (anything that puts something on the page) — drives the
    /// focused add flow (hide bars, show Done). Pan/editText are not add actions.
    var isAddAction: Bool { self != .pan && self != .editText }

    /// Tap-to-place tools: a tap on empty page places the item there (via didTapText).
    var isPlacement: Bool {
        self == .stamp || self == .sign || self == .image || self == .text || self == .note
    }

    /// Tools driven by a one-finger DRAG (stroke / rubber-band / wipe). For these
    /// the page scroll must require two fingers so the drag draws instead of
    /// scrolling. Tap-to-place tools (.text, .stamp), .editText (tap a block) and
    /// .pan all keep one-finger scrolling.
    var usesDragGesture: Bool {
        switch self {
        case .highlight, .underline, .strike, .squiggly,
             .ink, .rect, .oval, .line, .arrow, .erase, .whiteout: return true
        case .pan, .stamp, .sign, .image, .text, .note, .polygon, .editText: return false
        }
    }
}

/// An existing annotation on a page, exposed to the canvas so it can be selected,
/// moved, resized, and deleted. `rect` is in top-left page-point space.
struct AnnotInfo: Identifiable, Equatable {
    let index: Int          // position in the page's annotation list
    let rect: CGRect
    let kind: Int           // raw pdf_annot_type
    let resizable: Bool     // stamp / square / circle / free-text resize freely
    var id: Int { index }
}

/// A reference to the currently-selected annotation (page + list index), surfaced
/// from the canvas so the toolbar can offer a restyle (recolour / re-stroke) control.
struct AnnotRef: Equatable { let page: Int; let index: Int }

@MainActor
final class EditorModel: ObservableObject {
    @Published var tool: EditTool = .pan
    @Published var color: Color = .yellow
    @Published var lineWidth: CGFloat = 2.0
    @Published var selectedAnnotRef: AnnotRef?      // the selected annotation (for restyle)
    /// One-shot request for the canvas to select a just-placed annotation (image /
    /// signature / stamp / text / note) so its move/resize handles + delete chip
    /// appear without an extra tap. Token-stamped: SwiftUI re-applies view state
    /// every render pass, so the canvas honours each request exactly once.
    struct AutoSelect: Equatable { let page: Int; let index: Int; let token: Int }
    @Published var autoSelect: AutoSelect?
    private var armAutoSelectPage: Int?             // set just before the post-placement loadAnnots
    private var autoSelectSeq = 0
    @Published var openFailed = false               // document couldn't be opened (corrupt/encrypted/empty)
    @Published var pageCount: Int = 0
    @Published var images: [Int: UIImage] = [:]
    /// Page currently being inline-edited. Its rendered image is never evicted by
    /// setVisible, so scrolling away can't tear down the live text editor / lose the edit.
    var editingPage: Int? = nil
    @Published var pageSizes: [Int: CGSize] = [:]
    @Published var blocksByPage: [Int: [MuTextBlock]] = [:]
    @Published var annotsByPage: [Int: [AnnotInfo]] = [:]   // existing annotations, for select/move/resize/delete
    @Published var status: String = ""
    @Published var documentTitle: String = "Document"

    // Find / search
    @Published var searchHitsByPage: [Int: [CGRect]] = [:]
    @Published var searchMatches: [(page: Int, rect: CGRect)] = []
    @Published var searchIndex: Int = -1
    var currentMatch: (page: Int, rect: CGRect)? {
        (searchIndex >= 0 && searchIndex < searchMatches.count) ? searchMatches[searchIndex] : nil
    }
    @Published var isReady: Bool = false
    @Published var hasUnsavedChanges = false
    @Published var canUndo = false
    @Published var canRedo = false

    private var doc: MuDocument?
    private let work = DispatchQueue(label: "mupdf.worker", qos: .userInitiated)
    private var renderedWidth: [Int: CGFloat] = [:]
    private var workingURL: URL!
    // Render coalescing: a fast scroll-indicator drag on a huge document fires
    // setVisible dozens of times/sec. We render only the LATEST visible range,
    // rate-limited, so we never queue thousands of page renders (which exhausted
    // memory and crashed the app).
    private var renderPassScheduled = false
    private var latestVisible: (range: ClosedRange<Int>, width: CGFloat)?

    /// RGB components of the active color, 0...1.
    var rgb: (CGFloat, CGFloat, CGFloat) {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b)
    }

    func open(bundledPDF name: String) {
        // Copy the bundled sample into Documents so it is writable, then open.
        guard let src = Bundle.main.url(forResource: name, withExtension: "pdf") else {
            status = "Bundled \(name).pdf not found"
            return
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dst = docs.appendingPathComponent("\(name).pdf")
        try? FileManager.default.removeItem(at: dst)
        do {
            try FileManager.default.copyItem(at: src, to: dst)
        } catch {
            status = "Copy failed: \(error.localizedDescription)"
            return
        }
        openFile(at: dst)
    }

    func openFile(at url: URL) {
        workingURL = url
        documentTitle = url.deletingPathExtension().lastPathComponent
        work.async { [weak self] in
            let d = MuDocument(path: url.path)
            let count = d?.pageCount ?? 0
            DispatchQueue.main.async {
                self?.doc = d
                self?.pageCount = count
                self?.isReady = (d != nil)
                self?.openFailed = (d == nil || count == 0)
                self?.status = d == nil ? "Failed to open document" : "\(count) pages"
            }
        }
    }

    func pageSize(_ index: Int) -> CGSize {
        pageSizes[index] ?? CGSize(width: 612, height: 792)
    }

    /// Caps the longest rendered pixel dimension so one page can't blow up memory
    /// (huge or malformed mediaboxes, high zoom). ~2200px is crisp on phones.
    private let maxRenderDimension: CGFloat = 2200

    /// Renders a page sized to fit `width` view-points wide, if not already done.
    func ensureRender(_ index: Int, width: CGFloat) {
        guard let doc, width > 0, index >= 0, index < pageCount else { return }
        if renderedWidth[index] == width, images[index] != nil { return }
        renderedWidth[index] = width
        let screenScale = UIScreen.main.scale
        let maxDim = maxRenderDimension
        work.async { [weak self] in
            let size = doc.size(ofPage: index)
            let pageWidth = max(size.width, 1), pageHeight = max(size.height, 1)
            var pixelScale = (width / pageWidth) * screenScale
            let longest = max(pageWidth, pageHeight) * pixelScale
            if longest > maxDim { pixelScale *= maxDim / longest }   // bound memory
            let t0 = Date()
            let img = doc.renderPage(index, scale: pixelScale)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            NSLog("[PDF] render page=\(index) size=\(Int(pageWidth))x\(Int(pageHeight)) scale=\(String(format: "%.2f", pixelScale)) px=\(Int(pageWidth*pixelScale))x\(Int(pageHeight*pixelScale)) \(ms)ms ok=\(img != nil)")
            DispatchQueue.main.async {
                guard let self else { return }
                if size.width > 0 { self.pageSizes[index] = size }
                // Discard the render if this page left the keep-window while it was
                // rendering. A fast scroll queues many renders that complete AFTER
                // the page scrolled away; without this guard they repopulate `images`
                // with off-screen pages that nothing evicts → out-of-memory on a
                // large document. The page re-renders if it scrolls back into view.
                guard self.renderedWidth[index] == width else { return }
                if let img { self.images[index] = img }
            }
        }
    }

    /// Frees pages outside a small keep-window immediately, then renders the latest
    /// visible range (coalesced). Eviction is synchronous so memory stays bounded
    /// even while the user flings the scroll indicator through a 1000+ page document;
    /// rendering is throttled so a rapid scrub can't queue an unbounded render storm.
    func setVisible(_ range: ClosedRange<Int>, width: CGFloat) {
        guard pageCount > 0, width > 0 else { return }
        let keepLo = max(0, range.lowerBound - 2)
        let keepHi = min(pageCount - 1, range.upperBound + 2)
        for i in Array(images.keys) where (i < keepLo || i > keepHi) && i != editingPage {
            images[i] = nil; renderedWidth[i] = nil
        }
        for i in Array(blocksByPage.keys) where (i < keepLo || i > keepHi) && i != editingPage {
            blocksByPage[i] = nil
        }
        // annotsByPage was never evicted — on a huge document in Edit/Stamp mode it
        // grew without bound as you scrolled. Evict it on the same window.
        for i in Array(annotsByPage.keys) where (i < keepLo || i > keepHi) && i != editingPage {
            annotsByPage[i] = nil
        }
        latestVisible = (range, width)
        scheduleRenderPass()
    }

    /// Renders the latest visible range, leading + trailing throttled: the first
    /// paint is immediate, but a burst of scroll events collapses into ~2 passes per
    /// window instead of one render per event — so a fast scrub stays bounded.
    private func scheduleRenderPass() {
        guard !renderPassScheduled, let lv = latestVisible else { return }
        renderPassScheduled = true
        renderVisible(lv.range, lv.width)                       // leading edge: paint now
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            self.renderPassScheduled = false
            if let lv2 = self.latestVisible { self.renderVisible(lv2.range, lv2.width) }   // trailing edge
        }
    }

    private func renderVisible(_ range: ClosedRange<Int>, _ width: CGFloat) {
        let lo = max(0, range.lowerBound - 1)
        let hi = min(pageCount - 1, range.upperBound + 1)
        guard lo <= hi else { return }
        for i in lo...hi {
            ensureRender(i, width: width)
            if tool == .editText { ensureBlocks(i) }
            // Existing annotations for Edit (manipulate any annot) and the placement
            // tools (stamp/sign/image) so a just-placed item can be re-selected.
            if tool.allowsAnnotSelect, annotsByPage[i] == nil { loadAnnots(i) }
        }
    }

    private func reRender(_ index: Int) {
        guard let width = renderedWidth[index] else { return }
        renderedWidth[index] = nil
        ensureRender(index, width: width)
    }

    // MARK: - Editing (geometry is in top-left page-point space)

    func addInk(page: Int, points: [CGPoint]) {
        guard let doc else { return }
        let (r, g, b) = rgb
        let w = lineWidth
        let values = points.map { NSValue(cgPoint: $0) }
        work.async { [weak self] in
            let ok = doc.addInk(onPage: page, points: values, red: r, green: g, blue: b, width: w)
            DispatchQueue.main.async { self?.afterEdit(page, ok, "Ink") }
        }
    }

    func addMarkup(page: Int, rect: CGRect) {
        guard let doc else { return }
        let kind: MuAnnotKind
        switch tool {
        case .underline: kind = .underline
        case .strike:    kind = .strikeOut
        case .squiggly:  kind = .squiggly
        default:         kind = .highlight
        }
        let (r, g, b) = rgb
        work.async { [weak self] in
            let ok = doc.addMarkup(kind, onPage: page, rect: rect, red: r, green: g, blue: b)
            DispatchQueue.main.async { self?.afterEdit(page, ok, "Markup") }
        }
    }

    func addRect(page: Int, rect: CGRect) {
        guard let doc else { return }
        let (r, g, b) = rgb
        let w = lineWidth
        work.async { [weak self] in
            let ok = doc.addSquare(onPage: page, rect: rect, red: r, green: g, blue: b, width: w)
            DispatchQueue.main.async { self?.afterEdit(page, ok, "Box") }
        }
    }

    /// Box vs. circle, chosen by the active tool (both arrive as a dragged rect).
    func addShape(page: Int, rect: CGRect) {
        if tool == .oval { addCircle(page: page, rect: rect) } else { addRect(page: page, rect: rect) }
    }

    func addCircle(page: Int, rect: CGRect) {
        guard let doc else { return }
        let (r, g, b) = rgb
        let w = lineWidth
        work.async { [weak self] in
            let ok = doc.addCircle(onPage: page, rect: rect, red: r, green: g, blue: b, width: w)
            DispatchQueue.main.async { self?.afterEdit(page, ok, "Circle") }
        }
    }

    func addLine(page: Int, from a: CGPoint, to b: CGPoint, arrow: Bool) {
        guard let doc else { return }
        let (cr, cg, cb) = rgb
        let w = max(lineWidth, 1)
        work.async { [weak self] in
            let ok = doc.addLine(onPage: page, from: a, to: b, red: cr, green: cg, blue: cb, width: w, arrow: arrow)
            DispatchQueue.main.async { self?.afterEdit(page, ok, arrow ? "Arrow" : "Line") }
        }
    }

    /// Places a drawn/typed signature as a movable, resizable stamp annotation.
    func addSignature(page: Int, at point: CGPoint, image: UIImage) {
        addImageStamp(page: page, at: point, image: image, maxSize: 200, label: "Signature")
    }

    /// Places the signature at the same spot on EVERY page (the per-page vs
    /// all-pages choice the sign flow offers). `page` is the page on screen —
    /// it gets the refreshed annots + auto-select; the rest re-render lazily.
    func addSignatureAllPages(page: Int, at point: CGPoint, image: UIImage) {
        guard let doc, let data = image.pngData() ?? image.jpegData(compressionQuality: 0.92) else { return }
        let n = pageCount
        work.async { [weak self] in
            var ok = false
            for p in 0..<n {
                if doc.addImageStamp(onPage: p, point: point, imageData: data, maxSize: 200) { ok = true }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.afterEdit(page, ok, "Signature")
                // afterEdit refreshed the visible page; the stamp landed on EVERY
                // page, so refresh the rest of the cached window too.
                for p in Array(self.images.keys) where p != page { self.reRender(p) }
                for p in Array(self.annotsByPage.keys) where p != page { self.loadAnnots(p, force: true) }
            }
        }
    }

    /// Places a photo as a movable, resizable stamp annotation.
    func addImage(page: Int, at point: CGPoint, image: UIImage) {
        addImageStamp(page: page, at: point, image: image, maxSize: 280, label: "Image")
    }

    /// Places a rendered stamp (template or custom) as a movable annotation.
    func addStampImage(page: Int, at point: CGPoint, image: UIImage) {
        addImageStamp(page: page, at: point, image: image, maxSize: 240, label: "Stamp")
    }

    private func addImageStamp(page: Int, at point: CGPoint, image: UIImage,
                               maxSize: CGFloat, label: String) {
        guard let doc, let data = image.pngData() ?? image.jpegData(compressionQuality: 0.92) else { return }
        work.async { [weak self] in
            let ok = doc.addImageStamp(onPage: page, point: point, imageData: data, maxSize: maxSize)
            DispatchQueue.main.async { self?.afterEdit(page, ok, label) }
        }
    }

    /// Covers a region with an opaque white box (whiteout), as a movable annotation.
    func addWhiteout(page: Int, rect: CGRect) {
        guard let doc else { return }
        work.async { [weak self] in
            let ok = doc.addWhiteout(onPage: page, rect: rect)
            DispatchQueue.main.async { self?.afterEdit(page, ok, "Whiteout") }
        }
    }

    /// Adds a polygon (straight or cloudy) through the given page-point vertices.
    func addPolygon(page: Int, points: [CGPoint], cloud: Bool) {
        guard let doc, points.count >= 2 else { return }
        let (r, g, b) = rgb
        let w = lineWidth
        let values = points.map { NSValue(cgPoint: $0) }
        work.async { [weak self] in
            let ok = doc.addPolygon(onPage: page, points: values, red: r, green: g, blue: b, width: w, cloud: cloud)
            DispatchQueue.main.async { self?.afterEdit(page, ok, cloud ? "Cloud" : "Polygon") }
        }
    }

    // MARK: - Existing-annotation manipulation (select / move / resize / delete)

    /// Loads the page's annotations (stamps, shapes, lines, notes, markup) so the
    /// canvas can let the user select and manipulate them in Edit mode.
    func loadAnnots(_ page: Int, force: Bool = false) {
        guard let doc else { return }
        work.async { [weak self] in
            let list = doc.annotations(onPage: page)
            let infos = list.map { AnnotInfo(index: $0.index, rect: $0.rect,
                                             kind: $0.kind, resizable: $0.resizable) }
            DispatchQueue.main.async {
                guard let self else { return }
                // `force` (called right after an edit) trusts the caller that the page is
                // live. Without it, reRender() momentarily nils renderedWidth, so this
                // guard would skip and the just-drawn annotation would be unselectable.
                guard force || self.renderedWidth[page] != nil else { return }   // else: page evicted mid-load
                self.annotsByPage[page] = infos
                // A placement armed an auto-select: target the newest annotation now
                // that the refreshed list (which includes it) is published.
                if self.armAutoSelectPage == page {
                    self.armAutoSelectPage = nil
                    if let last = infos.last {
                        self.autoSelectSeq += 1
                        self.autoSelect = AutoSelect(page: page, index: last.index, token: self.autoSelectSeq)
                    }
                }
            }
        }
    }

    func moveAnnot(page: Int, index: Int, by delta: CGPoint) {
        guard let doc else { return }
        work.async { [weak self] in
            let ok = doc.moveAnnotation(index, onPage: page, by: delta)
            DispatchQueue.main.async { self?.afterAnnotEdit(page, ok, "Moved") }
        }
    }

    func resizeAnnot(page: Int, index: Int, to rect: CGRect) {
        guard let doc else { return }
        work.async { [weak self] in
            let ok = doc.resizeAnnotation(index, onPage: page, rect: rect)
            DispatchQueue.main.async { self?.afterAnnotEdit(page, ok, "Resized") }
        }
    }

    func deleteAnnot(page: Int, index: Int) {
        guard let doc else { return }
        work.async { [weak self] in
            let ok = doc.deleteAnnotation(index, onPage: page)
            DispatchQueue.main.async { self?.afterAnnotEdit(page, ok, "Deleted") }
        }
    }

    private func afterAnnotEdit(_ page: Int, _ ok: Bool, _ label: String) {
        status = ok ? label : "\(label) failed"
        if ok { hasUnsavedChanges = true }
        reRender(page)
        loadAnnots(page)          // refresh rects so the canvas selection stays aligned
        refreshUndoState()
    }

    // MARK: - Find

    func runSearch(_ needle: String) {
        let term = needle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let doc, !term.isEmpty else { clearSearch(); return }
        let n = doc.pageCount
        work.async { [weak self] in
            var byPage: [Int: [CGRect]] = [:]
            var flat: [(page: Int, rect: CGRect)] = []
            for p in 0..<n {
                let hits = doc.searchPage(p, needle: term)
                if !hits.isEmpty {
                    let rects = hits.map { $0.rect }
                    byPage[p] = rects
                    for r in rects { flat.append((page: p, rect: r)) }
                }
            }
            DispatchQueue.main.async {
                self?.searchHitsByPage = byPage
                self?.searchMatches = flat
                self?.searchIndex = flat.isEmpty ? -1 : 0
            }
        }
    }

    func clearSearch() { searchHitsByPage = [:]; searchMatches = []; searchIndex = -1 }
    func searchNext() { if !searchMatches.isEmpty { searchIndex = (searchIndex + 1) % searchMatches.count } }
    func searchPrev() { if !searchMatches.isEmpty { searchIndex = (searchIndex - 1 + searchMatches.count) % searchMatches.count } }

    func addText(page: Int, at point: CGPoint, text: String) {
        guard let doc, !text.isEmpty else { return }
        let (r, g, b) = rgb
        work.async { [weak self] in
            let ok = doc.addText(onPage: page, point: point, text: text,
                                 fontSize: 14, red: r, green: g, blue: b)
            DispatchQueue.main.async { self?.afterEdit(page, ok, "Text") }
        }
    }

    /// Drops a sticky-note comment icon carrying `text`.
    func addNote(page: Int, at point: CGPoint, text: String) {
        guard let doc, !text.isEmpty else { return }
        work.async { [weak self] in
            let ok = doc.addNote(onPage: page, point: point, text: text)
            DispatchQueue.main.async { self?.afterEdit(page, ok, "Note") }
        }
    }

    /// Recolours/re-strokes the selected annotation in place using the current
    /// colour (and, when `applyWidth`, the stroke slider — which doubles as a
    /// font-size control for free-text annotations).
    func restyleAnnot(page: Int, index: Int, applyWidth: Bool = true) {
        guard let doc else { return }
        let (r, g, b) = rgb
        let w = applyWidth ? lineWidth : 0
        work.async { [weak self] in
            let ok = doc.restyleAnnotation(index, onPage: page, red: r, green: g, blue: b, width: w)
            DispatchQueue.main.async { self?.afterAnnotEdit(page, ok, "Restyled") }
        }
    }

    /// Current text of an annotation (free text) — prefills the tap-to-edit prompt.
    func annotText(page: Int, index: Int) -> String {
        doc?.annotContents(index, onPage: page) ?? ""
    }

    /// Rewrites a placed text annotation's contents in place.
    func editTextAnnot(page: Int, index: Int, text: String) {
        guard let doc, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        work.async { [weak self] in
            let ok = doc.editFreeText(index, onPage: page, text: text)
            DispatchQueue.main.async { self?.afterAnnotEdit(page, ok, "Text updated") }
        }
    }

    /// Erases what's under the swipe. ADDED elements first: any annotation
    /// (drawing, pencil mark, shape, placed text…) intersecting the region is
    /// deleted outright. Only when nothing added is hit does it fall through to
    /// content-level redaction — so erasing your own mark never punches a hole
    /// in the document text beneath it.
    func erase(page: Int, rect: CGRect) {
        guard let doc else { return }
        work.async { [weak self] in
            let victims = doc.annotations(onPage: page)
                .filter { $0.rect.insetBy(dx: -2, dy: -2).intersects(rect) }
                .sorted { $0.index > $1.index }      // delete bottom-up: indexes shift
            var ok = false, label = "Redacted"
            if victims.isEmpty {
                ok = doc.redactRegion(onPage: page, rect: rect)
            } else {
                for v in victims {
                    if doc.deleteAnnotation(v.index, onPage: page) { ok = true }
                }
                label = "Erased"
            }
            DispatchQueue.main.async { self?.afterEdit(page, ok, label) }
        }
    }

    // MARK: - Section (text block) editing

    /// Fetches the page's text blocks (sections) for inline editing, once.
    func ensureBlocks(_ index: Int) {
        guard let doc, blocksByPage[index] == nil else { return }
        blocksByPage[index] = []   // mark in-flight
        work.async { [weak self] in
            let blocks = doc.textBlocks(onPage: index)
            DispatchQueue.main.async {
                guard let self else { return }
                // Drop if the page was evicted while its blocks loaded (huge-doc scroll).
                guard self.renderedWidth[index] != nil else { self.blocksByPage[index] = nil; return }
                self.blocksByPage[index] = blocks
            }
        }
    }

    func invalidateBlocks(_ index: Int) { blocksByPage[index] = nil }

    /// Commits an edited section. Each line stays on ONE line (no wrapping onto
    /// the next, which caused overlap); if the new text is wider than the
    /// original line, the font is shrunk just enough to fit. Anchored at the
    /// original baseline so nothing else shifts.
    func editBlock(page: Int, block: MuTextBlock, newText: String, familyID: String,
                   fontSize: CGFloat, bold: Bool, italic: Bool, color: Color, alignment: Int,
                   newRect: CGRect = .zero) {
        guard let doc else { return }
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let family = FontCatalog.family(id: familyID)
        // Preserve the source weight (e.g. Onest-ExtraBold) rather than a generic bold.
        let detected = FontWeight.detect(block.fontName ?? "")
        let weight: FontWeight = bold ? (detected.isBold ? detected : .bold) : .regular
        let fontFile = family.file(weight: weight, italic: italic)

        // The user can resize the edit box (handles) — lay text out in that box if
        // given, otherwise the original detected block.
        let layoutRect = (newRect.width > 1 && newRect.height > 1) ? newRect : block.rect
        // Anchor the redrawn line at the ORIGINAL glyph origin (baseline.x/.y), not
        // the edit box's bbox. The box round-trips through view coords + displayScale
        // and drifts a point or two — that drift is exactly the "the line jumped /
        // changed position" regression. Only a genuine drag (> tol) should move it.
        let tol: CGFloat = 2
        let rawDX = layoutRect.minX - block.rect.minX
        let rawDY = layoutRect.minY - block.rect.minY
        let dx = abs(rawDX) < tol ? 0 : rawDX
        let dy = abs(rawDY) < tol ? 0 : rawDY
        let adjBaseline = CGPoint(x: block.baseline.x + dx, y: block.baseline.y + dy)
        // Erase the original text region as well as the new box so nothing is left.
        let redactRect = block.rect.union(layoutRect)

        // Keep the original point size. Only shrink-to-fit when the user actually
        // narrowed the box with the handles — typing extra characters should let the
        // line extend to the right at full size, not silently shrink the whole line
        // (which reads as the font weight/size changing on a one-character edit).
        let maxWidth = max(layoutRect.width, 1)
        let boxNarrowed = layoutRect.width < block.rect.width - tol
        let probe = family.uiFont(weight: weight, italic: italic, size: fontSize)
        let widest = newText.components(separatedBy: "\n")
            .map { ($0 as NSString).size(withAttributes: [.font: probe]).width }.max() ?? 0
        var fitSize = fontSize
        if boxNarrowed, widest > maxWidth, widest > 0 { fitSize = max(6, fontSize * maxWidth / widest) }

        let measureFont = family.uiFont(weight: weight, italic: italic, size: fitSize)
        let specs = Self.layout(text: newText, in: layoutRect, baseline: adjBaseline,
                                font: measureFont, alignment: alignment)
        work.async { [weak self] in
            let ok = doc.replaceBlock(onPage: page, blockRect: redactRect, lines: specs,
                                      fontSize: fitSize, fontFile: fontFile,
                                      originalFontName: block.fontName ?? "",
                                      red: r, green: g, blue: b)
            DispatchQueue.main.async {
                guard let self else { return }
                self.status = ok ? "Section updated" : "Update failed"
                if ok { self.hasUnsavedChanges = true }   // mark dirty so Back prompts to save
                self.invalidateBlocks(page)
                self.reRender(page)
                self.ensureBlocks(page)
                self.refreshUndoState()
            }
        }
    }

    /// Lay out the text WITHOUT auto-wrapping (only explicit newlines split a
    /// line), anchored at the original baseline. This keeps an edited line on its
    /// own line — it never wraps onto and overlaps the line below.
    static func layout(text: String, in rect: CGRect, baseline: CGPoint,
                       font: UIFont, alignment: Int) -> [MuLineSpec] {
        let maxWidth = max(rect.width, 1)
        let lineHeight = font.lineHeight
        func width(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }

        let lines = text.components(separatedBy: "\n")
        return lines.enumerated().map { i, line in
            let lw = width(line)
            let x: CGFloat
            switch alignment {
            case 1:  x = rect.minX + (maxWidth - lw) / 2
            case 2:  x = rect.maxX - lw
            default: x = baseline.x   // every line keeps the original left edge
            }
            let spec = MuLineSpec()
            spec.text = line
            spec.x = x
            spec.baseline = baseline.y + CGFloat(i) * lineHeight   // anchor at original baseline
            return spec
        }
    }

    // MARK: - Undo / redo (PDF journal — every content edit is one step)

    func undo() {
        guard let doc else { return }
        work.async { [weak self] in
            let ok = doc.undo()
            DispatchQueue.main.async { self?.afterUndoRedo(ok, "Undo") }
        }
    }

    func redo() {
        guard let doc else { return }
        work.async { [weak self] in
            let ok = doc.redo()
            DispatchQueue.main.async { self?.afterUndoRedo(ok, "Redo") }
        }
    }

    private func afterUndoRedo(_ ok: Bool, _ label: String) {
        status = ok ? label : "Nothing to \(label.lowercased())"
        if ok {
            hasUnsavedChanges = true
            // A journal step can touch any page — refresh all live pages + blocks.
            for i in Array(images.keys) { reRender(i) }
            for i in Array(blocksByPage.keys) { invalidateBlocks(i); ensureBlocks(i) }
            // Annotation indexes are positional: an undone add/delete shifts every
            // index after it, so a stale cache would move/delete the WRONG annotation.
            for i in Array(annotsByPage.keys) { loadAnnots(i, force: true) }
            selectedAnnotRef = nil
        }
        refreshUndoState()
    }

    // MARK: - Image replace

    func replaceImage(page: Int, rect: CGRect, image: UIImage) {
        guard let doc else { return }
        guard let data = image.jpegData(compressionQuality: 0.9) ?? image.pngData() else { return }
        work.async { [weak self] in
            let ok = doc.replaceImage(onPage: page, rect: rect, imageData: data)
            DispatchQueue.main.async {
                self?.afterEdit(page, ok, "Image replaced")
                self?.invalidateBlocks(page); self?.ensureBlocks(page)
            }
        }
    }

    private func afterEdit(_ page: Int, _ ok: Bool, _ label: String) {
        // Labels that are already a completed phrase ("Erased", "Text replaced") read
        // wrong with " added" appended — only noun labels get the suffix.
        status = ok ? (label.hasSuffix("ed") ? label : "\(label) added") : "\(label) failed"
        if ok { hasUnsavedChanges = true }
        reRender(page)
        // Refresh the page's annotation list so a just-placed stamp/shape/note is
        // immediately selectable (move · resize · delete) without having to scroll
        // away and back first.
        if ok, tool.allowsAnnotSelect || tool.isPlacement || tool == .erase {
            if tool.isPlacement { armAutoSelectPage = page }   // select it once the list lands
            loadAnnots(page, force: true)                      // erase: drop deleted annots' boxes
        }
        // Content-level edits (redact/erase, image delete) change the page's text
        // blocks — refresh them or the deleted item lingers as an invisible, still-
        // tappable ghost block that blocks selection of what's behind it.
        if ok, tool.isContentTool {
            invalidateBlocks(page)
            if tool == .editText { ensureBlocks(page) }
        }
        // A successful placement hands back to Pan: the next tap then SELECTS a
        // signature/image/stamp (move · resize · delete) instead of dropping another
        // copy — so every placed item stays reachable, not just the newest one.
        if ok, tool.isPlacement { tool = .pan }
        refreshUndoState()
    }

    private func refreshUndoState() {
        guard let doc else { return }
        work.async { [weak self] in
            let u = doc.canUndo(), r = doc.canRedo()
            DispatchQueue.main.async { self?.canUndo = u; self?.canRedo = r }
        }
    }

    func save(completion: @escaping (Bool, URL?) -> Void) {
        guard let doc else { completion(false, nil); return }
        let url = workingURL!
        work.async {
            let ok = doc.save(toPath: url.path, incremental: false)
            DispatchQueue.main.async {
                self.status = ok ? "Saved" : (doc.lastError ?? "Save failed")
                if ok { self.hasUnsavedChanges = false }
                completion(ok, ok ? url : nil)
            }
        }
    }
}
