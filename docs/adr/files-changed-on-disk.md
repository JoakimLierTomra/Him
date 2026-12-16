# Files changed on disk are noticed by polling their stamps

A formatter run outside him, `git checkout` or another editor can change a file
that is open. Without noticing, the buffer goes stale and the next `:w` overwrites
the other program's change.

Each document keeps a `FileStamp` (modification time to the nanosecond, size, inode)
of its file as last read or written (`docFileStamp`; taken before reading, so a
change made while reading is noticed later). Then:

- **Every second** the frontend sends `EvTick`, and `checkFiles` stats each open
  text document's file. A different stamp means something else wrote the file (or
  replaced it: the inode changes with a rename).
  - A buffer without unsaved changes is loaded again (`auto-reload`, on by default),
    as one undoable change; the cursors stay where they were (clamped).
  - A buffer with unsaved changes is left alone, and the change is reported once
    (`docFileNoticed`).
  - A deleted file is reported once.
- **`:w` refuses** to overwrite a file whose stamp differs from the document's,
  as Helix does; `:w!` (`:wq!`) overwrites it, `:reload!` takes the file's text.
  After a save the new stamp is taken, so our own writes are not reported.

Alternatives considered:
- **inotify** (through the C shim). It reacts at once and costs nothing while idle,
  but it is Linux only, watches directories rather than files (editors and
  formatters replace files by renaming), and needs its own thread and FFI. A
  `stat` per open file per second is cheap enough, and works on every POSIX system.
- **Checking only when saving** (Helix). It prevents the lost write but leaves the
  buffer stale until then; following the file is what makes an external formatter
  or `git` usable while the file is open.

The tick also redraws (an unchanged frame diffs to nothing).
