//
//  RootView.swift
//  App shell — a custom floating tab bar (Home / My Files / Recents / Tools + add)
//  over a clean, minimal home. All chrome is custom (no native tab bar / alerts),
//  solid fills only — NO gradients. Phosphor line icons throughout.
//

import SwiftUI
import UniformTypeIdentifiers
import StoreKit

// MARK: - Appearance (Light / Dark / System)

enum AppAppearance: String, CaseIterable, Identifiable {
    case light, dark, system
    var id: String { rawValue }
    var label: String { self == .system ? "System" : self == .light ? "Light" : "Dark" }
    var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
}

// MARK: - Tabs + shared shell state

enum AppTab: Hashable { case home, files, tools }

@MainActor final class AppShell: ObservableObject {
    @Published var tab: AppTab = .home

    // Full-screen flows (cover the tab bar automatically).
    @Published var openDoc: PDFFile?
    @Published var signDoc: PDFFile?
    @Published var showTranslate = false
    @Published var showScan = false

    // Watch handoff: a tool the Tools screen should auto-open ("merge" / "compress").
    @Published var pendingToolID: String?

    // Custom popups.
    @Published var showAdd = false
    @Published var showSettings = false
    @Published var showCustomize = false
    @Published var newPDF = false
    @Published var actionTarget: PDFFile?
    @Published var renameTarget: PDFFile?
    @Published var deleteTarget: PDFFile?
    @Published var shareURL: URL?

    // Import.
    @Published var importing = false
    enum ImportIntent { case open, sign }
    var importIntent: ImportIntent = .open
    // Mode the editor opens in for the NEXT document (Annotate tile → .markup).
    var pendingEditorMode: EditorMode = .read
    // True while the document currently in the editor was reached through a paid
    // action (a gated open, or a tool/scan/sign result). Editing/saving such a doc
    // is free; reset to false when the editor closes. See `gateEdit()`.
    var editSessionPaid = false

    func open(_ file: PDFFile) { editSessionPaid = true; openDoc = file }   // tool results (post-gate) call this
    func openGated(_ file: PDFFile) {                                    // user file taps — gated
        if gateTool() { pendingEditorMode = .read; editSessionPaid = true; openDoc = file }
    }
    func importPDF(_ intent: ImportIntent = .open, editorMode: EditorMode = .read) {
        // Check-only here: the free use is consumed when a file is actually picked,
        // so cancelling the picker doesn't burn one of the 3 free uses.
        guard canUseTool() else { return }
        importIntent = intent; pendingEditorMode = editorMode; importing = true
    }

    // MARK: Premium gating — 3 free actions (open · tool · edit), then a paywall.
    @Published var showPaywall = false
    var paywallForced = false        // launch paywall: hide the close (X) for a couple seconds
    static let freeLimit = 3
    var freeToolUses: Int {
        get { UserDefaults.standard.integer(forKey: "freeToolUses") }
        set { UserDefaults.standard.set(newValue, forKey: "freeToolUses") }
    }
    var freeUsesLeft: Int { max(0, AppShell.freeLimit - freeToolUses) }

    /// Check-only gate: `true` if a tool may run now (premium or free uses left);
    /// otherwise presents the paywall. Does NOT consume a use — call `consumeFreeUse()`
    /// when the action actually happens (file picked, scan completed), so a cancelled
    /// picker never burns one of the free uses.
    func canUseTool() -> Bool {
        if Store.shared.isPremium { return true }
        if freeToolUses >= AppShell.freeLimit { withAnimation(.easeInOut(duration: 0.28)) { showPaywall = true }; return false }
        return true
    }

    /// Spends one free use (no-op for premium subscribers).
    func consumeFreeUse() { if !Store.shared.isPremium { freeToolUses += 1 } }

    /// Check + consume in one step — for actions that happen immediately on tap
    /// (opening an existing file), where there is no cancellable picker in between.
    @discardableResult
    func gateTool() -> Bool {
        guard canUseTool() else { return false }
        consumeFreeUse()
        return true
    }

    /// Gate for *editing* — entering Markup/Edit, or saving in the editor. A document
    /// you already paid to open (the common case) edits freely for the rest of that
    /// session; an unpaid document spends one free try, or shows the paywall once the
    /// 3 free tries are gone. This is what stops editing from being unlimited.
    @discardableResult
    func gateEdit() -> Bool {
        if Store.shared.isPremium || editSessionPaid { return true }
        if freeToolUses >= AppShell.freeLimit { return false }   // blocked — editor shows its own paywall
        consumeFreeUse(); editSessionPaid = true                  // pay once, then free for this session
        return true
    }
}

// MARK: - Premium store (StoreKit 2)

@MainActor final class Store: ObservableObject {
    static let shared = Store()
    static let monthlyID = "pdf.editor.ai.tool.monthly"
    static let yearlyID  = "pdf.editor.ai.tool.yearly"

    @Published private(set) var products: [Product] = []
    @Published private(set) var isPremium = false
    @Published private(set) var trialEligible = true
    @Published var purchasing = false
    /// True once the first entitlement check has completed — gates the launch paywall
    /// so a paying subscriber never sees it flash while StoreKit loads.
    @Published private(set) var entitlementsResolved = false

    private var updates: Task<Void, Never>?

    var monthly: Product? { products.first { $0.id == Store.monthlyID } }
    var yearly:  Product? { products.first { $0.id == Store.yearlyID } }

    private init() {
        // Stay in sync with renewals, refunds, revocations, Ask-to-Buy approvals, etc.
        updates = Task { [weak self] in
            for await update in Transaction.updates {
                if case .verified(let t) = update { await t.finish() }
                await self?.refresh()
            }
        }
        Task { await load(); await refresh(); entitlementsResolved = true }
    }
    deinit { updates?.cancel() }

    func load() async {
        guard let p = try? await Product.products(for: [Store.monthlyID, Store.yearlyID]) else { return }
        products = p.sorted { $0.price < $1.price }
        if let sub = (yearly ?? monthly)?.subscription {
            trialEligible = await sub.isEligibleForIntroOffer
        }
    }

    /// Recompute entitlement from current transactions (handles expiry / cancellation / revoke).
    func refresh() async {
        var premium = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result,
                  t.productID == Store.monthlyID || t.productID == Store.yearlyID,
                  t.revocationDate == nil else { continue }
            if let exp = t.expirationDate, exp < Date() { continue }   // lapsed / cancelled & ended
            premium = true
        }
        #if DEBUG
        // Debug builds run fully unlocked (no paywall, no free-use limit) so testing
        // never trips the gate. Pass -freeuser to exercise the real free-user flows
        // (launch paywall, gating, lock screens). Release is untouched.
        if !CommandLine.arguments.contains("-freeuser") { premium = true }
        #endif
        isPremium = premium
    }

    @discardableResult
    func purchase(_ product: Product) async -> Bool {
        purchasing = true; defer { purchasing = false }
        guard let result = try? await product.purchase() else { return false }
        switch result {
        case .success(let verification):
            if case .verified(let t) = verification { await t.finish(); await refresh() }
            return isPremium
        case .pending, .userCancelled: return false
        @unknown default: return false
        }
    }

    func restore() async {
        try? await AppStore.sync()
        await refresh()
    }
}

// MARK: - Smart review prompt
//
// Fires after the user *completes* actions (a tool/editor/sign/scan/translate flow
// finishes). Shows a custom "Enjoying the app?" pre-prompt first — only happy taps
// reach Apple's native review sheet, so we never burn the (throttled) native prompt
// on an unhappy user. Frequency is capped + cooled-down.

@MainActor final class ReviewManager: ObservableObject {
    static let shared = ReviewManager()
    @Published var askEnjoy = false       // step 1: "Enjoying PDF Editor?"
    @Published var askFeedback = false    // step 2 (only if "Not really")

    private let d = UserDefaults.standard
    private init() {}

    private var actions: Int { get { d.integer(forKey: "rvActions") } set { d.set(newValue, forKey: "rvActions") } }
    private var shown: Int   { get { d.integer(forKey: "rvShown")   } set { d.set(newValue, forKey: "rvShown") } }
    private var lastAt: TimeInterval { get { d.double(forKey: "rvLastAt") } set { d.set(newValue, forKey: "rvLastAt") } }
    private var rated: Bool  { get { d.bool(forKey: "rvRated") } set { d.set(newValue, forKey: "rvRated") } }

