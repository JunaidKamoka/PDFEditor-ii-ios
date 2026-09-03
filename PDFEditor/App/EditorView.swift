//
//  EditorView.swift
//  Main editing surface: a zoomable vertical scroll of pages, a top Pan/Edit
//  mode toggle, and a bottom tool palette. Matches the iLovePDF light look.
//

import SwiftUI

/// The editor's top-level mode (the Read · Markup · Edit segmented control).
/// • read   — clean scroll/zoom, no toolbar (just read the document).
/// • markup — the annotation toolbar (highlight, underline, stamp, draw, sign…).
/// • edit   — change the real content (tap text to edit, swap fonts, replace images).
enum EditorMode: CaseIterable { case read, markup, edit }

/// Reading themes applied to the page view in Read mode.
enum ReadTheme: String, CaseIterable, Identifiable {
    case day, sepia, night
    var id: String { rawValue }
    var title: String {
        switch self { case .day: return "Day"; case .sepia: return "Sepia"; case .night: return "Night" }
    }
}

/// A frosted-glass capsule pill (the editor's floating-control look).
fileprivate extension View {
    func glassPill() -> some View {
        background(.regularMaterial, in: Capsule())
            // A defined edge + a layered shadow so the pill stays clearly visible
            // even when it floats over a plain WHITE document (frosted material
            // alone blends into white).
            .overlay(Capsule().stroke(Color.black.opacity(0.12), lineWidth: 0.75))
            .shadow(color: .black.opacity(0.20), radius: 16, y: 6)
            .shadow(color: .black.opacity(0.10), radius: 3, y: 1)
    }
}

struct EditorView: View {
    let documentURL: URL
    var initialMode: EditorMode = .read    // onboarding opens straight into Markup/Edit
    var autoTour: Bool = true              // first-run walkthrough (off inside onboarding, which has its own coach banner)
    var showsModeBar: Bool = true          // onboarding hides the Read·Markup·Edit bar for a clean, single-purpose surface
    // Premium gate for editing (enter Markup/Edit or Save). Returns false → blocked
    // (the host shows the paywall). Defaults to "allow" so the onboarding demo and
    // debug boot, which inject no AppShell, never gate. RootView passes shell.gateEdit.
    var gate: () -> Bool = { true }
    @StateObject private var model = EditorModel()
    @Environment(\.dismiss) private var dismiss
    @State private var showBackPrompt = false

    @State private var textPrompt = false
    @State private var notePrompt = false
    @State private var pendingText = ""
    @State private var pendingPoint: CGPoint = .zero
    @State private var pendingPage = 0

    @State private var shareURL: URL?
    @State private var showShare = false
    @State private var visiblePage = 0
    @State private var saveFailed = false
    @State private var showPaywall = false   // shown over the editor when the free-edit gate is hit
    @State private var visibleRange: ClosedRange<Int> = 0...0
    @State private var showFind = false
    @State private var findText = ""
    @State private var stampPrompt = false
    @State private var signPrompt = false
    // Picked signature awaiting a placement choice (this page vs every page).
    @State private var pendingSignImage: UIImage?
    @State private var signScopePrompt = false
    // Tap-to-edit for placed text annotations (pencil chip on the selection).
    @State private var editTextPrompt = false
    @State private var editTextValue = ""
    @State private var editTextTarget: AnnotRef?
    @State private var showPlaceImagePicker = false

    // Transient bottom-of-bar hint shown when a tool/mode becomes active (e.g.
    // "one finger draws", or "tap a stamp to move/resize/delete").
    @State private var hintMessage: String?
    @State private var hintGlyph = PH.hand
    @State private var hintToken = 0

    // Image replace
    @State private var replaceTarget: ImageTarget?
    @State private var showSourceChoice = false
    @State private var showPicker = false
    @State private var pickerSource: UIImagePickerController.SourceType = .photoLibrary

    // Native UIScrollView pinch zoom (smooth, finger-anchored, works while editing).
    @StateObject private var zoomCtl = ZoomController()
    @StateObject private var signatures = SignatureStore()
    @StateObject private var stamps = StampStore()

