# The editor asks the syntax tree directly: selecting and indenting by syntax

Helix selects by syntax (`A-o` grows the selection to the node around it, `A-i`
shrinks it, `A-n` / `A-p` go to siblings, `m i f` selects inside a function, `]f`
goes to the next one) and indents new lines from the language's `indents.scm`. Him
does the same, through the provider interface of [ADR syntax-providers](syntax-providers.md).

- **A tree the editor can ask, on its own thread.** A `SyntaxSession` gains `ssTree`.
  After each highlight job the runtime sends the tree of that version along with the
  spans (`Highlighted`), and the document keeps it (`siTree`). For tree-sitter it is a
  copy of the parse (`ts_tree_copy`: shared, cheap, and safe to read on another thread),
  freed by a finalizer. `SyntaxTree` is a record of functions in the buffer's terms
  (positions, exclusive ends), so the editor knows nothing of tree-sitter:
  - `stAround`: the named nodes around a span, the smallest first, each with its named
    children (one C call, `him_ts_chain`);
  - `stObjects`: the text objects of a kind (`function.around`, `class.inside`, …) from
    `textobjects.scm`;
  - `stIndent`: the indentation `indents.scm` gives a line, or a new line;
  - `stReparse`: the tree of a newer version.
- **Answers are synchronous.** Keys that select by syntax are often followed at once
  by others (`A-o d`, a macro, `.`). A job would let those run first, against the old
  selection. Asking the tree directly takes microseconds.
- **A stale tree is parsed again.** When the text has moved on since the last
  highlight (in insert mode, after an edit), the action parses the current text with
  a parser of the editor's own (one per session, used only on the editor's thread) and
  keeps that tree. A 7,000-line file takes about 20 ms; most files take well under one.
  For indenting, this happens only when the language has an indent query.
- **The choices are pure** (`Him.SyntaxSelect`): expand to the smallest larger node,
  shrink to the first child (or back through the expansions, kept per document in
  `docExpansions`), the next / previous named sibling or the parent's, all siblings,
  all children, the innermost object around the cursor, the next / previous object.
- **Queries come from Helix**, like the highlight queries: `textobjects.scm` and
  `indents.scm` are copied by `dev/sync-helix-runtime.py`, built in, and compiled when a
  document first needs them. The tree-sitter provider evaluates Helix's predicates for
  them: `#same-line?`, `#one-line?`, `#kind-eq?` (and their negations, with lines
  counted as if the new line were already in), `#set! "scope" "header"`,
  `#make-range!`, and `#offset!` on columns.
- **Indentation follows Helix's engine** (`helix-core/src/indent.rs`, "scope
  containment"): a line's level is the number of `@indent` nodes around it that start
  on an earlier line (one per line), plus `@indent.always`, less an `@outdent` that
  starts the line. A new line may first move into a node: an `@extend` capture (Python's
  blocks, which end where their last line does) or the body a header opens
  (`scope "header"`). Inside `@opaque` (strings, block comments) the line keeps its
  indentation. As Helix's `hybrid` heuristic, the result is relative: the new line gets
  the indentation of the nearest line above with text, plus the difference between the
  two lines' computed levels. Without a tree or an indent query, a new line keeps its
  line's indentation, as before.
  - One deviation: Helix's guide says an `@extend` node's span grows over the lines
    after it, but its containment code does not let the grown node contain the new
    line, so after `x = 1` in a Python function a new line would lose a level. Here the
    grown node and the nodes around it contain the line.
  - Not done: `@align` / `@anchor` (aligning to a column), injections.
- **`ret` between brackets** (`{|}`) puts the closer on a line of its own and the
  cursor on an indented line between, as Helix does (with `auto-pairs` on).

## Keys

`A-o` / `A-up` expand, `A-i` / `A-down` shrink, `A-n` / `A-right` and `A-p` / `A-left`
the next / previous sibling, `A-a` all siblings, `A-I` all children, as in Helix.
Text objects are in match mode ([ADR match-mode](match-mode.md)): `m i` / `m a` +
`f` (function), `t` (type), `a` (argument), `C` (comment), `T` (test), `e` (entry).
`c` stays the pair `<>`, so comments are `C`. Helix's `]f` / `[f` need AltGr on Nordic
layouts, so next / previous are in the same menu ([ADR layout-friendly-keys](layout-friendly-keys.md)):
`m n` / `m p` + the object's key; `goto_next_function` and the like are actions to bind.

*Alternatives:*
- **Nodes in the highlight result**, as plain data (the nodes around the view).
  Converting thousands of nodes per keystroke costs more than it saves, and objects
  beyond the view (the enclosing class) would be missing.
- **A selection job.** Fits the runtime, but keys typed meanwhile would act on the old
  selection.
