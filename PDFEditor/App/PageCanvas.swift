//
//  PageCanvas.swift
//  A UIKit view that displays a rendered page image and captures editing
//  gestures. In Edit mode it outlines the page's text blocks ("sections") and
//  lets you tap one to edit it in place with a UITextView + style toolbar.
//  Drawing/markup tools report results in TOP-LEFT page-point space.
//

import UIKit
import SwiftUI

protocol PageCanvasDelegate: AnyObject {
    func canvas(_ canvas: PageCanvasUIView, didDrawInk pagePoints: [CGPoint])
    func canvas(_ canvas: PageCanvasUIView, didDrawMarkup pageRect: CGRect)
    func canvas(_ canvas: PageCanvasUIView, didDrawRect pageRect: CGRect)
    func canvas(_ canvas: PageCanvasUIView, didDrawLine from: CGPoint, to: CGPoint, arrow: Bool)
    func canvas(_ canvas: PageCanvasUIView, didDrawPolygon pagePoints: [CGPoint])
    func canvas(_ canvas: PageCanvasUIView, didEraseRect pageRect: CGRect)
    func canvas(_ canvas: PageCanvasUIView, didAddWhiteout pageRect: CGRect)
    func canvas(_ canvas: PageCanvasUIView, didTapText pagePoint: CGPoint)
    func canvas(_ canvas: PageCanvasUIView, didEditBlock block: MuTextBlock, text: String,
                familyID: String, fontSize: CGFloat, bold: Bool, italic: Bool,
                color: UIColor, alignment: Int, newRect: CGRect)
    func canvas(_ canvas: PageCanvasUIView, didRequestReplaceImage pageRect: CGRect)
    func canvas(_ canvas: PageCanvasUIView, didResizeImageFrom oldRect: CGRect, to newRect: CGRect)
    // Existing-annotation manipulation (Edit mode). Geometry is page points.
    func canvas(_ canvas: PageCanvasUIView, didSelectAnnot index: Int?)
    func canvas(_ canvas: PageCanvasUIView, didMoveAnnot index: Int, by delta: CGPoint)
    func canvas(_ canvas: PageCanvasUIView, didResizeAnnot index: Int, to rect: CGRect)
    func canvas(_ canvas: PageCanvasUIView, didDeleteAnnot index: Int)
    func canvas(_ canvas: PageCanvasUIView, didRequestEditText index: Int)
}

final class PageCanvasUIView: UIView, UITextViewDelegate {
    weak var delegate: PageCanvasDelegate?

    var tool: EditTool = .pan
    var strokeColor: UIColor = .systemYellow
    var lineWidth: CGFloat = 2.0
    var pageSize: CGSize = CGSize(width: 612, height: 792)

    var image: UIImage? { didSet { imageView.image = image } }
    var searchHits: [CGRect] = [] { didSet { updateSearchOverlay() } }
    var currentHit: CGRect? = nil { didSet { updateSearchOverlay() } }
    var blocks: [MuTextBlock] = [] { didSet { updateBlockOutlines(); syncImageSelection() } }
    var showBlocks: Bool = false {
        didSet {
            // Only act on a real transition. updateUIView reassigns this every SwiftUI
            // render pass, and selecting an annotation publishes state (selectedAnnotRef)
            // that triggers a pass — an unguarded didSet would instantly deselect it.
            guard oldValue != showBlocks else { return }
            if !showBlocks {
                if textView != nil { endEditingUI() }
                deselectImage()
                deselectAnnot()
            }
            updateBlockOutlines()
        }
    }
    /// Existing annotations on this page, selectable/movable/resizable in Edit mode.
    var annots: [AnnotInfo] = [] { didSet { syncAnnotSelection() } }

    private let imageView = UIImageView()
    private let blockLayer = CAShapeLayer()
    private let searchLayer = CAShapeLayer()
    private let currentSearchLayer = CAShapeLayer()
    private let overlay = CAShapeLayer()
    private var inkPoints: [CGPoint] = []
    private var polyPoints: [CGPoint] = []          // in-progress polygon vertices (view space)
    static weak var polyHost: PageCanvasUIView?     // canvas with an unfinished polygon (for Done)
    private var startPoint: CGPoint?
    private var dragging = false

    // Inline block-editing state.
    private var textView: UITextView?
    private var editingBlock: MuTextBlock?
    private var editDirty = false   // only commit (redraw) if the user changed something
    private var stFontSize: CGFloat = 12
    private var stBold = false
    private var stWeight: FontWeight = .bold   // the heavy weight to apply when bold is on
    private var stItalic = false
    private var stFamily = FontCatalog.families[0]
    private var stColor: UIColor = .black
    private var stAlign = 0
    private weak var fontMenuButton: UIButton?

    // iLovePDF-style selection: a light dashed box + two side circle handles
    // (left & right) for width resize. Height auto-fits the text.
    private var handles: [UIView] = []
    private let selectionBox = CAShapeLayer()
    private let handleSize: CGFloat = 14
    private let minEditSize = CGSize(width: 40, height: 22)
    /// Image resize handles: a small visible dot inside a much larger invisible
    /// touch target (44pt) so corners are easy to grab.
    private let imageHandleHit: CGFloat = 44
    private let imageHandleDot: CGFloat = 18

    /// Reports when inline text editing starts/stops (so the SwiftUI editor can
    /// swap the top bar for a Done button and hide the bottom palette).
    var onEditingChanged: ((Bool) -> Void)?
    /// The canvas currently hosting an inline editor, for the external Done/Cancel.
    static weak var activeEditor: PageCanvasUIView?

    // Image selection.
    private var selectedImage: MuTextBlock?
    private let imageSelLayer = CAShapeLayer()
    private var deleteButton: UIButton?
    private var replaceButton: UIButton?
    private var imageHandles: [UIView] = []
    private var imageViewRect: CGRect = .zero   // live selection rect (view coords)

    // Annotation selection (Edit mode): a moved/resized/deleted stamp, shape, line…
    private var selectedAnnot: AnnotInfo?
    // Markup-mode tap-to-select: the annotation under a touch-down (committed to a
    // selection only if the gesture stays a tap, not a drag-to-draw).
    private var pendingTapAnnot: AnnotInfo?
    private var gestureMoved = false
    private let annotSelLayer = CAShapeLayer()
    private var annotMoveView: UIView?          // transparent body — drag to move
    private var annotHandles: [UIView] = []     // corner resize handles (resizable kinds)
    private var annotDeleteBtn: UIButton?
    private var annotEditBtn: UIButton?         // pencil chip — free text only (tap to rewrite)
    private var annotViewRect: CGRect = .zero   // live selection rect (view coords)
    private var annotDragStartRect: CGRect = .zero
    private var annotDragging = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        overrideUserInterfaceStyle = .light   // keep the edit UI light, like iLovePDF
        imageView.contentMode = .scaleToFill
        imageView.frame = bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(imageView)

