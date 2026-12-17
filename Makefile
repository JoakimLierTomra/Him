.PHONY: build run install gui run-gui install-gui check-sdl test bench bench-report watch ghci fmt lint clean

HS_DIRS := src app test

# The SDL him-gui is built with: SDL3 if pkg-config finds it, else SDL2.
# Override with HIM_SDL=sdl3 or HIM_SDL=sdl2.
HIM_SDL ?= $(shell pkg-config --exists sdl3 && echo sdl3 || echo sdl2)
GUI_FLAGS = --flag him:gui $(if $(filter sdl2,$(HIM_SDL)),--flag him:sdl2)

build:
	stack build

# Usage: make run ARGS=path/to/file
run:
	stack run him -- $(ARGS)

# Installs him into stack's local bin (~/.local/bin).
install:
	stack install

check-sdl:
	@case "$(HIM_SDL)" in sdl3|sdl2) ;; *) echo "HIM_SDL must be sdl3 or sdl2, not $(HIM_SDL)"; exit 1 ;; esac
	@echo "him-gui with $(HIM_SDL)"

gui: check-sdl
	stack build $(GUI_FLAGS)

# Installs him and him-gui into stack's local bin (~/.local/bin).
install-gui: check-sdl
	stack install $(GUI_FLAGS)

# Usage: make run-gui ARGS=path/to/file
run-gui: gui
	stack exec him-gui -- $(ARGS)

test:
	stack test

# Compare against vim and helix (see docs/BENCHMARK.md). Usage: make bench ARGS="--runs 3"
bench: build
	python3 bench/bench.py $(ARGS)

# Rerun the published benchmarks (plain + code) and rewrite docs/BENCHMARK.md's Results.
# Usage: make bench-report ARGS="--runs 3"
bench-report:
	python3 bench/report.py $(ARGS)

# Rebuild on every save (fast, unoptimised).
watch:
	stack build --fast --file-watch

ghci:
	stack ghci

fmt:
	@command -v fourmolu >/dev/null || { echo "fourmolu not found: stack install fourmolu"; exit 1; }
	fourmolu -i $$(find $(HS_DIRS) -name '*.hs')

lint:
	@command -v hlint >/dev/null || { echo "hlint not found: stack install hlint"; exit 1; }
	hlint $(HS_DIRS)

clean:
	stack clean