    // True while an inline text editor is open (swaps the top bar for Done,
    // hides the bottom tool palette).
    @State private var editing = false
    #if DEBUG
    private var forceEditBarDebug: Bool { CommandLine.arguments.contains("-editBar") }
    /// A wavy black stroke standing in for a drawn signature in the -placesig /
    /// -signall / -signscope verification hooks.
    private static func debugSig() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 240, height: 90)).image { _ in
            UIColor.black.setStroke()
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 10, y: 60))
            p.addCurve(to: CGPoint(x: 230, y: 45),
                       controlPoint1: CGPoint(x: 70, y: 5), controlPoint2: CGPoint(x: 150, y: 95))
            p.lineWidth = 4; p.stroke()
        }
    }
    #else
    private var forceEditBarDebug: Bool { false }
    #endif

    /// True while the user is in the focused add view (a tool selected in Markup).
    /// A real @State (not derived from the tool) so Done can leave the focus view while
    /// KEEPING the tool active — a just-drawn shape stays tap-selectable (Pan can't
    /// select, so resetting to Pan would lose selection). Set in the tool onChange.
    @State private var markupFocus = false

    /// Done with the current add/draw: back to Pan so drawing STOPS (a drag scrolls
    /// again). The just-made shape stays tappable — Pan is select-capable in Markup.
    private func finishAdd() {
        if model.tool == .polygon { PageCanvasUIView.polyHost?.commitPendingPolygon() }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            model.tool = .pan
            markupFocus = false
        }
    }
    // Page index currently being inline-edited. Pinned into the render window so
    // scrolling can't deallocate the editing canvas (which would lose the edit and
    // strand the Done button).
    @State private var editingPage: Int?

    // Top-level editor mode (Read · Markup · Edit). Drives the toolbar + what taps do.
    @State private var mode: EditorMode = .read
    @State private var showReaderOpts = false
    @State private var brightness = Double(UIScreen.main.brightness)
    @State private var readTheme: ReadTheme = .day

    // First-run spotlight walkthrough of the Read · Markup · Edit tabs + tools.
    @AppStorage("editorTourV1Done") private var tourDone = false
    @State private var tourStep: Int? = nil          // nil = inactive
    @State private var tourReturnMode: EditorMode = .read
    @State private var tourScheduled = false

    /// The coach-mark steps. Each spotlights a `.tourAnchor` and, via `tourMode`,
    /// switches the editor so the relevant control (and the markup toolbar) is on
    /// screen — so the user literally watches the tabs change as the tour moves.
    private let editorTour: [WalkStep] = [
        .init(anchorID: "mode.read",   glyph: PH.eye,         title: "Read",
              body: "Scroll, search and set brightness — distraction-free reading."),
        .init(anchorID: "mode.markup", glyph: PH.highlighter, title: "Markup",
              body: "Highlight, draw, sign, stamp, add text and shapes on top of the page."),
        .init(anchorID: "tools",       glyph: PH.pencil,      title: "Your markup tools",
              body: "Every annotation tool lives here. Tap one, pick a colour, and draw on the page."),
        .init(anchorID: "mode.edit",   glyph: PH.editText,    title: "Edit",
              body: "Tap real text to retype it, swap fonts, or replace an image — the actual content."),
        .init(anchorID: "zoom",        glyph: PH.zoomIn,      title: "Zoom & fit",
              body: "Pinch the page, tap − / +, or hit the corner button to fit the width."),
    ]

    /// The editor mode each step needs visible (nil = leave as-is).
    private func tourMode(_ i: Int) -> EditorMode? {
        switch editorTour[i].anchorID {
        case "mode.read":            return .read
        case "mode.markup", "tools": return .markup
        case "mode.edit":            return .edit
        default:                     return nil
        }
    }

    private let palette: [Color] = [.yellow, .red, .green, .blue, .orange, .purple, .black]
    private let accent = Color(red: 0.85, green: 0.13, blue: 0.13)   // Acrobat red

    /// Annotation tools for the Markup toolbar, in a deliberate most-used-first
    /// order (Highlight · Draw · Sign first, then placement, text markup, shapes,
    /// corrections). Pan/Edit live in the top mode bar, so they're excluded here.
    /// Markup tools grouped into discoverable categories — the toolbar shows category
    /// chips + just that category's tools, so nothing is buried in a blind scroller.
    enum ToolCat: String, CaseIterable, Identifiable {
        case markup = "Markup", draw = "Draw", shapes = "Shapes", insert = "Insert", redact = "Redact"
        var id: String { rawValue }
        var glyph: String {
            switch self {
            case .markup: return PH.highlighter
            case .draw:   return PH.draw
            case .shapes: return PH.box
            case .insert: return PH.note
            case .redact: return PH.redact
            }
        }
        var tools: [EditTool] {
            switch self {
            case .markup: return [.highlight, .underline, .strike, .squiggly]
            case .draw:   return [.ink, .line, .arrow]
            case .shapes: return [.rect, .oval, .polygon]
            case .insert: return [.text, .note, .sign, .image, .stamp]
            case .redact: return [.erase, .whiteout]
            }
        }
    }
    @State private var toolCat: ToolCat = .markup

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                if model.openFailed {
                    // A corrupt/encrypted/empty file would otherwise render a blank,
                    // dead-end page list (status only shows inside the Markup toolbar).
                    VStack(spacing: 12) {
                        PhIcon(PH.xCircle, size: 44).foregroundStyle(.secondary)
                        Text("Can't open this document").font(.app(17, weight: .semibold))
                        Text("The file may be damaged, empty, or password-protected.")
                            .font(.app(13)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).padding(.horizontal, 40)
                        Button { dismiss() } label: {
                            Text("Go Back").font(.app(15, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 28).padding(.vertical, 11)
                                .background(acRed, in: Capsule())
                        }.buttonStyle(.plain).padding(.top, 6)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    themed(pageList)
                }
                if !editing && mode == .markup && !model.openFailed {   // annotation toolbar (Markup only)
                    Divider()
                    toolbar
                }
            }
            // Top controls FLOAT over the page as glass pills so the document shows
            // through them: the Editor (Done) bar while inline-editing, otherwise the
            // mode + find bars — a complete glass top matching the bottom Read bar.
            if editing || forceEditBarDebug {
                VStack(spacing: 7) { editBar }
                    .padding(.top, 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if markupFocus {
                // Focused add: only the zoom control floats at the top — clean canvas.
                HStack { Spacer(); zoomControl.padding(.horizontal, 3).padding(.vertical, 5).glassPill() }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            } else if (mode != .read && showsModeBar) || showFind {
                VStack(spacing: 7) {
                    if mode != .read && showsModeBar { modeBar }
                    if showFind { findBar }
                }
                .padding(.top, 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            // Read mode: controls float at the bottom-centre with a glass effect.
            if mode == .read && !editing {
                floatingReaderBar.transition(.move(edge: .bottom).combined(with: .opacity))
            }
            // Transient gesture hint — drawn LAST so it's above the floating bars
            // (never hidden behind them) and padded down to sit just below them.
            hintBanner
                .padding(.top, pageTopInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: mode)
        // Spotlight walkthrough: reads the tagged control frames and overlays a
        // blurred backdrop with a cut-out + tooltip. ignoresSafeArea so the proxy
        // measures (and the backdrop covers) the full screen, behind the nav bar.
        .overlayPreferenceValue(TourAnchorKey.self) { anchors in
            GeometryReader { proxy in
                if let i = tourStep, i < editorTour.count {
                    let step = editorTour[i]
                    let spot = anchors[step.anchorID].map { proxy[$0] }
                    WalkthroughLayer(step: step, index: i, count: editorTour.count,
                                     size: proxy.size, spot: spot,
                                     onNext: advanceTour, onSkip: endTour)
                        .transition(.opacity)
                }
            }
            .ignoresSafeArea()
        }
        .navigationTitle(model.documentTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        // Hidden while editing/adding AND during the spotlight tour — the tour backdrop
        // sits behind the nav bar, so Back/Undo/Save would stay live and undimmed.
        .navigationBarHidden(editing || markupFocus || tourStep != nil)
        .frostedNavigationBar()                                       // frosted glass top bar (iOS 16+)
        .toolbar {
            // `if` lives inside each item's content (ViewBuilder), not at the
            // ToolbarContent level — ToolbarContentBuilder's `buildIf` is iOS 16+.
            ToolbarItem(placement: .navigationBarLeading) {
                if !editing {
                    Button { attemptBack() } label: {
                        PhIcon(PH.caretLeft, size: 22)
                    }
                }
            }
            // ONE toolbar item holding an HStack: conditional buttons inside
            // regular view content refresh reliably on @Published changes.
            // (Conditional *ToolbarItems* inside a ToolbarItemGroup are NOT
            // reliably added/removed by SwiftUI, so undo/redo/save never
            // appeared after an edit even though model.canUndo was true.)
            ToolbarItem(placement: .navigationBarTrailing) {
                if !editing {
                    HStack(spacing: 16) {
                        if mode == .read {                           // reader options (brightness) — Read only
                            Button { startTour() } label: { PhIcon(PH.help, size: 20) }
                            Button { showReaderOpts = true } label: { PhIcon(PH.sunMax, size: 20) }
                        }
                        Button { showFind.toggle(); if !showFind { findText = ""; model.clearSearch() } } label: { PhIcon(PH.search, size: 19) }
                        if model.canUndo {
                            Button { model.undo() } label: { PhIcon(PH.undo, size: 20) }
                        }
                        if model.canRedo {
                            Button { model.redo() } label: { PhIcon(PH.redo, size: 20) }
                        }
                        if model.hasUnsavedChanges {
                            Button { save() } label: { PhIcon(PH.save, size: 20) }
                        }
                    }
                }
            }
        }
        .appSheet(isPresented: $showBackPrompt) {
            VStack(spacing: 12) {
                SheetHeader(title: "Unsaved changes", subtitle: "Save your edits before leaving?")
                SheetPrimaryButton(title: "Save") {
                    showBackPrompt = false
                    // Leave only when the save actually succeeded — dismissing on a
                    // failed save (disk full, permission lost) silently drops all edits.
                    model.save { ok, _ in
                        if ok { dismiss() } else { saveFailed = true }
                    }
                }
                Button { showBackPrompt = false; dismiss() } label: {
                    HStack(spacing: 8) { PhIcon(PH.trash, size: 16); Text("Discard") }
                        .font(.app(16, weight: .semibold)).foregroundStyle(.red)
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                }.buttonStyle(.plain)
                SheetSecondaryButton(title: "Keep Editing", glyph: PH.pencil) { showBackPrompt = false }
            }
        }
        .alert("Couldn't save", isPresented: $saveFailed) {
            Button("Try Again") { model.save { ok, _ in if ok { dismiss() } else { saveFailed = true } } }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Your changes are still here. Free up space or try again.")
        }
        // Free tries are gone: present the paywall *over* the editor (a stacked cover,
        // so it shows above this full-screen editor — unlike the home overlay).
        .fullScreenCover(isPresented: $showPaywall) {
            PaywallView(onClose: { showPaywall = false })
                .environmentObject(Store.shared)
                .tint(accent)
        }
        .background(SwipeBackGate(disabled: true))   // no accidental swipe-back while editing
        .onAppear {
            if !model.isReady {
                model.openFile(at: documentURL)
                if initialMode != .read { setMode(initialMode) }   // onboarding: jump into Markup/Edit + its tool
            }
            maybeAutoTour()
            #if DEBUG
            if CommandLine.arguments.contains("-editBar") {
                mode = .edit
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { editing = true }
            }
            if CommandLine.arguments.contains("-markup") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    setMode(.markup)
                    let args = CommandLine.arguments
                    if let i = args.firstIndex(of: "-mcat"), i + 1 < args.count,
                       let cat = ToolCat(rawValue: args[i + 1]) { toolCat = cat }
                }
            }
            if CommandLine.arguments.contains("-placesig") {   // place a signature → verify auto-select + pan
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    setMode(.markup)
                    model.tool = .sign      // mimic the user picking Sign (opens the panel)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        signPrompt = false  // close the panel like a pick would
                        NSLog("PLACE-TEST tool before=%@", model.tool.rawValue)
                        model.addSignature(page: pendingPage, at: pendingPoint, image: Self.debugSig())
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            NSLog("PLACE-TEST tool after=%@ autoSelect=%@ selRef=%@",
                                  model.tool.rawValue,
                                  model.autoSelect.map { "p\($0.page) i\($0.index)" } ?? "nil",
                                  model.selectedAnnotRef.map { "p\($0.page) i\($0.index)" } ?? "nil")
                        }
                    }
                }
            }
            if CommandLine.arguments.contains("-signscope") {  // the "This page / Every page" sheet
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    setMode(.markup)
                    pendingSignImage = Self.debugSig()
                    signScopePrompt = true
                }
            }
            if CommandLine.arguments.contains("-signall") {    // all-pages signature stamping
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    setMode(.markup)
                    model.tool = .sign
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        signPrompt = false
                        model.addSignatureAllPages(page: 0, at: CGPoint(x: 180, y: 240), image: Self.debugSig())
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            for p in 0...2 { NSLog("SIGNALL p%d annots=%d", p, model.annotsByPage[p]?.count ?? -1) }
                        }
                    }
                }
            }
            if CommandLine.arguments.contains("-zoomed") {     // fit button must APPEAR when zoomed
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { zoomCtl.zoom(by: 1.3) }
            }
            if CommandLine.arguments.contains("-placetext") {  // text annot → auto-select + pencil chip
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    setMode(.markup)
                    model.tool = .text
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        textPrompt = false
                        model.addText(page: 0, at: CGPoint(x: 110, y: 220), text: "Edit me")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            NSLog("TEXT-TEST contents='%@' tool=%@",
                                  model.annotText(page: 0, index: model.selectedAnnotRef?.index ?? 0),
                                  model.tool.rawValue)
                        }
                    }
                }
            }
            if CommandLine.arguments.contains("-erasetest") {  // eraser removes added elements
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    setMode(.markup)
                    model.addInk(page: 0, points: [CGPoint(x: 100, y: 300), CGPoint(x: 220, y: 330),
                                                   CGPoint(x: 300, y: 295)])
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        NSLog("ERASE-TEST before: %d annots", model.annotsByPage[0]?.count ?? -1)
                        model.tool = .erase
                        model.erase(page: 0, rect: CGRect(x: 80, y: 270, width: 260, height: 90))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            NSLog("ERASE-TEST after: %d annots", model.annotsByPage[0]?.count ?? -1)
                        }
                    }
                }
            }
            #endif
        }
        .onChange(of: model.isReady) { ready in if ready { maybeAutoTour() } }   // first-run walkthrough once pages exist
        .onChange(of: model.searchIndex) { _ in scrollToCurrentMatch() }
        .onChange(of: model.tool) { t in
            // Picking an add-tool in Markup enters the focused add view (hides bars,
            // shows Done); Pan/Edit leave it. Set on the actual tool change — Done keeps
            // the tool active (so a just-drawn shape stays tap-selectable), not Pan.
            if mode == .markup {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { markupFocus = t.isAddAction }
            }
            // Selecting a placement tool opens its creator immediately — a panel of
            // saved signatures (with a Create option), or the photo picker — and the
            // result is placed centred on the current page, then draggable.
            switch t {
            case .sign:  pendingPage = visiblePage; pendingPoint = placeCenter(visiblePage); signPrompt = true
            case .image: pendingPage = visiblePage; pendingPoint = placeCenter(visiblePage); showPlaceImagePicker = true
            case .stamp: pendingPage = visiblePage; pendingPoint = placeCenter(visiblePage); stampPrompt = true
            case .text:  pendingPage = visiblePage; pendingPoint = placeCenter(visiblePage); textPrompt = true   // type → drops centred (no page tap)
            case .note:  pendingPage = visiblePage; pendingPoint = placeCenter(visiblePage); pendingText = ""; notePrompt = true
            default: break
            }
        }
        .fullScreenCover(isPresented: $stampPrompt) {
            StampPanel(store: stamps) { img in
                model.addStampImage(page: pendingPage, at: pendingPoint, image: img)
            }
        }
        .fullScreenCover(isPresented: $signPrompt) {
            SignaturePanel(store: signatures) { img in
                // Multi-page docs choose a scope (this page / every page) once the
                // panel has slid away; single-page docs place straight away.
                if model.pageCount > 1 {
                    pendingSignImage = img
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { signScopePrompt = true }
                } else {
                    model.addSignature(page: pendingPage, at: pendingPoint, image: img)
                }
            }
        }
        .appSheet(isPresented: $signScopePrompt) {
            VStack(spacing: 2) {
                SheetHeader(title: "Add Signature", subtitle: "Where should this signature go?")
                SheetActionRow(glyph: PH.sign, title: "This page only", tint: acRed) {
                    signScopePrompt = false
                    if let img = pendingSignImage {
                        model.addSignature(page: pendingPage, at: pendingPoint, image: img)
                    }
                    pendingSignImage = nil
                }
                SheetActionRow(glyph: PH.copy, title: "Every page", tint: .blue) {
                    signScopePrompt = false
                    if let img = pendingSignImage {
                        model.addSignatureAllPages(page: pendingPage, at: pendingPoint, image: img)
                    }
                    pendingSignImage = nil
                }
            }
        }
        .sheet(isPresented: $showPlaceImagePicker) {
            ImagePicker(source: .photoLibrary) { img in
                if let img { model.addImage(page: pendingPage, at: pendingPoint, image: img) }
            }
            .ignoresSafeArea()
        }
        .appSheet(isPresented: $textPrompt) {
            VStack(spacing: 14) {
                SheetHeader(title: "Add Text")
                SheetTextField(placeholder: "Text", text: $pendingText)
                HStack(spacing: 10) {
                    SheetSecondaryButton(title: "Cancel") { textPrompt = false; pendingText = "" }
                    SheetPrimaryButton(title: "Add") {
                        textPrompt = false
                        model.addText(page: pendingPage, at: pendingPoint, text: pendingText)
                        pendingText = ""
                    }
                }
            }
        }
        .appSheet(isPresented: $editTextPrompt) {
            VStack(spacing: 14) {
                SheetHeader(title: "Edit Text")
                SheetTextField(placeholder: "Text", text: $editTextValue)
                HStack(spacing: 10) {
                    SheetSecondaryButton(title: "Cancel") { editTextPrompt = false }
                    SheetPrimaryButton(title: "Save") {
                        editTextPrompt = false
                        if let t = editTextTarget {
                            model.editTextAnnot(page: t.page, index: t.index, text: editTextValue)
                        }
                    }
                }
            }
        }
        .appSheet(isPresented: $notePrompt) {
            VStack(spacing: 14) {
                SheetHeader(title: "Add Note")
                SheetTextField(placeholder: "Comment", text: $pendingText)
                HStack(spacing: 10) {
                    SheetSecondaryButton(title: "Cancel") { notePrompt = false; pendingText = "" }
                    SheetPrimaryButton(title: "Add") {
                        notePrompt = false
                        model.addNote(page: pendingPage, at: pendingPoint, text: pendingText)
                        pendingText = ""
                    }
                }
            }
        }
        .sheet(isPresented: $showShare) {
            if let shareURL { ShareSheet(items: [shareURL]) }
        }
        .sheet(isPresented: $showReaderOpts) { readerOptions }
        .appSheet(isPresented: $showSourceChoice) {
            VStack(spacing: 2) {
                SheetHeader(title: "Replace image")
                SheetActionRow(glyph: PH.image, title: "Photo Library", tint: .blue) {
                    showSourceChoice = false; pickerSource = .photoLibrary; showPicker = true
                }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    SheetActionRow(glyph: PH.camera, title: "Camera", tint: .indigo) {
                        showSourceChoice = false; pickerSource = .camera; showPicker = true
                    }
                }
                SheetActionRow(glyph: PH.xCircle, title: "Cancel", tint: .gray) {
                    showSourceChoice = false; replaceTarget = nil
                }
            }
        }
        .sheet(isPresented: $showPicker) {
            ImagePicker(source: pickerSource) { img in
                if let img, let t = replaceTarget {
                    model.replaceImage(page: t.page, rect: t.rect, image: img)
                }
                replaceTarget = nil
            }
            .ignoresSafeArea()
        }
    }

    // MARK: - Mode control (Read · Markup · Edit) + zoom — top bar OR bottom glass

    /// Top bar for Markup/Edit: mode control + zoom as the same glass pills.
    private var modeBar: some View {
        HStack(spacing: 8) {
            modeControl.padding(.horizontal, 6).padding(.vertical, 5).glassPill()
            Spacer(minLength: 6)
            zoomControl.padding(.horizontal, 3).padding(.vertical, 5).glassPill()
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
    }

    /// Read mode: the same glass pills float at the bottom-centre.
    private var floatingReaderBar: some View {
        HStack(spacing: 10) {
            modeControl.padding(.horizontal, 6).padding(.vertical, 5).glassPill()
            zoomControl.padding(.horizontal, 3).padding(.vertical, 5).glassPill()
        }
        .padding(.bottom, 16)
    }

    /// Applies the reading theme (Day/Sepia/Night) to the page view — Read mode only.
    private func themed<V: View>(_ v: V) -> some View {
        // Apply reading themes as ALWAYS-present, parameterized modifiers (identity
        // values when inactive) — never a SwiftUI if/switch. A conditional here
        // builds a _ConditionalContent whose branches have distinct identities, so
        // flipping mode (Read↔Markup/Edit) or theme would tear down and rebuild `v`.
        // Since `v` hosts the UIScrollView, that rebuild reset the scroll to the top
        // onto already-evicted pages, blanking the view until the next scroll.
        // contrast(-1) == colorInvert (1 − x), so night mode stays pixel-identical.
        let readMode = mode == .read && !editing
        let sepia = readMode && readTheme == .sepia
        let night = readMode && readTheme == .night
        return v
            .colorMultiply(sepia ? Color(red: 0.98, green: 0.92, blue: 0.79) : .white)
            .contrast(night ? -1 : 1)
            .hueRotation(.degrees(night ? 180 : 0))
    }

    /// The 3-way Read · Markup · Edit segmented control.
    private var modeControl: some View {
        HStack(spacing: 2) {
            modeSeg(.read,   "Read",   PH.eye)
            modeSeg(.markup, "Markup", PH.highlighter)
            modeSeg(.edit,   "Edit",   PH.editText)
        }
    }

    /// Zoom −, %, +, and a fit-to-width button (only while actually zoomed —
    /// at 100% there's nothing to reset, so it hides).
    private var zoomControl: some View {
        HStack(spacing: 0) {
            zoomButton(PH.zoomOut) { zoomCtl.zoom(by: 1 / 1.3) }
            Text("\(Int(zoomCtl.scale * 100))%")
                .font(.app(11, weight: .medium)).foregroundStyle(.primary).frame(width: 38)
            zoomButton(PH.zoomIn) { zoomCtl.zoom(by: 1.3) }
            if abs(zoomCtl.scale - 1) > 0.01 {
                Button { zoomCtl.zoom(by: 1.0 / max(zoomCtl.scale, 0.01)) } label: {   // fit (100%)
                    PhIcon(PH.expand, size: 18)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 33, height: 31).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: abs(zoomCtl.scale - 1) > 0.01)
        .tourAnchor("zoom")
    }

    private func zoomButton(_ glyph: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            PhIcon(glyph, size: 16).frame(width: 33, height: 31).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    /// Reader options sheet (Read mode) — reading theme + brightness.
    private var readerOptions: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Reading").font(.app(18, weight: .bold))
                Spacer()
                Button { showReaderOpts = false } label: {
                    PhIcon(PH.xCircle, size: 24).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Theme").font(.app(13, weight: .medium)).foregroundStyle(.secondary)
                Picker("Theme", selection: $readTheme) {
                    ForEach(ReadTheme.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Brightness").font(.app(13, weight: .medium)).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    PhIcon(PH.sunMin, size: 18).foregroundStyle(.secondary)
                    Slider(value: $brightness, in: 0...1)
                        .onChange(of: brightness) { v in UIScreen.main.brightness = CGFloat(v) }
                    PhIcon(PH.sunMax, size: 18).foregroundStyle(.secondary)
                }
            }
        }
        .padding(22)
        .compatSheetHeight(250)
    }

    // Shown while editing a text block — the only top bar (nav bar is hidden).
    private var editBar: some View {
        HStack(spacing: 12) {
            PhIcon(PH.editText, size: 17).foregroundStyle(acRed)
            Text("Editor").font(.app(16, weight: .bold))
            Spacer()
            Button {
                PageCanvasUIView.activeEditor?.externalDone()
                // Fallback: if the editing canvas was recycled while scrolling, the
                // active editor is gone — force-exit so Done can never get stuck.
                if editing { editing = false }
                editingPage = nil
                model.editingPage = nil
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            } label: {
                HStack(spacing: 5) { PhIcon(PH.check, size: 15); Text("Done").font(.app(16, weight: .bold)) }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 11)
        .glassPill()                 // frosted glass + rounded, like the mode bar
        .padding(.horizontal, 14)
    }

    private func modeSeg(_ m: EditorMode, _ title: String, _ glyph: String) -> some View {
        let on = mode == m
        return Button {
            // Entering Markup/Edit is a gated action: once the 3 free tries are gone
            // (and not premium), the host shows the paywall and we stay in Read.
            if (m == .markup || m == .edit), !on, !gate() { showPaywall = true; return }
            withAnimation(.easeInOut(duration: 0.15)) { setMode(m) }
        } label: {
            HStack(spacing: 4) {
                // .fixedSize() is essential: without it the glyph (a Text in a custom
                // font) is the most-compressible child, so when the mode bar + zoom
                // cluster overflow a narrow row the icon — not the .fixedSize() label —
                // collapses to zero width. "Markup" is the widest label, so its segment
                // got squeezed hardest and lost its icon while Read/Edit kept theirs.
                PhIcon(glyph, size: 14).fixedSize()
                Text(title).font(.app(13, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(on ? accent : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .tourAnchor(m == .read ? "mode.read" : m == .markup ? "mode.markup" : "mode.edit")
    }

    /// Switches editor mode and syncs the underlying drawing tool.
    private func setMode(_ m: EditorMode) {
        mode = m
        markupFocus = false                                                // leave any focused add when changing mode
        switch m {
        case .read:   model.tool = .pan                                    // clean scroll/zoom
        case .markup: if model.tool == .editText { model.tool = .pan }     // keep current annotation tool, else pan
        case .edit:   model.tool = .editText                               // tap text/images to edit content
        }
    }

    // MARK: - Walkthrough

    /// Switch mode for a tour step WITHOUT the spring animation, so the bottom↔top
    /// bar swap is instant — otherwise both bars exist mid-transition and the
    /// spotlight anchor briefly flickers between their two positions.
    private func tourSetMode(_ m: EditorMode) {
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { setMode(m) }
    }

    private func startTour(at index: Int = 0) {
        guard model.isReady, model.pageCount > 0 else { return }
        tourReturnMode = mode
        if let m = tourMode(index) { tourSetMode(m) }
        withAnimation(.easeInOut(duration: 0.3)) { tourStep = index }
    }

    /// Auto-show once, shortly after the document is ready (so the bars are laid
    /// out and their anchors are measured before the spotlight appears).
    private func maybeAutoTour() {
        guard autoTour, !tourDone, !tourScheduled, tourStep == nil, model.isReady, model.pageCount > 0 else { return }
        tourScheduled = true
        let start = debugTourStart ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            if !tourDone, tourStep == nil { startTour(at: min(max(start, 0), editorTour.count - 1)) }
        }
    }

    /// DEBUG only: `-tourStart N` jumps the auto-tour to step N for screenshotting.
    private var debugTourStart: Int? {
        #if DEBUG
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "-tourStart"), i + 1 < a.count, let n = Int(a[i + 1]) { return n }
        #endif
        return nil
    }

    private func advanceTour() {
        guard let i = tourStep else { return }
        let next = i + 1
        guard next < editorTour.count else { endTour(); return }
        if let m = tourMode(next) { tourSetMode(m) }
        withAnimation(.easeInOut(duration: 0.25)) { tourStep = next }
    }

    private func endTour() {
        tourSetMode(tourReturnMode)
        withAnimation(.easeInOut(duration: 0.3)) { tourStep = nil }
        tourDone = true
    }

    // MARK: - Find bar

    private var findBar: some View {
        HStack(spacing: 10) {
            PhIcon(PH.search, size: 16).foregroundStyle(.secondary)
            TextField("Find in document", text: $findText)
                .autocorrectionDisabled().submitLabel(.search)
                .onSubmit { model.runSearch(findText) }
            if !model.searchMatches.isEmpty {
                Text("\(model.searchIndex + 1) of \(model.searchMatches.count)")
                    .font(.app(13)).foregroundStyle(.secondary).monospacedDigit()
            } else if !findText.isEmpty {
                Text("None").font(.app(13)).foregroundStyle(.secondary)
            }
            Button { model.searchPrev() } label: { PhIcon(PH.caretLeft, size: 16) }.disabled(model.searchMatches.isEmpty)
            Button { model.searchNext() } label: { PhIcon(PH.caretRight, size: 16) }.disabled(model.searchMatches.isEmpty)
            Button { showFind = false; findText = ""; model.clearSearch() } label: {
                PhIcon(PH.xCircle, size: 18).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glassPill()
        .padding(.horizontal, 14)
    }

    private func scrollToCurrentMatch() {
        guard let m = model.currentMatch else { return }
        visiblePage = m.page
        let colW = min(UIScreen.main.bounds.width - 24, 700)
        let y = max(0, pageTop(m.page, colW) + m.rect.minY - 60)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { zoomCtl.scrollTo(y: y) }
    }

    // MARK: - Zoomable page list (native UIScrollView)

    private func contentHeight(_ colW: CGFloat) -> CGFloat {
        var h: CGFloat = 32
        for i in 0..<max(model.pageCount, 0) {
            let s = model.pageSize(i)
            let ph = s.width > 0 ? colW * s.height / s.width : colW * 1.3
            h += ph + 24 + 16
        }
        return max(h, colW)
    }

    /// Height reserved at the top of the page scroller so the document isn't
    /// hidden behind the floating glass bar(s). It still scrolls UNDER them.
    private var pageTopInset: CGFloat {
        if editing { return 52 }                    // floating glass editBar (Done)
        let m: CGFloat = (mode == .read || !showsModeBar) ? 0 : 50   // floating mode bar (Markup/Edit)
        let f: CGFloat = showFind ? 48 : 0          // floating find bar (any mode)
        return m + f + (m > 0 && f > 0 ? 7 : 0)
    }

    private var pageList: some View {
        GeometryReader { geo in
            let colW = min(geo.size.width - 24, 700)
            let total = contentHeight(colW)
            ZoomableScrollView(contentSize: CGSize(width: geo.size.width, height: total),
                               minZoom: 1, maxZoom: 6, controller: zoomCtl,
                               drawingMode: model.tool.usesDragGesture,
                               topInset: pageTopInset,
                               onVisible: { rect in
                                   let range = visiblePageRange(rect, colW: colW)
                                   model.setVisible(range, width: colW)
                                   // The page under the viewport CENTRE, not the topmost
                                   // sliver — placement (sign/stamp/text/note) targets
                                   // this, so the item lands where the user is looking.
                                   visiblePage = dominantVisiblePage(rect, colW: colW, in: range)
                                   if range != visibleRange { visibleRange = range }
                                   // A selection whose page left the render window was
                                   // torn down silently — clear it so the restyle strip
                                   // can't keep editing an off-screen annotation.
                                   if let s = model.selectedAnnotRef,
                                      s.page < range.lowerBound - 2 || s.page > range.upperBound + 2 {
                                       model.selectedAnnotRef = nil
                                   }
                               }) {
                // Only the pages near the viewport are instantiated (windowing), so a
                // 1000+ page document opens instantly instead of building a view per
                // page. Each row is absolutely positioned at its computed offset.
                ZStack(alignment: .topLeading) {
                    Color.clear.frame(width: geo.size.width, height: total)
                    ForEach(windowIndices(colW), id: \.self) { i in
                        pageRow(i, width: colW)
                            .position(x: geo.size.width / 2,
                                      y: pageTop(i, colW) + rowHeight(i, colW) / 2)
                    }
                }
                .frame(width: geo.size.width, height: total, alignment: .topLeading)
            }
            .onChange(of: model.tool) { t in
                if t == .editText || t == .stamp { model.annotsByPage.removeAll() }   // reload existing annots fresh
                model.setVisible(visibleRange, width: colW)
                if t == .stamp {
                    flashHint("Tap a stamp to move, resize, or delete · tap empty to add", glyph: PH.seal)
                } else if t == .polygon {
                    flashHint("Tap to add corners · tap the first point to close", glyph: PH.polygon)
                } else if t.usesDragGesture {
                    flashHint("One finger draws · tap a shape to select · two fingers scroll", glyph: PH.hand)
                } else if t == .editText {
                    flashHint("Tap text to edit the words · tap an image or shape to adjust", glyph: PH.editText)
                }
            }
        }
    }

    /// Brief banner teaching the active mode's gesture.
    @ViewBuilder private var hintBanner: some View {
        if let hintMessage {
            HStack(spacing: 7) {
                PhIcon(hintGlyph, size: 14)
                Text(hintMessage).font(.app(12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.black.opacity(0.78), in: Capsule())
            .padding(.top, 10)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// Show a hint, then auto-hide it ~2.8s later. A token guards against an
    /// earlier timer hiding a later re-trigger.
    private func flashHint(_ message: String, glyph: String) {
        guard showsModeBar else { return }   // onboarding embed: the coach banner is the only guidance, keep it clean
        hintToken += 1
        let token = hintToken
        hintGlyph = glyph
        withAnimation(.easeOut(duration: 0.2)) { hintMessage = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
            if token == hintToken {
                withAnimation(.easeIn(duration: 0.3)) { hintMessage = nil }
            }
        }
    }

    /// Indices to actually build: a small window around the visible range.
    private func windowIndices(_ colW: CGFloat) -> [Int] {
        guard model.pageCount > 0 else { return [] }
        let lo = max(0, visibleRange.lowerBound - 3)
        let hi = min(model.pageCount - 1, visibleRange.upperBound + 3)
        var idx = lo <= hi ? Array(lo...hi) : []
        // Keep the page being edited instantiated even if scrolled out of view, so
        // its inline editor (and the pending edit) survive until Done/Cancel.
        if let ep = editingPage, !idx.contains(ep), ep >= 0, ep < model.pageCount {
            idx.append(ep); idx.sort()
        }
        return idx
    }

    private func rowHeight(_ i: Int, _ colW: CGFloat) -> CGFloat {
        let s = model.pageSize(i)
        let ph = s.width > 0 ? colW * s.height / s.width : colW * 1.3
        return ph + 24   // page + "Page N" caption
    }

    /// Top Y of page `i`, matching contentHeight / visiblePageRange layout.
    private func pageTop(_ i: Int, _ colW: CGFloat) -> CGFloat {
        var y: CGFloat = 16
        for j in 0..<i { y += rowHeight(j, colW) + 16 }
        return y
    }

    /// Maps a visible content rect to the page indices it covers (matches the
    /// row layout used by contentHeight).
    /// The page whose row contains the viewport's vertical centre — the page the user
    /// is actually looking at (the range's lowerBound can be a one-pixel sliver).
    private func dominantVisiblePage(_ rect: CGRect, colW: CGFloat, in range: ClosedRange<Int>) -> Int {
        guard model.pageCount > 0 else { return 0 }
        let midY = rect.midY
        var y: CGFloat = 16
        for i in 0..<model.pageCount {
            let s = model.pageSize(i)
            let ph = s.width > 0 ? colW * s.height / s.width : colW * 1.3
            let rowBottom = y + ph + 24
            if midY <= rowBottom { return i }
            y = rowBottom + 16
        }
        return range.lowerBound
    }

    private func visiblePageRange(_ rect: CGRect, colW: CGFloat) -> ClosedRange<Int> {
        guard model.pageCount > 0 else { return 0...0 }
        var y: CGFloat = 16
        var first = -1, last = 0
        for i in 0..<model.pageCount {
            let s = model.pageSize(i)
            let ph = s.width > 0 ? colW * s.height / s.width : colW * 1.3
            let rowTop = y, rowBottom = y + ph + 24
            if rowBottom >= rect.minY && rowTop <= rect.maxY {
                if first < 0 { first = i }
                last = i
            }
            y = rowBottom + 16
        }
        if first < 0 { return min(max(visiblePage, 0), model.pageCount - 1)...min(max(visiblePage, 0), model.pageCount - 1) }
        return first...last
    }

    private func pageRow(_ i: Int, width: CGFloat) -> some View {
        let size = model.pageSize(i)
        let height = size.width > 0 ? width * size.height / size.width : width * 1.3
        return VStack(spacing: 4) {
            ZStack {
                Rectangle().fill(Color.white).shadow(radius: 3)
                if let img = model.images[i] {
                    PageCanvas(
                        pageIndex: i,
                        image: img,
                        pageSize: size,
                        tool: model.tool,
                        color: model.color,
                        lineWidth: model.lineWidth,
                        blocks: model.blocksByPage[i] ?? [],
                        showBlocks: model.tool == .editText,
                        // Read mode stays a clean reader — no tap-select there, even
                        // though Pan (its tool) is select-capable in Markup.
                        annots: (mode != .read && model.tool.allowsAnnotSelect) ? (model.annotsByPage[i] ?? []) : [],
                        autoSelect: model.autoSelect.flatMap { $0.page == i ? ($0.index, $0.token) : nil },
                        searchHits: model.searchHitsByPage[i] ?? [],
                        currentHit: model.currentMatch?.page == i ? model.currentMatch?.rect : nil,
                        onInk: { visiblePage = i; model.addInk(page: i, points: $0) },
                        onMarkup: { visiblePage = i; model.addMarkup(page: i, rect: $0) },
                        onRect: { visiblePage = i; model.addShape(page: i, rect: $0) },
                        onLine: { a, b, arrow in visiblePage = i; model.addLine(page: i, from: a, to: b, arrow: arrow) },
                        onPolygon: { visiblePage = i; model.addPolygon(page: i, points: $0, cloud: false) },
                        onErase: { visiblePage = i; model.erase(page: i, rect: $0) },
                        onWhiteout: { visiblePage = i; model.addWhiteout(page: i, rect: $0) },
                        onText: { p in
                            visiblePage = i; pendingPage = i; pendingPoint = p
                            switch model.tool {
                            case .stamp: stampPrompt = true
                            case .sign:  signPrompt = true
                            case .image: showPlaceImagePicker = true
                            case .note:  pendingText = ""; notePrompt = true
                            default:     pendingText = ""; textPrompt = true
                            }
                        },
                        onEditBlock: { block, text, familyID, size, bold, italic, color, align, newRect in
                            visiblePage = i
                            model.editBlock(page: i, block: block, newText: text,
                                            familyID: familyID, fontSize: size,
                                            bold: bold, italic: italic,
                                            color: Color(color), alignment: align, newRect: newRect)
                        },
                        onReplaceImage: { rect in
                            visiblePage = i
                            replaceTarget = ImageTarget(page: i, rect: rect)
                            showSourceChoice = true
                        },
                        onResizeImage: { oldRect, newRect in
                            visiblePage = i
                            if let snap = cropRendered(model.images[i], pageRect: oldRect,
                                                       pageSize: model.pageSize(i)) {
                                model.replaceImage(page: i, rect: newRect, image: snap)
                            }
                        },
                        onSelectAnnot: { idx in
                            model.selectedAnnotRef = idx.map { AnnotRef(page: i, index: $0) }
                            model.autoSelect = nil   // any selection event consumes the pending auto-select
                        },
                        onMoveAnnot: { idx, delta in visiblePage = i; model.moveAnnot(page: i, index: idx, by: delta) },
                        onResizeAnnot: { idx, rect in visiblePage = i; model.resizeAnnot(page: i, index: idx, to: rect) },
                        onDeleteAnnot: { idx in visiblePage = i; model.deleteAnnot(page: i, index: idx) },
                        onEditTextAnnot: { idx in
                            visiblePage = i
                            editTextTarget = AnnotRef(page: i, index: idx)
                            editTextValue = model.annotText(page: i, index: idx)
                            editTextPrompt = true
                        },
                        onEditingChanged: { on in
                            editing = on
                            editingPage = on ? i : nil
                            model.editingPage = on ? i : nil
                        }
                    )
                } else {
                    ProgressView()
                }
            }
            .frame(width: width, height: height)
            Text("Page \(i + 1)").font(.app(11)).foregroundStyle(.secondary)
        }
    }

    // MARK: - Bottom tool palette

    private var toolbar: some View {
        VStack(spacing: 10) {
            if !model.status.isEmpty {
                Text(model.status)
                    .font(.app(11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
            }

            // Category chips + just the selected category's tools — discoverable, no
            // blind horizontal scroll. Hidden while focused on one add action.
            if !markupFocus {
                categoryChips
                toolRow(for: toolCat)
            }

            // Colour / width — sets the tool colour normally, OR restyles the selected
            // annotation when one is tapped. Kept (slim) while focused on a colour tool.
            if !markupFocus || model.tool.usesColor || model.selectedAnnotRef != nil {
                if model.selectedAnnotRef != nil {
                    HStack(spacing: 5) {
                        PhIcon(PH.palette, size: 12)
                        Text("Restyling selection — pick a colour or width")
                            .font(.app(11, weight: .semibold))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(accent).padding(.horizontal, 16)
                }
                HStack(spacing: 7) {
                    ForEach(palette, id: \.self) { c in
                        Circle().fill(c).frame(width: 22, height: 22)
                            .overlay(Circle().stroke(Color.primary, lineWidth: model.color == c ? 2 : 0))
                            .onTapGesture { model.color = c }
                    }
                    NativeColorPicker(color: $model.color, glyph: PH.palette, size: 22)
                        .frame(width: 30, height: 30)
                    Spacer(minLength: 6)
                    PhIcon(PH.draw, size: 16).foregroundStyle(.secondary)
                    // Restyle commits once on slider RELEASE — per-tick commits would
                    // flood the undo journal with dozens of "Restyle" steps per drag.
                    Slider(value: $model.lineWidth, in: 1...12,
                           onEditingChanged: { editing in if !editing { restyleIfSelected(applyWidth: true) } })
                        .frame(width: 92)
                }
                .padding(.horizontal, 16)
            }

            // Focused add: a prominent Done finishes the current thing → back to tools.
            if markupFocus {
                Button { finishAdd() } label: {
                    HStack(spacing: 6) { PhIcon(PH.check, size: 15); Text("Done").font(.app(16, weight: .bold)) }
                        .foregroundStyle(.white).frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(acRed, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain).padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
        .tourAnchor("tools")
        .onChange(of: model.color) { _ in restyleIfSelected() }
    }

    /// Applies the current colour (and, from the slider, width/text size) to the
    /// selected annotation. Colour taps keep the current width so picking a colour
    /// never silently bumps a stroke or jumps a text annotation's font size.
    private func restyleIfSelected(applyWidth: Bool = false) {
        if let s = model.selectedAnnotRef {
            model.restyleAnnot(page: s.page, index: s.index, applyWidth: applyWidth)
        }
    }

    /// Category selector chips (Markup · Draw · Shapes · Insert · Redact).
    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ToolCat.allCases) { cat in
                    let on = toolCat == cat
                    Button { withAnimation(.easeInOut(duration: 0.18)) { toolCat = cat } } label: {
                        HStack(spacing: 5) {
                            PhIcon(cat.glyph, size: 13)
                            Text(cat.rawValue).font(.app(12, weight: on ? .bold : .medium))
                        }
                        .padding(.horizontal, 11).padding(.vertical, 7)
                        .background(on ? accent.opacity(0.14) : Color(.tertiarySystemFill), in: Capsule())
                        .foregroundStyle(on ? accent : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    /// The selected category's tools, centred (each category fits without scrolling).
    private func toolRow(for cat: ToolCat) -> some View {
        HStack(spacing: 2) {
            Spacer(minLength: 0)
            ForEach(cat.tools) { t in toolButton(t, width: 64) }
            Spacer(minLength: 0)
        }
        .frame(height: 54).padding(.horizontal, 10)
    }

    private func toolButton(_ t: EditTool, width: CGFloat) -> some View {
        let on = model.tool == t
        // Tapping the active tool toggles it OFF (back to Pan) so one-finger
        // scrolling/page-turning works again without hunting for Done.
        return Button { model.tool = on ? .pan : t } label: {
            VStack(spacing: 5) {
                PhIcon(t.phGlyph, size: 20)
                Text(t.rawValue)
                    .font(.app(10, weight: on ? .semibold : .regular))
                    .lineLimit(1)                 // never wrap "Highlight"/"Squiggly"
                    .minimumScaleFactor(0.85)
            }
            .frame(width: width, height: 52)      // adaptive cell → icon+label centred
            .background(on ? accent.opacity(0.12) : Color.clear)
            .foregroundStyle(on ? accent : Color.primary)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private func attemptBack() {
        if model.hasUnsavedChanges { showBackPrompt = true } else { dismiss() }
    }

    private func save() {
        guard gate() else { showPaywall = true; return }   // out of free tries → paywall over the editor
        model.save { ok, url in
            if ok, let url { shareURL = url; showShare = true }
        }
    }

    /// Top-left point that roughly centres a placed signature/image on `page`.
    private func placeCenter(_ page: Int) -> CGPoint {
        let s = model.pageSize(page)
        return CGPoint(x: max(12, s.width / 2 - 100), y: max(12, s.height / 2 - 50))
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// Which image (page + rect) the user chose to replace.
struct ImageTarget: Identifiable {
    let id = UUID()
    let page: Int
    let rect: CGRect
}

/// Crops the rendered page image to a page-point rect (used to re-place an image
/// at a new size when the user drags its resize handles).
func cropRendered(_ rendered: UIImage?, pageRect: CGRect, pageSize: CGSize) -> UIImage? {
    guard let rendered, let cg = rendered.cgImage, pageSize.width > 0, pageSize.height > 0 else { return nil }
    let sx = CGFloat(cg.width) / pageSize.width
    let sy = CGFloat(cg.height) / pageSize.height
    let px = CGRect(x: pageRect.minX * sx, y: pageRect.minY * sy,
                    width: pageRect.width * sx, height: pageRect.height * sy)
        .integral.intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
    guard !px.isNull, px.width >= 1, px.height >= 1, let sub = cg.cropping(to: px) else { return nil }
    return UIImage(cgImage: sub)
}

/// Camera / Photos picker with the system crop UI (`allowsEditing`).
struct ImagePicker: UIViewControllerRepresentable {
    let source: UIImagePickerController.SourceType
    let onPick: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = source
        p.allowsEditing = true            // built-in square cropper
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onPick: (UIImage?) -> Void
        init(onPick: @escaping (UIImage?) -> Void) { self.onPick = onPick }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let img = (info[.editedImage] as? UIImage) ?? (info[.originalImage] as? UIImage)
            picker.dismiss(animated: true) { self.onPick(img) }
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            picker.dismiss(animated: true) { self.onPick(nil) }
        }
    }
}
