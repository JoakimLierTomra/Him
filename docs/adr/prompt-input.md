# Prompts edit at a cursor, remember what was typed, and list completions as you type

The `:` line, the search prompts and a picker's query could only be typed at their
end: fixing the start of a long command meant deleting it all.
- **One line editor.** `Him.LineEdit` is pure: a text and a cursor (a character
  index), and edits on them. The `input_*` actions apply them to whichever input is
  open, the command line (`edCmdCursor`) or the picker's query (`pkCursor`). Keys are
  readline's without Alt (layout-friendly-keys): `left` / `right`, `C-left` / `C-right`
  (words), `home` / `end` and `C-a` / `C-e`, `C-w` (the word before), `C-k` (to the
  end); on the command line also `del` and `C-u` (to the start). In a picker `del`
  and `C-u` keep their picker meanings. A long line scrolls so the cursor shows.
- **History, as in Vim.** `:` commands and searches (`/`, `?`, `s`) each have a
  history (`Him.PromptHistory`, newest first, no duplicates, 500 entries). `up` /
  `down` step through the entries that start with what was typed before the first
  `up`; `down` past the newest gives that text back. Any edit ends the walk. The
  histories are read at startup from `<state dir>/history/{command,search}` and
  written through a `SaveHistory` effect the main loop carries out, so tests never
  touch the disk.
- **Completions as you type.** After every key (`Session.afterKey`), with the cursor
  at the end of the `:` line, the candidates for the last word (a command name, a
  path, a theme, a name) are listed in the info box (`liveCompletions`). `tab`
  extends to their common prefix, or steps through them, as before. They are not
  listed while the cursor is inside the line or while walking the history.

*Alternatives:*
- Modal editing in prompts (normal mode on the line). `esc` leaving the prompt is
  expected from Vim and Helix; a second mode would change that. The cursor keys cover
  the reported need; a "command-line window" (Vim's `q:`) opening the history as a
  buffer could come later.
- Helix's unfiltered history. Filtering by prefix finds an old command in a few keys.
- Completing on `tab` only (as before). Seeing paths while typing them is what
  Helix does, and listing a directory per key is cheap.
