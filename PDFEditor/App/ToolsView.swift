//
//  ToolsView.swift
//  The Tools tab — a categorized grid of file-level PDF tools. Each tool: pick
//  input file(s) → set options → run (MuPDF) → Open / Share the result.
//

import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

// MARK: - Tool model

enum ToolKind { case merge, split, rotate, delete, extract,
                     compress, convert, imagesToPdf, extractText, protectPDF, unlockPDF,
                     watermark, pageNumbers, ocr, fillSign, organize, crop, extractImages,
                     grayscale, linearize, repair, flatten, deskew, permissions,
                     nUp, insert, scanToPdf, textToPdf, makeBarcode, scanBarcode, fillForm, sign,
                     metadata, redact, bookmarks, links, attachments, stripJS, pageLabels, batch,
                     pptToPdf, viewer }

enum ToolInputType { case pdfSingle, pdfMulti, images }

struct PDFTool: Identifiable {
    let id = UUID()
    let title: String
    let glyph: String
    let tint: Color
    let kind: ToolKind
    var convertFormat: ConvertFormat? = nil   // for .convert cards
    var inputType: ToolInputType {
        switch kind {
        case .merge:       return .pdfMulti
        case .imagesToPdf: return .images
        default:           return .pdfSingle
        }
    }
    var needsPageSelect: Bool { kind == .delete || kind == .extract || kind == .rotate || kind == .split }
}

struct ToolGroup: Identifiable {
    let id = UUID()
    let title: String
    let tools: [PDFTool]
}

// MARK: - Categories + per-tool metadata (description + search keywords)

/// Top filter tabs, Acrobat-style.
enum ToolCategory: String, CaseIterable, Identifiable {
    case organize = "Organize"
    case edit     = "Edit"
    case convert  = "Convert"
    case read     = "Read"
    case create   = "Create"
    case secure   = "Secure"
    case optimize = "Optimize"
    var id: String { rawValue }
}

struct ToolMeta { let subtitle: String; let category: ToolCategory; let keywords: String }
private func tm(_ s: String, _ c: ToolCategory, _ k: String = "") -> ToolMeta {
    ToolMeta(subtitle: s, category: c, keywords: k)
}

/// Keyed by the tool's title (titles are unique). Drives the card description,
/// which category tab a tool belongs to, and the extra synonyms that search matches.
let toolMeta: [String: ToolMeta] = [
    // Organize
    "Organize Pages":  tm("Reorder, rotate, and delete pages", .organize, "rearrange move sort thumbnails manage"),
    "Merge PDF":       tm("Combine several PDFs into one file", .organize, "combine join append concatenate"),
    "Split PDF":       tm("Break one PDF into multiple files", .organize, "divide separate burst"),
    "Rotate Pages":    tm("Turn pages to the correct angle", .organize, "turn orientation landscape portrait spin"),
    "Delete Pages":    tm("Remove pages you don't need", .organize, "remove erase trim"),
    "Extract Pages":   tm("Save selected pages as a new PDF", .organize, "copy pull keep"),
    "Crop Pages":      tm("Trim margins and set the page area", .organize, "trim margins cut cropbox"),
    "Insert Pages":    tm("Add pages from a file or blank", .organize, "add blank combine"),
    "N-up (2/4)":      tm("Put 2 or 4 pages on one sheet", .organize, "multiple per sheet booklet imposition"),
    "Batch Process":   tm("Run one tool across many PDFs", .organize, "bulk multiple automate"),
    // Edit
    "Edit Metadata":   tm("Set title, author, and keywords", .edit, "properties info document"),
    "Bookmarks":       tm("Browse the table of contents", .edit, "toc outline navigation contents"),
    "Attachments":     tm("Add or extract embedded files", .edit, "embed attach files"),
    "Links":           tm("Review or remove hyperlinks", .edit, "url hyperlink web"),
    "Page Labels":     tm("Number pages i, ii, 1, 2, A, B…", .edit, "roman numbering label prefix"),
    "Fill Form":       tm("Fill in interactive form fields", .edit, "acroform fields checkbox input"),
    "Fill & Sign":     tm("Complete a form and add your signature", .edit, "signature sign esign initials"),
    "Watermark":       tm("Stamp text across every page", .edit, "stamp overlay confidential draft"),
    "Page Numbers":    tm("Add page numbers to the footer", .edit, "footer pagination numbering"),
    // Convert
    "PDF → Word":      tm("Convert a PDF to an editable Word doc", .convert, "docx word export microsoft"),
    "PDF → Images":    tm("Export each page as an image", .convert, "png jpg jpeg picture export"),
    "PDF → Text":      tm("Pull plain text out of a PDF", .convert, "txt plain export"),
    "PDF → HTML":      tm("Turn a PDF into a web page", .convert, "html web export"),
    "PDF → Excel":     tm("Extract tables into a spreadsheet", .convert, "xlsx csv spreadsheet tables export"),
    "PDF → ODT":       tm("Convert to OpenDocument text", .convert, "odt openoffice libreoffice export"),
    "PDF → CBZ":       tm("Make a comic-book archive", .convert, "comic cbz zip export"),
    "PDF → PostScript": tm("Export to PostScript for printing", .convert, "ps print export"),
    // Read
    "Document Viewer": tm("Open & preview any document", .read, "viewer preview open read view epub xps cbz comic image docx office word excel powerpoint mobi txt"),
    "Extract Text":    tm("Copy all text from the document", .read, "select copy content"),
    "Extract Images":  tm("Pull out every embedded image", .read, "save pictures photos"),
    "OCR — Make Searchable": tm("Recognize text in scans to search & copy", .read, "ocr recognition searchable scanned tesseract"),
    "Scan Barcode":    tm("Read a QR code or barcode", .read, "qr code scan camera read"),
    "Permissions":     tm("Check what the PDF allows", .read, "rights restrictions security"),
    // Create
    "Scan to PDF":     tm("Scan documents with the camera", .create, "camera scanner capture"),
    "Images → PDF":    tm("Combine photos into a PDF", .create, "jpg png photos pictures"),
    "Text → PDF":      tm("Type or paste text into a new PDF", .create, "note write compose"),
    "PowerPoint → PDF": tm("Convert a .pptx slideshow to PDF", .create, "powerpoint pptx slides presentation office docx xlsx word excel"),
    "Make QR / Barcode": tm("Generate a QR code or barcode", .create, "qr code generate"),
    // Secure
    "Protect PDF":     tm("Encrypt the file with a password", .secure, "password encrypt lock"),
    "Unlock PDF":      tm("Remove a known password", .secure, "decrypt remove password"),
    "Redact":          tm("Permanently black out sensitive text", .secure, "hide censor blackout"),
    "Remove Scripts":  tm("Strip embedded JavaScript", .secure, "javascript js sanitize clean"),
    "Digital Signature": tm("Sign with a certificate (PKCS#7)", .secure, "certificate pkcs7 esign verify"),
    // Optimize
    "Compress PDF":    tm("Shrink the file size", .optimize, "reduce smaller size downsize"),
    "Grayscale":       tm("Convert colors to gray", .optimize, "black white monochrome"),
    "Repair / Clean":  tm("Fix and clean up a broken PDF", .optimize, "fix corrupt sanitize garbage"),
    "Optimize for Web": tm("Linearize for fast online viewing", .optimize, "linearize fast web stream"),
    "Deskew Scan":     tm("Straighten crooked scans", .optimize, "straighten skew align scan"),
    "Flatten":         tm("Bake annotations into the page", .optimize, "merge annotations forms"),
]

