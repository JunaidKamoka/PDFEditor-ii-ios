# PDF Editor — Full Toolset Build Plan

Goal: turn the app into a complete, iLovePDF/Acrobat-class PDF toolbox by surfacing
**every practical MuPDF 1.28 capability** as a user-facing tool.

Architecture recap (what we build on):
- **Bridge** `MuPDFBridge.m/.h` (Obj-C over libmupdf) — add new operations here.
- **EditorModel.swift** — async wrappers on the `work` queue + `@Published` state.
- **SwiftUI** — `RootView` (Home/Files/Tools tabs), `EditorView`, `PageCanvas`.
- **LibraryModel** — Documents-dir file store.

Cross-cutting principle: most tools are **file in → operation → file out**. Build one
reusable pipeline (Phase 0) so each tool is small.

Legend: 🔧 bridge · 🧩 model · 🖼️ UI · ✅ verify

---

## Phase 0 — Tool framework & infrastructure (foundation)
Do this first; every later phase plugs into it.

1. 🖼️ **Tools hub redesign**: replace the placeholder `ToolsScreen` with a categorized
   grid (Organize / Convert / Optimize / Security / Edit / Create). Each tile = a `Tool`
   with id, Phosphor glyph, tint, category, and a builder for its flow.
2. 🧩 **`ToolJob` engine**: a generic async runner — picks input file(s), runs an op on the
   `work` queue, writes output to a temp/Documents URL, returns a result.
3. 🖼️ **Progress + result screen**: spinner → success card with Preview / Save to Files /
   Share / Open in Editor. One screen reused by all tools.
4. 🧩 **Multi-file picker** (`fileImporter` allowsMultipleSelection) + **page-range parser**
   (e.g. "1-3,5,8-").
5. 🔧 **Doc helpers**: open without journal for one-shot ops; save with options
   (`pdf_save_document` w/ garbage, deflate, linearize flags).
6. ✅ Smoke-test the pipeline with a no-op "copy" tool.

Effort: M. Unlocks everything.

---

## Phase 1 — Organize pages (highest value, pure MuPDF)
MuPDF: `pdf_insert_page`, `pdf_delete_page(_range)`, `pdf_graft_page`/`pdf_graft_object`,
page rotation via `/Rotate`, `pdf_lookup_page_obj`, `pdf_set_page_box`.

Tools:
1. **Merge PDFs** — pick N files → graft all pages into one. 🔧🧩🖼️✅
2. **Split PDF** — by range(s) or "every N pages" → multiple outputs (zip or library). 🔧🧩🖼️
3. **Reorder / organize** — thumbnail grid, drag to reorder, delete, rotate per page. 🖼️ big.
4. **Rotate pages** — 90/180/270, all or selected. 🔧
5. **Delete pages** — by range. 🔧
6. **Extract pages** — selected pages → new PDF. 🔧
7. **Insert blank page / insert another PDF at position**. 🔧
8. **Reverse / N-up (2/4 pages per sheet)** via grafting + transforms. 🔧 (stretch)

Effort: L (thumbnail organizer is the big piece). Ship merge/rotate/delete/extract first.

---

## Phase 2 — Convert & export (document writers)
MuPDF: `fz_new_document_writer` (pdf, svg, cbz, html, xhtml, **docx, odt**, png, ppm, pnm,
pcl, pclm, pwg, ps, text), `fz_new_pixmap_from_page`, `fz_write_pixmap_as_png/jpeg`,
image codecs for import.

Tools:
1. **PDF → Images** (PNG/JPEG, per page, choose DPI). 🔧🧩🖼️✅
2. **Images → PDF** (pick photos, order, page size/fit). 🔧
3. **PDF → Word (DOCX)** / **ODT**. 🔧 (writer exists; verify fidelity)
4. **PDF → HTML / Text**. 🔧
5. **PDF → long image / CBZ**. 🔧
6. (Import side) **Office/EPUB/HTML/CBZ → open & save as PDF** via the reflow/html engine. 🔧

Effort: M. DOCX/HTML are near-free (writers built in).

---

## Phase 3 — Optimize / compress
MuPDF: `pdf_clean_file` (garbage collect, dedup, linearize), `pdf_rewrite_images`
(recompress/downsample), `pdf_subset_fonts`, save with deflate.

Tools:
1. **Compress PDF** — presets (Low/Med/High): downsample images, JPEG re-encode, subset
   fonts, garbage-collect, deflate. Show before/after size. 🔧🧩🖼️✅
2. **Repair / sanitize** — `pdf_clean_file` to fix broken PDFs. 🔧
3. **Linearize ("fast web view")**. 🔧
4. **Grayscale PDF** — `pdf_recolor_page` RGB→Gray (also a size win). 🔧

Effort: M.

---

