//
//  MuPDFBridge.h
//  Objective-C facade over the MuPDF C API (libmupdf).
//
//  All geometry exposed here uses the *page point* coordinate space with a
//  TOP-LEFT origin (the natural UIKit space), unscaled (1 unit = 1 PDF point).
//  The bridge internally converts to PDF user space (bottom-left origin) when
//  talking to MuPDF, so Swift never has to think about the Y flip.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Editing tools that map onto MuPDF annotation types.
typedef NS_ENUM(NSInteger, MuAnnotKind) {
    MuAnnotHighlight = 0,
    MuAnnotUnderline,
    MuAnnotStrikeOut,
    MuAnnotInk,
    MuAnnotFreeText,
    MuAnnotSquare,
    MuAnnotSquiggly,
};

/// A single search hit, in top-left page-point space.
@interface MuHit : NSObject
@property (nonatomic, assign) CGRect rect;
@end

/// A text block ("section") on a page — a paragraph-like group of lines.
@interface MuTextBlock : NSObject
@property (nonatomic, copy)   NSString *text;     // the line's text
@property (nonatomic, assign) CGRect rect;        // top-left page-point space
@property (nonatomic, assign) CGPoint baseline;   // first glyph origin (top-left space)
@property (nonatomic, assign) CGFloat fontSize;   // dominant size
@property (nonatomic, assign) BOOL bold;          // dominant weight
@property (nonatomic, assign) BOOL italic;        // dominant slant
@property (nonatomic, assign) BOOL serif;         // dominant family (serif vs sans)
@property (nonatomic, assign) BOOL mono;          // dominant monospaced
@property (nonatomic, assign) BOOL isImage;       // this section is an image, not text
@property (nonatomic, copy)   NSString *fontName; // raw PDF font name (for matching)
@property (nonatomic, assign) CGFloat red;        // dominant text color 0..1
@property (nonatomic, assign) CGFloat green;
@property (nonatomic, assign) CGFloat blue;
@end

/// One pre-laid-out line to draw, in top-left page-point space.
@interface MuLineSpec : NSObject
@property (nonatomic, copy)   NSString *text;
@property (nonatomic, assign) CGFloat x;          // left x of the line
@property (nonatomic, assign) CGFloat baseline;   // baseline y
@end

/// One image (signature / text / checkmark) to stamp onto a page, in top-left
/// page-point space. Used by Fill & Sign.
@interface MuStamp : NSObject
@property (nonatomic, assign) NSInteger page;     // 0-based page index
@property (nonatomic, assign) CGRect rect;        // top-left page-point space
@property (nonatomic, strong) NSData *imageData;  // PNG bytes (alpha preserved)
@end

/// One entry in the document outline (table of contents).
@interface MuBookmark : NSObject
@property (nonatomic, assign) NSInteger level;   // indent depth (0 = top)
@property (nonatomic, copy)   NSString *title;
@property (nonatomic, assign) NSInteger page;    // 0-based target page, -1 if none
@end

/// A hyperlink on a page (external URL or internal goto).
@interface MuLink : NSObject
@property (nonatomic, assign) NSInteger page;
@property (nonatomic, assign) CGRect rect;       // top-left page-point space
@property (nonatomic, copy)   NSString *uri;
@end

/// An embedded file attachment.
@interface MuAttachment : NSObject
@property (nonatomic, assign) NSInteger index;
@property (nonatomic, copy)   NSString *name;
@property (nonatomic, assign) NSInteger size;    // bytes
@end

/// An interactive form widget. `type`: 1 button, 2 checkbox, 3 combobox,
/// 4 listbox, 5 radiobutton, 6 signature, 7 text (matches pdf_widget_type).
@interface MuFormField : NSObject
@property (nonatomic, assign) NSInteger index;    // global enumeration order
@property (nonatomic, assign) NSInteger page;
@property (nonatomic, assign) NSInteger type;
@property (nonatomic, assign) CGRect rect;        // top-left page-point space
@property (nonatomic, copy)   NSString *name;
@property (nonatomic, copy)   NSString *label;    // human label (TU), may be empty
@property (nonatomic, copy)   NSString *value;    // current value
@property (nonatomic, copy, nullable) NSArray<NSString *> *options;  // choice fields
@end

