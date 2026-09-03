//
//  MuPDFBridge.m
//  Objective-C facade over libmupdf.
//
//  Concurrency: each MuDocument owns one fz_context (created without locking
//  callbacks) and a recursive lock. Every public method serializes through the
//  lock, so the context is never touched concurrently. Inside fz_try/fz_catch
//  blocks we only use plain C locals (no ARC-managed objects) to stay clear of
//  setjmp/longjmp interactions with ARC.
//

#import "MuPDFBridge.h"

#include "mupdf/fitz.h"
#include "mupdf/pdf.h"
#include "mupdf/helpers/pkcs7-openssl.h"

@implementation MuHit
@end

@implementation MuTextBlock
@end

@implementation MuLineSpec
@end

@implementation MuStamp
@end

@implementation MuBookmark
@end

@implementation MuLink
@end

@implementation MuAttachment
@end

@implementation MuFormField
@end

@implementation MuPageAnnot
@end

@implementation MuDocument {
    fz_context *_ctx;
    fz_document *_doc;
    pdf_document *_pdf;
    NSInteger _pageCount;
    NSString *_path;
    NSString *_lastError;
    NSRecursiveLock *_lock;
    NSMutableDictionary<NSNumber *, NSValue *> *_pageCache; // index -> fz_page*
    NSMutableDictionary<NSString *, NSValue *> *_embFont;   // fontFile -> fz_font*
    NSMutableDictionary<NSString *, NSValue *> *_embRef;    // fontFile -> pdf_obj* (CID font)
}

- (nullable instancetype)initWithPath:(NSString *)path {
    self = [super init];
    if (!self) return nil;

    _lock = [NSRecursiveLock new];
    _pageCache = [NSMutableDictionary dictionary];
    _embFont = [NSMutableDictionary dictionary];
    _embRef = [NSMutableDictionary dictionary];
    _path = [path copy];

    _ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!_ctx) {
        _lastError = @"Failed to create MuPDF context";
        return nil;
    }

    const char *cpath = path.fileSystemRepresentation;
    int ok = 1;
    fz_try(_ctx) {
        fz_register_document_handlers(_ctx);
        _doc = fz_open_document(_ctx, cpath);
        _pdf = pdf_specifics(_ctx, _doc);
        _pageCount = fz_count_pages(_ctx, _doc);
        if (_pdf) pdf_enable_journal(_ctx, _pdf);   // make all edits undoable
    }
    fz_catch(_ctx) {
        ok = 0;
    }

    if (!ok || _doc == NULL) {
        _lastError = [NSString stringWithFormat:@"Failed to open %@", path];
        if (_doc) { fz_drop_document(_ctx, _doc); _doc = NULL; }
        fz_drop_context(_ctx); _ctx = NULL;
        return nil;
    }
    return self;
}

- (void)dealloc {
    if (_ctx) {
        for (NSValue *v in _pageCache.allValues) {
            fz_page *pg = (fz_page *)v.pointerValue;
            if (pg) fz_drop_page(_ctx, pg);
        }
        for (NSValue *v in _embRef.allValues) {
            pdf_obj *o = (pdf_obj *)v.pointerValue;
            if (o) pdf_drop_obj(_ctx, o);
        }
        for (NSValue *v in _embFont.allValues) {
            fz_font *f = (fz_font *)v.pointerValue;
            if (f) fz_drop_font(_ctx, f);
        }
        if (_doc) fz_drop_document(_ctx, _doc);
        fz_drop_context(_ctx);
    }
}

- (NSInteger)pageCount { return _pageCount; }
- (BOOL)isPDF { return _pdf != NULL; }

// Loads & caches a page. Caller must hold _lock.
- (fz_page *)cachedPage:(NSInteger)index {
    if (index < 0 || index >= _pageCount) return NULL;
    NSValue *v = _pageCache[@(index)];
    if (v) return (fz_page *)v.pointerValue;

    fz_page *page = NULL;
    fz_try(_ctx) {
        page = fz_load_page(_ctx, _doc, (int)index);
    }
    fz_catch(_ctx) {
        page = NULL;
    }
    if (page) _pageCache[@(index)] = [NSValue valueWithPointer:page];
    return page;
}

- (pdf_page *)cachedPDFPage:(NSInteger)index {
    fz_page *page = [self cachedPage:index];
    if (!page || !_pdf) return NULL;
    return pdf_page_from_fz_page(_ctx, page);
}

- (CGSize)sizeOfPage:(NSInteger)index {
    [_lock lock];
    CGSize size = CGSizeZero;
    fz_page *page = [self cachedPage:index];
    if (page) {
        fz_rect r = fz_bound_page(_ctx, page);
        size = CGSizeMake(r.x1 - r.x0, r.y1 - r.y0);
    }
    [_lock unlock];
    return size;
}

- (nullable UIImage *)renderPage:(NSInteger)index scale:(CGFloat)scale {
    [_lock lock];

    fz_page *page = [self cachedPage:index];
    if (!page) { [_lock unlock]; return nil; }

    fz_pixmap *pix = NULL;
    fz_device *dev = NULL;
    int w = 0, h = 0, stride = 0;
    unsigned char *samples = NULL;
    int ok = 1;
    // pix is assigned inside fz_try and freed after fz_catch — without fz_var the
    // longjmp may restore a stale register copy and leak the full-page pixmap.
    fz_var(pix); fz_var(dev); fz_var(ok);

    fz_try(_ctx) {
        fz_matrix ctm = fz_scale((float)scale, (float)scale);
        // Render onto an OPAQUE WHITE page background instead of a transparent one,
        // so empty page areas show white in every viewer/tool — not the app's grey
        // backdrop bleeding through (Fill Form, Fill & Sign, Crop, …).
        fz_irect bbox = fz_round_rect(fz_transform_rect(fz_bound_page(_ctx, page), ctm));
        pix = fz_new_pixmap_with_bbox(_ctx, fz_device_rgb(_ctx), bbox, NULL, 1 /*alpha*/);
        fz_clear_pixmap_with_value(_ctx, pix, 0xff);   // white
        dev = fz_new_draw_device(_ctx, ctm, pix);
        fz_run_page(_ctx, page, dev, fz_identity, NULL);
        fz_close_device(_ctx, dev);
        w = fz_pixmap_width(_ctx, pix);
        h = fz_pixmap_height(_ctx, pix);
        stride = fz_pixmap_stride(_ctx, pix);
        samples = fz_pixmap_samples(_ctx, pix);
    }
    fz_always(_ctx) {
        if (dev) fz_drop_device(_ctx, dev);
    }
    fz_catch(_ctx) {
        ok = 0;
    }

    UIImage *image = nil;
    if (ok && pix && samples) {
        NSData *data = [NSData dataWithBytes:samples length:(NSUInteger)stride * (NSUInteger)h];
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
        CGImageRef cg = CGImageCreate((size_t)w, (size_t)h, 8, 32, (size_t)stride, cs,
                                      kCGImageAlphaPremultipliedLast | kCGBitmapByteOrderDefault,
                                      provider, NULL, false, kCGRenderingIntentDefault);
        if (cg) {
            image = [UIImage imageWithCGImage:cg scale:scale orientation:UIImageOrientationUp];
            CGImageRelease(cg);
        }
        CGDataProviderRelease(provider);
        CGColorSpaceRelease(cs);
    }
    if (pix) fz_drop_pixmap(_ctx, pix);

    [_lock unlock];
    return image;
}

- (void)setColor:(pdf_annot *)annot r:(CGFloat)r g:(CGFloat)g b:(CGFloat)b {
    float c[3] = { (float)r, (float)g, (float)b };
    pdf_set_annot_color(_ctx, annot, 3, c);
}

- (BOOL)addMarkup:(MuAnnotKind)kind
           onPage:(NSInteger)index
             rect:(CGRect)rect
              red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        enum pdf_annot_type type = PDF_ANNOT_HIGHLIGHT;
        if (kind == MuAnnotUnderline) type = PDF_ANNOT_UNDERLINE;
        else if (kind == MuAnnotStrikeOut) type = PDF_ANNOT_STRIKE_OUT;
        else if (kind == MuAnnotSquiggly) type = PDF_ANNOT_SQUIGGLY;

        [self beginOp:"Markup"];
        fz_try(_ctx) {
            pdf_annot *annot = pdf_create_annot(_ctx, page, type);
            fz_quad q = fz_make_quad(rect.origin.x, rect.origin.y,
                                     rect.origin.x + rect.size.width, rect.origin.y,
                                     rect.origin.x, rect.origin.y + rect.size.height,
                                     rect.origin.x + rect.size.width, rect.origin.y + rect.size.height);
            pdf_set_annot_quad_points(_ctx, annot, 1, &q);
            [self setColor:annot r:r g:g b:b];
            pdf_update_annot(_ctx, annot);
            ok = YES;
        }
        fz_catch(_ctx) { ok = NO; }
        if (ok) fz_try(_ctx) { pdf_update_page(_ctx, page); } fz_catch(_ctx) {}
        [self endOp:ok];
    }
    if (!ok) _lastError = @"addMarkup failed";
    [_lock unlock];
    return ok;
}