        // Editable-region outlines — SAME light blue dashed style as the
        // selection box, for a consistent iLovePDF look across the whole page.
        blockLayer.fillColor = UIColor.clear.cgColor
        blockLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.7).cgColor
        blockLayer.lineDashPattern = [4, 3]
        blockLayer.lineWidth = 1
        layer.addSublayer(blockLayer)

        searchLayer.fillColor = UIColor.systemYellow.withAlphaComponent(0.4).cgColor
        searchLayer.strokeColor = UIColor.clear.cgColor
        layer.addSublayer(searchLayer)
        currentSearchLayer.fillColor = UIColor.systemOrange.withAlphaComponent(0.55).cgColor
        currentSearchLayer.strokeColor = UIColor.systemOrange.cgColor
        currentSearchLayer.lineWidth = 1.5
        layer.addSublayer(currentSearchLayer)

        imageSelLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.08).cgColor
        imageSelLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.9).cgColor
        imageSelLayer.lineWidth = 1
        imageSelLayer.lineDashPattern = [4, 3]
        layer.addSublayer(imageSelLayer)

        annotSelLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.06).cgColor
        annotSelLayer.strokeColor = UIColor.systemBlue.cgColor
        annotSelLayer.lineWidth = 1.5
        annotSelLayer.lineDashPattern = [5, 3]
        layer.addSublayer(annotSelLayer)

        overlay.fillColor = UIColor.clear.cgColor
        overlay.lineCap = .round
        overlay.lineJoin = .round
        layer.addSublayer(overlay)
        isMultipleTouchEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        overlay.frame = bounds
        blockLayer.frame = bounds
        imageSelLayer.frame = bounds
        annotSelLayer.frame = bounds
        searchLayer.frame = bounds
        currentSearchLayer.frame = bounds
        updateBlockOutlines()
        updateSearchOverlay()
        if selectedImage != nil { layoutImageSelection() }
        if selectedAnnot != nil { layoutAnnotSelection() }
    }

    private func updateSearchOverlay() {
        if searchHits.isEmpty { searchLayer.path = nil; currentSearchLayer.path = nil; return }
        let all = UIBezierPath()
        for r in searchHits {
            all.append(UIBezierPath(roundedRect: rectInView(r).insetBy(dx: -1, dy: -1), cornerRadius: 2))
        }
        searchLayer.path = all.cgPath
        if let cur = currentHit {
            currentSearchLayer.path = UIBezierPath(roundedRect: rectInView(cur).insetBy(dx: -1, dy: -1), cornerRadius: 2).cgPath
        } else {
            currentSearchLayer.path = nil
        }
    }

    // MARK: - Image selection

    private func selectImage(_ block: MuTextBlock) {
        selectedImage = block
        imageViewRect = rectInView(block.rect)
        deleteButton = makeFloatingButton(glyph: PH.trash, color: .systemRed,
                                          action: #selector(deleteSelectedImage))
        replaceButton = makeFloatingButton(glyph: PH.swap, color: .systemBlue,   // swap arrows = "replace", not a plain image glyph
                                           action: #selector(replaceSelectedImage))
        // 4 corner resize handles: a big invisible 44pt touch target with a small
        // visible dot centred in it, so the corners are easy to grab.
        let scroll = enclosingScrollView()
        for i in 0..<4 {
            let h = UIView(frame: CGRect(x: 0, y: 0, width: imageHandleHit, height: imageHandleHit))
            h.backgroundColor = .clear
            let inset = (imageHandleHit - imageHandleDot) / 2
            let dot = UIView(frame: CGRect(x: inset, y: inset, width: imageHandleDot, height: imageHandleDot))
            dot.backgroundColor = .systemBlue
            dot.layer.cornerRadius = imageHandleDot / 2
            dot.layer.borderColor = UIColor.white.cgColor
            dot.layer.borderWidth = 2
            dot.isUserInteractionEnabled = false
            h.addSubview(dot)
            h.tag = i
            let pan = UIPanGestureRecognizer(target: self, action: #selector(imageHandlePan(_:)))
            h.addGestureRecognizer(pan)
            // The resize drag must WIN over the page scroll, so grabbing a handle
            // resizes instead of scrolling the page.
            scroll?.panGestureRecognizer.require(toFail: pan)
            addSubview(h)
            imageHandles.append(h)
        }
        layoutImageSelection()
    }

    private func makeFloatingButton(glyph: String, color: UIColor, action: Selector) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setImage(phImage(glyph, size: 18), for: .normal)
        btn.tintColor = .white
        btn.backgroundColor = color
        btn.layer.cornerRadius = 16
        btn.layer.shadowColor = UIColor.black.cgColor
        btn.layer.shadowOpacity = 0.3
        btn.layer.shadowRadius = 3
        btn.layer.shadowOffset = CGSize(width: 0, height: 1)
        btn.frame = CGRect(x: 0, y: 0, width: 32, height: 32)
        btn.addTarget(self, action: action, for: .touchUpInside)
        addSubview(btn)
        return btn
    }

    /// Lays out the dashed box, 4 corner handles, and the action chips around the
    /// current (possibly resized) image selection rect.
    private func layoutImageSelection() {
        let r = imageViewRect
        CATransaction.begin(); CATransaction.setDisableActions(true)
        imageSelLayer.path = UIBezierPath(roundedRect: r, cornerRadius: 2).cgPath
        CATransaction.commit()
        if imageHandles.count == 4 {
            imageHandles[0].center = CGPoint(x: r.minX, y: r.minY)   // TL
            imageHandles[1].center = CGPoint(x: r.maxX, y: r.minY)   // TR
            imageHandles[2].center = CGPoint(x: r.maxX, y: r.maxY)   // BR
            imageHandles[3].center = CGPoint(x: r.minX, y: r.maxY)   // BL
        }
        // Action chips float ABOVE the image (centered), or BELOW if there's no
        // room above — never on top of the image content.
        let chipR: CGFloat = 16, gap: CGFloat = 10, spacing: CGFloat = 22
        var chipY = r.minY - chipR - gap
        if chipY - chipR < 2 { chipY = r.maxY + chipR + gap }   // not enough room above
        replaceButton?.center = CGPoint(x: r.midX - spacing, y: chipY)
        deleteButton?.center  = CGPoint(x: r.midX + spacing, y: chipY)
    }

    @objc private func imageHandlePan(_ g: UIPanGestureRecognizer) {
        guard let h = g.view else { return }
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        var r = imageViewRect
        let left  = (h.tag == 0 || h.tag == 3)
        let right = (h.tag == 1 || h.tag == 2)
        let top   = (h.tag == 0 || h.tag == 1)
        let bottom = (h.tag == 2 || h.tag == 3)
        if left  { r.origin.x += t.x; r.size.width  -= t.x }
        if right { r.size.width  += t.x }
        if top   { r.origin.y += t.y; r.size.height -= t.y }
        if bottom { r.size.height += t.y }
        if r.size.width  < 24 { r.size.width  = 24 }
        if r.size.height < 24 { r.size.height = 24 }
        imageViewRect = r
        layoutImageSelection()

        if g.state == .ended || g.state == .cancelled {
            // Commit: re-place the existing image into the new rect.
            guard let block = selectedImage else { return }
            let newPageRect = CGRect(x: r.minX / displayScale, y: r.minY / displayScale,
                                     width: r.width / displayScale, height: r.height / displayScale)
            if abs(newPageRect.width - block.rect.width) > 0.5 ||
               abs(newPageRect.height - block.rect.height) > 0.5 ||
               abs(newPageRect.minX - block.rect.minX) > 0.5 ||
               abs(newPageRect.minY - block.rect.minY) > 0.5 {
                delegate?.canvas(self, didResizeImageFrom: block.rect, to: newPageRect)
                deselectImage()
            }
        }
    }

    private func deselectImage() {
        selectedImage = nil
        imageSelLayer.path = nil
        deleteButton?.removeFromSuperview();  deleteButton = nil
        replaceButton?.removeFromSuperview(); replaceButton = nil
        imageHandles.forEach { $0.removeFromSuperview() }
        imageHandles.removeAll()
    }

    /// Drops the image selection if its block no longer exists after a blocks refresh
    /// (e.g. the image was deleted/redacted) — otherwise the handles + chips linger
    /// over nothing and keep intercepting taps meant for the content behind.
    private func syncImageSelection() {
        guard let sel = selectedImage else { return }
        let stillThere = blocks.contains {
            $0.isImage && abs($0.rect.minX - sel.rect.minX) < 1 && abs($0.rect.minY - sel.rect.minY) < 1
        }
        if !stillThere { deselectImage() }
    }

    @objc private func deleteSelectedImage() {
        guard let block = selectedImage else { return }
        delegate?.canvas(self, didEraseRect: block.rect)   // redaction removes the image
        deselectImage()
    }

    @objc private func replaceSelectedImage() {
        guard selectedImage != nil else { return }
        // Use the current (possibly resized) rect for the new image.
        let pageRect = CGRect(x: imageViewRect.minX / displayScale,
                              y: imageViewRect.minY / displayScale,
                              width: imageViewRect.width / displayScale,
                              height: imageViewRect.height / displayScale)
        delegate?.canvas(self, didRequestReplaceImage: pageRect)
        deselectImage()
    }

    private var displayScale: CGFloat { pageSize.width > 0 ? bounds.width / pageSize.width : 1 }
    private func toPage(_ p: CGPoint) -> CGPoint {
        let s = displayScale; return CGPoint(x: p.x / s, y: p.y / s)
    }
    private func rectInView(_ r: CGRect) -> CGRect {
        let s = displayScale
        return CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s)
    }

    /// The UIScrollView that hosts this canvas (walks up the superview chain), used
    /// to make resize-handle drags take priority over page scrolling.
    private func enclosingScrollView() -> UIScrollView? {
        var v: UIView? = superview
        while let cur = v { if let sv = cur as? UIScrollView { return sv }; v = cur.superview }
        return nil
    }

    // MARK: - Annotation selection (Edit mode: select / move / resize / delete)

    /// Topmost annotation whose box contains `p` (view coords), or nil.
    private func hitTestAnnot(_ p: CGPoint) -> AnnotInfo? {
        for a in annots.reversed() where rectInView(a.rect).insetBy(dx: -4, dy: -4).contains(p) {
            return a
        }
        return nil
    }

    private func selectAnnot(_ info: AnnotInfo) {
        deselectImage()
        deselectAnnot()
        selectedAnnot = info
        annotViewRect = rectInView(info.rect)
        delegate?.canvas(self, didSelectAnnot: info.index)
        let scroll = enclosingScrollView()

        // Transparent body the user drags to MOVE the annotation.
        let mv = UIView()
        mv.backgroundColor = .clear
        let movePan = UIPanGestureRecognizer(target: self, action: #selector(annotMovePan(_:)))
        mv.addGestureRecognizer(movePan)
        scroll?.panGestureRecognizer.require(toFail: movePan)   // drag moves, doesn't scroll
        addSubview(mv)
        annotMoveView = mv

        // Corner resize handles — only for box-defined kinds (stamp/square/circle/text).
        if info.resizable {
            for i in 0..<5 {   // 0–3 corner resize · 4 = bottom-centre HEIGHT handle (square)
                let h = UIView(frame: CGRect(x: 0, y: 0, width: imageHandleHit, height: imageHandleHit))
                h.backgroundColor = .clear
                let inset = (imageHandleHit - imageHandleDot) / 2
                let dot = UIView(frame: CGRect(x: inset, y: inset, width: imageHandleDot, height: imageHandleDot))
                dot.backgroundColor = .systemBlue
                dot.layer.cornerRadius = i == 4 ? 3 : imageHandleDot / 2   // square for height, round for corners
                dot.layer.borderColor = UIColor.white.cgColor
                dot.layer.borderWidth = 2
                dot.isUserInteractionEnabled = false
                h.addSubview(dot)
                h.tag = i
                let pan = UIPanGestureRecognizer(target: self, action: #selector(annotHandlePan(_:)))
                h.addGestureRecognizer(pan)
                scroll?.panGestureRecognizer.require(toFail: pan)
                addSubview(h)
                annotHandles.append(h)
            }
        }
        annotDeleteBtn = makeFloatingButton(glyph: PH.trash, color: .systemRed,
                                            action: #selector(deleteSelectedAnnot))
        // Placed text (free text, kind 2) gets a pencil chip too — tap to rewrite it.
        if info.kind == 2 {
            annotEditBtn = makeFloatingButton(glyph: PH.editText, color: .systemBlue,
                                              action: #selector(editSelectedAnnot))
        }
        layoutAnnotSelection()
    }

    private func layoutAnnotSelection() {
        let r = annotViewRect
        CATransaction.begin(); CATransaction.setDisableActions(true)
        annotSelLayer.path = UIBezierPath(roundedRect: r, cornerRadius: 2).cgPath
        CATransaction.commit()
        annotMoveView?.frame = r
        if annotHandles.count == 5 {
            annotHandles[0].center = CGPoint(x: r.minX, y: r.minY)   // TL
            annotHandles[1].center = CGPoint(x: r.maxX, y: r.minY)   // TR
            annotHandles[2].center = CGPoint(x: r.maxX, y: r.maxY)   // BR
            annotHandles[3].center = CGPoint(x: r.minX, y: r.maxY)   // BL
            annotHandles[4].center = CGPoint(x: r.midX, y: r.maxY)   // bottom-centre HEIGHT
        }
        let chipR: CGFloat = 16, gap: CGFloat = 10
        var chipY = r.minY - chipR - gap
        if chipY - chipR < 2 { chipY = r.maxY + chipR + gap }
        annotDeleteBtn?.center = CGPoint(x: r.maxX, y: chipY)
        annotEditBtn?.center = CGPoint(x: r.maxX - 2 * chipR - 8, y: chipY)
    }

    @objc private func annotMovePan(_ g: UIPanGestureRecognizer) {
        guard let info = selectedAnnot else { return }
        switch g.state {
        case .began:
            annotDragging = true; annotDragStartRect = annotViewRect
        case .changed:
            let t = g.translation(in: self)
            annotViewRect = annotDragStartRect.offsetBy(dx: t.x, dy: t.y)
            layoutAnnotSelection()
        case .ended:
            let t = g.translation(in: self)
            annotViewRect = annotDragStartRect.offsetBy(dx: t.x, dy: t.y)
            layoutAnnotSelection()
            annotDragging = false
            let s = displayScale
            let d = CGPoint(x: t.x / s, y: t.y / s)
            if abs(d.x) > 0.3 || abs(d.y) > 0.3 { delegate?.canvas(self, didMoveAnnot: info.index, by: d) }
        default:
            annotDragging = false
            annotViewRect = annotDragStartRect; layoutAnnotSelection()
        }
    }

    @objc private func annotHandlePan(_ g: UIPanGestureRecognizer) {
        guard let info = selectedAnnot, let h = g.view else { return }
        switch g.state {
        case .began:
            annotDragging = true; annotDragStartRect = annotViewRect
        case .changed, .ended:
            let t = g.translation(in: self)
            var r = annotDragStartRect
            let left = (h.tag == 0 || h.tag == 3), right = (h.tag == 1 || h.tag == 2)
            let top  = (h.tag == 0 || h.tag == 1)
            let bottom = (h.tag == 2 || h.tag == 3 || h.tag == 4)   // tag 4 = height-only handle
            if left  { r.origin.x += t.x; r.size.width  -= t.x }
            if right { r.size.width  += t.x }
            if top   { r.origin.y += t.y; r.size.height -= t.y }
            if bottom { r.size.height += t.y }
            if r.size.width  < 24 { r.size.width  = 24 }
            if r.size.height < 24 { r.size.height = 24 }
            annotViewRect = r
            layoutAnnotSelection()
            if g.state == .ended {
                annotDragging = false
                let s = displayScale
                let pr = CGRect(x: r.minX / s, y: r.minY / s, width: r.width / s, height: r.height / s)
                delegate?.canvas(self, didResizeAnnot: info.index, to: pr)
            }
        default:
            // Gesture cancelled/failed: revert to the pre-drag rect (mirrors annotMovePan).
            annotDragging = false
            annotViewRect = annotDragStartRect; layoutAnnotSelection()
        }
    }

    @objc private func deleteSelectedAnnot() {
        guard let info = selectedAnnot else { return }
        delegate?.canvas(self, didDeleteAnnot: info.index)
        deselectAnnot()
    }

    @objc private func editSelectedAnnot() {
        guard let info = selectedAnnot else { return }
        delegate?.canvas(self, didRequestEditText: info.index)
    }

    private func deselectAnnot() {
        let had = selectedAnnot != nil
        selectedAnnot = nil
        annotSelLayer.path = nil
        annotMoveView?.removeFromSuperview(); annotMoveView = nil
        annotHandles.forEach { $0.removeFromSuperview() }; annotHandles.removeAll()
        annotDeleteBtn?.removeFromSuperview(); annotDeleteBtn = nil
        annotEditBtn?.removeFromSuperview(); annotEditBtn = nil
        annotDragging = false
        if had { delegate?.canvas(self, didSelectAnnot: nil) }
    }

    /// Auto-select a just-placed annotation so its handles + delete chip show
    /// without an extra tap. Token-guarded: updateUIView reassigns view state every
    /// SwiftUI render pass, so each placement's request is honoured exactly once.
    private var appliedAutoSelectToken = 0
    func applyAutoSelect(index: Int, token: Int) {
        guard token != appliedAutoSelectToken else { return }
        appliedAutoSelectToken = token
        guard let info = annots.first(where: { $0.index == index }) else { return }
        // Deferred: selectAnnot publishes state (didSelectAnnot → selectedAnnotRef)
        // and this is reached from inside a SwiftUI view update.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.selectedAnnot?.index != index else { return }
            self.selectAnnot(info)
        }
    }

    /// Keeps the selection box aligned when the page's annotation list refreshes
    /// (after a committed move/resize). Clears it if the annotation was deleted.
    private func syncAnnotSelection() {
        guard let info = selectedAnnot, !annotDragging else { return }
        if let updated = annots.first(where: { $0.index == info.index }) {
            selectedAnnot = updated
            annotViewRect = rectInView(updated.rect)
            layoutAnnotSelection()
        } else {
            deselectAnnot()
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // Pan: hit-testable only when there are annotations to tap-select (so after
        // Done you can still grab your shape); otherwise transparent for clean scroll.
        if tool == .pan { return !annots.isEmpty && super.point(inside: point, with: event) }
        return super.point(inside: point, with: event)
    }

    // MARK: - Block outlines

    private func updateBlockOutlines() {
        guard showBlocks, !blocks.isEmpty else { blockLayer.path = nil; return }
        let rects = blocks.map { rectInView($0.rect) }
        let path = UIBezierPath()
        // Pad each box OUTWARD so the dashed border sits around the text, never
        // crossing the glyphs — but clamp to same-column neighbours (with a gap)
        // so adjacent line boxes still never overlap.
        let padX: CGFloat = 3, padY: CGFloat = 2.5, gap: CGFloat = 1.5
        for (i, base) in rects.enumerated() {
            var top = base.minY - padY
            var bottom = base.maxY + padY
            for (j, other) in rects.enumerated() where j != i {
                let overlapW = min(base.maxX, other.maxX) - max(base.minX, other.minX)
                let sameColumn = overlapW > 0.5 * min(base.width, other.width)
                guard sameColumn else { continue }
                if other.minY > base.minY + 1 { bottom = min(bottom, other.minY - gap) }  // neighbour below
                if other.maxY < base.maxY - 1 { top = max(top, other.maxY + gap) }         // neighbour above
            }
            let r = CGRect(x: base.minX - padX, y: top,
                           width: base.width + 2 * padX, height: max(bottom - top, 1))
            if r.width > 1, r.height > 1 {
                path.append(UIBezierPath(roundedRect: r, cornerRadius: 3))
            }
        }
        blockLayer.path = path.cgPath
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Pan flows through to the generic tap path (tap = select an annotation; a
        // drag is cancelled by the scroll view, so scrolling is untouched).
        guard let t = touches.first else { return }
        let p = t.location(in: self)

        if let tv = textView {                      // already editing
            // Don't commit if the touch lands on/near a resize handle — that's a
            // resize gesture, not a tap-away. Keep a generous margin so small
            // boxes are still easy to grab.
            let safe = tv.frame.union(handles.reduce(tv.frame) { $0.union($1.frame) })
                .insetBy(dx: -handleSize, dy: -handleSize)
            if !safe.contains(p) { commitEdit() }
            return
        }
        if tool == .editText {
            // Keep an active selection alive when the touch lands on it or near a
            // corner handle — otherwise grabbing a handle would fall through here
            // and deselect before the move/resize starts.
            let pad = imageHandleHit / 2
            if selectedAnnot != nil, annotViewRect.insetBy(dx: -pad, dy: -pad).contains(p) { return }
            if selectedImage != nil, imageViewRect.insetBy(dx: -pad, dy: -pad).contains(p) { return }
            // Annotations (stamps, shapes, lines, notes) sit on top of the content —
            // select one if tapped, so it can be moved / resized / deleted.
            if let a = hitTestAnnot(p) {
                deselectImage(); selectAnnot(a); return
            }
            deselectAnnot()
            let pagePt = toPage(p)
            // Pick the SMALLEST block under the tap, not the first. MuPDF emits
            // overlapping/nested blocks (a text line sitting on top of an image or
            // banner block — both contain the point), and the block list isn't
            // ordered smallest-first, so `.first` could grab the big background
            // block and select/replace it instead of editing the text on top.
            if let block = blocks
                .filter({ $0.rect.contains(pagePt) })
                .min(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }) {
                deselectImage()
                if block.isImage { selectImage(block) }   // images: select + delete
                else { beginEditing(block) }              // text: inline edit
            } else {
                deselectImage()
            }
            return
        }
        // Everything else decides on touch-END: a TAP selects an existing annotation
        // (or places, for tap-to-place tools); a DRAG draws (draw tools) or was a
        // scroll. Firing on touch-down popped placement sheets during slow scrolls.
        gestureMoved = false
        pendingTapAnnot = nil
        if tool.allowsAnnotSelect || tool.isPlacement {
            let pad = imageHandleHit / 2
            if selectedAnnot != nil, annotViewRect.insetBy(dx: -pad, dy: -pad).contains(p) { return }
            pendingTapAnnot = hitTestAnnot(p)
        }

        dragging = true
        startPoint = p
        inkPoints = [p]
        updateOverlay(current: p)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard dragging, let t = touches.first else { return }
        let p = t.location(in: self)
        if let s = startPoint, abs(p.x - s.x) > 8 || abs(p.y - s.y) > 8 { gestureMoved = true }
        if tool == .ink { inkPoints.append(p) }
        updateOverlay(current: p)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard dragging, let t = touches.first else { return }
        let p = t.location(in: self)
        dragging = false

        // Polygon: each TAP adds a vertex; tapping near the first vertex (3+ points)
        // closes & commits. A drag in between just scrolled — leave the shape as-is.
        if tool == .polygon {
            let moved = startPoint.map { abs(p.x - $0.x) > 10 || abs(p.y - $0.y) > 10 } ?? false
            startPoint = nil; inkPoints = []
            if moved { return }
            if polyPoints.count >= 3, let first = polyPoints.first,
               hypot(p.x - first.x, p.y - first.y) < 24 {
                commitPolygon()
            } else {
                // Starting (or continuing) on THIS page: a half-built polygon left on
                // another page would silently leak — commit it there first.
                if let prev = PageCanvasUIView.polyHost, prev !== self { prev.commitPendingPolygon() }
                polyPoints.append(p)
                PageCanvasUIView.polyHost = self
                drawPolyOverlay()
            }
            return
        }

        overlay.path = nil

        // A TAP (no real drag): select the annotation under it; for tap-to-place tools
        // (stamp/sign/image/text/note) an empty-space tap places instead. Never draws.
        if !gestureMoved, tool.allowsAnnotSelect || tool.isPlacement {
            if let a = pendingTapAnnot { deselectImage(); selectAnnot(a) }
            else if tool.isPlacement { deselectAnnot(); delegate?.canvas(self, didTapText: toPage(p)) }
            else { deselectAnnot() }
            pendingTapAnnot = nil; inkPoints = []; startPoint = nil
            return
        }
        pendingTapAnnot = nil
        if tool.allowsAnnotSelect { deselectAnnot() }   // a drag-draw clears any current selection

        switch tool {
        case .ink:
            inkPoints.append(p)
            guard inkPoints.count >= 2 else { return }
            delegate?.canvas(self, didDrawInk: inkPoints.map(toPage))
        case .highlight, .underline, .strike, .squiggly:
            if let r = pageRect(from: startPoint, to: p) { delegate?.canvas(self, didDrawMarkup: r) }
        case .rect, .oval:
            if let r = pageRect(from: startPoint, to: p) { delegate?.canvas(self, didDrawRect: r) }
        case .line, .arrow:
            if let s = startPoint {
                let a = toPage(s), b = toPage(p)
                if abs(a.x - b.x) > 2 || abs(a.y - b.y) > 2 {
                    delegate?.canvas(self, didDrawLine: a, to: b, arrow: tool == .arrow)
                }
            }
        case .erase:
            if let r = pageRect(from: startPoint, to: p) { delegate?.canvas(self, didEraseRect: r) }
        case .whiteout:
            if let r = pageRect(from: startPoint, to: p) { delegate?.canvas(self, didAddWhiteout: r) }
        default:
            break
        }
        inkPoints = []; startPoint = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        dragging = false; inkPoints = []; startPoint = nil
        pendingTapAnnot = nil; gestureMoved = false
        // A scroll between polygon taps cancels the touch — keep the shape visible.
        if tool == .polygon { drawPolyOverlay() } else { overlay.path = nil }
    }

    /// Commits the tapped-out polygon (≥3 vertices) and clears the in-progress state.
    private func commitPolygon() {
        if polyPoints.count >= 3 { delegate?.canvas(self, didDrawPolygon: polyPoints.map(toPage)) }
        clearPolygon()
    }

    /// Done-button entry point: finish any unfinished polygon on the active canvas.
    func commitPendingPolygon() { commitPolygon() }

    /// Discards the in-progress polygon without committing.
    func clearPolygon() {
        polyPoints = []; overlay.path = nil
        if PageCanvasUIView.polyHost === self { PageCanvasUIView.polyHost = nil }
    }

    /// Draws the in-progress polygon: connected edges + a ring on the first vertex
    /// (the "tap here to close" target).
    private func drawPolyOverlay() {
        guard let first = polyPoints.first else { overlay.path = nil; return }
        overlay.strokeColor = strokeColor.cgColor
        overlay.lineWidth = max(1.5, lineWidth * displayScale)
        overlay.fillColor = strokeColor.withAlphaComponent(0.10).cgColor
        let path = UIBezierPath()
        path.move(to: first)
        for pt in polyPoints.dropFirst() { path.addLine(to: pt) }
        let cr: CGFloat = 7   // close-target ring on the first vertex
        path.move(to: CGPoint(x: first.x + cr, y: first.y))
        path.addArc(withCenter: first, radius: cr, startAngle: 0, endAngle: .pi * 2, clockwise: true)
        overlay.path = path.cgPath
    }

    private func pageRect(from a: CGPoint?, to b: CGPoint) -> CGRect? {
        guard let a else { return nil }
        let pa = toPage(a), pb = toPage(b)
        let r = CGRect(x: min(pa.x, pb.x), y: min(pa.y, pb.y),
                       width: abs(pa.x - pb.x), height: abs(pa.y - pb.y))
        return (r.width > 2 && r.height > 2) ? r : nil
    }

    private func updateOverlay(current p: CGPoint) {
        overlay.strokeColor = strokeColor.cgColor
        switch tool {
        case .ink:
            overlay.lineWidth = lineWidth * displayScale
            overlay.fillColor = UIColor.clear.cgColor
            let path = UIBezierPath()
            if let first = inkPoints.first {
                path.move(to: first)
                for pt in inkPoints.dropFirst() { path.addLine(to: pt) }
            }
            overlay.path = path.cgPath
        case .highlight, .underline, .strike, .squiggly, .rect, .oval, .erase, .whiteout:
            guard let s = startPoint else { return }
            let rect = CGRect(x: min(s.x, p.x), y: min(s.y, p.y),
                              width: abs(s.x - p.x), height: abs(s.y - p.y))
            let isShape = (tool == .rect || tool == .oval)
            if tool == .erase {
                overlay.strokeColor = UIColor.systemRed.cgColor
                overlay.lineWidth = 1.5
                overlay.fillColor = UIColor.systemRed.withAlphaComponent(0.2).cgColor
            } else if tool == .whiteout {
                overlay.strokeColor = UIColor.systemGray.cgColor
                overlay.lineWidth = 1
                overlay.fillColor = UIColor.white.withAlphaComponent(0.92).cgColor
            } else {
                overlay.lineWidth = isShape ? lineWidth * displayScale : 1
                overlay.fillColor = isShape
                    ? UIColor.clear.cgColor
                    : strokeColor.withAlphaComponent(0.35).cgColor
            }
            overlay.path = (tool == .oval) ? UIBezierPath(ovalIn: rect).cgPath
                                           : UIBezierPath(rect: rect).cgPath
        case .line, .arrow:
            guard let s = startPoint else { return }
            overlay.lineWidth = max(lineWidth, 1) * displayScale
            overlay.fillColor = UIColor.clear.cgColor
            let path = UIBezierPath()
            path.move(to: s); path.addLine(to: p)
            overlay.path = path.cgPath
        default:
            overlay.path = nil
        }
    }

    // MARK: - Inline section editing

    private func beginEditing(_ block: MuTextBlock) {
        // Another page's editor may still be open (scroll away + tap a new block) —
        // commit it first so its typed text is never silently dropped.
        if let prev = PageCanvasUIView.activeEditor, prev !== self { prev.commitEdit() }
        editingBlock = block
        stFontSize = block.fontSize
        stItalic = block.italic
        stFamily = FontCatalog.match(name: block.fontName ?? "", serif: block.serif, mono: block.mono)
        // Preserve the original weight — a heavy title (Onest-ExtraBold/Black) must stay
        // heavy when edited, not collapse to a generic bold/medium.
        let detectedWeight = FontWeight.detect(block.fontName ?? "")
        stWeight = detectedWeight.isBold ? detectedWeight : .bold
        stBold = block.bold || detectedWeight.isBold
        stColor = UIColor(red: block.red, green: block.green, blue: block.blue, alpha: 1)
        stAlign = 0
        editDirty = false
        NSLog("[PDF] edit block font='\(block.fontName ?? "")' serif=\(block.serif) mono=\(block.mono) bold=\(block.bold) -> family=\(stFamily.display) size=\(Int(stFontSize))")

        let s = displayScale
        var r = rectInView(block.rect).insetBy(dx: -3, dy: -3)
        r.size.height = max(r.size.height, stFontSize * s * 1.5)

        let tv = UITextView(frame: r)
        tv.delegate = self
        tv.text = block.text
        tv.backgroundColor = Self.contrastBG(for: stColor)   // contrast vs the text colour
        tv.isScrollEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.layer.borderWidth = 0               // border drawn by the dashed selectionBox
        tv.layer.cornerRadius = 2
        tv.autocorrectionType = .no
        tv.inputAccessoryView = makeToolbar()
        addSubview(tv)
        textView = tv
        applyStyle()
        installHandles()
        tv.becomeFirstResponder()

        PageCanvasUIView.activeEditor = self
        onEditingChanged?(true)
    }

    // MARK: - Selection box + resize handles

    /// A light dashed bounding box + two side circle handles (left & right),
    /// matching iLovePDF. Width resizes by dragging a handle; height auto-fits.
    private func installHandles() {
        removeHandles()
        // Light dashed selection rectangle.
        selectionBox.fillColor = UIColor.clear.cgColor
        selectionBox.strokeColor = UIColor.systemBlue.withAlphaComponent(0.7).cgColor
        selectionBox.lineWidth = 1
        selectionBox.lineDashPattern = [4, 3]
        layer.addSublayer(selectionBox)
        // Two side handles: 0 = left, 1 = right.
        for i in 0..<2 {
            let h = UIView(frame: CGRect(x: 0, y: 0, width: handleSize, height: handleSize))
            h.backgroundColor = .systemBlue
            h.layer.cornerRadius = handleSize / 2
            h.layer.borderColor = UIColor.white.cgColor
            h.layer.borderWidth = 2
            h.tag = i
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            h.addGestureRecognizer(pan)
            addSubview(h)
            handles.append(h)
        }
        layoutHandles()
    }

    private func removeHandles() {
        handles.forEach { $0.removeFromSuperview() }
        handles.removeAll()
        selectionBox.removeFromSuperlayer()
    }

    /// Position the dashed box + the two side handles around the textView.
    private func layoutHandles() {
        guard let tv = textView else { return }
        let f = tv.frame
        CATransaction.begin(); CATransaction.setDisableActions(true)
        selectionBox.frame = bounds
        selectionBox.path = UIBezierPath(roundedRect: f.insetBy(dx: -1.5, dy: -1.5),
                                         cornerRadius: 3).cgPath
        CATransaction.commit()
        if handles.count == 2 {
            handles[0].center = CGPoint(x: f.minX, y: f.midY)   // left
            handles[1].center = CGPoint(x: f.maxX, y: f.midY)   // right
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard let tv = textView, let h = g.view else { return }
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        var f = tv.frame
        let dx = t.x
        if h.tag == 0 { f.origin.x += dx; f.size.width -= dx }   // left handle
        else          { f.size.width += dx }                     // right handle

        if f.size.width < minEditSize.width {
            if h.tag == 0 { f.origin.x = tv.frame.maxX - minEditSize.width }
            f.size.width = minEditSize.width
        }
        // Width changed → re-fit height to the reflowed text.
        let target = tv.sizeThatFits(CGSize(width: f.width, height: .greatestFiniteMagnitude))
        f.size.height = max(target.height, minEditSize.height)
        tv.frame = f
        editDirty = true
        layoutHandles()
    }

    private func applyStyle() {
        guard let tv = textView else { return }
        tv.font = stFamily.uiFont(weight: stBold ? stWeight : .regular, italic: stItalic, size: stFontSize * displayScale)
        tv.textColor = stColor
        // Keep the editing box readable: contrast the background with the TEXT colour
        // (white/light text on a white page would otherwise be invisible to edit).
        tv.backgroundColor = Self.contrastBG(for: stColor)
        tv.textAlignment = stAlign == 1 ? .center : (stAlign == 2 ? .right : .left)
        if var cfg = fontMenuButton?.configuration {
            cfg.title = stFamily.display
            fontMenuButton?.configuration = cfg
        }
    }

    /// A solid editing background that contrasts with `text` so the glyphs are always
    /// visible while typing (dark text → white box, light text → dark box).
    static func contrastBG(for text: UIColor) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        text.getRed(&r, green: &g, blue: &b, alpha: &a)
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        return lum > 0.6 ? UIColor(white: 0.16, alpha: 1) : .white
    }

    private func endEditingUI() {
        removeHandles()
        textView?.resignFirstResponder()
        textView?.removeFromSuperview()
        textView = nil
        editingBlock = nil
        if PageCanvasUIView.activeEditor === self { PageCanvasUIView.activeEditor = nil }
        onEditingChanged?(false)
    }

    /// Called by the SwiftUI top-bar Done / Cancel buttons.
    func externalDone()   { commitEdit() }
    func externalCancel() { endEditingUI() }

    private func makeToolbar() -> UIToolbar {
        // Use the SCREEN width (not the zoomed canvas bounds, which can be ~1000pt
        // and pushed the bar off-screen left, clipping the font name).
        let w = UIScreen.main.bounds.width
        let tb = UIToolbar(frame: CGRect(x: 0, y: 0, width: w, height: 46))
        tb.autoresizingMask = .flexibleWidth
        tb.overrideUserInterfaceStyle = .light
        tb.tintColor = .systemBlue
        func img(_ glyph: String, _ sel: Selector) -> UIBarButtonItem {
            UIBarButtonItem(image: phImage(glyph, size: 22), style: .plain, target: self, action: sel)
        }
        func fixed(_ w: CGFloat) -> UIBarButtonItem {
            let i = UIBarButtonItem(barButtonSystemItem: .fixedSpace, target: nil, action: nil); i.width = w; return i
        }

        // Compact font-family pull-down — fixed width with tail truncation so the
        // long names + chevron never clip or push the other controls off-screen.
        let fb = UIButton(type: .system)
        var cfg = UIButton.Configuration.plain()
        cfg.title = stFamily.display
        cfg.image = phImage(PH.caretDown, size: 14)
        cfg.imagePlacement = .trailing
        cfg.imagePadding = 5
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6)
        fb.configuration = cfg
        fb.contentHorizontalAlignment = .leading
        fb.translatesAutoresizingMaskIntoConstraints = false
        fb.widthAnchor.constraint(equalToConstant: 128).isActive = true
        fb.heightAnchor.constraint(equalToConstant: 36).isActive = true
        fb.showsMenuAsPrimaryAction = true
        fb.menu = UIMenu(title: "Font", children: FontCatalog.families.map { fam in
            UIAction(title: fam.display) { [weak self] _ in
                self?.stFamily = fam; self?.editDirty = true; self?.applyStyle()
            }
        })
        fontMenuButton = fb
        let fontItem = UIBarButtonItem(customView: fb)

        let dec = img(PH.minus, #selector(decSize))
        let inc = img(PH.plus, #selector(incSize))
        let bold = img(PH.bold, #selector(toggleBold))
        let italic = img(PH.italic, #selector(toggleItalic))
        let color = img(PH.palette, #selector(presentColorPicker))
        let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        // Style controls only (Done lives in the top bar). The toolbar adds its own
        // side margins; the flexible space soaks up the slack so nothing clips.
        tb.items = [fontItem, flex, dec, inc, bold, italic, color]
        _ = fixed   // (helper kept for tuning)
        return tb
    }

    @objc private func incSize() { stFontSize = min(stFontSize + 1, 96); editDirty = true; applyStyle() }
    @objc private func decSize() { stFontSize = max(stFontSize - 1, 5); editDirty = true; applyStyle() }
    @objc private func toggleBold() { stBold.toggle(); editDirty = true; applyStyle() }
    @objc private func toggleItalic() { stItalic.toggle(); editDirty = true; applyStyle() }
    /// Opens the system color picker (full custom-color wheel + hex) for the
    /// selected text. Live-updates as the user drags.
    @objc private func presentColorPicker() {
        let picker = UIColorPickerViewController()
        picker.selectedColor = stColor
        picker.supportsAlpha = false
        picker.delegate = self
        picker.modalPresentationStyle = .popover
        picker.popoverPresentationController?.sourceView = self
        picker.popoverPresentationController?.sourceRect =
            CGRect(x: bounds.midX, y: bounds.maxY - 40, width: 1, height: 1)
        nearestViewController()?.present(picker, animated: true)
    }

    private func nearestViewController() -> UIViewController? {
        var r: UIResponder? = self
        while let next = r?.next {
            if let vc = next as? UIViewController { return vc }
            r = next
        }
        return window?.rootViewController
    }
    @objc private func cycleAlign() { stAlign = (stAlign + 1) % 3; editDirty = true; applyStyle() }

    private func commitEdit() {
        guard let tv = textView, let block = editingBlock else { endEditingUI(); return }
        // CRITICAL: if the user didn't change anything, leave the original line
        // untouched (don't redact + redraw — that was altering the font on a
        // simple tap). Only commit real edits.
        if !editDirty {
            NSLog("[PDF] commit skipped (no changes) — original preserved")
            endEditingUI(); return
        }
        // Convert the (possibly resized) edit box back to page coordinates so the
        // committed text reflows into the box the user sized.
        let s = displayScale
        let inset = tv.frame.insetBy(dx: 3, dy: 3)   // undo the visual padding from beginEditing
        let newRect = CGRect(x: inset.minX / s, y: inset.minY / s,
                             width: inset.width / s, height: inset.height / s)
        delegate?.canvas(self, didEditBlock: block, text: tv.text ?? "",
                         familyID: stFamily.id, fontSize: stFontSize,
                         bold: stBold, italic: stItalic, color: stColor,
                         alignment: stAlign, newRect: newRect)
        endEditingUI()
    }

    // Grow the text view as the user types so nothing is clipped, keeping the
    // handles glued to the box.
    func textViewDidChange(_ tv: UITextView) {
        editDirty = true
        let target = tv.sizeThatFits(CGSize(width: tv.bounds.width, height: .greatestFiniteMagnitude))
        if target.height > tv.bounds.height { tv.frame.size.height = target.height }
        layoutHandles()
    }
}

extension PageCanvasUIView: UIColorPickerViewControllerDelegate {
    func colorPickerViewController(_ vc: UIColorPickerViewController,
                                   didSelect color: UIColor, continuously: Bool) {
        stColor = color; editDirty = true; applyStyle()
    }
}

struct PageCanvas: UIViewRepresentable {
    let pageIndex: Int
    let image: UIImage?
    let pageSize: CGSize
    let tool: EditTool
    let color: Color
    let lineWidth: CGFloat
    let blocks: [MuTextBlock]
    let showBlocks: Bool
    let annots: [AnnotInfo]
    let autoSelect: (index: Int, token: Int)?   // select this annot once (just placed)
    let searchHits: [CGRect]
    let currentHit: CGRect?
    let onInk: ([CGPoint]) -> Void
    let onMarkup: (CGRect) -> Void
    let onRect: (CGRect) -> Void
    let onLine: (CGPoint, CGPoint, Bool) -> Void
    let onPolygon: ([CGPoint]) -> Void
    let onErase: (CGRect) -> Void
    let onWhiteout: (CGRect) -> Void
    let onText: (CGPoint) -> Void
    let onEditBlock: (MuTextBlock, String, String, CGFloat, Bool, Bool, UIColor, Int, CGRect) -> Void
    let onReplaceImage: (CGRect) -> Void
    let onResizeImage: (CGRect, CGRect) -> Void
    let onSelectAnnot: (Int?) -> Void
    let onMoveAnnot: (Int, CGPoint) -> Void
    let onResizeAnnot: (Int, CGRect) -> Void
    let onDeleteAnnot: (Int) -> Void
    let onEditTextAnnot: (Int) -> Void
    let onEditingChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PageCanvasUIView {
        let v = PageCanvasUIView()
        v.delegate = context.coordinator
        v.onEditingChanged = onEditingChanged
        return v
    }

    func updateUIView(_ v: PageCanvasUIView, context: Context) {
        context.coordinator.parent = self
        v.image = image
        v.pageSize = pageSize
        if v.tool == .polygon && tool != .polygon { v.commitPendingPolygon() }   // finish poly on tool switch
        v.tool = tool
        v.strokeColor = UIColor(color)
        v.lineWidth = lineWidth
        v.blocks = blocks
        v.showBlocks = showBlocks
        v.annots = annots
        if let a = autoSelect { v.applyAutoSelect(index: a.index, token: a.token) }
        v.searchHits = searchHits
        v.currentHit = currentHit
        v.onEditingChanged = onEditingChanged
    }

    final class Coordinator: PageCanvasDelegate {
        var parent: PageCanvas
        init(_ parent: PageCanvas) { self.parent = parent }

        func canvas(_ c: PageCanvasUIView, didDrawInk p: [CGPoint]) { parent.onInk(p) }
        func canvas(_ c: PageCanvasUIView, didDrawMarkup r: CGRect) { parent.onMarkup(r) }
        func canvas(_ c: PageCanvasUIView, didDrawRect r: CGRect) { parent.onRect(r) }
        func canvas(_ c: PageCanvasUIView, didDrawLine from: CGPoint, to: CGPoint, arrow: Bool) {
            parent.onLine(from, to, arrow)
        }
        func canvas(_ c: PageCanvasUIView, didDrawPolygon p: [CGPoint]) { parent.onPolygon(p) }
        func canvas(_ c: PageCanvasUIView, didEraseRect r: CGRect) { parent.onErase(r) }
        func canvas(_ c: PageCanvasUIView, didAddWhiteout r: CGRect) { parent.onWhiteout(r) }
        func canvas(_ c: PageCanvasUIView, didTapText p: CGPoint) { parent.onText(p) }
        func canvas(_ c: PageCanvasUIView, didEditBlock block: MuTextBlock, text: String,
                    familyID: String, fontSize: CGFloat, bold: Bool, italic: Bool,
                    color: UIColor, alignment: Int, newRect: CGRect) {
            parent.onEditBlock(block, text, familyID, fontSize, bold, italic, color, alignment, newRect)
        }
        func canvas(_ c: PageCanvasUIView, didRequestReplaceImage pageRect: CGRect) {
            parent.onReplaceImage(pageRect)
        }
        func canvas(_ c: PageCanvasUIView, didResizeImageFrom oldRect: CGRect, to newRect: CGRect) {
            parent.onResizeImage(oldRect, newRect)
        }
        func canvas(_ c: PageCanvasUIView, didSelectAnnot index: Int?) { parent.onSelectAnnot(index) }
        func canvas(_ c: PageCanvasUIView, didMoveAnnot index: Int, by delta: CGPoint) {
            parent.onMoveAnnot(index, delta)
        }
        func canvas(_ c: PageCanvasUIView, didResizeAnnot index: Int, to rect: CGRect) {
            parent.onResizeAnnot(index, rect)
        }
        func canvas(_ c: PageCanvasUIView, didDeleteAnnot index: Int) {
            parent.onDeleteAnnot(index)
        }
        func canvas(_ c: PageCanvasUIView, didRequestEditText index: Int) {
            parent.onEditTextAnnot(index)
        }
    }
}