/// An existing annotation on a page, for select / move / resize / delete.
/// `kind` is the raw pdf_annot_type. `resizable` = its box can be freely resized
/// (stamp / square / circle / free-text); the rest support move + delete only.
@interface MuPageAnnot : NSObject
@property (nonatomic, assign) NSInteger index;     // position in the page's annotation list
@property (nonatomic, assign) CGRect rect;         // top-left page-point space
@property (nonatomic, assign) NSInteger kind;      // pdf_annot_type
@property (nonatomic, assign) BOOL resizable;
@end

@interface MuDocument : NSObject

/// Opens (or fails to open) a document. Returns nil on error.
- (nullable instancetype)initWithPath:(NSString *)path;

@property (nonatomic, readonly) NSInteger pageCount;
@property (nonatomic, readonly) BOOL isPDF;
@property (nonatomic, readonly, copy) NSString *path;

/// Size of a page in PDF points (top-left space).
- (CGSize)sizeOfPage:(NSInteger)index;

/// Renders a page to a UIImage at the given pixel scale (e.g. 2.0 for retina).
- (nullable UIImage *)renderPage:(NSInteger)index scale:(CGFloat)scale;

/// All annotations on a page (for selection / move / resize / delete in the editor).
- (NSArray<MuPageAnnot *> *)annotationsOnPage:(NSInteger)index;

/// Sets the i-th annotation's box (top-left page points). Works for rect-based
/// annotations (stamp / square / circle / free-text) — use for resize.
- (BOOL)resizeAnnotation:(NSInteger)i onPage:(NSInteger)index rect:(CGRect)rect;

/// Translates the i-th annotation by `delta` (page points). Handles geometry
/// annotations too (ink / line / markup), so any annotation can be dragged.
- (BOOL)moveAnnotation:(NSInteger)i onPage:(NSInteger)index by:(CGPoint)delta;

/// Deletes the i-th annotation on a page.
- (BOOL)deleteAnnotation:(NSInteger)i onPage:(NSInteger)index;

/// Sticky-note comment (PDF_ANNOT_TEXT icon) at `point` carrying `text`.
- (BOOL)addNoteOnPage:(NSInteger)index point:(CGPoint)point text:(NSString *)text;

/// Recolour (and re-stroke, where applicable) the i-th annotation in place.
/// Free-text annotations recolour their TEXT (/DA), not the /C background; for
/// them `width` > 0 maps to a font size (8 + 3·width). `width` <= 0 keeps the
/// current stroke/font size.
- (BOOL)restyleAnnotation:(NSInteger)i onPage:(NSInteger)index
                      red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b width:(CGFloat)width;

/// The i-th annotation's text contents ("" if none) — prefills tap-to-edit.
- (NSString *)annotContents:(NSInteger)i onPage:(NSInteger)index;

/// Rewrites a free-text annotation's text in place, keeping its current font,
/// size and colour (the tap-to-edit path for placed text).
- (BOOL)editFreeText:(NSInteger)i onPage:(NSInteger)index text:(NSString *)text;

/// Converts an Office Open XML file (.pptx / .docx / .xlsx) to PDF using MuPDF's
/// office document handler. Returns NO if the input can't be read/converted.
+ (BOOL)convertOfficeToPDFAtPath:(NSString *)inPath toPath:(NSString *)outPath;

/// Adds a text-markup annotation (highlight/underline/strikeout) covering `rect`.
/// `rect` is in top-left page-point space. RGB components are 0..1.
- (BOOL)addMarkup:(MuAnnotKind)kind
           onPage:(NSInteger)index
             rect:(CGRect)rect
            red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b;

/// Adds an ink (freehand) annotation from a polyline of page-space points.
- (BOOL)addInkOnPage:(NSInteger)index
              points:(NSArray<NSValue *> *)points
                 red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
               width:(CGFloat)width;

/// Adds a square (rectangle) annotation.
- (BOOL)addSquareOnPage:(NSInteger)index
                   rect:(CGRect)rect
                    red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
                  width:(CGFloat)width;

/// Adds a circle (ellipse) annotation filling `rect`.
- (BOOL)addCircleOnPage:(NSInteger)index
                   rect:(CGRect)rect
                    red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
                  width:(CGFloat)width;

/// Adds a line (optionally arrow-headed) from `a` to `b` (top-left page points).
- (BOOL)addLineOnPage:(NSInteger)index
                 from:(CGPoint)a to:(CGPoint)b
                  red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
                width:(CGFloat)width arrow:(BOOL)arrow;

