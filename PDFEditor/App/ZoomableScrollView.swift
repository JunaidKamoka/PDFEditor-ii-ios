//
//  ZoomableScrollView.swift
//  A real UIScrollView host for smooth, finger-anchored pinch zoom + free pan.
//  Canonical pattern: the zooming view's frame is the UNZOOMED content size, the
//  scroll view manages contentSize during zoom automatically, and we only center
//  via contentInset (never by moving the view). updateUIView must NOT reset
//  contentSize every call (that caused the pan to snap back).
//

import SwiftUI
import UIKit

/// Toggle to log scroll/zoom diagnostics. NSLog shows in the Xcode console AND
/// in Console.app / `log stream` so it's easy to capture and share.
let kPDFZoomLogging = true
@inline(__always) func zlog(_ s: @autoclosure () -> String) {
    if kPDFZoomLogging { NSLog("[ZOOM] " + s()) }
}

/// Drives zoom from the +/- buttons and reports the current scale.
final class ZoomController: ObservableObject {
    @Published var scale: CGFloat = 1
    weak var scrollView: UIScrollView?

    func set(_ s: CGFloat, animated: Bool = true) {
        guard let sv = scrollView else { return }
        let clamped = min(max(s, sv.minimumZoomScale), sv.maximumZoomScale)
        zlog("button set zoom \(sv.zoomScale) -> \(clamped)")
        sv.setZoomScale(clamped, animated: animated)
    }
    func zoom(by factor: CGFloat) { set((scrollView?.zoomScale ?? scale) * factor) }

    /// Scroll so unscaled content-Y `y` sits just below the top bar (jump to a hit).
    func scrollTo(y: CGFloat, animated: Bool = true) {
        guard let sv = scrollView else { return }
        let top = sv.contentInset.top
        let maxY = max(-top, sv.contentSize.height - sv.bounds.height)
        let target = min(max(-top, y * sv.zoomScale - top), maxY)
        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: target), animated: animated)
    }
}

struct ZoomableScrollView<Content: View>: UIViewRepresentable {
    let contentSize: CGSize
    let minZoom: CGFloat
    let maxZoom: CGFloat
    let controller: ZoomController
    /// When true a drawing/annotation tool is active: one finger draws (touches go
    /// straight to the canvas) and the scroll pan needs TWO fingers, so a single-
    /// finger drag is never hijacked into a scroll. Pinch-zoom always works.
    var drawingMode: Bool = false
    /// Top inset so document content starts BELOW a floating top bar (the glass
    /// mode/find bar) yet can still scroll under it. Keeps the page from being
    /// hidden behind the bar while preserving the see-through glass effect.
    var topInset: CGFloat = 0
    var onVisible: ((CGRect) -> Void)? = nil
    @ViewBuilder var content: () -> Content

    func makeCoordinator() -> Coordinator { Coordinator(controller) }

