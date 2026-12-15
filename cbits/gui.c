/* The SDL front end's window ("him-gui", ADR sdl-frontend).
 *
 * SDL lives on a thread of its own: the editor's loop blocks on its event
 * queue, and SDL wants the thread that made the window to read its events
 * and draw. The editor hands frames over with him_gui_present (copied
 * under a lock, then the thread is woken) and reads keys with
 * him_gui_next_event (a queue the thread fills).
 *
 * Text is drawn with FreeType: fontconfig finds the font (and a fallback
 * for characters it lacks), each glyph is rendered once into a texture
 * and tinted with the cell's colour. Rows that changed are painted into a
 * canvas texture; the screen is the canvas plus the cursor.
 *
 * Images (ADR images) are decoded with stb_image and drawn over the cells
 * marked as theirs, so popups over an image still cover it. */

#include <SDL.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_SYNTHESIS_H
#include <fontconfig/fontconfig.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define STBI_ONLY_PNG
#define STBI_ONLY_JPEG
#define STBI_ONLY_GIF
#define STBI_ONLY_BMP
#define STBI_ONLY_TGA
#define STBI_ONLY_PSD
#define STBI_ONLY_PNM
#define STBI_NO_FAILURE_STRINGS
#define STB_IMAGE_STATIC
#define STB_IMAGE_IMPLEMENTATION
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-function"
#pragma GCC diagnostic ignored "-Wunused-value"
#pragma GCC diagnostic ignored "-Wunused-but-set-variable"
#pragma GCC diagnostic ignored "-Wreturn-local-addr"
#include "stb/stb_image.h"
#pragma GCC diagnostic pop

/* What a cell is (see Him.Frontend.Cells): five words. */
enum { CELL_WORDS = 5, F_BOLD = 1, F_ITALIC = 2, F_STRIKE = 4, F_CONT = 8, UL_SHIFT = 4, F_IMAGE = 128 };
enum { UL_NONE, UL_LINE, UL_CURL, UL_DOUBLE, UL_DOTTED, UL_DASHED };

/* Events for the editor (him_gui_next_event): kind, then up to two values. */
enum { EV_STOPPED = 0, EV_KEYDOWN = 1, EV_TEXT = 2, EV_RESIZE = 3, EV_CLOSE = 4 };

/* Requests to the SDL thread, as SDL user events. */
enum { REQ_PRESENT, REQ_MINIMIZE, REQ_STOP, REQ_SHOT, REQ_FONT, REQ_TEXT };

static char error_text[512];

/* ---- the event queue to the editor ---- */

typedef struct { int32_t kind, a, b; } Event;
static Event *queue;
static int q_head, q_len, q_cap;
static SDL_mutex *q_lock;
static SDL_cond *q_ready;
static int stopped;

static void post(int32_t kind, int32_t a, int32_t b) {
  SDL_LockMutex(q_lock);
  if (q_len == q_cap) {
    int cap = q_cap ? q_cap * 2 : 256;
    Event *more = malloc(sizeof(Event) * cap);
    for (int i = 0; i < q_len; i++) more[i] = queue[(q_head + i) % q_cap];
    free(queue);
    queue = more, q_cap = cap, q_head = 0;
  }
  queue[(q_head + q_len++) % q_cap] = (Event){kind, a, b};
  SDL_CondSignal(q_ready);
  SDL_UnlockMutex(q_lock);
}

/* Blocks until there is an event; EV_STOPPED once the window is gone. */
int him_gui_next_event(int32_t *out) {
  SDL_LockMutex(q_lock);
  while (q_len == 0 && !stopped) SDL_CondWait(q_ready, q_lock);
  Event e = {EV_STOPPED, 0, 0};
  if (q_len > 0) e = queue[q_head], q_head = (q_head + 1) % q_cap, q_len--;
  SDL_UnlockMutex(q_lock);
  out[0] = e.kind, out[1] = e.a, out[2] = e.b;
  return e.kind;
}

/* ---- fonts and glyphs ---- */

static FT_Library ft;
/* Regular, bold, italic, bold italic; and whether each is synthesized from
 * the regular one. */
static FT_Face faces[4];
static int synthetic_bold[4], synthetic_italic[4];
static char font_pattern[256];
static int font_px;
static int cell_w, cell_h, ascent;

enum { MAX_FALLBACKS = 32 };
static FT_Face fallbacks[MAX_FALLBACKS];
static char *fallback_files[MAX_FALLBACKS];
static int n_fallbacks;

static FT_Face open_face(const char *file, int index) {
  FT_Face face;
  if (FT_New_Face(ft, file, index, &face)) return NULL;
  if (FT_IS_SCALABLE(face)) FT_Set_Pixel_Sizes(face, 0, font_px);
  else if (face->num_fixed_sizes > 0) FT_Select_Size(face, 0);
  return face;
}

