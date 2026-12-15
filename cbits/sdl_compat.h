/* SDL for the SDL front end (ADR sdl-frontend): gui.c is written against
 * SDL3. Built with HIM_SDL2 (stack build --flag him:gui --flag him:sdl2)
 * it uses SDL2 instead: SDL3's names are mapped to SDL2's here, and the
 * calls that work differently are the him_ functions below. */
#ifndef HIM_SDL_COMPAT_H
#define HIM_SDL_COMPAT_H

#ifdef HIM_SDL2

#include <SDL.h>

typedef SDL_mutex SDL_Mutex;
typedef SDL_cond SDL_Condition;
typedef SDL_sem SDL_Semaphore;
#define SDL_CreateCondition SDL_CreateCond
#define SDL_SignalCondition SDL_CondSignal
#define SDL_BroadcastCondition SDL_CondBroadcast
#define SDL_WaitCondition SDL_CondWait
#define SDL_SignalSemaphore SDL_SemPost
#define SDL_WaitSemaphore SDL_SemWait

#define SDL_EVENT_QUIT SDL_QUIT
#define SDL_EVENT_KEY_DOWN SDL_KEYDOWN
#define SDL_EVENT_TEXT_INPUT SDL_TEXTINPUT
#define SDL_EVENT_USER SDL_USEREVENT
#define SDL_EVENT_RENDER_TARGETS_RESET SDL_RENDER_TARGETS_RESET
#define SDL_EVENT_RENDER_DEVICE_RESET SDL_RENDER_DEVICE_RESET

#define SDL_SCALEMODE_LINEAR SDL_ScaleModeLinear
#define SDL_RenderTexture SDL_RenderCopyF
#define SDL_RenderLine SDL_RenderDrawLineF
#define SDL_RenderPoint SDL_RenderDrawPointF
#define SDL_SetRenderClipRect SDL_RenderSetClipRect
#define SDL_GetRenderOutputSize SDL_GetRendererOutputSize

static inline int him_init_video(void) { return SDL_Init(SDL_INIT_VIDEO) == 0; }

static inline SDL_Window *him_create_window(const char *title, int w, int h) {
  return SDL_CreateWindow(title, SDL_WINDOWPOS_UNDEFINED, SDL_WINDOWPOS_UNDEFINED, w, h, SDL_WINDOW_RESIZABLE | SDL_WINDOW_ALLOW_HIGHDPI);
}

static inline SDL_Renderer *him_create_renderer(SDL_Window *w) {
  SDL_Renderer *r = SDL_CreateRenderer(w, -1, SDL_RENDERER_ACCELERATED | SDL_RENDERER_TARGETTEXTURE);
  return r ? r : SDL_CreateRenderer(w, -1, SDL_RENDERER_SOFTWARE | SDL_RENDERER_TARGETTEXTURE);
}

static inline void him_start_text_input(SDL_Window *w) {
  (void)w;
  SDL_StartTextInput();
}

static inline void him_fill_rect(SDL_Renderer *r, const SDL_FRect *rect) { SDL_RenderFillRectF(r, rect); }

static inline int him_max_texture_size(SDL_Renderer *r) {
  SDL_RendererInfo info;
  if (SDL_GetRendererInfo(r, &info) != 0 || info.max_texture_width <= 0) return 4096;
  return info.max_texture_width < info.max_texture_height ? info.max_texture_width : info.max_texture_height;
}

/* What the renderer shows, as a BMP file; 0 when it is written. */
static inline int him_save_bmp(SDL_Renderer *r, int w, int h, const char *path) {
  SDL_Surface *s = SDL_CreateRGBSurfaceWithFormat(0, w, h, 32, SDL_PIXELFORMAT_ARGB8888);
  int result = -1;
  if (s && SDL_RenderReadPixels(r, NULL, SDL_PIXELFORMAT_ARGB8888, s->pixels, s->pitch) == 0) result = SDL_SaveBMP(s, path);
  if (s) SDL_FreeSurface(s);
  return result;
}

/* A key-down event's key (as on the layout, without Shift) and modifiers. */
static inline int him_key(const SDL_Event *e) { return e->key.keysym.sym; }
static inline int him_key_mod(const SDL_Event *e) { return e->key.keysym.mod; }

/* Whether an event says the window's size changed, or it must be drawn. */
static inline int him_window_resized(const SDL_Event *e) {
  return e->type == SDL_WINDOWEVENT && e->window.event == SDL_WINDOWEVENT_SIZE_CHANGED;
}
static inline int him_window_exposed(const SDL_Event *e) {
  return e->type == SDL_WINDOWEVENT && e->window.event == SDL_WINDOWEVENT_EXPOSED;
}

#else

#include <SDL3/SDL.h>

static inline int him_init_video(void) { return SDL_Init(SDL_INIT_VIDEO); }

static inline SDL_Window *him_create_window(const char *title, int w, int h) {
  return SDL_CreateWindow(title, w, h, SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIGH_PIXEL_DENSITY);
}

static inline SDL_Renderer *him_create_renderer(SDL_Window *w) {
  SDL_Renderer *r = SDL_CreateRenderer(w, NULL);
  return r ? r : SDL_CreateRenderer(w, SDL_SOFTWARE_RENDERER);
}

static inline void him_start_text_input(SDL_Window *w) { SDL_StartTextInput(w); }

static inline void him_fill_rect(SDL_Renderer *r, const SDL_FRect *rect) { SDL_RenderFillRect(r, rect); }

static inline int him_max_texture_size(SDL_Renderer *r) {
  return (int)SDL_GetNumberProperty(SDL_GetRendererProperties(r), SDL_PROP_RENDERER_MAX_TEXTURE_SIZE_NUMBER, 4096);
}

static inline int him_save_bmp(SDL_Renderer *r, int w, int h, const char *path) {
  (void)w, (void)h;
  SDL_Surface *s = SDL_RenderReadPixels(r, NULL);
  int result = s && SDL_SaveBMP(s, path) ? 0 : -1;
  if (s) SDL_DestroySurface(s);
  return result;
}

/* SDL3's key-down events give the key with Shift applied ('A', '!'); him
 * reads Shift from the modifiers, as with SDL2. */
static inline int him_key(const SDL_Event *e) {
  SDL_Keycode k = e->key.scancode != SDL_SCANCODE_UNKNOWN ? SDL_GetKeyFromScancode(e->key.scancode, SDL_KMOD_NONE, true) : SDLK_UNKNOWN;
  return (int)(k != SDLK_UNKNOWN ? k : e->key.key);
}
static inline int him_key_mod(const SDL_Event *e) { return e->key.mod; }

static inline int him_window_resized(const SDL_Event *e) { return e->type == SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED; }
static inline int him_window_exposed(const SDL_Event *e) { return e->type == SDL_EVENT_WINDOW_EXPOSED; }

#endif

#endif
