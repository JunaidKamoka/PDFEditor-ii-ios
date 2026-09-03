//
//  OnboardingView.swift
//  First-launch onboarding — a clean white/red, Onest-typed flow. The Markup and
//  Edit stages embed the REAL editor inline (no NavigationStack → no back/save
//  chrome), so the user actually highlights and edits the welcome PDF right here.
//  Shown once (gated by @AppStorage).
//

import SwiftUI
import StoreKit
import UIKit

private let obRed   = Color(red: 0.85, green: 0.13, blue: 0.13)
// File-format tint conventions (match the app's tools: Word=blue, Excel=green,
// PowerPoint=orange). Generic format chips — not brand logos.
private let fmtWord  = Color(red: 0.16, green: 0.34, blue: 0.62)
private let fmtExcel = Color(red: 0.11, green: 0.46, blue: 0.28)
private let fmtPPT   = Color(red: 0.82, green: 0.33, blue: 0.16)
private let fmtImage = Color(red: 0.45, green: 0.28, blue: 0.66)
private let fmtPng   = Color(red: 0.10, green: 0.52, blue: 0.55)
private let fmtTxt   = Color(red: 0.38, green: 0.42, blue: 0.50)
private let fmtCsv   = Color(red: 0.20, green: 0.52, blue: 0.34)
private let fmtHtml  = Color(red: 0.85, green: 0.28, blue: 0.24)

// MARK: - Haptics

/// Small, consistent haptic vocabulary for onboarding moments.
enum Hap {
    static func soft(_ i: CGFloat = 0.7) { let g = UIImpactFeedbackGenerator(style: .soft); g.prepare(); g.impactOccurred(intensity: i) }
    static func light()  { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func medium() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func rigid()  { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
    static func success(){ UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func selection(){ UISelectionFeedbackGenerator().selectionChanged() }
}

// MARK: - App Store version gate

/// Decides whether the onboarding rating step may appear.
///
/// App Review rejects apps that ask for a rating on first launch / during
/// onboarding. To comply, the rating step is shown ONLY when the build the user
/// is running is the version that is currently LIVE on the App Store. A build
/// that is in review, on TestFlight, or a brand-new version that has never
/// shipped does not match the live version, so its onboarding hides the rating
/// step. The default (unknown / offline / not yet live) is also hidden — so the
/// reviewer testing the not-yet-live build never sees the prompt, while every
/// build that is actually live shows it to real users.
final class AppVersionGate: ObservableObject {
    static let shared = AppVersionGate()

    /// true only when the running build is the live App Store build. Drives
    /// whether onboarding includes the rating step. Default: false (hidden).
    @Published private(set) var showsOnboardingRating: Bool

    private let appStoreID = "6778302367"
    private static let liveVersionKey = "appStoreLiveVersion"

    /// CFBundleShortVersionString of the running build (e.g. "1.0").
    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private init() {
        // Seed from the last known live version so a confirmed-live build shows
        // the rating instantly on launch, before the network check returns.
        let cached = UserDefaults.standard.string(forKey: Self.liveVersionKey)
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        showsOnboardingRating = (cached != nil && cached == current)
    }

    /// Looks up the live App Store version and updates the gate. Safe to call
    /// repeatedly; cheap and silent on failure (keeps the cached decision).
    func refresh() {
        let current = currentVersion
        // Apple's public lookup endpoint serves the same catalog as the
        // Performance Partners Search API but needs no partner JWT, so it is
        // what the shipping app queries, keyed by the app's numeric ID.
        guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(appStoreID)") else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 10
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]]
            else { return }   // network / parse failure → keep the cached decision
            // Empty results → app is not live → live == nil → rating stays hidden.
            let live = results.first?["version"] as? String
            if let live {
                UserDefaults.standard.set(live, forKey: Self.liveVersionKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.liveVersionKey)
            }
            let show = (live != nil && live == current)
            DispatchQueue.main.async { self.showsOnboardingRating = show }
        }.resume()
    }
}

// MARK: - Cinematic intro content

enum BackdropKind { case files, brands }   // which icons drift behind the headline

/// The copy + backdrop that drive one cinematic title card.
struct IntroContent {
    let kicker: String
    let verbs: [String]
    let sub: String
    let hint: String
    var accent: Color = obRed
    var backdrop: BackdropKind = .files
}

extension IntroContent {
    static let markup = IntroContent(
        kicker: "YOU CAN", verbs: ["Highlight.", "Underline.", "Draw.", "Sign.", "Redact."],
        sub: "Highlight, draw, sign — right on the page.", hint: "Pick Highlight below, then drag across a line")
    static let edit = IntroContent(
        kicker: "NOW YOU CAN", verbs: ["Edit text.", "Fix typos.", "Swap a word.", "Replace images."],
        sub: "Tap any word and type. It’s a real PDF, not a picture.", hint: "Tap a paragraph to start")
    static let convert = IntroContent(
        kicker: "TURN ANY PDF INTO", verbs: ["Word.", "Excel.", "PowerPoint.", "an image.", "…and back."],
        sub: "Convert to and from Office, images & text — on device.", hint: "Pick a format to export",
        backdrop: .brands)
    static let sign = IntroContent(
        kicker: "FILL & SIGN", verbs: ["Sign it.", "Date it.", "Check it.", "Done."],
        sub: "Draw or type your signature and fill any form — in seconds.", hint: "Your signature, on the line")
    static let tools = IntroContent(
        kicker: "ONE APP", verbs: ["Merge.", "Compress.", "Redact.", "OCR.", "50+ tools."],
        sub: "Organize, optimize and secure — every PDF tool in one place.", hint: "Open the toolbox")
    static let scan = IntroContent(
        kicker: "POINT YOUR CAMERA", verbs: ["Scan it.", "Translate it.", "Read it.", "Any language."],
        sub: "Scan paper to PDF, or translate live — 20 languages, on device.", hint: "Point at any text")
}