    /// Call after a meaningful, successful action. Surfaces the pre-prompt occasionally.
    func recordAction() {
        guard !rated, shown < 4 else { return }                  // stop once rated / after 4 asks
        actions += 1
        let milestone = (actions == 2) || (actions > 2 && (actions - 2) % 5 == 0)   // 2nd, then every +5
        guard milestone else { return }
        let now = Date().timeIntervalSince1970
        guard lastAt == 0 || now - lastAt > 2 * 86_400 else { return }   // ≥ 2-day cooldown
        lastAt = now; shown += 1
        withAnimation(.easeInOut(duration: 0.22)) { askEnjoy = true }
    }

    func markRated() { rated = true }
}

/// Counts a completed tool action for the smart review prompt when the flow's view
/// disappears AFTER producing a result — so the prompt appears on the screen below,
/// never hidden under a fullScreenCover, and cancelled flows never count.
extension View {
    func reviewOnSuccess(_ succeeded: @escaping @autoclosure () -> Bool) -> some View {
        onDisappear { if succeeded() { ReviewManager.shared.recordAction() } }
    }
}

/// Signals when the splash has finished, so the launch paywall appears (and its
/// 2-second close timer starts) exactly when the home is on screen.
@MainActor final class AppLaunch: ObservableObject {
    static let shared = AppLaunch()
    @Published var splashDone = false
    private init() {}
}

/// In-theme dialog (Onest · brand red · gold stars) used for the review prompt.
private struct RatingDialog: View {
    var stars: Bool = true
    let title: String
    let message: String
    let primary: String
    var secondary: String? = nil
    let tertiary: String
    var onPrimary: () -> Void
    var onSecondary: () -> Void = {}
    var onTertiary: () -> Void

    private let gold = Color(red: 0.96, green: 0.65, blue: 0.14)

    var body: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea().onTapGesture { onTertiary() }
            VStack(spacing: 0) {
                if stars {
                    HStack(spacing: 5) {
                        ForEach(0..<5, id: \.self) { _ in
                            Image(systemName: "star.fill").font(.system(size: 22)).foregroundStyle(gold)
                        }
                    }.padding(.bottom, 18)
                }
                Text(title).font(.app(20, weight: .bold)).multilineTextAlignment(.center).foregroundStyle(.primary)
                Text(message).font(.app(14)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.top, 7)

                VStack(spacing: 10) {
                    Button(action: onPrimary) {
                        Text(primary).font(.app(16.5, weight: .bold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 15)
                            .background(acRed, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .shadow(color: acRed.opacity(0.3), radius: 8, y: 4)
                    }
                    if let secondary {
                        Button(action: onSecondary) {
                            Text(secondary).font(.app(16, weight: .semibold)).foregroundStyle(.primary)
                                .frame(maxWidth: .infinity).padding(.vertical, 15)
                                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }
                    }
                    Button(action: onTertiary) {
                        Text(tertiary).font(.app(15, weight: .medium)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 11)
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 22)
            }
            .padding(26)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.22), radius: 30, y: 12)
            .frame(maxWidth: 360)              // cap width on iPad / large screens
            .padding(.horizontal, 24)
        }
    }
}

/// Sweeping highlight that runs across the paywall CTA (the HTML `.shim` layer).
private struct CTAShimmer: View {
    @State private var phase: CGFloat = -0.6
    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(LinearGradient(colors: [.white.opacity(0), .white.opacity(0.5), .white.opacity(0)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: geo.size.width * 0.45, height: geo.size.height * 2.6)
                .rotationEffect(.degrees(18))
                .position(x: geo.size.width * phase, y: geo.size.height / 2)
        }
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: false).delay(0.4)) {
                phase = 1.6
            }
        }
    }
}

// MARK: - Paywall (3 minimal variants, presented at random)

struct PaywallView: View {
    @EnvironmentObject var store: Store
    @Environment(\.openURL) private var openURL
    @AppStorage("appearance") private var appearanceRaw = AppAppearance.system.rawValue
    var onClose: () -> Void
    var closeDelay: Double = 0                              // seconds to hide the X (forced launch paywall)
    @Environment(\.horizontalSizeClass) private var hSize   // .regular = iPad
    @State private var showClose = false

