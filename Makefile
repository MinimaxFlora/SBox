# SBox developer tasks. Formatting is shfmt with 4-space indent;
# lint is ShellCheck. Both must pass before any push.
PREFIX ?= /usr/local
LIBDIR ?= $(PREFIX)/lib/sbox
BINDIR ?= $(PREFIX)/bin

SH_FILES := sbox.sh install.sh $(shell find src -type f -name '*.sh' | sort)

.PHONY: help fmt fmt-check lint check test install uninstall

help:
	@echo "make fmt        Format shell files (shfmt -i 4)"
	@echo "make fmt-check  Check formatting without writing"
	@echo "make lint       Run ShellCheck"
	@echo "make check      fmt-check + lint + syntax check"
	@echo "make test       Run Bats tests if present"
	@echo "make install    Install to $(LIBDIR) with $(BINDIR)/sbox shortcut"

fmt:
	shfmt -i 4 -w $(SH_FILES)

fmt-check:
	shfmt -i 4 -d $(SH_FILES)

lint:
	shellcheck $(SH_FILES)

check: fmt-check lint
	@for file in $(SH_FILES); do bash -n "$$file" || exit 1; done
	@echo "check passed"

test:
	@if [ -d tests ] && command -v bats >/dev/null 2>&1; then \
		bats tests; \
	else \
		echo "no Bats tests present, skipping"; \
	fi

install:
	install -d "$(LIBDIR)" "$(BINDIR)"
	cp -r sbox.sh install.sh src VERSION README.md LICENSE "$(LIBDIR)/"
	chmod +x "$(LIBDIR)/sbox.sh"
	ln -sfn "$(LIBDIR)/sbox.sh" "$(BINDIR)/sbox"
	@echo "installed: $(BINDIR)/sbox -> $(LIBDIR)/sbox.sh"

uninstall:
	rm -f "$(BINDIR)/sbox"
	rm -rf "$(LIBDIR)"
	@echo "removed $(BINDIR)/sbox and $(LIBDIR) (state in /etc/sbox kept)"