/// Adds a free-text annotation anchored at `point` (top-left of the text box).
- (BOOL)addTextOnPage:(NSInteger)index
                point:(CGPoint)point
                 text:(NSString *)text
             fontSize:(CGFloat)fontSize
                  red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b;

/// Adds an image (signature / photo) as a movable, resizable STAMP annotation:
/// the image becomes the annotation's appearance, so it can be selected, moved
/// and resized like any annotation (NOT flattened into the page). `maxSize` caps
/// the longest edge in points; aspect ratio is preserved. Top-left near `point`.
- (BOOL)addImageStampOnPage:(NSInteger)index
                      point:(CGPoint)point
                  imageData:(NSData *)data
                    maxSize:(CGFloat)maxSize;

/// Adds an opaque white-filled square annotation (whiteout) over `rect`.
- (BOOL)addWhiteoutOnPage:(NSInteger)index rect:(CGRect)rect;

/// Adds a polygon annotation through `points` (NSValue-wrapped CGPoints in page
/// space). `cloud` applies the PDF "cloudy" border effect.
- (BOOL)addPolygonOnPage:(NSInteger)index
                  points:(NSArray<NSValue *> *)points
                     red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
                   width:(CGFloat)width
                   cloud:(BOOL)cloud;

/// Permanently removes all content (text/images/vectors) inside `rect` via redaction.
- (BOOL)redactRegionOnPage:(NSInteger)index rect:(CGRect)rect;

/// Detects the text blocks ("sections") on a page for inline editing.
- (NSArray<MuTextBlock *> *)textBlocksOnPage:(NSInteger)index;

/// Replaces a whole block: redacts `blockRect`, then draws the pre-laid-out
/// `lines` as real content using the given style. Layout (wrapping/alignment)
/// is computed by the caller (CoreText) and supplied as MuLineSpec positions.
- (BOOL)replaceBlockOnPage:(NSInteger)index
                 blockRect:(CGRect)blockRect
                     lines:(NSArray<MuLineSpec *> *)lines
                  fontSize:(CGFloat)fontSize
                  fontFile:(NSString *)fontFile
          originalFontName:(NSString *)originalFontName
                       red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b;

/// Replaces the image inside `rect` with a new image (PNG/JPEG data): redacts
/// the original picture, then draws the new one scaled to fill the same rect.
- (BOOL)replaceImageOnPage:(NSInteger)index rect:(CGRect)rect imageData:(NSData *)data;

#pragma mark - Undo / Redo (PDF journal — covers every content edit)

/// Turns on the document journal so edits become undoable. Called on open.
- (void)enableJournal;
- (BOOL)canUndo;
- (BOOL)canRedo;
/// Reverts / re-applies the last journalled operation. Returns NO if none.
- (BOOL)undo;
- (BOOL)redo;

/// Full-text search on a page. Returns rects in top-left page-point space.
- (NSArray<MuHit *> *)searchPage:(NSInteger)index needle:(NSString *)needle;

/// Extracts the plain text of a page.
- (nullable NSString *)textOfPage:(NSInteger)index;

/// Saves the edited document. If `incremental` and the file is a PDF on disk,
/// only changed objects are appended. Returns NO on error.
- (BOOL)saveToPath:(NSString *)path incremental:(BOOL)incremental;

/// Last error message, if any.
@property (nonatomic, readonly, copy, nullable) NSString *lastError;

#pragma mark - File-level tools (one-shot, independent of any open instance)

/// Page count of a PDF on disk (0 on error).
+ (NSInteger)pageCountAtPath:(NSString *)path;

/// Merge several PDFs (in order) into one new PDF at `outPath`.
+ (BOOL)mergePDFs:(NSArray<NSString *> *)inputPaths toPath:(NSString *)outPath;

/// Rotate pages by `degrees` (90/180/270). `pages` is 0-based indices; nil = all.
+ (BOOL)rotatePDFAtPath:(NSString *)inPath
                  pages:(nullable NSArray<NSNumber *> *)pages
                degrees:(NSInteger)degrees
                 toPath:(NSString *)outPath;

