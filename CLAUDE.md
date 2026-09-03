# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A SwiftUI iOS PDF editor (plus a watchOS companion) built on **MuPDF 1.28** (`libmupdf`, C/C++)
rather than PDFKit. Because it drives MuPDF directly it can do content-level work PDFKit can't:
real text replacement inside page content, redaction, OCR, compression, format conversion,
PKCS#7 signing, and form filling.

## First-time setup (a fresh clone does NOT build)

`mupdf/`, `Vendor/MuPDF.xcframework/`, `build/` and the generated `PDFEditor.xcodeproj/` are all
gitignored. Before the first build:

```bash
git clone --recursive https://github.com/ArtifexSoftware/mupdf.git   # v1.28.0, 18 thirdparty submodules
./build-ios.sh          # simulator slice  → mupdf/build/ios-sim-arm64/libmupdf*.a
./build-ios-device.sh   # device slice     → mupdf/build/ios-arm64/libmupdf*.a
./release.sh            # also assembles Vendor/MuPDF.xcframework from both slices
xcodegen generate       # PDFEditor.xcodeproj from project.yml
```

`Vendor/OpenSSL.xcframework` + `Vendor/openssl-include` **are** committed (no build script exists
for them) — libcrypto backs PKCS#7 signing. `Vendor/openssl-build/` is an ignored intermediate tree.

## Commands

```bash
xcodegen generate                       # REQUIRED after editing project.yml or adding/removing files
xcodebuild -project PDFEditor.xcodeproj -scheme PDFEditor \
  -destination 'platform=iOS Simulator,name=iPhone 16' build
./release.sh                            # dev .ipa   → dist/export/
./release.sh appstore                   # App Store .ipa → dist/export/
```

There is **no test target and no XCTest anywhere** — verification is building and running on the
simulator/device. Don't claim a change is tested; say it compiles and describe what you exercised.

### Debug launch arguments

`#if DEBUG` hooks that jump straight to a screen (used for screenshots and manual QA):

| Flag | Effect |
|---|---|
| `-tourDemo` | boot into the editor on the sample PDF (exercises the spotlight walkthrough) |
| `-onboard N` | jump to onboarding stage N |
| `-freeuser` | exercise the real free-user flows — debug builds are otherwise fully unlocked |
| `-editBar`, `-translate`, `-settings`, `-files`, `-toolsRead`, `-batch` | open that screen directly |

## Architecture

Four layers, bottom-up. Most work lands in one of them; know which before editing.

**1. `PDFEditor/Bridge/MuPDFBridge.{h,m}` (~3.5k lines) — the only place that touches MuPDF.**
Two distinct APIs live here:
- *instance* methods on `MuDocument` — an open, mutable editing session (render, annotate,
  replace text/images, undo/redo, save);
- *class* methods — stateless file-in → file-out operations (merge, compress, OCR, convert, …).

Two invariants that everything above depends on:
- **Coordinate space is top-left page points** (natural UIKit space, 1 unit = 1 PDF point,
  unscaled). The bridge does the Y flip into PDF user space internally. **Never flip in Swift.**
- **Concurrency**: each `MuDocument` owns one `fz_context` created *without* locking callbacks,
  plus a recursive lock every public method takes. Inside `fz_try`/`fz_catch` use only plain C
  locals — no ARC-managed objects, because `setjmp`/`longjmp` and ARC don't mix.

**2a. `EditorModel.swift` — the stateful editing session.** `@MainActor` `ObservableObject`
wrapping one `MuDocument`; all bridge calls hop to a private `mupdf.worker` queue and publish back
on main. Owns the page-image cache, visible-range render scheduling, the active `EditTool`, and
undo/redo (backed by MuPDF's PDF *journal*, enabled on open — it covers content edits, not just
annotations). Text editing is a split: CoreText lays out the wrapped lines in Swift, and
`replaceBlockOnPage:` redacts the old block and draws the supplied `MuLineSpec` positions as real
page content.

**2b. `ToolService.swift` — the stateless tool layer.** A flat `enum` of `static func`s, one per
tool, each wrapping a bridge class method: run on the `pdf.tools` queue, write to a fresh temp
URL, call back on main with `Result<URL, Error>`. Also home to `parseRange` ("1-3,5,8-" → 0-based
indices). No shared state, so tools compose freely.

