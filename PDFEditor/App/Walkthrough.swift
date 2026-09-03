//
//  Walkthrough.swift
//  A coach-mark / spotlight walkthrough: a blurred backdrop with a cut-out
//  around one target control at a time, a pulsing highlight ring, and a tooltip
//  card. Targets tag themselves with `.tourAnchor("id")`; an ancestor reads the
//  frames via .overlayPreferenceValue and hands them to `WalkthroughLayer`.
//
//  Purely presentational — the host owns the step index and any side effects
//  (e.g. switching the editor's Read/Markup/Edit mode as the spotlight moves).
//

import SwiftUI

// MARK: - Anchor plumbing

/// Collects the bounds of every `.tourAnchor(id:)` view, keyed by id.
struct TourAnchorKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

extension View {
    /// Publishes this view's bounds under `id` so the walkthrough can spotlight it.
    func tourAnchor(_ id: String) -> some View {
        anchorPreference(key: TourAnchorKey.self, value: .bounds) { [id: $0] }
    }
}

// MARK: - Step model

/// One coach-mark: which tagged control to spotlight + what to say about it.
struct WalkStep {
    let anchorID: String
    let glyph: String
    let title: String
    let body: String
}

// MARK: - Spotlight cut-out

/// Whole-canvas rect with a rounded rect subtracted (use with `eoFill: true`),
/// so masking the backdrop punches a clear hole over the target.
private struct SpotlightMask: Shape {
    let hole: CGRect
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.addRect(rect)
        p.addRoundedRect(in: hole, cornerSize: CGSize(width: radius, height: radius))
        return p
    }
}

// MARK: - The layer

struct WalkthroughLayer: View {
    let step: WalkStep
    let index: Int
    let count: Int
    let size: CGSize          // the host overlay's coordinate space (full-screen)
    let spot: CGRect?         // resolved target frame in `size` space; nil until measured
    let onNext: () -> Void
    let onSkip: () -> Void

    @State private var pulse = false

    private let red = Color(red: 0.85, green: 0.13, blue: 0.13)
    private let radius: CGFloat = 16

    /// Padded halo around the target.
    private var hole: CGRect? { spot?.insetBy(dx: -10, dy: -9) }

    var body: some View {
        ZStack {
            backdrop
            ring
            tooltip
        }
        .animation(.easeInOut(duration: 0.3), value: spot)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) { pulse = true }
        }
    }

    // Blurred + dimmed everywhere except the spotlight. Absorbs all touches
    // (the tour is button-driven) so nothing behind it can be tapped by accident.
    private var backdrop: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay(Color.black.opacity(0.28))
            .mask {
                if let hole {
                    SpotlightMask(hole: hole, radius: radius)
                        .fill(Color.white, style: FillStyle(eoFill: true))
                } else {
                    Rectangle().fill(Color.white)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { }                 // swallow background taps
            .frame(width: size.width, height: size.height)
            .position(x: size.width / 2, y: size.height / 2)
    }

    @ViewBuilder private var ring: some View {
        if let hole {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(red, lineWidth: 2.5)
                .frame(width: hole.width, height: hole.height)
                .position(x: hole.midX, y: hole.midY)
                .shadow(color: red.opacity(0.7), radius: pulse ? 11 : 3)
                .opacity(pulse ? 1 : 0.65)
                .allowsHitTesting(false)
        }
    }

    // Card pinned to the opposite half from the spotlight, so they never overlap
    // and the card is always fully on-screen.
    private var tooltip: some View {
        let spotLow = (spot?.midY ?? size.height) > size.height * 0.52
        return card
            .frame(maxWidth: 420)
            .padding(.horizontal, 18)
            .frame(width: size.width, height: size.height,
                   alignment: spotLow ? .top : .bottom)
            .padding(.top, spotLow ? 66 : 0)
            .padding(.bottom, spotLow ? 0 : 46)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 11) {
                ZStack {
                    Circle().fill(red.opacity(0.16)).frame(width: 40, height: 40)
                    PhIcon(step.glyph, size: 20).foregroundStyle(red)
                }
                Text(step.title).font(.app(18, weight: .bold)).foregroundStyle(.white)
                Spacer(minLength: 6)
                Text("\(index + 1) of \(count)")
                    .font(.app(12, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
            }
            Text(step.body)
                .font(.app(14)).foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(action: onSkip) {
                    Text("Skip").font(.app(14, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
                }
                .buttonStyle(.plain)
                Spacer()
                HStack(spacing: 5) {
                    ForEach(0..<count, id: \.self) { d in
                        Circle().fill(d == index ? red : Color.white.opacity(0.28))
                            .frame(width: 6, height: 6)
                    }
                }
                Spacer()
                Button(action: onNext) {
                    HStack(spacing: 5) {
                        Text(index == count - 1 ? "Done" : "Next").font(.app(14, weight: .bold))
                        if index < count - 1 {
                            PhIcon(PH.arrowRight, size: 13)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(red, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(Color(white: 0.11).opacity(0.97), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.white.opacity(0.09), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
    }
}
