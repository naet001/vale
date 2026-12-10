# vale — V implementation.
#
# `make test` passes the root sources (`*.v`) plus each package directory
# explicitly instead of `.`: V's test runner recurses into the `bobatea/`
# dependency for `.`, and some of bobatea's own tests do not compile against
# V's stdlib termios.
#
# `ui.v` and its tests stay in the root `main` package. V 0.5.2's test runner
# rejects tests for a subpackage that imports bobatea (bobatea's nested
# `lib/term/ui` module causes a duplicate `C.termios` declaration). Keeping the
# bobatea-dependent UI in the main module sidesteps that compiler bug; the
# markdown renderer has no bobatea dependency and is a normal package.

V      ?= v
BIN    ?= vale
PREFIX ?= $(HOME)/.local

PKGS ?= ./logging ./config ./turn ./provider ./tools ./agent ./render ./commands ./skills ./shell ./files ./wire ./session ./server ./daemon/store ./daemon/scheduler ./daemon/agent ./daemon/queue ./daemon/api ./tui/client ./tui/state
SRCS ?= main.v ui.v login.v daemon.v theme.v logging config turn provider tools agent render commands skills shell files wire session server daemon tui

.PHONY: all build run test fmt prod install clean help daemon tui

all: build

build:
	$(V) -o $(BIN) .

run: prod
	./$(BIN)

# Personal-assistant daemon (daemon/, see docs/daemon2.md). Requires the
# SQLite amalgamation once per V install:
#   v vlib/db/sqlite/install_thirdparty_sqlite.vsh
daemon:
	$(V) -prod -o vale-daemon ./daemon

# Terminal client for the daemon (tui/, see docs/daemon2.md).
tui:
	$(V) -prod -o vale-tui ./tui

test:
	$(V) test *.v $(PKGS)

fmt:
	$(V) fmt -w $(SRCS)

prod:
	$(V) -prod -o $(BIN) .

install: build
	install -d "$(DESTDIR)$(PREFIX)/bin"
	install -m 755 "$(BIN)" "$(DESTDIR)$(PREFIX)/bin/$(notdir $(BIN))"

clean:
	rm -f $(BIN)

help:
	@echo "usage: make [target]"
	@echo ""
	@echo "  all    build the debug binary (default)"
	@echo "  build  build the debug binary"
	@echo "  run    build, then run the TUI"
	@echo "  daemon build the personal-assistant daemon binary (vale-daemon)"
	@echo "  test   run the root and package test suites"
	@echo "  fmt    format every source file"
	@echo "  prod   build an optimized binary with -prod"
	@echo "  install build the debug binary and install/update it under PREFIX/bin (default: ~/.local/bin)"
	@echo "  clean  remove the binary"
	@echo "  help   show this message"
