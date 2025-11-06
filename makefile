# LogLlama Makefile — GitHub install (no Arch PKGBUILD semantics)
# Maintainer: Ryan Nisly <rhiiiino@gmail.com>

VERSION := 0.1.0
PREFIX  ?= /usr/local
DESTDIR ?=
BIN      = $(DESTDIR)$(PREFIX)/bin/logllama
DOCS     = $(DESTDIR)$(PREFIX)/share/doc/logllama
LICENSES = $(DESTDIR)$(PREFIX)/share/licenses/logllama

.PHONY: all install uninstall print-version

all: print-version

print-version:
	@echo "LogLlama v$(VERSION)"

install:
	@echo "Installing LogLlama v$(VERSION) to $(PREFIX)..."
	install -Dm755 logllama.sh "$(BIN)"
	install -Dm644 README.md "$(DOCS)/README.md"
	install -Dm644 LICENSE "$(LICENSES)/LICENSE"
	@echo "✅ Installed: $(BIN)"

uninstall:
	@echo "Removing LogLlama from $(PREFIX)..."
	-rm -f "$(BIN)"
	-rm -rf "$(DOCS)"
	-rm -rf "$(LICENSES)"
	@echo "✅ Uninstalled"
