# him roadmap: closing the Helix/Vim gaps, then an edge of its own

> **Status (2026-12-16): proposed, not started.** This plan follows a review of what him
> lacks next to Helix and Vim. Already done from that review: bracketed paste, files
> changed on disk ([ADR files-changed-on-disk](adr/files-changed-on-disk.md)), `&`, and
> selecting, text objects and indentation by syntax ([ADR syntax-tree](adr/syntax-tree.md)).
> The previous roadmap (phases 0–4, approved 2026-10-02) is done; its summary is at the
> end. The current status is in `docs/PLAN.md` §8.

Phases are ordered by value per effort. Within a phase the items are independent and can
be done in any order; each one ends with tests, a CHANGELOG line, and §8 updated, and
is committed on its own. New default keys follow
[ADR layout-friendly-keys](adr/layout-friendly-keys.md): no AltGr or dead-key
characters, never Alt on one.

---

## Phase A: small gaps users hit in the first hour

Each item is a few hours at most and needs no new architecture.

### A1. `:123` goes to a line

- `Him.Ex.runExLine`: a line that is a number (`:42`), or `+n` / `-n` relative to the
  cursor, runs `goto_line` (it already exists, and records a jump).
- The `:` menu shows "go to line 42" instead of "unknown command" while typing a number.
- *Tests:* key sequences `: 4 2 ret`, `: + 3 ret`, an out-of-range number clamps.

### A2. Selection keys Helix has