let toolGroups: [ToolGroup] = [
    ToolGroup(title: "Batch", tools: [
        PDFTool(title: "Batch Process",  glyph: PH.copy,     tint: .red,     kind: .batch),
    ]),
    ToolGroup(title: "Organize pages", tools: [
        PDFTool(title: "Organize Pages", glyph: PH.grid,      tint: .indigo, kind: .organize),
        PDFTool(title: "Merge PDF",     glyph: PH.filePlus,   tint: .blue,   kind: .merge),
        PDFTool(title: "Split PDF",     glyph: PH.columns,    tint: .teal,   kind: .split),
        PDFTool(title: "Rotate Pages",  glyph: PH.redo,       tint: .orange, kind: .rotate),
        PDFTool(title: "Delete Pages",  glyph: PH.trash,      tint: .red,    kind: .delete),
        PDFTool(title: "Extract Pages", glyph: PH.fileDown,   tint: .purple, kind: .extract),
        PDFTool(title: "Crop Pages",    glyph: PH.selection,  tint: .mint,   kind: .crop),
        PDFTool(title: "Insert Pages",  glyph: PH.filePlus,   tint: .cyan,   kind: .insert),
        PDFTool(title: "N-up (2/4)",    glyph: PH.grid,       tint: .brown,  kind: .nUp),
    ]),
    ToolGroup(title: "Convert from PDF", tools: [
        PDFTool(title: "PDF → Word",    glyph: PH.fileText,  tint: .blue,    kind: .convert, convertFormat: .word),
        PDFTool(title: "PDF → Images",  glyph: PH.picture,   tint: .teal,    kind: .convert, convertFormat: .images),
        PDFTool(title: "PDF → Text",    glyph: PH.textT,     tint: .gray,    kind: .convert, convertFormat: .text),
        PDFTool(title: "PDF → HTML",    glyph: PH.globe,     tint: .orange,  kind: .convert, convertFormat: .html),
        PDFTool(title: "PDF → Excel",   glyph: PH.table,     tint: .green,   kind: .convert, convertFormat: .csv),
        PDFTool(title: "PDF → ODT",     glyph: PH.fileText,  tint: .indigo,  kind: .convert, convertFormat: .odt),
        PDFTool(title: "PDF → CBZ",     glyph: PH.picture,   tint: .pink,    kind: .convert, convertFormat: .cbz),
        PDFTool(title: "PDF → PostScript", glyph: PH.printer, tint: .red,    kind: .convert, convertFormat: .postscript),
    ]),
    ToolGroup(title: "Convert to PDF", tools: [
        PDFTool(title: "Scan to PDF",   glyph: PH.camera,    tint: .red,     kind: .scanToPdf),
        PDFTool(title: "Images → PDF",  glyph: PH.picture,   tint: .pink,    kind: .imagesToPdf),
        PDFTool(title: "Text → PDF",    glyph: PH.textT,     tint: .indigo,  kind: .textToPdf),
        PDFTool(title: "PowerPoint → PDF", glyph: PH.layers, tint: .orange,  kind: .pptToPdf),
    ]),
    ToolGroup(title: "Document", tools: [
        PDFTool(title: "Edit Metadata", glyph: PH.gear,      tint: .blue,    kind: .metadata),
        PDFTool(title: "Bookmarks",     glyph: PH.bookmark,  tint: .orange,  kind: .bookmarks),
        PDFTool(title: "Attachments",   glyph: PH.paperclip, tint: .teal,    kind: .attachments),
        PDFTool(title: "Links",         glyph: PH.link,      tint: .indigo,  kind: .links),
        PDFTool(title: "Page Labels",   glyph: PH.tag,       tint: .pink,    kind: .pageLabels),
    ]),
    ToolGroup(title: "Read & extract", tools: [
        PDFTool(title: "Document Viewer", glyph: PH.eye,     tint: .indigo,  kind: .viewer),
        PDFTool(title: "Extract Text",  glyph: PH.fileText,  tint: .blue,    kind: .extractText),
        PDFTool(title: "Extract Images", glyph: PH.picture,  tint: .teal,    kind: .extractImages),
        PDFTool(title: "OCR — Make Searchable", glyph: PH.textT, tint: .red, kind: .ocr),
    ]),
    ToolGroup(title: "QR & Barcode", tools: [
        PDFTool(title: "Make QR / Barcode", glyph: PH.qr,    tint: .indigo,  kind: .makeBarcode),
        PDFTool(title: "Scan Barcode",  glyph: PH.selection, tint: .red,     kind: .scanBarcode),
    ]),
    ToolGroup(title: "Stamp & Sign", tools: [
        PDFTool(title: "Fill Form",     glyph: PH.list,        tint: .blue,   kind: .fillForm),
        PDFTool(title: "Fill & Sign",   glyph: PH.sign,        tint: .pink,   kind: .fillSign),
        PDFTool(title: "Digital Signature", glyph: PH.seal,    tint: .green,  kind: .sign),
        PDFTool(title: "Watermark",     glyph: PH.highlighter, tint: .purple, kind: .watermark),
        PDFTool(title: "Page Numbers",  glyph: PH.hash,        tint: .orange, kind: .pageNumbers),
    ]),
    ToolGroup(title: "Security", tools: [
        PDFTool(title: "Protect PDF",   glyph: PH.lock,        tint: .indigo,  kind: .protectPDF),
        PDFTool(title: "Unlock PDF",    glyph: PH.lockOpen,    tint: .green,   kind: .unlockPDF),
        PDFTool(title: "Redact",        glyph: PH.eraser,      tint: .red,     kind: .redact),
        PDFTool(title: "Remove Scripts", glyph: PH.terminal,   tint: .orange,  kind: .stripJS),
        PDFTool(title: "Permissions",   glyph: PH.shieldCheck, tint: .gray,    kind: .permissions),
    ]),
    ToolGroup(title: "Optimize", tools: [
        PDFTool(title: "Compress PDF",  glyph: PH.compress,  tint: .green,   kind: .compress),
        PDFTool(title: "Grayscale",     glyph: PH.palette,   tint: .gray,    kind: .grayscale),
        PDFTool(title: "Repair / Clean", glyph: PH.sliders,  tint: .orange,  kind: .repair),
        PDFTool(title: "Optimize for Web", glyph: PH.globe,  tint: .blue,    kind: .linearize),
        PDFTool(title: "Deskew Scan",   glyph: PH.selection, tint: .teal,    kind: .deskew),
        PDFTool(title: "Flatten",       glyph: PH.layers,    tint: .purple,  kind: .flatten),
    ]),
]