## Phase 4 — Security
MuPDF: open with password, `pdf_document_permissions`, save with encryption
(`PDF_ENCRYPT_AES_256/128`, RC4), set owner/user passwords + permission bits.

Tools:
1. **Protect PDF** — set password + permissions, AES-256 on save. 🔧🧩🖼️✅
2. **Unlock PDF** — supply password → save decrypted (`PDF_ENCRYPT_NONE`). 🔧
3. **Permissions viewer** — show what a PDF allows. 🔧
4. Editor: prompt for password automatically when opening encrypted files. 🧩🖼️

Effort: S–M. (Respect the safety rule: the *user* types passwords; we never auto-enter
credentials into third-party fields — here it's our own dialog, which is fine.)

---

## Phase 5 — Forms & Sign
MuPDF: `pdf_form`, widget types (Text/CheckBox/Radio/Button/Combo/List/Signature),
`pdf_field_*`, JavaScript engine, `pdf_bake_document` (flatten), PKCS#7 signing/verify.

Tools:
1. **Fill forms** — detect widgets, render native inputs over them, write values. 🔧🧩🖼️ big.
2. **Sign / Fill & Sign** — draw/type/scan a signature → place as image annotation
   (already feasible with current image-place pipeline). 🔧🖼️
3. **Digital signature (PKCS#7)** — cert-based sign + verify (advanced). 🔧
4. **Flatten** — bake form fields & annotations into static content. 🔧

Effort: L (interactive forms). Fill & Sign (signature image) is quick and high-value.

---

## Phase 6 — OCR (scanned → searchable / editable)
MuPDF: `fz_new_ocr_device` (Tesseract), `fz_new_pdfocr_writer`, language data files.

Tools:
1. **OCR PDF** — run OCR, produce a searchable PDF (invisible text layer). 🔧🧩🖼️✅
2. **Scan to PDF** — camera capture (multi-page) + deskew + OCR. 🔧🖼️
3. Feeds **text extraction / search / copy** for scanned docs.

Effort: L (bundle Tesseract + language data; build flags). Big differentiator.

---

## Phase 7 — Annotate & edit (extend the editor)
Already have: highlight/underline/strike/draw/box/note/erase, text edit, image
replace/resize/delete, undo/redo. Add:

1. **More annotations**: line/arrow, circle, polygon, callout, stamp, watermark. 🔧🖼️
2. **Watermark tool** (text or image, opacity, tiling, all pages). 🔧
3. **Page numbers / Bates numbering / headers-footers**. 🔧
4. **Sticky notes & comments list**. 🖼️
5. **Whiteout / shapes palette**, opacity & stroke controls.

Effort: M, incremental on existing annotation code.

---

## Phase 8 — Create / generate
MuPDF: Story API (HTML/CSS → PDF), blank doc creation, draw APIs.

Tools:
1. **Blank PDF** (already have) + page-size presets (A4/Letter/Legal). 🧩🖼️
2. **Scan to PDF** (shared with Phase 6).
3. **Create from template / text → PDF** via Story API. 🔧 (stretch)

Effort: S–M.

---

## Phase 9 — Imaging & extras
MuPDF: barcode encode/decode, deskew, image extraction.

Tools:
1. **Extract images** from a PDF → photo library. 🔧
2. **Extract text** → .txt / clipboard. 🔧 (have textOfPage already)
3. **QR / Barcode generator** → place into PDF; **scanner/decoder** from camera. 🔧
4. **Deskew scanned pages** (`fz_deskew_pixmap`). 🔧
5. **Crop pages** (set CropBox) — interactive crop UI. 🔧🖼️

Effort: M.

---

## Phase 10 — Polish, performance, distribution
1. Batch mode (apply a tool to many files), recents/favorites for tools.
2. Memory: stream large outputs, cap concurrent renders (already partly done).
3. iPad layout, drag-and-drop, Files app integration, share-extension ("Open in").
4. Error states, empty states, localization, accessibility.
5. **Licensing**: AGPL vs. Artifex commercial license decision before App Store.
6. App icon set, screenshots, App Store metadata.

Effort: M (ongoing).

---

## Suggested build order (fastest value → hardest)
1. Phase 0 (framework)  →  2. Phase 1 merge/rotate/delete/extract  →
3. Phase 2 PDF→images / images→PDF  →  4. Phase 3 compress  →
5. Phase 4 protect/unlock  →  6. Phase 7 watermark + page numbers + Fill & Sign  →
7. Phase 2 DOCX/HTML  →  8. Phase 1 thumbnail organizer  →  9. Phase 9 extract/crop  →
10. Phase 5 forms  →  11. Phase 6 OCR  →  12. Phase 8 Story  →  13. Phase 10 polish.

Each tool follows the same recipe: **🔧 add bridge op → 🧩 model wrapper → 🖼️ Tools tile +
flow → ✅ test on simulator/device**.
