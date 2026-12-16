# runtime/

What him builds into its binary for syntax highlighting (`docs/adr/grammar-setup.md`).

- `grammars.toml`: the tree-sitter grammars `him --grammar` can fetch and build, each
  with its repository and the pinned revision.
- `queries/*/highlights.scm`, `textobjects.scm`, `indents.scm`: the highlight, text
  object and indent queries of each language (`docs/adr/syntax-tree.md`).
- `themes/*.toml`: Helix's themes (`docs/adr/helix-themes.md`), with
  `themes/licenses/` holding those that have a licence of their own (MIT, Unlicense).
  Themes under the GPL are left out, because they would make him's binary GPL.

Both come from the [Helix](https://github.com/helix-editor/helix) editor: the
`[[grammar]]` entries of its `languages.toml`, its `runtime/queries` and its
`runtime/themes`, at the commit in `HELIX-VERSION`. They are the Helix project's
work, under the Mozilla Public License 2.0 (`queries/LICENSE`, `themes/LICENSE`),
except the themes with a file in `themes/licenses/`, which are under that. They stay
under those licences here, and changes to these files are too. The rest of him is
BSD-3-Clause.

The grammars themselves are not in this repository: each one is fetched from its own
repository, under its own licence.

Refresh with `dev/sync-helix-runtime.py HELIX_CHECKOUT`; do not edit the files by hand.