/* The font file fontconfig picks for a pattern ("monospace:bold"). */
static FT_Face match_face(const char *pattern, FcCharSet *needs, char **file_out) {
  FcPattern *p = FcNameParse((const FcChar8 *)pattern);
  if (!p) return NULL;
  if (needs) FcPatternAddCharSet(p, FC_CHARSET, needs);
  FcConfigSubstitute(NULL, p, FcMatchPattern);
  FcDefaultSubstitute(p);
  FcResult result;
  FcPattern *m = FcFontMatch(NULL, p, &result);
  FcPatternDestroy(p);
  if (!m) return NULL;
  FcChar8 *file = NULL;
  int index = 0;
  FT_Face face = NULL;
  if (FcPatternGetString(m, FC_FILE, 0, &file) == FcResultMatch) {
    FcPatternGetInteger(m, FC_INDEX, 0, &index);
    face = open_face((const char *)file, index);
    if (file_out) *file_out = strdup((const char *)file);
  }
  FcPatternDestroy(m);
  return face;
}

static int load_fonts(void) {
  if (!ft && (FT_Init_FreeType(&ft) || !FcInit())) {
    snprintf(error_text, sizeof error_text, "cannot start FreeType or fontconfig");
    return -1;
  }
  static const char *styles[4] = {"", ":weight=bold", ":slant=italic", ":weight=bold:slant=italic"};
  char *files[4] = {0};
  for (int i = 0; i < 4; i++) {
    char pattern[320];
    snprintf(pattern, sizeof pattern, "%s%s", font_pattern, styles[i]);
    faces[i] = match_face(pattern, NULL, &files[i]);
  }
  if (!faces[0]) {
    snprintf(error_text, sizeof error_text, "no font matches \"%s\"", font_pattern);
    return -1;
  }
  /* A style without a file of its own is made from the regular face. */
  for (int i = 1; i < 4; i++) {
    if (!faces[i] || (files[i] && files[0] && strcmp(files[i], files[0]) == 0)) {
      if (faces[i]) FT_Done_Face(faces[i]);
      faces[i] = faces[0];
      synthetic_bold[i] = i & 1;
      synthetic_italic[i] = (i & 2) != 0;
    }
  }
  for (int i = 0; i < 4; i++) free(files[i]);
  FT_Face f = faces[0];
  if (FT_Load_Char(f, 'M', FT_LOAD_DEFAULT) == 0) cell_w = (int)((f->glyph->advance.x + 63) >> 6);
  if (FT_IS_SCALABLE(f)) {
    ascent = (int)((f->size->metrics.ascender + 63) >> 6);
    cell_h = (int)((f->size->metrics.height + 63) >> 6);
  } else {
    ascent = font_px * 4 / 5, cell_h = font_px;
  }
  if (cell_w <= 0) cell_w = font_px / 2 > 0 ? font_px / 2 : 1;
  if (cell_h <= 0) cell_h = font_px;
  return 0;
}

/* The face to draw a character in: the style's, else a fallback font that
 * has it. */
static FT_Face face_for(uint32_t ch, int style, int *bold, int *italic) {
  *bold = synthetic_bold[style], *italic = synthetic_italic[style];
  if (FT_Get_Char_Index(faces[style], ch)) return faces[style];
  if (FT_Get_Char_Index(faces[0], ch)) return faces[0];
  for (int i = 0; i < n_fallbacks; i++)
    if (FT_Get_Char_Index(fallbacks[i], ch)) return fallbacks[i];
  if (n_fallbacks == MAX_FALLBACKS) return faces[style];
  FcCharSet *needs = FcCharSetCreate();
  FcCharSetAddChar(needs, ch);
  char *file = NULL;
  FT_Face face = match_face(font_pattern, needs, &file);
  FcCharSetDestroy(needs);
  if (!face || !FT_Get_Char_Index(face, ch)) {
    if (face) FT_Done_Face(face);
    free(file);
    return faces[style];
  }
  for (int i = 0; i < n_fallbacks; i++)
    if (strcmp(fallback_files[i], file) == 0) {
      FT_Done_Face(face);
      free(file);
      return fallbacks[i];
    }
  fallback_files[n_fallbacks] = file;
  fallbacks[n_fallbacks++] = face;
  return face;
}

typedef struct {
  uint32_t ch;
  int style; /* -1: empty slot */
  SDL_Texture *tex;
  int w, h, left, top;
} Glyph;

static Glyph *glyphs;
static int n_glyphs, glyph_cap;
static SDL_Renderer *renderer;