| Key | Action | What it does |
|---|---|---|
| `_` | `trim_selections` | Shrink each selection past leading and trailing whitespace; a selection of only whitespace is dropped (Helix). |
| `A-C` | `copy_selection_on_prev_line` | `C` upwards. Share the code with `copy_selection_on_next_line`. |
| `A-x` | `shrink_to_line_bounds` | Shrink a selection to the whole lines it fully covers (Helix's `A-x`). |
| `A-;` | `flip_selections` | A second key for `g o`, for Helix habits. |
| `A-:` | `ensure_selections_forward` | Make every selection face forward. |

- Pure parts in `Him.Selection` / `Him.Motion`; actions in `Him.Actions.Motion`.
- *Tests:* pure unit tests plus key sequences in `Test.Editing`.

### A3. More of the `g` menu

| Key | Action | What it does |
|---|---|---|
| `g a` | `goto_last_accessed_file` | The buffer shown before this one (alternate file). |
| `g .` | `goto_last_modification` | Where the document was last changed. |
| `g t` / `g c` / `g b` | `goto_window_top` / `_center` / `_bottom` | The top, middle or bottom line on screen (respecting `scrolloff`). |
| `g m` | `goto_line_middle` | The middle of the line (Vim's `gm`). Optional. |

- `g a` needs the previously focused document per window: one field in `Him.Window`.
- `g .` needs the last change's position: record it where `beginChange` is called
  (`Him.EditorM`), per document. It should move with later edits the way the jumplist's
  entries do ([ADR jumplist](adr/jumplist.md)).
- `g .` is already "show dotfiles" in directory listings; that keymap is separate, so
  there is no clash.

### A4. `:` commands

- `:sort` / `:sort!` (reverse) / `:rsort`: sort the selections' texts among themselves,
  as in Helix. With one selection spanning several lines, sort its lines (Vim's habit).
- `:line-ending lf|crlf`: show or set `docLineEnding` (CRLF is already detected and
  written; there is just no way to change it).
- `:read <path>` / `:r`: insert a file's text below the cursor's line.
- `:write!` already overrides a changed file. Add **`:write-sudo`** (`:w!!` alias),
  which writes through `sudo tee` with the terminal handed back as for `C-z`
  ([ADR suspend](adr/suspend.md)) so sudo can ask for a password.
- `:goto <n>` as the long name of A1, for the command palette.

### A5. sticky z menu after Z

Done: `Z` (`sticky_prefix z`) opens the `z` menu and keeps it open after each key, as
in Helix; `esc` or a key it does not have closes it.

---

## Phase B: shell integration (Kakoune / Helix pipes)

This is the cheapest way to make a minimal editor extensible: any program becomes an
editing command. It is also the base for phase E3.

### B1. Pipe actions

| Action | Helix key | him key | What it does |
|---|---|---|---|
| `shell_pipe` | `\|` | `! r` and `\|` | Replace each selection with the command's output, the selection as its stdin. |
| `shell_pipe_to` | `A-\|` | `! p` | Send each selection to the command, ignore the output. |
| `shell_insert_output` | `!` | `! i` | Insert the output before each selection. |
| `shell_append_output` | `A-!` | `! a` | Insert the output after each selection. |
| `shell_keep_pipe` | `$` | `! k` | Keep the selections for which the command exits with 0. |

- **Keys:** `|` needs AltGr on Nordic layouts and `$` too, and `A-!`/`A-|` cannot be
  typed there. So `!` (Shift-1 everywhere) becomes a **shell menu** with letters, like
  `m` and `-`. `|` is bound as well, for Helix habits, like `*` beside `'`.
  *Decision for the user:* keep `|` as a second key, or follow the ADR strictly.
- The prompt is the `:` line machinery with its own history ([ADR prompt-input](adr/prompt-input.md)),
  so `up` recalls earlier commands. The command runs in `$SHELL -c` (fallback `sh`).
- **Running:** one `Him.Process.runProcess` per selection, in a background job so a slow
  command does not freeze the editor; the selections' texts and the document version are
  captured when the job starts, and the result is dropped (with a message) if the
  document changed meanwhile. A new `JobKey` (`ShellJob docId`); `esc`/`C-c` cancels.
  The whole multi-selection result is one undo step and repeats with `.`.
- Non-zero exit: no change, and stderr's first line in the status line
  (`shell_keep_pipe` excepted).
- Environment for the command: `HIM_FILE`, `HIM_LINE`, `HIM_SELECTION_INDEX`, so scripts
  can tell where they run.

### B2. `:sh` / `:run-shell-command` and `:pipe`

- `:sh <cmd>` runs a command and shows its output in a scratch buffer (stdout and
  stderr), or in the status line when it is one line.
- `:pipe <cmd>` / `:pipe-to <cmd>` as `:` forms of B1, so they can be bound with
  arguments: `"! f" = ":pipe fmt -w 80"` style bindings in `[keys.normal]`.
- *ADR:* `shell-commands` (job model, the stale-result rule, keys).
- *Tests:* with `cat`, `tr a-z A-Z`, `false`, `sleep` (cancel) in the existing process
  test style; multi-selection replacement checked bottom-up
  ([ADR bottom-up-multi-range-edits](adr/bottom-up-multi-range-edits.md)).

---

## Phase C: undo that remembers

### C1. Undo tree in memory

- Replace `Him.History`'s two stacks with a tree of revisions. Each revision keeps its
  parent, its snapshot (buffers are persistent, so snapshots stay cheap), the selection,
  and a timestamp. `u` / `U` walk to the parent / the most recent child, so nothing is
  ever lost by undoing and then editing.
- `:earlier <n|duration>` / `:later <n|duration>` (`:earlier 5m`, `:later 3`), as in
  Helix and Vim.
- `space u`: an **undo picker** of the revisions with their age and a one-line summary
  ("+3 −1 lines at 120"), and the picker preview showing that revision's text with
  the difference highlighted ([ADR picker-preview](adr/picker-preview.md)). `ret` goes
  there (itself one undoable move).
- The interface (`beginChange`, `commit`, `undo`, `redo`) stays, so callers don't change.
- *ADR:* `undo-tree` superseding [ADR snapshot-undo](adr/snapshot-undo.md) in part.

### C2. Change sets

- Store each revision as the change from its parent (`Buffer.changeBetween` already
  computes one for LSP sync) instead of a snapshot; keep a snapshot every N revisions so
  walking far stays fast. Needed for C3; also lowers memory for long sessions.
- *Benchmark:* per-key allocation must not grow (it is the open item in §8).

### C3. Persistent undo

- On save (and on quit), write the tree of a file to
  `$XDG_STATE_HOME/him/undo/<hash of the path>`, with the file's hash at the last write.
  On open, load it only if the file's hash matches; otherwise ignore it with a message
  in `$HIM_LOG`.
- Setting `persistent-undo` (default off at first), `undo-limit`.
- Binary format with `Data.ByteString.Builder`; versioned header.
- *Tests:* round trip, a file changed outside him invalidates the history, a corrupt
  file is ignored.

---

## Phase D: completion, mouse and other comforts

### D1. Completion without a language server

- Move the completion menu out of the LSP plugin (`Him.Actions.Lsp.Completion`) into the
  core as a **completion provider** interface, following
  [ADR syntax-providers](adr/syntax-providers.md)'s pattern: the menu is the core's,
  sources are injected. LSP becomes one source.
- New sources: **words** in open buffers (nearest first, then by frequency), **paths**
  when the word before the cursor looks like one (`./`, `~/`, `/`).
- `C-x` opens the menu as today; with `completion.auto = true`, words show after
  `completion.trigger-length` characters, as in Helix.
- *ADR:* `completion-providers`. Describe the API before adding sources.

### D2. Mouse

- `mouse = true` setting (default on, as in Helix). Enable SGR mouse reporting
  (`?1000h ?1002h ?1006h`) in `Him.Terminal.Raw`, decode it in `Him.Terminal.Input`
  into a new `EvMouse` event.
- Click: focus the window and put the cursor there (hit test through the layout in
  `Him.Window`; clicks in the gutter select the line). Drag: extend the selection.
  Wheel: scroll the window under the pointer by `scroll-lines`. `A-click` adds a
  selection. Clicks in pickers choose an item; in the chat, on a change.
- Holding Shift keeps the terminal's own selection, as everywhere.
- *Tests:* decoding unit tests; mouse events through the harness.

### D3. Jump labels (`g w`)

- Helix 25's `goto_word`: every visible word gets a two-letter label; typing it selects
  that word. Labels are drawn as a render component over the text area
  ([ADR render-components](adr/render-components.md)); the label alphabet is a setting
  (`jump-label-alphabet`, home row by default). Extends the selection in select mode.

### D4. LSP: inlay hints

- `textDocument/inlayHint` for the visible range, drawn as virtual text (the
  annotations from [ADR plugin-building-blocks](adr/plugin-building-blocks.md) may be
  enough). Toggle with `:toggle lsp.inlay-hints`. Semantic tokens and snippets stay
  deferred.

---

## Phase E: an edge of its own

Helix has no plugin system and Vim's/Neovim's is untyped. him's are typed Haskell,
compiled in. Lean into that, and into the pure core.

### E1. Personal builds that are pleasant to use (“xmonad for editors”)

- `him --update` (open since the plugin API work; `docs/PLUGIN-API.md`).
- `him --rebuild`: reuse the build directory, show GHC's errors in a buffer with
  locations, keep the old binary when the build fails, and say so on the next start.
- Example configurations in `templates/`: a Vim-like keymap, a Kakoune-like one, a
  minimal one; each checked by `make test` (they must build).
- `docs/PLUGIN-API.md` becomes a guide that starts with "your config is a Haskell
  program", with a ten-line plugin.
- A real end-to-end run of a personal build (needs the network: ask first).

### E2. Sessions

- `:session-save [name]`, `:session-load [name]`, and `him --restore` (the last session
  of the working directory): open buffers with cursor and selections, splits, the
  jumplist, named registers, the working directory, the theme.
- Stored in `$XDG_STATE_HOME/him/sessions/` as TOML (`Him.Toml` exists).
- Setting `session.auto-save` on quit. Persistent undo (C3) makes a restored session
  feel continuous.

### E3. Shell in `:` commands and bindings

- `%sh{...}` expansion in `:` lines (Kakoune), and `%{file}`, `%{line}`,
  `%{selection}` variables (Helix 25 has the latter). Together with B, users can write
  small extensions in their config without rebuilding: `"space x" = ":sh make %{file}"`.

### E4. A preview for macros and `.`

- With a macro recorded, `space q` shows what replaying it would do on every selection
  (the result in the preview style of `s` / search), and `ret` applies it. This is
  cheap because the core is pure: run the keys on a copy of the editor state.
- Same for `.` with a count.

### E5. AI edits as selections

- Select code, `space c e`, type an instruction: the chat's answer comes back as
  proposed changes on those selections only ([ADR change-review](adr/change-review.md)),
  without opening the chat window.
- Proposed changes can be turned into selections (`space c s`), so a model's refactor
  can be reviewed and edited with ordinary multi-selection keys.
- Tests with the scripted provider only; the user tries the live model.

### E6. Speed as a promise

- Close the gaps in `docs/BENCHMARK.md`: first paint of a large plain file (Helix 24 vs
  him 32 ms), per-key latency (Vim 0.5 vs him 1.2 ms), per-key allocation (23 KB),
  large diagnostic lists parsed on the main loop.
- Put the table in the README once him leads or ties on each line.

---

## Phase F: syntax, continued

- **Incremental parsing:** feed the edits the provider already receives to
  `ts_tree_edit` and parse with the old tree (`Buffer.changeBetween` is ready). Needed
  before very large files feel smooth with highlighting on.
- **Injections:** Markdown code blocks, HTML `<script>`/`<style>`, Nix strings; Helix's
  `injections.scm` would be copied by `dev/sync-helix-runtime.py` like the other
  queries.
- **`@align` / `@anchor`** in `indents.scm` (left out in
  [ADR syntax-tree](adr/syntax-tree.md)).
- **A TextMate provider:** only if someone asks; the API allows it.

## Smaller items carried over from §8

- Regex patterns in global search (`space /`) and a regex preview while typing `K` / `D`.
- Global search over open buffers' unsaved text; the match highlighted in the list and
  preview.
- Chat: reasoning summaries, a picker of pending edits, a project search tool.
- Moving the buffer zipper out of `Editor`; per-subsystem job runners.

## Decided against (for now)

- **`[` / `]` motion menus.** Helix's `]f`, `]d`, `]g` need AltGr on Nordic layouts. The
  same motions live in their menus (`m n f`, `space d n`, `space g n`), per
  [ADR layout-friendly-keys](adr/layout-friendly-keys.md); users can bind `]` themselves.
- **A built-in terminal / file tree sidebar.** `C-z`, `:sh` and directory listings cover
  them; a sidebar can be a plugin canvas.

## Suggested order

1. A1–A4 (one sitting each).
2. B1–B2: shell pipes, then E3 on top.
3. D1 completion providers, D2 mouse.
4. C1 undo tree, then C2, C3, E2 sessions.
5. E1 personal builds, D3 jump labels, D4 inlay hints, E4, E5.
6. F and E6 in between, whenever a benchmark or a large file asks for them.

---

## Ground rules that still hold

- Nothing is downloaded (ask first: E1's end-to-end run).
- Only boot libraries are added.
- Each strategy and decision is documented: an ADR in `docs/adr/` (with the numbers
  for a performance strategy), and §8 refreshed when a phase stops.
  `docs/BENCHMARK.md` only holds the latest benchmark run.
- Every verified step is committed.
- Tests are written with the existing harness (`test/Spec.hs`, `Test.Harness`).
- **Performance:** `bench/bench.py` latency scenarios must not regress, measured when
  the machine is idle. New numbers go into their ADRs.

---

## Previous roadmap (approved 2026-10-02): done

- **Phase 0, foundation:** effects as data, the runtime and jobs, document ids and
  versions, `Him.Process`, `Him.Json` ([ADR effects-and-runtime](adr/effects-and-runtime.md)).
- **Phase 1, minor features:** the command palette and `:action`
  ([ADR actions](adr/actions.md)); the streaming file picker
  ([ADR streaming-file-picker](adr/streaming-file-picker.md)).
- **Phase 2, git:** `Him.Diff`, `Him.Git`, signs, staging ([ADR git](adr/git.md)).
- **Phase 3, syntax highlighting:** the provider API and tree-sitter
  ([ADR syntax-providers](adr/syntax-providers.md), [ADR tree-sitter](adr/tree-sitter.md),
  [ADR regex-engine](adr/regex-engine.md), [ADR grammar-setup](adr/grammar-setup.md)).
  Its open items (incremental parsing, injections, TextMate) are phase F above.
- **Phase 4, LSP client** ([ADR lsp-client](adr/lsp-client.md)).
