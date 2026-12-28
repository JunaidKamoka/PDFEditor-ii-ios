//
//  SplashView.swift
//  Native SwiftUI launch animation: the app icon rebuilt from plain shapes in its
//  1024 design space (same coordinates as marketing/src/icon.html), animated in on
//  launch. No third-party dependency.
//

import SwiftUI

struct SplashView: View {
    var onFinished: () -> Void

    @State private var page = false     // tile + page arrive
    @State private var editor = false   // selection box around the edited line
    @State private var typed = false    // the line grows, caret follows

    private let bg = Color(red: 0.643, green: 0.145, blue: 0.086)   // #A42516
    private let display: CGFloat = 168   // on-screen icon size (1024 design space)

    var body: some View {
        ZStack {
            bg.ignoresSafeArea()
            IconArt(page: page, editor: editor, typed: typed)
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
            withAnimation(.easeInOut(duration: 0.5)) { typed = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { onFinished() }
    }
}

/// The icon, drawn in the source 1024×1024 design space and clipped to the icon tile.
private struct IconArt: View {
    var page: Bool
    var editor: Bool
    var typed: Bool

    private let brick = Color(red: 0.643, green: 0.145, blue: 0.086)   // #A42516
    private let deep  = Color(red: 0.561, green: 0.110, blue: 0.059)   // #8F1C0F
    private let fold  = Color(red: 0.906, green: 0.769, blue: 0.741)   // #E7C4BD
    private let wash  = Color(red: 0.965, green: 0.890, blue: 0.875)   // #F6E3DF
    private let faint = Color(red: 0.890, green: 0.710, blue: 0.678)   // #E3B5AD
    private let ink   = Color(red: 0.106, green: 0.071, blue: 0.063)   // #1B1210

    var body: some View {
        ZStack {
            brick
            Circle().fill(deep).frame(width: 1280, height: 1280).position(x: 1024, y: 1024)

            // ---- Page: slides in from the left edge it bleeds off ----
            Group {
                pagePath.fill(.white)
                foldPath.fill(fold)
                bar(250, x: 215, y: 260, brick)
                bar(210, x: 195, y: 554, faint)
            }
            .offset(x: page ? 0 : -140)

            Text("PDF").font(.app(262, weight: .black)).kerning(-4)
                .foregroundStyle(.white)
                .fixedSize()
                .position(x: 698, y: 829)

            // ---- The line being edited: selection box, handles, text, caret ----
            Group {
                Rectangle().fill(wash).frame(width: 424, height: 128).position(x: 290, y: 408)
                Rectangle().stroke(brick, lineWidth: 10).frame(width: 424, height: 128).position(x: 290, y: 408)
                ForEach(Array(handles.enumerated()), id: \.offset) { _, h in
                    Rectangle().fill(brick).frame(width: 40, height: 40).position(x: h.x, y: h.y)
                }
                bar(typed ? 250 : 150, x: 108 + (typed ? 125 : 75), y: 408, brick)
                Capsule().fill(ink).frame(width: 14, height: 88).position(x: typed ? 395 : 295, y: 408)
            }
            .scaleEffect(editor ? 1 : 0.94, anchor: .init(x: 290.0 / 1024, y: 408.0 / 1024))
            .opacity(editor ? 1 : 0)
        }
        .frame(width: 1024, height: 1024)
        .clipShape(RoundedRectangle(cornerRadius: 230, style: .continuous))
        .shadow(color: .black.opacity(0.28), radius: 60, x: 0, y: 30)
        .scaleEffect(page ? 1 : 0.88)
        .opacity(page ? 1 : 0)
    }

    private var handles: [CGPoint] {
        [CGPoint(x: 78, y: 344), CGPoint(x: 502, y: 344),
         CGPoint(x: 78, y: 472), CGPoint(x: 502, y: 472)]
    }

    private func bar(_ w: CGFloat, x: CGFloat, y: CGFloat, _ c: Color) -> some View {
        Capsule(style: .continuous).fill(c).frame(width: w, height: 44).position(x: x, y: y)
    }

    /// The white sheet. It runs off the left edge of the tile; the top-right corner
    /// is cut by the fold diagonal and the bottom-right corner is rounded.
    private var pagePath: Path {
        Path { p in
            p.move(to: CGPoint(x: -80, y: 126))
            p.addLine(to: CGPoint(x: 420, y: 126))
            p.addLine(to: CGPoint(x: 590, y: 296))
            p.addArc(tangent1End: CGPoint(x: 590, y: 676), tangent2End: CGPoint(x: -80, y: 676), radius: 80)
            p.addLine(to: CGPoint(x: -80, y: 676))
            p.closeSubpath()
        }
    }

    /// The folded-back flap sitting inside the fold line.
    private var foldPath: Path {
        Path { p in
            p.move(to: CGPoint(x: 420, y: 126))
            p.addLine(to: CGPoint(x: 590, y: 296))
            p.addLine(to: CGPoint(x: 480, y: 296))
            p.addQuadCurve(to: CGPoint(x: 420, y: 236), control: CGPoint(x: 420, y: 296))
            p.closeSubpath()
        }
    }
}