    private static var initialVariant: Int {
        #if DEBUG
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "-pwvariant"), i + 1 < a.count, let n = Int(a[i + 1]), (0..<3).contains(n) { return n }
        #endif
        return Int.random(in: 0..<3)
    }
    @State private var variant = PaywallView.initialVariant   // 0 Airy · 1 Tabbed · 2 Single
    @State private var yearly = true

    private let termsURL   = URL(string: "https://nicholasharry.store/legal/terms")!
    private let privacyURL = URL(string: "https://nicholasharry.store/legal/privacy")!
    private let gold = Color(red: 0.96, green: 0.65, blue: 0.14)
    private let green = Color(red: 0.14, green: 0.66, blue: 0.35)

    private let features: [(String, String)] = [
        (PH.swap,   "Unlimited conversions"),
        (PH.eraser, "Remove watermarks"),
        (PH.scan,   "OCR & document scanning"),
        (PH.grid,   "Batch processing & all tools"),
        (PH.bolt,   "Priority support & no ads"),
    ]
    private var gridFeatures: [(String, String)] {
        [(PH.swap, "Unlimited conversions"), (PH.eraser, "Remove watermarks"),
         (PH.scan, "OCR & scanning"), (PH.grid, "Batch processing"),
         (PH.pdf, "Every PDF tool"), (PH.bolt, "Ad-free & priority")]
    }

    private var monthlyPrice: String { store.monthly?.displayPrice ?? "$7.99" }
    private var yearlyPrice:  String { store.yearly?.displayPrice ?? "$29.99" }
    private var perMonthFromYear: String {
        guard let y = store.yearly else { return "$2.50" }
        return (y.price / 12).formatted(y.priceFormatStyle)
    }
    /// Yearly savings vs 12× monthly, computed from live prices (falls back to 67%).
    private var savingsPct: Int {
        guard let m = store.monthly?.price, let y = store.yearly?.price, m > 0, m * 12 > y else { return 67 }
        let full = m * 12
        let v = NSDecimalNumber(decimal: (full - y) / full * 100).intValue
        return (5...95).contains(v) ? v : 67     // sane range only, else default
    }
    /// "Start for free" while the intro offer is available, otherwise "Continue".
    private var ctaTitle: String { store.trialEligible ? "Start for free" : "Continue" }
    private func planSub(_ price: String, yr: Bool) -> String {
        store.trialEligible ? "7-day free trial, then \(price)/\(yr ? "yr" : "mo")" : "\(price) / \(yr ? "year" : "month")"
    }

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            Group {
                switch variant {
                case 0:  airy
                case 1:  tabbed
                default: single
                }
            }
            .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 20)
            // iPad only: centre a phone-sized modal. On iPhone fill the screen
            // (a 760pt cap was shrinking phones, cutting top & bottom).
            .frame(maxWidth: hSize == .regular ? 460 : .infinity,
                   maxHeight: hSize == .regular ? 760 : .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if store.purchasing {
                Color.black.opacity(0.2).ignoresSafeArea()
                ProgressView().scaleEffect(1.3).tint(acRed)
                    .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .preferredColorScheme(AppAppearance(rawValue: appearanceRaw)?.scheme)
        .onChange(of: store.isPremium) { isPrem in if isPrem { onClose() } }
        .onAppear {
            if closeDelay <= 0 { showClose = true }
            else {
                DispatchQueue.main.asyncAfter(deadline: .now() + closeDelay) {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { showClose = true }
                }
            }
            // The one-shot product fetch at app init can fail (offline launch) — retry
            // here so the subscribe button is never silently dead.
            if store.products.isEmpty { Task { await store.load() } }
        }
    }

    // MARK: shared pieces

    private var closeBar: some View {
        HStack {
            if showClose {
                Button { onClose() } label: {
                    PhIcon(PH.x, size: 15).foregroundStyle(.secondary)
                        .frame(width: 32, height: 32).background(Color(.secondarySystemBackground), in: Circle())
                }
                .transition(.opacity.combined(with: .scale(scale: 0.5)))
            } else {
                Color.clear.frame(width: 32, height: 32)   // reserve space until the X reveals
            }
            Spacer()
            Button { Task { await store.restore() } } label: {
                Text("Restore").font(.app(13, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private func proBadge(_ size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(LinearGradient(colors: [gold, acRed], startPoint: .topLeading, endPoint: .bottomTrailing))
            PhIcon("sparkles", size: size * 0.46).foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: acRed.opacity(0.3), radius: 10, y: 5)
    }

    private func featureRow(_ f: (String, String)) -> some View {
        HStack(spacing: 14) {
            PhIcon(f.0, size: 21).foregroundStyle(acRed).frame(width: 26)
            Text(f.1).font(.app(15.5, weight: .medium)).foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
    }

    private func checkRow(_ title: String) -> some View {
        HStack(spacing: 11) {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .frame(width: 21, height: 21).background(green, in: Circle())
            Text(title).font(.app(15, weight: .medium))
            Spacer(minLength: 0)
        }
    }

    private func planRow(title: String, sub: String, isYearly: Bool, badge: String? = nil) -> some View {
        let on = (yearly == isYearly)
        return Button { yearly = isYearly } label: {
            HStack(spacing: 13) {
                Circle().strokeBorder(on ? acRed : Color(.systemGray3), lineWidth: on ? 6 : 2)
                    .frame(width: 21, height: 21)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.app(14.5, weight: .bold))
                    Text(sub).font(.app(11.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                if let badge {
                    Text(badge).font(.app(10, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 9).padding(.vertical, 4).background(acRed, in: Capsule())
                }
            }
            .padding(14)
            .background(on ? acRed.opacity(0.06) : Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(on ? acRed : Color(.systemGray4), lineWidth: on ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }

    private func segItem(_ title: String, isYearly: Bool) -> some View {
        let on = (yearly == isYearly)
        return Button { yearly = isYearly } label: {
            Text(title).font(.app(13.5, weight: .bold)).foregroundStyle(on ? Color.primary : .secondary)
                .frame(maxWidth: .infinity).padding(.vertical, 11)
                .background(on ? Color(.systemBackground) : .clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .shadow(color: on ? .black.opacity(0.08) : .clear, radius: 4, y: 2)
        }
        .buttonStyle(.plain)
    }

    private func gridCell(_ f: (String, String)) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            PhIcon(f.0, size: 19).foregroundStyle(acRed)
                .frame(width: 38, height: 38).background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            Text(f.1).font(.app(12.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var ctaButton: some View {
        Button { buy() } label: {
            Text(ctaTitle).font(.app(16.5, weight: .bold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 17)
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(acRed)
                        CTAShimmer()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .shadow(color: acRed.opacity(0.34), radius: 10, y: 5)
        }
        .buttonStyle(.plain)
    }

    private var legalFooter: some View {
        HStack(spacing: 6) {
            Button("Terms") { openURL(termsURL) }
            Text("·")
            Button("Privacy") { openURL(privacyURL) }
            Text("·")
            Button("Restore") { Task { await store.restore() } }
        }
        .font(.app(11)).foregroundStyle(.tertiary).buttonStyle(.plain)
    }

    private func buy() {
        guard let p = (yearly ? store.yearly : store.monthly) ?? store.yearly ?? store.monthly else { return }
        Task { if await store.purchase(p) { onClose() } }
    }

    // MARK: variant 0 — Airy

    private var airy: some View {
        VStack(spacing: 0) {
            closeBar
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    PhIcon("sparkles", size: 13).foregroundStyle(acRed)
                    Text("PRO").font(.app(12, weight: .bold)).compatTracking(1.5).foregroundStyle(acRed)
                }
                .padding(.horizontal, 12).padding(.vertical, 6).background(acRed.opacity(0.10), in: Capsule())
                Text("Everything,\nunlocked.").font(.app(37, weight: .black)).compatTracking(-1.4).padding(.top, 16)
                Text("Edit, convert & sign without limits.").font(.app(15, weight: .light)).foregroundStyle(.secondary).padding(.top, 10)
                // Honest value line — never fabricate ratings/user counts (App Review risk).
                Text("7-day free trial · cancel anytime")
                    .font(.app(12.5)).foregroundStyle(.secondary).padding(.top, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)

            VStack(spacing: 0) {
                ForEach(features.indices, id: \.self) { i in
                    featureRow(features[i])
                    if i < features.count - 1 { Spacer(minLength: 6) }
                }
            }
            .frame(maxHeight: .infinity).padding(.vertical, 18)

            VStack(spacing: 10) {
                planRow(title: "Yearly", sub: planSub(yearlyPrice, yr: true), isYearly: true, badge: "SAVE \(savingsPct)%")
                planRow(title: "Monthly", sub: "\(monthlyPrice) / month", isYearly: false)
            }
            ctaButton.padding(.top, 14)
            VStack(spacing: 6) {
                Text(store.trialEligible ? "No charge for 7 days · cancel anytime" : "Cancel anytime")
                    .font(.app(11)).foregroundStyle(.tertiary)
                legalFooter
            }.padding(.top, 10)
        }
    }

    // MARK: variant 1 — Tabbed

    private var tabbed: some View {
        VStack(spacing: 0) {
            closeBar
            VStack(spacing: 12) {
                proBadge(62)
                (Text("PDF Editor ").foregroundColor(.primary) + Text("Pro").foregroundColor(acRed))
                    .font(.app(25, weight: .black))
                Text("7-day free trial · cancel anytime").font(.app(12.5)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.top, 14)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(gridFeatures.indices, id: \.self) { gridCell(gridFeatures[$0]) }
            }
            .frame(maxHeight: .infinity).padding(.vertical, 20)

            VStack(spacing: 14) {
                HStack(spacing: 0) {
                    segItem("Monthly", isYearly: false)
                    segItem("Yearly · \(savingsPct)% off", isYearly: true)
                }
                .padding(4).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(spacing: 3) {
                    (Text(yearly ? yearlyPrice : monthlyPrice).font(.app(29, weight: .black))
                        + Text(yearly ? " / year" : " / month").font(.app(14)).foregroundColor(.secondary))
                    Text(store.trialEligible ? "7-day free trial · just \(perMonthFromYear)/mo" : "billed \(yearly ? "yearly" : "monthly")")
                        .font(.app(12)).foregroundStyle(.secondary)
                }
                ctaButton
                legalFooter
            }
        }
    }

    // MARK: variant 2 — Single

    private var single: some View {
        VStack(alignment: .leading, spacing: 0) {
            closeBar
            Text("Go unlimited\nwith Pro.").font(.app(32, weight: .black)).compatTracking(-1.3).padding(.top, 14)
            Text("The whole PDF studio, no limits.").font(.app(15, weight: .light)).foregroundStyle(.secondary).padding(.top, 9)

            VStack(spacing: 0) {
                ForEach(features.indices, id: \.self) { i in
                    checkRow(features[i].1)
                    if i < features.count - 1 { Spacer(minLength: 6) }
                }
            }
            .frame(maxHeight: .infinity).padding(.vertical, 18)

            Text("CONVERT TO & FROM").font(.app(11, weight: .semibold)).compatTracking(0.8).foregroundStyle(.tertiary)
            HStack(spacing: 16) {
                ForEach(["Word", "Excel", "PowerPoint", "GDocs", "GDrive"], id: \.self) { BrandLogo(name: $0, size: 26) }
            }.padding(.top, 11)

            Button { yearly = true } label: {
                HStack(spacing: 13) {
                    Circle().strokeBorder(acRed, lineWidth: 6).frame(width: 21, height: 21)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(store.trialEligible ? "7 days free, then \(yearlyPrice)/yr" : "\(yearlyPrice) / year").font(.app(15, weight: .bold))
                        Text("Just \(perMonthFromYear) / month · billed yearly").font(.app(11.5)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .background(acRed.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(acRed, lineWidth: 1.5))
            }
            .buttonStyle(.plain).padding(.top, 18)

            ctaButton.padding(.top, 13)
            Button { withAnimation { variant = 0 } } label: {
                Text("View all plans").font(.app(13, weight: .medium)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain).padding(.top, 11)
            legalFooter.frame(maxWidth: .infinity).padding(.top, 7)
        }
    }
}

// MARK: - Root

struct RootView: View {
    @StateObject private var library = LibraryModel()
    @StateObject private var shell = AppShell()
    @StateObject private var prefs = HomeToolPrefs()
    @State private var renameText = ""
    @State private var newName = ""
    @State private var importFailed = false
    @State private var debugCrop = false   // DEBUG: -crop opens the Crop view on the sample
    @State private var debugFormFill: URL? = nil   // DEBUG: -formfill opens Fill Form on a Documents PDF
    @State private var debugDocView: URL? = nil    // DEBUG: -docview opens the Document Viewer on a Documents file
    @ObservedObject private var review = ReviewManager.shared
    @ObservedObject private var launch = AppLaunch.shared
    @ObservedObject private var store = Store.shared
    @State private var launchPaywallShown = false
    @Environment(\.openURL) private var rvOpenURL

    var body: some View {
        ZStack(alignment: .bottom) {
            Color(.systemBackground).ignoresSafeArea()

            Group {
                switch shell.tab {
                case .home:    HomeScreen()
                case .files:   FilesScreen()
                case .tools:   ToolsScreen()
                }
            }
            .frame(maxWidth: 760)                               // iPad: centered readable column
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            AppTabBar()

            // Paywall as a full-screen overlay (reliable above the stacked covers).
            if shell.showPaywall {
                PaywallView(onClose: { withAnimation(.easeInOut(duration: 0.28)) { shell.showPaywall = false; shell.paywallForced = false } },
                            closeDelay: shell.paywallForced ? 2 : 0)
                    .environmentObject(Store.shared)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(50)
            }
            #if DEBUG
            if debugCrop, let u = Bundle.main.url(forResource: "sample", withExtension: "pdf") {
                CropView(input: u) { _ in debugCrop = false }.environmentObject(library).zIndex(60)
            }
            if let u = debugFormFill {
                FormFillView(input: u) { _ in debugFormFill = nil }.environmentObject(library).zIndex(61)
            }
            if let u = debugDocView {
                DocumentViewerView(input: u) { _ in debugDocView = nil }.environmentObject(library).zIndex(61)
            }
            #endif

            // Custom (in-theme) review prompts — replaces the native alert.
            if review.askEnjoy {
                RatingDialog(title: "Enjoying PDF Editor?",
                             message: "A quick rating really helps us keep improving.",
                             primary: "Love it! 😍", secondary: "Not really", tertiary: "Maybe later",
                             onPrimary: { withAnimation(.easeInOut(duration: 0.2)) { review.askEnjoy = false }; review.markRated(); requestAppReview() },
                             onSecondary: { withAnimation(.easeInOut(duration: 0.2)) { review.askEnjoy = false; review.askFeedback = true } },
                             onTertiary: { withAnimation(.easeInOut(duration: 0.2)) { review.askEnjoy = false } })
                    .transition(.opacity).zIndex(70)
            }
            if review.askFeedback {
                RatingDialog(stars: false, title: "Thanks for the honesty",
                             message: "Tell us what we could do better?",
                             primary: "Send feedback", tertiary: "No thanks",
                             onPrimary: { withAnimation(.easeInOut(duration: 0.2)) { review.askFeedback = false }; rvOpenURL(URL(string: "https://nicholasharry.store/contact")!) },
                             onTertiary: { withAnimation(.easeInOut(duration: 0.2)) { review.askFeedback = false } })
                    .transition(.opacity).zIndex(70)
            }
        }
        .environmentObject(library)
        .environmentObject(shell)
        .environmentObject(prefs)
        .environmentObject(Store.shared)
        .tint(acRed)
        // Smart review: when any action flow (editor / sign / scan / translate) closes,
        // count it as a completed action and occasionally surface the rating prompt.
        // (Fill & Sign records via reviewOnSuccess on its own view — success only.)
        .onChange(of: shell.openDoc != nil || shell.showScan || shell.showTranslate) { active in
            // Debounced: chained flows (Scan → Editor) drop to inactive for ~0.35s
            // mid-handoff — only count the close if we're STILL inactive shortly after,
            // so one session isn't double-counted and the prompt can't fire mid-flow.
            if !active {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    let stillInactive = shell.openDoc == nil
                        && !shell.showScan && !shell.showTranslate
                    if stillInactive { ReviewManager.shared.recordAction() }
                }
            }
        }
        // Forced premium screen on every launch (free users) — fires once BOTH the
        // splash has finished AND StoreKit has resolved entitlements, so a paying
        // subscriber never sees the paywall flash while their status loads.
        .onChange(of: launch.splashDone) { _ in maybeShowLaunchPaywall() }
        .onChange(of: store.entitlementsResolved) { _ in maybeShowLaunchPaywall() }
        // Apple Watch companion: route the watch's quick-tool actions into the app
        // and keep its recent-files glance in sync.
        .onChange(of: library.files) { files in
            WatchBridge.shared.sendRecents(files.map(\.name))
        }
        .onAppear {
            library.load()
            WatchBridge.shared.activate()
            WatchBridge.shared.setHandler { [shell, library] action, file in
                switch action {
                case .scan:
                    if shell.canUseTool() { shell.showScan = true }
                case .merge:
                    shell.tab = .tools; shell.pendingToolID = "merge"
                case .compress:
                    shell.tab = .tools; shell.pendingToolID = "compress"
                case .openFile:
                    if let file, let f = library.files.first(where: { $0.name == file }) { shell.openGated(f) }
                case .makeQR, .requestRecents:
                    WatchBridge.shared.sendRecents(library.files.map(\.name))   // .makeQR is handled in the reply path
                }
            }
            WatchBridge.shared.sendRecents(library.files.map(\.name))
            #if DEBUG
            if CommandLine.arguments.contains("-translate") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { shell.showTranslate = true }
            }
            if CommandLine.arguments.contains("-editBar") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { if let f = library.files.first { shell.open(f) } }
            }
            if CommandLine.arguments.contains("-settings") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { shell.showSettings = true }
            }
            if CommandLine.arguments.contains("-files") { shell.tab = .files }
            if CommandLine.arguments.contains("-annotate") {   // Annotate tile path: editor opens in Markup
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    if let f = library.files.first { shell.pendingEditorMode = .markup; shell.open(f) }
                }
            }
            if CommandLine.arguments.contains("-filemenu") {   // opens the file action sheet (⋯ / long-press)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { shell.actionTarget = library.files.first }
            }
            if CommandLine.arguments.contains("-deletefirst") {  // exercises the delete confirm + delete path
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard let f = library.files.first else { return }
                    NSLog("DELETE-TEST before: %d files, deleting '%@'", library.files.count, f.name)
                    shell.deleteTarget = f
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        library.delete(f); shell.deleteTarget = nil   // same as the sheet's Delete button
                        NSLog("DELETE-TEST after: %d files, exists=%d", library.files.count,
                              FileManager.default.fileExists(atPath: f.url.path) ? 1 : 0)
                    }
                }
            }
            if CommandLine.arguments.contains("-tools") { shell.tab = .tools }
            if CommandLine.arguments.contains("-paywall") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    withAnimation(.easeInOut(duration: 0.28)) { shell.showPaywall = true }
                }
            }
            if CommandLine.arguments.contains("-crop") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { debugCrop = true }
            }
            if CommandLine.arguments.contains("-formfill") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    let u = docs.appendingPathComponent("Sample-Fillable-PDF.pdf")
                    if FileManager.default.fileExists(atPath: u.path) { debugFormFill = u }
                }
            }
            if CommandLine.arguments.contains("-fillsign") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    let u = docs.appendingPathComponent("Sample-Fillable-PDF.pdf")
                    if FileManager.default.fileExists(atPath: u.path) { shell.signDoc = PDFFile(url: u) }
                }
            }
            if CommandLine.arguments.contains("-markup") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    let u = docs.appendingPathComponent("Welcome to PDF Editor.pdf")
                    if FileManager.default.fileExists(atPath: u.path) { shell.open(PDFFile(url: u)) }
                }
            }
            if CommandLine.arguments.contains("-docview") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    let files = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? []
                    if let u = files.first(where: { $0.deletingPathExtension().lastPathComponent == "docviewtest" }) { debugDocView = u }
                }
            }
            if CommandLine.arguments.contains("-rate") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { withAnimation(.easeInOut(duration: 0.22)) { ReviewManager.shared.askEnjoy = true } }
            }
            if CommandLine.arguments.contains("-gatefire") {   // simulate a tool tap to exercise the free-use gate
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    NSLog("GATE-TEST before: uses=%d limit=%d", shell.freeToolUses, AppShell.freeLimit)
                    let allowed = shell.gateTool()
                    NSLog("GATE-TEST result: allowed=%d showPaywall=%d uses=%d", allowed ? 1 : 0, shell.showPaywall ? 1 : 0, shell.freeToolUses)
                }
            }
            #endif
        }

        // Editor / sign / translate as full-screen covers (they sit above the bar).
        .fullScreenCover(item: $shell.openDoc, onDismiss: { shell.pendingEditorMode = .read; shell.editSessionPaid = false }) { f in
            NavStack { EditorView(documentURL: f.url, initialMode: shell.pendingEditorMode, gate: { shell.gateEdit() }) }
                .environmentObject(library).environmentObject(shell)
                .tint(acRed)
        }
        .fullScreenCover(item: $shell.signDoc) { f in
            FillSignView(input: f.url) { opened in
                shell.signDoc = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(opened) }
            }
            .environmentObject(library)
        }
        .fullScreenCover(isPresented: $shell.showTranslate) {
            LiveTranslateView(onClose: { shell.showTranslate = false })
        }
        .fullScreenCover(isPresented: $shell.showScan) {
            ScanToPDFView { opened in
                shell.showScan = false
                shell.consumeFreeUse()   // a scan was actually completed (cancel spends nothing)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(opened) }
            }
            .environmentObject(library)
        }

        // System file picker (kept native — it's a provider, not chrome).
        .fileImporter(isPresented: $shell.importing, allowedContentTypes: [.pdf],
                      allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let u = urls.first else { return }   // cancelled — no use spent
            guard let f = library.importFile(from: u) else { importFailed = true; return }
            shell.consumeFreeUse()   // the gated action actually happened
            switch shell.importIntent {
            case .open: shell.open(f)
            case .sign: shell.signDoc = f
            }
        }
        .alert("Couldn't import that file", isPresented: $importFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Make sure the file is downloaded and try again.")
        }

        // Custom popups (dim covers the tab bar too).
        .appSheet(isPresented: $shell.showAdd) { addSheet }
        .appSheet(isPresented: $shell.newPDF) { newSheet }
        .fullScreenCover(isPresented: $shell.showSettings) {
            SettingsView(onClose: { shell.showSettings = false }, onUpgrade: {
                shell.showSettings = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    withAnimation(.easeInOut(duration: 0.28)) { shell.showPaywall = true }
                }
            })
            .environmentObject(library).environmentObject(Store.shared)
        }
        .appSheet(isPresented: $shell.showCustomize) { customizeSheet }
        .appSheet(isPresented: bind(\.actionTarget)) { if let f = shell.actionTarget { actionSheet(f) } }
        .appSheet(isPresented: bind(\.renameTarget)) { if let f = shell.renameTarget { renameSheet(f) } }
        .appSheet(isPresented: bind(\.deleteTarget)) { if let f = shell.deleteTarget { deleteSheet(f) } }
        .sheet(isPresented: Binding(get: { shell.shareURL != nil },
                                    set: { if !$0 { shell.shareURL = nil } })) {
            if let url = shell.shareURL { ShareSheet(items: [url]) }
        }
    }

    /// Bool binding from an optional `PDFFile?` key path on the shell.
    private func bind(_ kp: ReferenceWritableKeyPath<AppShell, PDFFile?>) -> Binding<Bool> {
        Binding(get: { shell[keyPath: kp] != nil },
                set: { if !$0 { shell[keyPath: kp] = nil } })
    }

    // MARK: popups

    private var addSheet: some View {
        VStack(spacing: 4) {
            SheetHeader(title: "Create or Import")
            SheetActionRow(glyph: PH.save, title: "Import a PDF", tint: acRed) {
                shell.showAdd = false; shell.importPDF(.open)
            }
            SheetActionRow(glyph: PH.filePlus, title: "New Blank PDF", tint: .blue) {
                shell.showAdd = false; newName = "Untitled"; shell.newPDF = true
            }
            SheetActionRow(glyph: PH.sign, title: "Fill & Sign a PDF", tint: .indigo) {
                shell.showAdd = false; shell.importPDF(.sign)
            }
        }
    }

    private var newSheet: some View {
        VStack(spacing: 14) {
            SheetHeader(title: "New PDF", subtitle: "Create a blank document")
            SheetTextField(placeholder: "Document name", text: $newName)
            HStack(spacing: 10) {
                SheetSecondaryButton(title: "Cancel") { shell.newPDF = false }
                SheetPrimaryButton(title: "Create") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    shell.newPDF = false
                    if let f = library.createBlank(named: name.isEmpty ? "Untitled" : name) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { shell.openGated(f) }
                    }
                }
            }
        }
    }

    /// Launch paywall: once per launch, only after entitlements have actually resolved
    /// (never flash it at a premium user). DEBUG builds are premium by default, so
    /// this only fires there under -freeuser.
    private func maybeShowLaunchPaywall() {
        guard launch.splashDone, store.entitlementsResolved, !store.isPremium,
              !shell.showPaywall, !launchPaywallShown else { return }
        launchPaywallShown = true
        shell.paywallForced = true
        withAnimation(.easeInOut(duration: 0.3)) { shell.showPaywall = true }
    }

    private func actionSheet(_ f: PDFFile) -> some View {
        VStack(spacing: 2) {
            SheetHeader(title: f.name)
            SheetActionRow(glyph: PH.editText, title: "Open", tint: acRed) {
                shell.actionTarget = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { shell.openGated(f) }
            }
            SheetActionRow(glyph: PH.note, title: "Rename", tint: .blue) {
                renameText = f.name; shell.actionTarget = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { shell.renameTarget = f }
            }
            SheetActionRow(glyph: PH.copy, title: "Duplicate", tint: .green) {
                shell.actionTarget = nil; library.duplicate(f)
            }
            SheetActionRow(glyph: PH.share, title: "Share", tint: .teal) {
                shell.actionTarget = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { shell.shareURL = f.url }
            }
            SheetActionRow(glyph: PH.trash, title: "Delete", destructive: true) {
                shell.actionTarget = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { shell.deleteTarget = f }
            }
        }
    }

    private func renameSheet(_ f: PDFFile) -> some View {
        VStack(spacing: 14) {
            SheetHeader(title: "Rename")
            SheetTextField(placeholder: "Name", text: $renameText)
            HStack(spacing: 10) {
                SheetSecondaryButton(title: "Cancel") { shell.renameTarget = nil }
                SheetPrimaryButton(title: "Save") {
                    library.rename(f, to: renameText); shell.renameTarget = nil
                }
            }
        }
    }

    private func deleteSheet(_ f: PDFFile) -> some View {
        VStack(spacing: 14) {
            SheetHeader(title: "Delete \u{201C}\(f.name)\u{201D}?",
                        subtitle: "This permanently removes the document.")
            HStack(spacing: 10) {
                SheetSecondaryButton(title: "Cancel") { shell.deleteTarget = nil }
                Button {
                    library.delete(f); shell.deleteTarget = nil
                } label: {
                    HStack(spacing: 8) { PhIcon(PH.trash, size: 16); Text("Delete") }
                        .font(.app(16, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                }.buttonStyle(.plain)
            }
        }
    }


    private var customizeSheet: some View {
        VStack(spacing: 2) {
            SheetHeader(title: "Customize Home", subtitle: "Pick the tools shown on Home")
            ForEach(HomeTool.all) { t in
                Button { prefs.toggle(t.id) } label: {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 11, style: .continuous).fill(t.tint.opacity(0.12))
                            PhIcon(t.glyph, size: 19).foregroundStyle(t.tint)
                        }.frame(width: 40, height: 40)
                        Text(t.title).font(.app(16, weight: .medium)).foregroundStyle(.primary)
                        Spacer()
                        PhIcon(prefs.isOn(t.id) ? PH.checkCircle : PH.circle, size: 22)
                            .foregroundStyle(prefs.isOn(t.id) ? acRed : Color(.systemGray3))
                    }
                    .padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            SheetPrimaryButton(title: "Done") { shell.showCustomize = false }.padding(.top, 8)
        }
    }
}