/// Delete the given 0-based pages, writing the rest to `outPath`.
+ (BOOL)deletePagesAtPath:(NSString *)inPath
                    pages:(NSArray<NSNumber *> *)pages
                   toPath:(NSString *)outPath;

/// Extract the given 0-based pages (in order) into a new PDF at `outPath`.
+ (BOOL)extractPagesAtPath:(NSString *)inPath
                     pages:(NSArray<NSNumber *> *)pages
                    toPath:(NSString *)outPath;

/// Rebuild a PDF with pages in `order` (0-based source indices; omit an index to
/// delete that page, repeat to duplicate), applying `rotations[i]` extra degrees
/// (0/90/180/270) to each output page. Powers the Page Organizer.
+ (BOOL)reorderPDFAtPath:(NSString *)inPath
                  toPath:(NSString *)outPath
                   order:(NSArray<NSNumber *> *)order
               rotations:(NSArray<NSNumber *> *)rotations;

/// Insert pages at `index` (0-based; = page count appends). With `insertPath` all
/// of that PDF's pages are inserted; otherwise one blank page sized `blankWidth` ×
/// `blankHeight` points (0 = match the neighbouring page).
+ (BOOL)insertPagesAtPath:(NSString *)inPath
                   toPath:(NSString *)outPath
                  atIndex:(NSInteger)index
               insertPath:(nullable NSString *)insertPath
               blankWidth:(CGFloat)blankWidth
              blankHeight:(CGFloat)blankHeight;

/// Place `perSheet` (2 or 4) source pages per output sheet (N-up).
+ (BOOL)nUpPDFAtPath:(NSString *)inPath
              toPath:(NSString *)outPath
            perSheet:(NSInteger)perSheet;

/// Set the crop box (visible area) to `rect` (top-left page points) on the given
/// 0-based `pages` (nil = all). Non-destructive — only changes the CropBox.
+ (BOOL)cropPDFAtPath:(NSString *)inPath
               toPath:(NSString *)outPath
                 rect:(CGRect)rect
                pages:(nullable NSArray<NSNumber *> *)pages;

/// Auto-trim each page's CropBox to its inked content bounding box + `margin` pts.
+ (BOOL)autoTrimPDFAtPath:(NSString *)inPath
                   toPath:(NSString *)outPath
                   margin:(CGFloat)margin;

/// Build a PDF from images (in order). `pageWidth/Height` in points (0 = fit page
/// to each image). `margin` in points. `fill` = cover page (else fit/contain).
+ (BOOL)imagesToPDF:(NSArray<NSData *> *)imageDatas
             toPath:(NSString *)outPath
          pageWidth:(CGFloat)pageWidth
         pageHeight:(CGFloat)pageHeight
             margin:(CGFloat)margin
               fill:(BOOL)fill;

/// Convert a PDF to another format via a MuPDF document writer.
/// `format` ∈ { "docx","odt","html","xhtml","text","csv","svg","ps","cbz","stext.json" }.
/// `options` is a MuPDF writer option string (e.g. "images=1,text=0" or
/// "preserve-images,dehyphenate"), or nil. `pages` limits to 0-based indices, or nil = all.
+ (BOOL)convertPDFAtPath:(NSString *)inPath
                  toPath:(NSString *)outPath
                  format:(NSString *)format
                 options:(nullable NSString *)options
                   pages:(nullable NSArray<NSNumber *> *)pages;

/// Compress a PDF: downsample images above `maxDPI` and JPEG-recompress at
/// `jpegQuality` (1–100), then garbage-collect + deflate on save.
+ (BOOL)compressPDFAtPath:(NSString *)inPath
                   toPath:(NSString *)outPath
                   maxDPI:(NSInteger)maxDPI
              jpegQuality:(NSInteger)jpegQuality;

/// Convert all page content to grayscale (also a size win).
+ (BOOL)grayscalePDFAtPath:(NSString *)inPath toPath:(NSString *)outPath;

/// Re-save linearized ("fast web view").
+ (BOOL)linearizePDFAtPath:(NSString *)inPath toPath:(NSString *)outPath;

/// Repair & sanitize a broken / bloated PDF (clean streams, garbage-collect, deflate).
+ (BOOL)repairPDFAtPath:(NSString *)inPath toPath:(NSString *)outPath;

/// Flatten annotations & form fields into static page content.
+ (BOOL)flattenPDFAtPath:(NSString *)inPath toPath:(NSString *)outPath;

