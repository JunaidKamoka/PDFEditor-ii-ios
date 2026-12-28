//
//  CustomUI.swift
//  Custom, minimal popup + control components that replace the native alerts,
//  action sheets and menus across the app. Clean cards, solid fills, NO gradients.
//

import SwiftUI
import StoreKit

/// Brand accent: brick red, #A42516.
/// `acBrickUI` is the fixed swatch, for anything baked into an image or a PDF.
/// `acRed` is what the chrome uses; it steps up one shade in dark mode so labels and
/// glyphs stay readable on near-black surfaces.
let acBrickUI = UIColor(red: 164 / 255, green: 37 / 255, blue: 22 / 255, alpha: 1)
let acRedUI = UIColor { traits in
    traits.userInterfaceStyle == .dark
        ? UIColor(red: 200 / 255, green: 64 / 255, blue: 45 / 255, alpha: 1)
        : acBrickUI
}
let acRed = Color(acRedUI)
/// Lighter and deeper stops for the few gradient tiles (paywall, premium cards).
let acRedLight = Color(red: 0.80, green: 0.27, blue: 0.19)
let acRedDeep = Color(red: 0.56, green: 0.11, blue: 0.06)

/// Ask for an App Store review. The SwiftUI `\.requestReview` environment action is
/// iOS 16+, so go through StoreKit's `SKStoreReviewController`, which works on iOS 15.
@MainActor func requestAppReview() {
    guard let scene = UIApplication.shared.connectedScenes
        .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene else { return }
    SKStoreReviewController.requestReview(in: scene)
}

// MARK: - iOS 15 compatibility shims
//
// The deployment target is iOS 15, but the screens are written against a handful
// of iOS 16+ APIs. These wrappers keep the call sites unchanged while degrading
// gracefully on iOS 15 (the modern look/behaviour is preserved on iOS 16+).

/// Stand-in for `NavigationStack` (iOS 16+). `NavigationView` pinned to the stack
/// style behaves the same and stays single-column on iPad.
struct NavStack<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        NavigationView { content }
            .navigationViewStyle(.stack)
    }
}

extension View {
    /// `presentationDetents` + drag indicator on iOS 16+; a normal full sheet on iOS 15.
    @ViewBuilder func compatSheetHeight(_ height: CGFloat) -> some View {
        if #available(iOS 16.0, *) {
            self.presentationDetents([.height(height)])
                .presentationDragIndicator(.visible)
        } else {
            self
        }
    }

    /// Frosted material navigation bar on iOS 16+; iOS 15 keeps the system's
    /// default translucent bar.
    @ViewBuilder func frostedNavigationBar() -> some View {
        if #available(iOS 16.0, *) {
            self.toolbarBackground(.visible, for: .navigationBar)
                .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        } else {
            self
        }
    }

    /// Dismiss the keyboard as soon as a scroll begins (iOS 16+); no-op on iOS 15.
    @ViewBuilder func compatScrollDismissesKeyboard() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDismissesKeyboard(.immediately)
        } else {
            self
        }
    }
}

extension Text {
    /// `Text.tracking` is iOS 16+. On iOS 15 the text renders with default spacing.
    func compatTracking(_ value: CGFloat) -> Text {
        if #available(iOS 16.0, *) { return self.tracking(value) }
        return self
    }
}

// MARK: - Custom bottom-sheet popup

/// A dimmed-backdrop bottom card. Tap outside or a button to dismiss. Pushes up
/// with the keyboard automatically (the card is bottom-anchored in the safe area).
private struct AppSheetModifier<SheetBody: View>: ViewModifier {
    @Binding var isPresented: Bool
    @ViewBuilder var sheetBody: () -> SheetBody

    func body(content: Content) -> some View {
        content.overlay {
            ZStack(alignment: .bottom) {
                if isPresented {
                    Color.black.opacity(0.34)
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .onTapGesture { isPresented = false }

                    VStack(spacing: 0) {
                        Capsule().fill(Color(.systemGray3))
                            .frame(width: 40, height: 5)
                            .padding(.top, 9).padding(.bottom, 4)
                        sheetBody()
                            .padding(.horizontal, 18)
                            .padding(.top, 8)
                            .padding(.bottom, 14)
                    }
                    .frame(maxWidth: 480)                      // cap on iPad / large screens (centered)
                    .background(Color(.systemBackground),
                                in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                    .shadow(color: .black.opacity(0.18), radius: 22, y: 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.9), value: isPresented)
        }
    }
}

extension View {
    /// Presents a custom bottom-sheet card.
    func appSheet<C: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> C) -> some View {
        modifier(AppSheetModifier(isPresented: isPresented, sheetBody: content))
    }
}

// MARK: - Sheet building blocks

/// A title + optional subtitle at the top of a sheet.
struct SheetHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(spacing: 4) {
            Text(title).font(.app(18, weight: .bold)).foregroundStyle(.primary)
            if let subtitle {
                Text(subtitle).font(.app(13)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 6)
    }
}

/// A tappable action row (icon chip + label, optional destructive tint + chevron).
struct SheetActionRow: View {
    let glyph: String
    let title: String
    var tint: Color = acRed
    var destructive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill((destructive ? Color.red : tint).opacity(0.12))
                    PhIcon(glyph, size: 20).foregroundStyle(destructive ? Color.red : tint)
                }
                .frame(width: 42, height: 42)
                Text(title).font(.app(16, weight: .medium))
                    .foregroundStyle(destructive ? Color.red : Color.primary)
                Spacer()
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The big primary (filled) sheet button. Always shows a leading icon so the action
/// reads at a glance regardless of language — a checkmark (confirm) by default, or a
/// specific `glyph` (e.g. PH.save, PH.share) when the action is more concrete.
struct SheetPrimaryButton: View {
    let title: String
    var glyph: String? = nil          // override the default confirm checkmark
    var enabled: Bool = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let glyph { PhIcon(glyph, size: 17) }
                else { PhIcon(PH.check, size: 16) }
                Text(title).font(.app(16, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(enabled ? acRed : Color(.systemGray3),
                        in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain).disabled(!enabled)
    }
}

/// The secondary (tinted/neutral) sheet button. Shows a leading ✕ (dismiss) by
/// default, or a specific `glyph` when the action isn't a plain cancel.
struct SheetSecondaryButton: View {
    let title: String
    var glyph: String? = nil          // override the default dismiss ✕
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let glyph { PhIcon(glyph, size: 17) }
                else { PhIcon(PH.x, size: 15) }
                Text(title).font(.app(16, weight: .semibold))
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(Color(.systemGray5), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// A clean rounded text field for input sheets.
struct SheetTextField: View {
    let placeholder: String
    @Binding var text: String
    var body: some View {
        TextField(placeholder, text: $text)
            .font(.app(16))
            .padding(.horizontal, 14).padding(.vertical, 13)
            .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color(.systemGray4), lineWidth: 0.5))
            .autocorrectionDisabled()
    }
}