// MARK: - Custom floating tab bar

struct AppTabBar: View {
    @EnvironmentObject var shell: AppShell

    var body: some View {
        HStack(spacing: 0) {
            item(.home, "Home", PH.house)
            item(.files, "My Files", PH.folder)
            launchItem("Scan", PH.scan) { if shell.canUseTool() { shell.showScan = true } }
            launchItem("Translate", PH.translate) { if shell.gateTool() { shell.showTranslate = true } }
            item(.tools, "Tools", PH.grid)
            Button { shell.showAdd = true } label: {                      // red rounded-square + FAB
                PhIcon(PH.plus, size: 23).foregroundStyle(.white)
                    .frame(width: 50, height: 50)
                    .background(LinearGradient(colors: [Color(red: 0.94, green: 0.27, blue: 0.25), Color(red: 0.78, green: 0.10, blue: 0.10)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: acRed.opacity(0.40), radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: 620)                                                  // iPad: keep items grouped + centered
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .background(Color(.systemBackground), ignoresSafeAreaEdges: .bottom)   // solid white (adapts to dark)
        .overlay(alignment: .top) {
            Rectangle().fill(Color(.separator).opacity(0.5)).frame(height: 0.5)
        }
        .shadow(color: .black.opacity(0.06), radius: 10, y: -2)               // subtle lift off the content
    }

    private func item(_ t: AppTab, _ title: String, _ glyph: String) -> some View {
        barItem(on: shell.tab == t, title: title, glyph: glyph) {
            withAnimation(.easeInOut(duration: 0.18)) { shell.tab = t }
        }
    }

    private func launchItem(_ title: String, _ glyph: String, action: @escaping () -> Void) -> some View {
        barItem(on: false, title: title, glyph: glyph, action: action)
    }

    private func barItem(on: Bool, title: String, glyph: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                PhIcon(glyph, size: 23).foregroundStyle(on ? acRed : Color.secondary)
                Text(title).font(.app(10, weight: on ? .semibold : .medium))
                    .foregroundStyle(on ? acRed : Color.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Home tools (customizable)

struct HomeTool: Identifiable {
    let id: String
    let title: String
    let glyph: String
    let tint: Color
    var featured: Bool = false
    let run: @MainActor (AppShell) -> Void

    static let all: [HomeTool] = [
        .init(id: "edit", title: "Edit PDF", glyph: PH.editText, tint: acRed, featured: true) { $0.importPDF(.open) },
        .init(id: "annotate", title: "Annotate", glyph: PH.highlighter, tint: .orange) { $0.importPDF(.open, editorMode: .markup) },
        .init(id: "convert", title: "Convert", glyph: PH.swap, tint: Color(red: 0.11, green: 0.52, blue: 0.95)) { $0.tab = .tools },
        .init(id: "sign", title: "Fill & Sign", glyph: PH.sign, tint: .indigo) { $0.importPDF(.sign) },
        .init(id: "translate", title: "Translate", glyph: PH.translate, tint: Color(red: 0.9, green: 0.32, blue: 0.55)) { if $0.gateTool() { $0.showTranslate = true } },
        .init(id: "tools", title: "All Tools", glyph: PH.grid, tint: Color(red: 0.2, green: 0.65, blue: 0.5)) { $0.tab = .tools },
    ]

    static var allIDs: [String] { all.map(\.id) }
}

/// Persisted selection of which Home tools are shown (live-updating).
@MainActor final class HomeToolPrefs: ObservableObject {
    @Published var selected: [String] { didSet { UserDefaults.standard.set(selected, forKey: "homeTools") } }
    init() { selected = UserDefaults.standard.array(forKey: "homeTools") as? [String] ?? HomeTool.allIDs }
    func isOn(_ id: String) -> Bool { selected.contains(id) }
    func toggle(_ id: String) {
        if selected.contains(id) { selected.removeAll { $0 == id } } else { selected.append(id) }
    }
    var shown: [HomeTool] { HomeTool.all.filter { selected.contains($0.id) } }
}

// MARK: - Home screen

struct HomeScreen: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var shell: AppShell
    @EnvironmentObject var prefs: HomeToolPrefs
    @EnvironmentObject var store: Store

    private let cols = [GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                header
                banner
                toolsSection
                recentsSection
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .padding(.bottom, 120)
        }
    }

    private var header: some View {
        ZStack {
            Text("Home").font(.app(21, weight: .bold))
            HStack {
                Button { shell.showSettings = true } label: {
                    PhIcon(PH.gear, size: 20).foregroundStyle(.primary)
                        .frame(width: 42, height: 42)
                        .background(Color(.systemGray6), in: Circle())
                }.buttonStyle(.plain)
                if !store.isPremium {
                    Button { withAnimation(.easeInOut(duration: 0.28)) { shell.showPaywall = true } } label: {
                        Image(systemName: "crown.fill").font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Color(red: 0.92, green: 0.64, blue: 0.07))   // golden
                            .frame(width: 42, height: 42)
                            .background(Color(.systemGray6), in: Circle())
                    }.buttonStyle(.plain)
                }
                Spacer()
                Button { shell.showCustomize = true } label: {
                    HStack(spacing: 6) {
                        PhIcon(PH.sliders, size: 15)
                        Text("Customize").font(.app(15, weight: .semibold))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color(.systemGray6), in: Capsule())
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
    }

    private var banner: some View {
        Button { shell.importPDF(.open) } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.94, green: 0.27, blue: 0.25), Color(red: 0.78, green: 0.10, blue: 0.10)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    PhIcon(PH.pdf, size: 26).foregroundStyle(.white)
                }.frame(width: 50, height: 50)
                    .shadow(color: acRed.opacity(0.32), radius: 8, y: 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Open a PDF").font(.app(17, weight: .bold)).foregroundStyle(.primary)
                    Text("Edit, annotate, sign & convert — anything")
                        .font(.app(12.5)).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 8)
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(acRed.opacity(0.12))
                    PhIcon(PH.plus, size: 19).foregroundStyle(acRed)
                }.frame(width: 34, height: 34)
            }
            .padding(16)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color(.systemGray5), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.06), radius: 9, y: 3)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18)
    }

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("Tools for you") { shell.tab = .tools }
            LazyVGrid(columns: cols, spacing: 12) {
                ForEach(prefs.shown) { t in
                    Button { t.run(shell) } label: { ToolTile(tool: t) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
        }
    }

    private var recentsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("My Files") { shell.tab = .files }
            if library.files.isEmpty {
                EmptyHint(glyph: PH.pdf, title: "No documents yet",
                          subtitle: "Tap + to import or create a PDF.")
                    .padding(.horizontal, 18)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(library.files.prefix(8))) { f in
                            RecentThumb(file: f, thumb: library.thumbnails[f.url],
                                        pages: library.pageCounts[f.url],
                                        date: library.modifiedDates[f.url]) { shell.actionTarget = f }
                                .onTapGesture { shell.openGated(f) }
                                .onLongPressGesture { shell.actionTarget = f }
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }
        }
    }

    private func sectionHeader(_ title: String, tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 6) {
                Text(title).font(.app(20, weight: .bold)).foregroundStyle(.primary)
                PhIcon(PH.caretRight, size: 15).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 18)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct ToolTile: View {
    let tool: HomeTool
    private var gradient: LinearGradient {
        LinearGradient(colors: [Color(red: 0.94, green: 0.27, blue: 0.25), Color(red: 0.72, green: 0.10, blue: 0.10)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(tool.featured ? AnyShapeStyle(Color.white.opacity(0.22)) : AnyShapeStyle(tool.tint.opacity(0.14)))
                PhIcon(tool.glyph, size: 23).foregroundStyle(tool.featured ? Color.white : tool.tint)
            }.frame(width: 44, height: 44)
            Spacer(minLength: 14)
            Text(tool.title).font(.app(15, weight: .semibold))
                .foregroundStyle(tool.featured ? Color.white : Color.primary)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 108)
        .padding(14)
        .background(tool.featured ? AnyShapeStyle(gradient) : AnyShapeStyle(Color(.systemBackground)),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(tool.featured ? Color.clear : Color(.systemGray5), lineWidth: 0.7))
        .shadow(color: tool.featured ? acRed.opacity(0.30) : Color.black.opacity(0.06),
                radius: tool.featured ? 12 : 7, y: tool.featured ? 6 : 3)
    }
}