**3. SwiftUI shell.** `RootView.swift` holds `AppShell` (the `@MainActor` observable owning the
Home/Files/Tools tab plus every full-screen flow and popup), the StoreKit 2 `Store`, and the
paywall. `ToolsView.swift` is the tool registry — `ToolKind` + `ToolMeta` (category, subtitle,
search keywords) + a shared `ToolRunnerView` (options → run → `ResultView`). `EditorView` /
`PageCanvas` are the document editor. `LibraryModel` lists the app's Documents directory (files
live there so they're writable in place) and seeds the bundled sample once.

**4. watchOS companion (`PDFEditorWatch/`).** Does **not** link MuPDF (the xcframework is iOS-only).
It sends quick-tool requests to the phone over WatchConnectivity; the wire contract is
`Shared/WatchShared.swift` (`WatchAction`, `WatchKey`), which must stay dependency-free so it
compiles for both platforms. `WatchBridge.swift` is the phone side.

### Adding a tool

The recipe, in order: bridge class method in `MuPDFBridge.{h,m}` → `static func` in
`ToolService.swift` → `ToolKind` case + `ToolMeta` entry + `ToolRunnerView` options/run branches in
`ToolsView.swift`. `PLAN.md` is the phased roadmap of remaining MuPDF capabilities to surface, with
the relevant MuPDF API named for each.

## Conventions

- **`project.yml` is the source of truth.** `PDFEditor.xcodeproj` is generated and gitignored; never
  hand-edit it. Signing lives in `project.yml` so it survives regeneration. `DEVELOPMENT_TEAM` is
  `PXNR8Z3MT6` — do not change it (the file carries an explicit warning; `GT86XBS8ZG` is a
  different person). New source files under the listed `sources` paths are picked up automatically,
  but `Resources/Fonts` is an **explicit file list** — adding a font requires `xcodegen generate`.
- **Fonts (see `FONTS.md`).** Onest is the only UI typeface. Always `Font.app(_:weight:)` in SwiftUI
  or `AppFont`/`AppTheme` for UIKit chrome (all in `Icons.swift`). Never `.font(.system(...))` for
  text — `.system(size:)` is allowed only to size SF Symbols. Never hard-code `"Onest-…"` strings.
  `FontCatalog.swift` is a *different* thing: PDF **content** fonts the user applies to document
  text, embedded into the output. Watermark/page-number/form previews use `.system()` deliberately,
  to mirror the saved PDF.
- **Icons** come from the bundled **Hugeicons** set via the `PH` enum in `Icons.swift`, not SF
  Symbols. (Several code comments still call them "Phosphor" — that naming is stale; `PH` resolves
  to assets under the `Hugeicons/` namespace.)
- **MuPDF rebuilds must clean the slice.** Both build scripts `rm -rf` the output dir first: changing
  `USE_TESSERACT`/`USE_LEPTONICA` does not invalidate existing `.o` files, so an incremental build
  would silently bake `OCR_DISABLED` back in.
- Optional capabilities are probed at runtime, not assumed: `MuDocument.ocrAvailable()` (needs the
  Tesseract slices + bundled `Resources/tessdata/eng.traineddata`) and
  `MuDocument.signingAvailable()` (needs libcrypto + `Resources/signer.p12`).
- Premium is gated through `Store` (StoreKit 2) and `AppShell.gateTool()` / `gateEdit()`;
  `editSessionPaid` marks a document reached through an already-paid action so editing it stays free.

## Gotchas

- **`DISTRIBUTION.md` is stale** on the facts `project.yml` now owns: it says bundle `pdf.editor.ai`,
  team `GT86XBS8ZG`, min iOS 16.0. Current truth is `pdf.editor.ai.tool`, team `PXNR8Z3MT6`,
  min iOS 15.0 (watchOS 9.0). Its release/TestFlight steps are still accurate.
- **Licensing**: MuPDF is AGPL or commercial (Artifex). Closed-source App Store distribution needs a
  commercial license. Bundled PDF content fonts are Apache-2.0 / OFL-1.1 and safe to ship.
- `onboarding-preview/` is a set of static HTML mockups with a throwaway `server.py`; its hardcoded
  `DIR` points at an older `PDFEditor/` checkout path and needs fixing before it will serve.
