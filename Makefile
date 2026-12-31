BLOOD ?= $(if $(wildcard .tools/blood/bin/blood),.tools/blood/bin/blood,blood)
PREFIX ?= $(HOME)/.local
NPKILL ?= ../npkill/lib/cli.js

.PHONY: build test install bench

build:
	$(BLOOD) pkg fetch
	$(BLOOD) --frozen build --release --opt z

test: build
	$(BLOOD) --frozen check
	$(BLOOD) --frozen lint --dead
	$(BLOOD) --frozen test
	python3 tests/cli.py

install: build
	install -d "$(DESTDIR)$(PREFIX)/bin"
	install -m 755 npmassacre "$(DESTDIR)$(PREFIX)/bin/npmassacre"

bench: build
	python3 bench.py "$(NPKILL)"

ifeq ($(shell uname -s),Darwin)
include macOS/Makefile.inc
test: test-app
endif