private struct RecentThumb: View {
    let file: PDFFile
    let thumb: UIImage?
    let pages: Int?
    let date: Date?
    var onMore: () -> Void = {}
    private static let rel: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .abbreviated; return f
    }()
    private var meta: String {
        let p = pages.map { "\($0) page\($0 == 1 ? "" : "s")" } ?? "PDF"
        if let date { return "\(p)  ·  \(Self.rel.localizedString(for: date, relativeTo: Date()))" }
        return p
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(.systemGray5))
                if let thumb {
                    Image(uiImage: thumb).resizable().scaledToFill()
                        .frame(width: 138, height: 116, alignment: .top)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                } else { ProgressView() }
            }
            .frame(width: 138, height: 116)
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color(.systemGray4).opacity(0.55), lineWidth: 0.5))

            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name).font(.app(13.5, weight: .semibold)).lineLimit(1)
                    Text(meta).font(.app(11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 2)
                Button(action: onMore) {
                    PhIcon(PH.more, size: 18).foregroundStyle(.secondary)
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .frame(width: 138)
            .padding(.top, 9)
        }
        .padding(9)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).stroke(Color(.systemGray5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.05), radius: 7, y: 3)
        .contentShape(Rectangle())
    }
}

struct EmptyHint: View {
    let glyph: String; let title: String; let subtitle: String
    var body: some View {
        VStack(spacing: 10) {
            PhIcon(glyph, size: 38).foregroundStyle(.secondary)
            Text(title).font(.app(16, weight: .semibold))
            Text(subtitle).font(.app(14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 44)
        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - My Files

struct FilesScreen: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var shell: AppShell
    @State private var search = ""
    @State private var listView = false
    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 16)]

    private var files: [PDFFile] {
        search.isEmpty ? library.files
            : library.files.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("My Files").font(.app(34, weight: .bold))
                    Spacer()
                    Button { withAnimation(.easeInOut(duration: 0.2)) { listView.toggle() } } label: {
                        PhIcon(listView ? PH.grid : PH.list, size: 19).foregroundStyle(.secondary)
                            .frame(width: 38, height: 38)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, 18).padding(.top, 8)
                searchField
                if files.isEmpty {
                    EmptyHint(glyph: PH.folder, title: "No files",
                              subtitle: "Tap + to import or create a PDF.").padding(.horizontal, 18)
                } else if listView {
                    LazyVStack(spacing: 0) {
                        ForEach(files) { f in
                            FileRow(file: f, thumb: library.thumbnails[f.url],
                                    pages: library.pageCounts[f.url], size: library.fileSizes[f.url],
                                    date: library.modifiedDates[f.url]) { shell.actionTarget = f }
                                .onTapGesture { shell.openGated(f) }
                                .onLongPressGesture { shell.actionTarget = f }
                            if f.id != files.last?.id { Divider().padding(.leading, 71) }
                        }
                    }
                    .padding(.horizontal, 18)
                } else {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(files) { f in
                            FileCard(file: f, thumb: library.thumbnails[f.url],
                                     pages: library.pageCounts[f.url],
                                     date: library.modifiedDates[f.url]) { shell.actionTarget = f }
                                .onTapGesture { shell.openGated(f) }
                                .onLongPressGesture { shell.actionTarget = f }
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }
            .padding(.bottom, 120)
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            PhIcon(PH.search, size: 17).foregroundStyle(.secondary)
            TextField("Search files", text: $search).font(.app(16))
            if !search.isEmpty {
                Button { search = "" } label: { PhIcon(PH.xCircle, size: 18).foregroundStyle(.secondary) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Color(.systemGray6), in: Capsule())
        .padding(.horizontal, 18)
    }
}

/// My Files list-view row (toggled from the grid via the header button).
private struct FileRow: View {
    let file: PDFFile
    let thumb: UIImage?
    let pages: Int?
    let size: String?
    let date: Date?
    var onMore: () -> Void = {}
    private static let rel: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .abbreviated; return f
    }()
    private var meta: String {
        var parts: [String] = []
        if let pages { parts.append("\(pages) page\(pages == 1 ? "" : "s")") }
        if let size { parts.append(size) }
        if let date { parts.append(Self.rel.localizedString(for: date, relativeTo: Date())) }
        return parts.joined(separator: "  ·  ")
    }
    var body: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(.systemGray5))
                if let thumb {
                    Image(uiImage: thumb).resizable().scaledToFill()
                        .frame(width: 44, height: 56, alignment: .top)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else { ProgressView() }
            }
            .frame(width: 44, height: 56)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.systemGray4).opacity(0.5), lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name).font(.app(15, weight: .semibold)).lineLimit(1)
                Text(meta).font(.app(11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            Button(action: onMore) {
                PhIcon(PH.more, size: 19).foregroundStyle(.tertiary).frame(width: 30, height: 30)
            }.buttonStyle(.plain)
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

// MARK: - Recents

struct RecentsScreen: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var shell: AppShell

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Recents").font(.app(34, weight: .bold)).padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 4)
                if library.files.isEmpty {
                    EmptyHint(glyph: PH.clock, title: "Nothing recent",
                              subtitle: "Documents you open appear here.").padding(.horizontal, 18)
                } else {
                    ForEach(library.files) { f in
                        RecentRow(file: f, thumb: library.thumbnails[f.url],
                                  pages: library.pageCounts[f.url], size: library.fileSizes[f.url])
                            .onTapGesture { shell.openGated(f) }
                            .padding(.horizontal, 18)
                        Divider().padding(.leading, 84)
                    }
                }
            }
            .padding(.bottom, 120)
        }
    }
}

