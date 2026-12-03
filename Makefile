# Fig - convenience targets. Nothing here is required: the engine builds its
# C core automatically the first time it searches.

LUA     ?= lua5.4
PYTHON  ?= python3
VERSION := $(shell $(LUA) -e 'package.path="./?.lua;"..package.path; io.write(require("config").engine.version)')
DIST    := fig-$(VERSION)

.PHONY: all build test test-quick test-python bench clean dist help

all: build

help:
	@echo "make build        compile the C search core now (otherwise done on first search)"
	@echo "make test         full test suite (about a minute)"
	@echo "make test-quick   quick test suite (about 10 s)"
	@echo "make test-python  GUI / analysis tests (no Lua or display needed)"
	@echo "make bench        benchmark"
	@echo "make dist         release archive in dist/"
	@echo "make clean        remove build output"
	@echo "Override the interpreter with LUA=lua5.3"

build:
	$(LUA) -e 'package.path="./src/?.lua;./?.lua;"..package.path; require("search.native").build(true)'

test:
	$(LUA) tests/run_tests.lua

test-quick:
	$(LUA) tests/run_tests.lua --quick

test-python:
	$(PYTHON) -m unittest discover -s tests/python -p "test_*.py"

bench:
	$(LUA) main.lua --bench

clean:
	rm -rf src/native/build dist
	find . -name __pycache__ -type d -prune -exec rm -rf {} +

dist: clean
	mkdir -p dist
	git archive --format=tar.gz --prefix=$(DIST)/ -o dist/$(DIST).tar.gz HEAD
	@echo "dist/$(DIST).tar.gz"