static Glyph *glyph_slot(Glyph *table, int cap, uint32_t ch, int style) {
  uint32_t h = (ch * 2654435761u) ^ (uint32_t)style;
  for (uint32_t i = h % cap;; i = (i + 1) % cap)
    if (table[i].style < 0 || (table[i].ch == ch && table[i].style == style)) return &table[i];
}

static void grow_glyphs(void) {
  int cap = glyph_cap ? glyph_cap * 2 : 1024;
  Glyph *table = malloc(sizeof(Glyph) * cap);
  for (int i = 0; i < cap; i++) table[i].style = -1;
  for (int i = 0; i < glyph_cap; i++)
    if (glyphs[i].style >= 0) *glyph_slot(table, cap, glyphs[i].ch, glyphs[i].style) = glyphs[i];
  free(glyphs);
  glyphs = table, glyph_cap = cap;
}

static Glyph *glyph(uint32_t ch, int style) {
  if (n_glyphs * 2 >= glyph_cap) grow_glyphs();
  Glyph *g = glyph_slot(glyphs, glyph_cap, ch, style);
  if (g->style >= 0) return g;
  *g = (Glyph){ch, style, NULL, 0, 0, 0, 0};
  n_glyphs++;
  int bold, italic;
  FT_Face face = face_for(ch, style, &bold, &italic);
  if (FT_Load_Char(face, ch, FT_LOAD_DEFAULT | FT_LOAD_TARGET_LIGHT)) return g;
  if (bold) FT_GlyphSlot_Embolden(face->glyph);
  if (italic) FT_GlyphSlot_Oblique(face->glyph);
  if (FT_Render_Glyph(face->glyph, FT_RENDER_MODE_LIGHT)) return g;
  FT_Bitmap *bm = &face->glyph->bitmap;
  if (bm->width == 0 || bm->rows == 0) return g;
  if (bm->pixel_mode != FT_PIXEL_MODE_GRAY && bm->pixel_mode != FT_PIXEL_MODE_MONO) return g;
  SDL_Texture *tex = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_ARGB8888, SDL_TEXTUREACCESS_STATIC, (int)bm->width, (int)bm->rows);
  if (!tex) return g;
  uint32_t *pixels = malloc(sizeof(uint32_t) * bm->width * bm->rows);
  for (unsigned y = 0; y < bm->rows; y++) {
    unsigned char *row = bm->buffer + (long)y * bm->pitch;
    for (unsigned x = 0; x < bm->width; x++) {
      unsigned a = bm->pixel_mode == FT_PIXEL_MODE_MONO ? ((row[x >> 3] >> (7 - (x & 7))) & 1) * 255 : row[x];
      pixels[y * bm->width + x] = (a << 24) | 0xffffff;
    }
  }
  SDL_UpdateTexture(tex, NULL, pixels, (int)(bm->width * 4));
  free(pixels);
  SDL_SetTextureBlendMode(tex, SDL_BLENDMODE_BLEND);
  g->tex = tex, g->w = (int)bm->width, g->h = (int)bm->rows;
  g->left = face->glyph->bitmap_left, g->top = face->glyph->bitmap_top;
  return g;
}

/* Forget the fonts and the glyphs drawn with them (the font changed). */
static void unload_fonts(void) {
  for (int i = 0; i < glyph_cap; i++)
    if (glyphs[i].style >= 0 && glyphs[i].tex) SDL_DestroyTexture(glyphs[i].tex);
  free(glyphs);
  glyphs = NULL, n_glyphs = glyph_cap = 0;
  for (int i = 3; i >= 0; i--) {
    int shared = 0;
    for (int j = 0; j < i; j++) shared |= faces[j] == faces[i];
    if (faces[i] && !shared) FT_Done_Face(faces[i]);
    faces[i] = NULL, synthetic_bold[i] = synthetic_italic[i] = 0;
  }
  for (int i = 0; i < n_fallbacks; i++) {
    FT_Done_Face(fallbacks[i]);
    free(fallback_files[i]);
  }
  n_fallbacks = 0;
}

/* ---- images ---- */

typedef struct {
  char *path;
  SDL_Texture *tex; /* NULL: it could not be read */
  int w, h;
  int used; /* by the frame shown */
} Picture;

enum { MAX_PICTURES = 16 };
static Picture pictures[MAX_PICTURES];
static int n_pictures;

