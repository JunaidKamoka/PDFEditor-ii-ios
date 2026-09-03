//
//  SplashView.swift
//  Native SwiftUI launch animation — a faithful recreation of the PDF Editor app
//  icon (the same shapes/coords as the source Lottie), animated in on first launch.
//  No third-party dependency. Solid fills only, no gradients.
//

import SwiftUI

struct SplashView: View {
    var onFinished: () -> Void

    @State private var page = false      // white page + lines + PDF reveal
    @State private var editor = false    // highlight + EDITOR + selection box
    @State private var cursorMoved = false

    private let bg = Color(red: 0.86, green: 0, blue: 0.06)
    private let display: CGFloat = 168   // on-screen icon size (1024 design space)

    var body: some View {
        ZStack {
            bg.ignoresSafeArea()
            IconArt(page: page, editor: editor, cursorMoved: cursorMoved)
                .frame(width: 1024, height: 1024)
                .scaleEffect(display / 1024)
                .frame(width: display, height: display)
        }
        .onAppear { run() }
    }

    private func run() {
        withAnimation(.spring(response: 0.55, dampingFraction: 0.7)) { page = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            withAnimation(.easeOut(duration: 0.35)) { editor = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            withAnimation(.easeInOut(duration: 0.5)) { cursorMoved = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { onFinished() }
    }
}

/// The icon, drawn in the source 1024×1024 design space.
private struct IconArt: View {
    var page: Bool
    var editor: Bool
    var cursorMoved: Bool

    private let red    = Color(red: 0.86, green: 0,    blue: 0.06)
    private let red2   = Color(red: 0.82, green: 0,    blue: 0.05)
    private let pink   = Color(red: 0.95, green: 0.45, blue: 0.50)
    private let fold   = Color(red: 0.89, green: 0.90, blue: 0.92)
    private let yellow = Color(red: 1.0,  green: 0.88, blue: 0.25)
    private let dark   = Color(red: 0.05, green: 0.06, blue: 0.07)
    private let ink    = Color(red: 0.03, green: 0.03, blue: 0.03)

    var body: some View {
        ZStack {
            // ---- White page (scales + fades in) ----
            Group {
                docPath.fill(.white)
                    .shadow(color: .black.opacity(0.16), radius: 26, x: 0, y: 14)
                foldPath.fill(fold)                                        // folded corner (integral dog-ear)
                roundBar(320, 30, 430, 238, red2)                          // doc lines (left-aligned)
                roundBar(410, 30, 475, 323, red2)
                roundBar(250, 30, 395, 408, pink)
                Text("PDF").font(.system(size: 248, weight: .heavy))
                    .foregroundStyle(red).position(x: 512, y: 548)
            }
            .scaleEffect(page ? 1 : 0.86, anchor: .center)
            .opacity(page ? 1 : 0)

            // ---- Editor selection (fades + scales in) — centered, with clear
            // margins inside the page so the box + handles never touch the edges.
            Group {
                Rectangle().fill(yellow).frame(width: 280, height: 165).position(x: 400, y: 757)
                Text("EDITOR").font(.system(size: 100, weight: .heavy))
                    .foregroundStyle(dark).position(x: 512, y: 760)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .stroke(red, lineWidth: 5)
                    .frame(width: 516, height: 170).position(x: 512, y: 755)
                ForEach(Array(handles.enumerated()), id: \.offset) { _, h in
                    Rectangle().fill(red).frame(width: 24, height: 24).position(x: h.x, y: h.y)
                }
                Capsule().fill(dark).frame(width: 4, height: 140).position(x: 512, y: 762)   // caret
            }
            .scaleEffect(editor ? 1 : 0.94, anchor: .init(x: 512.0 / 1024, y: 755.0 / 1024))
            .opacity(editor ? 1 : 0)

            // ---- Cursor (slides into place) ----
            cursor
                .fill(ink)
                .frame(width: 70, height: 108)
                .position(x: cursorMoved ? 567 : 630, y: cursorMoved ? 869 : 904)
                .opacity(editor ? 1 : 0)
        }
        .frame(width: 1024, height: 1024)
    }

    private var handles: [CGPoint] {
        [CGPoint(x: 254, y: 670), CGPoint(x: 512, y: 670), CGPoint(x: 770, y: 670),
         CGPoint(x: 254, y: 840), CGPoint(x: 512, y: 840), CGPoint(x: 770, y: 840)]
    }

    private func roundBar(_ w: CGFloat, _ h: CGFloat, _ x: CGFloat, _ y: CGFloat, _ c: Color) -> some View {
        Capsule(style: .continuous).fill(c).frame(width: w, height: h).position(x: x, y: y)
    }

    // Page bounds in the 1024 design space; top-right corner is a real fold.
    private var pageL: CGFloat { 119 }
    private var pageR: CGFloat { 905 }
    private var pageT: CGFloat { 111 }
    private var pageB: CGFloat { 969 }
    private var pageRadius: CGFloat { 70 }
    private var foldSize: CGFloat { 150 }

    /// The white page: a rounded rectangle whose TOP-RIGHT corner is cut by the
    /// fold diagonal (so the fold is part of the shape, not a mismatched overlay).
    private var docPath: Path {
        Path { p in
            let L = pageL, R = pageR, T = pageT, B = pageB, r = pageRadius, f = foldSize
            p.move(to: CGPoint(x: L + r, y: T))
            p.addLine(to: CGPoint(x: R - f, y: T))                                   // top → fold
            p.addLine(to: CGPoint(x: R, y: T + f))                                   // diagonal fold edge
            p.addArc(tangent1End: CGPoint(x: R, y: B), tangent2End: CGPoint(x: L, y: B), radius: r)  // right + BR
            p.addArc(tangent1End: CGPoint(x: L, y: B), tangent2End: CGPoint(x: L, y: T), radius: r)  // bottom + BL
            p.addArc(tangent1End: CGPoint(x: L, y: T), tangent2End: CGPoint(x: R, y: T), radius: r)  // left + TL
            p.closeSubpath()
        }
    }

    /// The folded-back flap (dog-ear) sitting inside the fold line.
    private var foldPath: Path {
        Path { p in
            let R = pageR, T = pageT, f = foldSize
            p.move(to: CGPoint(x: R - f, y: T))
            p.addLine(to: CGPoint(x: R, y: T + f))
            p.addLine(to: CGPoint(x: R - f, y: T + f))
            p.closeSubpath()
        }
    }

    private func tri(_ pts: [[CGFloat]]) -> Path {
        Path { p in
            p.move(to: CGPoint(x: pts[0][0], y: pts[0][1]))
            for v in pts.dropFirst() { p.addLine(to: CGPoint(x: v[0], y: v[1])) }
            p.closeSubpath()
        }
    }

    /// Cursor arrow in its own 70×108 local space.
    private var cursor: Path {
        Path { p in
            let v: [[CGFloat]] = [[0, 0], [0, 82], [22, 62], [36, 108], [55, 100], [40, 55], [70, 55]]
            p.move(to: CGPoint(x: v[0][0], y: v[0][1]))
            for q in v.dropFirst() { p.addLine(to: CGPoint(x: q[0], y: q[1])) }
            p.closeSubpath()
        }
    }
}
