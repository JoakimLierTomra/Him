# him

*This is just ai slop, but i kinda like the product*

## What is it?
A modal, selection-first (Helix-style) text editor for the terminal, written in Haskell
using only GHC boot libraries.

The design, the decisions behind it and the status are in
**[docs/PLAN.md](docs/PLAN.md)**. **[docs/TUTORIAL.md](docs/TUTORIAL.md)** builds the core
of such an editor step by step, and **[docs/BENCHMARK.md](docs/BENCHMARK.md)** compares it with
Vim and Helix.

## Requirements

- [Stack](https://haskellstack.org). The snapshot pins GHC 9.10.3, and Stack installs it
  if needed.
- Optional: haskell-language-server 2.14+ (it has a GHC 9.10.3 binary). `hie.yaml` is
  included.
- Optional: `fourmolu` and `hlint` on your PATH, for `make fmt` and `make lint`.

## Usage

```sh
stack build                  # to build
stack run -- <files>         # run the editor (each file opens as a buffer)
stack test                   # run the test suite
stack install                # build and install the built binary
```

`him-gui` is the same editor in a window (SDL3, FreeType, fontconfig; it needs their
`-dev` packages, e.g. `libsdl3-dev libfreetype-dev libfontconfig-dev`):

```sh
make gui                                     # builds him-gui with SDL3, or SDL2 if pkg-config finds no SDL3
make run-gui ARGS=<files>                    # builds and runs it (HIM_SDL=sdl3 or sdl2 to choose)
make install-gui                             # installs him and him-gui (into ~/.local/bin)
stack build --flag him:gui                   # by hand: SDL3
stack build --flag him:gui --flag him:sdl2   # by hand: SDL2 (libsdl2-dev)
stack exec him-gui -- <files>
```

Its font is set under `[editor.gui]`: `font = "DejaVu Sans Mono"` (a fontconfig
pattern) and `font-size = 16` (pixels). `C-+` / `C-=` and `C--` make the font bigger
and smaller (with a count, by that many pixels), `C-0` sets it back, and
`:set gui.font-size 20` works while it runs. Image files (PNG, JPEG, GIF, BMP, …)
open as pictures; the terminal `him` shows their format and size instead. The
window's close button quits as `:qa` does; `C-z` minimizes it.

`stack exec` only runs a command with the built programs on its `PATH`; `stack run`
builds first, then runs an executable. `stack run` takes no `--flag`, so for
`stack run him-gui -- <files>` turn the flag on in `stack.yaml`
(`flags: {him: {gui: true}}`).

## What it does

- **Editing, Helix-style.** Select, then act. Multiple selections; `f t`, counts,
  pages. Match mode: `m i w`, `m a (`, `m s"`, `m r ( [`, `m d (`, `m m`.
- **By syntax**, with tree-sitter: `A-o` / `A-i` grow and shrink the selection to the
  syntax nodes around it, `A-n` / `A-p` go to sibling nodes; `m i f` / `m a t` select
  inside a function or around a type (`a` arguments, `C` comments, `T` tests, `e`
  entries), `m n f` / `m p f` go to the next or previous one; new lines are indented
  by the language's indent query.
- **Repeat, macros, regexes.** `.` repeats the last change; `Q` records a macro and
  `q` replays it. Searches and `s` take regexes; `S` splits on one, `K` / `D` keep /
  remove matching selections, and the matches are highlighted. `W B E` move by WORDs,
  `C-a` / `C-x` change numbers, `z` adjusts the view (`Z` keeps its menu open), `:reflow [width]` rewraps
  paragraphs, `soft-wrap = true` wraps long lines; insert mode pairs brackets and has
  `C-w` / `C-u`.
- **Registers and the clipboard,** as in Vim/Helix: `" a y` yanks into `a` without
  touching the others, `" a p` pastes it; `+` is the system clipboard and `*` the
  primary selection (`space y` / `space p` for short), `R` replaces the selection
  with a register (`space R`: with the clipboard), `_` discards, `C-r a` inserts in
  insert mode. `:registers` lists them, `:clear-register [a]` forgets them. The
  clipboard tool is found by itself (wl-clipboard, xclip, xsel, pbcopy, tmux, or the
  terminal's OSC 52); `[editor] clipboard-provider` picks one.
- **Files, buffers, windows.**
  - `space f` / `space b` pickers with a highlighted preview.
  - `space /` searches the project's files as you type (`foo %p src` only in matching paths); `space '` searches them for the selection.
  - Picker queries as in Helix: words in any order, `'exact`, `^prefix`, `suffix$`, `!not`, `%column`.
  - `'` in a picker brings back the last one of its kind, so a file search survives a trip through `space b`.
  - A jumplist, as in Helix: `C-o` / `tab`, `C-s` to save a place, `space j` to
    list (and prune) it.
  - `space -` lists the file's directory, `space .` the working one (create, rename, delete).
  - `space ?` lists every command with its keys.
  - Splits: `C-w v` / `C-w s` (or `space w`), `:vsplit`, `:hsplit`.
- **The `:` line** shows the commands as you type; `tab` completes, and `tab` / `S-tab`
  again cycle through the candidates. `:theme <name>` previews the theme as you type
  or cycle; `esc` goes back.
- **Highlighting** with tree-sitter grammars that him fetches and compiles itself:
  run `him --grammar` once (it needs `git` and a C compiler). The highlight queries
  are built into him.
- **Themes:** Helix's themes are built in (`:theme onedark`; `tab` lists them), and you
  can add your own or any other Helix theme file to `~/.config/him/themes/`.
- **Plugins**, each of which can be switched off (`[plugins]` in the config,
  `:plugin-disable`):
  - **git:** signs for changed lines; `space g s` stages the selected lines, `space g n` / `space g p`
    jump between changes.
  - **lsp:** diagnostics (`space d`: this file's, the workspace's, next / previous), `space k` hover, `g d`, `g r`, `space r` rename,
    `space a` code actions, completion, `:format` (`=` formats the selection). Servers: clangd, rust-analyzer,
    haskell-language-server, typescript-language-server, pylsp, gopls. Each server's
    command and settings can be changed under `[language-server.<language>]`, e.g.
    `formattingProvider = "fourmolu"` under `[language-server.haskell.settings.haskell]`.
  - **repl:** `:repl` opens one beside the file (`stack ghci` in a Haskell project),
    `space e` sends the selection, and saving reloads. Like the chat, it is a
    transcript: only the input after the prompt can change, but you can select and
    yank anywhere.
  - **terminal:** `space t` opens your `$SHELL` beside the file (or goes to it, and
    back again); `:terminal [beside|below|here]` opens another. Keys go to the shell;
    `esc` (or `C-q`, which full-screen programs do not get either) stops typing, so
    you can move over the output, search it and yank it like any text. `i` / `a`
    type at the prompt again, `p` pastes into the shell. `ret` on a path in the
    output `cd`s the shell to a directory or opens a file (at `file:line:col`);
    elsewhere it types at the prompt. Colours, full-screen
    programs (`less`, `htop`, editors) and 10 000 lines of scrollback work.
  - **chat:** `space c c` opens an AI chat beside the code. By default it runs
    through Claude Code (`claude`, with your login), which gets him's file tools over
    MCP. `provider = "anthropic"` in `[chat]` uses the API with `ANTHROPIC_API_KEY`
    instead. Like VS Code's chat: your messages and the answers as blocks, an input
    box (`ret` sends, `up` recalls), what the model read and changed, `space c y`
    copies a code block. The model proposes all its changes in one go; they show up
    in the editor with the lines they remove, and nothing is written until you keep
    them. With the cursor on a change, `space c a` / `space c d` keep or discard it
    (in any order); `space c n` / `space c p` move between them, `space c A` / `space c D` do all.
  - **command-menu:** the list of commands and candidates under the `:` line. Off,
    `tab` still completes and cycles on the line, with no popup.
  - **contrib**, off until switched on: `wordcount`, `recent-files` (`space o`),
    `magit` (`space g g`: a magit-like status buffer; `s` / `u` stage and
    unstage files, hunks or the selected lines, `tab` shows hunks, `c` commits) and `tetris` (`:tetris`).
- `C-z` suspends the editor (`fg` brings it back).

## Configuration

`~/.config/him/config.toml` holds keys, settings, the theme, language servers, REPLs,
the chat and plugins. `him --dump-default-config` prints every default, with what each
key does. `:config-open` edits the file and `:config-reload` applies it.

Change a setting for the current session only:
- `:set rulers [80, 120]` (also `:set cursorline=true`)
- `:toggle cursorline` switches a flag, or steps through a choice.

Packages: `packaging/debian/build-deb.sh` builds `.deb`s and `packaging/arch/PKGBUILD`
Arch packages of `him` and `him-gui`, with the grammars and desktop entries (so
launchers such as rofi list them); see [packaging/README.md](packaging/README.md).

Debug logging: set the `HIM_LOG` env var.

## Layout

```
app/Main.hs         himMain [] (Him.Main: --grammar, --rebuild, --dump-default-config, …), then Him.App.runWith
app-gui/, gui/      him-gui: himMainOn withSdl [] (Him.Frontend.Sdl, built with --flag him:gui)
src/Him/…           the library (module map: docs/PLAN.md §4)
cbits/              C used through FFI: text scans, terminal size, tree-sitter, the SDL window (gui.c)
test/               the test suite (test/Test/*.hs) with a minimal built-in harness
bench/              bench.py (vim/helix comparison, Python stdlib only), micro-benchmarks
dev/                fake-claude: a stand-in for `claude` to check the chat without a model;
                    sync-helix-runtime.py: refresh runtime/ from a Helix checkout
packaging/          .deb and Arch packages (build-deb.sh, PKGBUILD), desktop entries
runtime/            the grammar list, highlight queries and themes built into him (from Helix)
docs/               PLAN.md (decisions, status), adr/, TUTORIAL.md, BENCHMARK.md, ROADMAP.md,
                    PLUGIN-API.md
```

## Credits

- **[Helix](https://helix-editor.com)** ([github.com/helix-editor/helix](https://github.com/helix-editor/helix)):
  him's editing model follows Helix's, and him reads Helix themes. The highlight, text
  object and indent queries in `runtime/queries/` and the grammar list in `runtime/grammars.toml` are
  the Helix project's work, copied from its repository under the Mozilla Public
  License 2.0 (`runtime/queries/LICENSE`, `runtime/README.md`). Thank you to everyone
  who wrote and maintains them.
- **[tree-sitter](https://tree-sitter.github.io)**: the parsing runtime in
  `cbits/tree-sitter` (MIT), and the authors of each grammar, which `him --grammar`
  fetches from their own repositories under their own licences.
- **[stb_image](https://github.com/nothings/stb)** by Sean Barrett: the image decoder
  in `cbits/stb/stb_image.h` (public domain / MIT), used by him-gui.