/* Halve an RGBA image (averaging 2x2 blocks) until it fits a texture. */
static unsigned char *shrink_to(unsigned char *px, int *w, int *h, int max) {
  while (*w > max || *h > max) {
    int nw = *w / 2 > 0 ? *w / 2 : 1, nh = *h / 2 > 0 ? *h / 2 : 1;
    unsigned char *out = malloc((size_t)nw * nh * 4);
    for (int y = 0; y < nh; y++)
      for (int x = 0; x < nw; x++)
        for (int k = 0; k < 4; k++) {
          int x2 = 2 * x + 1 < *w ? 2 * x + 1 : 2 * x, y2 = 2 * y + 1 < *h ? 2 * y + 1 : 2 * y;
          int sum = px[((size_t)2 * y * *w + 2 * x) * 4 + k] + px[((size_t)2 * y * *w + x2) * 4 + k] +
                    px[((size_t)y2 * *w + 2 * x) * 4 + k] + px[((size_t)y2 * *w + x2) * 4 + k];
          out[((size_t)y * nw + x) * 4 + k] = (unsigned char)(sum / 4);
        }
    free(px);
    px = out, *w = nw, *h = nh;
  }
  return px;
}

/* The picture of a file, read the first time it is asked for. */
static Picture *picture(const char *path) {
  for (int i = 0; i < n_pictures; i++)
    if (strcmp(pictures[i].path, path) == 0) return &pictures[i];
  if (n_pictures == MAX_PICTURES) {
    /* Make room: forget one the frame does not show. */
    int victim = 0;
    for (int i = 0; i < n_pictures; i++)
      if (!pictures[i].used) victim = i;
    free(pictures[victim].path);
    if (pictures[victim].tex) SDL_DestroyTexture(pictures[victim].tex);
    pictures[victim] = pictures[--n_pictures];
  }
  Picture *p = &pictures[n_pictures++];
  *p = (Picture){strdup(path), NULL, 0, 0, 0};
  int w, h, channels;
  unsigned char *px = stbi_load(path, &w, &h, &channels, 4);
  if (!px) return p;
  SDL_RendererInfo info;
  int max = 4096;
  if (SDL_GetRendererInfo(renderer, &info) == 0 && info.max_texture_width > 0)
    max = info.max_texture_width < info.max_texture_height ? info.max_texture_width : info.max_texture_height;
  px = shrink_to(px, &w, &h, max);
  p->tex = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_RGBA32, SDL_TEXTUREACCESS_STATIC, w, h);
  if (p->tex) {
    SDL_UpdateTexture(p->tex, NULL, px, w * 4);
    SDL_SetTextureBlendMode(p->tex, SDL_BLENDMODE_BLEND);
    SDL_SetTextureScaleMode(p->tex, SDL_ScaleModeLinear);
    p->w = w, p->h = h;
  }
  stbi_image_free(px);
  return p;
}

/* Where an image is shown: a region of cells and its file. */
typedef struct {
  int row, col, height, width;
  char *path;
} Placement;

/* ---- frames ---- */

static SDL_Window *window;
static SDL_Texture *canvas;
static int px_w, px_h;      /* the drawable size in pixels */
static int rows, cols;      /* the grid that fits */
static SDL_mutex *frame_lock;

/* What the editor handed over last (under frame_lock), and what is painted. */
typedef struct {
  int rows, cols;
  uint32_t *cells;
  unsigned char *dirty;
  int cursor_row, cursor_col, cursor_shape;
  uint32_t bg;
  Placement *images;
  int n_images;
  int pending; /* a REQ_PRESENT is on its way */
} Frame;
static Frame handed, shown;

static void set_color(uint32_t rgb) {
  SDL_SetRenderDrawColor(renderer, (rgb >> 16) & 0xff, (rgb >> 8) & 0xff, rgb & 0xff, 255);
}

static void fill(int x, int y, int w, int h, uint32_t rgb) {
  set_color(rgb);
  SDL_Rect r = {x, y, w, h};
  SDL_RenderFillRect(renderer, &r);
}

static void draw_glyph(uint32_t ch, int style, int x, int y, uint32_t rgb) {
  if (ch <= ' ') return;
  Glyph *g = glyph(ch, style);
  if (!g->tex) return;
  SDL_SetTextureColorMod(g->tex, (rgb >> 16) & 0xff, (rgb >> 8) & 0xff, rgb & 0xff);
  SDL_Rect dst = {x + g->left, y + ascent - g->top, g->w, g->h};
  SDL_RenderCopy(renderer, g->tex, NULL, &dst);
}

static void draw_underline(int kind, int x, int y, uint32_t rgb) {
  int base = y + ascent + (cell_h - ascent) / 3 + 1;
  if (base >= y + cell_h) base = y + cell_h - 1;
  set_color(rgb);
  switch (kind) {
  case UL_LINE: SDL_RenderDrawLine(renderer, x, base, x + cell_w - 1, base); break;
  case UL_DOUBLE:
    SDL_RenderDrawLine(renderer, x, base - 1, x + cell_w - 1, base - 1);
    SDL_RenderDrawLine(renderer, x, base + 1, x + cell_w - 1, base + 1);
    break;
  case UL_DOTTED:
    for (int i = x - x % 2; i < x + cell_w; i += 2) if (i >= x) SDL_RenderDrawPoint(renderer, i, base);
    break;
  case UL_DASHED:
    for (int i = x; i < x + cell_w; i++) if (i % 6 < 4) SDL_RenderDrawPoint(renderer, i, base);
    break;
  case UL_CURL:
    for (int i = x; i < x + cell_w; i++) {
      int phase = i % 8, dy = phase < 4 ? phase - 2 : 6 - phase;
      SDL_RenderDrawPoint(renderer, i, base + dy / 2);
      SDL_RenderDrawPoint(renderer, i, base + dy / 2 - 1);
    }
    break;
  }
}