/// Every tool in one flat list (for the category/search filtered grid).
let allTools: [PDFTool] = toolGroups.flatMap { $0.tools }

extension PDFTool {
    private var meta: ToolMeta { toolMeta[title] ?? tm(title, .organize) }
    var subtitle: String { meta.subtitle }
    var category: ToolCategory { meta.category }
    /// Lower-cased haystack the search field matches against.
    var searchBlob: String {
        "\(title) \(meta.subtitle) \(meta.keywords) \(meta.category.rawValue)".lowercased()
    }
}

private let acrobatRed = Color(red: 0.85, green: 0.13, blue: 0.13)

// MARK: - Tools screen

struct ToolsScreen: View {
    @EnvironmentObject var library: LibraryModel
    @EnvironmentObject var shell: AppShell
    @State private var importing = false
    @State private var importCopyFailed = false
    @State private var pickingImages = false
    @State private var pendingTool: PDFTool?
    @State private var inputs: [URL] = []
    @State private var pickedImages: [UIImage] = []
    @State private var showRunner = false
    @State private var scanning = false
    @State private var texting = false
    @State private var genBarcode = false
    @State private var scanBarcode = false
    @State private var batching = false

    @State private var selectedCategory: ToolCategory? = nil
    @State private var searchText = ""

    private let cardColumns = [GridItem(.flexible(), spacing: 14),
                               GridItem(.flexible(), spacing: 14)]

    private var isFiltering: Bool { selectedCategory != nil || !trimmedQuery.isEmpty }
    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    private var filteredTools: [PDFTool] {
        allTools.filter { t in
            (selectedCategory == nil || t.category == selectedCategory) &&
            (trimmedQuery.isEmpty || t.searchBlob.contains(trimmedQuery))
        }
    }

    /// File types the importer accepts for the pending tool (Office files for the
    /// PowerPoint→PDF tool; PDFs for everything else).
    private var importTypes: [UTType] {
        if pendingTool?.kind == .pptToPdf {
            return ["pptx", "docx", "xlsx"].compactMap { UTType(filenameExtension: $0) }
        }
        if pendingTool?.kind == .viewer {
            // Preview anything MuPDF can render.
            var t: [UTType] = [.pdf, .image, .epub, .plainText, .html, .rtf, .svg]
            // No "cbr": RAR archives need libarchive, which the vendored MuPDF lacks.
            t += ["xps", "oxps", "cbz", "fb2", "mobi", "docx", "pptx", "xlsx"].compactMap { UTType(filenameExtension: $0) }
            return t
        }
        return [.pdf]
    }

