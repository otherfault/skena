#include "skia_shim.h"

#include <SDL3/SDL.h>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <utility>

#include "include/core/SkBlendMode.h"
#include "include/core/SkCanvas.h"
#include "include/core/SkColorSpace.h"
#include "include/core/SkData.h"
#include "include/core/SkFont.h"
#include "include/core/SkFontMgr.h"
#include "include/core/SkImage.h"
#include "include/core/SkPaint.h"
#include "include/core/SkRRect.h"
#include "include/core/SkRect.h"
#include "include/core/SkSurface.h"
#include "include/core/SkTextBlob.h"
#include "include/core/SkTypeface.h"

#if __has_include("include/gpu/ganesh/GrDirectContext.h")
#include "include/gpu/ganesh/GrBackendSurface.h"
#include "include/gpu/ganesh/GrDirectContext.h"
#include "include/gpu/ganesh/SkSurfaceGanesh.h"
#include "include/gpu/ganesh/gl/GrGLAssembleInterface.h"
#include "include/gpu/ganesh/gl/GrGLBackendSurface.h"
#include "include/gpu/ganesh/gl/GrGLDirectContext.h"
#include "include/gpu/ganesh/gl/GrGLInterface.h"
#include "include/gpu/ganesh/gl/GrGLTypes.h"
#else
#include "include/gpu/GrBackendSurface.h"
#include "include/gpu/GrDirectContext.h"
#include "include/gpu/gl/GrGLAssembleInterface.h"
#include "include/gpu/gl/GrGLInterface.h"
#include "include/gpu/gl/GrGLTypes.h"
#endif

#if __has_include("include/ports/SkFontMgr_empty.h")
#include "include/ports/SkFontMgr_empty.h"
#endif

#ifdef __ANDROID__
// libskia.a di bundle SkenaCoreLibs dibangun dengan libc++ yang masih
// mengekspor std::__ndk1::__hash_memory(). NDK r28c tidak punya simbol ini,
// jadi kita sediakan implementasi lokal dengan nama yang persis sama.
extern "C" size_t skena_ndk_hash_memory(const void* ptr, size_t len)
    __asm__("_ZNSt6__ndk113__hash_memoryEPKvm");

extern "C" size_t skena_ndk_hash_memory(const void* ptr, size_t len) {
    const auto* bytes = static_cast<const unsigned char*>(ptr);
    size_t hash = sizeof(size_t) == 8 ? 1469598103934665603ULL : 2166136261u;
    const size_t prime = sizeof(size_t) == 8 ? 1099511628211ULL : 16777619u;
    for (size_t i = 0; i < len; ++i) {
        hash ^= bytes[i];
        hash *= prime;
    }
    return hash;
}
#endif

struct NamedTypefaceEntry {
    bool active = false;
    char name[64] = {0};
    sk_sp<SkTypeface> typeface;
};

struct FontCacheEntry {
    uint32_t typeface_key = 0;
    float size = 0.0f;
    SkFont font;
};

struct SkenaSkiaContext {
    static constexpr int kMaxNamedTypefaces = 32;
    static constexpr int kFontCacheCapacity = 24;

    sk_sp<GrDirectContext> gr_context;
    sk_sp<SkSurface> surface;
    SkCanvas* active_canvas = nullptr;

    sk_sp<SkTypeface> default_typeface;
    NamedTypefaceEntry named_typefaces[kMaxNamedTypefaces];

    int width = 0;
    int height = 0;
    float content_scale = 1.0f;

    // Cache SkPaint agar tidak membuat ulang objek di setiap draw call
    SkPaint fill_paint;
    SkPaint stroke_paint;
    SkPaint text_paint;
    SkPaint clear_paint;

    // Ring cache SkFont per kombinasi (typeface_key, size)
    FontCacheEntry font_cache[kFontCacheCapacity];
    int font_cache_count = 0;
    int font_cache_next_evict = 0;

