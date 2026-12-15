# Packaging

Scripts that build him as distribution packages. Each one builds the committed
`HEAD` (not uncommitted changes) and gives two packages:

- **`him`**: `/usr/bin/him`, the tree-sitter grammars in `/usr/lib/him/runtime/grammars`
  (him loads them from there; `him --grammar` still builds newer ones into
  `~/.config/him/runtime`), and `him.desktop` (opens him in a terminal).
- **`him-gui`**: `/usr/bin/him-gui` and `him-gui.desktop`, so launchers (rofi, GNOME,
  KDE) and file managers' "Open with" list it. It depends on `him`.

Building needs stack, git, a C compiler, the network (stack fetches GHC; the
grammars are fetched from their repositories) and SDL3 (or SDL2), FreeType and
fontconfig.

| Variable | Meaning |
|---|---|
| `HIM_GRAMMARS` | The grammars to build: `all` (the default, about 300; slow the first time), `none`, or names (`"haskell rust python"`). One that fails to fetch or build is left out. |
| `HIM_SDL` | `sdl3` or `sdl2`: the SDL him-gui is built with. By default SDL3 if `pkg-config` finds it, else SDL2; the `.deb` depends on the one used. Arch uses SDL3. |
| `HIM_GIT` | Arch only: the source, default this checkout (`git+https://github.com/joakimol/him.git` for upstream). |

## Debian and Ubuntu

```sh
sudo apt install haskell-stack git gcc libsdl3-dev libfreetype-dev libfontconfig-dev
# Ubuntu before 25.04 and Debian before 13 have no SDL3: libsdl2-dev instead
packaging/debian/build-deb.sh
sudo apt install ./packaging/out/him_*.deb ./packaging/out/him-gui_*.deb
```

The `.deb`s are made with `dpkg-deb` (no `debian/` source package), in
`packaging/out/`; the build is kept in `packaging/build/` so the next one is faster.

## Arch Linux

```sh
cd packaging/arch
makepkg -si
```

`PKGBUILD` is a split package (`him`, `him-gui`). Its `build()` and `package()` run
the shared scripts from the source it fetched.

## The scripts

- `build.sh SOURCE OUT`: `stack install --flag him:gui` into `OUT/bin`, then
  `him --grammar fetch` and `build` with `HIM_RUNTIME=OUT/runtime`.
- `stage.sh SOURCE OUT PACKAGE DESTDIR`: installs one package's files under `/usr`.
- `share/`: the desktop entries.

See [ADR packaging](../docs/adr/packaging.md) for why it is done this way.