private struct RecentRow: View {
    @EnvironmentObject var shell: AppShell
    let file: PDFFile
    let thumb: UIImage?
    let pages: Int?
    let size: String?

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(.systemGray5))
                if let thumb {
                    Image(uiImage: thumb).resizable().scaledToFill()
                        .frame(width: 52, height: 66)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }
            .frame(width: 52, height: 66)
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color(.systemGray4), lineWidth: 0.5))

            VStack(alignment: .leading, spacing: 4) {
                Text(file.name).font(.app(16, weight: .semibold)).lineLimit(1)
                HStack(spacing: 5) {
                    PhIcon(PH.pdf, size: 11).foregroundStyle(acRed)
                    Text(pages.map { "\($0) page\($0 == 1 ? "" : "s")" } ?? "PDF")
                    if let size { Text("\u{2022} \(size)") }
                }
                .font(.app(12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { shell.actionTarget = file } label: {
                PhIcon(PH.more, size: 20).foregroundStyle(.secondary)
                    .frame(width: 38, height: 38).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

// MARK: - File card (grid)

struct FileCard: View {
    let file: PDFFile
    let thumb: UIImage?
    let pages: Int?
    let date: Date?
    var onMore: () -> Void = {}
    private static let rel: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .abbreviated; return f
    }()
    private var meta: String {
        let p = pages.map { "\($0) page\($0 == 1 ? "" : "s")" } ?? "PDF"
        if let date { return "\(p)  ·  \(Self.rel.localizedString(for: date, relativeTo: Date()))" }
        return p
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(.systemGray5))
                if let thumb {
                    Image(uiImage: thumb).resizable().scaledToFill()
                        .frame(maxWidth: .infinity).frame(height: 150, alignment: .top)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                } else { ProgressView() }
                Text("PDF").font(.app(9, weight: .bold))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(acRed, in: Capsule()).foregroundStyle(.white).padding(7)
            }
            .frame(height: 150)
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color(.systemGray4).opacity(0.5), lineWidth: 0.5))

            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.app(13.5, weight: .semibold)).lineLimit(1)
                    Text(meta).font(.app(11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 2)
                Button(action: onMore) {
                    PhIcon(PH.more, size: 18).foregroundStyle(.secondary)
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .padding(.top, 10)
        }
        .padding(9)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).stroke(Color(.systemGray5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.05), radius: 7, y: 3)
        .contentShape(Rectangle())
    }
}