    SkenaSkiaContext() {
        fill_paint.setAntiAlias(true);
        fill_paint.setStyle(SkPaint::kFill_Style);

        stroke_paint.setAntiAlias(true);
        stroke_paint.setStyle(SkPaint::kStroke_Style);

        text_paint.setAntiAlias(true);

        clear_paint.setBlendMode(SkBlendMode::kClear);
    }
};

struct SkenaSkiaImage {
    sk_sp<SkImage> image;
};

struct SkenaOffscreen {
    sk_sp<SkSurface> surface;
    int width = 0;
    int height = 0;
};

struct SkenaTextBlob {
    sk_sp<SkTextBlob> blob;
    float width = 0.0f;
};

// Setiap canvas (utama/offscreen) selalu dimulai dari matriks identitas lalu
// diskalakan. Semua koordinat widget tetap dalam unit logis/CSS px.
static void apply_content_scale(SkenaSkiaContext* ctx, SkCanvas* canvas) {
    if (!canvas || !ctx) return;
    canvas->resetMatrix();
    if (ctx->content_scale > 0.0f && std::fabs(ctx->content_scale - 1.0f) > 0.0001f) {
        canvas->scale(ctx->content_scale, ctx->content_scale);
    }
}

void skia_set_content_scale(SkenaSkiaContext* ctx, float scale) {
    if (!ctx || !(scale > 0.0f)) return;
    // Canvas utama tetap identitas (framebuffer sudah physical). Skala hanya
    // dipakai surface offscreen dan saat meletakkannya kembali ke canvas utama.
    ctx->content_scale = scale;
}

static inline SkCanvas* get_canvas(SkenaSkiaContext* ctx) {
    if (!ctx) return nullptr;
    if (ctx->active_canvas) return ctx->active_canvas;
    return ctx->surface ? ctx->surface->getCanvas() : nullptr;
}

static sk_sp<SkTypeface> load_typeface_from_file(const char* font_path) {
    if (!font_path) return nullptr;
#if __has_include("include/ports/SkFontMgr_empty.h")
    sk_sp<SkFontMgr> mgr = SkFontMgr_New_Custom_Empty();
    if (mgr) {
        return mgr->makeFromFile(font_path);
    }
    return nullptr;
#else
    return SkTypeface::MakeFromFile(font_path);
#endif
}

static sk_sp<SkTypeface> resolve_typeface(SkenaSkiaContext* ctx, const char* name, uint32_t* out_key) {
    if (out_key) *out_key = 0;
    if (!ctx) return nullptr;

    if (!name || name[0] == '\0' || std::strcmp(name, "default") == 0) {
        return ctx->default_typeface;
    }

    for (int i = 0; i < SkenaSkiaContext::kMaxNamedTypefaces; ++i) {
        if (ctx->named_typefaces[i].active && std::strcmp(ctx->named_typefaces[i].name, name) == 0) {
            if (out_key) *out_key = static_cast<uint32_t>(i + 1);
            return ctx->named_typefaces[i].typeface;
        }
    }

    return ctx->default_typeface;
}

static SkFont& get_cached_font(SkenaSkiaContext* ctx, const char* typeface_name, float size) {
    if (size <= 0.0f) size = 16.0f;

    uint32_t tf_key = 0;
    sk_sp<SkTypeface> tf = resolve_typeface(ctx, typeface_name, &tf_key);

    for (int i = 0; i < ctx->font_cache_count; ++i) {
        if (ctx->font_cache[i].typeface_key == tf_key &&
            std::fabs(ctx->font_cache[i].size - size) < 0.01f) {
            return ctx->font_cache[i].font;
        }
    }

    SkFont font(std::move(tf), size);
    font.setEdging(SkFont::Edging::kAntiAlias);
    font.setSubpixel(true);

    int slot = 0;
    if (ctx->font_cache_count < SkenaSkiaContext::kFontCacheCapacity) {
        slot = ctx->font_cache_count++;
    } else {
        slot = ctx->font_cache_next_evict;
        ctx->font_cache_next_evict = (ctx->font_cache_next_evict + 1) % SkenaSkiaContext::kFontCacheCapacity;
    }

    ctx->font_cache[slot].typeface_key = tf_key;
    ctx->font_cache[slot].size = size;
    ctx->font_cache[slot].font = std::move(font);
    return ctx->font_cache[slot].font;
}

