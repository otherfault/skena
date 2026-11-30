#ifndef SKIA_BRIDGE_H
#define SKIA_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SkenaSkiaContext SkenaSkiaContext;
typedef struct SkenaSkiaImage SkenaSkiaImage;
typedef struct SkenaOffscreen SkenaOffscreen;
typedef struct SkenaTextBlob SkenaTextBlob;

// Manajemen Konteks & Surface OpenGL
SkenaSkiaContext* skia_gl_create(void);
void skia_gl_destroy(SkenaSkiaContext* ctx);
bool skia_gl_begin_frame(SkenaSkiaContext* ctx, int width, int height);
void skia_gl_end_frame(SkenaSkiaContext* ctx);
// Skala konten (CSS/logical px -> physical px). Dipakai ulang untuk canvas
// utama maupun surface offscreen agar teks tetap tajam di layar berdensitas tinggi.
void skia_set_content_scale(SkenaSkiaContext* ctx, float scale);

// Operasi Gambar Dasar
void skia_clear(SkenaSkiaContext* ctx, uint8_t r, uint8_t g, uint8_t b, uint8_t a);
void skia_clear_rect(SkenaSkiaContext* ctx, float x, float y, float w, float h);
void skia_draw_rect(
    SkenaSkiaContext* ctx,
    float x, float y, float w, float h,
    float r_tl, float r_tr, float r_br, float r_bl,
    uint8_t fill_r, uint8_t fill_g, uint8_t fill_b, uint8_t fill_a,
    float border_w,
    uint8_t border_r, uint8_t border_g, uint8_t border_b, uint8_t border_a
);

// Transformasi & Clipping Matriks
void skia_save(SkenaSkiaContext* ctx);
void skia_restore(SkenaSkiaContext* ctx);
void skia_translate(SkenaSkiaContext* ctx, float dx, float dy);
void skia_scale(SkenaSkiaContext* ctx, float sx, float sy);
void skia_rotate(SkenaSkiaContext* ctx, float degrees);
void skia_clip_rect(SkenaSkiaContext* ctx, float x, float y, float w, float h);

// Teks, Named Typeface & TextBlob Cache
bool skia_load_font(SkenaSkiaContext* ctx, const char* name, const char* font_path);
bool skia_load_default_font(SkenaSkiaContext* ctx, const char* font_path);
bool skia_load_default_font_memory(SkenaSkiaContext* ctx, const uint8_t* data, size_t len);
bool skia_load_system_fallback_font(SkenaSkiaContext* ctx);

void skia_draw_text(
    SkenaSkiaContext* ctx,
    const char* text,
    const char* typeface_name,
    float x, float y, float size,
    uint8_t r, uint8_t g, uint8_t b, uint8_t a
);
float skia_measure_text(SkenaSkiaContext* ctx, const char* text, const char* typeface_name, float size);

SkenaTextBlob* skia_create_text_blob(
    SkenaSkiaContext* ctx,
    const char* text,
    const char* typeface_name,
    float size,
    float* out_width
);
void skia_destroy_text_blob(SkenaTextBlob* blob);
void skia_draw_text_blob(
    SkenaSkiaContext* ctx,
    SkenaTextBlob* blob,
    float x, float y,
    uint8_t r, uint8_t g, uint8_t b, uint8_t a
);

// Gambar / Tekstur
SkenaSkiaImage* skia_decode_image(const uint8_t* data, size_t len);
void skia_destroy_image(SkenaSkiaImage* img);
void skia_draw_image(
    SkenaSkiaContext* ctx,
    SkenaSkiaImage* img,
    float x, float y, float w, float h,
    float radius
);

// Offscreen Rendering
SkenaOffscreen* skia_offscreen_create(SkenaSkiaContext* ctx, int width, int height);
void skia_offscreen_destroy(SkenaOffscreen* off);
void skia_offscreen_begin(SkenaSkiaContext* ctx, SkenaOffscreen* off);
void skia_offscreen_end(SkenaSkiaContext* ctx);
void skia_offscreen_draw(SkenaSkiaContext* ctx, SkenaOffscreen* off, float x, float y);

void skia_save_layer_alpha(SkenaSkiaContext* ctx, float x, float y, float w, float h, uint8_t alpha);

#ifdef __cplusplus
}
#endif

#endif
