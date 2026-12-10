# vale — V implementation: personal-assistant daemon + TUI client.
#
# `make test` passes each package directory explicitly instead of `.`: V's
# test runner recurses into the `bobatea/` dependency for `.`, and some of
# bobatea's own tests do not compile against V's stdlib termios.
#
# `tui/` is a `main` package importing bobatea. V 0.5.2's test runner rejects
# tests for a subpackage that imports bobatea (bobatea's nested
# `lib/term/ui` module causes a duplicate `C.termios` declaration), so all
# testable logic lives in bobatea-free subpackages (`tui/client`, `tui/state`,
# `tui/palette`, `tui/composer`) and `tui/` itself carries no tests. `render/`
# likewise has no bobatea dependency and is a normal package.
#
# The daemon needs the SQLite amalgamation once per V install:
#   v vlib/db/sqlite/install_thirdparty_sqlite.vsh

V      ?= v
PREFIX ?= $(HOME)/.local

PKGS ?= ./logging ./config ./turn ./provider ./tools ./render ./skills ./daemon/store ./daemon/scheduler ./daemon/agent ./daemon/queue ./daemon/api ./tui/client ./tui/state ./tui/palette ./tui/composer
SRCS ?= logging config turn provider tools render skills daemon tui

.PHONY: all build run test fmt prod install clean help daemon tui

all: build

build: daemon tui

run: tui
	./vale-tui

# Personal-assistant daemon (daemon/, see docs/daemon2.md).
daemon:
	$(V) -prod -o vale-daemon ./daemon

# Terminal client for the daemon (tui/, see docs/daemon2.md). The daemon
# must already be running (systemd --user service or manually started).
tui:
	$(V) -prod -o vale-tui ./tui

test:
	$(V) test $(PKGS)

fmt:
	$(V) fmt -w $(SRCS)

prod: build

install: build
	install -d "$(DESTDIR)$(PREFIX)/bin"
	install -m 755 vale-daemon "$(DESTDIR)$(PREFIX)/bin/vale-daemon"
	install -m 755 vale-tui "$(DESTDIR)$(PREFIX)/bin/vale-tui"

clean:
	rm -f vale vale-daemon vale-tui

help:
	@echo "usage: make [target]"
	@echo ""
	@echo "  all      build both binaries (default)"
	@echo "  build    build vale-daemon and vale-tui"
	@echo "  run      build and run the TUI (daemon must be running)"
	@echo "  daemon   build the personal-assistant daemon binary (vale-daemon)"
	@echo "  tui      build the terminal client binary (vale-tui)"
	@echo "  test     run the package test suites"
	@echo "  fmt      format every source file"
	@echo "  prod     alias for build (both binaries are -prod)"
	@echo "  install  build and install both binaries under PREFIX/bin (default: ~/.local/bin)"
	@echo "  clean    remove built binaries"
	@echo "  help     show this message"