/// Strip document/page JavaScript (Names/JavaScript, JS OpenAction, /AA actions).
/// Returns the number of script locations removed, or -1 on error.
+ (NSInteger)stripJavaScriptAtPath:(NSString *)inPath toPath:(NSString *)outPath;

/// Set a page-numbering label range starting at page 0. `style`: 'D' decimal,
/// 'R'/'r' Roman upper/lower, 'A'/'a' alpha upper/lower, 0 = none. `prefix` may
/// be empty; `start` is the first number.
+ (BOOL)applyPageLabelsAtPath:(NSString *)inPath
                     toPath:(NSString *)outPath
                      style:(NSInteger)style
                     prefix:(NSString *)prefix
                      start:(NSInteger)start;

/// Read Info metadata. Keys: title, author, subject, keywords, creator, producer.
+ (NSDictionary<NSString *, NSString *> *)metadataAtPath:(NSString *)path;

/// Permanently redact every occurrence of `text` across all pages (removes the
/// text + covered images, draws black boxes). Returns count redacted, -1 on error.
+ (NSInteger)redactTextAtPath:(NSString *)inPath toPath:(NSString *)outPath text:(NSString *)text;

/// Read the bookmark/outline tree, flattened with indent levels + target pages.
+ (NSArray<MuBookmark *> *)outlineAtPath:(NSString *)path;

/// List every hyperlink across all pages.
+ (NSArray<MuLink *> *)linksAtPath:(NSString *)path;

/// Remove all hyperlinks (Link annotations) and save.
+ (BOOL)removeLinksAtPath:(NSString *)inPath toPath:(NSString *)outPath;

/// List embedded file attachments.
+ (NSArray<MuAttachment *> *)attachmentsAtPath:(NSString *)path;

/// Embed `data` as an attachment named `name` and save.
+ (BOOL)addAttachmentAtPath:(NSString *)inPath toPath:(NSString *)outPath
                       data:(NSData *)data name:(NSString *)name;

/// Extract attachment `index` to `outPath`.
+ (BOOL)extractAttachmentAtPath:(NSString *)path index:(NSInteger)index toPath:(NSString *)outPath;

/// Write Info metadata (same keys; absent keys are left unchanged) and save.
+ (BOOL)writeMetadataAtPath:(NSString *)inPath
                   toPath:(NSString *)outPath
                 metadata:(NSDictionary<NSString *, NSString *> *)metadata;

/// Auto-deskew scanned pages (renders, detects + corrects skew, image-wraps).
+ (BOOL)deskewPDFAtPath:(NSString *)inPath toPath:(NSString *)outPath;

/// Extract every distinct embedded raster image from a PDF as PNG data (skips
/// tiny mask / icon images). Powers the Extract Images tool.
+ (NSArray<NSData *> *)extractImagesFromPath:(NSString *)inPath;

/// Render HTML (or escaped text) into a paginated PDF via the MuPDF Story API.
/// `pageWidth/Height`/`margin` in points (0 = A4); `fontSize` is the base em.
+ (BOOL)buildPDFAtPath:(NSString *)outPath
              fromHTML:(NSString *)html
             pageWidth:(CGFloat)pageWidth
            pageHeight:(CGFloat)pageHeight
                margin:(CGFloat)margin
              fontSize:(CGFloat)fontSize;

#pragma mark - Security

/// Whether a PDF on disk needs a password to open (0 = no, 1 = yes, -1 = error).
+ (NSInteger)pdfNeedsPasswordAtPath:(NSString *)path;

/// Read a PDF's permission flags as NSNumber bools, keyed: print, copy, modify,
/// annotate, forms, assemble, printHQ, plus encrypted / needsPassword.
+ (NSDictionary<NSString *, NSNumber *> *)permissionsAtPath:(NSString *)path;

#pragma mark - Digital signature (PKCS#7)

/// Whether PKCS#7 digital signing is compiled in (libcrypto available).
+ (BOOL)signingAvailable;

/// Cryptographically sign `inPath` with the PKCS#12 identity at `p12Path`
/// (password `password`), placing a visible signature on `page` (0-based) at
/// `rect` (top-left page points). Writes the signed PDF to `outPath`.
+ (BOOL)signPDFAtPath:(NSString *)inPath
               toPath:(NSString *)outPath
              p12Path:(NSString *)p12Path
             password:(NSString *)password
                 page:(NSInteger)page
                 rect:(CGRect)rect
               reason:(nullable NSString *)reason
             location:(nullable NSString *)location
           graphicPNG:(nullable NSData *)graphicPNG;

