# vale — V implementation.
#
# `make test` deliberately passes the root sources (`*.v`) instead of `.`:
# V's test runner recurses into the gitignored `bobatea/` dependency for `.`,
# and some of bobatea's own tests do not compile against V's stdlib termios.

V      ?= v
BIN    ?= vale
PREFIX ?= $(HOME)/.local

.PHONY: all build run test prod install clean help

all: build

build:
	$(V) -o $(BIN) .

run: build
	./$(BIN)

test:
	$(V) test *.v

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
	@echo "  test   run the root test suite (v test *.v)"
	@echo "  prod   build an optimized binary with -prod"
	@echo "  install build the debug binary and install/update it under PREFIX/bin (default: ~/.local/bin)"
	@echo "  clean  remove the binary"
	@echo "  help   show this message"