struct OnboardingView: View {
    let onFinish: () -> Void
    init(initialStage: Int = 0, onFinish: @escaping () -> Void) {   // initialStage: DEBUG screenshot jump
        self.onFinish = onFinish
        _stage = State(initialValue: initialStage)
    }

    @State private var stage: Int
    @State private var welcomeURL: URL?
    @State private var stars = 0
    @State private var introRevealedFor: EditorMode?   // which try-stage has dissolved its cinematic intro
    @ObservedObject private var versionGate = AppVersionGate.shared

    /// Index of the final onboarding stage. The rating step (stage 4) is only
    /// included when the running build is the live App Store build; otherwise
    /// the flow ends at stage 3 (the last walkthrough) and routes to Home.
    private var last: Int { versionGate.showsOnboardingRating ? 4 : 3 }

    var body: some View {
        ZStack {
            Color.white.ignoresSafeArea()
            content
                .transition(.opacity)
                .id(stage)
        }
        .preferredColorScheme(.light)
        .onAppear(perform: prepare)
    }

    @ViewBuilder private var content: some View {
        switch stage {
        case 0: tryStage(.markup)        // real, interactive — onboarding opens straight here
        case 1: tryStage(.edit)          // real, interactive
        case 2: showcaseStage(.convert)  // animation-only
        case 3: showcaseStage(.sign)
        default:                         // 4 = rating
            VStack(spacing: 0) {
                header
                stageBody.frame(maxWidth: .infinity, maxHeight: .infinity)
                footer
            }
        }
    }

    @ViewBuilder private var stageBody: some View {
        rate    // the generic intro slides were removed — onboarding opens on Markup
    }

    // MARK: - Header (progress + skip) — non-editor stages

    private var header: some View {
        HStack {
            HStack(spacing: 6) {
                ForEach(0...last, id: \.self) { i in
                    Capsule().fill(i == stage ? obRed : Color(.systemGray4))
                        .frame(width: i == stage ? 22 : 7, height: 7)
                }
            }
            Spacer()
            Button { Hap.light(); advance() } label: { Text("Skip").font(.app(15, weight: .semibold)).foregroundStyle(.secondary) }
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 4)
        .animation(.spring(response: 0.35), value: stage)
    }