/* The image drawn in a cell, if it is an image's and the image could be
 * read. */
static Picture *image_at(int r, int c) {
  if (!(shown.cells[((long)r * shown.cols + c) * CELL_WORDS + 4] & F_IMAGE)) return NULL;
  for (int i = 0; i < shown.n_images; i++) {
    Placement *p = &shown.images[i];
    if (r >= p->row && r < p->row + p->height && c >= p->col && c < p->col + p->width) {
      Picture *pic = picture(p->path);
      return pic->tex ? pic : NULL;
    }
  }
  return NULL;
}

/* The part of row r of the images in it: the image, scaled down to fit
 * its region (never up) and centred, clipped to the row's image cells. */
static void paint_images(int r) {
  for (int i = 0; i < shown.n_images; i++) {
    Placement *p = &shown.images[i];
    if (r < p->row || r >= p->row + p->height) continue;
    Picture *pic = picture(p->path);
    if (!pic->tex) continue;
    int aw = p->width * cell_w, ah = p->height * cell_h;
    double s = (double)aw / pic->w;
    if ((double)ah / pic->h < s) s = (double)ah / pic->h;
    if (s > 1) s = 1;
    int dw = (int)(pic->w * s + 0.5), dh = (int)(pic->h * s + 0.5);
    SDL_Rect shown_at = {p->col * cell_w + (aw - dw) / 2, p->row * cell_h + (ah - dh) / 2, dw, dh};
    for (int c = p->col; c < p->col + p->width && c < shown.cols;) {
      if (!image_at(r, c)) {
        c++;
        continue;
      }
      int end = c;
      while (end < p->col + p->width && end < shown.cols && image_at(r, end)) end++;
      SDL_Rect clip = {c * cell_w, r * cell_h, (end - c) * cell_w, cell_h};
      SDL_RenderSetClipRect(renderer, &clip);
      SDL_RenderCopy(renderer, pic->tex, NULL, &shown_at);
      c = end;
    }
  }
  SDL_RenderSetClipRect(renderer, NULL);
}

/* Backgrounds first, then text: a wide or italic glyph may reach into the
 * next cell. An image's cells show the image instead of their text. */
static void paint_row(int r) {
  uint32_t *row = shown.cells + (long)r * shown.cols * CELL_WORDS;
  int y = r * cell_h;
  for (int c = 0; c < shown.cols; c++) fill(c * cell_w, y, cell_w, cell_h, row[c * CELL_WORDS + 2]);
  paint_images(r);
  for (int c = 0; c < shown.cols; c++) {
    uint32_t *cell = row + c * CELL_WORDS, flags = cell[4];
    int x = c * cell_w;
    if (image_at(r, c)) continue;
    if (!(flags & F_CONT)) draw_glyph(cell[0], (flags & F_BOLD ? 1 : 0) | (flags & F_ITALIC ? 2 : 0), x, y, cell[1]);
    int ul = (flags >> UL_SHIFT) & 7;
    if (ul) draw_underline(ul, x, y, cell[3]);
    if (flags & F_STRIKE) {
      set_color(cell[1]);
      SDL_RenderDrawLine(renderer, x, y + ascent * 2 / 3, x + cell_w - 1, y + ascent * 2 / 3);
    }
  }
}

static void draw_cursor(void) {
  int r = shown.cursor_row, c = shown.cursor_col;
  if (r < 0 || c < 0 || r >= shown.rows || c >= shown.cols || image_at(r, c)) return;
  uint32_t *cell = shown.cells + ((long)r * shown.cols + c) * CELL_WORDS;
  int x = c * cell_w, y = r * cell_h;
  int thick = cell_w / 8 > 2 ? cell_w / 8 : 2;
  switch (shown.cursor_shape) {
  case 1: fill(x, y, thick, cell_h, cell[1]); break;
  case 2: fill(x, y + cell_h - thick, cell_w, thick, cell[1]); break;
  default:
    fill(x, y, cell_w, cell_h, cell[1]);
    draw_glyph(cell[0], (cell[4] & F_BOLD ? 1 : 0) | (cell[4] & F_ITALIC ? 2 : 0), x, y, cell[2]);
  }
}

