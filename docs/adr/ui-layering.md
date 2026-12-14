# UI layering: an editor core, a grid renderer, front ends

him was written as a terminal editor, but nothing about editing needs a terminal. To
leave room for other front ends (a GUI window, a front end in another process), the
modules are split into three layers, and a test keeps them apart.

1. **The core** (everything not listed below): buffers, selections, edits, motions,
   search, the keymap, actions, `Him.Session` (events into state changes), the runtime
   and plugins. It does not import a module of the layers below. It still knows that
   text is shown in rows and columns of cells: `Him.Viewport` places text on a grid
   (the gutter's width, soft-wrapped rows, scrolling the cursor into view), and the
   `Editor` keeps the window's size and layout. `Him.Style` holds colours and text
   styles as values; plugins draw with them (`Face`, canvases).
2. **Rendering to a grid:** `Him.Render.*` turns a theme and an `Editor` into a
   `Frame` of styled cells ([ADR frame-diff-rendering](frame-diff-rendering.md)),
   `Him.Theme.Load` loads themes, and `Him.App` is the main loop: batching events,
   rendering, the effects only the loop carries out. `Him.App.runOn` takes the front
   end to run on.
3. **Front ends** (`Him.Frontend`): a record of what the loop needs: the size in
   cells, showing a `Frame` (given the previous one, to draw only the difference),
   suspending, and whether 24-bit colour shows. A front end is started with a queue
   for the events it reads (keys, a new size). The terminal is
   `Him.Frontend.Terminal`; only it, `Him.Terminal.*` and `Him.Render.Diff` (frames
   into escape sequences) know the terminal.

`test/Test/Layers.hs` reads the sources and fails when a core module imports one of
layers 2 and 3, or when a module outside the terminal front end imports
`Him.Terminal.*`.

## Other front ends

- **A GUI drawing the same grid** (Qt, GTK, a canvas): implement `Frontend`, paint
  each `Frame`'s cells in a monospace font, and turn the toolkit's key events into
  `Key`s. Everything else is shared. Binding a toolkit from Haskell needs packages
  outside the boot libraries ([ADR boot-libraries-only](boot-libraries-only.md)), so
  such a front end would live in a personal build or its own package. `him-gui` does
  this with SDL2 through the FFI instead ([ADR sdl-frontend](sdl-frontend.md)).
- **A front end in another process** (Python with Qt, say): a `Frontend` that writes
  frames (or the rows that changed) to a pipe as JSON (`Him.Json`) and reads keys and
  sizes back. him stays on the boot libraries; the GUI is a separate program.
- **Native widgets** (a real file tree, a list widget for pickers, proportional text)
  need more than a grid: a view model that describes the screen's parts (windows,
  pickers, menus, the status line) as data, which a front end lays out itself, as
  Neovim's `ext_*` UI extensions do. The core's grid assumptions (`Him.Viewport`, the
  `Editor`'s sizes in cells) would then move behind that view model. This is not
  done; the grid front end comes first.

*Alternative:* keep `Him.App` terminal-only and write each new front end as a copy of
the loop. Rejected: the loop carries config reloads, theme previews and loop-only
effects that every front end needs.