    private var footer: some View {
        Button { Hap.light(); advance() } label: {
            Text(stage == 0 ? "Get Started" : stage == last ? "Start Using the App" : "Continue")
                .font(.app(17, weight: .bold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 16)
                .background(obRed, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 22).padding(.bottom, 14).padding(.top, 6)
    }

    // MARK: - Stage 0: hero

    private var hero: some View {
        VStack(spacing: 24) {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 34, style: .continuous).fill(obRed.opacity(0.1)).frame(width: 134, height: 134)
                PhIcon(PH.pdf, size: 72).foregroundStyle(obRed)
            }
            VStack(spacing: 12) {
                Text("Your complete\nPDF studio").font(.app(34, weight: .black)).multilineTextAlignment(.center)
                Text("Edit, convert, sign, scan & translate —\n50+ tools, all on your device.")
                    .font(.app(16)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Spacer(); Spacer()
        }
        .padding(.horizontal, 28)
    }

    // MARK: - Stage 1: 3 big tools

    private var bigTools: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text("Powerful, not complicated").font(.app(26, weight: .black)).multilineTextAlignment(.center)
                Text("The heavy lifting, made simple.").font(.app(15)).foregroundStyle(.secondary)
            }
            .padding(.top, 10).padding(.bottom, 4)
            VStack(spacing: 12) {
                convertCard
                toolCard(PH.editText, "Edit real text & images", "Change the content, swap fonts, replace pictures.", .indigo)
                toolCard(PH.sign, "Fill & Sign", "Sign, date, and fill forms in seconds.", Color(red: 0.12, green: 0.6, blue: 0.4))
            }
            HStack(spacing: 7) {
                PhIcon(PH.grid, size: 14).foregroundStyle(obRed)
                Text("+ 47 more — merge, compress, OCR, redact, translate…")
                    .font(.app(13, weight: .medium)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(obRed.opacity(0.07), in: Capsule())
            Spacer()
        }
        .padding(.horizontal, 22)
    }

    private func toolCard(_ glyph: String, _ title: String, _ desc: String, _ tint: Color) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(0.14)).frame(width: 54, height: 54)
                PhIcon(glyph, size: 26).foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.app(17, weight: .bold))
                Text(desc).font(.app(13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color(.systemGray5), lineWidth: 1))
    }

    // MARK: - File-type icons (realistic generic file icons — not brand logos)

    /// Convert card leading visual — two overlapping file icons.
    private var formatFan: some View {
        HStack(spacing: -16) {
            FileGlyph(kind: "DOC", color: fmtWord, size: 42)
            FileGlyph(kind: "CSV", color: fmtExcel, size: 42)
        }
    }

    private var convertCard: some View {
        HStack(spacing: 14) {
            formatFan
            VStack(alignment: .leading, spacing: 3) {
                Text("Convert to & from anything").font(.app(17, weight: .bold))
                Text("Word, Excel, PowerPoint, images — both ways.")
                    .font(.app(13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color(.systemGray5), lineWidth: 1))
    }

    // MARK: - Stage 2: open anything (floating file icons)

    private var viewerDemo: some View {
        VStack(spacing: 12) {
            VStack(spacing: 8) {
                Text("Open anything").font(.app(28, weight: .black))
                Text("PDF, Word, Excel, PowerPoint, images —\nthe format is detected automatically.")
                    .font(.app(15)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(.top, 14)
            FloatingFormats().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 18)
    }

    // MARK: - Stages 3 & 4: the REAL editor embedded inline (try it live)

    private func tryStage(_ mode: EditorMode) -> some View {
        ZStack {
            VStack(spacing: 0) {
                coachBanner(mode)
                if let welcomeURL {
                    // No NavigationStack → no nav bar; showsModeBar:false hides the
                    // Read·Markup·Edit switch → a clean, single-purpose surface. autoTour
                    // off → the spotlight walkthrough fires on the first REAL document.
                    EditorView(documentURL: welcomeURL, initialMode: mode, autoTour: false, showsModeBar: false)
                } else {
                    VStack { Spacer(); ProgressView(); Spacer() }
                }
            }
            // Cinematic opener — huge typed headline over a blurred field of file
            // icons, then a rack-focus dissolve to the live editor mounted beneath.
            if introRevealedFor != mode {
                FeatureIntro(content: mode == .markup ? .markup : .edit,
                             onSkipAll: { skipToRating() },   // Skip = jump to the rating stage (or Home, if rating is gated off)
                             onReveal: { withAnimation(.easeInOut(duration: 0.5)) { introRevealedFor = mode } })
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
    }

    private func showcaseStage(_ kind: ShowcaseKind) -> some View {
        // Skip = skip THIS screen → next onboarding (not finish the whole flow).
        ShowcaseStage(kind: kind, onSkip: { advance() }, onContinue: { advance() })
    }

    private func coachBanner(_ mode: EditorMode) -> some View {
        let isMarkup = mode == .markup
        return HStack(spacing: 11) {
            ZStack {
                Circle().fill(obRed.opacity(0.12)).frame(width: 38, height: 38)
                PhIcon(isMarkup ? PH.highlighter : PH.editText, size: 19).foregroundStyle(obRed)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(isMarkup ? "Now try Markup" : "Now try Edit").font(.app(15, weight: .bold))
                Text(isMarkup ? "Pick a tool below and draw on the page"
                              : "Tap any text to change the words")
                    .font(.app(11.5)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 6)
            // Skip leaves the walkthrough but still routes through the rating stage
            // (shown before Home) — never straight to Home.
            Button { Hap.light(); skipToRating() } label: { Text("Skip").font(.app(13, weight: .semibold)).foregroundStyle(.secondary) }
                .buttonStyle(.plain)
            Button { Hap.light(); advance() } label: {
                HStack(spacing: 4) {
                    Text("Continue").font(.app(13.5, weight: .bold))
                    PhIcon(PH.arrowRight, size: 13)
                }
                .foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 8)
                .background(obRed, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.regularMaterial)
        .overlay(Rectangle().fill(Color(.systemGray5)).frame(height: 0.5), alignment: .bottom)
    }

    // MARK: - Stage 5: rating

    private var rate: some View {
        VStack(spacing: 18) {
            Spacer()
            ZStack {
                Circle().fill(obRed.opacity(0.1)).frame(width: 112, height: 112)
                PhIcon(PH.seal, size: 52).foregroundStyle(obRed)
            }
            VStack(spacing: 10) {
                Text("Enjoying it so far?").font(.app(28, weight: .black))
                Text("A quick rating helps a lot — then you're all\nset to start working on your PDFs.")
                    .font(.app(15)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            HStack(spacing: 12) {
                ForEach(1...5, id: \.self) { i in
                    Image(systemName: i <= stars ? "star.fill" : "star")
                        .font(.system(size: 34)).foregroundStyle(obRed)
                        .onTapGesture {
                            Hap.selection()
                            withAnimation(.spring(response: 0.3)) { stars = i }
                            // Every tap gets the system prompt — filtering by pre-rating
                            // ("review gating") risks App Review rejection, and a 1–3
                            // star tap that does nothing reads as a broken control.
                            requestAppReview()
                        }
                }
            }
            .padding(.top, 6)
            Spacer(); Spacer()
        }
        .padding(.horizontal, 28)
    }

    // MARK: - Logic

    private func prepare() {
        versionGate.refresh()   // resolve whether this build may show the rating step
        guard welcomeURL == nil,
              let src = Bundle.main.url(forResource: "sample", withExtension: "pdf") else { return }
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("Welcome to PDF Editor.pdf")
        try? FileManager.default.removeItem(at: dst)
        try? FileManager.default.copyItem(at: src, to: dst)
        welcomeURL = dst
    }

    private func advance() {
        if stage >= last { finish() }
        else { withAnimation(.easeInOut(duration: 0.3)) { stage += 1 } }
    }

    /// Skipping the walkthrough routes through the rating stage (the final
    /// pre-Home screen) when it is enabled; on a non-live build there is no
    /// rating stage, so Skip goes straight to Home.
    private func skipToRating() {
        guard versionGate.showsOnboardingRating else { finish(); return }
        if stage >= last { finish() }   // already on the rating stage → go to Home
        else { withAnimation(.easeInOut(duration: 0.3)) { stage = last } }
    }

    private func finish() { onFinish() }
}

// MARK: - File-type icon (real bundled vector)

/// A real file-type icon — a vector PDF under the `FileTypes` asset namespace —
/// with a soft, format-tinted glow. Used across onboarding for the "anything" motif.
struct FileGlyph: View {
    let kind: String                 // asset name, e.g. "PDF", "DOCX"
    var color: Color = .black        // glow tint (match the format)
    var size: CGFloat = 60
    var body: some View {
        Image("FileTypes/\(kind)")
            .resizable().scaledToFit()
            .frame(width: size, height: size * 1.18)
            .shadow(color: color.opacity(0.3), radius: size * 0.16, y: size * 0.09)
    }
}

// MARK: - Realistic file-type icon (legacy drawn fallback)

/// A generic document icon: a page silhouette with a folded top-right corner,
/// a soft vertical gradient, and the format extension. NOT a brand logo —
/// a recognizable file-type representation only.
struct FileTypeIcon: View {
    let label: String
    let color: Color
    var size: CGFloat = 60

    var body: some View {
        let fold = size * 0.3
        return ZStack(alignment: .topTrailing) {
            DocShape(fold: fold, radius: size * 0.17)
                .fill(LinearGradient(colors: [color.opacity(0.86), color],
                                     startPoint: .top, endPoint: .bottom))
            DocFold(fold: fold).fill(.white.opacity(0.4))
            Text(label)
                .font(.app(size * 0.23, weight: .black)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(y: size * 0.09)
        }
        .frame(width: size, height: size * 1.16)
        .shadow(color: color.opacity(0.38), radius: size * 0.16, y: size * 0.09)
    }
}

/// Page outline with the top-right corner cut for the fold.
private struct DocShape: Shape {
    let fold: CGFloat
    let radius: CGFloat
    func path(in r: CGRect) -> Path {
        let rad = min(radius, r.width * 0.22)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + rad, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - rad))
        p.addQuadCurve(to: CGPoint(x: r.maxX - rad, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + rad, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - rad), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + rad))
        p.addQuadCurve(to: CGPoint(x: r.minX + rad, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// The little folded triangle in the top-right corner.
private struct DocFold: Shape {
    let fold: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.maxX - fold, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY + fold))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        p.closeSubpath()
        return p
    }
}

// MARK: - Floating file-icon cluster (stage 2 hero)

private struct FmtCard: Identifiable {
    var id: String { label }
    let label: String, name: String
    let color: Color
    let x: CGFloat, y: CGFloat      // position as a fraction of the container
    let size: CGFloat, rot: Double
    let amp: CGFloat, dur: Double, delay: Double
}

/// A scattered cluster of file icons that gently bob — the "we open anything"
/// hero. Positions/phases are fixed (deterministic) so nothing jumps on redraw.
private struct FloatingFormats: View {
    @State private var floatUp = false

    private let cards: [FmtCard] = [
        .init(label: "PDF",  name: "PDF",   color: obRed,    x: 0.50, y: 0.50, size: 86, rot:  -3, amp: 7,  dur: 2.8, delay: 0.0),
        .init(label: "DOC",  name: "Word",  color: fmtWord,  x: 0.22, y: 0.27, size: 60, rot: -11, amp: 10, dur: 3.1, delay: 0.2),
        .init(label: "CSV",  name: "Excel", color: fmtExcel, x: 0.78, y: 0.30, size: 62, rot:  10, amp: 9,  dur: 2.6, delay: 0.5),
        .init(label: "PPT",  name: "Slides",color: fmtPPT,   x: 0.27, y: 0.74, size: 58, rot:   8, amp: 11, dur: 3.4, delay: 0.1),
        .init(label: "JPG",  name: "Images",color: fmtImage, x: 0.76, y: 0.72, size: 60, rot:  -9, amp: 8,  dur: 2.9, delay: 0.7),
        .init(label: "PNG",  name: "Image", color: fmtPng,   x: 0.50, y: 0.15, size: 48, rot:   5, amp: 9,  dur: 3.2, delay: 0.9),
        .init(label: "TXT",  name: "Text",  color: fmtTxt,   x: 0.13, y: 0.54, size: 46, rot:  -7, amp: 8,  dur: 2.7, delay: 0.4),
        .init(label: "ZIP",  name: "Archive",color: fmtPPT,  x: 0.87, y: 0.53, size: 46, rot:   7, amp: 10, dur: 3.0, delay: 1.0),
        .init(label: "HTML", name: "Web",   color: fmtHtml,  x: 0.50, y: 0.86, size: 50, rot:  -4, amp: 9,  dur: 3.3, delay: 0.3),
    ]

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(cards) { c in
                    FileGlyph(kind: c.label, color: c.color, size: c.size)
                        .rotationEffect(.degrees(c.rot))
                        .position(x: c.x * geo.size.width, y: c.y * geo.size.height)
                        .offset(y: floatUp ? -c.amp : c.amp)
                        .animation(.easeInOut(duration: c.dur).repeatForever(autoreverses: true).delay(c.delay),
                                   value: floatUp)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear { floatUp = true }
    }
}

// MARK: - Cinematic feature intro (Stages 3 & 4 opener)

/// The opener for a try-stage: a big, light kicker over a HEAVY typed headline
/// that cycles the things you can do, a "Just try it." beat, then a rack-focus
/// dissolve that hands off to the live editor mounted underneath. Heavy display
/// type + small light supporting type; honors Reduce Motion.
struct FeatureIntro: View {
    let content: IntroContent
    let onSkipAll: () -> Void
    let onReveal: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var typed = ""
    @State private var showKicker = false
    @State private var showSub = false
    @State private var showCTA = false
    @State private var revealing = false
    @State private var done = false

    private var kicker: String { content.kicker }
    private var verbs: [String] { content.verbs }
    private var sub: String { content.sub }
    private var hint: String { content.hint }

    var body: some View {
        ZStack {
            IntroBackdrop(kind: content.backdrop)

            VStack(alignment: .leading, spacing: 0) {
                Text(kicker)
                    .font(.app(14, weight: .light)).compatTracking(3)
                    .foregroundStyle(.secondary)
                    .opacity(showKicker ? 1 : 0).offset(y: showKicker ? 0 : 6)
                    .padding(.bottom, 18)

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(typed)
                        .font(.app(56, weight: .black)).compatTracking(-1.5)
                        .foregroundStyle(content.accent)
                        .lineLimit(2).minimumScaleFactor(0.7)
                        .fixedSize(horizontal: false, vertical: true)
                    BlinkingCaret()
                }
                .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)

                Text(sub)
                    .font(.app(16, weight: .light)).foregroundStyle(Color(white: 0.36))
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 300, alignment: .leading)
                    .opacity(showSub ? 1 : 0).offset(y: showSub ? 0 : 8)
                    .padding(.top, 24)
            }
            .padding(.horizontal, 36)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            // Skip (whole onboarding) + the "just try it" tap hint
            VStack {
                HStack {
                    Spacer()
                    Button(action: onSkipAll) {
                        Text("Skip").font(.app(14, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 22).padding(.top, 14)
                }
                Spacer()
                if showCTA {
                    VStack(spacing: 13) {
                        TapPulse(action: { reveal() })
                        Text(hint).font(.app(13, weight: .medium)).foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(Color.black.opacity(0.8), in: Capsule())
                    }
                    .padding(.bottom, 60)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .opacity(revealing ? 0 : 1)
        .blur(radius: revealing ? 9 : 0)
        .scaleEffect(revealing ? 1.06 : 1)
        .contentShape(Rectangle())
        .onTapGesture { reveal() }
        .task { await run() }
    }

    private func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    @MainActor private func type(_ word: String) async {
        for i in 1...max(word.count, 1) {
            if done { return }
            typed = String(word.prefix(i))
            await sleep(0.046)
        }
    }
    @MainActor private func erase() async {
        while !typed.isEmpty {
            if done { return }
            typed.removeLast()
            await sleep(0.026)
        }
    }

    private func run() async {
        guard !reduceMotion else {
            typed = verbs.first ?? ""
            withAnimation(.easeOut(duration: 0.3)) { showKicker = true; showSub = true }
            await sleep(1.3); if done { return }
            typed = "Just try it."
            withAnimation(.easeInOut(duration: 0.3)) { showSub = false; showCTA = true }
            Hap.medium()
            return   // wait for the user to tap the ring to move forward
        }
        await sleep(0.28); if done { return }
        withAnimation(.easeOut(duration: 0.4)) { showKicker = true }
        await sleep(0.4)
        for (k, verb) in verbs.enumerated() {
            if done { return }
            await type(verb)
            Hap.soft()
            if k == 0 { withAnimation(.easeOut(duration: 0.45)) { showSub = true } }
            await sleep(0.72); if done { return }
            if k < verbs.count - 1 { await erase(); await sleep(0.09) }
        }
        await sleep(0.5); if done { return }
        await erase()
        withAnimation(.easeInOut(duration: 0.3)) { showSub = false }
        await type("Just try it.")
        withAnimation(.easeInOut(duration: 0.3)) { showCTA = true }
        Hap.medium()
        // wait for the user to tap the ring to move forward (no auto-advance)
    }

    private func reveal() {
        if done { return }
        done = true
        Hap.success()
        withAnimation(.easeIn(duration: 0.45)) { revealing = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: onReveal)
    }
}

/// A thin blinking text caret in the brand red, baseline-aligned to the headline.
private struct BlinkingCaret: View {
    @State private var on = false
    var body: some View {
        Rectangle().fill(obRed)
            .frame(width: 5, height: 46)
            .opacity(on ? 0 : 1)
            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] }
            .onAppear { withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { on = true } }
    }
}

/// A soft expanding tap ring for the "Just try it." beat.
private struct TapPulse: View {
    var action: (() -> Void)? = nil
    @State private var go = false
    var body: some View {
        let ring = ZStack {
            // expanding pulse halo
            Circle().fill(obRed.opacity(0.18)).frame(width: 56, height: 56)
                .scaleEffect(go ? 1.6 : 0.7).opacity(go ? 0 : 0.5)
                .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: go)
            // the tappable face
            Circle().fill(.white).frame(width: 58, height: 58)
                .shadow(color: obRed.opacity(0.28), radius: 9, y: 2)
            Circle().strokeBorder(obRed, lineWidth: 2.5).frame(width: 58, height: 58)
            PhIcon(PH.hand, size: 22).foregroundStyle(obRed)
        }
        .frame(width: 72, height: 72)        // generous tap target
        .contentShape(Circle())
        .onAppear { go = true }

        if let action {
            Button(action: action) { ring }.buttonStyle(PressableStyle())
        } else {
            ring
        }
    }
}

// MARK: - Intro backdrop (blurred drifting file icons + light veil)

private struct IntroBadge: Identifiable {
    let id = UUID()
    let label: String
    let color: Color
    let x: CGFloat, y: CGFloat       // fraction of the container
    let size: CGFloat, rot: Double
    let amp: CGFloat, dur: Double, delay: Double
}

/// The "mark up / edit ANYTHING" motif: the app's own file-type icons, scattered,
/// gently drifting, heavily blurred, behind a light radial veil that keeps the
/// centre clear for the headline. Uses FileGlyph — real file-type icons, not brand logos.
private struct IntroBackdrop: View {
    var kind: BackdropKind = .files
    @State private var floatUp = false

    private var badges: [IntroBadge] { kind == .brands ? Self.brandBadges : Self.fileBadges }

    private static let fileBadges: [IntroBadge] = [
        .init(label: "PDF",  color: obRed,    x: 0.12, y: 0.08, size: 64, rot: -6, amp: 7,  dur: 7.6, delay: 0.0),
        .init(label: "DOCX", color: fmtWord,  x: 0.80, y: 0.06, size: 56, rot:  5, amp: 9,  dur: 8.4, delay: 0.5),
        .init(label: "PPT",  color: fmtPPT,   x: 0.45, y: 0.04, size: 50, rot: -4, amp: 8,  dur: 8.0, delay: 0.2),
        .init(label: "JPG",  color: fmtImage, x: 0.92, y: 0.21, size: 48, rot:  7, amp: 10, dur: 9.0, delay: 1.1),
        .init(label: "PNG",  color: fmtPng,   x: 0.26, y: 0.20, size: 44, rot: -8, amp: 9,  dur: 8.6, delay: 0.7),
        .init(label: "MP4",  color: fmtPPT,   x: 0.70, y: 0.22, size: 50, rot:  6, amp: 8,  dur: 8.2, delay: 0.3),
        .init(label: "CSV",  color: fmtCsv,   x: 0.05, y: 0.40, size: 46, rot:  8, amp: 10, dur: 7.8, delay: 0.9),
        .init(label: "HTML", color: fmtHtml,  x: 0.94, y: 0.45, size: 50, rot: -7, amp: 9,  dur: 8.8, delay: 0.4),
        .init(label: "TXT",  color: fmtTxt,   x: 0.07, y: 0.66, size: 46, rot: -6, amp: 8,  dur: 8.3, delay: 0.6),
        .init(label: "ZIP",  color: fmtExcel, x: 0.16, y: 0.86, size: 52, rot: -7, amp: 9,  dur: 7.9, delay: 0.8),
        .init(label: "SVG",  color: fmtImage, x: 0.60, y: 0.84, size: 48, rot:  6, amp: 8,  dur: 8.1, delay: 0.4),
        .init(label: "DOC",  color: fmtWord,  x: 0.88, y: 0.82, size: 50, rot: -5, amp: 10, dur: 8.4, delay: 0.7),
        .init(label: "GIF",  color: fmtImage, x: 0.40, y: 0.92, size: 46, rot:  7, amp: 9,  dur: 8.9, delay: 1.1),
    ]

    private static let brandBadges: [IntroBadge] = [
        .init(label: "Word",       color: fmtWord,  x: 0.12, y: 0.08, size: 58, rot: -6, amp: 7,  dur: 7.6, delay: 0.0),
        .init(label: "Excel",      color: fmtExcel, x: 0.82, y: 0.07, size: 54, rot:  5, amp: 9,  dur: 8.4, delay: 0.5),
        .init(label: "PowerPoint", color: fmtPPT,   x: 0.46, y: 0.04, size: 50, rot: -4, amp: 8,  dur: 8.0, delay: 0.2),
        .init(label: "GDocs",      color: fmtWord,  x: 0.90, y: 0.24, size: 46, rot:  7, amp: 10, dur: 9.0, delay: 1.1),
        .init(label: "GSheets",    color: fmtCsv,   x: 0.08, y: 0.30, size: 46, rot: -8, amp: 9,  dur: 8.6, delay: 0.7),
        .init(label: "GDrive",     color: fmtImage, x: 0.50, y: 0.86, size: 54, rot:  5, amp: 8,  dur: 8.2, delay: 0.3),
        .init(label: "Word",       color: fmtWord,  x: 0.18, y: 0.82, size: 46, rot:  8, amp: 10, dur: 7.8, delay: 0.9),
        .init(label: "PowerPoint", color: fmtPPT,   x: 0.85, y: 0.80, size: 46, rot: -7, amp: 9,  dur: 8.8, delay: 0.4),
        .init(label: "Excel",      color: fmtExcel, x: 0.93, y: 0.55, size: 42, rot: -5, amp: 8,  dur: 8.3, delay: 0.6),
        .init(label: "GSheets",    color: fmtCsv,   x: 0.07, y: 0.56, size: 42, rot:  6, amp: 10, dur: 7.9, delay: 0.8),
    ]

    var body: some View {
        ZStack {
            Color.white
            GeometryReader { geo in
                ZStack {
                    ForEach(badges) { b in
                        Group {
                            if kind == .brands { BrandLogo(name: b.label, size: b.size) }
                            else { FileGlyph(kind: b.label, color: b.color, size: b.size) }
                        }
                        .rotationEffect(.degrees(b.rot))
                        .position(x: b.x * geo.size.width, y: b.y * geo.size.height)
                        .offset(y: floatUp ? -b.amp : b.amp)
                        .animation(.easeInOut(duration: b.dur).repeatForever(autoreverses: true).delay(b.delay),
                                   value: floatUp)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .blur(radius: 8)

            RadialGradient(colors: [Color.white.opacity(0.86), Color.white.opacity(0.5)],
                           center: .center, startRadius: 8, endRadius: 380)
        }
        .ignoresSafeArea()
        .onAppear { floatUp = true }
    }
}

/// A real brand logo (vector) under the `Brands` asset namespace.
struct BrandLogo: View {
    let name: String
    var size: CGFloat = 40
    var body: some View {
        Image("Brands/\(name)").resizable().scaledToFit().frame(width: size, height: size)
    }
}

// MARK: - Animation-only feature showcases (Convert · Sign · Tools · Scan)

/// The non-interactive feature onboardings: a cinematic title card that dissolves
/// into an ANIMATED MOCK (not a live tool). Markup & Edit stay real; these sell
/// the rest with motion only.
enum ShowcaseKind {
    case convert, sign, tools, scan
    var content: IntroContent {
        switch self { case .convert: .convert; case .sign: .sign; case .tools: .tools; case .scan: .scan }
    }
    var glyph: String {
        switch self {
        case .convert: "arrow.left.arrow.right"; case .sign: "pencil.line"
        case .tools: "square.grid.2x2.fill";     case .scan: "doc.viewfinder"
        }
    }
    var title: String {
        switch self { case .convert: "Convert"; case .sign: "Fill & Sign"; case .tools: "50+ tools"; case .scan: "Scan & Translate" }
    }
    var subtitle: String {
        switch self {
        case .convert: "Export to Word, Excel, PowerPoint & more"
        case .sign:    "Draw or type your signature, fill forms"
        case .tools:   "Merge, compress, OCR, redact & more"
        case .scan:    "Camera scanner + live translation"
        }
    }
}

struct ShowcaseStage: View {
    let kind: ShowcaseKind
    let onSkip: () -> Void
    let onContinue: () -> Void
    @State private var revealed = false

    // No top nav bar — just Skip + a primary CTA. Convert advances via its own
    // "Convert to Word" button; the rest get a red "Try it" that moves to the next.
    private var darkChrome: Bool { kind == .scan }

    var body: some View {
        ZStack {
            mock.frame(maxWidth: .infinity, maxHeight: .infinity)

            if revealed {
                VStack {
                    HStack {
                        Spacer()
                        Button { Hap.light(); onSkip() } label: {
                            Text("Skip").font(.app(15, weight: .semibold))
                                .foregroundStyle(darkChrome ? Color.white.opacity(0.85) : Color.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 22).padding(.top, 14)
                    Spacer()
                    if kind != .convert {
                        Button { Hap.success(); onContinue() } label: {
                            HStack(spacing: 6) {
                                Text("Try it").font(.app(17, weight: .bold))
                                PhIcon(PH.arrowRight, size: 15)
                            }
                            .foregroundStyle(.white).frame(maxWidth: .infinity).padding(.vertical, 16)
                            .background(obRed, in: RoundedRectangle(cornerRadius: 16))
                            .shadow(color: obRed.opacity(darkChrome ? 0.5 : 0.22), radius: 14, y: 6)
                        }
                        .buttonStyle(.plain).padding(.horizontal, 22).padding(.bottom, 24)
                    }
                }
                .transition(.opacity)
            }

            if !revealed {
                FeatureIntro(content: kind.content,
                             onSkipAll: onSkip,
                             onReveal: { withAnimation(.easeInOut(duration: 0.5)) { revealed = true } })
                    .transition(.opacity).zIndex(10)
            }
        }
    }

    @ViewBuilder private var mock: some View {
        switch kind {
        case .convert: ConvertMock(active: revealed, onConvert: onContinue)
        case .sign:    SignMock(active: revealed)
        case .tools:   ToolsMock(active: revealed)
        case .scan:    ScanMock(active: revealed)
        }
    }
}

// MARK: Convert mock — the real export sheet

private struct ConvertMock: View {
    let active: Bool
    var onConvert: () -> Void = {}
    @State private var flow = false
    @State private var selected = "Word"

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            // Center: real PDF icon → conversion sign → (sheet below)
            VStack(spacing: 12) {
                FileGlyph(kind: "PDF", size: 96)
                    .scaleEffect(active ? 1 : 0.8).opacity(active ? 1 : 0)
                    .animation(.spring(response: 0.5, dampingFraction: 0.72).delay(0.1), value: active)

                ZStack {
                    Circle().fill(obRed).frame(width: 44, height: 44)
                        .shadow(color: obRed.opacity(0.4), radius: 10, y: 4)
                    PhIcon(PH.swap, size: 20).rotationEffect(.degrees(90))
                        .font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                }
                .scaleEffect(active ? 1 : 0.5).opacity(active ? 1 : 0)
                .animation(.spring(response: 0.45).delay(0.32), value: active)

                VStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { i in
                        PhIcon(PH.caretDown, size: 16)
                            .font(.system(size: 15, weight: .bold)).foregroundStyle(obRed.opacity(0.55))
                            .opacity(flow ? 1 : 0.12)
                            .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true).delay(Double(i) * 0.18), value: flow)
                    }
                }
                .opacity(active ? 1 : 0).padding(.top, 2)
            }

            Spacer(minLength: 0)
            sheet
        }
        .onAppear { flow = true }
        .onChange(of: active) { v in if v { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Hap.rigid() } } }
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Export to…").font(.app(19, weight: .black)).padding(.horizontal, 6).padding(.bottom, 10)
            row("Word", "Brands/Word", ".docx")
            Divider().padding(.leading, 52)
            row("Excel", "Brands/Excel", ".xlsx")
            Divider().padding(.leading, 52)
            row("PowerPoint", "Brands/PowerPoint", ".pptx")
            Divider().padding(.leading, 52)
            row("Image", "FileTypes/JPG", ".png · .jpg")
            Divider().padding(.leading, 52)
            row("Text", "FileTypes/TXT", ".txt")
            Button { Hap.success(); onConvert() } label: {
                Text("Convert to \(selected)")
                    .font(.app(16, weight: .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 15)
                    .background(obRed, in: RoundedRectangle(cornerRadius: 15))
                    .padding(.top, 14).padding(.horizontal, 4)
            }
            .buttonStyle(.plain)
            .scaleEffect(active ? 1 : 0.96)
            .animation(.spring(response: 0.4, dampingFraction: 0.7).delay(0.25), value: active)
        }
        .padding(16)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 24))
        .shadow(color: .black.opacity(0.16), radius: 26, y: 10)
        .padding(.horizontal, 14).padding(.bottom, 16)
    }

    private func row(_ title: String, _ asset: String, _ ext: String) -> some View {
        let hot = selected == title
        return Button {
            Hap.light(); withAnimation(.easeOut(duration: 0.18)) { selected = title }
        } label: {
            HStack(spacing: 13) {
                Image(asset).resizable().scaledToFit().frame(width: 30, height: 34)
                Text(title).font(.app(15, weight: .semibold))
                Spacer()
                Text(ext).font(.app(12.5, weight: .medium)).foregroundStyle(.secondary)
                PhIcon(PH.caretRight, size: 13).foregroundStyle(Color(.systemGray3))
            }
            .padding(.vertical, 9).padding(.horizontal, 8)
            .background(hot ? obRed.opacity(0.07) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: Sign mock — signature draws on, date + check

private struct SignMock: View {
    let active: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Agreement").font(.app(19, weight: .black)).padding(.bottom, 16)
            ForEach([0.92, 0.78, 0.7], id: \.self) { w in
                RoundedRectangle(cornerRadius: 4).fill(Color(.systemGray5))
                    .frame(maxWidth: .infinity, minHeight: 10, maxHeight: 10)
                    .scaleEffect(x: w, anchor: .leading)
                    .padding(.vertical, 5)
            }
            HStack(spacing: 10) {
                Text("Date").font(.app(13, weight: .semibold)).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                Text("06 / 08 / 2026").font(.app(14, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 5).overlay(Rectangle().fill(Color(.systemGray4)).frame(height: 1.5), alignment: .bottom)
            }
            .padding(.top, 16)
            HStack(spacing: 10) {
                Text("Agree").font(.app(13, weight: .semibold)).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(obRed).frame(width: 22, height: 22)
                    PhIcon(PH.check, size: 14).foregroundStyle(.white)
                }
                .scaleEffect(active ? 1 : 0).animation(.spring(response: 0.3).delay(1.7), value: active)
                Text("I accept the terms").font(.app(14, weight: .medium))
            }
            .padding(.top, 14)
            Text("Signature").font(.app(11, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 18).padding(.bottom, 2)
            SignaturePath()
                .trim(from: 0, to: active ? 1 : 0)
                .stroke(Color(red: 0.07, green: 0.14, blue: 0.37), style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
                .frame(height: 64)
                .animation(.easeInOut(duration: 1.4).delay(0.3), value: active)
                .overlay(Rectangle().fill(Color(.systemGray4)).frame(height: 1.5), alignment: .bottom)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 26).padding(.top, 60).padding(.bottom, 26)
        .background(Color(.systemBackground))
        .onChange(of: active) { v in if v {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) { Hap.success() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.75) { Hap.rigid() }
        } }
    }
}

private struct SignaturePath: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x / 300 * r.width, y: y / 70 * r.height) }
        var path = Path()
        path.move(to: p(6, 50))
        path.addCurve(to: p(50, 40), control1: p(30, 8), control2: p(44, 8))
        path.addCurve(to: p(84, 36), control1: p(60, 66), control2: p(70, 66))
        path.addCurve(to: p(128, 40), control1: p(96, 12), control2: p(110, 62))
        path.addCurve(to: p(184, 38), control1: p(150, 14), control2: p(160, 56))
        path.addCurve(to: p(294, 24), control1: p(232, 18), control2: p(252, 54))
        return path
    }
}

// MARK: Tools mock — grid staggers in

private struct ToolsMock: View {
    let active: Bool
    private let tools: [(String, String, Color)] = [
        ("Merge", "square.on.square", Color(red: 0.04, green: 0.52, blue: 1)),
        ("Compress", "arrow.down.right.and.arrow.up.left", Color(red: 0.20, green: 0.78, blue: 0.35)),
        ("Split", "scissors", Color(red: 1.0, green: 0.58, blue: 0)),
        ("OCR", "doc.text.viewfinder", Color(red: 0.69, green: 0.32, blue: 0.87)),
        ("Redact", "rectangle.fill", Color(red: 0.12, green: 0.12, blue: 0.14)),
        ("Sign", "pencil.line", obRed),
        ("Convert", "arrow.left.arrow.right", Color(red: 0.04, green: 0.52, blue: 1)),
        ("Rotate", "arrow.clockwise", Color(red: 0.35, green: 0.34, blue: 0.84)),
        ("Protect", "lock.fill", Color(red: 0.20, green: 0.78, blue: 0.35)),
    ]
    var body: some View {
        VStack(spacing: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(Array(tools.enumerated()), id: \.offset) { i, t in
                    VStack(spacing: 9) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 13).fill(t.2.opacity(0.14)).frame(width: 44, height: 44)
                            Image(systemName: t.1).font(.system(size: 19, weight: .semibold)).foregroundStyle(t.2)
                        }
                        Text(t.0).font(.app(11, weight: .semibold)).foregroundStyle(Color(white: 0.27))
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 18))
                    .shadow(color: .black.opacity(0.08), radius: 10, y: 5)
                    .opacity(active ? 1 : 0).scaleEffect(active ? 1 : 0.85)
                    .animation(.spring(response: 0.42, dampingFraction: 0.78).delay(Double(i) * 0.045), value: active)
                }
            }
            .padding(.horizontal, 16).padding(.top, 58)
            Text("+ 30 more — organize, optimize, secure")
                .font(.app(13, weight: .medium)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .onChange(of: active) { v in if v { Hap.light() } }
    }
}

