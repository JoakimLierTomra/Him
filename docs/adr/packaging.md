# ADR packaging: .deb and Arch packages built by scripts, grammars installed with him

## Context

`stack install` only copies executables: no desktop entries (for launchers such as
rofi), no grammars (each user ran `him --grammar`). Distribution packages can install
those, and uninstall them again.

## Decision

- **Two packages:** `him` (the terminal editor, the grammars, `him.desktop` with
  `Terminal=true`) and `him-gui` (the window and `him-gui.desktop`; depends on `him`),
  so a terminal-only machine does not need SDL.
- **Shared scripts** in `packaging/`: `build.sh` builds with stack (in
  `.stack-work-pkg`, apart from development builds) and the grammars with
  `him --grammar` itself, so they get its compiler flags (ADR tree-sitter);
  `stage.sh` lays one package out under `/usr`. `debian/build-deb.sh` and
  `arch/PKGBUILD` add only what their distribution wants (copyright, licence,
  dependencies, compressed docs).
- **Debian without `debian/`:** the `.deb`s are assembled with `dpkg-deb` from a
  `git archive` of `HEAD`. A real source package (debhelper, building offline from
  vendored sources) is more work than him needs while it is not in an archive.
  Desktop database updates come from `desktop-file-utils`'s dpkg triggers, so there
  are no maintainer scripts.
- **Installed grammars:** `Him.Paths.installedRuntimeDirs` adds
  `<prefix>/lib/him/runtime` (the prefix of the running binary), `/usr/local/lib/him/runtime`
  and `/usr/lib/him/runtime` after the user's own runtime directories, so a grammar
  the user builds still wins. The fixed paths are for personal builds, which run from
  the state directory.
- **Grammars at build time:** fetched and built when the package is built
  (`HIM_GRAMMARS` picks them), not in a post-install script: installing then needs no
  network or compiler.

## Consequences

- Building a package needs the network (GHC, grammar repositories), which Debian's
  and Arch's official builders do not allow; these are for building your own
  packages, or a personal repository.
- A grammar that fails to fetch or build is left out rather than failing the build.
- Not done: an icon of him's own (the desktop entries use the theme's text-editor
  and terminal icons), RPM, and a `.desktop` for personal builds.
