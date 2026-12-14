# Settings are one table

Every setting is an `OptionSpec` in `Him.Options.optionSpecs`, holding:
- its key (`tab-width`, or `search.smart-case` for `[editor.search]`);
- its doc;
- a setter that checks the value's type and range;
- a printer for the default.

Four things use that one table, so they cannot drift apart:
- checking the config file (`setOption`; an unknown key lists the known keys of its
  table);
- applying it (`userOptions`);
- the `--dump-default-config` section;
- `:set` / `:toggle`. These change `edOptions` for the session.
  - Values are read as TOML, so they are written as in the file; a bare word is a string.
  - `:toggle` steps through a spec's `osValues`: a flag's, or a choice's.
  - `osValues` are also what the `:` line completes after the key.
  - Everything reads the options live. The text area's row cache includes the tab
    width, the cursor line and the rulers, so a change redraws. The values live in
`edOptions :: Options` on the editor (which replaced `edScrolloff` and `edShowHidden`),
so actions and render components read them like any state. The settings are:
- `[editor]`: `scrolloff`, `show-hidden-files`, `tab-width`, `expand-tab`,
  `line-number` (absolute / relative / off), `cursorline` (`ui.cursorline.primary`
  / `.secondary`), `rulers` (columns from 1, `ui.virtual.ruler`), `clipboard-provider`
  ([ADR registers-and-clipboard](registers-and-clipboard.md)), `escape-timeout` (read at
  startup only);
- `[editor.cursor-shape]`: normal, insert, select, command;
- `[editor.lsp]`: `auto-completion`, `completion-trigger-len`, `auto-signature-help`,
  `hover-lines`;
- `[editor.search]`: `smart-case`, `wrap-around`;
- `[editor.file-picker]`: `hidden`, `git-ignore`, `ignore`, `follow-symlinks`,
  `max-files`;
- `[editor.picker]`: `preview`, `preview-min-width`, `preview-max-size`.

Names follow Helix where it has the same setting. Pure code that needed a value now
takes it as a parameter: `layoutLine`/`displayCol`/`charIndexAtCol` (tab width),
`lineBy` (tab width), `compileNeedle` (smart case), `findMatch` (wrap), and
`walkFiles` (a `WalkOptions` carried by the `ScanFiles` job).

Still constants, on purpose: undo levels, gutter glyphs, the language table, the LSP
start timeout, and the internal tuning values (`maxBatch`, `chunkSize`, `mergeGap`,
`syncLimit`, `matchLimit`, `maxEdits`, the scan batching, `highlightMargin`).
