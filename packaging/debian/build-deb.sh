#!/usr/bin/env bash
# Build him_<version>_<arch>.deb and him-gui_<version>_<arch>.deb from the
# committed HEAD, into packaging/out/.
#
#   packaging/debian/build-deb.sh
#
# Needs stack, git, a C compiler, dpkg-deb, and the GUI's -dev packages
# (libsdl3-dev, or libsdl2-dev where there is no SDL3; libfreetype-dev
# libfontconfig-dev). HIM_GRAMMARS chooses the grammars to include and
# HIM_SDL the SDL (see packaging/build.sh). Install with
#   sudo apt install ./packaging/out/him_*.deb ./packaging/out/him-gui_*.deb
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
work="$root/packaging/build/debian"
out="$root/packaging/out"
cd "$root"

if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "build-deb.sh: uncommitted changes are not packaged (it builds HEAD)" >&2
fi

# A clean copy of HEAD; stack's work directory is kept, to build faster.
mkdir -p "$work/src"
find "$work/src" -mindepth 1 -maxdepth 1 ! -name .stack-work-pkg -exec rm -rf {} +
git archive HEAD | tar -x -C "$work/src"

"$root/packaging/build.sh" "$work/src" "$work/out"

upstream=$(sed -n 's/^version: *//p' package.yaml)
version="$upstream+git$(git log -1 --format=%cd --date=format:%Y%m%d).$(git rev-parse --short HEAD)-1"
arch=$(dpkg --print-architecture)
maintainer=${DEBFULLNAME:-$(git config user.name || echo "Joakim Lier")}" <"${DEBEMAIL:-$(git config user.email || echo "noreply@example.com")}">"
mkdir -p "$out"

package() {
  local name=$1 depends=$2 recommends=$3 description=$4
  local dest="$work/pkg/$name"
  rm -rf "$dest"
  "$root/packaging/stage.sh" "$work/src" "$work/out" "$name" "$dest"
  gzip -9n "$dest/usr/share/doc/$name/"*.md
  cat >"$dest/usr/share/doc/$name/copyright" <<EOF
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: him
Source: https://github.com/joakimol/him

Files: *
Copyright: 2026 Joakim Lier
License: BSD-3-Clause
$(sed 's/^$/./; s/^/ /' LICENSE)

Files: cbits/tree-sitter/*
Copyright: 2018-2024 Max Brunsfeld and tree-sitter contributors
License: MIT

Files: cbits/stb/*
Copyright: Sean Barrett
License: public-domain or MIT

Files: runtime/queries/*
Copyright: Helix contributors
License: MPL-2.0

Comment: The grammars in /usr/lib/him/runtime are built from their own
 repositories (runtime/grammars.toml), under their own licences.
EOF
  chmod 644 "$dest/usr/share/doc/$name/copyright"
  find "$dest/usr/bin" -type f -exec strip --strip-unneeded {} +
  find "$dest/usr/lib" -name '*.so' -exec strip --strip-unneeded {} + 2>/dev/null || true
  find "$dest" -type d -exec chmod 755 {} +
  mkdir -p "$dest/DEBIAN"
  cat >"$dest/DEBIAN/control" <<EOF
Package: $name
Version: $version
Architecture: $arch
Maintainer: $maintainer
Installed-Size: $(du -sk --exclude=DEBIAN "$dest" | cut -f1)
Depends: $depends
Recommends: $recommends
Section: editors
Priority: optional
Homepage: https://github.com/joakimol/him
Description: $description
EOF
  dpkg-deb --root-owner-group -Zxz --build "$dest" "$out/${name}_${version}_${arch}.deb"
}

# Some grammars' scanners are C++.
him_depends="libc6, libgmp10"
if find "$work/out/runtime/grammars" -maxdepth 1 -name '*.so' -exec readelf -d {} + 2>/dev/null | grep -q 'libstdc++'; then
  him_depends="$him_depends, libstdc++6, libgcc-s1"
fi

# The SDL him-gui was built with.
if readelf -d "$work/out/bin/him-gui" | grep -q 'libSDL3'; then
  sdl_depends=libsdl3-0 sdl_name=SDL3
else
  sdl_depends=libsdl2-2.0-0 sdl_name=SDL2
fi

package him "$him_depends" "git, gcc" "modal, selection-first text editor
 A Helix-style modal text editor for the terminal, with tree-sitter
 highlighting (grammars included), language servers, a picker, splits
 and plugins."
package him-gui "him (= $version), libc6, libgmp10, $sdl_depends, libfreetype6, libfontconfig1" "fonts-dejavu-core" "modal, selection-first text editor (window)
 him in a window ($sdl_name and FreeType), with the terminal editor's
 features, font zoom and image viewing."

ls -1 "$out"/*.deb
