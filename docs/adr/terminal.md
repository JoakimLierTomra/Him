# A terminal is a buffer kept by an emulator, with a typing mode (the `terminal` plugin)

`space t` opens the user's `$SHELL` (`/bin/sh` if unset) in a window beside the
current one, and from the terminal goes back to the window it came from.
`:terminal [beside|below|here]` opens another one; `:terminal-restart` and
`:terminal-stop` start and hang up its shell.

- **Two modes.** Typing mode (`Terminal`, `TRM`, `[keys.terminal]`) sends every
  key it does not bind to the shell, encoded as xterm does. Normal mode in a
  terminal is the `TerminalNormal` keymap layer (`[keys.terminal-normal]`, which
  inherits normal mode): the output is read-only text to move over, search, select
  and yank.
  - `esc` stops typing, except on the alternate screen, where a full-screen
    program (`less`, `vim`, `htop`) needs it; `C-q` always stops typing.
  - `i`, `a`, `I`, `A`, `o`, `O` type again, wherever the cursor is: the
    cursor goes back to the shell's. Text cannot be edited anywhere but at the
    prompt, and there it is the shell's line editor that edits it.
  - `ret` (`terminal_enter`) looks at the word under the cursor, resolved in the
    shell's working directory (`/proc/<pid>/cwd`, so the runtime reports the
    shell's pid; elsewhere the editor's directory). A directory: `C-u` and
    `cd <dir>` go to the shell, and typing goes on. A file: it opens in the window
    the terminal came from, at `:line:col` if the word ends in one. Quotes,
    brackets, trailing punctuation and a diff's `a/` / `b/` are tried without.
    Anything else (or a full-screen program for a directory) types again, as `i`.
  - `p` / `P` (and pasting into the editor) send the text to the shell, bracketed
    when the program asked for it (mode 2004), and go on typing.
- **The emulator (`Him.Vt`, pure).** A VT/xterm screen: cursor movement, erasing,
  scroll regions, insert/delete, SGR (16, 256 and true colour), the alternate
  screen, DEC line drawing, wide characters, bracketed paste, application cursor
  keys and the replies programs ask for (`6n`, `c`). `TERM=xterm-256color`.
  Sequences split across reads are kept until complete. 10 000 lines of
  scrollback.
- **The buffer (`Him.Term`, pure).** A terminal is a document of kind
  `TermDoc TermState`: the scrollback then the screen, as lines of text, and their
  colours drawn by the text area. Output is not an edit (no undo, never dirty).
  Windows whose cursor is on the shell's cursor follow it; others keep their
  place, even as old lines leave the scrollback.
- **The process (`Him.Term.Pty`, `cbits/pty.c`).** `posix_openpt`, then a child that
  makes the slave its controlling terminal (`setsid`, `TIOCSCTTY`) in its own
  session, so `C-c` reaches the shell's job, not the editor. A thread reads with a
  blocking FFI call through a streaming UTF-8 decoder. Window sizes are passed on
  (`TIOCSWINSZ`, so the program gets `SIGWINCH`). Closing the buffer, or quitting,
  hangs up the shell (`SIGHUP`, then `SIGKILL`).
- **The window.** A terminal has no gutter and no scrolloff, so the screen is the
  window's text area exactly. When the shell exits the buffer stays, marked
  `(exited)`; typing starts a new shell in it.

Not done: lines are not reflowed on resize, combining characters are dropped,
and a line the terminal wrapped is two lines in the buffer.