    var body: some View {
        NavStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Own large title (like Home / My Files) instead of the system
                    // navigation bar's — that bar reserved an extra empty strip at
                    // the top of the tab.
                    Text("Tools").font(.app(34, weight: .bold))
                        .padding(.horizontal, 16).padding(.top, 8)
                    searchBar
                    categoryTabs
                        .onAppear {
                            #if DEBUG
                            if CommandLine.arguments.contains("-toolsRead") { selectedCategory = .read }
                            if CommandLine.arguments.contains("-batch") {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { batching = true }
                            }
                            #endif
                        }
                    if isFiltering {
                        if filteredTools.isEmpty { emptyResults }
                        else { cardGrid(filteredTools) }
                    } else {
                        ForEach(toolGroups) { group in
                            VStack(alignment: .leading, spacing: 12) {
                                Text(group.title).font(.app(20, weight: .bold))
                                    .padding(.horizontal, 16)
                                cardGrid(group.tools)
                            }
                        }
                    }
                }
                .padding(.top, 4).padding(.bottom, 120)   // clear the floating tab bar + FAB
            }
            .compatScrollDismissesKeyboard()
            .background(Color(.systemBackground))
            .navigationBarHidden(true)
            // Watch handoff: when the watch asks for a specific tool, open its picker.
            // `.task(id:)` fires both on appear (tab just switched in) and on change.
            .task(id: shell.pendingToolID) { consumePendingTool() }
            .fileImporter(isPresented: $importing, allowedContentTypes: importTypes,
                          allowsMultipleSelection: pendingTool?.inputType == .pdfMulti) { result in
                if case .success(let urls) = result, !urls.isEmpty {
                    inputs = urls.compactMap(copyToTemp)
                    if !inputs.isEmpty { shell.consumeFreeUse(); showRunner = true }
                    else { importCopyFailed = true }   // picked but unreadable — say so, spend nothing
                }
            }
            .alert("Couldn't read that file", isPresented: $importCopyFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Make sure the file is downloaded and try again.")
            }
            .sheet(isPresented: $pickingImages) {
                MultiImagePicker { imgs in
                    pickedImages = imgs
                    if !imgs.isEmpty { shell.consumeFreeUse(); showRunner = true }
                }.ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $scanning) {
                ScanToPDFView { file in
                    scanning = false
                    shell.consumeFreeUse()   // a scan was actually completed
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                }
                .environmentObject(library)
            }
            .sheet(isPresented: $texting) {
                TextToPDFView { file in
                    texting = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                }
                .environmentObject(library)
            }
            .sheet(isPresented: $genBarcode) {
                BarcodeGenView { file in
                    genBarcode = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                }
                .environmentObject(library)
            }
            .fullScreenCover(isPresented: $scanBarcode) { BarcodeScanView() }
            .sheet(isPresented: $batching) {
                BatchView { file in
                    batching = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                }
                .environmentObject(library)
            }
            .fullScreenCover(isPresented: $showRunner) {
                if let tool = pendingTool {
                    if tool.kind == .convert, let url = inputs.first {
                        ConverterView(input: url, preset: tool.convertFormat).environmentObject(library)
                    } else if tool.kind == .extractText, let url = inputs.first {
                        TextExtractView(input: url)
                    } else if tool.kind == .ocr, let url = inputs.first {
                        OCRView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }
                        .environmentObject(library)
                    } else if tool.kind == .sign, let url = inputs.first {
                        SignView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }
                        .environmentObject(library)
                    } else if tool.kind == .metadata, let url = inputs.first {
                        MetadataView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }.environmentObject(library)
                    } else if tool.kind == .redact, let url = inputs.first {
                        RedactView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }.environmentObject(library)
                    } else if tool.kind == .bookmarks, let url = inputs.first {
                        BookmarksView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }.environmentObject(library)
                    } else if tool.kind == .links, let url = inputs.first {
                        LinksView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }.environmentObject(library)
                    } else if tool.kind == .attachments, let url = inputs.first {
                        AttachmentsView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }.environmentObject(library)
                    } else if tool.kind == .pageLabels, let url = inputs.first {
                        PageLabelsView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }.environmentObject(library)
                    } else if tool.kind == .fillForm, let url = inputs.first {
                        FormFillView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }
                        .environmentObject(library)
                    } else if tool.kind == .fillSign, let url = inputs.first {
                        FillSignView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }
                        .environmentObject(library)
                    } else if tool.kind == .organize, let url = inputs.first {
                        PageOrganizerView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }
                        .environmentObject(library)
                    } else if tool.kind == .crop, let url = inputs.first {
                        CropView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }
                        .environmentObject(library)
                    } else if tool.kind == .extractImages, let url = inputs.first {
                        ExtractImagesView(input: url)
                    } else if tool.kind == .permissions, let url = inputs.first {
                        PermissionsView(input: url)
                    } else if tool.kind == .insert, let url = inputs.first {
                        InsertView(input: url) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }
                        .environmentObject(library)
                    } else if tool.kind == .imagesToPdf {
                        ImagesToPDFView(images: pickedImages) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }
                        .environmentObject(library)
                    } else if (tool.kind == .protectPDF || tool.kind == .unlockPDF), let url = inputs.first {
                        SecurityView(input: url, mode: tool.kind == .protectPDF ? .protect : .unlock) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }
                        .environmentObject(library)
                    } else if (tool.kind == .watermark || tool.kind == .pageNumbers), let url = inputs.first {
                        StampView(input: url, mode: tool.kind == .watermark ? .watermark : .pageNumbers) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }
                        .environmentObject(library)
                    } else if tool.kind == .viewer, let url = inputs.first {
                        DocumentViewerView(input: url, onOpenInEditor: { u in
                            showRunner = false
                            if let f = library.importFile(from: u) {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(f) }
                            }
                        })
                        .environmentObject(library)
                    } else {
                        ToolRunnerView(tool: tool, inputs: inputs, images: pickedImages) { file in
                            showRunner = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shell.open(file) }
                        }
                        .environmentObject(library)
                    }
                }
            }
        }
    }

    // MARK: subviews

    private var searchBar: some View {
        HStack(spacing: 8) {
            PhIcon(PH.search, size: 16).foregroundStyle(.secondary)
            TextField("Search tools", text: $searchText)
                .font(.app(16)).autocorrectionDisabled().textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    PhIcon(PH.xCircle, size: 17).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    private var categoryTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                tabButton(nil, "All")
                ForEach(ToolCategory.allCases) { c in tabButton(c, c.rawValue) }
            }
            .padding(.horizontal, 16)
        }
    }

    private func tabButton(_ cat: ToolCategory?, _ title: String) -> some View {
        let on = selectedCategory == cat
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) { selectedCategory = cat }
        } label: {
            Text(title)
                .font(.app(13.5, weight: .semibold))
                .foregroundStyle(on ? Color.white : Color.primary)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(on ? AnyShapeStyle(acRed) : AnyShapeStyle(Color(.secondarySystemBackground)), in: Capsule())
                .overlay(Capsule().stroke(on ? Color.clear : Color(.systemGray4).opacity(0.5), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func cardGrid(_ tools: [PDFTool]) -> some View {
        Group {
            if tools.count == 1 {
                wideCard(tools[0])                      // full-width banner (no empty 2nd column)
            } else {
                LazyVGrid(columns: cardColumns, spacing: 14) {
                    ForEach(tools) { tool in
                        Button { start(tool) } label: { ToolCardLarge(tool: tool) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    /// Full-width banner for single-tool groups (avoids the empty 2nd column).
    private func wideCard(_ tool: PDFTool) -> some View {
        Button { start(tool) } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tool.tint.opacity(0.14))
                    PhIcon(tool.glyph, size: 26).foregroundStyle(tool.tint)
                }.frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tool.title).font(.app(16.5, weight: .bold)).foregroundStyle(.primary)
                    Text(tool.subtitle).font(.app(13)).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                PhIcon(PH.caretRight, size: 16).foregroundStyle(.tertiary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color(.systemGray5), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    private var emptyResults: some View {
        VStack(spacing: 10) {
            PhIcon(PH.search, size: 40).foregroundStyle(.secondary)
            Text("No tools found").font(.app(17, weight: .semibold))
            Text("Try a different word, or pick a category above.")
                .font(.app(14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.top, 50).padding(.horizontal, 30)
    }

    /// Opens the tool requested by the Watch (`shell.pendingToolID`), if any.
    private func consumePendingTool() {
        guard let id = shell.pendingToolID else { return }
        shell.pendingToolID = nil
        let kind: ToolKind? = (id == "merge") ? .merge : (id == "compress") ? .compress : nil
        guard let kind, let tool = allTools.first(where: { $0.kind == kind }) else { return }
        // Let the tab transition settle before presenting the importer.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { start(tool) }
    }

    private func start(_ tool: PDFTool) {
        // Check-only gate: the free use is consumed when input actually arrives
        // (file picked / images chosen / scan completed) — cancelling costs nothing.
        guard shell.canUseTool() else { return }
        pendingTool = tool
        inputs = []; pickedImages = []
        if tool.kind == .batch { shell.consumeFreeUse(); batching = true }
        else if tool.kind == .scanToPdf { scanning = true }                       // consumed on scan completion
        else if tool.kind == .textToPdf { shell.consumeFreeUse(); texting = true }
        else if tool.kind == .makeBarcode { shell.consumeFreeUse(); genBarcode = true }
        else if tool.kind == .scanBarcode { shell.consumeFreeUse(); scanBarcode = true }
        else if tool.inputType == .images { pickingImages = true }               // consumed on image pick
        else { importing = true }                                                // consumed on file pick
    }

    private func copyToTemp(_ url: URL) -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("in-\(UUID().uuidString.prefix(6))-\(url.lastPathComponent)")
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: url, to: dest); return dest }
        catch { return nil }
    }
}

/// Large 2-per-row card: tinted icon tile, bold title, description — Acrobat style.
private struct ToolCardLarge: View {
    let tool: PDFTool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tool.tint.opacity(0.14))
                PhIcon(tool.glyph, size: 26).foregroundStyle(tool.tint)
            }
            .frame(width: 54, height: 54)

            VStack(alignment: .leading, spacing: 4) {
                Text(tool.title)
                    .font(.app(16.5, weight: .bold)).foregroundStyle(.primary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Text(tool.subtitle)
                    .font(.app(13)).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 164, alignment: .topLeading)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color(.systemGray5), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
    }
}

// MARK: - Tool runner (options → run → result)

struct ToolRunnerView: View {
    let tool: PDFTool
    let inputs: [URL]
    var images: [UIImage] = []
    let onOpen: (PDFFile) -> Void

    @EnvironmentObject var library: LibraryModel
    @Environment(\.dismiss) private var dismiss

    @State private var pageCount = 0
    @State private var selectedPages: Set<Int> = []
    @State private var everyN = 1
    @State private var degrees = 90
    @State private var compressLevel = 1     // 0 high / 1 recommended / 2 low compression
    @State private var nUpPer = 2            // pages per sheet (2 or 4)
    @State private var imageDPI = 150
    @State private var running = false
    @State private var output: URL?
    @State private var multiOutputs: [URL] = []
    @State private var multiAreImages = false
    @State private var inputBytes = 0
    @State private var errorText: String?
    @State private var shareURL: URL?
    @State private var showShareMulti = false

    private var needsPageSelect: Bool { tool.needsPageSelect }
    private var atOptions: Bool { !running && output == nil && multiOutputs.isEmpty }

    var body: some View {
        NavStack {
            Group {
                if running { runningView }
                else if output != nil || !multiOutputs.isEmpty { resultView }
                else { optionsView }
            }
            .reviewOnSuccess(output != nil || !multiOutputs.isEmpty)
            .navigationTitle(tool.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button { dismiss() } label: { PhIcon(PH.x, size: 16) } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    // Split ignores page selection (it cuts every N pages) — no All/None there.
                    if needsPageSelect && atOptions && tool.kind != .split {
                        Button(selectedPages.count == pageCount && pageCount > 0 ? "None" : "All") {
                            selectedPages = (selectedPages.count == pageCount) ? [] : Set(0..<pageCount)
                        }
                    }
                }
            }
            .onAppear {
                if let first = inputs.first {
                    if pageCount == 0 { pageCount = ToolService.pageCount(first) }
                    if inputBytes == 0 { inputBytes = ToolService.fileSize(first) }
                }
            }
            .sheet(item: $shareURL) { url in ShareSheet(items: [url]) }
            .sheet(isPresented: $showShareMulti) { ShareSheet(items: multiOutputs) }
        }
    }

    // Options — visual page grid for delete/extract/rotate; a form otherwise.
    @ViewBuilder private var optionsView: some View {
        if needsPageSelect, let url = inputs.first {
            VStack(spacing: 0) {
                Text(instruction)
                    .font(.app(13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 9)
                    .background(Color(.secondarySystemBackground))
                PageSelectView(url: url, selected: $selectedPages, kind: previewKind,
                               rotate: degrees, splitEvery: everyN)
                bottomBar
            }
        } else {
            Form {
                Section {
                    if tool.kind == .imagesToPdf {
                        Label { Text("\(images.count) image\(images.count == 1 ? "" : "s") selected") }
                        icon: { PhIcon(PH.image, size: 18).foregroundStyle(.pink) }
                    } else {
                        ForEach(inputs, id: \.self) { u in
                            Label { Text(u.lastPathComponent).lineLimit(1) } icon: {
                                PhIcon(PH.pdf, size: 18).foregroundStyle(acrobatRed)
                            }
                        }
                        HStack(spacing: 14) {
                            if pageCount > 0 {
                                HStack(spacing: 4) { PhIcon(PH.pdf, size: 14); Text("\(pageCount) pages") }
                            }
                            if inputBytes > 0 {
                                HStack(spacing: 4) { PhIcon(PH.save, size: 14); Text(byteString(inputBytes)) }
                            }
                        }
                        .font(.app(13)).foregroundStyle(.secondary)
                    }
                }
                switch tool.kind {
                case .merge:
                    Section { Text("Pages from all \(inputs.count) files will be combined in order.") }
                case .split:
                    Section("Split every") {
                        Stepper("\(everyN) page\(everyN == 1 ? "" : "s") per file",
                                value: $everyN, in: 1...max(1, pageCount))
                    }
                case .compress:
                    Section("Compression") {
                        Picker("Level", selection: $compressLevel) {
                            Text("Strong").tag(0); Text("Recommended").tag(1); Text("Light").tag(2)
                        }.pickerStyle(.segmented)
                        Text("Strong = smallest file, lower image quality.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                case .imagesToPdf: Section { Text("Each image becomes one page, in the order chosen.") }
                case .nUp:
                    Section("Pages per sheet") {
                        Picker("Per sheet", selection: $nUpPer) { Text("2-up").tag(2); Text("4-up").tag(4) }
                            .pickerStyle(.segmented)
                        Text("2-up = landscape, two pages side by side. 4-up = 2×2 on a portrait sheet.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                default: EmptyView()
                }
                if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
                Section {
                    Button { run() } label: {
                        HStack(spacing: 8) { PhIcon(PH.playFill, size: 16); Text(actionLabel) }
                            .frame(maxWidth: .infinity).font(.app(16, weight: .semibold))
                    }
                    .disabled(!canRun).listRowBackground(canRun ? acrobatRed : Color.gray)
                    .foregroundStyle(.white)
                }
            }
        }
    }

    private var previewKind: PagePreviewKind {
        switch tool.kind {
        case .delete: return .delete; case .extract: return .extract
        case .rotate: return .rotate; default: return .split
        }
    }

    private var instruction: String {
        switch tool.kind {
        case .delete:  return "Tap pages to delete — \(selectedPages.count) selected"
        case .extract: return "Tap pages to keep — \(selectedPages.count) selected"
        case .rotate:  return selectedPages.isEmpty
            ? "All pages rotate live below — or tap to pick some"
            : "\(selectedPages.count) page\(selectedPages.count == 1 ? "" : "s") will be rotated"
        case .split:
            let total = max(pageCount, 1)
            let parts = Int(ceil(Double(total) / Double(max(everyN, 1))))
            return "Splits into \(parts) file\(parts == 1 ? "" : "s") of \(everyN) page\(everyN == 1 ? "" : "s")"
        default: return ""
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if tool.kind == .rotate {
                Picker("", selection: $degrees) {
                    Text("90° ↻").tag(90); Text("180°").tag(180); Text("270° ↺").tag(270)
                }.pickerStyle(.segmented).padding(.horizontal)
            }
            if tool.kind == .split {
                Stepper("\(everyN) page\(everyN == 1 ? "" : "s") per file",
                        value: $everyN, in: 1...max(1, pageCount)).padding(.horizontal)
            }
            if let errorText { Text(errorText).foregroundStyle(.red).font(.caption) }
            Button { run() } label: {
                HStack(spacing: 8) { PhIcon(PH.playFill, size: 16); Text(actionLabel) }
                    .frame(maxWidth: .infinity).font(.app(16, weight: .semibold))
                    .foregroundStyle(.white).padding(.vertical, 14)
                    .background(canRun ? acrobatRed : Color.gray, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(!canRun).padding(.horizontal)
        }
        .padding(.vertical, 10).background(.bar)
    }

    private var runningView: some View {
        VStack(spacing: 16) { ProgressView().scaleEffect(1.4); Text("Working…").foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var isPDFOutput: Bool {
        output != nil
    }

    private var resultView: some View {
        Group {
            if let output {
                ResultView(
                    url: output,
                    title: "Done!",
                    subtitle: resultSubtitle,
                    accent: acrobatRed,
                    onOpenInEditor: isPDFOutput ? { openResult(output) } : nil,
                    onAddToLibrary: isPDFOutput ? { _ = library.importFile(from: output); dismiss() } : nil
                )
            } else {
                multiResultView
            }
        }
    }

    private var resultSubtitle: String? {
        if tool.kind == .compress, let output, inputBytes > 0 {
            let after = ToolService.fileSize(output)
            let pct = max(0, 100 - after * 100 / inputBytes)
            return "\(byteString(inputBytes)) → \(byteString(after))  ·  −\(pct)%"
        }
        return nil
    }

    // Image-set / multi-file results keep a compact summary + share-all.
    private var multiResultView: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().fill(Color.green.opacity(0.15)).frame(width: 84, height: 84)
                PhIcon(PH.save, size: 38).foregroundStyle(.green)
            }
            Text("Done!").font(.app(22, weight: .bold))
            if multiAreImages {
                Text("\(multiOutputs.count) image\(multiOutputs.count == 1 ? "" : "s") created.")
                    .foregroundStyle(.secondary)
            } else if !multiOutputs.isEmpty {
                Text("\(multiOutputs.count) files created and added to your library.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            VStack(spacing: 12) {
                if multiAreImages {
                    Button { showShareMulti = true } label: { actionRow(PH.share, "Share / Save \(multiOutputs.count) images", .blue) }
                    Button { dismiss() } label: { actionRow(PH.folder, "Done", .gray) }
                } else if !multiOutputs.isEmpty {
                    Button { dismiss() } label: { actionRow(PH.folder, "Done", acrobatRed) }
                }
            }
            .padding(.horizontal)
            Spacer()
        }
        .padding(.top, 40)
    }

    private func actionRow(_ glyph: String, _ title: String, _ tint: Color) -> some View {
        HStack(spacing: 12) {
            PhIcon(glyph, size: 20).foregroundStyle(.white)
            Text(title).font(.app(16, weight: .semibold)).foregroundStyle(.white)
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(tint, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: logic

    private var canRun: Bool {
        switch tool.kind {
        case .merge:   return inputs.count >= 1
        // Deleting EVERY page is rejected by the bridge — keep at least one unselected.
        case .delete:  return !selectedPages.isEmpty && selectedPages.count < pageCount
        case .extract: return !selectedPages.isEmpty
        default:       return !inputs.isEmpty
        }
    }
    private var actionLabel: String {
        switch tool.kind {
        case .merge:       return "Merge \(inputs.count) files"
        case .split:       return "Split"
        case .rotate:      return selectedPages.isEmpty ? "Rotate all" : "Rotate \(selectedPages.count)"
        case .delete:      return "Delete \(selectedPages.count) page\(selectedPages.count == 1 ? "" : "s")"
        case .extract:     return "Extract \(selectedPages.count) page\(selectedPages.count == 1 ? "" : "s")"
        case .compress:    return "Compress"
        case .grayscale:   return "Convert to Grayscale"
        case .linearize:   return "Optimize for Web"
        case .repair:      return "Repair & Clean"
        case .flatten:     return "Flatten"
        case .deskew:      return "Deskew Pages"
        case .stripJS:     return "Remove JavaScript"
        case .nUp:         return "Make \(nUpPer)-up"
        case .pptToPdf:    return "Convert to PDF"
        default:           return "Run"
        }
    }

    private func run() {
        running = true; errorText = nil
        let first = inputs.first
        let pages = selectedPages.sorted()
        let done: (Result<URL, Error>) -> Void = { res in
            running = false
            switch res { case .success(let u): output = u
                         case .failure(let e): errorText = e.localizedDescription }
        }
        switch tool.kind {
        case .merge:   ToolService.merge(inputs, completion: done)
        case .rotate:  ToolService.rotate(first!, pages: pages.isEmpty ? nil : pages, degrees: degrees, completion: done)
        case .delete:  ToolService.delete(first!, pages: pages, completion: done)
        case .extract: ToolService.extract(first!, pages: pages, completion: done)
        case .compress:
            let (dpi, q) = compressParams
            ToolService.compress(first!, maxDPI: dpi, quality: q, completion: done)
        case .grayscale: ToolService.grayscale(first!, completion: done)
        case .linearize: ToolService.linearize(first!, completion: done)
        case .repair:    ToolService.repairPDF(first!, completion: done)
        case .flatten:   ToolService.flatten(first!, completion: done)
        case .deskew:    ToolService.deskew(first!, completion: done)
        case .stripJS:   ToolService.stripJS(first!, completion: done)
        case .nUp:       ToolService.nUp(first!, perSheet: nUpPer, completion: done)
        case .pptToPdf:  ToolService.officeToPDF(first!, completion: done)
        case .convert, .extractText, .imagesToPdf, .protectPDF, .unlockPDF,
             .watermark, .pageNumbers, .ocr, .fillSign, .organize, .crop,
             .extractImages, .permissions, .insert, .scanToPdf, .textToPdf,
             .makeBarcode, .scanBarcode, .fillForm, .sign,
             .metadata, .redact, .bookmarks, .links, .attachments, .pageLabels, .batch, .viewer: break   // own screens
        case .split:
            ToolService.split(first!, every: everyN) { res in
                running = false
                switch res {
                case .success(let urls):
                    urls.forEach { _ = library.importFile(from: $0) }
                    multiOutputs = urls
                case .failure(let e): errorText = e.localizedDescription
                }
            }
        }
    }

    private var compressParams: (Int, Int) {
        switch compressLevel { case 0: return (72, 40); case 2: return (200, 80); default: return (120, 60) }
    }

    private func openResult(_ url: URL) {
        if let f = library.importFile(from: url) { onOpen(f) }
    }

    private func byteString(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}

// MARK: - Page thumbnail picker

/// Renders page thumbnails on demand from a PDF (read-only MuPDF instance).
final class ThumbnailStore: ObservableObject {
    let count: Int
    @Published private(set) var thumbs: [Int: UIImage] = [:]
    private let doc: MuDocument?
    private let q = DispatchQueue(label: "pdf.thumbs", qos: .userInitiated)
    private var requested = Set<Int>()

    init(url: URL) {
        doc = MuDocument(path: url.path)
        count = doc?.pageCount ?? 0
    }

    func load(_ i: Int, width: CGFloat) {
        if thumbs[i] != nil || requested.contains(i) { return }
        requested.insert(i)
        q.async { [weak self] in
            guard let self, let doc = self.doc else { return }
            let size = doc.size(ofPage: i)
            let scale = size.width > 0 ? width / size.width : 1
            let img = doc.renderPage(i, scale: scale)
            DispatchQueue.main.async { if let img { self.thumbs[i] = img } }
        }
    }
}

/// A scrollable grid of page thumbnails the user taps to select.
/// What kind of live preview the page grid should render.
enum PagePreviewKind { case rotate, delete, extract, split }

/// A scrollable grid of page thumbnails with a **live preview** of the operation:
/// rotate (pages spin live), delete (pages marked for removal), extract (kept vs
/// dropped), split (group boundaries + part badges).
struct PageSelectView: View {
    @StateObject private var store: ThumbnailStore
    @Binding var selected: Set<Int>
    let kind: PagePreviewKind
    let rotate: Int          // live rotation degrees (rotate mode)
    let splitEvery: Int      // group size (split mode)
    private let columns = [GridItem(.adaptive(minimum: 92), spacing: 12)]

    init(url: URL, selected: Binding<Set<Int>>, kind: PagePreviewKind = .extract,
         rotate: Int = 0, splitEvery: Int = 1) {
        _store = StateObject(wrappedValue: ThumbnailStore(url: url))
        _selected = selected
        self.kind = kind; self.rotate = rotate; self.splitEvery = splitEvery
    }

    private var selectable: Bool { kind != .split }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(0..<store.count, id: \.self) { i in
                    let marked = selected.contains(i)
                    let appliesRotate = kind == .rotate && (selected.isEmpty || marked)
                    PageThumbCell(
                        image: store.thumbs[i], page: i + 1, kind: kind, marked: marked,
                        rotate: appliesRotate ? rotate : 0,
                        group: splitEvery > 0 ? i / splitEvery : 0,
                        isGroupStart: splitEvery > 0 && i % splitEvery == 0
                    )
                    .onAppear { store.load(i, width: 200) }
                    .onTapGesture {
                        guard selectable else { return }
                        if marked { selected.remove(i) } else { selected.insert(i) }
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
    }
}

private struct PageThumbCell: View {
    let image: UIImage?
    let page: Int
    let kind: PagePreviewKind
    let marked: Bool
    let rotate: Int
    let group: Int
    let isGroupStart: Bool

    private let groupColors: [Color] = [.blue, .teal, .purple, .orange, .pink, .green]

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7).fill(Color.white)
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                            .rotationEffect(.degrees(Double(rotate)))
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                            .animation(.easeInOut(duration: 0.2), value: rotate)
                    } else { ProgressView() }
                }
                .frame(height: 116)
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .stroke(borderColor, lineWidth: borderWidth))
                badge
            }
            label
        }
        .opacity(image == nil ? 0.6 : (dropDim ? 0.4 : 1))
    }

    private var dropDim: Bool {
        (kind == .delete && marked) || (kind == .extract && !marked)
    }
    private var borderColor: Color {
        if kind == .delete && marked { return .red }
        if kind == .extract { return marked ? acrobatRed : Color(.systemGray4) }
        if kind == .rotate { return marked ? acrobatRed : Color(.systemGray4) }
        if kind == .split { return groupColors[group % groupColors.count].opacity(0.8) }
        return Color(.systemGray4)
    }
    private var borderWidth: CGFloat {
        if (kind == .delete || kind == .extract || kind == .rotate) && marked { return 2.5 }
        if kind == .split { return 2 }
        return 0.5
    }

    @ViewBuilder private var badge: some View {
        switch kind {
        case .delete where marked:
            PhIcon(PH.x, size: 12).foregroundStyle(.white)
                .padding(4).background(Color.red, in: Circle()).padding(5)
        case .extract, .rotate:
            if marked {
                Circle().fill(acrobatRed).frame(width: 18, height: 18)
                    .overlay(Circle().stroke(.white, lineWidth: 2)).padding(5)
            }
        default: EmptyView()
        }
    }

    @ViewBuilder private var label: some View {
        if kind == .split && isGroupStart {
            Text("Part \(group + 1)").font(.app(11, weight: .semibold))
                .foregroundStyle(groupColors[group % groupColors.count])
        } else if kind == .delete && marked {
            Text("remove").font(.app(11)).foregroundStyle(.red)
        } else {
            Text("\(page)").font(.app(11)).foregroundStyle(marked ? acrobatRed : .secondary)
        }
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

// MARK: - Multi-image picker (for Images → PDF)

struct MultiImagePicker: UIViewControllerRepresentable {
    let onPick: ([UIImage]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var cfg = PHPickerConfiguration()
        cfg.filter = .images
        cfg.selectionLimit = 0   // unlimited
        let p = PHPickerViewController(configuration: cfg)
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: ([UIImage]) -> Void
        init(onPick: @escaping ([UIImage]) -> Void) { self.onPick = onPick }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            let providers = results.map { $0.itemProvider }
            guard !providers.isEmpty else { onPick([]); return }
            var images = [UIImage?](repeating: nil, count: providers.count)
            let group = DispatchGroup()
            for (i, prov) in providers.enumerated() where prov.canLoadObject(ofClass: UIImage.self) {
                group.enter()
                prov.loadObject(ofClass: UIImage.self) { obj, _ in
                    images[i] = obj as? UIImage; group.leave()
                }
            }
            group.notify(queue: .main) { self.onPick(images.compactMap { $0 }) }
        }
    }
}