// MARK: Scan & Translate mock — camera viewfinder

private struct ScanMock: View {
    let active: Bool
    @State private var scanY: CGFloat = -130
    private let pills: [(String, CGFloat, CGFloat)] = [("Hello", -66, -76), ("your invoice", 34, 4), ("is ready", -44, 78)]

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.08, blue: 0.10)

            VStack(alignment: .leading, spacing: 11) {
                ForEach(0..<6, id: \.self) { i in
                    Capsule().fill(Color(red: 0.84, green: 0.82, blue: 0.76))
                        .frame(height: 9).frame(maxWidth: i == 0 ? 110 : .infinity, alignment: .leading)
                }
            }
            .padding(24).frame(width: 236, height: 312, alignment: .top)
            .background(Color(red: 0.96, green: 0.95, blue: 0.92))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .rotationEffect(.degrees(-2.5))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 16)

            Rectangle().fill(LinearGradient(colors: [.clear, obRed, .clear], startPoint: .leading, endPoint: .trailing))
                .frame(width: 264, height: 3).shadow(color: obRed, radius: 10).offset(y: scanY)

            ScanCorners().stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round)).frame(width: 300, height: 380)

            ForEach(Array(pills.enumerated()), id: \.offset) { i, p in
                Text(p.0).font(.app(13, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 11).padding(.vertical, 5)
                    .background(obRed, in: RoundedRectangle(cornerRadius: 9))
                    .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                    .offset(x: p.1, y: p.2)
                    .opacity(active ? 1 : 0).scaleEffect(active ? 1 : 0.8)
                    .animation(.spring(response: 0.35).delay(Double(i) * 0.28 + 0.25), value: active)
            }

            VStack {
                Text("Point at text · tap to translate")
                    .font(.app(12.5, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Color.black.opacity(0.4), in: Capsule()).padding(.top, 54)
                Spacer()
                HStack(spacing: 8) {
                    Text("Spanish").font(.app(14, weight: .semibold))
                    PhIcon(PH.arrowRight, size: 13).foregroundStyle(obRed)
                    Text("English").font(.app(14, weight: .semibold))
                }
                .foregroundStyle(.white).padding(.horizontal, 18).padding(.vertical, 10)
                .background(Color.black.opacity(0.45), in: Capsule()).padding(.bottom, 92)
            }
        }
        .clipped()
        .onAppear { withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) { scanY = 130 } }
        .onChange(of: active) { v in if v {
            for i in 0..<pills.count { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25 + Double(i) * 0.28) { Hap.soft(0.6) } }
        } }
    }
}

private struct ScanCorners: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(); let c: CGFloat = 28
        p.move(to: CGPoint(x: r.minX, y: r.minY + c)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + c, y: r.minY))
        p.move(to: CGPoint(x: r.maxX - c, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + c))
        p.move(to: CGPoint(x: r.minX, y: r.maxY - c)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
        p.move(to: CGPoint(x: r.maxX - c, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
        return p
    }
}