- (BOOL)addInkOnPage:(NSInteger)index
              points:(NSArray<NSValue *> *)points
                 red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
               width:(CGFloat)width {
    if (points.count < 2) return NO;
    [_lock lock];
    BOOL ok = NO;

    NSUInteger n = points.count;
    fz_point *pts = malloc(sizeof(fz_point) * n);
    for (NSUInteger i = 0; i < n; i++) {
        CGPoint p = points[i].CGPointValue;
        pts[i].x = (float)p.x;
        pts[i].y = (float)p.y;
    }

    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Draw"];
        fz_try(_ctx) {
            pdf_annot *annot = pdf_create_annot(_ctx, page, PDF_ANNOT_INK);
            pdf_set_annot_border_width(_ctx, annot, (float)width);
            [self setColor:annot r:r g:g b:b];
            pdf_add_annot_ink_list(_ctx, annot, (int)n, pts);
            pdf_update_annot(_ctx, annot);
            pdf_update_page(_ctx, page);
            ok = YES;
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    free(pts);
    if (!ok) _lastError = @"addInk failed";
    [_lock unlock];
    return ok;
}

- (BOOL)addSquareOnPage:(NSInteger)index
                   rect:(CGRect)rect
                    red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
                  width:(CGFloat)width {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Box"];
        fz_try(_ctx) {
            pdf_annot *annot = pdf_create_annot(_ctx, page, PDF_ANNOT_SQUARE);
            fz_rect rr = fz_make_rect(rect.origin.x, rect.origin.y,
                                      rect.origin.x + rect.size.width,
                                      rect.origin.y + rect.size.height);
            pdf_set_annot_rect(_ctx, annot, rr);
            pdf_set_annot_border_width(_ctx, annot, (float)width);
            [self setColor:annot r:r g:g b:b];
            pdf_update_annot(_ctx, annot);
            pdf_update_page(_ctx, page);
            ok = YES;
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"addSquare failed";
    [_lock unlock];
    return ok;
}

- (BOOL)addCircleOnPage:(NSInteger)index
                   rect:(CGRect)rect
                    red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
                  width:(CGFloat)width {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Circle"];
        fz_try(_ctx) {
            pdf_annot *annot = pdf_create_annot(_ctx, page, PDF_ANNOT_CIRCLE);
            fz_rect rr = fz_make_rect(rect.origin.x, rect.origin.y,
                                      rect.origin.x + rect.size.width,
                                      rect.origin.y + rect.size.height);
            pdf_set_annot_rect(_ctx, annot, rr);
            pdf_set_annot_border_width(_ctx, annot, (float)width);
            [self setColor:annot r:r g:g b:b];
            pdf_update_annot(_ctx, annot);
            pdf_update_page(_ctx, page);
            ok = YES;
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"addCircle failed";
    [_lock unlock];
    return ok;
}

- (BOOL)addLineOnPage:(NSInteger)index
                 from:(CGPoint)pa to:(CGPoint)pb
                  red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
                width:(CGFloat)width arrow:(BOOL)arrow {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Line"];
        fz_try(_ctx) {
            pdf_annot *annot = pdf_create_annot(_ctx, page, PDF_ANNOT_LINE);
            pdf_set_annot_line(_ctx, annot, fz_make_point(pa.x, pa.y), fz_make_point(pb.x, pb.y));
            pdf_set_annot_border_width(_ctx, annot, (float)width);
            if (arrow)
                pdf_set_annot_line_ending_styles(_ctx, annot, PDF_ANNOT_LE_NONE, PDF_ANNOT_LE_OPEN_ARROW);
            [self setColor:annot r:r g:g b:b];
            pdf_update_annot(_ctx, annot);
            pdf_update_page(_ctx, page);
            ok = YES;
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"addLine failed";
    [_lock unlock];
    return ok;
}

- (BOOL)addTextOnPage:(NSInteger)index
                point:(CGPoint)point
                 text:(NSString *)text
             fontSize:(CGFloat)fontSize
                  red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b {
    [_lock lock];
    BOOL ok = NO;
    const char *ctext = text.UTF8String ?: "";
    // Estimate a box big enough for the text.
    CGFloat boxW = MAX(120.0, (CGFloat)strlen(ctext) * fontSize * 0.5);
    CGFloat boxH = fontSize * 1.6 + 8.0;

    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Note"];
        fz_try(_ctx) {
            pdf_annot *annot = pdf_create_annot(_ctx, page, PDF_ANNOT_FREE_TEXT);
            fz_rect rr = fz_make_rect(point.x, point.y, point.x + boxW, point.y + boxH);
            pdf_set_annot_rect(_ctx, annot, rr);
            float c[3] = { (float)r, (float)g, (float)b };
            pdf_set_annot_default_appearance(_ctx, annot, "Helv", (float)fontSize, 3, c);
            pdf_set_annot_contents(_ctx, annot, ctext);
            pdf_update_annot(_ctx, annot);
            pdf_update_page(_ctx, page);
            ok = YES;
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"addText failed";
    [_lock unlock];
    return ok;
}

- (BOOL)addImageStampOnPage:(NSInteger)index
                      point:(CGPoint)point
                  imageData:(NSData *)data
                    maxSize:(CGFloat)maxSize {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page && data.length) {
        [self beginOp:"Image"];
        fz_buffer *imgbuf = NULL; fz_image *image = NULL;
        pdf_obj *imgref = NULL, *res = NULL; fz_buffer *contents = NULL;
        fz_var(imgbuf); fz_var(image); fz_var(imgref); fz_var(res); fz_var(contents);
        fz_try(_ctx) {
            imgbuf = fz_new_buffer_from_copied_data(_ctx, data.bytes, data.length);
            image = fz_new_image_from_buffer(_ctx, imgbuf);
            float iw = (float)image->w, ih = (float)image->h;
            float aspect = (iw > 0 && ih > 0) ? ih / iw : 1.0f;
            float w = (float)maxSize, h = w * aspect;
            if (h > (float)maxSize) { h = (float)maxSize; w = h / MAX(aspect, 0.0001f); }
            pdf_annot *annot = pdf_create_annot(_ctx, page, PDF_ANNOT_STAMP);
            fz_rect rr = fz_make_rect(point.x, point.y, point.x + w, point.y + h);
            pdf_set_annot_rect(_ctx, annot, rr);
            // The annotation's appearance IS the image, so it stays a movable/
            // resizable annotation rather than being flattened into the page.
            imgref = pdf_add_image(_ctx, _pdf, image);
            res = pdf_new_dict(_ctx, _pdf, 1);
            pdf_obj *xobj = pdf_dict_put_dict(_ctx, res, PDF_NAME(XObject), 1);
            pdf_dict_puts(_ctx, xobj, "Im", imgref);
            contents = fz_new_buffer(_ctx, 64);
            fz_append_printf(_ctx, contents, "q %g 0 0 %g 0 0 cm /Im Do Q\n", w, h);
            pdf_set_annot_appearance(_ctx, annot, "N", NULL, fz_identity,
                                     fz_make_rect(0, 0, w, h), res, contents);
            pdf_update_page(_ctx, page);
            ok = YES;
        }
        fz_always(_ctx) {
            if (contents) fz_drop_buffer(_ctx, contents);
            if (res) pdf_drop_obj(_ctx, res);
            if (imgref) pdf_drop_obj(_ctx, imgref);
            if (image) fz_drop_image(_ctx, image);
            if (imgbuf) fz_drop_buffer(_ctx, imgbuf);
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"addImageStamp failed";
    [_lock unlock];
    return ok;
}

- (BOOL)addWhiteoutOnPage:(NSInteger)index rect:(CGRect)rect {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Whiteout"];
        fz_try(_ctx) {
            pdf_annot *annot = pdf_create_annot(_ctx, page, PDF_ANNOT_SQUARE);
            fz_rect rr = fz_make_rect(rect.origin.x, rect.origin.y,
                                      rect.origin.x + rect.size.width,
                                      rect.origin.y + rect.size.height);
            pdf_set_annot_rect(_ctx, annot, rr);
            float white[3] = { 1.0f, 1.0f, 1.0f };
            pdf_set_annot_interior_color(_ctx, annot, 3, white);   // opaque white fill
            pdf_set_annot_color(_ctx, annot, 3, white);            // border same as fill (no visible edge)
            pdf_set_annot_border_width(_ctx, annot, 0.0f);
            pdf_set_annot_opacity(_ctx, annot, 1.0f);
            pdf_update_annot(_ctx, annot);
            pdf_update_page(_ctx, page);
            ok = YES;
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"addWhiteout failed";
    [_lock unlock];
    return ok;
}

- (BOOL)addPolygonOnPage:(NSInteger)index
                  points:(NSArray<NSValue *> *)points
                     red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
                   width:(CGFloat)width
                   cloud:(BOOL)cloud {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page && points.count >= 2) {
        [self beginOp:"Polygon"];
        fz_try(_ctx) {
            pdf_annot *annot = pdf_create_annot(_ctx, page, PDF_ANNOT_POLYGON);
            for (NSValue *v in points) {
                CGPoint p = v.CGPointValue;
                pdf_add_annot_vertex(_ctx, annot, fz_make_point((float)p.x, (float)p.y));
            }
            [self setColor:annot r:r g:g b:b];
            pdf_set_annot_border_width(_ctx, annot, (float)MAX(width, 1.0));
            if (cloud) pdf_set_annot_border_effect(_ctx, annot, PDF_BORDER_EFFECT_CLOUDY);
            pdf_update_annot(_ctx, annot);
            pdf_update_page(_ctx, page);
            ok = YES;
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"addPolygon failed";
    [_lock unlock];
    return ok;
}

// MARK: - Existing-annotation manipulation (select / move / resize / delete)

/// Walk to the i-th annotation in a page's list (NULL if out of range).
static pdf_annot *mu_annot_at(fz_context *ctx, pdf_page *page, NSInteger i) {
    NSInteger k = 0;
    for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a)) {
        if (k == i) return a;
        k++;
    }
    return NULL;
}

/// Every annotation we let the user draw is now freely resizable — box-defined
/// kinds via /Rect, geometry kinds (line / ink / markup quads / polygon) by
/// scaling their defining points (see mu_scale_annot).
static BOOL mu_annot_resizable(enum pdf_annot_type t) {
    return t == PDF_ANNOT_STAMP || t == PDF_ANNOT_SQUARE ||
           t == PDF_ANNOT_CIRCLE || t == PDF_ANNOT_FREE_TEXT ||
           t == PDF_ANNOT_LINE || t == PDF_ANNOT_INK ||
           t == PDF_ANNOT_POLYGON || t == PDF_ANNOT_POLY_LINE ||
           t == PDF_ANNOT_HIGHLIGHT || t == PDF_ANNOT_UNDERLINE ||
           t == PDF_ANNOT_STRIKE_OUT || t == PDF_ANNOT_SQUIGGLY;
}

/// Bounding box of an annotation's DEFINING GEOMETRY (ink stroke vertices / line
/// endpoints / polygon vertices). MuPDF can leave ink's /Rect (and its appearance
/// bounds) degenerate, which would hide a freshly-drawn stroke from selection — this
/// recovers a real box from the points. Empty rect for kinds this doesn't apply to.
static fz_rect mu_annot_geom_bounds(fz_context *ctx, pdf_annot *a) {
    enum pdf_annot_type t = pdf_annot_type(ctx, a);
    fz_rect r = fz_empty_rect;
    BOOL any = NO;
    fz_var(r); fz_var(any);
#define MU_INC(P) do { fz_point _p = (P); if (!any) { r = fz_make_rect(_p.x,_p.y,_p.x,_p.y); any = YES; } else r = fz_include_point_in_rect(r, _p); } while (0)
    fz_try(ctx) {
        if (t == PDF_ANNOT_INK) {
            int ns = pdf_annot_ink_list_count(ctx, a);
            for (int s = 0; s < ns; s++) {
                int cnt = pdf_annot_ink_list_stroke_count(ctx, a, s);
                for (int v = 0; v < cnt; v++) MU_INC(pdf_annot_ink_list_stroke_vertex(ctx, a, s, v));
            }
        } else if (t == PDF_ANNOT_LINE) {
            fz_point p0, p1; pdf_annot_line(ctx, a, &p0, &p1); MU_INC(p0); MU_INC(p1);
        } else if (t == PDF_ANNOT_POLYGON || t == PDF_ANNOT_POLY_LINE) {
            int nv = pdf_annot_vertex_count(ctx, a);
            for (int k = 0; k < nv; k++) MU_INC(pdf_annot_vertex(ctx, a, k));
        } else if (t == PDF_ANNOT_HIGHLIGHT || t == PDF_ANNOT_UNDERLINE ||
                   t == PDF_ANNOT_STRIKE_OUT || t == PDF_ANNOT_SQUIGGLY) {
            int nq = pdf_annot_quad_point_count(ctx, a);
            for (int k = 0; k < nq; k++) {
                fz_quad q = pdf_annot_quad_point(ctx, a, k);
                MU_INC(q.ul); MU_INC(q.ur); MU_INC(q.ll); MU_INC(q.lr);
            }
        }
    }
    fz_catch(ctx) { any = NO; }
#undef MU_INC
    return any ? r : fz_empty_rect;
}

/// Translate ANY annotation by (dx,dy) page points — moves the defining geometry
/// (line endpoints / ink strokes / markup quads / polygon vertices) for geometry
/// annotations, or the /Rect for box-defined ones (stamp/square/circle/free-text).
static void mu_translate_annot(fz_context *ctx, pdf_annot *a, float dx, float dy) {
    enum pdf_annot_type t = pdf_annot_type(ctx, a);
    if (t == PDF_ANNOT_LINE) {
        fz_point p0, p1;
        pdf_annot_line(ctx, a, &p0, &p1);
        p0.x += dx; p0.y += dy; p1.x += dx; p1.y += dy;
        pdf_set_annot_line(ctx, a, p0, p1);
    } else if (t == PDF_ANNOT_HIGHLIGHT || t == PDF_ANNOT_UNDERLINE ||
               t == PDF_ANNOT_STRIKE_OUT || t == PDF_ANNOT_SQUIGGLY) {
        int nq = pdf_annot_quad_point_count(ctx, a);
        fz_quad *qs = NULL;
        fz_var(qs);
        fz_try(ctx) {
            qs = fz_malloc_array(ctx, nq, fz_quad);
            for (int k = 0; k < nq; k++) {
                fz_quad q = pdf_annot_quad_point(ctx, a, k);
                q.ul.x += dx; q.ul.y += dy; q.ur.x += dx; q.ur.y += dy;
                q.ll.x += dx; q.ll.y += dy; q.lr.x += dx; q.lr.y += dy;
                qs[k] = q;
            }
            pdf_set_annot_quad_points(ctx, a, nq, qs);
        }
        fz_always(ctx) { fz_free(ctx, qs); }
        fz_catch(ctx) { fz_rethrow(ctx); }
    } else if (t == PDF_ANNOT_INK) {
        int ns = pdf_annot_ink_list_count(ctx, a);
        int *counts = NULL; fz_point **strokes = NULL;
        fz_var(counts); fz_var(strokes);
        fz_try(ctx) {
            counts = fz_malloc_array(ctx, ns, int);
            strokes = fz_calloc(ctx, ns, sizeof(fz_point *));
            for (int s = 0; s < ns; s++) {
                int cnt = pdf_annot_ink_list_stroke_count(ctx, a, s);
                counts[s] = cnt;
                strokes[s] = fz_malloc_array(ctx, cnt, fz_point);
                for (int v = 0; v < cnt; v++) {
                    fz_point p = pdf_annot_ink_list_stroke_vertex(ctx, a, s, v);
                    p.x += dx; p.y += dy; strokes[s][v] = p;
                }
            }
            pdf_clear_annot_ink_list(ctx, a);
            for (int s = 0; s < ns; s++) pdf_add_annot_ink_list(ctx, a, counts[s], strokes[s]);
        }
        fz_always(ctx) {
            if (strokes) { for (int s = 0; s < ns; s++) fz_free(ctx, strokes[s]); fz_free(ctx, strokes); }
            fz_free(ctx, counts);
        }
        fz_catch(ctx) { fz_rethrow(ctx); }
    } else if (t == PDF_ANNOT_POLYGON || t == PDF_ANNOT_POLY_LINE) {
        int nv = pdf_annot_vertex_count(ctx, a);
        for (int k = 0; k < nv; k++) {
            fz_point v = pdf_annot_vertex(ctx, a, k);
            v.x += dx; v.y += dy;
            pdf_set_annot_vertex(ctx, a, k, v);
        }
    } else {
        fz_rect r = pdf_annot_rect(ctx, a);
        r.x0 += dx; r.x1 += dx; r.y0 += dy; r.y1 += dy;
        pdf_set_annot_rect(ctx, a, r);
    }
}

/// Resize ANY annotation: maps its defining geometry from `oldR` to `newR`
/// (line endpoints / ink strokes / markup quads / polygon vertices) so the shape
/// scales with the box. Box-defined kinds just take the new /Rect.
static void mu_scale_annot(fz_context *ctx, pdf_annot *a, fz_rect oldR, fz_rect newR) {
    enum pdf_annot_type t = pdf_annot_type(ctx, a);
    float ow = oldR.x1 - oldR.x0, oh = oldR.y1 - oldR.y0;
    if (ow < 0.5f) ow = 0.5f;
    if (oh < 0.5f) oh = 0.5f;
    float sx = (newR.x1 - newR.x0) / ow, sy = (newR.y1 - newR.y0) / oh;
#define MUMX(X) (newR.x0 + ((X) - oldR.x0) * sx)
#define MUMY(Y) (newR.y0 + ((Y) - oldR.y0) * sy)
    if (t == PDF_ANNOT_LINE) {
        fz_point p0, p1;
        pdf_annot_line(ctx, a, &p0, &p1);
        pdf_set_annot_line(ctx, a, fz_make_point(MUMX(p0.x), MUMY(p0.y)),
                                   fz_make_point(MUMX(p1.x), MUMY(p1.y)));
    } else if (t == PDF_ANNOT_HIGHLIGHT || t == PDF_ANNOT_UNDERLINE ||
               t == PDF_ANNOT_STRIKE_OUT || t == PDF_ANNOT_SQUIGGLY) {
        int nq = pdf_annot_quad_point_count(ctx, a);
        fz_quad *qs = NULL; fz_var(qs);
        fz_try(ctx) {
            qs = fz_malloc_array(ctx, nq, fz_quad);
            for (int k = 0; k < nq; k++) {
                fz_quad q = pdf_annot_quad_point(ctx, a, k);
                q.ul = fz_make_point(MUMX(q.ul.x), MUMY(q.ul.y));
                q.ur = fz_make_point(MUMX(q.ur.x), MUMY(q.ur.y));
                q.ll = fz_make_point(MUMX(q.ll.x), MUMY(q.ll.y));
                q.lr = fz_make_point(MUMX(q.lr.x), MUMY(q.lr.y));
                qs[k] = q;
            }
            pdf_set_annot_quad_points(ctx, a, nq, qs);
        }
        fz_always(ctx) { fz_free(ctx, qs); }
        fz_catch(ctx) { fz_rethrow(ctx); }
    } else if (t == PDF_ANNOT_INK) {
        int ns = pdf_annot_ink_list_count(ctx, a);
        int *counts = NULL; fz_point **strokes = NULL;
        fz_var(counts); fz_var(strokes);
        fz_try(ctx) {
            counts = fz_malloc_array(ctx, ns, int);
            strokes = fz_calloc(ctx, ns, sizeof(fz_point *));
            for (int s = 0; s < ns; s++) {
                int cnt = pdf_annot_ink_list_stroke_count(ctx, a, s);
                counts[s] = cnt;
                strokes[s] = fz_malloc_array(ctx, cnt, fz_point);
                for (int v = 0; v < cnt; v++) {
                    fz_point p = pdf_annot_ink_list_stroke_vertex(ctx, a, s, v);
                    strokes[s][v] = fz_make_point(MUMX(p.x), MUMY(p.y));
                }
            }
            pdf_clear_annot_ink_list(ctx, a);
            for (int s = 0; s < ns; s++) pdf_add_annot_ink_list(ctx, a, counts[s], strokes[s]);
        }
        fz_always(ctx) {
            if (strokes) { for (int s = 0; s < ns; s++) fz_free(ctx, strokes[s]); fz_free(ctx, strokes); }
            fz_free(ctx, counts);
        }
        fz_catch(ctx) { fz_rethrow(ctx); }
    } else if (t == PDF_ANNOT_POLYGON || t == PDF_ANNOT_POLY_LINE) {
        int nv = pdf_annot_vertex_count(ctx, a);
        for (int k = 0; k < nv; k++) {
            fz_point v = pdf_annot_vertex(ctx, a, k);
            pdf_set_annot_vertex(ctx, a, k, fz_make_point(MUMX(v.x), MUMY(v.y)));
        }
    } else {
        pdf_set_annot_rect(ctx, a, newR);
    }
#undef MUMX
#undef MUMY
}

- (NSArray<MuPageAnnot *> *)annotationsOnPage:(NSInteger)index {
    [_lock lock];
    NSMutableArray<MuPageAnnot *> *out = [NSMutableArray array];
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        fz_try(_ctx) {
            NSInteger i = 0;
            for (pdf_annot *a = pdf_first_annot(_ctx, page); a; a = pdf_next_annot(_ctx, a), i++) {
                enum pdf_annot_type t = pdf_annot_type(_ctx, a);
                if (t == PDF_ANNOT_WIDGET || t == PDF_ANNOT_LINK || t == PDF_ANNOT_POPUP) continue;
                // pdf_annot_rect can THROW on a freshly-drawn ink (it has no /Rect yet).
                // Read it per-annot so one throwing annot can't drop the WHOLE list, and
                // recover a box from the stroke geometry when the rect is missing/degenerate.
                fz_rect r = fz_empty_rect; BOOL haveRect = NO;
                fz_try(_ctx) {
                    fz_rect rr = pdf_annot_rect(_ctx, a);
                    if (rr.x1 - rr.x0 >= 0.5 && rr.y1 - rr.y0 >= 0.5) { r = rr; haveRect = YES; }
                }
                fz_catch(_ctx) { haveRect = NO; }
                if (!haveRect) {
                    fz_rect b = mu_annot_geom_bounds(_ctx, a);   // throw-safe; box from ink/line/polygon points
                    if (b.x1 - b.x0 >= 0.5 || b.y1 - b.y0 >= 0.5) {
                        float pad = 6.0f;   // give a thin/flat stroke a tappable area
                        r = fz_make_rect(b.x0 - pad, b.y0 - pad, b.x1 + pad, b.y1 + pad);
                        haveRect = YES;
                    }
                }
                if (!haveRect) continue;
                MuPageAnnot *m = [MuPageAnnot new];
                m.index = i;
                m.rect = CGRectMake(r.x0, r.y0, r.x1 - r.x0, r.y1 - r.y0);
                m.kind = (NSInteger)t;
                m.resizable = mu_annot_resizable(t);
                [out addObject:m];
            }
        }
        fz_catch(_ctx) { [out removeAllObjects]; }
    }
    [_lock unlock];
    return out;
}

- (BOOL)resizeAnnotation:(NSInteger)i onPage:(NSInteger)index rect:(CGRect)rect {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Resize annotation"];
        fz_try(_ctx) {
            pdf_annot *a = mu_annot_at(_ctx, page, i);
            if (a) {
                fz_rect r = fz_make_rect(rect.origin.x, rect.origin.y,
                                         rect.origin.x + rect.size.width,
                                         rect.origin.y + rect.size.height);
                // pdf_annot_rect can THROW for geometry subtypes (ink/line/markup) —
                // read it guarded and fall back to the geometry bounds, mirroring
                // annotationsOnPage (which is also where the canvas's rect came from).
                fz_rect oldR = fz_empty_rect; BOOL haveOld = NO;
                fz_var(oldR); fz_var(haveOld);
                fz_try(_ctx) {
                    fz_rect rr = pdf_annot_rect(_ctx, a);
                    if (rr.x1 - rr.x0 >= 0.5f && rr.y1 - rr.y0 >= 0.5f) { oldR = rr; haveOld = YES; }
                }
                fz_catch(_ctx) { haveOld = NO; }
                if (!haveOld) {
                    fz_rect b = mu_annot_geom_bounds(_ctx, a);
                    float pad = 6.0f;   // same pad annotationsOnPage applied to the reported rect
                    oldR = fz_make_rect(b.x0 - pad, b.y0 - pad, b.x1 + pad, b.y1 + pad);
                }
                mu_scale_annot(_ctx, a, oldR, r);   // scales geometry kinds; sets /Rect for box kinds
                pdf_update_annot(_ctx, a);
                pdf_update_page(_ctx, page);
                ok = YES;
            }
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"setAnnotation failed";
    [_lock unlock];
    return ok;
}

- (BOOL)moveAnnotation:(NSInteger)i onPage:(NSInteger)index by:(CGPoint)delta {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Move annotation"];
        fz_try(_ctx) {
            pdf_annot *a = mu_annot_at(_ctx, page, i);
            if (a) {
                mu_translate_annot(_ctx, a, (float)delta.x, (float)delta.y);
                pdf_update_annot(_ctx, a);
                pdf_update_page(_ctx, page);
                ok = YES;
            }
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"moveAnnotation failed";
    [_lock unlock];
    return ok;
}

- (BOOL)deleteAnnotation:(NSInteger)i onPage:(NSInteger)index {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Delete annotation"];
        fz_try(_ctx) {
            pdf_annot *a = mu_annot_at(_ctx, page, i);
            if (a) {
                pdf_delete_annot(_ctx, page, a);
                pdf_update_page(_ctx, page);
                ok = YES;
            }
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"deleteAnnotation failed";
    [_lock unlock];
    return ok;
}

// Sticky-note comment: a PDF_ANNOT_TEXT icon at `point` carrying `text` (shown in a
// popup by readers). The icon is a fixed ~22pt size anchored at the point.
- (BOOL)addNoteOnPage:(NSInteger)index point:(CGPoint)point text:(NSString *)text {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Note"];
        fz_try(_ctx) {
            pdf_annot *annot = pdf_create_annot(_ctx, page, PDF_ANNOT_TEXT);
            fz_rect rr = fz_make_rect(point.x, point.y, point.x + 22, point.y + 22);
            pdf_set_annot_rect(_ctx, annot, rr);
            pdf_set_annot_icon_name(_ctx, annot, "Note");
            if (text.length) pdf_set_annot_contents(_ctx, annot, text.UTF8String);
            [self setColor:annot r:1.0 g:0.80 b:0.0];   // yellow note
            pdf_update_annot(_ctx, annot);
            pdf_update_page(_ctx, page);
            ok = YES;
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"addNote failed";
    [_lock unlock];
    return ok;
}

// Recolour (and re-stroke) an existing annotation in place — for the "restyle selected"
// control. Border width is applied defensively (markup annots have no stroke width).
- (BOOL)restyleAnnotation:(NSInteger)i onPage:(NSInteger)index
                      red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b width:(CGFloat)width {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Restyle"];
        fz_try(_ctx) {
            pdf_annot *a = mu_annot_at(_ctx, page, i);
            if (a) {
                float c[3] = { (float)r, (float)g, (float)b };
                if (pdf_annot_type(_ctx, a) == PDF_ANNOT_FREE_TEXT) {
                    // Free text: /C would paint a coloured BACKGROUND box — what the
                    // user means is the text itself, which lives in /DA. The stroke
                    // slider doubles as a font-size control here.
                    const char *font = "Helv"; float size = 14; int n = 0; float old[4] = {0, 0, 0, 1};
                    fz_try(_ctx) { pdf_annot_default_appearance(_ctx, a, &font, &size, &n, old); }
                    fz_catch(_ctx) {}
                    if (width > 0) size = 8.0f + 3.0f * (float)width;
                    pdf_set_annot_default_appearance(_ctx, a, font ? font : "Helv",
                                                     size > 0 ? size : 14, 3, c);
                } else {
                    pdf_set_annot_color(_ctx, a, 3, c);
                    if (width > 0) { fz_try(_ctx) { pdf_set_annot_border_width(_ctx, a, (float)width); } fz_catch(_ctx) {} }
                }
                pdf_update_annot(_ctx, a);
                pdf_update_page(_ctx, page);
                ok = YES;
            }
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"restyleAnnotation failed";
    [_lock unlock];
    return ok;
}

- (NSString *)annotContents:(NSInteger)i onPage:(NSInteger)index {
    [_lock lock];
    NSString *out = @"";
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        fz_try(_ctx) {
            pdf_annot *a = mu_annot_at(_ctx, page, i);
            const char *c = a ? pdf_annot_contents(_ctx, a) : NULL;
            if (c) out = [NSString stringWithUTF8String:c] ?: @"";
        }
        fz_catch(_ctx) {}
    }
    [_lock unlock];
    return out;
}

- (BOOL)editFreeText:(NSInteger)i onPage:(NSInteger)index text:(NSString *)text {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"EditText"];
        fz_try(_ctx) {
            pdf_annot *a = mu_annot_at(_ctx, page, i);
            if (a && pdf_annot_type(_ctx, a) == PDF_ANNOT_FREE_TEXT) {
                pdf_set_annot_contents(_ctx, a, text.UTF8String ?: "");
                pdf_update_annot(_ctx, a);
                pdf_update_page(_ctx, page);
                ok = YES;
            }
        }
        fz_catch(_ctx) { ok = NO; }
        [self endOp:ok];
    }
    if (!ok) _lastError = @"editFreeText failed";
    [_lock unlock];
    return ok;
}

// Drops a cached page so the next render re-reads modified content. _lock held.
- (void)invalidatePage:(NSInteger)index {
    NSValue *v = _pageCache[@(index)];
    if (v) {
        fz_drop_page(_ctx, (fz_page *)v.pointerValue);
        [_pageCache removeObjectForKey:@(index)];
    }
}

// Loads + embeds the bundled TTF `fontFile` (basename, no extension) as a CID
// font, caches it, and ensures the page /Font resources expose it. Returns the
// fz_font (for glyph encoding) and a PDF resource name. Falls back to base14
// Helvetica if the file is missing. Call inside fz_try with _lock held.
- (fz_font *)ensureFont:(NSString *)fontFile onPage:(pdf_page *)page outRes:(char *)resBuf {
    if (fontFile.length == 0) fontFile = @"Arimo-Regular";
    // Resource name derived from the file (strip '-').
    NSString *res = [@"F" stringByAppendingString:
                     [fontFile stringByReplacingOccurrencesOfString:@"-" withString:@""]];
    strncpy(resBuf, res.UTF8String, 31); resBuf[31] = 0;

    fz_font *font = NULL;
    pdf_obj *fontref = NULL;
    NSValue *fv = _embFont[fontFile];
    if (fv) {
        font = (fz_font *)fv.pointerValue;
        fontref = (pdf_obj *)_embRef[fontFile].pointerValue;
    } else {
        NSString *path = [[NSBundle mainBundle] pathForResource:fontFile ofType:@"ttf"];
        if (path) {
            font = fz_new_font_from_file(_ctx, NULL, path.fileSystemRepresentation, 0, 0);
            fontref = pdf_add_cid_font(_ctx, _pdf, font);  // embeds + Identity-H + ToUnicode
        } else {
            font = fz_new_base14_font(_ctx, "Helvetica");
            fontref = pdf_add_simple_font(_ctx, _pdf, font, PDF_SIMPLE_ENCODING_LATIN);
        }
        _embFont[fontFile] = [NSValue valueWithPointer:font];
        _embRef[fontFile]  = [NSValue valueWithPointer:pdf_keep_obj(_ctx, fontref)];
        pdf_drop_obj(_ctx, fontref);
        fontref = (pdf_obj *)_embRef[fontFile].pointerValue;
    }

    pdf_obj *pres = pdf_page_resources(_ctx, page);
    pdf_obj *fonts = pdf_dict_get(_ctx, pres, PDF_NAME(Font));
    if (!fonts) fonts = pdf_dict_put_dict(_ctx, pres, PDF_NAME(Font), 1);
    pdf_dict_puts(_ctx, fonts, resBuf, fontref);
    return font;
}

// Whether a font is a CID (Type0) embedded font vs a base14 simple font —
// determines how the text operand is encoded.
static BOOL fontIsCID(fz_context *ctx, fz_font *font) {
    return fz_font_ft_face(ctx, font) != NULL; // TTFs loaded from file have an FT face
}

// A rune we can write as a single literal byte into a WinAnsi simple font: ASCII
// 0x20-0x7E (identical) and 0xA0-0xFF (Latin-1 == WinAnsi). The 0x80-0x9F band
// differs between Latin-1 and WinAnsi, so it's excluded.
static BOOL runeIsWinAnsiLiteral(int rune) {
    return (rune >= 0x20 && rune <= 0x7E) || (rune >= 0xA0 && rune <= 0xFF);
}

// Append a finished content-stream buffer to the page /Contents (consumes `buf`).
- (void)pushContentBuffer:(fz_buffer *)buf onPage:(pdf_page *)page {
    pdf_obj *newref = pdf_add_stream(_ctx, _pdf, buf, NULL, 0);
    fz_drop_buffer(_ctx, buf);
    pdf_obj *contents = pdf_dict_get(_ctx, page->obj, PDF_NAME(Contents));
    if (pdf_is_array(_ctx, contents)) {
        pdf_array_push_drop(_ctx, contents, newref);
    } else {
        pdf_obj *arr = pdf_new_array(_ctx, _pdf, 2);
        if (contents) pdf_array_push(_ctx, arr, contents);   // skip NULL when the page had no /Contents
        pdf_array_push_drop(_ctx, arr, newref);
        pdf_dict_put_drop(_ctx, page->obj, PDF_NAME(Contents), arr);
    }
}

// Writes `text` as real page content at `baseline` using the bundled embedded
// TTF `fontFile`. Unicode-safe: glyph-encoded (Identity-H) for embedded fonts.
- (void)writeContentText:(pdf_page *)page
                baseline:(fz_point)baseline
                    text:(const char *)text
                    size:(float)size
                fontFile:(NSString *)fontFile
                       r:(float)r g:(float)g b:(float)b {
    char resBuf[32];
    fz_font *font = [self ensureFont:fontFile onPage:page outRes:resBuf];
    [self emitText:page baseline:baseline text:text size:size font:font res:resBuf r:r g:g b:b];
}

// Shared text-emit: lay `text` into a new content stream at `baseline` using the
// already-resolved `font` (resource name `resBuf` must already be in /Font).
- (void)emitText:(pdf_page *)page
        baseline:(fz_point)baseline
            text:(const char *)text
            size:(float)size
            font:(fz_font *)font
             res:(const char *)resBuf
               r:(float)r g:(float)g b:(float)b {
    fz_matrix ctm; pdf_page_transform(_ctx, page, NULL, &ctm);
    fz_point p = fz_transform_point(baseline, fz_invert_matrix(ctm));

    fz_buffer *buf = fz_new_buffer(_ctx, 256);
    fz_append_printf(_ctx, buf, "q BT /%s %g Tf %g %g %g rg %g %g Td ",
                     resBuf, size, r, g, b, p.x, p.y);
    if (fontIsCID(_ctx, font)) {
        // Identity-H: operand is a hex string of 2-byte glyph ids.
        fz_append_string(_ctx, buf, "<");
        const char *s = text; int rune; char hx[8];
        while (*s) {
            s += fz_chartorune(&rune, s);
            int gid = fz_encode_character(_ctx, font, rune);
            snprintf(hx, sizeof(hx), "%04x", gid);
            fz_append_string(_ctx, buf, hx);
        }
        fz_append_string(_ctx, buf, "> Tj ET Q\n");
    } else {
        fz_append_pdf_string(_ctx, buf, text);
        fz_append_string(_ctx, buf, " Tj ET Q\n");
    }
    [self pushContentBuffer:buf onPage:page];
}

// Writes `text` referencing the page's OWN existing font resource `resKey` as a
// literal WinAnsi string — reusing the document's real font (exact weight/shape),
// with NO re-embedding or glyph-id re-encoding (which corrupts subset fonts). The
// caller guarantees `resKey` is a simple WinAnsi font that covers every rune.
- (void)emitOriginalText:(pdf_page *)page
                baseline:(fz_point)baseline
                    text:(const char *)text
                    size:(float)size
                  resKey:(const char *)resKey
                       r:(float)r g:(float)g b:(float)b {
    fz_matrix ctm; pdf_page_transform(_ctx, page, NULL, &ctm);
    fz_point p = fz_transform_point(baseline, fz_invert_matrix(ctm));

    fz_buffer *buf = fz_new_buffer(_ctx, 256);
    fz_append_printf(_ctx, buf, "q BT /%s %g Tf %g %g %g rg %g %g Td (",
                     resKey, size, r, g, b, p.x, p.y);
    const char *s = text; int rune;
    while (*s) {
        s += fz_chartorune(&rune, s);
        unsigned char byte = (unsigned char)rune;       // WinAnsi == Latin-1 byte here
        if (byte == '(' || byte == ')' || byte == '\\') fz_append_byte(_ctx, buf, '\\');
        fz_append_byte(_ctx, buf, byte);
    }
    fz_append_string(_ctx, buf, ") Tj ET Q\n");
    [self pushContentBuffer:buf onPage:page];
}

// Scans the page text ONCE (before redaction) and returns the dominant font in
// `rect` (retained — caller fz_drop_font's it; for coverage checks only, never
// re-embedded). Also clamps `*redact` vertically to the gaps between the edited
// line and its nearest horizontally-overlapping neighbours, so redacting one line
// of a tightly-packed block (10pt lines, 10pt font) doesn't delete the lines above
// and below it. Returns NULL if no text is found in `rect`.
- (fz_font *)keptDominantFontInRect:(fz_rect)rect onPDFPage:(pdf_page *)page clampRedact:(fz_rect *)redact {
    fz_font *best = NULL;
    fz_stext_page *stext = NULL;
    fz_try(_ctx) {
        fz_stext_options opts = { 0 };
        stext = fz_new_stext_page_from_page(_ctx, (fz_page *)page, &opts);
        fz_font *cand[16]; int cnt[16]; int ncand = 0;
        float aboveBottom = -1e9f, belowTop = 1e9f;   // nearest neighbour edges
        for (fz_stext_block *b = stext->first_block; b; b = b->next) {
            if (b->type != FZ_STEXT_BLOCK_TEXT) continue;
            for (fz_stext_line *line = b->u.t.first_line; line; line = line->next) {
                // Font tally for glyph coverage.
                for (fz_stext_char *ch = line->first_char; ch; ch = ch->next) {
                    if (ch->c <= 32 || !ch->font) continue;
                    if (ch->origin.x < rect.x0 - 2 || ch->origin.x > rect.x1 + 2 ||
                        ch->origin.y < rect.y0 - 4 || ch->origin.y > rect.y1 + 4) continue;
                    int j = -1;
                    for (int k = 0; k < ncand; k++) if (cand[k] == ch->font) { j = k; break; }
                    if (j < 0 && ncand < 16) { j = ncand++; cand[j] = ch->font; cnt[j] = 0; }
                    if (j >= 0) cnt[j]++;
                }
                // Neighbour detection: a line that shares a horizontal column AND sits
                // ENTIRELY above the edited line's top (or below its bottom). A line that
                // vertically OVERLAPS the edited rect is a stray duplicate (old-build
                // damage), NOT a neighbour — it must stay redactable so the edit cleans
                // it instead of preserving it.
                fz_rect lb = line->bbox;
                if (lb.x1 <= rect.x0 + 2 || lb.x0 >= rect.x1 - 2) continue;
                const float tol = 1.5f;
                if (lb.y1 <= rect.y0 + tol) { if (lb.y1 > aboveBottom) aboveBottom = lb.y1; }      // entirely above
                else if (lb.y0 >= rect.y1 - tol) { if (lb.y0 < belowTop) belowTop = lb.y0; }       // entirely below
            }
        }
        int bestCount = 0;
        for (int k = 0; k < ncand; k++) if (cnt[k] > bestCount) { bestCount = cnt[k]; best = cand[k]; }
        if (best) best = fz_keep_font(_ctx, best);

        if (redact) {
            if (aboveBottom > -1e8f && redact->y0 < aboveBottom) redact->y0 = aboveBottom;
            if (belowTop   <  1e8f && redact->y1 > belowTop)     redact->y1 = belowTop;
            if (redact->y1 < redact->y0) redact->y1 = redact->y0;   // guard
        }
    }
    fz_always(_ctx) { if (stext) fz_drop_stext_page(_ctx, stext); }
    fz_catch(_ctx) { best = NULL; }
    return best;
}

// The page /Font resource KEY of a SIMPLE (non-Type0) WinAnsi font whose BaseFont
// matches `wantName` (subset prefix ignored), or nil. Lets an edit reuse the very
// font resource the surrounding text uses — exact weight, zero re-embedding.
- (NSString *)simpleFontResKeyMatching:(NSString *)wantName onPage:(pdf_page *)page {
    if (wantName.length == 0) return nil;
    NSString *want = wantName;
    NSRange pl = [want rangeOfString:@"+"];
    if (pl.location != NSNotFound) want = [want substringFromIndex:pl.location + 1];
    want = want.lowercaseString;

    pdf_obj *pres = pdf_page_resources(_ctx, page);
    pdf_obj *fonts = pdf_dict_get(_ctx, pres, PDF_NAME(Font));
    if (!fonts) return nil;
    int n = pdf_dict_len(_ctx, fonts);
    for (int i = 0; i < n; i++) {
        pdf_obj *val = pdf_dict_get_val(_ctx, fonts, i);
        const char *subn = pdf_to_name(_ctx, pdf_dict_get(_ctx, val, PDF_NAME(Subtype)));
        if (subn && strcmp(subn, "Type0") == 0) continue;            // CID: not literal-safe
        // Require a plain /WinAnsiEncoding name (no Differences) so byte == WinAnsi code.
        const char *encn = pdf_to_name(_ctx, pdf_dict_get(_ctx, val, PDF_NAME(Encoding)));
        if (!encn || strcmp(encn, "WinAnsiEncoding") != 0) continue;
        const char *bfn = pdf_to_name(_ctx, pdf_dict_get(_ctx, val, PDF_NAME(BaseFont)));
        if (!bfn) continue;
        NSString *base = [NSString stringWithUTF8String:bfn];
        NSRange p2 = [base rangeOfString:@"+"];
        if (p2.location != NSNotFound) base = [base substringFromIndex:p2.location + 1];
        if (![base.lowercaseString isEqualToString:want]) continue;
        const char *keyn = pdf_to_name(_ctx, pdf_dict_get_key(_ctx, fonts, i));
        if (keyn) return [NSString stringWithUTF8String:keyn];
    }
    return nil;
}

- (BOOL)redactRegionOnPage:(NSInteger)index rect:(CGRect)rect {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Erase"];
        fz_try(_ctx) {
            fz_rect rr = fz_make_rect(rect.origin.x, rect.origin.y,
                                      rect.origin.x + rect.size.width,
                                      rect.origin.y + rect.size.height);
            pdf_annot *redact = pdf_create_annot(_ctx, page, PDF_ANNOT_REDACT);
            pdf_set_annot_rect(_ctx, redact, rr);
            pdf_update_annot(_ctx, redact);
            // Remove text, images AND fully-covered vector art (gradient-filled cards,
            // shapes). Without LINE_ART removal, Skia/Chrome PDFs keep their gradient
            // fills — which the editor reports as selectable blocks — so "delete"
            // would silently leave the visual behind.
            pdf_redact_options opts = { 0, PDF_REDACT_IMAGE_REMOVE,
                                        PDF_REDACT_LINE_ART_REMOVE_IF_COVERED,
                                        PDF_REDACT_TEXT_REMOVE };
            pdf_redact_page(_ctx, _pdf, page, &opts);
            ok = YES;
        }
        fz_catch(_ctx) { ok = NO; _lastError = @"redact failed"; }
        [self endOp:ok];
        if (ok) [self invalidatePage:index];
    }
    [_lock unlock];
    return ok;
}

- (NSArray<MuTextBlock *> *)textBlocksOnPage:(NSInteger)index {
    [_lock lock];
    NSMutableArray<MuTextBlock *> *result = [NSMutableArray array];
    fz_page *page = [self cachedPage:index];
    if (page) {
        fz_stext_page *stext = NULL;
        fz_try(_ctx) {
            // PRESERVE_IMAGES so picture blocks are emitted (otherwise stext drops
            // them and images can't be selected). One section per text line.
            fz_stext_options opts = { 0 };
            opts.flags = FZ_STEXT_PRESERVE_IMAGES;
            stext = fz_new_stext_page_from_page(_ctx, page, &opts);
            // ONE section PER LINE (like iLovePDF) — editing a line touches only
            // that line and preserves the rest of the document.
            for (fz_stext_block *b = stext->first_block; b; b = b->next) {
                // Image blocks become selectable sections too.
                if (b->type == FZ_STEXT_BLOCK_IMAGE) {
                    if ((b->bbox.x1 - b->bbox.x0) < 4 || (b->bbox.y1 - b->bbox.y0) < 4) continue;
                    MuTextBlock *img = [MuTextBlock new];
                    img.text = @"";
                    img.isImage = YES;
                    img.rect = CGRectMake(b->bbox.x0, b->bbox.y0,
                                          b->bbox.x1 - b->bbox.x0, b->bbox.y1 - b->bbox.y0);
                    img.fontName = @"";
                    [result addObject:img];
                    continue;
                }
                if (b->type != FZ_STEXT_BLOCK_TEXT) continue;
                for (fz_stext_line *line = b->u.t.first_line; line; line = line->next) {
                    if (!line->first_char) continue;

                    NSMutableString *text = [NSMutableString string];
                    float maxSize = 0;
                    int boldV = 0, italicV = 0, serifV = 0, monoV = 0, charCount = 0;
                    uint32_t firstColor = 0xFF000000; BOOL gotColor = NO;
                    NSString *fontName = nil;
                    fz_point baseline = line->first_char->origin;

                    char buf[8];
                    for (fz_stext_char *ch = line->first_char; ch; ch = ch->next) {
                        int n = fz_runetochar(buf, ch->c); buf[n] = 0;
                        [text appendString:[NSString stringWithUTF8String:buf] ?: @""];
                        if (ch->size > maxSize) maxSize = ch->size;
                        if (ch->c <= 32) continue;          // ignore spaces for style/color
                        charCount++;
                        if (ch->font) {
                            if (fz_font_is_bold(_ctx, ch->font))       boldV++;
                            if (fz_font_is_italic(_ctx, ch->font))     italicV++;
                            if (fz_font_is_serif(_ctx, ch->font))      serifV++;
                            if (fz_font_is_monospaced(_ctx, ch->font)) monoV++;
                            if (!fontName) {
                                const char *fn = fz_font_name(_ctx, ch->font);
                                if (fn) fontName = [NSString stringWithUTF8String:fn];
                            }
                        }
                        if (!gotColor) { firstColor = ch->argb; gotColor = YES; }
                    }

                    NSString *trimmed = [text stringByTrimmingCharactersInSet:
                                         [NSCharacterSet whitespaceCharacterSet]];
                    if (trimmed.length == 0 || charCount == 0) continue;

                    MuTextBlock *blk = [MuTextBlock new];
                    blk.text = trimmed;
                    blk.rect = CGRectMake(line->bbox.x0, line->bbox.y0,
                                          line->bbox.x1 - line->bbox.x0,
                                          line->bbox.y1 - line->bbox.y0);
                    blk.baseline = CGPointMake(baseline.x, baseline.y);
                    blk.fontSize = (maxSize > 0) ? maxSize : 12;
                    blk.bold   = boldV   * 2 > charCount;
                    blk.italic = italicV * 2 > charCount;
                    blk.serif  = serifV  * 2 > charCount;
                    blk.mono   = monoV   * 2 > charCount;
                    blk.fontName = fontName ?: @"";
                    blk.red   = ((firstColor >> 16) & 0xFF) / 255.0;
                    blk.green = ((firstColor >> 8)  & 0xFF) / 255.0;
                    blk.blue  = ( firstColor        & 0xFF) / 255.0;
                    [result addObject:blk];
                }
            }
        }
        fz_catch(_ctx) { [result removeAllObjects]; }
        if (stext) fz_drop_stext_page(_ctx, stext);
    }
    [_lock unlock];
    return result;
}

- (BOOL)replaceBlockOnPage:(NSInteger)index
                 blockRect:(CGRect)blockRect
                     lines:(NSArray<MuLineSpec *> *)lines
                  fontSize:(CGFloat)fontSize
                  fontFile:(NSString *)fontFile
          originalFontName:(NSString *)originalFontName
                       red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page) {
        [self beginOp:"Edit text"];
        fz_font *covFont = NULL;
        fz_try(_ctx) {
            fz_rect rr = fz_make_rect(blockRect.origin.x - 1, blockRect.origin.y - 1,
                                      blockRect.origin.x + blockRect.size.width + 1,
                                      blockRect.origin.y + blockRect.size.height + 2);
            // Preferred path: reuse the page's OWN font resource (exact weight, no
            // re-embed). Find it by name + sample the region's font for glyph coverage,
            // and clamp the redaction rect to the gaps between this line and its
            // neighbours — all BEFORE redacting (which removes the text we sample).
            fz_rect sampleR = fz_make_rect(blockRect.origin.x, blockRect.origin.y,
                                           blockRect.origin.x + blockRect.size.width,
                                           blockRect.origin.y + blockRect.size.height);
            covFont = [self keptDominantFontInRect:sampleR onPDFPage:page clampRedact:&rr];
            NSString *resKey = [self simpleFontResKeyMatching:originalFontName onPage:page];

            // Redact the (neighbour-clamped) original block region.
            pdf_annot *redact = pdf_create_annot(_ctx, page, PDF_ANNOT_REDACT);
            pdf_set_annot_rect(_ctx, redact, rr);
            pdf_update_annot(_ctx, redact);
            pdf_redact_options opts = { 0, 0, 0, PDF_REDACT_TEXT_REMOVE };
            pdf_redact_page(_ctx, _pdf, page, &opts);

            // The matched resource must still exist after redaction.
            const char *resKeyC = NULL;
            if (resKey) {
                pdf_obj *fonts = pdf_dict_get(_ctx, pdf_page_resources(_ctx, page), PDF_NAME(Font));
                if (pdf_dict_gets(_ctx, fonts, resKey.UTF8String)) resKeyC = resKey.UTF8String;
            }

            for (MuLineSpec *ls in lines) {
                const char *ctext = ls.text.UTF8String;
                if (!ctext || !ctext[0]) continue;
                fz_point bl = { (float)ls.x, (float)ls.baseline };

                // Use the original resource only if it covers every rune AND every
                // rune is a WinAnsi single-byte literal; otherwise the bundled clone
                // (which always renders correct glyphs, just a touch heavier).
                BOOL useOrig = (resKeyC != NULL && covFont != NULL);
                if (useOrig) {
                    const char *s = ctext; int rune;
                    while (*s) {
                        s += fz_chartorune(&rune, s);
                        if (rune > 32 && (!runeIsWinAnsiLiteral(rune) ||
                                          fz_encode_character(_ctx, covFont, rune) == 0)) {
                            useOrig = NO; break;
                        }
                    }
                }
                if (useOrig)
                    [self emitOriginalText:page baseline:bl text:ctext size:(float)fontSize
                                    resKey:resKeyC r:r g:g b:b];
                else
                    [self writeContentText:page baseline:bl text:ctext size:(float)fontSize
                                  fontFile:fontFile r:r g:g b:b];
            }
            ok = YES;
        }
        fz_catch(_ctx) {
            ok = NO;
            _lastError = [NSString stringWithFormat:@"replaceBlock failed: %s",
                          fz_caught_message(_ctx)];
        }
        if (covFont) fz_drop_font(_ctx, covFont);
        [self endOp:ok];
        if (ok) [self invalidatePage:index];
    }
    [_lock unlock];
    return ok;
}

#pragma mark - Journal helpers

// One discrete, undoable step per user action. Caller holds _lock.
- (void)beginOp:(const char *)name {
    if (_pdf) { fz_try(_ctx) { pdf_begin_operation(_ctx, _pdf, name); } fz_catch(_ctx) {} }
}
- (void)endOp:(BOOL)ok {
    if (_pdf) { fz_try(_ctx) {
        if (ok) pdf_end_operation(_ctx, _pdf); else pdf_abandon_operation(_ctx, _pdf);
    } fz_catch(_ctx) {} }
}
- (void)invalidateAllPages {
    for (NSValue *v in _pageCache.allValues) fz_drop_page(_ctx, (fz_page *)v.pointerValue);
    [_pageCache removeAllObjects];
}

- (void)enableJournal {
    [_lock lock];
    if (_pdf) { fz_try(_ctx) { pdf_enable_journal(_ctx, _pdf); } fz_catch(_ctx) {} }
    [_lock unlock];
}
- (BOOL)canUndo {
    [_lock lock]; BOOL r = NO;
    if (_pdf) { fz_try(_ctx) { r = pdf_can_undo(_ctx, _pdf) != 0; } fz_catch(_ctx) { r = NO; } }
    [_lock unlock]; return r;
}
- (BOOL)canRedo {
    [_lock lock]; BOOL r = NO;
    if (_pdf) { fz_try(_ctx) { r = pdf_can_redo(_ctx, _pdf) != 0; } fz_catch(_ctx) { r = NO; } }
    [_lock unlock]; return r;
}
// The journal can roll back the embedded-font objects the _embFont/_embRef caches
// point to — a later text edit would then reference a dead object. Drop the caches
// after any undo/redo; the next edit re-embeds the font cleanly.
- (void)dropFontCaches {
    for (NSValue *v in _embRef.allValues) {
        pdf_obj *o = (pdf_obj *)v.pointerValue;
        if (o) pdf_drop_obj(_ctx, o);
    }
    for (NSValue *v in _embFont.allValues) {
        fz_font *f = (fz_font *)v.pointerValue;
        if (f) fz_drop_font(_ctx, f);
    }
    [_embRef removeAllObjects];
    [_embFont removeAllObjects];
}

- (BOOL)undo {
    [_lock lock]; BOOL ok = NO;
    if (_pdf) {
        fz_try(_ctx) { if (pdf_can_undo(_ctx, _pdf)) { pdf_undo(_ctx, _pdf); ok = YES; } }
        fz_catch(_ctx) { ok = NO; }
        if (ok) { [self invalidateAllPages]; [self dropFontCaches]; }
    }
    [_lock unlock]; return ok;
}
- (BOOL)redo {
    [_lock lock]; BOOL ok = NO;
    if (_pdf) {
        fz_try(_ctx) { if (pdf_can_redo(_ctx, _pdf)) { pdf_redo(_ctx, _pdf); ok = YES; } }
        fz_catch(_ctx) { ok = NO; }
        if (ok) { [self invalidateAllPages]; [self dropFontCaches]; }
    }
    [_lock unlock]; return ok;
}

#pragma mark - Image replace

- (BOOL)replaceImageOnPage:(NSInteger)index rect:(CGRect)rect imageData:(NSData *)data {
    [_lock lock];
    BOOL ok = NO;
    pdf_page *page = [self cachedPDFPage:index];
    if (page && data.length > 0) {
        [self beginOp:"Replace image"];
        fz_buffer *imgbuf = NULL; fz_image *image = NULL;
        fz_try(_ctx) {
            // 1. Redact the original image out of the page.
            fz_rect rr = fz_make_rect(rect.origin.x, rect.origin.y,
                                      rect.origin.x + rect.size.width,
                                      rect.origin.y + rect.size.height);
            pdf_annot *redact = pdf_create_annot(_ctx, page, PDF_ANNOT_REDACT);
            pdf_set_annot_rect(_ctx, redact, rr);
            pdf_update_annot(_ctx, redact);
            pdf_redact_options ropts = { 0, PDF_REDACT_IMAGE_REMOVE,
                                         PDF_REDACT_LINE_ART_REMOVE_IF_COVERED, PDF_REDACT_TEXT_NONE };
            pdf_redact_page(_ctx, _pdf, page, &ropts);

            // 2. Build the new image as a PDF XObject.
            imgbuf = fz_new_buffer_from_copied_data(_ctx, data.bytes, data.length);
            image = fz_new_image_from_buffer(_ctx, imgbuf);
            pdf_obj *imgref = pdf_add_image(_ctx, _pdf, image);

            // 3. Register it in the page's Resources/XObject under a unique name.
            pdf_obj *res = pdf_dict_get(_ctx, page->obj, PDF_NAME(Resources));
            if (!res) res = pdf_dict_put_dict(_ctx, page->obj, PDF_NAME(Resources), 2);
            pdf_obj *xobj = pdf_dict_get(_ctx, res, PDF_NAME(XObject));
            if (!xobj) xobj = pdf_dict_put_dict(_ctx, res, PDF_NAME(XObject), 4);
            static int sImgCounter = 0;
            char nm[32]; snprintf(nm, sizeof(nm), "MuImg%d", sImgCounter++);
            pdf_dict_puts(_ctx, xobj, nm, imgref);
            pdf_drop_obj(_ctx, imgref);

            // 4. Placement matrix: map the image unit square onto the top-left rect.
            fz_matrix ctm; pdf_page_transform(_ctx, page, NULL, &ctm);
            fz_matrix mv = fz_make_matrix(rect.size.width, 0, 0, -rect.size.height,
                                          rect.origin.x, rect.origin.y + rect.size.height);
            fz_matrix m = fz_concat(mv, fz_invert_matrix(ctm));

            // 5. Append a content stream that draws it.
            fz_buffer *cb = fz_new_buffer(_ctx, 128);
            fz_append_printf(_ctx, cb, "q %g %g %g %g %g %g cm /%s Do Q\n",
                             m.a, m.b, m.c, m.d, m.e, m.f, nm);
            pdf_obj *newref = pdf_add_stream(_ctx, _pdf, cb, NULL, 0);
            fz_drop_buffer(_ctx, cb);
            pdf_obj *contents = pdf_dict_get(_ctx, page->obj, PDF_NAME(Contents));
            if (pdf_is_array(_ctx, contents)) {
                pdf_array_push_drop(_ctx, contents, newref);
            } else {
                pdf_obj *arr = pdf_new_array(_ctx, _pdf, 2);
                if (contents) pdf_array_push(_ctx, arr, contents);   // skip NULL when the page had no /Contents
                pdf_array_push_drop(_ctx, arr, newref);
                pdf_dict_put_drop(_ctx, page->obj, PDF_NAME(Contents), arr);
            }
            ok = YES;
        }
        fz_catch(_ctx) {
            ok = NO;
            _lastError = [NSString stringWithFormat:@"replaceImage failed: %s", fz_caught_message(_ctx)];
        }
        if (image)  fz_drop_image(_ctx, image);
        if (imgbuf) fz_drop_buffer(_ctx, imgbuf);
        [self endOp:ok];
        if (ok) [self invalidatePage:index];
    }
    [_lock unlock];
    return ok;
}

- (NSArray<MuHit *> *)searchPage:(NSInteger)index needle:(NSString *)needle {
    [_lock lock];
    NSMutableArray<MuHit *> *hits = [NSMutableArray array];
    fz_page *page = [self cachedPage:index];
    const char *cneedle = needle.UTF8String;
    if (page && cneedle && cneedle[0]) {
        enum { MAXHITS = 500 };
        fz_quad *quads = malloc(sizeof(fz_quad) * MAXHITS);
        int count = 0;
        fz_try(_ctx) {
            count = fz_search_page(_ctx, page, cneedle, NULL, quads, MAXHITS);
        }
        fz_catch(_ctx) { count = 0; }
        for (int i = 0; i < count; i++) {
            fz_rect r = fz_rect_from_quad(quads[i]);
            MuHit *hit = [MuHit new];
            hit.rect = CGRectMake(r.x0, r.y0, r.x1 - r.x0, r.y1 - r.y0);
            [hits addObject:hit];
        }
        free(quads);
    }
    [_lock unlock];
    return hits;
}

- (nullable NSString *)textOfPage:(NSInteger)index {
    [_lock lock];
    fz_page *page = [self cachedPage:index];
    NSString *result = nil;
    if (page) {
        fz_buffer *buf = NULL;
        fz_output *out = NULL;
        fz_stext_page *stext = NULL;
        const char *cstr = NULL;
        fz_try(_ctx) {
            buf = fz_new_buffer(_ctx, 1024);
            out = fz_new_output_with_buffer(_ctx, buf);
            stext = fz_new_stext_page_from_page(_ctx, page, NULL);
            fz_print_stext_page_as_text(_ctx, out, stext);
            fz_close_output(_ctx, out);
            cstr = fz_string_from_buffer(_ctx, buf);
            if (cstr) result = [NSString stringWithUTF8String:cstr];
        }
        fz_catch(_ctx) { result = nil; }
        if (stext) fz_drop_stext_page(_ctx, stext);
        if (out) fz_drop_output(_ctx, out);
        if (buf) fz_drop_buffer(_ctx, buf);
    }
    [_lock unlock];
    return result;
}

- (BOOL)saveToPath:(NSString *)path incremental:(BOOL)incremental {
    [_lock lock];
    BOOL ok = NO;
    if (!_pdf) {
        _lastError = @"Document is not a PDF; cannot save edits.";
        [_lock unlock];
        return NO;
    }
    const char *cpath = path.fileSystemRepresentation;
    fz_try(_ctx) {
        pdf_write_options opts = pdf_default_write_options;
        // Incremental save requires writing back to the same file path.
        BOOL sameFile = [path isEqualToString:_path];
        if (incremental && sameFile) {
            opts.do_incremental = 1;
        } else {
            opts.do_garbage = 1;
            opts.do_compress = 1;
        }
        pdf_save_document(_ctx, _pdf, cpath, &opts);
        ok = YES;
    }
    fz_catch(_ctx) {
        ok = NO;
        _lastError = [NSString stringWithFormat:@"Save failed: %s", fz_caught_message(_ctx)];
    }
    [_lock unlock];
    return ok;
}

#pragma mark - File-level tools

// Standard "make it small & clean" save options for tool output.
static pdf_write_options MuToolSaveOpts(void) {
    pdf_write_options o = pdf_default_write_options;
    o.do_garbage = 3;          // gc + renumber + dedup
    o.do_compress = 1;         // zlib streams
    o.do_compress_images = 1;
    o.do_compress_fonts = 1;
    return o;
}

+ (BOOL)convertOfficeToPDFAtPath:(NSString *)inPath toPath:(NSString *)outPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    fz_document *doc = NULL;
    fz_document_writer *wri = NULL;
    fz_page *page = NULL;
    fz_var(doc); fz_var(wri); fz_var(page);
    fz_try(ctx) {
        fz_register_document_handlers(ctx);   // includes the office (pptx/docx/xlsx) handler
        doc = fz_open_document(ctx, inPath.fileSystemRepresentation);
        int n = fz_count_pages(ctx, doc);
        if (n < 1) fz_throw(ctx, FZ_ERROR_GENERIC, "document has no pages");
        wri = fz_new_document_writer(ctx, outPath.fileSystemRepresentation, "pdf", NULL);
        for (int i = 0; i < n; i++) {
            page = fz_load_page(ctx, doc, i);
            fz_rect bounds = fz_bound_page(ctx, page);
            fz_device *dev = fz_begin_page(ctx, wri, bounds);
            fz_run_page(ctx, page, dev, fz_identity, NULL);
            fz_end_page(ctx, wri);
            fz_drop_page(ctx, page); page = NULL;
        }
        fz_close_document_writer(ctx, wri);
        ok = YES;
    }
    fz_always(ctx) {
        fz_drop_page(ctx, page);
        fz_drop_document_writer(ctx, wri);
        fz_drop_document(ctx, doc);
    }
    fz_catch(ctx) { ok = NO; }
    fz_drop_context(ctx);
    return ok;
}

+ (NSInteger)pageCountAtPath:(NSString *)path {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return 0;
    NSInteger n = 0;
    fz_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = fz_open_document(ctx, path.fileSystemRepresentation);
        n = fz_count_pages(ctx, doc);
    }
    fz_catch(ctx) { n = 0; }
    if (doc) fz_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return n;
}

+ (BOOL)mergePDFs:(NSArray<NSString *> *)inputPaths toPath:(NSString *)outPath {
    if (inputPaths.count == 0) return NO;
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *dst = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        dst = pdf_create_document(ctx);
        for (NSString *p in inputPaths) {
            pdf_document *src = pdf_open_document(ctx, p.fileSystemRepresentation);
            int n = pdf_count_pages(ctx, src);
            pdf_graft_map *map = pdf_new_graft_map(ctx, dst);
            for (int i = 0; i < n; i++) pdf_graft_mapped_page(ctx, map, -1, src, i);
            pdf_drop_graft_map(ctx, map);
            pdf_drop_document(ctx, src);
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, dst, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (dst) pdf_drop_document(ctx, dst);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)rotatePDFAtPath:(NSString *)inPath
                  pages:(NSArray<NSNumber *> *)pages
                degrees:(NSInteger)degrees
                 toPath:(NSString *)outPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    NSSet *want = pages ? [NSSet setWithArray:pages] : nil;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        for (int i = 0; i < n; i++) {
            if (want && ![want containsObject:@(i)]) continue;
            pdf_obj *page = pdf_lookup_page_obj(ctx, doc, i);
            int cur = pdf_to_int(ctx, pdf_dict_get_inheritable(ctx, page, PDF_NAME(Rotate)));
            int rot = ((cur + (int)degrees) % 360 + 360) % 360;
            pdf_dict_put_int(ctx, page, PDF_NAME(Rotate), rot);
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)deletePagesAtPath:(NSString *)inPath
                    pages:(NSArray<NSNumber *> *)pages
                   toPath:(NSString *)outPath {
    if (pages.count == 0) return NO;
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    NSArray<NSNumber *> *sorted = [pages sortedArrayUsingSelector:@selector(compare:)];
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        if ((int)[[NSSet setWithArray:sorted] count] >= n)
            fz_throw(ctx, FZ_ERROR_GENERIC, "cannot delete every page");
        for (NSInteger k = sorted.count - 1; k >= 0; k--) {   // descending so indices stay valid
            int idx = sorted[k].intValue;
            if (idx >= 0 && idx < n) pdf_delete_page(ctx, doc, idx);
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)extractPagesAtPath:(NSString *)inPath
                     pages:(NSArray<NSNumber *> *)pages
                    toPath:(NSString *)outPath {
    if (pages.count == 0) return NO;
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *src = NULL, *dst = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        src = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        dst = pdf_create_document(ctx);
        int n = pdf_count_pages(ctx, src);
        pdf_graft_map *map = pdf_new_graft_map(ctx, dst);
        for (NSNumber *pn in pages) {        // preserve caller order
            int i = pn.intValue;
            if (i >= 0 && i < n) pdf_graft_mapped_page(ctx, map, -1, src, i);
        }
        pdf_drop_graft_map(ctx, map);
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, dst, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (src) pdf_drop_document(ctx, src);
    if (dst) pdf_drop_document(ctx, dst);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)reorderPDFAtPath:(NSString *)inPath
                  toPath:(NSString *)outPath
                   order:(NSArray<NSNumber *> *)order
               rotations:(NSArray<NSNumber *> *)rotations {
    if (order.count == 0) return NO;
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *src = NULL, *dst = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        src = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        dst = pdf_create_document(ctx);
        int n = pdf_count_pages(ctx, src);
        // 1. Graft pages into the destination in the requested order.
        pdf_graft_map *map = pdf_new_graft_map(ctx, dst);
        NSMutableArray<NSNumber *> *kept = [NSMutableArray array];
        for (NSUInteger k = 0; k < order.count; k++) {
            int i = order[k].intValue;
            if (i < 0 || i >= n) continue;
            pdf_graft_mapped_page(ctx, map, -1, src, i);
            [kept addObject:(k < rotations.count ? rotations[k] : @0)];
        }
        pdf_drop_graft_map(ctx, map);
        // 2. Apply per-page rotation now that the page tree is complete.
        for (NSUInteger k = 0; k < kept.count; k++) {
            int deg = kept[k].intValue;
            if (deg % 360 == 0) continue;
            pdf_obj *page = pdf_lookup_page_obj(ctx, dst, (int)k);
            int cur = pdf_to_int(ctx, pdf_dict_get_inheritable(ctx, page, PDF_NAME(Rotate)));
            int rot = ((cur + deg) % 360 + 360) % 360;
            pdf_dict_put_int(ctx, page, PDF_NAME(Rotate), rot);
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, dst, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (src) pdf_drop_document(ctx, src);
    if (dst) pdf_drop_document(ctx, dst);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)insertPagesAtPath:(NSString *)inPath
                   toPath:(NSString *)outPath
                  atIndex:(NSInteger)index
               insertPath:(NSString *)insertPath
               blankWidth:(CGFloat)blankWidth
              blankHeight:(CGFloat)blankHeight {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; pdf_document *doc = NULL, *ins = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        int at = (int)index; if (at < 0) at = 0; if (at > n) at = n;
        if (insertPath.length) {
            ins = pdf_open_document(ctx, insertPath.fileSystemRepresentation);
            pdf_graft_map *map = pdf_new_graft_map(ctx, doc);
            int m = pdf_count_pages(ctx, ins);
            for (int k = 0; k < m; k++) pdf_graft_mapped_page(ctx, map, at + k, ins, k);
            pdf_drop_graft_map(ctx, map);
        } else {
            float pw = blankWidth, ph = blankHeight;
            if (pw <= 0 || ph <= 0) {
                int ref = (at < n) ? at : n - 1;
                if (ref >= 0) {
                    pdf_page *rp = pdf_load_page(ctx, doc, ref);
                    fz_rect b = pdf_bound_page(ctx, rp, FZ_MEDIA_BOX);
                    pw = b.x1 - b.x0; ph = b.y1 - b.y0;
                    fz_drop_page(ctx, (fz_page *)rp);
                }
                if (pw <= 0) { pw = 595; ph = 842; }
            }
            fz_buffer *empty = fz_new_buffer(ctx, 1);
            pdf_obj *res = pdf_new_dict(ctx, doc, 1);
            pdf_obj *page = pdf_add_page(ctx, doc, fz_make_rect(0, 0, pw, ph), 0, res, empty);
            pdf_insert_page(ctx, doc, at, page);
            fz_drop_buffer(ctx, empty); pdf_drop_obj(ctx, res); pdf_drop_obj(ctx, page);
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (ins) pdf_drop_document(ctx, ins);
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)nUpPDFAtPath:(NSString *)inPath
              toPath:(NSString *)outPath
            perSheet:(NSInteger)perSheet {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; fz_document *src = NULL; pdf_document *dst = NULL;
    int per = (perSheet == 4) ? 4 : 2;
    int cols = 2, rows = (per == 4) ? 2 : 1;
    float sheetW = (per == 4) ? 595 : 842, sheetH = (per == 4) ? 842 : 595;  // 4-up portrait, 2-up landscape
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        src = fz_open_document(ctx, inPath.fileSystemRepresentation);
        dst = pdf_create_document(ctx);
        int n = fz_count_pages(ctx, src);
        float margin = 18;
        float cellW = (sheetW - margin * (cols + 1)) / cols;
        float cellH = (sheetH - margin * (rows + 1)) / rows;
        for (int base = 0; base < n; base += per) {
            fz_buffer *cont = NULL; pdf_obj *xo = NULL, *res = NULL, *page = NULL;
            fz_pixmap *pix = NULL; fz_image *img = NULL; pdf_obj *imref = NULL;
            fz_var(cont); fz_var(xo); fz_var(res); fz_var(page);
            fz_var(pix); fz_var(img); fz_var(imref);
            fz_try(ctx) {
                cont = fz_new_buffer(ctx, 256);
                xo = pdf_new_dict(ctx, dst, per);
                for (int k = 0; k < per && base + k < n; k++) {
                    pix = fz_new_pixmap_from_page_number(ctx, src, base + k,
                        fz_scale(120 / 72.0f, 120 / 72.0f), fz_device_rgb(ctx), 0);
                    img = fz_new_image_from_pixmap(ctx, pix, NULL);
                    imref = pdf_add_image(ctx, dst, img);
                    char nm[16]; snprintf(nm, sizeof nm, "Im%d", k);
                    pdf_dict_puts(ctx, xo, nm, imref);
                    pdf_drop_obj(ctx, imref); imref = NULL;
                    fz_drop_image(ctx, img); img = NULL;
                    int col = k % cols, row = k / cols;
                    float cx = margin + col * (cellW + margin);
                    float cyTop = margin + row * (cellH + margin);
                    float iw = pix->w, ih = pix->h;
                    float s = fminf(cellW / iw, cellH / ih);
                    float dw = iw * s, dh = ih * s;
                    float dx = cx + (cellW - dw) / 2;
                    float dy = sheetH - (cyTop + (cellH - dh) / 2) - dh;   // top-left → PDF bottom-left
                    fz_append_printf(ctx, cont, "q %g 0 0 %g %g %g cm /%s Do Q\n", dw, dh, dx, dy, nm);
                    fz_drop_pixmap(ctx, pix); pix = NULL;
                }
                res = pdf_new_dict(ctx, dst, 1);
                pdf_dict_put(ctx, res, PDF_NAME(XObject), xo);
                page = pdf_add_page(ctx, dst, fz_make_rect(0, 0, sheetW, sheetH), 0, res, cont);
                pdf_insert_page(ctx, dst, -1, page);
            }
            fz_always(ctx) {
                if (cont) fz_drop_buffer(ctx, cont);
                if (xo) pdf_drop_obj(ctx, xo);
                if (res) pdf_drop_obj(ctx, res);
                if (page) pdf_drop_obj(ctx, page);
                if (imref) pdf_drop_obj(ctx, imref);
                if (img) fz_drop_image(ctx, img);
                if (pix) fz_drop_pixmap(ctx, pix);
            }
            fz_catch(ctx) { /* skip sheet */ }
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, dst, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (dst) pdf_drop_document(ctx, dst);
    if (src) fz_drop_document(ctx, src);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)cropPDFAtPath:(NSString *)inPath
               toPath:(NSString *)outPath
                 rect:(CGRect)rect
                pages:(NSArray<NSNumber *> *)pages {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    NSSet *want = pages ? [NSSet setWithArray:pages] : nil;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        for (int i = 0; i < n; i++) {
            if (want && ![want containsObject:@(i)]) continue;
            pdf_page *pg = NULL;
            fz_var(pg);
            fz_try(ctx) {
                pg = pdf_load_page(ctx, doc, i);
                // Crop rect is in top-left page points → PDF user space via inverse ctm.
                fz_matrix ctm; pdf_page_transform(ctx, pg, NULL, &ctm);
                fz_rect tl = fz_make_rect(rect.origin.x, rect.origin.y,
                                          rect.origin.x + rect.size.width,
                                          rect.origin.y + rect.size.height);
                fz_rect user = fz_transform_rect(tl, fz_invert_matrix(ctm));
                fz_rect mb = pdf_bound_page(ctx, pg, FZ_MEDIA_BOX);
                user = fz_intersect_rect(user, mb);
                if (!fz_is_empty_rect(user)) {
                    pdf_obj *cb = pdf_new_array(ctx, doc, 4);
                    pdf_array_push_real(ctx, cb, user.x0);
                    pdf_array_push_real(ctx, cb, user.y0);
                    pdf_array_push_real(ctx, cb, user.x1);
                    pdf_array_push_real(ctx, cb, user.y1);
                    pdf_dict_put_drop(ctx, pg->obj, PDF_NAME(CropBox), cb);
                }
            }
            fz_always(ctx) { if (pg) fz_drop_page(ctx, (fz_page *)pg); }
            fz_catch(ctx) { /* skip this page */ }
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)autoTrimPDFAtPath:(NSString *)inPath
                   toPath:(NSString *)outPath
                   margin:(CGFloat)margin {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        for (int i = 0; i < n; i++) {
            pdf_page *pg = NULL; fz_pixmap *pix = NULL;
            fz_var(pg); fz_var(pix);
            fz_try(ctx) {
                pg = pdf_load_page(ctx, doc, i);
                fz_rect mb = pdf_bound_page(ctx, pg, FZ_MEDIA_BOX);
                // Render at 72dpi grayscale and find the inked bounding box.
                fz_matrix m = fz_identity;
                pix = fz_new_pixmap_from_page(ctx, (fz_page *)pg, m, fz_device_gray(ctx), 0);
                int w = pix->w, h = pix->h, stride = pix->stride;
                unsigned char *s = pix->samples;
                int minx = w, miny = h, maxx = -1, maxy = -1;
                for (int y = 0; y < h; y++)
                    for (int x = 0; x < w; x++)
                        if (s[y * stride + x] < 245) {   // non-white ink
                            if (x < minx) minx = x; if (x > maxx) maxx = x;
                            if (y < miny) miny = y; if (y > maxy) maxy = y;
                        }
                if (maxx >= minx && maxy >= miny) {
                    float mg = (float)margin;
                    // pixel (top-left) → page points (top-left) is 1:1 at 72dpi.
                    fz_rect tl = fz_make_rect(minx - mg, miny - mg, maxx + 1 + mg, maxy + 1 + mg);
                    fz_matrix ctm; pdf_page_transform(ctx, pg, NULL, &ctm);
                    fz_rect user = fz_transform_rect(tl, fz_invert_matrix(ctm));
                    user = fz_intersect_rect(user, mb);
                    pdf_obj *cb = pdf_new_array(ctx, doc, 4);
                    pdf_array_push_real(ctx, cb, user.x0);
                    pdf_array_push_real(ctx, cb, user.y0);
                    pdf_array_push_real(ctx, cb, user.x1);
                    pdf_array_push_real(ctx, cb, user.y1);
                    pdf_dict_put_drop(ctx, pg->obj, PDF_NAME(CropBox), cb);
                }
            }
            fz_always(ctx) {
                if (pix) fz_drop_pixmap(ctx, pix);
                if (pg) fz_drop_page(ctx, (fz_page *)pg);
            }
            fz_catch(ctx) { /* skip */ }
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)imagesToPDF:(NSArray<NSData *> *)imageDatas
             toPath:(NSString *)outPath
          pageWidth:(CGFloat)pageW
         pageHeight:(CGFloat)pageH
             margin:(CGFloat)margin
               fill:(BOOL)fill {
    if (imageDatas.count == 0) return NO;
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_create_document(ctx);
        for (NSData *d in imageDatas) {
            fz_buffer *buf = NULL; fz_image *image = NULL; fz_buffer *cb = NULL;
            pdf_obj *imgref = NULL, *res = NULL, *page = NULL;
            fz_var(buf); fz_var(image); fz_var(cb);
            fz_var(imgref); fz_var(res); fz_var(page);
            fz_try(ctx) {
                buf = fz_new_buffer_from_copied_data(ctx, d.bytes, d.length);
                image = fz_new_image_from_buffer(ctx, buf);
                float iw = image->w, ih = image->h;
                float W, H, dx, dy, dw, dh;
                if (pageW <= 0 || pageH <= 0) {
                    // "Fit to image": page = image aspect, scaled to fit within A4.
                    float s = fminf(595.0f / iw, 842.0f / ih); if (s > 1) s = 1;
                    W = iw * s; H = ih * s; dx = 0; dy = 0; dw = W; dh = H;
                } else {
                    W = (float)pageW; H = (float)pageH;
                    float availW = fmaxf(W - 2 * (float)margin, 1);
                    float availH = fmaxf(H - 2 * (float)margin, 1);
                    float s = fill ? fmaxf(availW / iw, availH / ih)
                                   : fminf(availW / iw, availH / ih);
                    dw = iw * s; dh = ih * s;
                    dx = (W - dw) / 2; dy = (H - dh) / 2;   // centered on the page
                }
                imgref = pdf_add_image(ctx, doc, image);
                res = pdf_new_dict(ctx, doc, 1);
                pdf_obj *xobj = pdf_dict_put_dict(ctx, res, PDF_NAME(XObject), 1);
                pdf_dict_puts(ctx, xobj, "Im0", imgref);
                pdf_drop_obj(ctx, imgref); imgref = NULL;
                cb = fz_new_buffer(ctx, 96);
                fz_append_printf(ctx, cb, "q %g 0 0 %g %g %g cm /Im0 Do Q\n", dw, dh, dx, dy);
                page = pdf_add_page(ctx, doc, fz_make_rect(0, 0, W, H), 0, res, cb);
                pdf_insert_page(ctx, doc, -1, page);
            }
            fz_always(ctx) {
                if (page) pdf_drop_obj(ctx, page);
                if (cb) fz_drop_buffer(ctx, cb);
                if (res) pdf_drop_obj(ctx, res);
                if (imgref) pdf_drop_obj(ctx, imgref);
                if (image) fz_drop_image(ctx, image);
                if (buf) fz_drop_buffer(ctx, buf);
            }
            fz_catch(ctx) { fz_rethrow(ctx); }
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)convertPDFAtPath:(NSString *)inPath
                  toPath:(NSString *)outPath
                  format:(NSString *)format
                 options:(NSString *)options
                   pages:(NSArray<NSNumber *> *)pages {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    fz_document *doc = NULL;
    fz_document_writer *wri = NULL;
    const char *copts = (options.length > 0) ? options.UTF8String : NULL;
    NSSet *want = pages ? [NSSet setWithArray:pages] : nil;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = fz_open_document(ctx, inPath.fileSystemRepresentation);
        wri = fz_new_document_writer(ctx, outPath.fileSystemRepresentation, format.UTF8String, copts);
        int n = fz_count_pages(ctx, doc);
        for (int i = 0; i < n; i++) {
            if (want && ![want containsObject:@(i)]) continue;
            fz_page *pg = fz_load_page(ctx, doc, i);
            fz_rect b = fz_bound_page(ctx, pg);
            fz_device *dev = fz_begin_page(ctx, wri, b);
            fz_run_page(ctx, pg, dev, fz_identity, NULL);
            fz_end_page(ctx, wri);
            fz_drop_page(ctx, pg);
        }
        fz_close_document_writer(ctx, wri);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (wri) fz_drop_document_writer(ctx, wri);
    if (doc) fz_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)compressPDFAtPath:(NSString *)inPath
                   toPath:(NSString *)outPath
                   maxDPI:(NSInteger)maxDPI
              jpegQuality:(NSInteger)jpegQuality {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    char q[8]; snprintf(q, sizeof q, "%d", (int)jpegQuality);
    int dpi = (int)maxDPI;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        pdf_image_rewriter_options ro;
        memset(&ro, 0, sizeof ro);
        // Color images → JPEG, downsample above maxDPI.
        ro.color_lossy_image_subsample_method = FZ_SUBSAMPLE_BICUBIC;
        ro.color_lossy_image_subsample_threshold = dpi;
        ro.color_lossy_image_subsample_to = dpi;
        ro.color_lossy_image_recompress_method = FZ_RECOMPRESS_JPEG;
        ro.color_lossy_image_recompress_quality = q;
        ro.color_lossless_image_subsample_method = FZ_SUBSAMPLE_BICUBIC;
        ro.color_lossless_image_subsample_threshold = dpi;
        ro.color_lossless_image_subsample_to = dpi;
        ro.color_lossless_image_recompress_method = FZ_RECOMPRESS_JPEG;
        ro.color_lossless_image_recompress_quality = q;
        // Gray images → JPEG too.
        ro.gray_lossy_image_subsample_method = FZ_SUBSAMPLE_BICUBIC;
        ro.gray_lossy_image_subsample_threshold = dpi;
        ro.gray_lossy_image_subsample_to = dpi;
        ro.gray_lossy_image_recompress_method = FZ_RECOMPRESS_JPEG;
        ro.gray_lossy_image_recompress_quality = q;
        ro.gray_lossless_image_subsample_method = FZ_SUBSAMPLE_BICUBIC;
        ro.gray_lossless_image_subsample_threshold = dpi;
        ro.gray_lossless_image_subsample_to = dpi;
        ro.gray_lossless_image_recompress_method = FZ_RECOMPRESS_JPEG;
        ro.gray_lossless_image_recompress_quality = q;
        ro.recompress_when = FZ_RECOMPRESS_WHEN_SMALLER;   // never grow an image
        pdf_rewrite_images(ctx, doc, &ro);
        fz_try(ctx) {                                           // shrink fonts to used glyphs
            int pc = pdf_count_pages(ctx, doc);
            int *pgs = fz_malloc_array(ctx, pc, int);
            for (int i = 0; i < pc; i++) pgs[i] = i;
            pdf_subset_fonts(ctx, doc, pc, pgs);
            fz_free(ctx, pgs);
        }
        fz_catch(ctx) { }                                       // best-effort; ignore if unsupported

        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (NSArray<NSData *> *)extractImagesFromPath:(NSString *)inPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return @[];
    NSMutableArray<NSData *> *out = [NSMutableArray array];
    pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_objects(ctx, doc);
        for (int i = 1; i < n && out.count < 300; i++) {
            fz_image *img = NULL; fz_pixmap *pix = NULL; fz_buffer *png = NULL; pdf_obj *obj = NULL;
            fz_var(img); fz_var(pix); fz_var(png); fz_var(obj);
            fz_try(ctx) {
                obj = pdf_new_indirect(ctx, doc, i, 0);
                pdf_obj *st = pdf_dict_get(ctx, obj, PDF_NAME(Subtype));
                BOOL isImage = pdf_name_eq(ctx, st, PDF_NAME(Image)) && pdf_is_stream(ctx, obj);
                if (isImage) {
                    img = pdf_load_image(ctx, doc, obj);
                    if (img->w >= 16 && img->h >= 16) {
                        pix = fz_get_pixmap_from_image(ctx, img, NULL, NULL, NULL, NULL);
                        fz_colorspace *cs = pix->colorspace;
                        if (cs && cs != fz_device_gray(ctx) && cs != fz_device_rgb(ctx)) {
                            fz_pixmap *rgb = fz_convert_pixmap(ctx, pix, fz_device_rgb(ctx), NULL, NULL,
                                                              fz_default_color_params, 1);
                            fz_drop_pixmap(ctx, pix); pix = rgb;
                        }
                        png = fz_new_buffer_from_pixmap_as_png(ctx, pix, fz_default_color_params);
                        unsigned char *data; size_t len = fz_buffer_storage(ctx, png, &data);
                        if (len > 0) [out addObject:[NSData dataWithBytes:data length:len]];
                    }
                }
            }
            fz_always(ctx) {
                if (png) fz_drop_buffer(ctx, png);
                if (pix) fz_drop_pixmap(ctx, pix);
                if (img) fz_drop_image(ctx, img);
                if (obj) pdf_drop_obj(ctx, obj);
            }
            fz_catch(ctx) { /* skip this object */ }
        }
    }
    fz_catch(ctx) { /* return what we have */ }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return out;
}

+ (BOOL)grayscalePDFAtPath:(NSString *)inPath toPath:(NSString *)outPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        pdf_recolor_options ro; ro.num_comp = 1;   // 1 = gray
        for (int i = 0; i < n; i++) pdf_recolor_page(ctx, doc, i, &ro);
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)linearizePDFAtPath:(NSString *)inPath toPath:(NSString *)outPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        pdf_write_options opts = MuToolSaveOpts();
        opts.do_linear = 1;
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)repairPDFAtPath:(NSString *)inPath toPath:(NSString *)outPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        // Opening already rebuilds a broken xref; saving cleans + dedups.
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        pdf_write_options opts = MuToolSaveOpts();
        opts.do_garbage = 3; opts.do_clean = 1; opts.do_sanitize = 1; opts.do_compress = 1;
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)flattenPDFAtPath:(NSString *)inPath toPath:(NSString *)outPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        pdf_bake_document(ctx, doc, 1, 1);   // bake annotations + form widgets
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

// Append a full-page image (the pixmap) as a new page in `dst`.
static void mu_add_image_page(fz_context *ctx, pdf_document *dst, fz_pixmap *pix) {
    fz_image *img = fz_new_image_from_pixmap(ctx, pix, NULL);
    fz_var(img);
    fz_try(ctx) {
        float xres = pix->xres ? pix->xres : 72, yres = pix->yres ? pix->yres : 72;
        float w = pix->w * 72.0f / xres, h = pix->h * 72.0f / yres;
        fz_buffer *cont = fz_new_buffer(ctx, 64);
        fz_append_printf(ctx, cont, "q %g 0 0 %g 0 0 cm /Im Do Q\n", w, h);
        pdf_obj *imref = pdf_add_image(ctx, dst, img);
        pdf_obj *xo = pdf_new_dict(ctx, dst, 1);
        pdf_dict_puts(ctx, xo, "Im", imref);
        pdf_obj *res = pdf_new_dict(ctx, dst, 1);
        pdf_dict_put(ctx, res, PDF_NAME(XObject), xo);
        pdf_obj *page = pdf_add_page(ctx, dst, fz_make_rect(0, 0, w, h), 0, res, cont);
        pdf_insert_page(ctx, dst, -1, page);
        fz_drop_buffer(ctx, cont);
        pdf_drop_obj(ctx, imref); pdf_drop_obj(ctx, xo); pdf_drop_obj(ctx, res); pdf_drop_obj(ctx, page);
    }
    fz_always(ctx) { fz_drop_image(ctx, img); }
    fz_catch(ctx) { fz_rethrow(ctx); }
}

+ (BOOL)deskewPDFAtPath:(NSString *)inPath toPath:(NSString *)outPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    fz_document *src = NULL; pdf_document *dst = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        src = fz_open_document(ctx, inPath.fileSystemRepresentation);
        dst = pdf_create_document(ctx);
        int n = fz_count_pages(ctx, src);
        for (int i = 0; i < n; i++) {
            fz_pixmap *pix = NULL, *de = NULL;
            fz_var(pix); fz_var(de);
            fz_try(ctx) {
                fz_matrix m = fz_scale(150 / 72.0f, 150 / 72.0f);
                pix = fz_new_pixmap_from_page_number(ctx, src, i, m, fz_device_rgb(ctx), 0);
                fz_set_pixmap_resolution(ctx, pix, 150, 150);
                double ang = fz_detect_skew(ctx, pix);
                de = (ang > 0.1 || ang < -0.1)
                    ? fz_deskew_pixmap(ctx, pix, ang, FZ_DESKEW_BORDER_INCREASE)
                    : fz_keep_pixmap(ctx, pix);
                fz_set_pixmap_resolution(ctx, de, 150, 150);
                mu_add_image_page(ctx, dst, de);
            }
            fz_always(ctx) { if (de) fz_drop_pixmap(ctx, de); if (pix) fz_drop_pixmap(ctx, pix); }
            fz_catch(ctx) { /* skip page */ }
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, dst, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (dst) pdf_drop_document(ctx, dst);
    if (src) fz_drop_document(ctx, src);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)buildPDFAtPath:(NSString *)outPath
              fromHTML:(NSString *)html
             pageWidth:(CGFloat)pageWidth
            pageHeight:(CGFloat)pageHeight
                margin:(CGFloat)margin
              fontSize:(CGFloat)fontSize {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    fz_buffer *buf = NULL; fz_story *story = NULL; fz_document_writer *wri = NULL;
    fz_var(buf); fz_var(story); fz_var(wri);
    const char *h = html.length ? html.UTF8String : "<p></p>";
    float em = fontSize > 0 ? fontSize : 11;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        buf = fz_new_buffer_from_copied_data(ctx, (const unsigned char *)h, strlen(h));
        story = fz_new_story(ctx, buf, "", em, NULL);
        wri = fz_new_document_writer(ctx, outPath.fileSystemRepresentation, "pdf", "");
        float W = pageWidth > 0 ? pageWidth : 595, H = pageHeight > 0 ? pageHeight : 842;
        float m = margin > 0 ? margin : 48;
        fz_rect mediabox = fz_make_rect(0, 0, W, H);
        fz_rect where = fz_make_rect(m, m, W - m, H - m);
        int more;
        do {
            fz_rect filled;
            fz_device *dev = fz_begin_page(ctx, wri, mediabox);
            more = fz_place_story(ctx, story, where, &filled);
            fz_draw_story(ctx, story, dev, fz_identity);
            fz_end_page(ctx, wri);
        } while (more);
        fz_close_document_writer(ctx, wri);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (wri) fz_drop_document_writer(ctx, wri);
    if (story) fz_drop_story(ctx, story);
    if (buf) fz_drop_buffer(ctx, buf);
    fz_drop_context(ctx);
    return ok;
}

+ (NSInteger)stripJavaScriptAtPath:(NSString *)inPath toPath:(NSString *)outPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return -1;
    NSInteger removed = -1; pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        pdf_obj *root = pdf_dict_get(ctx, pdf_trailer(ctx, doc), PDF_NAME(Root));
        int r = 0;
        pdf_obj *names = pdf_dict_get(ctx, root, PDF_NAME(Names));
        if (names && pdf_dict_gets(ctx, names, "JavaScript")) { pdf_dict_dels(ctx, names, "JavaScript"); r++; }
        pdf_obj *oa = pdf_dict_gets(ctx, root, "OpenAction");
        pdf_obj *s = oa ? pdf_dict_gets(ctx, oa, "S") : NULL;
        if (s && pdf_is_name(ctx, s) && strcmp(pdf_to_name(ctx, s), "JavaScript") == 0) {
            pdf_dict_dels(ctx, root, "OpenAction"); r++;
        }
        if (pdf_dict_gets(ctx, root, "AA")) { pdf_dict_dels(ctx, root, "AA"); r++; }
        int n = pdf_count_pages(ctx, doc);
        for (int i = 0; i < n; i++) {
            pdf_obj *pg = pdf_lookup_page_obj(ctx, doc, i);
            if (pdf_dict_gets(ctx, pg, "AA")) { pdf_dict_dels(ctx, pg, "AA"); r++; }
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        removed = r;
    }
    fz_catch(ctx) { removed = -1; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return removed;
}

+ (BOOL)applyPageLabelsAtPath:(NSString *)inPath
                     toPath:(NSString *)outPath
                      style:(NSInteger)style
                     prefix:(NSString *)prefix
                      start:(NSInteger)start {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        pdf_set_page_labels(ctx, doc, 0, (pdf_page_label_style)style,
                            prefix.length ? prefix.UTF8String : "", (int)(start > 0 ? start : 1));
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

#pragma mark - Metadata

+ (NSDictionary<NSString *, NSString *> *)metadataAtPath:(NSString *)path {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return @{};
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    fz_document *doc = NULL;
    const char *mk[] = {FZ_META_INFO_TITLE, FZ_META_INFO_AUTHOR, FZ_META_INFO_SUBJECT,
                        FZ_META_INFO_KEYWORDS, FZ_META_INFO_CREATOR, FZ_META_INFO_PRODUCER};
    const char *sk[] = {"title", "author", "subject", "keywords", "creator", "producer"};
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = fz_open_document(ctx, path.fileSystemRepresentation);
        char buf[2048];
        for (int i = 0; i < 6; i++) {
            int n = fz_lookup_metadata(ctx, doc, mk[i], buf, sizeof buf);
            d[[NSString stringWithUTF8String:sk[i]]] =
                (n > 0) ? [NSString stringWithUTF8String:buf] : @"";
        }
    }
    fz_catch(ctx) { }
    if (doc) fz_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return d;
}

+ (BOOL)writeMetadataAtPath:(NSString *)inPath
                   toPath:(NSString *)outPath
                 metadata:(NSDictionary<NSString *, NSString *> *)metadata {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; pdf_document *doc = NULL;
    const char *mk[] = {FZ_META_INFO_TITLE, FZ_META_INFO_AUTHOR, FZ_META_INFO_SUBJECT,
                        FZ_META_INFO_KEYWORDS, FZ_META_INFO_CREATOR, FZ_META_INFO_PRODUCER};
    const char *sk[] = {"title", "author", "subject", "keywords", "creator", "producer"};
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        for (int i = 0; i < 6; i++) {
            NSString *v = metadata[[NSString stringWithUTF8String:sk[i]]];
            if (v) fz_set_metadata(ctx, (fz_document *)doc, mk[i], v.UTF8String);
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

#pragma mark - Redact

+ (NSInteger)redactTextAtPath:(NSString *)inPath toPath:(NSString *)outPath text:(NSString *)text {
    if (text.length == 0) return -1;
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return -1;
    int total = 0; pdf_document *doc = NULL;
    const char *needle = text.UTF8String;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        for (int i = 0; i < n; i++) {
            pdf_page *page = NULL; fz_var(page);
            fz_try(ctx) {
                page = pdf_load_page(ctx, doc, i);
                fz_quad quads[400];
                int count = fz_search_page(ctx, (fz_page *)page, needle, NULL, quads, 400);
                for (int h = 0; h < count; h++) {
                    pdf_annot *r = pdf_create_annot(ctx, page, PDF_ANNOT_REDACT);
                    pdf_set_annot_rect(ctx, r, fz_rect_from_quad(quads[h]));
                    pdf_update_annot(ctx, r);
                }
                if (count > 0) {
                    pdf_redact_options ro = { 1, PDF_REDACT_IMAGE_REMOVE,
                                              PDF_REDACT_LINE_ART_NONE, PDF_REDACT_TEXT_REMOVE };
                    pdf_redact_page(ctx, doc, page, &ro);
                    total += count;
                }
            }
            fz_always(ctx) { if (page) fz_drop_page(ctx, (fz_page *)page); }
            fz_catch(ctx) { /* skip page */ }
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
    }
    fz_catch(ctx) { total = -1; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return total;
}

#pragma mark - Outline / bookmarks

+ (void)appendOutline:(fz_outline *)node level:(int)lvl
                  doc:(fz_document *)doc ctx:(fz_context *)ctx into:(NSMutableArray *)arr {
    for (fz_outline *o = node; o; o = o->next) {
        MuBookmark *b = [MuBookmark new];
        b.level = lvl;
        b.title = o->title ? [NSString stringWithUTF8String:o->title] : @"";
        int pg = -1;
        fz_try(ctx) { pg = fz_page_number_from_location(ctx, doc, o->page); }
        fz_catch(ctx) { pg = -1; }
        b.page = pg;
        [arr addObject:b];
        if (o->down) [self appendOutline:o->down level:lvl + 1 doc:doc ctx:ctx into:arr];
    }
}

+ (NSArray<MuBookmark *> *)outlineAtPath:(NSString *)path {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return @[];
    NSMutableArray<MuBookmark *> *out = [NSMutableArray array];
    fz_document *doc = NULL; fz_outline *ol = NULL;
    fz_var(ol);
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = fz_open_document(ctx, path.fileSystemRepresentation);
        ol = fz_load_outline(ctx, doc);
        if (ol) [self appendOutline:ol level:0 doc:doc ctx:ctx into:out];
    }
    fz_catch(ctx) { }
    if (ol) fz_drop_outline(ctx, ol);
    if (doc) fz_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return out;
}

#pragma mark - Links

+ (NSArray<MuLink *> *)linksAtPath:(NSString *)path {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return @[];
    NSMutableArray<MuLink *> *out = [NSMutableArray array];
    fz_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = fz_open_document(ctx, path.fileSystemRepresentation);
        int n = fz_count_pages(ctx, doc);
        for (int i = 0; i < n; i++) {
            fz_page *pg = NULL; fz_link *links = NULL;
            fz_var(pg); fz_var(links);
            fz_try(ctx) {
                pg = fz_load_page(ctx, doc, i);
                links = fz_load_links(ctx, pg);
                for (fz_link *l = links; l; l = l->next) {
                    MuLink *m = [MuLink new];
                    m.page = i;
                    m.rect = CGRectMake(l->rect.x0, l->rect.y0, l->rect.x1 - l->rect.x0, l->rect.y1 - l->rect.y0);
                    m.uri = l->uri ? [NSString stringWithUTF8String:l->uri] : @"";
                    [out addObject:m];
                }
            }
            fz_always(ctx) { if (links) fz_drop_link(ctx, links); if (pg) fz_drop_page(ctx, pg); }
            fz_catch(ctx) { }
        }
    }
    fz_catch(ctx) { }
    if (doc) fz_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return out;
}

+ (BOOL)removeLinksAtPath:(NSString *)inPath toPath:(NSString *)outPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        for (int i = 0; i < n; i++) {
            pdf_obj *page = pdf_lookup_page_obj(ctx, doc, i);
            pdf_obj *annots = pdf_dict_get(ctx, page, PDF_NAME(Annots));
            if (pdf_is_array(ctx, annots)) {
                for (int j = pdf_array_len(ctx, annots) - 1; j >= 0; j--) {
                    pdf_obj *a = pdf_array_get(ctx, annots, j);
                    if (pdf_name_eq(ctx, pdf_dict_get(ctx, a, PDF_NAME(Subtype)), PDF_NAME(Link)))
                        pdf_array_delete(ctx, annots, j);
                }
            }
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

#pragma mark - Attachments (embedded files)

// The flat /Root/Names/EmbeddedFiles/Names array [name, filespec, name, filespec…].
static pdf_obj *mu_ef_names(fz_context *ctx, pdf_document *doc, int create) {
    pdf_obj *root = pdf_dict_get(ctx, pdf_trailer(ctx, doc), PDF_NAME(Root));
    pdf_obj *names = pdf_dict_get(ctx, root, PDF_NAME(Names));
    if (!names) { if (!create) return NULL; names = pdf_dict_put_dict(ctx, root, PDF_NAME(Names), 2); }
    pdf_obj *ef = pdf_dict_get(ctx, names, PDF_NAME(EmbeddedFiles));
    if (!ef) { if (!create) return NULL; ef = pdf_dict_put_dict(ctx, names, PDF_NAME(EmbeddedFiles), 2); }
    pdf_obj *arr = pdf_dict_get(ctx, ef, PDF_NAME(Names));
    if (!arr) { if (!create) return NULL; arr = pdf_dict_put_array(ctx, ef, PDF_NAME(Names), 4); }
    return arr;
}

+ (NSArray<MuAttachment *> *)attachmentsAtPath:(NSString *)path {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return @[];
    NSMutableArray<MuAttachment *> *out = [NSMutableArray array];
    pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, path.fileSystemRepresentation);
        pdf_obj *arr = mu_ef_names(ctx, doc, 0);
        int len = arr ? pdf_array_len(ctx, arr) : 0;
        int idx = 0;
        for (int i = 1; i < len; i += 2) {   // filespecs at odd positions
            pdf_obj *fs = pdf_array_get(ctx, arr, i);
            if (!pdf_is_embedded_file(ctx, fs)) continue;
            pdf_filespec_params p; pdf_get_filespec_params(ctx, fs, &p);
            MuAttachment *a = [MuAttachment new];
            a.index = idx++;
            a.name = p.filename ? [NSString stringWithUTF8String:p.filename] : @"file";
            a.size = p.size;
            [out addObject:a];
        }
    }
    fz_catch(ctx) { }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return out;
}

+ (BOOL)addAttachmentAtPath:(NSString *)inPath toPath:(NSString *)outPath
                       data:(NSData *)data name:(NSString *)name {
    if (data.length == 0 || name.length == 0) return NO;
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; pdf_document *doc = NULL; fz_buffer *buf = NULL;
    fz_var(buf);
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        buf = fz_new_buffer_from_copied_data(ctx, data.bytes, data.length);
        pdf_obj *fs = pdf_add_embedded_file(ctx, doc, name.UTF8String,
                                            "application/octet-stream", buf, 0, 0, 0);
        pdf_obj *arr = mu_ef_names(ctx, doc, 1);
        pdf_array_push_drop(ctx, arr, pdf_new_text_string(ctx, name.UTF8String));
        pdf_array_push_drop(ctx, arr, fs);
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (buf) fz_drop_buffer(ctx, buf);
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)extractAttachmentAtPath:(NSString *)path index:(NSInteger)index toPath:(NSString *)outPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; pdf_document *doc = NULL; fz_buffer *contents = NULL;
    fz_var(contents);
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, path.fileSystemRepresentation);
        pdf_obj *arr = mu_ef_names(ctx, doc, 0);
        int fsIdx = (int)index * 2 + 1;
        if (arr && fsIdx < pdf_array_len(ctx, arr)) {
            pdf_obj *fs = pdf_array_get(ctx, arr, fsIdx);
            contents = pdf_load_embedded_file_contents(ctx, fs);
            fz_save_buffer(ctx, contents, outPath.fileSystemRepresentation);
            ok = YES;
        }
    }
    fz_catch(ctx) { ok = NO; }
    if (contents) fz_drop_buffer(ctx, contents);
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

#pragma mark - Security

+ (NSInteger)pdfNeedsPasswordAtPath:(NSString *)path {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return -1;
    NSInteger r = -1;
    pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, path.fileSystemRepresentation);
        r = pdf_needs_password(ctx, doc) ? 1 : 0;
    }
    fz_catch(ctx) { r = -1; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return r;
}

+ (NSDictionary<NSString *, NSNumber *> *)permissionsAtPath:(NSString *)path {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return @{};
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, path.fileSystemRepresentation);
        int needs = pdf_needs_password(ctx, doc);
        int p = pdf_document_permissions(ctx, doc);
        d[@"needsPassword"] = @(needs != 0);
        d[@"print"]    = @((p & PDF_PERM_PRINT) != 0);
        d[@"copy"]     = @((p & PDF_PERM_COPY) != 0);
        d[@"modify"]   = @((p & PDF_PERM_MODIFY) != 0);
        d[@"annotate"] = @((p & PDF_PERM_ANNOTATE) != 0);
        d[@"forms"]    = @((p & PDF_PERM_FORM) != 0);
        d[@"assemble"] = @((p & PDF_PERM_ASSEMBLE) != 0);
        d[@"printHQ"]  = @((p & PDF_PERM_PRINT_HQ) != 0);
        BOOL restricted = !((p & PDF_PERM_PRINT) && (p & PDF_PERM_COPY) && (p & PDF_PERM_MODIFY));
        d[@"encrypted"] = @(needs != 0 || restricted);
    }
    fz_catch(ctx) { }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return d;
}

+ (BOOL)protectPDFAtPath:(NSString *)inPath
                  toPath:(NSString *)outPath
            userPassword:(NSString *)userPassword
           ownerPassword:(NSString *)ownerPassword
           allowPrinting:(BOOL)allowPrinting
            allowCopying:(BOOL)allowCopying {
    if (userPassword.length == 0) return NO;
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    NSString *opw = ownerPassword.length ? ownerPassword : userPassword;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        pdf_write_options opts = MuToolSaveOpts();
        opts.do_encrypt = PDF_ENCRYPT_AES_256;
        // Permissions: always allow viewing/accessibility; printing & copying optional.
        int perms = PDF_PERM_ACCESSIBILITY | PDF_PERM_ANNOTATE | PDF_PERM_FORM | PDF_PERM_ASSEMBLE | PDF_PERM_MODIFY;
        if (allowPrinting) perms |= PDF_PERM_PRINT | PDF_PERM_PRINT_HQ;
        if (allowCopying)  perms |= PDF_PERM_COPY;
        opts.permissions = perms;
        strncpy(opts.upwd_utf8, userPassword.UTF8String ?: "", sizeof opts.upwd_utf8 - 1);
        strncpy(opts.opwd_utf8, opw.UTF8String ?: "", sizeof opts.opwd_utf8 - 1);
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)unlockPDFAtPath:(NSString *)inPath password:(NSString *)password toPath:(NSString *)outPath {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        if (pdf_needs_password(ctx, doc)) {
            if (!pdf_authenticate_password(ctx, doc, password.UTF8String ?: ""))
                fz_throw(ctx, FZ_ERROR_GENERIC, "wrong password");
        }
        pdf_write_options opts = MuToolSaveOpts();
        opts.do_encrypt = PDF_ENCRYPT_NONE;
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

#pragma mark - Digital signature (PKCS#7)

+ (BOOL)signingAvailable {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    fz_try(ctx) {
        // pkcs7_openssl_new_verifier throws on builds without libcrypto.
        pdf_pkcs7_verifier *v = pkcs7_openssl_new_verifier(ctx);
        if (v) { pdf_drop_verifier(ctx, v); ok = YES; }
    }
    fz_catch(ctx) { ok = NO; }
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)signPDFAtPath:(NSString *)inPath
               toPath:(NSString *)outPath
              p12Path:(NSString *)p12Path
             password:(NSString *)password
                 page:(NSInteger)page
                 rect:(CGRect)rect
               reason:(NSString *)reason
             location:(NSString *)location
           graphicPNG:(NSData *)graphicPNG {
    NSFileManager *fm = [NSFileManager defaultManager];
    // Signing saves incrementally to the file it opened, so work on a fresh copy.
    [fm removeItemAtPath:outPath error:nil];
    if (![fm copyItemAtPath:inPath toPath:outPath error:nil]) return NO;

    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    pdf_pkcs7_signer *signer = NULL;
    fz_image *graphic = NULL;
    pdf_page *pg = NULL;
    fz_var(signer);
    fz_var(graphic);
    fz_var(pg);
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, outPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        int pi = (int)page; if (pi < 0) pi = 0; if (pi >= n) pi = n - 1;
        pg = pdf_load_page(ctx, doc, pi);
        pdf_annot *w = pdf_create_signature_widget(ctx, pg, "Signature1");
        fz_rect rr = fz_make_rect(rect.origin.x, rect.origin.y,
                                  rect.origin.x + rect.size.width,
                                  rect.origin.y + rect.size.height);
        pdf_set_annot_rect(ctx, w, rr);
        signer = pkcs7_openssl_read_pfx(ctx, p12Path.fileSystemRepresentation,
                                        password.length ? password.UTF8String : "");
        // A custom appearance image (the user's signer block) replaces the default
        // certificate-derived text, so the visible signature shows THEIR details.
        int flags = PDF_SIGNATURE_DEFAULT_APPEARANCE;
        if (graphicPNG.length) {
            fz_buffer *gb = fz_new_buffer_from_copied_data(ctx, graphicPNG.bytes, graphicPNG.length);
            fz_try(ctx) { graphic = fz_new_image_from_buffer(ctx, gb); }
            fz_always(ctx) { fz_drop_buffer(ctx, gb); }
            fz_catch(ctx) { graphic = NULL; }
            if (graphic) flags = PDF_SIGNATURE_SHOW_GRAPHIC_NAME;
        }
        pdf_sign_signature(ctx, w, signer, flags, graphic,
                           reason.length ? reason.UTF8String : NULL,
                           location.length ? location.UTF8String : NULL);
        pdf_write_options opts = pdf_default_write_options;
        opts.do_incremental = 1;
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (graphic) fz_drop_image(ctx, graphic);
    if (signer) signer->drop(ctx, signer);
    if (pg) fz_drop_page(ctx, (fz_page *)pg);
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    if (!ok) [fm removeItemAtPath:outPath error:nil];
    return ok;
}

#pragma mark - Watermark & page numbers (shared text drawing)

static void mu_escape_pdf_string(fz_context *ctx, fz_buffer *buf, const char *s) {
    fz_append_byte(ctx, buf, '(');
    for (; *s; s++) {
        if (*s == '(' || *s == ')' || *s == '\\') fz_append_byte(ctx, buf, '\\');
        fz_append_byte(ctx, buf, *s);
    }
    fz_append_byte(ctx, buf, ')');
}

// Ensure a base-14 Helvetica font "Helv" (and, if alpha<1, a "GSwm" ExtGState)
// in the page resources.
static void mu_ensure_text_res(fz_context *ctx, pdf_document *doc, pdf_page *page, float alpha) {
    pdf_obj *res = pdf_dict_get(ctx, page->obj, PDF_NAME(Resources));
    if (!res) res = pdf_dict_put_dict(ctx, page->obj, PDF_NAME(Resources), 2);
    pdf_obj *fonts = pdf_dict_get(ctx, res, PDF_NAME(Font));
    if (!fonts) fonts = pdf_dict_put_dict(ctx, res, PDF_NAME(Font), 2);
    if (!pdf_dict_gets(ctx, fonts, "Helv")) {
        pdf_obj *f = pdf_new_dict(ctx, doc, 3);
        pdf_dict_puts_drop(ctx, f, "Type", pdf_new_name(ctx, "Font"));
        pdf_dict_puts_drop(ctx, f, "Subtype", pdf_new_name(ctx, "Type1"));
        pdf_dict_puts_drop(ctx, f, "BaseFont", pdf_new_name(ctx, "Helvetica"));
        pdf_dict_puts_drop(ctx, fonts, "Helv", f);
    }
    if (alpha < 0.999f) {
        pdf_obj *egs = pdf_dict_get(ctx, res, PDF_NAME(ExtGState));
        if (!egs) egs = pdf_dict_put_dict(ctx, res, PDF_NAME(ExtGState), 2);
        if (!pdf_dict_gets(ctx, egs, "GSwm")) {
            pdf_obj *gs = pdf_new_dict(ctx, doc, 2);
            pdf_dict_puts_drop(ctx, gs, "ca", pdf_new_real(ctx, alpha));
            pdf_dict_puts_drop(ctx, gs, "CA", pdf_new_real(ctx, alpha));
            pdf_dict_puts_drop(ctx, egs, "GSwm", gs);
        }
    }
}

static void mu_append_contents(fz_context *ctx, pdf_document *doc, pdf_page *page, fz_buffer *cb) {
    pdf_obj *newref = pdf_add_stream(ctx, doc, cb, NULL, 0);
    pdf_obj *contents = pdf_dict_get(ctx, page->obj, PDF_NAME(Contents));
    if (pdf_is_array(ctx, contents)) {
        pdf_array_push_drop(ctx, contents, newref);
    } else {
        pdf_obj *arr = pdf_new_array(ctx, doc, 2);
        if (contents) pdf_array_push(ctx, arr, contents);
        pdf_array_push_drop(ctx, arr, newref);
        pdf_dict_put_drop(ctx, page->obj, PDF_NAME(Contents), arr);
    }
}

// Draw `text` on `page` in Helvetica. If `rotateDeg`!=0 the text is centred and
// rotated about (x,y); otherwise it's drawn with its baseline at (x,y).
static void mu_draw_text(fz_context *ctx, pdf_document *doc, pdf_page *page,
                         const char *text, float size, float r, float g, float b,
                         float x, float y, float rotateDeg, float alpha) {
    mu_ensure_text_res(ctx, doc, page, alpha);
    float textw = size * 0.5f * (float)strlen(text);
    fz_buffer *cb = fz_new_buffer(ctx, 160);
    fz_append_string(ctx, cb, "q ");
    if (alpha < 0.999f) fz_append_string(ctx, cb, "/GSwm gs ");
    fz_append_printf(ctx, cb, "%g %g %g rg ", r, g, b);
    if (rotateDeg != 0) {
        float rad = rotateDeg * 3.14159265f / 180.0f;
        float c = cosf(rad), s = sinf(rad);
        fz_append_printf(ctx, cb, "%g %g %g %g %g %g cm ", c, s, -s, c, x, y);
        fz_append_printf(ctx, cb, "BT /Helv %g Tf %g %g Td ", size, -textw / 2, -size / 3);
    } else {
        fz_append_printf(ctx, cb, "BT /Helv %g Tf %g %g Td ", size, x, y);
    }
    mu_escape_pdf_string(ctx, cb, text);
    fz_append_string(ctx, cb, " Tj ET Q\n");
    mu_append_contents(ctx, doc, page, cb);
    fz_drop_buffer(ctx, cb);
}

+ (BOOL)watermarkPDFAtPath:(NSString *)inPath
                    toPath:(NSString *)outPath
                      text:(NSString *)text
                   opacity:(CGFloat)opacity
                  fontSize:(CGFloat)fontSize
                  diagonal:(BOOL)diagonal
                       red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b
                     pages:(NSArray<NSNumber *> *)pages {
    if (text.length == 0) return NO;
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    pdf_page *page = NULL;
    const char *txt = text.UTF8String;
    NSSet *want = pages ? [NSSet setWithArray:pages] : nil;
    fz_var(page);
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        for (int i = 0; i < n; i++) {
            if (want && ![want containsObject:@(i)]) continue;
            page = pdf_load_page(ctx, doc, i);
            fz_rect box = pdf_bound_page(ctx, page, FZ_MEDIA_BOX);
            float cx = (box.x0 + box.x1) / 2, cy = (box.y0 + box.y1) / 2;
            mu_draw_text(ctx, doc, page, txt, (float)fontSize, r, g, b,
                         cx, cy, diagonal ? 45.0f : 0.0f, (float)opacity);
            fz_drop_page(ctx, (fz_page *)page); page = NULL;
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (page) fz_drop_page(ctx, (fz_page *)page);
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (BOOL)pageNumbersPDFAtPath:(NSString *)inPath
                      toPath:(NSString *)outPath
                      labels:(NSArray<NSString *> *)labels
                    position:(NSInteger)position
                    fontSize:(CGFloat)fontSize {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    pdf_page *page = NULL;
    float fs = (float)fontSize, margin = 28.0f;
    fz_var(page);
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        for (int i = 0; i < n && i < (int)labels.count; i++) {
            NSString *label = labels[i];
            if (label.length == 0) continue;
            const char *txt = label.UTF8String;
            page = pdf_load_page(ctx, doc, i);
            fz_rect box = pdf_bound_page(ctx, page, FZ_MEDIA_BOX);
            float tw = fs * 0.5f * (float)strlen(txt);
            float x, y;
            switch (position) {
                case 1:  x = box.x1 - margin - tw; y = box.y0 + margin; break;   // bottom-right
                case 2:  x = box.x0 + margin;      y = box.y0 + margin; break;   // bottom-left
                case 3:  x = (box.x0 + box.x1)/2 - tw/2; y = box.y1 - margin; break; // top-center
                case 4:  x = box.x1 - margin - tw; y = box.y1 - margin; break;   // top-right
                default: x = (box.x0 + box.x1)/2 - tw/2; y = box.y0 + margin; break; // bottom-center
            }
            mu_draw_text(ctx, doc, page, txt, fs, 0, 0, 0, x, y, 0, 1.0f);
            fz_drop_page(ctx, (fz_page *)page); page = NULL;
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (page) fz_drop_page(ctx, (fz_page *)page);
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

#pragma mark - OCR (make scanned PDFs searchable)

typedef struct {
    __unsafe_unretained BOOL (^block)(int page, int pageCount, int percent);
    int pageCount;
} MuOcrCtx;

// Tesseract progress trampoline: return non-zero to cancel, zero to continue.
static int mu_ocr_progress(fz_context *ctx, void *arg, int page, int percent) {
    MuOcrCtx *p = (MuOcrCtx *)arg;
    if (p && p->block) return p->block(page, p->pageCount, percent) ? 0 : 1;
    return 0;
}

// Build a pdfocr writer option string from language/dir/dpi.
static NSString *mu_ocr_opts(NSString *language, NSString *dataDir, int dpi) {
    NSMutableString *o = [NSMutableString stringWithFormat:
        @"compression=flate,ocr-language=%@,resolution=%d",
        language.length ? language : @"eng", dpi];
    if (dataDir.length) [o appendFormat:@",ocr-datadir=%@", dataDir];
    return o;
}

// Locate the bundled tessdata directory (the folder holding <lang>.traineddata).
// Self-sufficient so OCR works even if the caller passes no path; handles both a
// "tessdata/" folder-reference layout and a flattened (bundle-root) layout.
static NSString *mu_tessdata_dir(NSString *provided) {
    if (provided.length) return provided;
    NSString *eng = [[NSBundle mainBundle] pathForResource:@"eng" ofType:@"traineddata" inDirectory:@"tessdata"];
    if (!eng) eng = [[NSBundle mainBundle] pathForResource:@"eng" ofType:@"traineddata"];
    return eng.length ? eng.stringByDeletingLastPathComponent : nil;
}

+ (BOOL)ocrAvailable {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL available = YES;
    fz_document_writer *wri = NULL;
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ocrprobe.pdf"];
    // Probe with the bundled tessdata so Tesseract can initialise cleanly when OCR
    // IS compiled in. The pdfocr band writer eagerly inits Tesseract at creation,
    // so an empty-options probe would fail to load "eng" and look unavailable even
    // on a good build. We therefore (a) pass a real datadir, and (b) treat ONLY
    // FZ_ERROR_UNSUPPORTED ("No OCR support in this build") as truly unavailable —
    // a Tesseract-init failure means OCR is present, just mis-configured.
    NSString *dataDir = mu_tessdata_dir(nil);
    NSString *opts = dataDir.length
        ? [NSString stringWithFormat:@"ocr-language=eng,ocr-datadir=%@", dataDir] : @"";
    const char *copts = opts.UTF8String;
    fz_try(ctx) {
        wri = fz_new_pdfocr_writer(ctx, tmp.fileSystemRepresentation, copts);
    }
    fz_catch(ctx) {
        if (fz_caught(ctx) == FZ_ERROR_UNSUPPORTED) available = NO;
    }
    if (wri) fz_drop_document_writer(ctx, wri);
    fz_drop_context(ctx);
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    return available;
}

+ (BOOL)ocrPDFAtPath:(NSString *)inPath
              toPath:(NSString *)outPath
            language:(NSString *)language
             dataDir:(NSString *)dataDir
          resolution:(NSInteger)resolution
            progress:(BOOL (^)(int, int, int))progress {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    fz_document *doc = NULL;
    fz_document_writer *wri = NULL;
    int dpi = resolution > 0 ? (int)resolution : 200;
    NSString *optStr = mu_ocr_opts(language, mu_tessdata_dir(dataDir), dpi);  // keep alive for UTF8String
    const char *copts = optStr.UTF8String;
    MuOcrCtx pc; pc.block = progress; pc.pageCount = 0;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = fz_open_document(ctx, inPath.fileSystemRepresentation);
        int n = fz_count_pages(ctx, doc);
        pc.pageCount = n;
        wri = fz_new_pdfocr_writer(ctx, outPath.fileSystemRepresentation, copts);
        if (progress) fz_pdfocr_writer_set_progress(ctx, wri, mu_ocr_progress, &pc);
        for (int i = 0; i < n; i++) {
            fz_page *pg = fz_load_page(ctx, doc, i);
            fz_rect b = fz_bound_page(ctx, pg);
            fz_device *dev = fz_begin_page(ctx, wri, b);
            fz_run_page(ctx, pg, dev, fz_identity, NULL);
            fz_end_page(ctx, wri);
            fz_drop_page(ctx, pg);
        }
        fz_close_document_writer(ctx, wri);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (wri) fz_drop_document_writer(ctx, wri);
    if (doc) fz_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

+ (NSString *)ocrPageTextAtPath:(NSString *)inPath
                           page:(NSInteger)page
                       language:(NSString *)language
                        dataDir:(NSString *)dataDir
                     resolution:(NSInteger)resolution {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return nil;
    NSString *result = nil;
    fz_document *doc = NULL;
    fz_document_writer *wri = NULL;
    fz_document *outdoc = NULL;
    fz_stext_page *sp = NULL;
    fz_buffer *buf = NULL;
    fz_output *out = NULL;
    fz_var(sp); fz_var(buf); fz_var(out); fz_var(outdoc);
    int dpi = resolution > 0 ? (int)resolution : 200;
    NSString *optStr = mu_ocr_opts(language, mu_tessdata_dir(dataDir), dpi);  // keep alive for UTF8String
    const char *copts = optStr.UTF8String;
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"ocrpreview-%@.pdf", [[NSUUID UUID] UUIDString]]];
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = fz_open_document(ctx, inPath.fileSystemRepresentation);
        int n = fz_count_pages(ctx, doc);
        int idx = (int)page; if (idx < 0) idx = 0; if (idx >= n) idx = n - 1;
        // OCR just this page into a temp PDF…
        wri = fz_new_pdfocr_writer(ctx, tmp.fileSystemRepresentation, copts);
        fz_page *pg = fz_load_page(ctx, doc, idx);
        fz_rect b = fz_bound_page(ctx, pg);
        fz_device *dev = fz_begin_page(ctx, wri, b);
        fz_run_page(ctx, pg, dev, fz_identity, NULL);
        fz_end_page(ctx, wri);
        fz_drop_page(ctx, pg);
        fz_close_document_writer(ctx, wri);
        fz_drop_document_writer(ctx, wri); wri = NULL;
        // …then read the recognised text back out.
        outdoc = fz_open_document(ctx, tmp.fileSystemRepresentation);
        fz_stext_options so; memset(&so, 0, sizeof so);
        sp = fz_new_stext_page_from_page_number(ctx, outdoc, 0, &so);
        buf = fz_new_buffer(ctx, 1024);
        out = fz_new_output_with_buffer(ctx, buf);
        fz_print_stext_page_as_text(ctx, out, sp);
        fz_close_output(ctx, out);
        unsigned char *data; size_t len = fz_buffer_storage(ctx, buf, &data);
        result = [[NSString alloc] initWithBytes:data length:len encoding:NSUTF8StringEncoding];
    }
    fz_catch(ctx) { result = nil; }
    if (out) fz_drop_output(ctx, out);
    if (buf) fz_drop_buffer(ctx, buf);
    if (sp) fz_drop_stext_page(ctx, sp);
    if (wri) fz_drop_document_writer(ctx, wri);
    if (outdoc) fz_drop_document(ctx, outdoc);
    if (doc) fz_drop_document(ctx, doc);
    fz_drop_context(ctx);
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    return result;
}

#pragma mark - Forms

+ (NSArray<MuFormField *> *)formFieldsAtPath:(NSString *)path {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return @[];
    NSMutableArray<MuFormField *> *out = [NSMutableArray array];
    pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, path.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        int idx = 0;
        for (int p = 0; p < n; p++) {
            pdf_page *page = NULL; fz_var(page);
            fz_try(ctx) {
                page = pdf_load_page(ctx, doc, p);
                fz_matrix ctm; pdf_page_transform(ctx, page, NULL, &ctm);
                for (pdf_annot *w = pdf_first_widget(ctx, page); w; w = pdf_next_widget(ctx, w)) {
                    enum pdf_widget_type t = pdf_widget_type(ctx, w);
                    MuFormField *f = [MuFormField new];
                    f.index = idx++; f.page = p; f.type = (NSInteger)t;
                    fz_rect r = fz_transform_rect(pdf_annot_rect(ctx, w), ctm);
                    f.rect = CGRectMake(r.x0, r.y0, r.x1 - r.x0, r.y1 - r.y0);
                    char *nm = pdf_load_field_name(ctx, pdf_annot_obj(ctx, w));
                    f.name = nm ? [NSString stringWithUTF8String:nm] : @"";
                    if (nm) fz_free(ctx, nm);
                    const char *lbl = pdf_annot_field_label(ctx, w);
                    f.label = lbl ? [NSString stringWithUTF8String:lbl] : @"";
                    const char *v = pdf_annot_field_value(ctx, w);
                    f.value = v ? [NSString stringWithUTF8String:v] : @"";
                    if (t == PDF_WIDGET_TYPE_CHECKBOX || t == PDF_WIDGET_TYPE_RADIOBUTTON) {
                        // Normalise buttons to "1"/"0" against THIS widget's on-state.
                        // Raw /V is the export name ("Yes", "Male") and is INHERITED by
                        // every radio kid — comparing per-widget makes only the actually
                        // selected option report "1" and round-trips through fill safely.
                        pdf_obj *on = pdf_button_field_on_state(ctx, pdf_annot_obj(ctx, w));
                        const char *onName = (on && pdf_is_name(ctx, on)) ? pdf_to_name(ctx, on) : NULL;
                        BOOL isOn = v && v[0] && (onName ? strcmp(v, onName) == 0 : strcmp(v, "Off") != 0);
                        f.value = isOn ? @"1" : @"0";
                    }
                    if (t == PDF_WIDGET_TYPE_COMBOBOX || t == PDF_WIDGET_TYPE_LISTBOX) {
                        int cnt = pdf_choice_widget_options(ctx, w, 0, NULL);
                        if (cnt > 0) {
                            const char **opts = NULL;
                            fz_var(opts);
                            fz_try(ctx) {
                                opts = fz_malloc(ctx, cnt * sizeof(char *));
                                pdf_choice_widget_options(ctx, w, 0, opts);
                                NSMutableArray *os = [NSMutableArray array];
                                for (int k = 0; k < cnt; k++)
                                    [os addObject:(opts[k] ? [NSString stringWithUTF8String:opts[k]] : @"")];
                                f.options = os;
                            }
                            fz_always(ctx) { fz_free(ctx, opts); }
                            fz_catch(ctx) { fz_rethrow(ctx); }
                        }
                    }
                    [out addObject:f];
                }
            }
            fz_always(ctx) { if (page) fz_drop_page(ctx, (fz_page *)page); }
            fz_catch(ctx) { /* skip page */ }
        }
    }
    fz_catch(ctx) { }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return out;
}

+ (BOOL)fillFormAtPath:(NSString *)inPath
                toPath:(NSString *)outPath
                values:(NSDictionary<NSNumber *, NSString *> *)values {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO; pdf_document *doc = NULL;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        int idx = 0;
        for (int p = 0; p < n; p++) {
            pdf_page *page = NULL; fz_var(page);
            fz_try(ctx) {
                page = pdf_load_page(ctx, doc, p);
                for (pdf_annot *w = pdf_first_widget(ctx, page); w; w = pdf_next_widget(ctx, w)) {
                    NSString *val = values[@(idx)];
                    idx++;
                    if (!val) continue;
                    enum pdf_widget_type t = pdf_widget_type(ctx, w);
                    const char *cv = val.UTF8String;
                    if (t == PDF_WIDGET_TYPE_TEXT) {
                        pdf_set_text_field_value(ctx, w, cv);
                    } else if (t == PDF_WIDGET_TYPE_CHECKBOX || t == PDF_WIDGET_TYPE_RADIOBUTTON) {
                        // ON unless explicitly empty/0/off/false — matches the UI's isOn()
                        // semantics, so a pre-checked box ("Yes") is never silently
                        // unchecked just because its export name isn't "1".
                        NSString *lv = val.lowercaseString;
                        BOOL want = !(val.length == 0 || [lv isEqualToString:@"0"] ||
                                      [lv isEqualToString:@"off"] || [lv isEqualToString:@"false"]);
                        const char *cur = pdf_annot_field_value(ctx, w);
                        pdf_obj *on = pdf_button_field_on_state(ctx, pdf_annot_obj(ctx, w));
                        const char *onName = (on && pdf_is_name(ctx, on)) ? pdf_to_name(ctx, on) : NULL;
                        BOOL isOn = cur && (onName ? strcmp(cur, onName) == 0 : strcmp(cur, "Off") != 0);
                        if (t == PDF_WIDGET_TYPE_RADIOBUTTON) {
                            // Selecting one option deselects its siblings via the group /V;
                            // never toggle a selected radio "off" (groups can't be cleared).
                            if (want && !isOn) pdf_toggle_widget(ctx, w);
                        } else if (want != isOn) {
                            pdf_toggle_widget(ctx, w);
                        }
                    } else if (t == PDF_WIDGET_TYPE_COMBOBOX || t == PDF_WIDGET_TYPE_LISTBOX) {
                        pdf_set_choice_field_value(ctx, w, cv);
                    }
                }
            }
            fz_always(ctx) { if (page) fz_drop_page(ctx, (fz_page *)page); }
            fz_catch(ctx) { /* skip page */ }
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

#pragma mark - Fill & Sign

+ (BOOL)stampPDFAtPath:(NSString *)inPath
                toPath:(NSString *)outPath
                stamps:(NSArray<MuStamp *> *)stamps {
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) return NO;
    BOOL ok = NO;
    pdf_document *doc = NULL;
    int counter = 0;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        doc = pdf_open_document(ctx, inPath.fileSystemRepresentation);
        int n = pdf_count_pages(ctx, doc);
        for (MuStamp *s in stamps) {
            int pi = (int)s.page;
            if (pi < 0 || pi >= n || s.imageData.length == 0) continue;
            pdf_page *page = NULL; fz_buffer *imgbuf = NULL; fz_image *image = NULL;
            fz_var(page); fz_var(imgbuf); fz_var(image);
            fz_try(ctx) {
                page = pdf_load_page(ctx, doc, pi);
                imgbuf = fz_new_buffer_from_copied_data(ctx, s.imageData.bytes, s.imageData.length);
                image = fz_new_image_from_buffer(ctx, imgbuf);
                pdf_obj *imgref = pdf_add_image(ctx, doc, image);

                pdf_obj *res = pdf_dict_get(ctx, page->obj, PDF_NAME(Resources));
                if (!res) res = pdf_dict_put_dict(ctx, page->obj, PDF_NAME(Resources), 2);
                pdf_obj *xobj = pdf_dict_get(ctx, res, PDF_NAME(XObject));
                if (!xobj) xobj = pdf_dict_put_dict(ctx, res, PDF_NAME(XObject), 4);
                char nm[32]; snprintf(nm, sizeof nm, "MuSig%d", counter++);
                pdf_dict_puts(ctx, xobj, nm, imgref);
                pdf_drop_obj(ctx, imgref);

                // Map the image unit square onto the top-left rect, then to PDF space.
                fz_matrix ctm; pdf_page_transform(ctx, page, NULL, &ctm);
                CGRect r = s.rect;
                fz_matrix mv = fz_make_matrix(r.size.width, 0, 0, -r.size.height,
                                              r.origin.x, r.origin.y + r.size.height);
                fz_matrix m = fz_concat(mv, fz_invert_matrix(ctm));
                fz_buffer *cb = fz_new_buffer(ctx, 128);
                fz_append_printf(ctx, cb, "q %g %g %g %g %g %g cm /%s Do Q\n",
                                 m.a, m.b, m.c, m.d, m.e, m.f, nm);
                pdf_obj *newref = pdf_add_stream(ctx, doc, cb, NULL, 0);
                fz_drop_buffer(ctx, cb);
                pdf_obj *contents = pdf_dict_get(ctx, page->obj, PDF_NAME(Contents));
                if (pdf_is_array(ctx, contents)) {
                    pdf_array_push_drop(ctx, contents, newref);
                } else {
                    pdf_obj *arr = pdf_new_array(ctx, doc, 2);
                    if (contents) pdf_array_push(ctx, arr, contents);   // skip NULL when the page had no /Contents
                    pdf_array_push_drop(ctx, arr, newref);
                    pdf_dict_put_drop(ctx, page->obj, PDF_NAME(Contents), arr);
                }
            }
            fz_always(ctx) {
                if (image) fz_drop_image(ctx, image);
                if (imgbuf) fz_drop_buffer(ctx, imgbuf);
                if (page) fz_drop_page(ctx, (fz_page *)page);
            }
            fz_catch(ctx) { /* skip this stamp, keep going */ }
        }
        pdf_write_options opts = MuToolSaveOpts();
        pdf_save_document(ctx, doc, outPath.fileSystemRepresentation, &opts);
        ok = YES;
    }
    fz_catch(ctx) { ok = NO; }
    if (doc) pdf_drop_document(ctx, doc);
    fz_drop_context(ctx);
    return ok;
}

@end
