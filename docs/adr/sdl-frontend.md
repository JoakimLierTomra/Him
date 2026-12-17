# ADR sdl-frontend: him-gui, an SDL window through the FFI

*Status: accepted, 2026-10-22.*

## Context

The editor core is separate from the terminal ([ADR ui-layering](ui-layering.md)), and
a front end is a `Frontend` record. A GUI was wanted without packages from outside the
boot libraries ([ADR boot-libraries-only](boot-libraries-only.md)), and with the same
features as the terminal.

## Decision

- **A grid in a window, drawn in C.** `cbits/gui.c` opens an SDL window and draws
  each `Frame`'s cells with FreeType glyphs, fonts chosen through fontconfig. These are
  C libraries, used through the FFI, so no Haskell package is added. SDL_ttf is not
  used: FreeType and fontconfig are installed more often, and with them a cell's
  character falls back to any font that has it (CJK, symbols). Bold and italic come
  from the family's own faces, else FreeType synthesizes them.
- **Its own thread.** SDL runs on a thread it starts itself, which owns the window and
  renderer. Haskell calls only post requests to it (present, minimize, stop,
  screenshot), and a blocking `him_gui_next_event` hands keys, text, resizes and the
  close button to a Haskell thread that puts them on the loop's queue. The Haskell
  side never needs to be on the main OS thread.
- **Only the changed rows.** `Him.Frontend.Sdl` writes the rows that differ from the
  last frame into a reused buffer (five words a cell: character, colours, flags), and
  the C side repaints only those rows into a texture that stays between frames.
- **Pure parts in the library.** `Him.Frontend.Cells` resolves styles into colours and
  flags (reverse, dim, the theme's defaults), and `Him.Frontend.SdlKeys` turns SDL's
  key-down and text events into `Key`s. They have no SDL in them and are tested.
- **The sixteen colours.** A terminal paints them from its own palette; the GUI has
  none, so it takes them from the theme's `[palette]` (`red`, `light-red` or
  `bright-red`, …; a missing bright one is the plain one), else xterm's. The
  on-board terminal's programs and themes that use the terminal's colours then
  look like the theme rather than stock xterm.
- **Keys:** printable characters come from SDL's text events, so every layout and
  AltGr work (a Nordic `@` is AltGr+2); key-down events give keys that type nothing
  and keys held with Ctrl or left Alt. A text event that repeats a key just given is
  dropped. Ctrl+Shift+letter is `C-a`, as most terminals send it.
- **Behind a flag.** `stack build --flag him:gui` builds the `him-gui` executable
  (`app-gui/`, `gui/`); without the flag it is not buildable, so `him` never needs
  SDL. `Him.Main.himMainOn` gives it the same command line.
- **SDL3, or SDL2.** `gui.c` is written for SDL3. With `--flag him:sdl2` it is built
  with SDL2 (for systems without SDL3, such as Ubuntu 22.04; Stack cannot pick a flag
  from what is installed, so `make gui` and `packaging/build.sh` ask pkg-config and
  pass the flag): `cbits/sdl_compat.h`
  maps SDL3's names to SDL2's, and wraps the calls that differ (`him_create_window`,
  `him_save_bmp`, …). SDL3's key events give the key with Shift applied; `him_key`
  takes it from the scancode without modifiers, so both give `Him.Frontend.SdlKeys`
  the same key codes and modifier bits.
- **Settings:** `[editor.gui]` `font` (a fontconfig pattern) and `font-size` (pixels).
  The loop hands each frame's options to the front end (`feSettings`), so `:set` and
  the zoom keys (`C-+` / `C-=`, `C--`, `C-0` back to the config's size) change the
  font while it runs; the window keeps its size and the grid gets more or fewer
  cells. The terminal ignores them. The close button is `EvClose`, which quits as `:quit-all` does
  (refusing with unsaved changes).
- **Testing without a display:** with `SDL_VIDEODRIVER=dummy`, `HIM_GUI_KEYS` types
  keys (config-file syntax) into the window, and at each `|` the window is saved as
  a BMP named by `HIM_GUI_SCREENSHOT` (`%d` counts them).
  Typed keys and text are sent to the SDL thread as requests, not as SDL key events:
  each SDL makes those differently, and sdl2-compat (SDL2 on SDL3) cannot push text
  events.

## Consequences

- Same features as the terminal: every mode, picker, split, popup, theme, cursor
  shape, underline style and wide character, since they are all in the `Frame`.
  `C-z` minimizes the window.
- Limitations: no colour emoji (FreeType's colour bitmaps are not drawn); no mouse,
  as in the terminal; `clipboard-provider = "termcode"` (OSC 52) writes to the
  terminal him-gui was started from, so the GUI wants `xclip`, `xsel` or `wl-copy`
  (`auto` picks them first); a personal build (`him --rebuild`) is a terminal him,
  so `him-gui` does not start it; plugins need their own `himMainOn` program.
- The C side needs the SDL3 (or SDL2), FreeType and fontconfig headers to build (the `-dev`
  packages).

*Alternative:* a GUI in another process (Python with Tkinter) over a JSON pipe. Still
possible ([ADR ui-layering](ui-layering.md)); the SDL front end was tried first because
it is one program and draws faster.
