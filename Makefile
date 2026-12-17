.PHONY: build run install test bench bench-report watch ghci fmt lint clean

HS_DIRS := src app test

build:
	stack build

# Usage: make run ARGS=path/to/file
run:
	stack run him -- $(ARGS)

# Installs him into stack's local bin (~/.local/bin).
install:
	stack install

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