    func makeUIView(context: Context) -> UIScrollView {
        let sv = UIScrollView()
        sv.delegate = context.coordinator
        sv.minimumZoomScale = minZoom
        sv.maximumZoomScale = maxZoom
        sv.bouncesZoom = true
        sv.backgroundColor = UIColor.systemGray4
        sv.contentInsetAdjustmentBehavior = .never
        sv.alwaysBounceVertical = true
        sv.showsVerticalScrollIndicator = true
        sv.showsHorizontalScrollIndicator = true
        // Seed the gesture config; updateUIView keeps it in sync with the tool.
        // In drawing mode deliver touches immediately (no ~150ms scroll-detection
        // delay) so a stroke starts on contact; otherwise keep the default delay
        // so a drag started on a text block can still become a scroll.
        sv.canCancelContentTouches = true
        sv.delaysContentTouches = !drawingMode
        sv.panGestureRecognizer.minimumNumberOfTouches = drawingMode ? 2 : 1

        let host = context.coordinator.host
        host.view.backgroundColor = .clear
        host.view.frame = CGRect(origin: .zero, size: contentSize)
        sv.addSubview(host.view)
        sv.contentSize = contentSize
        context.coordinator.lastSize = contentSize
        controller.scrollView = sv

        // Seed the top inset so the first page sits below the floating bar.
        context.coordinator.topInset = topInset
        sv.contentInset.top = topInset
        sv.verticalScrollIndicatorInsets.top = topInset
        sv.contentOffset.y = -topInset

        let dt = UITapGestureRecognizer(target: context.coordinator,
                                        action: #selector(Coordinator.handleDoubleTap(_:)))
        dt.numberOfTapsRequired = 2
        sv.addGestureRecognizer(dt)
        zlog("makeUIView contentSize=\(contentSize)")
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        context.coordinator.host.rootView = AnyView(content())
        context.coordinator.onVisible = onVisible

        // Tool changes (pan <-> draw) don't change contentSize, so sync the pan
        // recognizer every pass: drawing tools need TWO fingers to scroll so a
        // single-finger drag reaches the canvas; pan mode scrolls with one.
        let wantTouches = drawingMode ? 2 : 1
        if sv.panGestureRecognizer.minimumNumberOfTouches != wantTouches {
            sv.panGestureRecognizer.minimumNumberOfTouches = wantTouches
            sv.delaysContentTouches = !drawingMode
            zlog("drawingMode=\(drawingMode) -> pan minTouches=\(wantTouches)")
        }

        // Top bar shown/hidden (Read↔Markup, Find toggle) changes the inset.
        if context.coordinator.topInset != topInset {
            let wasAtTop = sv.contentOffset.y <= -context.coordinator.topInset + 0.5
            context.coordinator.topInset = topInset
            context.coordinator.centerContent(sv)
            if wasAtTop { sv.contentOffset.y = -topInset }   // keep pinned to the top
        }

        // ONLY relayout when the unzoomed content size genuinely changes
        // (e.g. page sizes resolved). Doing this every update snapped the pan back.
        if context.coordinator.lastSize != contentSize {
            zlog("contentSize changed \(context.coordinator.lastSize) -> \(contentSize) at zoom \(sv.zoomScale)")
            context.coordinator.lastSize = contentSize
            let host = context.coordinator.host.view!
            if sv.zoomScale == 1 {
                host.frame = CGRect(origin: .zero, size: contentSize)
                sv.contentSize = contentSize
            } else {
                // Keep the zoom transform; just update the extent.
                var b = host.bounds; b.size = contentSize; host.bounds = b
                sv.contentSize = CGSize(width: contentSize.width * sv.zoomScale,
                                        height: contentSize.height * sv.zoomScale)
            }
            context.coordinator.centerContent(sv)
            DispatchQueue.main.async { context.coordinator.report(sv) }
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        let controller: ZoomController
        var onVisible: ((CGRect) -> Void)?
        var lastSize: CGSize = .zero
        var topInset: CGFloat = 0
        init(_ controller: ZoomController) { self.controller = controller }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { host.view }

        func centerContent(_ sv: UIScrollView) {
            let insetX = max(0, (sv.bounds.width - sv.contentSize.width) / 2)
            let insetY = max(0, (sv.bounds.height - topInset - sv.contentSize.height) / 2)
            sv.contentInset = UIEdgeInsets(top: topInset + insetY, left: insetX, bottom: 0, right: insetX)
            sv.verticalScrollIndicatorInsets.top = topInset
        }

        func report(_ sv: UIScrollView) {
            let z = max(sv.zoomScale, 0.01)
            let r = CGRect(x: sv.contentOffset.x / z, y: sv.contentOffset.y / z,
                           width: sv.bounds.width / z, height: sv.bounds.height / z)
            onVisible?(r)
        }

        func scrollViewDidScroll(_ sv: UIScrollView) {
            zlog("didScroll offset=\(sv.contentOffset) zoom=\(sv.zoomScale) contentSize=\(sv.contentSize) inset=\(sv.contentInset) bounds=\(sv.bounds.size)")
            report(sv)
        }

        func scrollViewDidZoom(_ sv: UIScrollView) {
            centerContent(sv)
            if abs(controller.scale - sv.zoomScale) > 0.001 { controller.scale = sv.zoomScale }
            zlog("didZoom zoom=\(sv.zoomScale) contentSize=\(sv.contentSize) offset=\(sv.contentOffset) inset=\(sv.contentInset)")
            report(sv)
        }

        func scrollViewDidEndZooming(_ sv: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            zlog("didEndZooming scale=\(scale) contentSize=\(sv.contentSize) hostFrame=\(host.view.frame)")
        }

        // Named `handleDoubleTap`, NOT `doubleTap` — the bare selector `doubleTap:`
        // collides with a private UIKit selector and triggers App Store rejection
        // ITMS-90338 (non-public API usage).
        @objc func handleDoubleTap(_ g: UITapGestureRecognizer) {
            guard let sv = g.view as? UIScrollView else { return }
            let target: CGFloat = sv.zoomScale > 1.01 ? 1 : min(2.5, sv.maximumZoomScale)
            zlog("handleDoubleTap -> target \(target)")
            if target == 1 {
                sv.setZoomScale(1, animated: true)
            } else {
                let pt = g.location(in: host.view)
                let w = sv.bounds.width / target, h = sv.bounds.height / target
                sv.zoom(to: CGRect(x: pt.x - w/2, y: pt.y - h/2, width: w, height: h), animated: true)
            }
        }
    }
}