static const char* kFallbackFontPaths[] = {
    "assets/font.ttf",
    "assets/fonts/default.ttf",
    "/usr/share/fonts/noto/NotoSans-Regular.ttf",
    "/usr/share/fonts/TTF/DejaVuSans.ttf",
    "/usr/share/fonts/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/liberation/LiberationSans-Regular.ttf",
    "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
    "/usr/share/fonts/Adwaita/AdwaitaSans-Regular.ttf",
    "/usr/share/fonts/gnu-free/FreeSans.ttf",
    "/System/Library/Fonts/Supplemental/Arial.ttf",
    "/System/Library/Fonts/Helvetica.ttc",
    "C:\\Windows\\Fonts\\segoeui.ttf",
    "C:\\Windows\\Fonts\\arial.ttf",
};

extern "C" {

SkenaSkiaContext* skia_gl_create(void) {
    sk_sp<const GrGLInterface> iface = GrGLMakeAssembledInterface(
        nullptr,
        [](void*, const char* name) -> GrGLFuncPtr {
            return reinterpret_cast<GrGLFuncPtr>(SDL_GL_GetProcAddress(name));
        }
    );
    if (!iface) {
        iface = GrGLMakeNativeInterface();
    }
    if (!iface) {
        std::fprintf(stderr, "[SkiaShim] Gagal merakit GrGLInterface\n");
        return nullptr;
    }

    sk_sp<GrDirectContext> gr_ctx = GrDirectContexts::MakeGL(iface);
    if (!gr_ctx) {
        std::fprintf(stderr, "[SkiaShim] GrDirectContexts::MakeGL gagal\n");
        return nullptr;
    }

    auto* ctx = new SkenaSkiaContext();
    ctx->gr_context = std::move(gr_ctx);
    return ctx;
}

void skia_gl_destroy(SkenaSkiaContext* ctx) {
    if (!ctx) return;
    ctx->active_canvas = nullptr;
    ctx->surface.reset();
    if (ctx->gr_context) {
        ctx->gr_context->abandonContext();
        ctx->gr_context.reset();
    }
    delete ctx;
}

bool skia_gl_begin_frame(SkenaSkiaContext* ctx, int width, int height) {
    if (!ctx || !ctx->gr_context || width <= 0 || height <= 0) return false;

    if (!ctx->surface || ctx->width != width || ctx->height != height) {
        ctx->active_canvas = nullptr;
        ctx->surface.reset();

        GrGLFramebufferInfo fb_info;
        fb_info.fFBOID = 0;
        fb_info.fFormat = 0x8058; // GL_RGBA8

        GrBackendRenderTarget target = GrBackendRenderTargets::MakeGL(
            width,
            height,
            0,
            8,
            fb_info
        );

        ctx->surface = SkSurfaces::WrapBackendRenderTarget(
            ctx->gr_context.get(),
            target,
            kBottomLeft_GrSurfaceOrigin,
            kRGBA_8888_SkColorType,
            nullptr,
            nullptr
        );

        if (!ctx->surface) return false;
        ctx->width = width;
        ctx->height = height;
    }

    ctx->active_canvas = ctx->surface->getCanvas();
    return true;
}

void skia_gl_end_frame(SkenaSkiaContext* ctx) {
    if (!ctx || !ctx->gr_context) return;
    ctx->gr_context->flushAndSubmit();
}

void skia_clear(SkenaSkiaContext* ctx, uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    SkCanvas* canvas = get_canvas(ctx);
    if (!canvas) return;
    // clear() mengisi seluruh device surface; matrix konten tidak boleh
    // mengecilkan area clear saat content_scale > 1.
    const SkMatrix saved = canvas->getTotalMatrix();
    canvas->resetMatrix();
    canvas->clear(SkColorSetARGB(a, r, g, b));
    canvas->setMatrix(saved);
}

void skia_clear_rect(SkenaSkiaContext* ctx, float x, float y, float w, float h) {
    SkCanvas* canvas = get_canvas(ctx);
    if (!canvas) return;
    canvas->drawRect(SkRect::MakeXYWH(x, y, w, h), ctx->clear_paint);
}

void skia_draw_rect(
    SkenaSkiaContext* ctx,
    float x, float y, float w, float h,
    float r_tl, float r_tr, float r_br, float r_bl,
    uint8_t fill_r, uint8_t fill_g, uint8_t fill_b, uint8_t fill_a,
    float border_w,
    uint8_t border_r, uint8_t border_g, uint8_t border_b, uint8_t border_a
) {
    SkCanvas* canvas = get_canvas(ctx);
    if (!canvas) return;

    SkRect rect = SkRect::MakeXYWH(x, y, w, h);
    const bool has_radius = (r_tl > 0.0f || r_tr > 0.0f || r_br > 0.0f || r_bl > 0.0f);

    if (!has_radius) {
        if (fill_a > 0) {
            ctx->fill_paint.setColor(SkColorSetARGB(fill_a, fill_r, fill_g, fill_b));
            canvas->drawRect(rect, ctx->fill_paint);
        }
        if (border_w > 0.0f && border_a > 0) {
            ctx->stroke_paint.setStrokeWidth(border_w);
            ctx->stroke_paint.setColor(SkColorSetARGB(border_a, border_r, border_g, border_b));
            canvas->drawRect(rect, ctx->stroke_paint);
        }
        return;
    }

    SkVector radii[4] = {
        { r_tl, r_tl },
        { r_tr, r_tr },
        { r_br, r_br },
        { r_bl, r_bl },
    };
    SkRRect rrect;
    rrect.setRectRadii(rect, radii);

    if (fill_a > 0) {
        ctx->fill_paint.setColor(SkColorSetARGB(fill_a, fill_r, fill_g, fill_b));
        canvas->drawRRect(rrect, ctx->fill_paint);
    }

    if (border_w > 0.0f && border_a > 0) {
        ctx->stroke_paint.setStrokeWidth(border_w);
        ctx->stroke_paint.setColor(SkColorSetARGB(border_a, border_r, border_g, border_b));
        canvas->drawRRect(rrect, ctx->stroke_paint);
    }
}

void skia_save(SkenaSkiaContext* ctx) {
    SkCanvas* canvas = get_canvas(ctx);
    if (canvas) canvas->save();
}

void skia_restore(SkenaSkiaContext* ctx) {
    SkCanvas* canvas = get_canvas(ctx);
    if (canvas) canvas->restore();
}

void skia_translate(SkenaSkiaContext* ctx, float dx, float dy) {
    SkCanvas* canvas = get_canvas(ctx);
    if (canvas) canvas->translate(dx, dy);
}

void skia_scale(SkenaSkiaContext* ctx, float sx, float sy) {
    SkCanvas* canvas = get_canvas(ctx);
    if (canvas) canvas->scale(sx, sy);
}

void skia_rotate(SkenaSkiaContext* ctx, float degrees) {
    SkCanvas* canvas = get_canvas(ctx);
    if (canvas) canvas->rotate(degrees);
}

void skia_clip_rect(SkenaSkiaContext* ctx, float x, float y, float w, float h) {
    SkCanvas* canvas = get_canvas(ctx);
    if (canvas) {
        canvas->clipRect(SkRect::MakeXYWH(x, y, w, h), true);
    }
}

bool skia_load_font(SkenaSkiaContext* ctx, const char* name, const char* font_path) {
    if (!ctx || !font_path) return false;

    sk_sp<SkTypeface> loaded = load_typeface_from_file(font_path);
    if (!loaded) return false;

    if (!name || name[0] == '\0' || std::strcmp(name, "default") == 0) {
        ctx->default_typeface = std::move(loaded);
        ctx->font_cache_count = 0;
        ctx->font_cache_next_evict = 0;
        return true;
    }

    int target_slot = -1;
    for (int i = 0; i < SkenaSkiaContext::kMaxNamedTypefaces; ++i) {
        if (ctx->named_typefaces[i].active && std::strcmp(ctx->named_typefaces[i].name, name) == 0) {
            target_slot = i;
            break;
        }
        if (target_slot < 0 && !ctx->named_typefaces[i].active) {
            target_slot = i;
        }
    }

    if (target_slot < 0) return false;

    auto& entry = ctx->named_typefaces[target_slot];
    entry.active = true;
    std::strncpy(entry.name, name, sizeof(entry.name) - 1);
    entry.name[sizeof(entry.name) - 1] = '\0';
    entry.typeface = std::move(loaded);

    // Jika belum ada default font eksplisit, jadikan font pertama sebagai fallback default
    if (!ctx->default_typeface) {
        ctx->default_typeface = entry.typeface;
    }

    ctx->font_cache_count = 0;
    ctx->font_cache_next_evict = 0;
    return true;
}

bool skia_load_default_font(SkenaSkiaContext* ctx, const char* font_path) {
    return skia_load_font(ctx, "default", font_path);
}

bool skia_load_default_font_memory(SkenaSkiaContext* ctx, const uint8_t* data, size_t len) {
    if (!ctx || !data || len == 0) return false;
    sk_sp<SkData> sk_data = SkData::MakeWithCopy(data, len);
    sk_sp<SkTypeface> loaded;
#if __has_include("include/ports/SkFontMgr_empty.h")
    sk_sp<SkFontMgr> mgr = SkFontMgr_New_Custom_Empty();
    if (mgr) {
        loaded = mgr->makeFromData(sk_data);
    }
#else
    loaded = SkTypeface::MakeFromData(sk_data);
#endif
    if (!loaded) return false;

    ctx->default_typeface = std::move(loaded);
    ctx->font_cache_count = 0;
    ctx->font_cache_next_evict = 0;
    return true;
}

bool skia_load_system_fallback_font(SkenaSkiaContext* ctx) {
    if (!ctx) return false;
    for (const char* path : kFallbackFontPaths) {
        if (skia_load_default_font(ctx, path)) {
            return true;
        }
    }
    return false;
}

void skia_draw_text(
    SkenaSkiaContext* ctx,
    const char* text,
    const char* typeface_name,
    float x, float y, float size,
    uint8_t r, uint8_t g, uint8_t b, uint8_t a
) {
    SkCanvas* canvas = get_canvas(ctx);
    if (!canvas || !text) return;

    SkFont& font = get_cached_font(ctx, typeface_name, size);
    ctx->text_paint.setColor(SkColorSetARGB(a, r, g, b));

    canvas->drawSimpleText(
        text, std::strlen(text), SkTextEncoding::kUTF8, x, y, font, ctx->text_paint
    );
}

float skia_measure_text(SkenaSkiaContext* ctx, const char* text, const char* typeface_name, float size) {
    if (!ctx || !text) return 0.0f;
    SkFont& font = get_cached_font(ctx, typeface_name, size);
    return font.measureText(text, std::strlen(text), SkTextEncoding::kUTF8);
}

SkenaTextBlob* skia_create_text_blob(
    SkenaSkiaContext* ctx,
    const char* text,
    const char* typeface_name,
    float size,
    float* out_width
) {
    if (out_width) *out_width = 0.0f;
    if (!ctx || !text) return nullptr;

    const size_t len = std::strlen(text);
    if (len == 0) return nullptr;

    SkFont& font = get_cached_font(ctx, typeface_name, size);
    const float w = font.measureText(text, len, SkTextEncoding::kUTF8);
    if (out_width) *out_width = w;

    sk_sp<SkTextBlob> blob = SkTextBlob::MakeFromText(text, len, font, SkTextEncoding::kUTF8);
    if (!blob) return nullptr;

    auto* out = new SkenaTextBlob();
    out->blob = std::move(blob);
    out->width = w;
    return out;
}

void skia_destroy_text_blob(SkenaTextBlob* blob) {
    delete blob;
}

void skia_draw_text_blob(
    SkenaSkiaContext* ctx,
    SkenaTextBlob* blob,
    float x, float y,
    uint8_t r, uint8_t g, uint8_t b, uint8_t a
) {
    SkCanvas* canvas = get_canvas(ctx);
    if (!canvas || !blob || !blob->blob) return;

    ctx->text_paint.setColor(SkColorSetARGB(a, r, g, b));
    canvas->drawTextBlob(blob->blob.get(), x, y, ctx->text_paint);
}

SkenaSkiaImage* skia_decode_image(const uint8_t* data, size_t len) {
    if (!data || len == 0) return nullptr;
    sk_sp<SkData> sk_data = SkData::MakeWithCopy(data, len);
    sk_sp<SkImage> img = SkImages::DeferredFromEncodedData(sk_data);
    if (!img) return nullptr;

    auto* wrapper = new SkenaSkiaImage();
    wrapper->image = std::move(img);
    return wrapper;
}

void skia_destroy_image(SkenaSkiaImage* img) {
    delete img;
}

void skia_draw_image(
    SkenaSkiaContext* ctx,
    SkenaSkiaImage* img,
    float x, float y, float w, float h,
    float radius
) {
    SkCanvas* canvas = get_canvas(ctx);
    if (!canvas || !img || !img->image) return;

    SkRect dst = SkRect::MakeXYWH(x, y, w, h);

    if (radius > 0.0f) {
        canvas->save();
        canvas->clipRRect(SkRRect::MakeRectXY(dst, radius, radius), true);
        canvas->drawImageRect(img->image, dst, SkSamplingOptions(SkFilterMode::kLinear));
        canvas->restore();
    } else {
        canvas->drawImageRect(img->image, dst, SkSamplingOptions(SkFilterMode::kLinear));
    }
}

// --- Offscreen Rendering ---

SkenaOffscreen* skia_offscreen_create(SkenaSkiaContext* ctx, int width, int height) {
    if (!ctx || width <= 0 || height <= 0) return nullptr;

    SkImageInfo info = SkImageInfo::MakeN32Premul(width, height);
    sk_sp<SkSurface> surf = ctx->gr_context
        ? SkSurfaces::RenderTarget(ctx->gr_context.get(), skgpu::Budgeted::kNo, info)
        : SkSurfaces::Raster(info);
    if (!surf) return nullptr;

    surf->getCanvas()->clear(SK_ColorTRANSPARENT);

    auto* off = new SkenaOffscreen();
    off->surface = std::move(surf);
    off->width = width;
    off->height = height;
    return off;
}

void skia_offscreen_destroy(SkenaOffscreen* off) {
    delete off;
}

void skia_offscreen_begin(SkenaSkiaContext* ctx, SkenaOffscreen* off) {
    if (!ctx || !off || !off->surface) return;
    ctx->active_canvas = off->surface->getCanvas();
    apply_content_scale(ctx, ctx->active_canvas);
}

void skia_offscreen_end(SkenaSkiaContext* ctx) {
    if (!ctx) return;
    ctx->active_canvas = ctx->surface ? ctx->surface->getCanvas() : nullptr;
}

void skia_offscreen_draw(SkenaSkiaContext* ctx, SkenaOffscreen* off, float x, float y) {
    SkCanvas* canvas = get_canvas(ctx);
    if (!canvas || !off || !off->surface) return;
    // Offscreen beresolusi physical, canvas utama identitas: konversi posisi
    // logis/CSS px ke pixel framebuffer sebelum menggambar.
    const float s = ctx->content_scale > 0.0f ? ctx->content_scale : 1.0f;
    off->surface->draw(canvas, x * s, y * s);
}

void skia_save_layer_alpha(SkenaSkiaContext* ctx, float x, float y, float w, float h, uint8_t alpha) {
    SkCanvas* canvas = get_canvas(ctx);
    if (canvas) {
        SkRect bounds = SkRect::MakeXYWH(x, y, w, h);
        canvas->saveLayerAlpha(&bounds, alpha);
    }
}

} // extern "C"