static void ensure_canvas(void) {
  int w, h;
  SDL_GetRendererOutputSize(renderer, &w, &h);
  if (canvas && w == px_w && h == px_h) return;
  if (canvas) SDL_DestroyTexture(canvas);
  px_w = w > 0 ? w : 1, px_h = h > 0 ? h : 1;
  canvas = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_ARGB8888, SDL_TEXTUREACCESS_TARGET, px_w, px_h);
  shown.rows = shown.cols = 0; /* paint everything again */
}

/* The grid that fits the window; the editor hears of a change. */
static void measure(int tell) {
  ensure_canvas();
  int r = px_h / cell_h, c = px_w / cell_w;
  if (r < 1) r = 1;
  if (c < 1) c = 1;
  SDL_LockMutex(frame_lock);
  int changed = r != rows || c != cols;
  rows = r, cols = c;
  SDL_UnlockMutex(frame_lock);
  if (changed && tell) post(EV_RESIZE, r, c);
}

/* The screen: the canvas, and the cursor over it. */
static void show_canvas(void) {
  SDL_SetRenderTarget(renderer, NULL);
  set_color(shown.bg);
  SDL_RenderClear(renderer);
  SDL_RenderCopy(renderer, canvas, NULL, NULL);
  draw_cursor();
}

/* Take over what the editor handed, paint the rows that changed, show it. */
static void present(void) {
  ensure_canvas();
  SDL_LockMutex(frame_lock);
  handed.pending = 0;
  int full = shown.rows != handed.rows || shown.cols != handed.cols;
  if (full) {
    free(shown.cells);
    free(shown.dirty);
    shown.rows = handed.rows, shown.cols = handed.cols;
    shown.cells = calloc((size_t)shown.rows * shown.cols * CELL_WORDS + 1, sizeof(uint32_t));
    shown.dirty = calloc((size_t)shown.rows + 1, 1);
  }
  long row_words = (long)shown.cols * CELL_WORDS;
  for (int r = 0; r < shown.rows; r++) {
    shown.dirty[r] = full || handed.dirty[r];
    if (shown.dirty[r]) memcpy(shown.cells + r * row_words, handed.cells + r * row_words, row_words * sizeof(uint32_t));
    handed.dirty[r] = 0;
  }
  if (full || shown.bg != handed.bg) full = 1;
  if (handed.images) {
    /* Other images (or places): paint everything. */
    for (int i = 0; i < shown.n_images; i++) free(shown.images[i].path);
    free(shown.images);
    shown.images = handed.images, shown.n_images = handed.n_images;
    handed.images = NULL, handed.n_images = 0;
    for (int i = 0; i < n_pictures; i++) {
      pictures[i].used = 0;
      for (int j = 0; j < shown.n_images; j++) pictures[i].used |= strcmp(pictures[i].path, shown.images[j].path) == 0;
    }
    full = 1;
  }
  shown.cursor_row = handed.cursor_row, shown.cursor_col = handed.cursor_col;
  shown.cursor_shape = handed.cursor_shape, shown.bg = handed.bg;
  SDL_UnlockMutex(frame_lock);

  SDL_SetRenderTarget(renderer, canvas);
  if (full) {
    set_color(shown.bg);
    SDL_RenderClear(renderer);
  }
  for (int r = 0; r < shown.rows; r++)
    if (full || shown.dirty[r]) paint_row(r);
  show_canvas();
  SDL_RenderPresent(renderer);
}

static void request(int code, void *data) {
  SDL_Event e;
  SDL_zero(e);
  e.type = SDL_USEREVENT;
  e.user.code = code;
  e.user.data1 = data;
  SDL_PushEvent(&e);
}

/* Whether the images handed over are these (rects: row, col, height,
 * width of each; paths: one after another, each ending in a NUL). */
static int same_images(const Placement *have, int n_have, int n, const int32_t *rects, const char *paths) {
  if (n != n_have) return 0;
  for (int i = 0; i < n; i++, paths += strlen(paths) + 1) {
    const Placement *p = &have[i];
    if (p->row != rects[4 * i] || p->col != rects[4 * i + 1] || p->height != rects[4 * i + 2] || p->width != rects[4 * i + 3] || strcmp(p->path, paths) != 0)
      return 0;
  }
  return 1;
}

/* Hand a frame over: the cells of the rows marked dirty are copied, and the
 * images (if they changed). */
