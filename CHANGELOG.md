# Changelog for `him`

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to the
[Haskell Package Versioning Policy](https://pvp.haskell.org/).

## Unreleased

- `him-gui` paints the sixteen terminal colours (the on-board terminal's, and themes that use them) as the theme's `[palette]` names them (`red`, `light-red`…), not as stock xterm's.
- `make gui` / `make run-gui ARGS=<files>` / `make install-gui` build (and run, or install) `him-gui` with SDL3, or SDL2 when pkg-config finds no SDL3; `HIM_SDL=sdl3|sdl2` chooses.
- `him-gui` is built with SDL3; `--flag him:sdl2` builds it with SDL2 where there is no SDL3. The packages use SDL3 where the system has it (ADR sdl-frontend).
- `him-gui`: typing text with `HIM_GUI_KEYS` no longer crashes on sdl2-compat (SDL3).
- **Packages:** `packaging/debian/build-deb.sh` and `packaging/arch/PKGBUILD` build `him` and `him-gui` packages with the tree-sitter grammars (`HIM_GRAMMARS` picks them) and desktop entries. him also loads grammars from `/usr/lib/him/runtime` (ADR packaging).
- **`him-gui` font zoom:** `C-+` / `C-=` and `C--` make the font bigger and smaller (with a count), `C-0` sets it back to the config's; `:set gui.font-size` takes effect at once (ADR sdl-frontend).
- **Images:** image files (PNG, JPEG, GIF, BMP, TGA, PSD, PNM) open as read-only documents; `him-gui` draws the picture, scaled down to fit, under any popups; the terminal shows the format and size (ADR images).
- **`him-gui`:** the editor in a window, with the terminal's features (SDL2 and FreeType through the FFI; no new Haskell packages). Build it with `stack build --flag him:gui`; set its font with `[editor.gui]` `font` and `font-size`. Its close button quits as `:qa` does (ADR sdl-frontend).
- **Terminal:** `ret` in the output (`terminal_enter`) is aware of what is under the cursor: on a directory the shell `cd`s to it (and you type again), on a file it opens in the window the terminal was opened from, at the line and column of `file:line:col` (compiler messages, `grep -n`). Paths are resolved in the shell's working directory. Anywhere else it types at the prompt, as before.
- Internal: the editor core, rendering and the terminal are separate layers (`Him.Viewport`, `Him.Style`, `Him.Frontend`), checked by a test, so other front ends can be added (ADR ui-layering).
- **Terminal:** `space t` opens your `$SHELL` in a window beside the file (a real PTY and an xterm emulator), and goes back and forth between them; `:terminal [beside|below|here]` opens another, `:terminal-restart` / `:terminal-stop`. In typing mode (`TRM`, `[keys.terminal]`) every key goes to the shell; `esc` (full-screen programs get it) or `C-q` goes to normal mode (`[keys.terminal-normal]`), where the output is read-only text to move over, search and yank. `i`, `a`, `o`, `ret` type again; `p` and pastes go to the shell.
- **Sticky view mode `Z`:** as `z`, but the menu stays open after each key (`Z j j j` scrolls three lines); `esc` or a key it does not have closes it. It is the new `sticky_prefix <keys>` action, so any prefix can be made sticky.
- **Selecting by syntax** (tree-sitter), as in Helix: `A-o` / `A-up` grows each selection to the syntax node around it and `A-i` / `A-down` shrinks it back; `A-n` / `A-p` (`A-right` / `A-left`) select the next / previous sibling node, `A-a` all siblings, `A-I` all children.
- **Text objects by syntax:** `m i` / `m a` + `f` (function), `t` (type: class, struct…), `a` (argument), `C` (comment), `T` (test), `e` (entry); `m n` / `m p` + the same key select the next / previous one (also `goto_next_function` and the like, to bind). They use Helix's `textobjects.scm`, now built in.
- **Indentation by syntax:** `ret`, `o` and `O` indent the new line as the language's `indents.scm` (Helix's, built in) says, relative to the line above; Python lines after a block header are indented and lines after `return` dedented. `ret` between brackets puts the closer on its own line.
- `&` aligns the selections in columns, as in Helix: spaces go in before each selection until the heads line up (the first selection of each line in one column, the second in the next).
- **Files changed on disk:** him notices when a formatter, `git` or another program changes an open file (it looks once a second). A buffer without unsaved changes is loaded again (`auto-reload`, on by default; `u` undoes it); a modified one is kept and the change is reported. `:w` no longer overwrites a file changed on disk since it was read: `:w!` (or `:wq!`) does, `:reload!` takes the file's version.
- **Bracketed paste:** text pasted into the terminal arrives as one paste, not as typing, so auto-pairs and auto-indent no longer mangle it. In insert mode it goes in at each cursor as it is; in normal and select mode before each selection (and becomes the selection), as in Helix; on the `:` line and in a picker as one line.
- **Themes are built in:** Helix's themes (209 of them) come with him, so `:theme` works without Helix installed. GPL-licensed themes (zenburn, the Modus themes) are left out; put their files in `~/.config/him/themes/` to use them. Helix's own runtime directories are no longer searched.
- **Repeat and macros:** `.` repeats the last change (with what was typed in insert mode) on the current selections, with a count. `Q` starts and stops recording a macro into the selected register (`@` by default, `" a Q` for `a`), and `q` replays it (with a count).
- **Regex search:** `/`, `?`, `s` and `*` take regular expressions (a pattern without regex syntax is matched literally; `*` escapes the selection). `S` splits the selections on a pattern, `K` keeps the selections that match and `D` removes them (`!` before the pattern inverts). The last search's matches are highlighted (`search.highlight`); `esc` or `:noh` hides them until the next search.
- `W` / `B` / `E` move by WORDs (runs of non-blanks).
- Insert mode: brackets and quotes are auto-paired (`auto-pairs`, on by default); `backspace` between a pair deletes both; `C-w` deletes the word before the cursor and `C-u` deletes to the line's start.
- `C-a` / `C-x` increment / decrement the number under or after each cursor, with a count.
- **View mode `z`:** `z z` / `z c` centre the cursor's line, `z t` / `z b` put it at the top / bottom, `z j` / `z k` (and `C-e` / `C-y`) scroll by lines.
- `soft-wrap = true` wraps long lines at the window's edge.
- `:reflow [width]` rewraps the selected paragraphs to the width (default: the new `text-width` setting, 80), keeping indentation and comment prefixes.
- The list under the `:` line is the built-in `command-menu` plugin (on by default). `command-menu = false` under `[plugins]`, or `:plugin-disable command-menu`, gives a minimal him: no popup, while `tab` still completes and cycles on the line.
- `tab` on the `:` line steps through the listed candidates, highlighted, and the list stays as it was: one row per command (its names and description), settings with their descriptions. Completion menus (the `:` line's, LSP completion) are drawn as `ui.menu`, so the chosen row stands out in themes like gruvbox.
- `:set <setting> <value>` changes a setting for this session (`:set rulers [80, 120]`, `:set cursorline=true`, `:set line-number relative`); without a value it shows the setting. `:toggle <setting>` switches a flag or steps through a choice. The `:` line completes setting names and their values.
- `cursorline = true` highlights the lines with a cursor (`ui.cursorline.primary` / `.secondary`), and `rulers = [80, 120]` marks columns (`ui.virtual.ruler`), as in Helix.
- **More languages:** about 110, taken from Helix's list.
  - Build and config files are included: CMake, Meson, Bazel/Starlark, Just, MSBuild, Dockerfile, compose, `.env`, git files and requirements.
  - Also QML.
  - File names can be globs (`Dockerfile.*`).
  - `him --grammar` builds their grammars.
- **Language servers for about 75 languages, with no config.**
  - Each has fallback candidates (e.g. pyright, basedpyright, pylsp); the first installed is used.
  - qmlls is also found in Qt's install directories (`~/Qt/*/…`, `/opt/Qt/*/…`, `/usr/lib/qt6/bin`).
  - With no root marker, the git root, else the file's directory, is the project.
  - A language with none installed is said once.
- **Safer `:w`:** saving writes a temporary file, syncs it and renames it over the file, so a crash or a full disk cannot leave a half-written file.
  - The mode is kept, and symlinks are followed.
  - Files with other hard links, or owned by someone else, are written in place as before.
- **Picker previews:**
  - Moving quickly no longer leaves preview loads running; a new one cancels the last.
  - The preview cache keeps the 32 most recently shown files.
- **Speed:**
  - Undo and dirty checks on large files compare only the changed storage blocks.
  - Tree-sitter highlighting reads only the visible rows.
  - Proposed-change reviews are re-diffed only when their buffer changed, and only around the edit.
- Prompts and picker queries edit at a cursor: `left` / `right`, `C-left` / `C-right` (words), `home` / `end` or `C-a` / `C-e`, `C-w` (the word before), `C-k` (to the end); on the command line also `del` and `C-u` (to the start). A long line scrolls ([ADR prompt-input](docs/adr/prompt-input.md)).
- `up` / `down` on the `:` line and in searches recall earlier ones that start with what is typed, as in Vim; the histories are kept between runs (`<state dir>/history/`).
- The `:` line lists the candidates for the word being typed (command names, paths, themes, names) as it is typed; `tab` completes and cycles as before.
- Fuzzy matching favours word starts (after `/ - _ .`, a space, in camelCase): a run of matched letters inside a word costs more than a few skipped letters, so `lsp` ranks `Lsp.hs` above `last-picker.md` and `lp` ranks `last-picker` above `help`. LSP completion ranks the same way.
- Picker queries work as in Helix: space-separated words that all match, in any order (`src him magit .hs`); `'exact`, `^prefix`, `suffix$`, `!` to exclude; `%column words` filters one column (`%p` the path, `%d` the detail, `%desc` in the command list). In `space /`, `pattern %p words` searches only matching paths ([ADR picker-query](docs/adr/picker-query.md)).
- `C-d` / `C-u` (also `pagedown` / `pageup`) in a picker scroll the preview by half a page (`picker_preview_down`, `picker_preview_up`), as far as the file's end; another item, or a new query, shows the preview from its start again.
- The case keys moved from the goto menu to a `-` (case) menu: `- l` lower, `- u` upper, `- s` swap.
- `'` in a picker, before typing a query, brings back the last picker of the same kind (`picker_last`): files and search with their hits, selection and marks, others with their query over fresh items. A picker closed untouched does not replace the kept one ([ADR last-picker](docs/adr/last-picker.md)).
- `space '` (also `space *`) searches the project's files for the selection (`global_search_selection`); it becomes the search pattern too, so `n` / `N` find it in the file you open. `'` searches for the selection like `*` (both stay), unshifted on Nordic and US layouts.
- A `:` command typed in select mode runs in select mode and comes back to it, as in Helix; `:format` there formats the selection (as `=`).
- `=` formats the primary selection with the language server (`format_selection`, `textDocument/rangeFormatting`), in normal and select mode. Formatting asks for the file's indentation, not just the settings'.
- `J` joins the selected lines (or the next line) with single spaces, as in Helix (`join_selections`); `A-J` also selects the spaces (`join_selections_space`).
- Language servers take settings: `[language-server.<language>.settings]` answers the server's `workspace/configuration` and is sent with `workspace/didChangeConfiguration`; `[language-server.<language>.initialization-options]` goes with `initialize`. For example `formattingProvider = "fourmolu"` under `[language-server.haskell.settings.haskell]`.
- `<` / `>` unindent / indent the selected lines (`unindent`, `indent`, with a count). One level is the project's (`.editorconfig`), else the file's (detected), else the language's, else `tab-width` / `expand-tab`; `tab` in insert mode uses it too ([ADR indentation](docs/adr/indentation.md)).
- `C-c` comments or uncomments the selected lines (`toggle_comments`): line comments where the language has them, else a block comment around each selection. `toggle_line_comments` and `toggle_block_comments` choose. Languages know their block comments too.
- In a picker, `S-tab` goes up and unmarks (it undoes `tab`, `picker_unmark`). The buffer picker cannot mark; `tab` only moves there.
- Case: `g u` lower case, `g U` upper case, `g s` swaps (since moved to `- l`, `- u`, `- s`) (`to_lower`, `to_upper`, `swap_case`), on every selection.
- The picker's preview is highlighted.
- Plugin API (version 2): highlights over a buffer's text, keymaps of a plugin's own for its buffers, a canvas in the middle of the screen with its own keys, and timers ([ADR plugin-canvas](docs/adr/plugin-canvas.md)).
- Contrib plugins `magit` (`space g g`: a magit-like status buffer to stage, unstage and commit files, hunks and selected lines) and `tetris` (`:tetris`).
- `X` selects the whole lines a selection touches. `x` in select mode does too, instead of keeping the old anchor.
- `y` in select mode goes back to normal mode.
- `g o` puts the cursor at the other end of the selection, to extend it from there (`flip_selections`, Vim's `o` in visual mode), in normal and select mode. `o` / `O` in select mode open a line below / above, as in Helix.
- `command_mode_with <text>` opens the `:` line with text typed.
- Keys that need AltGr or dead keys on European layouts moved: next / previous are in their menus (`space g n` / `p` for git changes, `space c n` / `p` for proposed changes, `space c N` a new chat), and `] g`, `[ g`, `] d`, `[ d`, `] c`, `[ c` are gone. Directory views moved to `space -` (the file's) and `space .` (the working directory).
- A `space d` diagnostics menu: `d` this file's, `D` the workspace's (new), `n` / `p` next / previous, `f` / `l` first / last.
- Letters for pairs in match mode: `b` (), `B` {}, `r` [], `c` <>, `q` backticks (`m i B`, `m s r`, …).
- `u` goes up in a directory listing.
- Texts that name keys (the review header, the chat's hints, messages, picker titles, the listing header, magit's help line, tetris's panel) show the keys as bound, so they follow your config. Plugins get `keyFor` / `keyInKeymap`.
- `him --grammar` sets up highlighting with no other editor installed: it fetches the tree-sitter grammars (pinned revisions) with `git` and builds them; the highlight queries are built into him. `him --build-grammars` and the Helix runtime for queries are gone.
- Commit messages are highlighted (the language asked for a grammar named `git-commit`; it is `gitcommit`).
- `r` + a character replaces every selected character with it (line breaks stay; `r ret` splits), as in Helix.
- `O` opens a line above, with the line's indentation (as `o` does below).
- The info box lists the keys `m i`, `m a`, `m s`, `m d` and `m r` wait for (text objects and pairs).
- Personal builds: `him --rebuild` builds a him with the plugins in `~/.config/him/plugins.toml`, and the released him starts it. `templates/him-config` builds one in GitHub Actions, with no toolchain needed.
- Plugin API (`Him.Plugin`): plugins see buffers and events, run programs, and show status line segments, gutter signs, annotations, pickers and scratch buffers. Settings go under `[plugins.<name>]`.
- Contrib plugins, off until switched on: `wordcount` (words in the status line) and `recent-files` (`space o`, files opened lately).
- `:plugins` is a picker: `ret` switches the chosen plugins on or off.
- The git branch shows in the status line.
- Registers and the system clipboard, as in Vim/Helix: `" a y` / `" a p`, `+` (clipboard) and `*` (primary selection), `space y` / `space p` / `space P` / `space R`, `R` replaces the selection with a register, `_` discards, `C-r` inserts one in insert mode; `:registers`, `:clear-register`; `[editor] clipboard-provider`.
- The `:` line: `tab` / `S-tab` cycle the completions; `:theme <name>` previews the theme as you type (`esc` goes back).
- Pickers: `tab` marks items, `ret` acts on all marked (the file picker opens them all), `del` is the picker's second action (the jumplist removes all marked).
- Jumplist, as in Helix: `C-o` / `C-i` (`tab`) go back and forward, `C-s` saves the selection, `space j` lists the jumps (`del` removes one); jumps follow edits.
- Global search (`space /`): search the project's files as you type, with hits streaming into a picker with a preview.
- The chat looks and works like VS Code's: message blocks, an input box with history, wrapped answers, code blocks (`space c y` copies one), tool and change lines, a review summary; changes are kept or discarded.
- Insert-mode chords such as `"j j" = "normal_mode"`: a first key the chord doesn't continue from is typed as usual.
- REPL and chat buffers are transcripts: only the input can change.
- Claude Code chat provider (the default): him's tools served over MCP (`him --mcp-bridge`), no API key needed.
- AI chat plugin: a chat beside the code (Claude API over curl); the model's edits are applied as pending edits and approved or denied in the editor.
- Match mode (`m m`, `m s`, `m r`, `m d`, `m i`, `m a`); `I` and `A`.
- REPL plugin: `:repl`, send the selection (`space e`), reload on save.
- Splits (`C-w` / `space w`, `:vsplit`, `:hsplit`).
- Plugins (git, lsp, repl, chat) that can be switched off in the config or at run time.
- Settings in `[editor]` (tab width, expand-tab, relative numbers, cursor shapes, search, pickers, completion).
- Themes: Helix theme files, `:theme`, 256-colour fallback.
- Config file (`config.toml`, `--dump-default-config`, `:config-open`, `:config-reload`).
- LSP client: diagnostics, hover, go to, references, completion with imports, signature help, rename, format, code actions, symbols.
- Tree-sitter highlighting (`--build-grammars`); git signs and line staging.
- Pickers with previews, command palette, directory listings, info menus, buffers, multiple selections, `f t`, pages, counts, suspend, reload.

## 0.1.0.0 - unreleased

- Rope buffer, streaming load/save, non-moving GC; search (/ ? n N *) with rare-byte SIMD scanning; row reuse and terminal scrolling in the renderer.
- Undo/redo, yank/paste, line-number gutter, wide-character and control-character display.
- Core editor: file loading/saving, rendering with frame diffing, Helix-style selections and motions, command registry + keymap tries, insert mode, `:` commands.

- Project scaffold: tooling, FFI terminal-size shim, test harness, docs/PLAN.md.