// MARK: - Settings

struct SettingsView: View {
    var onClose: () -> Void
    var onUpgrade: () -> Void = {}
    @EnvironmentObject var store: Store
    @AppStorage("appearance") private var appearanceRaw = AppAppearance.system.rawValue
    @Environment(\.openURL) private var openURL
    @State private var sharing = false

    // TODO: replace placeholders with your real links.
    private let privacyURL  = URL(string: "https://nicholasharry.store/legal/privacy")!
    private let termsURL    = URL(string: "https://nicholasharry.store/legal/terms")!
    private let helpURL     = URL(string: "https://nicholasharry.store/")!
    private let appStoreURL = URL(string: "https://apps.apple.com/app/pdf-editor")!
    private let contactURL  = URL(string: "https://nicholasharry.store/contact")!

    private let cBlue   = Color(red: 0.11, green: 0.52, blue: 0.95)
    private let cGreen  = Color(red: 0.14, green: 0.65, blue: 0.35)
    private let cOrange = Color(red: 0.94, green: 0.54, blue: 0.14)
    private let cIndigo = Color(red: 0.37, green: 0.36, blue: 0.90)

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color(.systemGroupedBackground).ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    if !store.isPremium { premiumCard }
                    labeled("Appearance") { appearanceCard }
                    rateCard
                    labeled("Support") {
                        group {
                            navRow("share-08", "Share with friends", cGreen) { sharing = true }
                            line
                            navRow("help-circle", "Help & FAQ", cOrange) { openURL(helpURL) }
                            line
                            navRow("mail-01", "Contact us", cBlue) { openURL(contactURL) }
                        }
                    }
                    labeled("Legal") {
                        group {
                            navRow("shield-01", "Privacy Policy", acRed) { openURL(privacyURL) }
                            line
                            navRow("license", "Terms of Service", cIndigo) { openURL(termsURL) }
                        }
                    }
                    labeled("About") {
                        group {
                            valueRow("information-circle", "Version", version)
                            line
                            valueRow("computer", "Engine", "On-device")
                        }
                    }
                    footer
                }
                .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 40)
                .frame(maxWidth: 640)                           // iPad: centered readable column
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $sharing) { ShareSheet(items: [appStoreURL]) }
        .preferredColorScheme(AppAppearance(rawValue: appearanceRaw)?.scheme)   // flip the cover live
    }

    private var premiumCard: some View {
        Button(action: onUpgrade) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Color.white.opacity(0.22))
                    Image(systemName: "crown.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                }.frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Upgrade to Pro").font(.app(17, weight: .bold)).foregroundStyle(.white)
                    Text("Unlock every tool — no limits, no watermarks")
                        .font(.app(12.5)).foregroundStyle(.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .bold)).foregroundStyle(.white.opacity(0.9))
            }
            .padding(16)
            .background(LinearGradient(colors: [Color(red: 0.96, green: 0.65, blue: 0.14), acRed],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: acRed.opacity(0.3), radius: 12, y: 6)
        }
        .buttonStyle(.plain)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onClose) {
                HStack(spacing: 3) {
                    PhIcon(PH.caretLeft, size: 15)
                    Text("Home").font(.app(16, weight: .semibold))
                }.foregroundStyle(acRed)
            }.buttonStyle(.plain)
            Text("Settings").font(.app(30, weight: .heavy)).compatTracking(-0.6)
        }
    }

    private func labeled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title.uppercased()).font(.app(11, weight: .bold)).compatTracking(1.4)
                .foregroundStyle(.secondary).padding(.leading, 8)
            content()
        }
    }

    private func group<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) { content() }
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var line: some View { Divider().padding(.leading, 60) }

    private func tile(_ name: String, _ tint: Color) -> some View {
        PhIcon(name, size: 17).foregroundStyle(tint)
            .frame(width: 32, height: 32)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func navRow(_ icon: String, _ title: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 13) {
                tile(icon, tint)
                Text(title).font(.app(15, weight: .medium)).foregroundStyle(.primary)
                Spacer()
                PhIcon(PH.caretRight, size: 14).foregroundStyle(.tertiary)
            }.padding(.horizontal, 15).padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func valueRow(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 13) {
            tile(icon, .secondary)
            Text(title).font(.app(15, weight: .medium))
            Spacer()
            Text(value).font(.app(14)).foregroundStyle(.secondary)
        }.padding(.horizontal, 15).padding(.vertical, 12)
    }

    private var appearanceCard: some View {
        HStack(spacing: 11) {
            ForEach(AppAppearance.allCases) { a in
                AppearanceOption(appearance: a, selected: appearanceRaw == a.rawValue)
                    .onTapGesture { withAnimation(.easeInOut(duration: 0.18)) { appearanceRaw = a.rawValue } }
            }
        }
        .padding(13)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var rateCard: some View {
        Button { requestAppReview() } label: {
            HStack(spacing: 13) {
                PhIcon("star", size: 22).foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Enjoying PDF Editor?").font(.app(15, weight: .bold)).foregroundStyle(.white)
                    Text("Tap to rate us on the App Store").font(.app(12.5)).foregroundStyle(.white.opacity(0.9))
                }
                Spacer(minLength: 6)
                HStack(spacing: 2) {
                    ForEach(0..<5, id: \.self) { _ in PhIcon("star", size: 12).foregroundStyle(Color(red: 1, green: 0.83, blue: 0.23)) }
                }
            }
            .padding(16)
            .background(LinearGradient(colors: [Color(red: 0.94, green: 0.27, blue: 0.25), acRed],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }.buttonStyle(.plain)
    }

    private var footer: some View {
        VStack(spacing: 7) {
            PhIcon(PH.pdf, size: 25).foregroundStyle(acRed)
            Text("PDF Editor").font(.app(12, weight: .bold)).foregroundStyle(.secondary)
            Text("Version \(version)").font(.app(11)).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity).padding(.top, 6)
    }
}

private struct AppearanceOption: View {
    let appearance: AppAppearance
    let selected: Bool
    private var dark: Bool { appearance == .dark }
    private var ln: Color { dark ? Color(red: 0.30, green: 0.32, blue: 0.36) : Color(red: 0.84, green: 0.85, blue: 0.88) }
    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                preview
                if selected {
                    PhIcon(PH.check, size: 10).foregroundStyle(.white)
                        .frame(width: 18, height: 18).background(acRed, in: Circle()).padding(6)
                }
            }
            .frame(height: 76)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(selected ? acRed : Color(.systemGray4), lineWidth: selected ? 2 : 1))
            Text(appearance.label).font(.app(12, weight: .semibold))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
        }
        .frame(maxWidth: .infinity).contentShape(Rectangle())
    }
    private var preview: some View {
        ZStack(alignment: .leading) {
            Group {
                if appearance == .system {
                    HStack(spacing: 0) { Color.white; Color(red: 0.08, green: 0.09, blue: 0.11) }
                } else {
                    dark ? Color(red: 0.08, green: 0.09, blue: 0.11) : Color.white
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(acRed).frame(width: 28, height: 5)
                Capsule().fill(ln).frame(width: 40, height: 5)
                Capsule().fill(ln.opacity(0.65)).frame(width: 32, height: 5)
            }.padding(.leading, 12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