void him_gui_present(int nrows, int ncols, const uint32_t *cells, const unsigned char *dirty, int cursor_row, int cursor_col, int cursor_shape, uint32_t bg,
                     int n_images, const int32_t *image_rects, const char *image_paths) {
  SDL_LockMutex(frame_lock);
  const Placement *latest = handed.images ? handed.images : shown.images;
  int n_latest = handed.images ? handed.n_images : shown.n_images;
  if (!same_images(latest, n_latest, n_images, image_rects, image_paths)) {
    if (handed.images) {
      for (int i = 0; i < handed.n_images; i++) free(handed.images[i].path);
      free(handed.images);
    }
    handed.images = calloc((size_t)n_images + 1, sizeof(Placement));
    handed.n_images = n_images;
    const char *path = image_paths;
    for (int i = 0; i < n_images; i++, path += strlen(path) + 1)
      handed.images[i] = (Placement){image_rects[4 * i], image_rects[4 * i + 1], image_rects[4 * i + 2], image_rects[4 * i + 3], strdup(path)};
  }
  if (handed.rows != nrows || handed.cols != ncols) {
    free(handed.cells);
    free(handed.dirty);
    handed.rows = nrows, handed.cols = ncols;
    handed.cells = calloc((size_t)nrows * ncols * CELL_WORDS + 1, sizeof(uint32_t));
    handed.dirty = calloc((size_t)nrows + 1, 1);
  }
  long row_words = (long)ncols * CELL_WORDS;
  for (int r = 0; r < nrows; r++)
    if (dirty[r]) {
      memcpy(handed.cells + r * row_words, cells + r * row_words, row_words * sizeof(uint32_t));
      handed.dirty[r] = 1;
    }
  handed.cursor_row = cursor_row, handed.cursor_col = cursor_col, handed.cursor_shape = cursor_shape, handed.bg = bg;
  int wake = !handed.pending;
  handed.pending = 1;
  SDL_UnlockMutex(frame_lock);
  if (wake) request(REQ_PRESENT, NULL);
}

void him_gui_size(int *out_rows, int *out_cols) {
  SDL_LockMutex(frame_lock);
  *out_rows = rows, *out_cols = cols;
  SDL_UnlockMutex(frame_lock);
}

void him_gui_minimize(void) { request(REQ_MINIMIZE, NULL); }

typedef struct {
  int px;
  char pattern[256];
} FontRequest;

/* Use another font or size; the editor hears of the new grid size. */
void him_gui_set_font(const char *font, int px) {
  FontRequest *f = malloc(sizeof *f);
  f->px = px;
  snprintf(f->pattern, sizeof f->pattern, "%s", font);
  request(REQ_FONT, f);
}

static void change_font(const FontRequest *f) {
  char old[256];
  int old_px = font_px;
  snprintf(old, sizeof old, "%s", font_pattern);
  unload_fonts();
  snprintf(font_pattern, sizeof font_pattern, "%s", f->pattern);
  font_px = f->px;
  if (load_fonts() != 0) {
    /* No such font: keep the one in use. */
    unload_fonts();
    snprintf(font_pattern, sizeof font_pattern, "%s", old);
    font_px = old_px;
    load_fonts();
  }
  measure(1);
  if (handed.cells) {
    shown.rows = shown.cols = 0;
    present();
  }
}

/* ---- testing: screenshots and injected keys ---- */

static SDL_sem *shot_done;
static int shot_result;

static void screenshot(const char *path) {
  SDL_Surface *s = SDL_CreateRGBSurfaceWithFormat(0, px_w, px_h, 32, SDL_PIXELFORMAT_ARGB8888);
  shot_result = -1;
  show_canvas();
  if (s && SDL_RenderReadPixels(renderer, NULL, SDL_PIXELFORMAT_ARGB8888, s->pixels, s->pitch) == 0)
    shot_result = SDL_SaveBMP(s, path);
  if (s) SDL_FreeSurface(s);
}

/* Save what the window shows as a BMP file; waits until it is written. */
int him_gui_screenshot(const char *path) {
  request(REQ_SHOT, strdup(path));
  SDL_SemWait(shot_done);
  return shot_result;
}

void him_gui_inject_key(int sym, int mod) {
  SDL_Event e;
  SDL_zero(e);
  e.type = SDL_KEYDOWN;
  e.key.keysym.sym = sym;
  e.key.keysym.mod = (Uint16)mod;
  SDL_PushEvent(&e);
}

/* As a request, not an SDL_TEXTINPUT: sdl2-compat (SDL2 on SDL3) cannot push
 * those, and the request keeps its place among the injected keys. */
void him_gui_inject_text(const char *utf8) { request(REQ_TEXT, strdup(utf8)); }

/* ---- the SDL thread ---- */

static SDL_Thread *thread;
static SDL_sem *started;
static int start_result;

