#!/usr/bin/env bash
# Install one package's files from packaging/build.sh's output under /usr.
#
#   packaging/stage.sh SOURCE_DIR OUT_DIR PACKAGE DESTDIR
#
# PACKAGE is "him" (the terminal editor, the grammars, him.desktop) or
# "him-gui" (the window, him-gui.desktop). Distribution files (copyright,
# licence) are added by the deb script and the PKGBUILD.
set -euo pipefail

src=$1 out=$2 package=$3 dest=$4

install -Dm755 "$out/bin/$package" "$dest/usr/bin/$package"
install -Dm644 "$src/packaging/share/$package.desktop" "$dest/usr/share/applications/$package.desktop"
install -Dm644 "$src/README.md" "$dest/usr/share/doc/$package/README.md"

if [ "$package" = him ]; then
  install -Dm644 "$src/CHANGELOG.md" "$dest/usr/share/doc/him/CHANGELOG.md"
  # Only the shared objects: him loads them from /usr/lib/him/runtime
  # (Him.Paths.installedRuntimeDirs); the queries are built into him.
  install -dm755 "$dest/usr/lib/him/runtime/grammars"
  if [ -d "$out/runtime/grammars" ]; then
    find "$out/runtime/grammars" -maxdepth 1 -name '*.so' -exec install -m644 -t "$dest/usr/lib/him/runtime/grammars" {} +
  fi
fi