/// Encrypt a PDF with AES-256. `userPassword` opens it (required); `ownerPassword`
/// is for permissions (falls back to the user password if empty). `allowPrinting`
/// / `allowCopying` set the permission bits.
+ (BOOL)protectPDFAtPath:(NSString *)inPath
                  toPath:(NSString *)outPath
            userPassword:(NSString *)userPassword
           ownerPassword:(NSString *)ownerPassword
           allowPrinting:(BOOL)allowPrinting
            allowCopying:(BOOL)allowCopying;

/// Remove a PDF's password (after authenticating with `password`) and save it
/// unencrypted. Returns NO if the password is wrong.
+ (BOOL)unlockPDFAtPath:(NSString *)inPath
               password:(NSString *)password
                 toPath:(NSString *)outPath;

#pragma mark - Watermark & page numbers

/// Stamp `text` on the given pages (nil = all). `diagonal` rotates it 45° across
/// the page centre; `opacity` 0–1. Color is 0–1 RGB.
+ (BOOL)watermarkPDFAtPath:(NSString *)inPath
                    toPath:(NSString *)outPath
                      text:(NSString *)text
                   opacity:(CGFloat)opacity
                  fontSize:(CGFloat)fontSize
                  diagonal:(BOOL)diagonal
                       red:(CGFloat)red green:(CGFloat)green blue:(CGFloat)blue
                     pages:(nullable NSArray<NSNumber *> *)pages;

/// Draw `labels[i]` on page i (empty string = skip). `position`: 0 bottom-center,
/// 1 bottom-right, 2 bottom-left, 3 top-center, 4 top-right.
+ (BOOL)pageNumbersPDFAtPath:(NSString *)inPath
                      toPath:(NSString *)outPath
                      labels:(NSArray<NSString *> *)labels
                    position:(NSInteger)position
                    fontSize:(CGFloat)fontSize;

#pragma mark - OCR (make scanned PDFs searchable)

/// Whether OCR (Tesseract) is compiled into this build. NO on builds without it.
+ (BOOL)ocrAvailable;

/// Run OCR over `inPath`, writing a fully searchable PDF to `outPath`: every page
/// is rasterised and a hidden, selectable text layer is laid behind the image.
/// `language` is a Tesseract code ("eng"); `dataDir` is the folder holding
/// `<language>.traineddata`; `resolution` is the render DPI (150–300 typical).
/// `progress` (optional) is called on a background thread with 0–1 completion.
+ (BOOL)ocrPDFAtPath:(NSString *)inPath
              toPath:(NSString *)outPath
            language:(NSString *)language
             dataDir:(NSString *)dataDir
          resolution:(NSInteger)resolution
            progress:(nullable BOOL (^)(int page, int pageCount, int percent))progress;

/// OCR a single page and return the recognised plain text (for a live preview the
/// user can read/check before committing the whole document). nil on error.
+ (nullable NSString *)ocrPageTextAtPath:(NSString *)inPath
                                    page:(NSInteger)page
                                language:(NSString *)language
                                 dataDir:(NSString *)dataDir
                              resolution:(NSInteger)resolution;

#pragma mark - Forms

/// Enumerate every interactive form field across all pages (in stable order).
+ (NSArray<MuFormField *> *)formFieldsAtPath:(NSString *)path;

/// Apply `values` (keyed by the field's `index`) and save. Text → string;
/// checkbox/radio → "1"/"0"; combo/list → the chosen option string.
+ (BOOL)fillFormAtPath:(NSString *)inPath
                toPath:(NSString *)outPath
                values:(NSDictionary<NSNumber *, NSString *> *)values;

#pragma mark - Fill & Sign (stamp images onto pages)

/// Draw each `stamps` image onto its page at its rect (non-destructive overlay,
/// PNG alpha preserved), writing the flattened result to `outPath`.
+ (BOOL)stampPDFAtPath:(NSString *)inPath
                toPath:(NSString *)outPath
                stamps:(NSArray<MuStamp *> *)stamps;

@end

NS_ASSUME_NONNULL_END