static void post_text(const char *s) {
  const unsigned char *p = (const unsigned char *)s;
  while (*p) {
    uint32_t c;
    int n;
    if (*p < 0x80) c = *p, n = 1;
    else if ((*p & 0xe0) == 0xc0) c = *p & 0x1f, n = 2;
    else if ((*p & 0xf0) == 0xe0) c = *p & 0x0f, n = 3;
    else c = *p & 0x07, n = 4;
    int i = 1;
    for (; i < n && (p[i] & 0xc0) == 0x80; i++) c = (c << 6) | (p[i] & 0x3f);
    p += i;
    if (i == n) post(EV_TEXT, (int32_t)c, 0);
  }
}

static int run(void *unused) {
  (void)unused;
  if (SDL_Init(SDL_INIT_VIDEO) != 0) {
    snprintf(error_text, sizeof error_text, "SDL: %s", SDL_GetError());
    goto failed;
  }
  if (load_fonts() != 0) goto failed;
  window = SDL_CreateWindow("him", SDL_WINDOWPOS_UNDEFINED, SDL_WINDOWPOS_UNDEFINED, 100 * cell_w, 32 * cell_h,
                            SDL_WINDOW_RESIZABLE | SDL_WINDOW_ALLOW_HIGHDPI);
  if (!window) {
    snprintf(error_text, sizeof error_text, "SDL window: %s", SDL_GetError());
    goto failed;
  }
  renderer = SDL_CreateRenderer(window, -1, SDL_RENDERER_ACCELERATED | SDL_RENDERER_TARGETTEXTURE);
  if (!renderer) renderer = SDL_CreateRenderer(window, -1, SDL_RENDERER_SOFTWARE | SDL_RENDERER_TARGETTEXTURE);
  if (!renderer) {
    snprintf(error_text, sizeof error_text, "SDL renderer: %s", SDL_GetError());
    goto failed;
  }
  SDL_StartTextInput();
  measure(0);
  SDL_SemPost(started);

  SDL_Event e;
  int running = 1;
  while (running && SDL_WaitEvent(&e)) {
    switch (e.type) {
    case SDL_QUIT: post(EV_CLOSE, 0, 0); break;
    case SDL_KEYDOWN: post(EV_KEYDOWN, e.key.keysym.sym, e.key.keysym.mod); break;
    case SDL_TEXTINPUT: post_text(e.text.text); break;
    case SDL_WINDOWEVENT:
      if (e.window.event == SDL_WINDOWEVENT_SIZE_CHANGED) measure(1);
      /* Until the editor sends a frame of the new size, show the old one. */
      if ((e.window.event == SDL_WINDOWEVENT_SIZE_CHANGED || e.window.event == SDL_WINDOWEVENT_EXPOSED) && handed.cells) {
        shown.rows = shown.cols = 0; /* the canvas may be gone: paint all */
        present();
      }
      break;
    case SDL_RENDER_TARGETS_RESET:
    case SDL_RENDER_DEVICE_RESET:
      shown.rows = shown.cols = 0;
      present();
      break;
    case SDL_USEREVENT:
      switch (e.user.code) {
      case REQ_PRESENT: present(); break;
      case REQ_MINIMIZE: SDL_MinimizeWindow(window); break;
      case REQ_FONT:
        change_font(e.user.data1);
        free(e.user.data1);
        break;
      case REQ_SHOT:
        screenshot(e.user.data1);
        free(e.user.data1);
        SDL_SemPost(shot_done);
        break;
      case REQ_TEXT:
        post_text(e.user.data1);
        free(e.user.data1);
        break;
      case REQ_STOP: running = 0; break;
      }
      break;
    }
  }
  SDL_DestroyRenderer(renderer);
  SDL_DestroyWindow(window);
  SDL_Quit();
  SDL_LockMutex(q_lock);
  stopped = 1;
  SDL_CondBroadcast(q_ready);
  SDL_UnlockMutex(q_lock);
  return 0;

failed:
  start_result = -1;
  SDL_SemPost(started);
  return 0;
}

/* Open the window. On failure, him_gui_error says why. */
int him_gui_start(const char *font, int px) {
  snprintf(font_pattern, sizeof font_pattern, "%s", font);
  font_px = px;
  q_lock = SDL_CreateMutex();
  q_ready = SDL_CreateCond();
  frame_lock = SDL_CreateMutex();
  started = SDL_CreateSemaphore(0);
  shot_done = SDL_CreateSemaphore(0);
  thread = SDL_CreateThread(run, "him-gui", NULL);
  if (!thread) {
    snprintf(error_text, sizeof error_text, "SDL thread: %s", SDL_GetError());
    return -1;
  }
  SDL_SemWait(started);
  if (start_result != 0) SDL_WaitThread(thread, NULL);
  return start_result;
}

const char *him_gui_error(void) { return error_text; }

/* Close the window, and wait for the thread to finish. */
void him_gui_stop(void) {
  request(REQ_STOP, NULL);
  SDL_WaitThread(thread, NULL);
}
