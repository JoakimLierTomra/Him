#!/usr/bin/env bash
# Build him, him-gui and the tree-sitter grammars for a package.
#
#   packaging/build.sh SOURCE_DIR OUT_DIR
#
# SOURCE_DIR is a him checkout (its .stack-work-pkg is reused between runs).
# OUT_DIR gets bin/him, bin/him-gui and runtime/grammars/*.so (with the
# grammars' sources in runtime/grammars/sources, kept to save fetching again).
#
# HIM_GRAMMARS chooses the grammars: "all" (the default), "none", or names
# separated by spaces ("haskell rust python"). Fetching needs git and the
# network; a grammar that fails to fetch or build is left out.
#
# HIM_SDL is "sdl3" or "sdl2", the SDL him-gui is built with; by default
# SDL3 if pkg-config finds it, else SDL2.
set -euo pipefail

src=$(cd "$1" && pwd)
mkdir -p "$2"
out=$(cd "$2" && pwd)
grammars=${HIM_GRAMMARS:-all}
sdl=${HIM_SDL:-$(pkg-config --exists sdl3 && echo sdl3 || echo sdl2)}
case "$sdl" in
  sdl3) sdl_flags=() ;;
  sdl2) sdl_flags=(--flag him:sdl2) ;;
  *) echo "build.sh: HIM_SDL must be sdl3 or sdl2, not $sdl" >&2; exit 1 ;;
esac

cd "$src"
stack --work-dir .stack-work-pkg install --flag him:gui "${sdl_flags[@]}" --local-bin-path "$out/bin"

case "$grammars" in
  none) names=() ;;
  all) names=() ;;
  *) read -r -a names <<<"$grammars" ;;
esac
if [ "$grammars" != none ]; then
  export HIM_RUNTIME="$out/runtime"
  "$out/bin/him" --grammar fetch "${names[@]}" || echo "build.sh: some grammars were not fetched; they are left out" >&2
  "$out/bin/him" --grammar build "${names[@]}" || echo "build.sh: some grammars did not build; they are left out" >&2
fi
